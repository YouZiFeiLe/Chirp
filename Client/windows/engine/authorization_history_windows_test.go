package main

import (
	"crypto/ed25519"
	"encoding/json"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/authorization"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
)

func TestAuthorizationReceiptVectors(t *testing.T) {
	first := nextReceipt("", "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=", 1700000000)
	second := nextReceipt(first, "ICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8=", 1700000001)
	if first != "ViuGgjSVoK+Aj1FPYzzDJj8nZ0C0xE78xp1kWgM/Vls=" || second != "x55MwOP47cTIRGiSg6PV4uLAItjzrKa23WfOZvCsmTA=" {
		t.Fatal(first, second)
	}
}

type exampleHistory struct {
	req     authorization.SnapshotRequest
	key     *deviceKey
	records []authorization.Record
	at      int64
}

func newExampleHistory() exampleHistory {
	root := ed25519.NewKeyFromSeed(random(32))
	d := issueKey(root)
	origin := "https://fixture.test:443"
	req := authorization.SnapshotRequest{Roots: []string{d.Device.AccountKey}, Origin: origin, Device: &d.Device, Nonce: b64(random(32))}
	at := time.Now().Unix()
	var records []authorization.Record
	add := func(op string, s *identity.SocialEvent) {
		ev := authorization.Event{Origin: origin, Version: int64(len(records) + 1), Operation: op, Signer: d.Device, Social: s}
		if len(records) > 0 {
			ev.PreviousHash = records[len(records)-1].Event.Hash()
		}
		ev.Signature = d.sign(ev.Message())
		records = append(records, authorization.Record{Event: ev, AcceptedAt: at + ev.Version})
	}
	add("enroll", nil)
	friend := identity.SocialEvent{Origin: origin, AccountID: "owner", Version: 1, Operation: "friend", FriendID: "peer", FriendKey: b64(random(32)), Name: "Peer", Signer: d.Device}
	friend.Signature = d.sign(friend.Message())
	add("social", &friend)
	trust := friend
	trust.Version, trust.PreviousHash, trust.Operation, trust.DeviceKey = 2, friend.Hash(), "trust", b64(random(32))
	trust.Signature = d.sign(trust.Message())
	add("social", &trust)
	return exampleHistory{req, d, records, at}
}

func (h exampleHistory) full(t *testing.T, count int) *verified {
	t.Helper()
	v, err := verifyHistory(h.req, snapshotAccount{Root: h.req.Roots[0], Records: h.records[:count]}, h.at+int64(count), historyPins{}, nil, "owner")
	ok(t, err)
	return v
}

func TestAuthorizationChangesReplay(t *testing.T) {
	h := newExampleHistory()
	base, final := h.full(t, 2), h.full(t, 3)
	pins := historyPins{head: base.checkpoint(), versions: map[int64]checkpoint{2: base.checkpoint()}}
	change := func() snapshotAccount {
		from, to := base.cursor(), final.cursor()
		return snapshotAccount{Root: base.Root, Base: &from, Head: &to, Records: slices.Clone(h.records[2:])}
	}
	applied, err := verifyHistory(h.req, change(), final.issued, pins, base, "owner")
	ok(t, err)
	if applied.checkpoint() != final.checkpoint() || applied.socialHead != final.socialHead || len(applied.friends[0].Devices) != 1 {
		t.Fatal("suffix and full histories differ")
	}
	for _, tc := range []struct {
		name   string
		change func(*snapshotAccount)
	}{
		{"base version", func(a *snapshotAccount) { a.Base.Version-- }},
		{"base receipt", func(a *snapshotAccount) { a.Base.Receipt = final.receipt }},
		{"base view", func(a *snapshotAccount) { a.Base.Private = false }},
		{"head receipt", func(a *snapshotAccount) { a.Head.Receipt = base.receipt }},
		{"head view", func(a *snapshotAccount) { a.Head.Private = false }},
		{"head behind base", func(a *snapshotAccount) { a.Head.Version = 1 }},
		{"record quota", func(a *snapshotAccount) { a.Head.Version = authorization.MaxRecords + 1 }},
		{"truncated suffix", func(a *snapshotAccount) { a.Records = a.Records[:0] }},
		{"previous acceptance", func(a *snapshotAccount) { a.Records[0].AcceptedAt = base.acceptedAt - 1 }},
		{"zero acceptance", func(a *snapshotAccount) { a.Records[0].AcceptedAt = 0 }},
		{"future acceptance", func(a *snapshotAccount) { a.Records[0].AcceptedAt = final.issued + 1 }},
		{"event chain", func(a *snapshotAccount) { a.Records[0].Event.PreviousHash = "" }},
		{"redacted private suffix", func(a *snapshotAccount) {
			ev := &a.Records[0].Event
			ev.SocialHash, ev.Social = ev.Social.Hash(), nil
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			a := change()
			tc.change(&a)
			if _, err := verifyHistory(h.req, a, final.issued, pins, base, "owner"); err == nil {
				t.Fatal("invalid suffix accepted")
			}
			if len(base.Social) != 1 || len(base.friends[0].Devices) != 0 || base.acceptedAt != h.records[1].AcceptedAt {
				t.Fatal("failed suffix changed its published base")
			}
		})
	}
	full := snapshotAccount{Root: base.Root, Records: h.records[:2]}
	empty := change()
	*empty.Head, empty.Records = base.cursor(), []authorization.Record{}
	for _, a := range []snapshotAccount{full, empty} {
		if _, err := verifyHistory(h.req, a, base.issued-1, pins, base, "owner"); err == nil {
			t.Fatal("rolled back issuance time")
		}
	}
	if _, err := verifyHistory(h.req, empty, base.issued, pins, nil, "owner"); err == nil {
		t.Fatal("disk checkpoint alone authorized a suffix")
	}
	if _, err := verifyHistory(h.req, full, base.issued, pins, nil, "other"); err == nil {
		t.Fatal("accepted another member's private friend list")
	}
}

func TestAuthorizationPublicSocialChainAndExpiry(t *testing.T) {
	h := newExampleHistory()
	peer := h.req
	peer.Device = nil
	redacted := slices.Clone(h.records)
	for i := 1; i < len(redacted); i++ {
		ev := &redacted[i].Event
		ev.SocialHash, ev.Social = ev.Social.Hash(), nil
	}
	a := snapshotAccount{Root: h.req.Roots[0], Records: redacted[:2]}
	v, err := verifyHistory(peer, a, h.at+2, historyPins{}, nil, "")
	ok(t, err)
	base, head := v.cursor(), h.full(t, 3).cursor()
	head.Private = false
	pins := historyPins{head: v.checkpoint(), versions: map[int64]checkpoint{2: v.checkpoint()}}
	change := snapshotAccount{Root: a.Root, Base: &base, Head: &head, Records: redacted[2:]}
	public, err := verifyHistory(peer, change, h.at+3, pins, v, "")
	ok(t, err)
	if public.private || public.socialHead.Version != 2 || public.socialHead.Hash != h.records[2].Event.Social.Hash() || len(public.Social) != 0 || len(public.friends) != 0 {
		t.Fatal("public history lost its signed social chain or retained friend bodies")
	}
	change.Records = h.records[2:]
	if _, err = verifyHistory(peer, change, h.at+3, pins, v, ""); err == nil {
		t.Fatal("accepted private bodies in a public suffix")
	}
	change.Records = redacted[2:]
	if _, err = verifyHistory(h.req, change, h.at+3, pins, v, "owner"); err == nil {
		t.Fatal("accepted changes across a reader view transition")
	}
	a.Records = redacted
	expiry := h.key.Device.Certificates[0].NotAfter
	expired, err := verifyHistory(h.req, a, expiry, historyPins{}, nil, "owner")
	ok(t, err)
	if expired.private || expired.Revoked[h.key.Device.LeafKey()] {
		t.Fatal("ordinary certificate expiry granted private access or created a revocation")
	}
}

func TestAuthorizationSuffixQuotasAndDeviceIsolation(t *testing.T) {
	h := newExampleHistory()
	// A new leaf directly certified by the same account root.
	root := ed25519.NewKeyFromSeed(random(32))
	issuer, second := issueKey(root), issueKey(root)
	h.req.Device, h.req.Roots = &issuer.Device, []string{issuer.Device.AccountKey}
	enroll := authorization.Event{Origin: h.req.Origin, Version: 1, Operation: "enroll", Signer: issuer.Device}
	enroll.Signature = issuer.sign(enroll.Message())
	h.records = []authorization.Record{{Event: enroll, AcceptedAt: h.at + 1}}
	base := h.full(t, 1)
	event := func(v *verified, signer *deviceKey, op, target string) authorization.Record {
		ev := authorization.Event{Origin: h.req.Origin, Version: v.Version + 1, PreviousHash: v.Head, Signer: signer.Device, Operation: op, TargetKey: target}
		ev.Signature = signer.sign(ev.Message())
		return authorization.Record{Event: ev, AcceptedAt: h.at + 2}
	}
	appendAndCheck := func(v *verified, r authorization.Record, receipt string) error {
		cp := v.checkpoint()
		pins := historyPins{head: cp, versions: map[int64]checkpoint{cp.Version: cp}}
		from, to := v.cursor(), v.cursor()
		to.Version++
		to.Receipt = receipt
		_, err := verifyHistory(h.req, snapshotAccount{Root: v.Root, Base: &from, Head: &to, Records: []authorization.Record{r}}, h.at+3, pins, v, "owner")
		return err
	}
	for _, r := range []authorization.Record{event(base, second, "enroll", ""), event(base, issuer, "revoke", issuer.Device.LeafKey())} {
		if appendAndCheck(base, r, base.receipt) == nil || len(base.Devices) != 1 || len(base.Revoked) != 0 {
			t.Fatal("rejected suffix mutated shared device maps")
		}
	}
	full := base.clone()
	for len(full.Devices) < authorization.MaxDevices {
		full.Devices[b64(random(32))] = issuer.Device
	}
	ordinary := base.clone()
	ordinary.Version = authorization.MaxOrdinaryRecords
	maximum := base.clone()
	maximum.Version = authorization.MaxRecords
	for _, v := range []*verified{full, ordinary, maximum} {
		r := event(v, second, "enroll", "")
		if appendAndCheck(v, r, nextReceipt(v.receipt, r.Event.Hash(), r.AcceptedAt)) == nil {
			t.Fatal("accepted a suffix beyond the device or version quota")
		}
	}
	r := event(ordinary, issuer, "revoke", issuer.Device.LeafKey())
	// Revocation after the ordinary quota is still admissible. Its reader must
	// switch to a signed full response, so verify the transition itself here.
	ok(t, ordinary.apply(h.req.Origin, "owner", r, h.at+3))
	if !ordinary.Revoked[issuer.Device.LeafKey()] {
		t.Fatal("ordinary quota prevented revocation")
	}
}

func TestAuthorizationLegacyDPAPICheckpoints(t *testing.T) {
	h := newExampleHistory()
	one, two, three := h.full(t, 1).checkpoint(), h.full(t, 2).checkpoint(), h.full(t, 3).checkpoint()
	root := h.req.Roots[0]
	// Write the exact old JSON shape, then load it through Windows DPAPI.
	origin := h.req.Origin
	accounts := obj{
		origin + "|old":                  obj{"Heads": obj{root: obj{"Version": two.Version, "Hash": two.Hash}}, "Active": h.key},
		origin + "|other":                obj{"Heads": obj{root: one}},
		"https://elsewhere.test:443|old": obj{"Heads": obj{root: three}},
	}
	plain, err := json.Marshal(obj{"Accounts": accounts})
	ok(t, err)
	sealed, err := protect(plain, true)
	ok(t, err)
	dir := t.TempDir()
	ok(t, os.WriteFile(filepath.Join(dir, "identities.v5"), sealed, 0600))
	vault, err := loadVault(dir)
	ok(t, err)
	p, err := vault.knownHead(origin, root)
	ok(t, err)
	if p.head.Version != 2 || p.head.Receipt != "" || p.versions[1] != one {
		t.Fatal("lost a cross-account constraint or mixed origins")
	}
	check := func(records []authorization.Record, pins historyPins) (*verified, error) {
		return verifyHistory(h.req, snapshotAccount{Root: root, Records: records}, h.at+5, pins, nil, "owner")
	}
	retimed := slices.Clone(h.records)
	retimed[0].AcceptedAt--
	if _, err := check(retimed, p); err == nil {
		t.Fatal("higher legacy event hash hid a changed acceptance time at the lower checkpoint")
	}
	wrong := p
	wrong.versions = maps.Clone(p.versions)
	wrong.versions[2] = checkpoint{Version: 2, Hash: three.Hash}
	if _, err := check(h.records, wrong); err == nil {
		t.Fatal("lost legacy event hash at the original version")
	}
	upgraded, err := check(h.records, p)
	ok(t, err)
	vault.Accounts[origin+"|old"].pin(root, upgraded.checkpoint())
	ok(t, vault.save())
	reopened, err := loadVault(dir)
	ok(t, err)
	p, err = reopened.knownHead(origin, root)
	ok(t, err)
	if p.head != three || reopened.Accounts[origin+"|old"].Active.Device.Hash() != h.key.Device.Hash() {
		t.Fatal("DPAPI upgrade lost the receipt or replaced the existing identity")
	}
	retimed = slices.Clone(h.records)
	retimed[1].AcceptedAt--
	if _, err := check(retimed, p); err == nil {
		t.Fatal("restart accepted the same events with different times")
	}
	legacy := three
	legacy.Receipt = ""
	reopened.Accounts[origin+"|legacy"] = &storedAccount{Heads: map[string]checkpoint{root: legacy}}
	for range 30 {
		merged, err := reopened.knownHead(origin, root)
		ok(t, err)
		if merged.head != three {
			t.Fatal("legacy checkpoint displaced the receipt")
		}
	}
	for _, conflict := range []checkpoint{{Version: 1, Hash: two.Hash}, {Version: 1, Hash: one.Hash, Receipt: two.Receipt}} {
		reopened.Accounts[origin+"|conflict"] = &storedAccount{Heads: map[string]checkpoint{root: conflict}}
		for range 30 {
			if _, err := reopened.knownHead(origin, root); err == nil {
				t.Fatal("map order hid a conflict at the lower version")
			}
		}
	}
}
