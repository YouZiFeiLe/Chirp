package group

import (
	"crypto/ed25519"
	"encoding/base64"
	"errors"
	"slices"
	"testing"
	"time"

	v5 "gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

func TestCandidateConsentIsBoundToOneAttemptAndCannotGrantMedia(t *testing.T) {
	h := newHub(store.DefaultRoomID, DefaultPolicy(), testOrigin, nil)
	now := time.Now()
	h.now = func() time.Time { return now }
	a, b, c := peer("alice"), peer("bob"), peer("carol")
	base := complete(t, h, a, b)
	policy := *h.identityPolicy
	devices := map[string]testidentity.Client{}
	bindings := map[string]v5.EntryBinding{}
	for _, p := range []hubPeer{a, b, c} {
		id := p.identity()
		d := testidentity.New(id)
		binding := d.Binding(policy, id, base64.StdEncoding.EncodeToString(p.key))
		devices[id], bindings[id] = d, binding
		if live := h.members[id]; live != nil {
			live.Binding = &binding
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
	if ids := h.identities(); len(ids) != 2 || slices.Contains(ids, c.identity()) {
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
	h.removeLogin(c.member.ParticipantIdentity())
	if h.pending != nil || h.generation != base.Generation || h.snapshotLocked(b.identity(), now).LeaseMS <= 0 {
		t.Fatal("canceling the applicant disturbed the original group")
	}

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
	renew := roundRequest(base, "lease")
	renew.Revision, renew.Confirmation, renew.KeyEpoch = base.Revision, base.Confirmation, base.KeyEpoch
	if pulse := apply(t, h, a, renew); pulse.LeaseMS != 400 || pulse.Join != nil || pulse.Members != nil {
		t.Fatal("renewal lost its cutoff or returned the candidate roster")
	}
	now = now.Add(401 * time.Millisecond)
	h.expireLocked(now)
	if h.pending != nil || h.snapshotLocked(a.identity(), now).LeaseMS != 0 {
		t.Fatal("expired predecessor or candidate retained authority")
	}
}

func TestPromotionRequiresSuccessfulReservationCommit(t *testing.T) {
	for _, tc := range []struct {
		name string
		err  error
	}{
		{"committed", nil},
		{"reservation expired", store.ErrAdmissionChanged},
		{"maintenance started", store.ErrMaintenance},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := newHub("friends", DefaultPolicy(), testOrigin, nil)
			var peers [2]hubPeer
			var devices [2]testidentity.Client
			var keys [2]ed25519.PrivateKey
			var bindings [2]v5.EntryBinding
			for i, name := range []string{"alice", "bob"} {
				key, private, err := ed25519.GenerateKey(nil)
				if err != nil {
					t.Fatal(err)
				}
				peers[i] = hubPeer{member: store.Member{ID: name, LoginID: "login_1", Enabled: true}, key: key}
				keys[i], devices[i] = private, testidentity.New(name)
				bindings[i] = devices[i].Binding(*h.identityPolicy, peers[i].identity(), base64.StdEncoding.EncodeToString(key))
			}
			alice, bob := peers[0], peers[1]
			base := complete(t, h, alice)
			h.members[alice.identity()].Binding = &bindings[0]
			commits := 0
			commit := func(residents []string) error {
				commits++
				if !slices.Equal(residents, []string{alice.identity()}) {
					t.Fatal("wrong set of active entries", residents)
				}
				return tc.err
			}
			send := func(peer hubPeer, r Request) Snapshot {
				t.Helper()
				s, err := h.applyAdmission(peer.member, peer.key, randomID(), r, commit)
				if err != nil {
					t.Fatal(r.Operation, err)
				}
				return s
			}
			prepare := roundRequest(base, "admit_prepare")
			prepare.SmoothJoin, prepare.SmoothRotation, prepare.Binding = true, true, &bindings[1]
			target := send(bob, prepare).Join
			if target == nil || target.Phase != "trust" {
				t.Fatal("missing candidate", target)
			}
			action := func(op string) Request {
				r := roundRequest(base, "admit_"+op)
				r.JoinGeneration = target.Generation
				return r
			}
			groupID, roster := h.pending.group, v5.RosterHash(bindings[:])
			for i, p := range peers {
				r := action("consent")
				r.Consent = &JoinConsent{Base: base.Generation, FirstSlot: target.FirstSlot, Entrant: bob.identity(),
					GroupID: groupID, Roster: roster, Identity: p.identity(), Expires: time.Now().Unix() + 90, Approved: true}
				r.Consent.Signature = v5.Sign(devices[i].Key, r.Consent.Message())
				send(p, r)
			}
			for i, p := range peers {
				r := action("package")
				r.KeyPackage = publicBlob(128)
				r.Offer = &v5.RoundProof{GroupID: groupID, PolicyHash: h.identityPolicy.Hash(), RosterHash: roster, KeyPackageHash: v5.Hash(make([]byte, 128))}
				r.Offer.Signature = v5.Sign(keys[i], r.Offer.Message())
				send(p, r)
			}
			publish := action("publish")
			publish.Welcome, publish.Confirmation = publicBlob(512), publicBlob(32)
			send(alice, publish)
			for i, p := range peers {
				r := action("ack")
				r.Confirmation = publish.Confirmation
				r.Ready = &v5.ReadyProof{GroupID: groupID, PolicyHash: h.identityPolicy.Hash(), RosterHash: roster, Confirmation: r.Confirmation}
				r.Ready.Signature = v5.Sign(keys[i], r.Ready.Message())
				send(p, r)
			}
			state, err := h.applyAdmission(bob.member, bob.key, randomID(), action("commit"), commit)
			if commits != 1 || !errors.Is(err, tc.err) || h.pending != nil {
				t.Fatal("unexpected commit result", commits, err)
			}
			if err != nil {
				if h.totals.joinsCommitted.Load() != 0 {
					t.Fatal("failed commit counted as a successful join")
				}
				current := apply(t, h, alice, roundRequest(base, "snapshot"))
				if current.Generation != base.Generation || len(current.Members) != 1 || current.LeaseMS <= 0 {
					t.Fatal("failed reservation disturbed current authority")
				}
				return
			}
			if state.JoinStatus != "committed" || state.Generation != target.Generation || state.JoinSource != base.Generation ||
				state.Phase != "ready" || state.LeaseMS <= 0 || len(state.Members) != 2 {
				t.Fatal("incomplete promotion")
			}
			old := apply(t, h, alice, roundRequest(base, "lease"))
			if old.LeaseMS != 0 || old.Generation != state.Generation || old.JoinSource != base.Generation || old.Members != nil {
				t.Fatal("superseded generation must only report promotion")
			}
			pub := base64.StdEncoding.EncodeToString(alice.key)
			event, _, ok := h.watch(alice.identity(), pub, state.SessionID)
			if !ok || event.Generation != state.Generation || event.JoinSource != base.Generation {
				t.Fatal("missing promotion hint")
			}
			for _, op := range []string{"commit", "status"} {
				retry := send(bob, action(op))
				if retry.JoinStatus != "committed" || retry.Generation != state.Generation || commits != 1 {
					t.Fatal("retry changed the committed admission", op)
				}
			}
			if _, err := h.applyAdmission(bob.member, bob.key, randomID(), prepare, commit); !errors.Is(err, store.ErrAdmissionChanged) {
				t.Fatal("late prepare reused a committed entry", err)
			}
			if h.totals.joinsCommitted.Load() != 1 {
				t.Fatal("idempotent retries changed the committed join count")
			}
			h.reconcile(nil, false)
			event, _, ok = h.watch(alice.identity(), pub, state.SessionID)
			if !ok || event.Generation != 0 || event.JoinSource != 0 {
				t.Fatal("suspended stream advertised promotion")
			}
		})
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
