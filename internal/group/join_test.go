package group

import (
	"crypto/ed25519"
	"encoding/base64"
	"errors"
	v5 "gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
	"slices"
	"testing"
	"time"
)

func TestCandidateConsentIsBoundToOneAttemptAndCannotGrantMedia(t *testing.T) {
	h := NewHub(store.DefaultRoomID, DefaultPolicy())
	now := time.Now()
	h.now = func() time.Time { return now }
	a, b, c := peer("alice"), peer("bob"), peer("carol")
	base := complete(t, h, a, b)
	policy := v5.MutualRoom("https://chirp.example", h.roomID)
	h.setIdentityPolicy(policy)
	devices := map[string]testidentity.Client{}
	bindings := map[string]v5.EntryBinding{}
	for _, p := range []hubPeer{a, b, c} {
		id := p.identity()
		d := testidentity.New(id)
		binding := d.Binding(policy, id, base64.StdEncoding.EncodeToString(p.key))
		devices[id], bindings[id] = d, binding
		if live := h.members[id]; live != nil {
			live.Binding = &binding
			live.smoothJoin = true
			live.smoothRotation = true
		}
	}
	var commits int
	var generation uint64
	action := func(p hubPeer, op string, consent *JoinConsent) (Snapshot, error) {
		r := roundRequest(base, "admit_"+op)
		r.JoinGeneration = generation
		r.Consent = consent
		if op == "prepare" {
			binding := bindings[p.identity()]
			r.Binding = &binding
			r.SmoothJoin = true
			r.SmoothRotation = true
		}
		return h.applyAdmission(p.member, p.key, randomID(), r, func([]string) error { commits++; return nil })
	}
	start := func() *JoinCandidate {
		t.Helper()
		s, err := action(c, "prepare", nil)
		if err != nil || s.JoinStatus != "pending" || s.Join == nil || s.Join.Phase != "trust" {
			t.Fatalf("candidate: %s %v", s.JoinStatus, err)
		}
		generation = s.Join.Generation
		return s.Join
	}
	target := start()
	if ids := h.Identities(); len(ids) != 2 || slices.Contains(ids, c.identity()) {
		t.Fatal("directory exposed a candidate", ids)
	}
	if s := h.snapshotLocked(a.identity(), now); s.Generation != base.Generation || s.Revision != base.Revision || s.LeaseMS <= 0 || len(s.Members) != 2 {
		t.Fatal("candidate changed current authority")
	}
	if s := h.snapshotLocked(c.identity(), now); s.LeaseMS != 0 || s.Welcome != "" || s.Join != nil {
		t.Fatal("candidate obtained old group material")
	}
	if _, err := action(c, "commit", nil); !errors.Is(err, ErrConflict) || commits != 0 {
		t.Fatal("committed without full receipts", err)
	}
	p := h.pending
	consent := JoinConsent{Base: base.Generation, FirstSlot: target.FirstSlot, Entrant: c.identity(), GroupID: p.group, Roster: p.roster, Identity: a.identity(), Version: 1, Expires: now.Unix() + 90, Approved: true}
	consent.Signature = v5.Sign(devices[a.identity()].Key, consent.Message())
	valid := func(v JoinConsent) bool {
		return v.Valid(h.members[a.identity()].Member, base.Generation, p.group, p.roster, c.identity(), target.FirstSlot, now)
	}
	if !valid(consent) {
		t.Fatal("valid consent rejected")
	}
	for _, change := range []func(*JoinConsent){func(v *JoinConsent) { v.Base++ }, func(v *JoinConsent) { v.FirstSlot ^= 1 }, func(v *JoinConsent) { v.Roster += "x" }, func(v *JoinConsent) { v.Entrant = b.identity() }, func(v *JoinConsent) { v.Approved = false }, func(v *JoinConsent) { v.Expires++ }, func(v *JoinConsent) { v.Identity = b.identity() }, func(v *JoinConsent) { v.Version++ }} {
		bad := consent
		change(&bad)
		if valid(bad) {
			t.Fatal("accepted modified consent")
		}
	}
	if _, err := action(a, "consent", &consent); err != nil {
		t.Fatal(err)
	}
	if _, err := action(b, "package", nil); !errors.Is(err, ErrConflict) {
		t.Fatal("accepted key material without unanimous consent", err)
	}
	if _, err := action(b, "cancel", nil); !errors.Is(err, ErrConflict) {
		t.Fatal("accepted entrant-only operation", err)
	}
	denied := consent
	denied.Identity = b.identity()
	denied.Approved = false
	denied.Signature = v5.Sign(devices[b.identity()].Key, denied.Message())
	if s, err := action(b, "consent", &denied); err != nil || s.Join.Phase != "fallback" {
		t.Fatal("missing directed trust did not request ordinary admission", err)
	}
	if s, err := action(c, "cancel", nil); err != nil || s.JoinStatus != "aborted" {
		t.Fatal("cancel failed", err)
	}
	if start().Generation <= target.Generation {
		t.Fatal("reused an aborted generation")
	}
	if _, err := action(a, "consent", &consent); !errors.Is(err, ErrConflict) {
		t.Fatal("replayed a canceled attempt", err)
	}
	h.RemoveLogin(c.member.ParticipantIdentity())
	if h.pending != nil || h.generation != base.Generation || h.snapshotLocked(b.identity(), now).LeaseMS <= 0 {
		t.Fatal("canceling the applicant disturbed the original group")
	}
	h.members[b.identity()].smoothJoin = false
	if s, err := action(c, "prepare", nil); err != nil || s.JoinStatus != "fallback" || s.Join != nil {
		t.Fatal("incapable incumbent did not retain legacy path", err)
	}

	h.members[b.identity()].smoothJoin = true
	now = h.readyAt.Add(h.policy.Rotation - 5*time.Second)
	for _, m := range h.members {
		m.lastSeen = now
	}
	h.expireLocked(now)
	if h.rotation == nil {
		t.Fatal("no scheduled rotation to preempt")
	}
	start()
	if h.rotation != nil || h.generation != base.Generation {
		t.Fatal("join failed to supersede only the unactivated routine candidate")
	}
	now = h.readyAt.Add(h.policy.Rotation + h.policy.Lease - 400*time.Millisecond)
	for _, m := range h.members {
		m.lastSeen = now
	}
	if lease := h.snapshotLocked(a.identity(), now).LeaseMS; lease != 400 {
		t.Fatalf("old authorization extended to %d ms", lease)
	}
	now = now.Add(401 * time.Millisecond)
	h.expireLocked(now)
	if h.pending != nil || h.snapshotLocked(a.identity(), now).LeaseMS != 0 {
		t.Fatal("expired predecessor or candidate retained authority")
	}
}

func TestJoinConsentInteropVector(t *testing.T) {
	seed := make([]byte, ed25519.SeedSize)
	for i := range seed {
		seed[i] = byte(i)
	}
	c := JoinConsent{Base: 41, GroupID: "lobby/server/session/42", Roster: v5.Hash([]byte("roster")), Entrant: "c.login.entry", FirstSlot: 1, Identity: "a.login.entry", Version: 9, Expires: 2000000000, Approved: true}
	msg := c.Message()
	if v5.Hash(msg) != "3M/GLSIQE0K2rxR4G7PMfJexKiCDSVZGntZmmwq43+U=" || v5.Sign(ed25519.NewKeyFromSeed(seed), msg) != "8DMEYwG5a18ogOHF5AtVcQR43ph4byxmt2eUPby7HWF3GCe49Mg64i2F7F68ISdyTDm3W6CYQwuqAYwVKmlGCQ==" {
		t.Fatal("cross-platform field encoding changed")
	}
}
