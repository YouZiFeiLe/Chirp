package group

import (
	"context"
	"crypto/ed25519"
	"encoding/base64"
	"fmt"
	"maps"
	"slices"
	"strconv"
	"strings"
	"time"

	v5 "gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

type reservationStore interface {
	ReservationAllowed(context.Context, string, store.Member, string) (bool, error)
	CommitReservation(context.Context, string, store.Member, string, []string) error
}

// JoinConsent asserts that the signer personally trusts every device in this
// exact target. Its group ID is reserved once, including unsuccessful attempts.
type JoinConsent struct {
	Base      uint64 `json:"base_generation"`
	FirstSlot byte   `json:"first_slot"`
	Entrant   string `json:"entrant"`
	GroupID   string `json:"group_id"`
	Roster    string `json:"roster_hash"`
	Identity  string `json:"identity"`
	Version   int64  `json:"version"`
	Expires   int64  `json:"expires_at"`
	Approved  bool   `json:"approved"`
	Signature string `json:"signature"`
}

func (c JoinConsent) Message() []byte {
	return v5.Message("Chirp smooth join consent v1", strconv.FormatUint(c.Base, 10), c.GroupID, c.Roster, c.Entrant, strconv.Itoa(int(c.FirstSlot)), c.Identity, strconv.FormatInt(c.Version, 10), strconv.FormatInt(c.Expires, 10), strconv.FormatBool(c.Approved))
}
func (c JoinConsent) Valid(p Member, base uint64, group, roster, entrant string, slot byte, now time.Time) bool {
	return c.Base == base && c.FirstSlot == slot && c.Entrant == entrant && p.Binding != nil && c.Identity == p.Identity && c.GroupID == group && c.Roster == roster && c.Version >= 0 && c.Expires > now.Unix() && c.Expires <= now.Unix()+120 && v5.Verify(p.Binding.Device.LeafKey(), c.Signature, c.Message())
}

type JoinCandidate struct {
	Generation   uint64                 `json:"generation"`
	Entrant      string                 `json:"entrant"`
	FirstSlot    byte                   `json:"first_slot"`
	Phase        string                 `json:"phase"`
	Leader       string                 `json:"leader"`
	Members      []Member               `json:"members"`
	Consents     map[string]JoinConsent `json:"consents,omitempty"`
	Welcome      string                 `json:"welcome,omitempty"`
	Confirmation string                 `json:"confirmation,omitempty"`
}
type pendingJoin struct {
	waiting                bool
	target                 *roomHub
	entrant, group, roster string
	consents               map[string]JoinConsent
	deadline               time.Time
	declined               bool
}

func (h *roomHub) allocateGeneration() uint64 {
	h.generationCounter = max(h.generationCounter, h.generation) + 1
	return h.generationCounter
}

// Consent changes are verified on receipt; recheck the earliest expiry before
// exposing any more MLS material for that target.
func (p *pendingJoin) approved(now time.Time) bool {
	if p.declined || len(p.consents) != len(p.target.members) {
		return false
	}
	for _, c := range p.consents {
		if !c.Approved || c.Expires <= now.Unix() {
			return false
		}
	}
	return true
}

func (p *pendingJoin) view(id string) *JoinCandidate {
	h := p.target
	s := h.snapshotLocked(id, h.now())
	phase := s.Phase
	if p.declined {
		phase = "fallback"
		s.Welcome, s.Confirmation = "", ""
		for i := range s.Members {
			s.Members[i].KeyPackage = ""
			s.Members[i].Offer = nil
			s.Members[i].Ready = nil
		}
	} else if len(p.consents) != len(h.members) {
		phase = "trust"
	}
	return &JoinCandidate{Generation: h.generation, Entrant: p.entrant, FirstSlot: h.firstSlot, Phase: phase, Leader: s.Leader, Members: s.Members, Consents: maps.Clone(p.consents), Welcome: s.Welcome, Confirmation: s.Confirmation}
}

func (h *roomHub) startAdmission(m store.Member, key string, r Request, now time.Time) string {
	id := store.AdmissionIdentity(m, r.EntryID)
	if h.suspended {
		return "aborted"
	}
	if h.phase != "ready" {
		return "fallback"
	}
	for i := range h.members {
		if memberID(i) == m.ID {
			return "fallback"
		}
	}
	// The candidate shares immutable room context but has its own MLS state.
	t := &roomHub{
		roomID: h.roomID, policy: h.policy, identityPolicy: h.identityPolicy, now: h.now,
		serverID: h.serverID, sessionID: h.sessionID, generation: h.allocateGeneration(),
		members: make(map[string]*participant, len(h.members)+1), changed: make(chan struct{}), phase: "collecting",
	}
	oldEpoch := h.keyEpoch
	if h.rotation != nil {
		if h.rotation.phase == "switching" {
			oldEpoch = h.rotation.epoch
		} else {
			h.rotation = nil
		}
	}
	t.firstSlot = h.firstSlot ^ byte(oldEpoch%2) ^ 1
	for i, p := range h.members {
		t.members[i] = &participant{Identity: i, Name: p.Name, PublicKey: p.PublicKey, Binding: p.Binding, lastSeen: p.lastSeen}
	}
	t.members[id] = &participant{Identity: id, Name: m.DisplayName, PublicKey: key, Binding: r.Binding, lastSeen: now}
	bindings := make([]v5.EntryBinding, 0, len(t.members))
	for i, p := range t.members {
		if p.Binding == nil {
			return "aborted"
		}
		bindings = append(bindings, *p.Binding)
		if t.leader == "" || i < t.leader {
			t.leader = i
		}
	}
	deadline := now.Add(18 * time.Second)
	if h.rotation == nil {
		deadline = minTime(deadline, h.readyAt.Add(h.policy.Rotation+h.policy.Lease))
	}
	h.pending = &pendingJoin{target: t, entrant: id, group: fmt.Sprintf("%s/%s/%s/%d", t.roomID, t.serverID, t.sessionID, t.generation), roster: v5.RosterHash(bindings), consents: make(map[string]JoinConsent), deadline: deadline}
	h.rotationChangedLocked()
	return "pending"
}
func minTime(a, b time.Time) time.Time {
	if a.Before(b) {
		return a
	}
	return b
}

func (h *roomHub) applyAdmission(m store.Member, key ed25519.PublicKey, nonce string, r Request, commit func([]string) error) (Snapshot, error) {
	h.mu.Lock()
	defer h.mu.Unlock()
	now := h.now()
	h.expireLocked(now)
	id := store.AdmissionIdentity(m, r.EntryID)
	pub := base64.StdEncoding.EncodeToString(key)
	if r.ServerID != h.serverID || r.RoomID != h.roomID {
		return Snapshot{}, ErrStale
	}
	if err := h.consumeNonceLocked(m.ID, nonce, now); err != nil {
		return Snapshot{}, err
	}
	if live := h.members[id]; live != nil {
		if live.PublicKey != pub {
			return Snapshot{}, ErrBinding
		}
		if r.Operation == "admit_prepare" {
			// A prepare can have read its reservation just before another
			// request committed the same entry. Never enqueue a resident.
			return Snapshot{}, store.ErrAdmissionChanged
		}
		if (r.Operation == "admit_commit" || r.Operation == "admit_status") && r.JoinGeneration == h.generation && h.joinSource != 0 {
			s := h.snapshotLocked(id, now)
			s.JoinStatus = "committed"
			return s, nil
		}
	}
	reply := Snapshot{Protocol: Protocol, RoomID: h.roomID, ServerID: h.serverID, SessionID: h.sessionID, Generation: h.generation, Revision: h.revision, IdentityPolicy: h.identityPolicy}
	if r.Operation == "admit_cancel" && r.JoinGeneration == 0 {
		if h.pending != nil && h.pending.entrant == id {
			return Snapshot{}, ErrStale
		}
		if err := h.cancelWaitLocked(id, pub); err != nil {
			return Snapshot{}, err
		}
		reply.JoinStatus = "aborted"
		return reply, nil
	}
	if r.Operation == "admit_prepare" {
		if r.Binding == nil || r.Binding.Identity != id || r.Binding.MLSKey != pub {
			return Snapshot{}, ErrBinding
		}
		position, err := h.takeTurnLocked(id, pub, r, now)
		if err != nil {
			return Snapshot{}, err
		}
		if position > 0 {
			reply.JoinStatus = "busy"
			reply.QueuePosition = position
			reply.RetryAfterMS, reply.QueueIdleMS = queueRetry.Milliseconds(), queueIdle.Milliseconds()
			return reply, nil
		}
		if h.pending == nil {
			reply.JoinStatus = h.startAdmission(m, pub, r, now)
			if reply.JoinStatus != "pending" {
				return reply, nil
			}
		}
	}
	p := h.pending
	if p == nil || h.suspended {
		reply.JoinStatus = "aborted"
		return reply, nil
	}
	t := p.target
	peer := t.members[id]
	if peer == nil || peer.PublicKey != pub {
		return Snapshot{}, ErrBinding
	}
	if r.Operation == "admit_prepare" && peer.Binding.Hash() != r.Binding.Hash() {
		return Snapshot{}, ErrBinding
	}
	if r.Operation != "admit_prepare" && (r.SessionID != h.sessionID || r.Generation != h.generation || r.JoinGeneration != t.generation) {
		return Snapshot{}, ErrStale
	}
	reply.JoinStatus = "pending"
	switch r.Operation {
	case "admit_prepare", "admit_status":
	case "admit_cancel", "admit_abort":
		if r.Operation == "admit_cancel" && id != p.entrant {
			return Snapshot{}, ErrConflict
		}
		h.pending = nil
		h.rotationChangedLocked()
		reply.JoinStatus = "aborted"
		return reply, nil
	case "admit_consent":
		c := r.Consent
		if c == nil || !c.Valid(peer.Member, h.generation, p.group, p.roster, p.entrant, t.firstSlot, now) {
			return Snapshot{}, ErrConflict
		}
		if existing, ok := p.consents[id]; ok && existing != *c && c.Approved {
			return Snapshot{}, ErrConflict
		}
		if !c.Approved {
			p.declined = true
		}
		if p.consents[id] != *c {
			p.consents[id] = *c
			p.deadline = minTime(p.deadline, time.Unix(c.Expires, 0))
			h.rotationChangedLocked()
		}
	case "admit_package", "admit_publish", "admit_ack":
		if !p.approved(now) || h.rotation != nil {
			return Snapshot{}, ErrConflict
		}
		q := r
		q.Generation = t.generation
		q.Operation = strings.TrimPrefix(r.Operation, "admit_")
		if q.KeyEpoch != 0 || !t.validateIdentityRequest(m, peer.Binding.Device, pub, q) {
			return Snapshot{}, ErrConflict
		}
		before := t.revision
		if err := t.applyMLSLocked(id, peer, q, now); err != nil {
			return Snapshot{}, err
		}
		if before != t.revision {
			h.rotationChangedLocked()
		}
	case "admit_commit":
		if id != p.entrant || p.declined || t.phase != "ready" || h.rotation != nil {
			return Snapshot{}, ErrConflict
		}
		for i, v := range t.members {
			c, ok := p.consents[i]
			if !ok || !c.Approved || !c.Valid(v.Member, h.generation, p.group, p.roster, p.entrant, t.firstSlot, now) || v.Binding.Validate(*h.identityPolicy, now) != nil {
				return Snapshot{}, ErrConflict
			}
		}
		if err := commit(slices.Collect(maps.Keys(h.members))); err != nil {
			h.pending = nil
			h.rotationChangedLocked()
			return Snapshot{}, err
		}
		for i, v := range t.members {
			if old := h.members[i]; old != nil {
				v.lastSeen = old.lastSeen
			} else {
				v.lastSeen = now
			}
		}
		h.joinSource, h.generation = h.generation, t.generation
		h.members, h.leader, h.welcome, h.confirmation = t.members, t.leader, t.welcome, t.confirmation
		h.firstSlot, h.keyEpoch = t.firstSlot, 0
		h.phase, h.updateReason = "ready", "members_changed"
		h.readyAt, h.establishedAt, h.lastRotationAt = now, now, time.Time{}
		h.totals.joinsCommitted.Add(1)
		h.pending = nil
		h.changedLocked()
		if h.presenceChanged != nil {
			h.presenceChanged()
		}
		s := h.snapshotLocked(id, now)
		s.JoinStatus = "committed"
		return s, nil
	default:
		return Snapshot{}, ErrConflict
	}
	reply.RotationRevision = h.rotationRevision
	reply.Join = p.view(id)
	if h.rotation != nil && !p.declined && len(p.consents) == len(t.members) {
		reply.Join.Phase = "finishing_rotation"
	}
	return reply, nil
}

// Wait on the same change channel as the resident event streams. Always recheck
// database authority and the signed request after waking.
func (h *roomHub) waitAdmission(ctx context.Context, id, pub string, r Request) {
	h.mu.Lock()
	p := h.pending
	if p == nil || p.waiting || p.entrant != id || p.target.generation != r.JoinGeneration || p.target.members[id].PublicKey != pub || h.rotationRevision != r.Revision {
		h.mu.Unlock()
		return
	}
	p.waiting = true
	changed := h.changed
	h.mu.Unlock()
	timer := time.NewTimer(400 * time.Millisecond)
	select {
	case <-ctx.Done():
	case <-changed:
	case <-timer.C:
	}
	timer.Stop()
	h.mu.Lock()
	p.waiting = false
	h.mu.Unlock()
}

// A lost prepare response can leave a candidate or waiter behind. Check the
// active candidate and queue head outside the room lock. Other positions have
// short idle deadlines and must revalidate their reservations on every poll.
func (h *roomHub) checkReservation(ctx context.Context, db reservationStore) {
	h.mu.Lock()
	h.pruneQueueLocked(h.now())
	p := h.pending
	var head *queuedJoin
	if len(h.queue) != 0 {
		head = h.queue[0]
	}
	h.mu.Unlock()
	if p != nil && !h.reservationValid(ctx, db, p.entrant) {
		h.mu.Lock()
		if h.pending == p {
			h.pending = nil
			h.rotationChangedLocked()
		}
		h.mu.Unlock()
	}
	if head != nil && !h.reservationValid(ctx, db, head.identity) {
		h.mu.Lock()
		if len(h.queue) != 0 && h.queue[0] == head {
			h.queue = slices.Delete(h.queue, 0, 1)
		}
		h.mu.Unlock()
	}
}

func (h *roomHub) reservationValid(ctx context.Context, db reservationStore, id string) bool {
	member, login, entry, ok := store.SplitAdmissionIdentity(id)
	if !ok {
		return false
	}
	lookup, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	allowed, err := db.ReservationAllowed(lookup, h.roomID, store.Member{ID: member, LoginID: login}, entry)
	return err == nil && allowed
}
