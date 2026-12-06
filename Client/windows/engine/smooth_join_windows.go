package main

import (
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"slices"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/group"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

// The protocol actor owns this object. No prepared key is visible to the
// capture, playback, subscription or data paths until promotion and a new lease.
type preparedJoin struct {
	base, generation       uint64
	entrant, group, roster string
	slot                   byte
	resident               bool
	round                  round
	consent                *group.JoinConsent
	consents               map[string]group.JoinConsent
	keys                   map[string]*senderKey
}

func (e *engine) bindRoom(r *activeRoom, id string) error {
	var err error
	if r.n, err = newNative(r.join.Identity); err != nil {
		return err
	}
	if err = r.n.request(obj{"operation": "authorize", "policy": r.policy, "origin": e.conn.origin, "room_id": id}, nil); err != nil {
		return err
	}
	var public struct {
		Key string `json:"public_key"`
	}
	if err = r.n.request(obj{"operation": "identity"}, &public); err != nil {
		return err
	}
	r.public = public.Key
	d := e.account.Active
	r.binding = identity.EntryBinding{Device: d.Device, Origin: e.conn.origin, RoomID: id, TrustID: r.policy.TrustID, PolicyHash: r.policy.Hash(), Identity: r.join.Identity, MLSKey: r.public, Nonce: b64(random(32)), NotBefore: time.Now().Unix(), NotAfter: min(e.session.Expires, d.Device.Certificates[len(d.Device.Certificates)-1].NotAfter)}
	r.binding.Signature = d.sign(r.binding.Message())
	return nil
}

type joinOutcome int

const (
	joinDirect joinOutcome = iota + 1
	joinDeclined
	joinCommitted
)

func (e *engine) tryPreparedJoin(ctx, lifetime context.Context, r *activeRoom, path string, seq int64, proof string) (j admission, outcome joinOutcome, err error) {
	id := r.policy.RoomID
	if j, err = requestAdmission(ctx, lifetime, e.conn.api(path), e.session.Credential, id, seq, proof, "reserve"); err != nil {
		return
	}
	if j.Room != id || !store.ValidEntryID(j.Entry) || j.Identity != e.session.Identity+"."+j.Entry || j.Sequence != seq || j.Expires <= time.Now().Unix() || j.Expires > e.session.Expires {
		return j, 0, invalid
	}
	r.join = j
	leaveURL, credential := e.conn.api(path+"leave"), e.session.Credential
	var candidate uint64
	defer func() {
		if outcome == joinCommitted {
			return
		}
		if r.n != nil && r.public != "" {
			cleanup, stop := context.WithTimeout(context.WithoutCancel(lifetime), 700*time.Millisecond)
			q := r.action("admit_cancel")
			q.JoinGeneration = candidate
			_ = r.post(cleanup, q, nil)
			stop()
		}
		// Always reserve a separate budget for the exact leave, including
		// when a lost reply raced promotion or commit.
		cleanup, cancel := context.WithTimeout(context.WithoutCancel(lifetime), 3*time.Second)
		defer cancel()
		_, _ = request(cleanup, "leave", "POST", leaveURL, obj{"entry_id": j.Entry}, credential, nil, nil, 65536)
		if r.n != nil {
			r.n.close()
			r.n = nil
		}
		r.prepared = nil
		r.snap = group.Snapshot{ServerID: r.snap.ServerID}
	}()
	if err = e.bindRoom(r, id); err != nil {
		return
	}
	q := r.action("admit_prepare")
	q.Binding = &r.binding
	q.SmoothJoin = true
	q.SmoothRotation = true
	remaining := min(20*time.Second, time.Until(time.Unix(j.Expires, 0)))
	until := ticks() + remaining.Milliseconds()
	lastPhase, lastPosition := "", 0
	report := func(phase string, position int) {
		if phase != lastPhase || position != lastPosition {
			e.joinProgress(r, phase, position, until)
			lastPhase, lastPosition = phase, position
		}
	}
	ctx, stop := context.WithTimeout(ctx, remaining)
	defer stop()
	defer func() {
		if err != nil && errors.Is(ctx.Err(), context.DeadlineExceeded) {
			err = errJoinTimeout
		}
	}()
	for ticks() < until {
		if e.maintenance.Active && q.Operation != "admit_commit" {
			return j, 0, errMaintenance
		}
		var s group.Snapshot
		if err = r.post(ctx, q, &s); err != nil {
			var remote *apiError
			if q.Operation == "admit_prepare" && errors.As(err, &remote) && remote.status == 429 && remote.code == "JOIN_QUEUE_FULL" {
				report("full", 0)
				if err = e.waitForJoin(ctx, max(time.Second, remote.retryAfter), until); err != nil {
					return
				}
				continue
			}
			// An identical signed decision may be retried with a new request nonce.
			if q.Operation == "admit_commit" && ctx.Err() == nil && retryableJoinReply(err) {
				if err = e.waitForJoin(ctx, 150*time.Millisecond, until); err != nil {
					return
				}
				continue
			}
			return
		}
		if s.Protocol != identity.Protocol || s.RoomID != id || s.ServerID != r.snap.ServerID {
			return j, 0, invalid
		}
		switch s.JoinStatus {
		case "fallback":
			if q.Operation != "admit_prepare" {
				return j, 0, invalid
			}
			return j, joinDirect, nil
		case "busy":
			if q.Operation != "admit_prepare" || !validQueue(s) {
				return j, 0, invalid
			}
			report("waiting", s.QueuePosition)
			if err = e.waitForJoin(ctx, time.Duration(s.RetryAfterMS)*time.Millisecond, until); err != nil {
				return
			}
			continue
		case "committed":
			p := r.prepared
			if q.Operation != "admit_commit" || p == nil || s.Generation != p.generation || s.JoinSource != p.base || s.SessionID != r.snap.SessionID || s.Confirmation != p.round.confirmation || s.Phase != "ready" || s.Suspended {
				return j, 0, invalid
			}
			if roster, v := r.validateMembers(s.Members, groupID(s), 0, "ready", s.Confirmation); v != nil || roster != p.roster {
				return j, 0, invalid
			}
			var token struct {
				Room     string `json:"room_id"`
				Entry    string `json:"entry_id"`
				Identity string `json:"participant_identity"`
				Token    string
			}
			if err = e.api(ctx, "POST", path+"media-token", obj{"entry_id": j.Entry}, &token); err != nil {
				return
			}
			if token.Room != id || token.Entry != j.Entry || token.Identity != j.Identity || token.Token == "" {
				return j, 0, invalid
			}
			j.Token, j.Protocol, j.Transport, j.Encrypted = token.Token, identity.Protocol, "udp", true
			return j, joinCommitted, nil
		case "pending":
		case "aborted":
			return j, 0, errors.New("JOIN_ABORTED")
		default:
			return j, 0, errGroupUpdate
		}
		if s.Join == nil || s.Join.Entrant != j.Identity || s.SessionID == "" || s.Generation == 0 || s.IdentityPolicy == nil || s.IdentityPolicy.Hash() != r.policy.Hash() {
			return j, 0, invalid
		}
		if r.snap.SessionID != "" && (s.SessionID != r.snap.SessionID || s.Generation != r.snap.Generation) {
			return j, 0, errGroupUpdate
		}
		r.snap.SessionID, r.snap.Generation = s.SessionID, s.Generation
		if candidate != 0 && candidate != s.Join.Generation {
			return j, 0, errGroupUpdate
		}
		switch s.Join.Phase {
		case "trust", "finishing_rotation":
			report("checking", 0)
		case "collecting", "welcoming", "confirming":
			report("preparing", 0)
		case "ready":
			report("confirming", 0)
		}
		candidate = s.Join.Generation
		next, err := e.admissionStep(ctx, r, s.Join, false)
		if err != nil {
			return j, 0, err
		}
		if s.Join.Phase == "fallback" {
			return j, joinDeclined, nil
		}
		if next == nil {
			q = r.action("admit_status")
			q.JoinGeneration = s.Join.Generation
			q.Revision = s.RotationRevision
		} else {
			q = *next
		}
	}
	return j, 0, errJoinTimeout
}
func validQueue(s group.Snapshot) bool {
	return s.Join == nil && s.QueuePosition > 0 && s.QueuePosition <= 64 && s.RetryAfterMS >= 100 && s.QueueIdleMS > s.RetryAfterMS && s.QueueIdleMS <= 30000
}
func (e *engine) waitForJoin(ctx context.Context, delay time.Duration, until int64) error {
	if delay.Milliseconds() >= until-ticks() {
		return errJoinTimeout
	}
	return e.waitJoin(ctx, delay, nil)
}
func retryableJoinReply(err error) bool {
	var a *apiError
	if errors.As(err, &a) {
		return (a.status == 408 || a.status >= 500) && a.code != "MAINTENANCE_ACTIVE"
	}
	return errors.Is(err, context.DeadlineExceeded) || err != nil && err.Error() == "SERVER_UNAVAILABLE"
}

func (r *activeRoom) discardAdmission() {
	if p := r.prepared; p != nil && p.resident && p.round.pkg != "" {
		_ = r.n.request(obj{"operation": "discard_staged"}, nil)
	}
	r.prepared = nil
	r.expectedJoin.Store(0)
}
func (e *engine) prepareResident(ctx context.Context, r *activeRoom) error {
	c := r.snap.Join
	if c == nil || c.Phase == "fallback" {
		if r.prepared != nil {
			r.discardAdmission()
		}
		return nil
	}
	if r.snap.Suspended || !r.current.activated {
		return nil
	}
	if r.snap.Rotation == nil && !r.candidate.activated && r.candidate.pkg != "" {
		if err := r.n.request(obj{"operation": "discard_staged"}, nil); err != nil {
			return err
		}
		r.media.forgetStaged(r.candidate.group)
		r.candidate = round{}
	}
	q, err := e.admissionStep(ctx, r, c, true)
	if err != nil {
		if signedOutError(err) {
			return err
		}
		abort := r.action("admit_abort")
		abort.JoinGeneration = c.Generation
		_ = r.post(ctx, abort, nil)
		r.discardAdmission()
		r.pulses.changed.Store(true)
		return nil
	}
	if q == nil {
		return nil
	}
	var s group.Snapshot
	if err = r.post(ctx, *q, &s); err != nil {
		if signedOutError(err) {
			return err
		}
		// Candidate authorization is isolated from the existing call. The
		// resident's next authenticated snapshot and lease check its own entry.
		r.pulses.changed.Store(true)
		signalWorker(r.progress)
		return nil
	}
	if s.JoinStatus == "pending" && s.Generation == r.snap.Generation && s.SessionID == r.snap.SessionID && s.Join != nil && s.Join.Generation == c.Generation {
		r.snap.Join = s.Join
	}
	signalWorker(r.progress)
	return nil
}

func (e *engine) admissionStep(ctx context.Context, r *activeRoom, c *group.JoinCandidate, resident bool) (*group.Request, error) {
	id := fmt.Sprintf("%s/%s/%s/%d", r.join.Room, r.snap.ServerID, r.snap.SessionID, c.Generation)
	if c.Generation <= r.snap.Generation || c.FirstSlot > 1 || c.Entrant == "" || len(c.Members) < 2 {
		return nil, invalid
	}
	phase := c.Phase
	if !slices.Contains([]string{"trust", "collecting", "welcoming", "confirming", "ready", "fallback", "finishing_rotation"}, phase) {
		return nil, invalid
	}
	roster, err := r.validateMembers(c.Members, id, 0, phase, c.Confirmation)
	if err != nil {
		return nil, err
	}
	if resident {
		oldEpoch := r.snap.KeyEpoch
		if rot := r.snap.Rotation; rot != nil && rot.Phase == "switching" {
			oldEpoch = rot.Epoch
		}
		if c.FirstSlot != (r.snap.FirstSlot ^ byte(oldEpoch%2) ^ 1) {
			return nil, invalid
		}
		if c.Entrant == r.join.Identity || len(c.Members) != len(r.snap.Members)+1 {
			return nil, invalid
		}
		for _, member := range c.Members {
			if member.Identity == c.Entrant {
				continue
			}
			active := r.peer(member.Identity)
			if active == nil || active.Binding.Hash() != member.Binding.Hash() {
				return nil, invalid
			}
		}
	}
	own := -1
	var roots []string
	ids := memberIDs(c.Members)
	if !slices.IsSorted(ids) || c.Leader != ids[0] || !slices.Contains(ids, c.Entrant) {
		return nil, invalid
	}
	for i, m := range c.Members {
		roots = append(roots, m.Binding.Device.AccountKey)
		if m.Identity == r.join.Identity {
			own = i
		}
	}
	if own < 0 {
		return nil, invalid
	}
	if r.prepared == nil || r.prepared.generation != c.Generation {
		r.discardAdmission()
		if err = e.refreshAuth(ctx, append(e.roomRoots(), roots...), true); err != nil {
			return nil, err
		}
		r.prepared = &preparedJoin{base: r.snap.Generation, generation: c.Generation, entrant: c.Entrant, group: id, roster: roster, slot: c.FirstSlot, resident: resident}
	}
	p := r.prepared
	if p.roster != roster || p.group != id || p.entrant != c.Entrant || p.slot != c.FirstSlot {
		return nil, invalid
	}
	vote := true
	for _, m := range c.Members {
		if !e.authorized(memberID(m.Identity), m.Binding.Device) {
			return nil, identity.ErrInvalid
		}
		vote = vote && e.trustedFor(m, r.join.Identity)
	}
	now := time.Now()
	for _, m := range c.Members {
		v, ok := c.Consents[m.Identity]
		if !ok {
			if phase != "trust" && phase != "fallback" {
				return nil, invalid
			}
			continue
		}
		if !v.Valid(m, r.snap.Generation, id, roster, c.Entrant, c.FirstSlot, now) || !v.Approved && phase != "fallback" {
			return nil, invalid
		}
	}
	q := r.action("")
	q.JoinGeneration = c.Generation
	if phase == "fallback" {
		return nil, nil
	}
	if p.consent == nil || p.consent.Approved != vote {
		v := group.JoinConsent{Base: r.snap.Generation, FirstSlot: c.FirstSlot, Entrant: c.Entrant, GroupID: id, Roster: roster, Identity: r.join.Identity, Version: e.account.SocialHead.Version, Expires: now.Unix() + 90, Approved: vote}
		v.Signature = e.account.Active.sign(v.Message())
		p.consent = &v
	}
	if v, ok := c.Consents[r.join.Identity]; !ok || v != *p.consent {
		q.Operation = "admit_consent"
		q.Consent = p.consent
		return &q, nil
	}
	if !vote || phase == "trust" || phase == "finishing_rotation" {
		return nil, nil
	}
	if resident && r.snap.Rotation != nil {
		return nil, nil
	}
	p.consents = c.Consents
	prefix := ""
	if resident {
		prefix = "staged_"
	}
	v := &p.round
	if phase == "collecting" {
		if c.Members[own].KeyPackage != "" {
			return nil, nil
		}
		if v.pkg == "" {
			var out struct {
				Package string `json:"key_package"`
			}
			if err = r.n.request(obj{"operation": prefix + "key_package"}, &out); err != nil {
				return nil, err
			}
			v.pkg, v.group, v.started = out.Package, id, ticks()
		}
		data, err := base64.StdEncoding.Strict().DecodeString(v.pkg)
		if err != nil {
			return nil, err
		}
		offer := identity.RoundProof{GroupID: id, PolicyHash: r.policy.Hash(), RosterHash: roster, KeyPackageHash: identity.Hash(data)}
		if offer.Signature, err = r.sign(offer.Message()); err != nil {
			return nil, err
		}
		q.Operation, q.Offer, q.KeyPackage = "admit_package", &offer, v.pkg
		return &q, nil
	}
	if phase == "welcoming" && c.Leader != r.join.Identity {
		return nil, nil
	}
	if v.confirmation == "" {
		args := obj{"operation": "approve", "group_id": id, "members": c.Members, "authorization_hash": e.authHash(roots)}
		if err = r.n.request(args, nil); err != nil {
			return nil, err
		}
		delete(args, "authorization_hash")
		args["key_epoch"] = 0
		if phase == "welcoming" {
			args["operation"] = prefix + "create"
		} else {
			args["operation"] = prefix + "join"
			args["welcome"] = c.Welcome
		}
		var out struct{ Confirmation, Welcome string }
		v.born = ticks()
		if err = r.n.request(args, &out); err != nil {
			return nil, err
		}
		v.confirmation, v.welcome = out.Confirmation, out.Welcome
	}
	if phase == "welcoming" {
		q.Operation, q.Confirmation, q.Welcome = "admit_publish", v.confirmation, v.welcome
		return &q, nil
	}
	if c.Confirmation != v.confirmation {
		return nil, invalid
	}
	if !v.staged {
		if v.nativeDeadline, err = r.n.keyDeadline(resident); err != nil {
			return nil, err
		}
		if p.keys, err = readSenderKeys(r.n, ids, resident); err != nil {
			return nil, err
		}
		v.staged = true
	}
	if c.Members[own].Ready == nil {
		ready := identity.ReadyProof{GroupID: id, PolicyHash: r.policy.Hash(), RosterHash: roster, Confirmation: v.confirmation}
		if ready.Signature, err = r.sign(ready.Message()); err != nil {
			return nil, err
		}
		q.Operation, q.Ready, q.Confirmation = "admit_ack", &ready, v.confirmation
		r.expectedJoin.Store(c.Generation)
		return &q, nil
	}
	if !resident && phase == "ready" {
		q.Operation = "admit_commit"
		return &q, nil
	}
	return nil, nil
}

func (r *activeRoom) acceptPrepared(s group.Snapshot, roster string) error {
	p := r.prepared
	if s.KeyEpoch != 0 || !p.round.staged || p.keys == nil || p.group != groupID(s) || p.roster != roster || s.FirstSlot != p.slot || s.Confirmation != p.round.confirmation || len(s.Members) != len(p.consents) {
		return invalid
	}
	now := time.Now()
	var keys []string
	for _, m := range s.Members {
		c := p.consents[m.Identity]
		if !c.Approved || !c.Valid(m, p.base, p.group, roster, p.entrant, p.slot, now) {
			return invalid
		}
		keys = append(keys, m.Binding.Device.LeafKey())
	}
	if p.resident {
		r.previousMembers = r.snap.Members
		if err := r.n.request(obj{"operation": "activate_staged", "group_id": p.group}, nil); err != nil {
			return err
		}
	}
	m := r.media
	r.pulses.mu.Lock()
	m.mu.Lock()
	r.pulses.lease = nil
	m.nextGroup = keySlot{group: p.group, roster: roster, keys: p.keys}
	m.mu.Unlock()
	r.pulses.mu.Unlock()
	r.roster = trustRoster(s.Members)
	r.statements = make(map[string]trustStatement, len(s.Members))
	for _, member := range s.Members {
		c := p.consents[member.Identity]
		r.statements[member.Identity] = trustStatement{Roster: r.roster, Version: c.Version, Keys: keys, expires: c.Expires}
	}
	r.broadcastAt = ticks()
	r.current = p.round
	r.current.activated = true
	r.candidate = round{}
	r.epoch = 0
	r.installed = p.group
	r.prepared = nil
	return nil
}
