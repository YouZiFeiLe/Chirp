package main

import (
	"crypto/ed25519"
	"encoding/json"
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

func TestAuthorizationDPAPICheckpoints(t *testing.T) {
	h := newExampleHistory()
	one, two, three := h.full(t, 1).checkpoint(), h.full(t, 2).checkpoint(), h.full(t, 3).checkpoint()
	root, origin := h.req.Roots[0], h.req.Origin
	dir := t.TempDir()
	v, err := loadVault(dir)
	ok(t, err)
	v.Accounts[origin+"|owner"] = &storedAccount{Active: h.key, Heads: map[string]checkpoint{root: two}, SocialHead: h.full(t, 2).socialHead}
	v.Accounts[origin+"|other"] = &storedAccount{Heads: map[string]checkpoint{root: one}}
	v.Accounts[origin+"|empty"] = &storedAccount{Heads: map[string]checkpoint{root: {}}}
	v.Accounts["https://elsewhere.test:443|owner"] = &storedAccount{Heads: map[string]checkpoint{root: three}}
	ok(t, v.save())
	v, err = loadVault(dir)
	ok(t, err)
	pins, err := v.knownHead(origin, root)
	ok(t, err)
	if pins.head != two || pins.versions[1] != one || len(pins.versions) != 3 {
		t.Fatal("lost a cross-account checkpoint or mixed origins")
	}
	check := func(records []authorization.Record) (*verified, error) {
		return verifyHistory(h.req, snapshotAccount{Root: root, Records: records}, h.at+5, pins, nil, "owner")
	}
	state, err := check(h.records)
	ok(t, err)
	for _, index := range []int{0, 1} {
		retimed := slices.Clone(h.records)
		retimed[index].AcceptedAt--
		if _, err := check(retimed); err == nil {
			t.Fatal("restart accepted a changed acceptance time", index)
		}
	}
	v.Accounts[origin+"|owner"].pin(root, state.checkpoint())
	pins, err = v.knownHead(origin, root)
	ok(t, err)
	if pins.head != three || !state.canResume(pins) {
		t.Fatal("matching checkpoints prevented an incremental read")
	}
	for _, conflict := range []checkpoint{
		{Version: 1, Hash: two.Hash, Receipt: one.Receipt},
		{Version: 1, Hash: one.Hash, Receipt: two.Receipt},
		{Version: 1, Hash: one.Hash},
	} {
		pins.versions[1] = conflict
		if _, err := check(h.records); err == nil || state.canResume(pins) {
			t.Fatal("full or incremental read ignored a lower checkpoint")
		}
		v.Accounts[origin+"|conflict"] = &storedAccount{Heads: map[string]checkpoint{root: conflict}}
		if _, err := v.knownHead(origin, root); err == nil {
			t.Fatal("accounts disagreed at the same version")
		}
	}
}

func TestVaultRejectsUnsupportedRecordsWithoutRewriting(t *testing.T) {
	h := newExampleHistory()
	root, head := h.req.Roots[0], h.full(t, 1).checkpoint()
	for name, account := range map[string]obj{
		"missing receipt":    {"Heads": obj{root: obj{"Version": 1, "Hash": head.Hash}}},
		"invalid receipt":    {"Heads": obj{root: checkpoint{Version: 1, Hash: head.Hash, Receipt: "bad"}}},
		"invalid empty head": {"Heads": obj{root: checkpoint{Receipt: head.Receipt}}},
		"account bans":       {"Blacklist": []obj{{"Kind": "device", "Subject": h.key.Device.LeafKey()}}},
		"unbound backup":     {"Backup": []byte{1}, "Candidate": h.key},
		"unexported backup":  {"Backup": []byte{1}, "BackupRoot": root, "BackupConfirmed": true},
	} {
		t.Run(name, func(t *testing.T) {
			plain, err := json.Marshal(obj{"Accounts": obj{
				h.req.Origin + "|owner": obj{"Heads": obj{root: head}, "Active": h.key, "Denied": obj{h.key.Device.LeafKey(): true}},
				h.req.Origin + "|other": account,
			}})
			ok(t, err)
			sealed, err := protect(plain, true)
			ok(t, err)
			dir := t.TempDir()
			path := filepath.Join(dir, "identities.v5")
			ok(t, os.WriteFile(path, sealed, 0600))
			v := openIdentityVault(dir)
			if !v.unavailable || v.save() == nil {
				t.Fatal("unsupported store became writable")
			}
			after, err := os.ReadFile(path)
			ok(t, err)
			if !slices.Equal(after, sealed) {
				t.Fatal("opening an unsupported store changed the file")
			}
		})
	}
}
