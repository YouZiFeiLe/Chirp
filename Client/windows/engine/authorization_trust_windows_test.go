package main

import (
	"bytes"
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/authorization"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
)

// TestMain sets the working directory to the checkout for both Go and the packaged test runner.
const testTrustResources = "Client/apple/Shared/Resources"

// Opt-in integration fixture for testing an unmodified package from this checkout.
func testBundledSigner(t *testing.T) ed25519.PrivateKey {
	t.Helper()
	data, err := os.ReadFile("deploy/authorization-key.default")
	ok(t, err)
	defer clear(data)
	seed, valid := identity.Bytes(string(data), ed25519.SeedSize)
	if !valid {
		t.Fatal("invalid deployment test key")
	}
	defer clear(seed)
	key := ed25519.NewKeyFromSeed(seed)
	t.Cleanup(func() { clear(key) })
	pin, err := bundledAuthorizationKey(testTrustResources)
	ok(t, err)
	if b64(key.Public().(ed25519.PublicKey)) != pin {
		t.Fatal("the bundled-key UI fixture requires a matching deployment key")
	}
	return key
}

func TestAuthorizationSignedBatchShape(t *testing.T) {
	key, signer, err := ed25519.GenerateKey(nil)
	ok(t, err)
	roots := []string{b64(random(32)), b64(random(32))}
	req := authorization.SnapshotRequest{Origin: "https://fixture.test:443", Nonce: b64(random(32)), Roots: roots}
	account := func(root string) snapshotAccount {
		return snapshotAccount{Root: root, Base: &historyCursor{}, Head: &historyCursor{}, Records: []authorization.Record{}}
	}
	body := func() snapshotBody {
		return snapshotBody{Protocol: 5, Origin: req.Origin, Nonce: req.Nonce, IssuedAt: 1, Accounts: []snapshotAccount{account(roots[0]), account(roots[1])}}
	}
	seal := func(data []byte) snapshotEnvelope {
		return snapshotEnvelope{Kind: json.RawMessage(`"changes"`), Payload: b64(data), Signature: identity.Sign(signer, identity.Message("Chirp authorization changes v5", req.Origin, req.Nonce, identity.Hash(data)))}
	}
	check := func(env snapshotEnvelope, cursors bool) error {
		_, err := verifiedSnapshot(env, b64(key), req, cursors)
		return err
	}
	raw, err := json.Marshal(body())
	ok(t, err)
	env := seal(raw)
	ok(t, check(env, true))
	if check(env, false) == nil {
		t.Fatal("accepted unsolicited changes")
	}
	for _, kind := range []string{`"other"`, `""`, `null`, `0`} {
		altered := env
		altered.Kind = json.RawMessage(kind)
		if check(altered, true) == nil {
			t.Fatal("accepted envelope kind", kind)
		}
	}
	wrongDomain := env
	wrongDomain.Signature = identity.Sign(signer, authorization.SnapshotMessage(req.Origin, req.Nonce, raw))
	if check(wrongDomain, true) == nil {
		t.Fatal("accepted a full snapshot signature as changes")
	}
	for _, tc := range []struct {
		name   string
		change func(*snapshotBody)
	}{
		{"protocol", func(b *snapshotBody) { b.Protocol = 4 }},
		{"origin", func(b *snapshotBody) { b.Origin = "https://other.test:443" }},
		{"nonce", func(b *snapshotBody) { b.Nonce = b64(random(32)) }},
		{"issuance", func(b *snapshotBody) { b.IssuedAt = 0 }},
		{"duplicate root", func(b *snapshotBody) { b.Accounts[1].Root = roots[0] }},
		{"missing root", func(b *snapshotBody) { b.Accounts = b.Accounts[:1] }},
		{"wrong root", func(b *snapshotBody) { b.Accounts[1].Root = b64(random(32)) }},
		{"missing base", func(b *snapshotBody) { b.Accounts[0].Base = nil }},
		{"missing head", func(b *snapshotBody) { b.Accounts[0].Head = nil }},
		{"missing records", func(b *snapshotBody) { b.Accounts[0].Records = nil }},
		{"invalid cursor digest", func(b *snapshotBody) { b.Accounts[0].Base.Version = 1 }},
	} {
		t.Run(tc.name, func(t *testing.T) {
			b := body()
			tc.change(&b)
			raw, err := json.Marshal(b)
			ok(t, err)
			if check(seal(raw), true) == nil {
				t.Fatal("invalid signed batch accepted")
			}
		})
	}
	for _, field := range []string{`"version":0,`, `"receipt":"",`, `,"private":false`} {
		if check(seal(bytes.Replace(raw, []byte(field), nil, 1)), true) == nil {
			t.Fatal("missing cursor field", field)
		}
	}
	env.Payload = b64(make([]byte, (6<<20)+1))
	if check(env, true) == nil {
		t.Fatal("oversized payload accepted")
	}
}

func TestAuthorizationBatchFailureAndDeadline(t *testing.T) {
	requireNative(t)
	f := service(t, "ws://127.0.0.1:9000")
	e, _ := f.client(t)
	f.enroll(t, e, f.account(t, "Linden"), false)
	roots := []string{e.session.Device.AccountKey, b64(random(32)), b64(random(32))}
	ok(t, e.refreshAuth(f.ctx, roots, false))
	previous := e.auth.states[e.session.Device.AccountKey]
	pinned := e.account.Heads[e.session.Device.AccountKey]
	var code, batch atomic.Int32
	const path = "/authorization/v5/snapshot"
	next, _ := f.mux.Handler(&http.Request{URL: &url.URL{Path: path}})
	f.mux.HandleFunc(path, func(w http.ResponseWriter, r *http.Request) {
		if batch.Add(1) == 2 {
			switch mode := code.Load(); mode {
			case -1:
				time.Sleep(350 * time.Millisecond)
			case -2:
				w.Header().Set("Content-Type", "application/json")
				_, _ = w.Write(bytes.Repeat([]byte{' '}, (9<<20)+1))
				return
			case -3:
				conn, _, err := w.(http.Hijacker).Hijack()
				if err != nil {
					t.Error(err)
					return
				}
				_ = conn.Close()
				return
			default:
				w.WriteHeader(int(mode))
				return
			}
		}
		next.ServeHTTP(w, r)
	})
	for _, status := range []int32{204, 304, 409, 429, 503, -2, -3, -1} {
		batch.Store(0)
		code.Store(status)
		start := ticks()
		if status == -1 {
			start -= 59750
		}
		err := e.refreshAuthSnapshot(f.ctx, roots, false, start)
		if err == nil || (status == 409) != errors.Is(err, errHistoryChanged) || e.auth.until != 0 ||
			e.auth.states[e.session.Device.AccountKey] != previous || e.account.Heads[e.session.Device.AccountKey] != pinned {
			t.Fatalf("last batch status %d changed the published authorization: %v", status, err)
		}
	}
}

func TestAuthorizationReaderAndBatchScope(t *testing.T) {
	requireNative(t)
	f := service(t, "ws://127.0.0.1:9000")
	e, _ := f.client(t)
	account := f.account(t, "Rowan")
	backup := f.enroll(t, e, account, false)
	reads := observeHistory(t, f)
	other := b64(random(32))
	read := func(roots []string, want string) {
		t.Helper()
		ok(t, e.refreshAuth(f.ctx, roots, false))
		if got := <-reads; got.kind != want || (got.cursors != nil) != (want == "changes") {
			t.Fatal("unexpected request or response type", got.kind, got.cursors)
		}
	}
	read([]string{other}, "") // Only one of the two roots has a base.
	read([]string{other}, "changes")
	e.acceptLogin(e.session)
	read([]string{other}, "")
	read([]string{other}, "changes")
	// Changing a binding invalidates both roots, even when all on-disk heads match.
	for _, scope := range []verificationScope{
		{origin: "https://elsewhere.test:443", key: e.trustKey, device: e.session.Device.Hash()},
		{origin: f.origin, key: b64(random(32)), device: e.session.Device.Hash()},
		{origin: f.origin, key: e.trustKey, device: b64(random(32))},
	} {
		e.auth.scope = scope
		read([]string{other}, "")
	}
	reopened, err := loadVault(filepath.Dir(e.vault.path))
	ok(t, err)
	stored := reopened.Accounts[f.origin+"|"+e.session.Member.ID].Heads
	empty, exists := stored[other]
	if !reflect.DeepEqual(stored, e.account.Heads) || !exists || empty != (checkpoint{}) {
		t.Fatal("empty and nonempty roots did not retain their checkpoints")
	}
	newDevice, _ := f.client(t)
	f.exchange(t, newDevice, account, false)
	_, err = newDevice.recover(f.ctx, backup, password)
	ok(t, err)
	ok(t, newDevice.refreshAuth(f.ctx, []string{other}, true))
	unregistered, enrolled := <-reads, <-reads
	root := newDevice.session.Device.AccountKey
	if unregistered.cursors != nil || enrolled.kind != "" || len(enrolled.cursors) != 2 ||
		enrolled.cursors[root].Private || !newDevice.auth.states[root].private || newDevice.auth.states[other].private {
		t.Fatal("enrollment did not switch the two-root batch from public to private/full")
	}
}

func TestAuthorizationSignedFallbackAfterRestart(t *testing.T) {
	requireNative(t)
	_, signer, err := ed25519.GenerateKey(nil)
	ok(t, err)
	f := serviceWithAuthority(t, "ws://127.0.0.1:9000", signer)
	e, _ := f.client(t)
	f.enroll(t, e, f.account(t, "Poplar"), false)
	owner, device := e.session.Member.ID, e.account.Active
	root := device.Device.AccountKey
	previous := e.account.Heads[root]
	social := identity.SocialEvent{Origin: f.origin, AccountID: owner, Version: 1, Operation: "friend", FriendID: "peer", FriendKey: b64(random(32)), Signer: device.Device}
	social.Signature = device.sign(social.Message())
	ok(t, e.appendEvent(f.ctx, e.auth.states[root], "social", "", &social))

	path := e.vault.path
	e.vault, err = loadVault(filepath.Dir(path))
	ok(t, err)
	e.account = e.vault.Accounts[f.origin+"|"+owner]
	e.acceptLogin(e.session)
	var mode atomic.Int32
	const endpoint = "/authorization/v5/snapshot"
	full, _ := f.mux.Handler(&http.Request{URL: &url.URL{Path: endpoint}})
	f.mux.HandleFunc(endpoint, func(w http.ResponseWriter, r *http.Request) {
		r.Header.Del(cursorHeader)
		out := httptest.NewRecorder()
		full.ServeHTTP(out, r)
		var env authorization.Envelope
		var snap authorization.Snapshot
		if json.Unmarshal(out.Body.Bytes(), &env) != nil {
			t.Error("missing full envelope")
			return
		}
		raw, err := base64.StdEncoding.DecodeString(env.Payload)
		if err != nil || json.Unmarshal(raw, &snap) != nil {
			t.Error("invalid full payload")
			return
		}
		switch mode.Load() {
		case 1:
			// All event signatures and the higher head remain valid.
			snap.Accounts[0].Records[0].AcceptedAt--
		case 2:
			snap.IssuedAt = device.Device.Certificates[0].NotAfter
			for i := range snap.Accounts[0].Records {
				ev := &snap.Accounts[0].Records[i].Event
				if ev.Social != nil {
					ev.SocialHash, ev.Social = ev.Social.Hash(), nil
				}
			}
		}
		raw, err = json.Marshal(snap)
		if err != nil {
			t.Error(err)
			return
		}
		env.Payload = b64(raw)
		env.Signature = identity.Sign(signer, authorization.SnapshotMessage(snap.Origin, snap.Nonce, raw))
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(env)
	})
	mode.Store(1)
	if e.refreshAuth(f.ctx, nil, false) == nil || e.auth.until != 0 || e.account.Heads[root] != previous {
		t.Fatal("signed full history rewrote the acceptance time at the prior version")
	}
	mode.Store(0)
	e.vault.path = filepath.Join(t.TempDir(), "missing", "identities.v5")
	if e.refreshAuth(f.ctx, nil, false) == nil || e.auth.until != 0 || e.account.Heads[root] != previous || len(e.auth.friends) != 0 {
		t.Fatal("unsaved history was published")
	}
	e.vault.path = path
	ok(t, e.refreshAuth(f.ctx, nil, false))
	if e.account.Heads[root].Version != 2 || len(e.auth.friends) != 1 {
		t.Fatal("save retry lost the verified suffix")
	}
	if err := e.refreshAuth(f.ctx, nil, false); !errors.Is(err, invalid) || e.auth.until != 0 || e.account.Heads[root].Version != 2 {
		t.Fatal("an unchanged view accepted a full response that ignored the cursor", err)
	}
	mode.Store(2)
	if err = e.refreshAuth(f.ctx, nil, true); err == nil || e.auth.until != 0 || e.account.Denied[device.Device.LeafKey()] {
		t.Fatal("certificate expiry did not end authorization independently of permanent revocation", err)
	}
	reopened, err := loadVault(filepath.Dir(path))
	ok(t, err)
	if reopened.Accounts[f.origin+"|"+owner].Denied[device.Device.LeafKey()] {
		t.Fatal("expiry wrote a permanent deny marker")
	}
}

func TestBundledAuthorizationKey(t *testing.T) {
	dir := t.TempDir()
	original, err := bundledAuthorizationKey(testTrustResources)
	ok(t, err)
	if _, err := bundledAuthorizationKey(dir); err == nil {
		t.Fatal("missing resource accepted")
	}
	for _, value := range []string{
		"{}", `{"public_key":"` + strings.Repeat("!", 44) + `"}`,
		`{"public_key":"` + b64(make([]byte, 33)) + `"}`,
		`{"public_key":"` + original + `","url":"https://unused.test"}`,
		`{"public_key":"` + original + `","public_key":"` + original + `"}`,
		`{"public_key":"` + original + `"}{}`,
	} {
		ok(t, os.WriteFile(filepath.Join(dir, "AuthorizationTrust.json"), []byte(value), 0600))
		if _, err := bundledAuthorizationKey(dir); err == nil {
			t.Fatal("invalid resource accepted")
		}
	}
}

func TestAuthorityPinnedSnapshotAndAppend(t *testing.T) {
	requireNative(t)
	f := service(t, "ws://127.0.0.1:9000")
	e, _ := f.client(t)
	f.enroll(t, e, f.account(t, "PinFixture"), false)
	owner := e.session.Device.AccountKey
	before := e.account.Heads[owner]
	var mode atomic.Int32
	previous := []byte(nil)
	snapshot, _ := f.mux.Handler(&http.Request{URL: &url.URL{Path: "/authorization/v5/snapshot"}})
	f.mux.HandleFunc("/authorization/v5/snapshot", func(w http.ResponseWriter, r *http.Request) {
		out := httptest.NewRecorder()
		snapshot.ServeHTTP(out, r)
		body := out.Body.Bytes()
		status := out.Code
		switch mode.Load() {
		case 0:
			previous = bytes.Clone(body)
		case 1:
			body = previous
		case 2:
			var envelope authorization.Envelope
			if err := json.Unmarshal(body, &envelope); err != nil {
				t.Error(err)
				return
			}
			envelope.Payload = "\n" + envelope.Payload
			body, _ = json.Marshal(envelope)
		case 3:
			status = http.StatusCreated
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		_, _ = w.Write(body)
	})
	ok(t, e.refreshAuth(f.ctx, nil, false))
	for _, m := range []int32{1, 2, 3} {
		mode.Store(m)
		if e.refreshAuth(f.ctx, nil, false) == nil || e.auth.until != 0 || e.account.Heads[owner] != before {
			t.Fatalf("invalid response mode %d advanced authorization", m)
		}
	}
	mode.Store(0)
	other, _, err := ed25519.GenerateKey(nil)
	ok(t, err)
	e.trustKey = b64(other)
	if e.refreshAuth(f.ctx, nil, false) == nil || e.auth.until != 0 {
		t.Fatal("accepted server signed with another key")
	}
	e.trustKey = f.trust
	ok(t, e.refreshAuth(f.ctx, nil, false))
	f.mux.HandleFunc("/authorization/v5/append", func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusOK) })
	if err := e.appendEvent(f.ctx, e.auth.states[owner], "enroll", "", nil); err == nil {
		t.Fatal("acknowledged append without 204")
	}
}

func TestAuthorityDeploymentOriginAndChallenge(t *testing.T) {
	for _, test := range []struct{ address, base string }{
		{"https://chirp.first.test", "https://chirp.first.test"},
		{"https://chirp.first.test/", "https://chirp.first.test"},
		{"https://chirp.second.test/", "https://chirp.second.test"},
		{"https://CHIRP.second.test:8443/", "https://chirp.second.test:8443"},
		{"https://[::1]:443/", "https://[::1]"},
	} {
		origin, err := identity.NormalizeOrigin(test.address)
		ok(t, err)
		conn := connection{origin: origin}
		for _, op := range []string{"snapshot", "append"} {
			if actual := conn.authorizationEndpoint(op); actual != test.base+"/authorization/v5/"+op {
				t.Fatal(test.address, actual)
			}
		}
	}
	key, signer, err := ed25519.GenerateKey(nil)
	ok(t, err)
	from := authorization.SnapshotRequest{Origin: "https://chirp.first.test:443", Nonce: b64(random(32)), Roots: []string{b64(random(32))}}
	data, err := json.Marshal(authorization.Snapshot{Protocol: 5, Origin: from.Origin, Nonce: from.Nonce, IssuedAt: 1, Accounts: []authorization.Account{{Root: from.Roots[0], Records: []authorization.Record{}}}})
	ok(t, err)
	envelope := snapshotEnvelope{Payload: b64(data), Signature: identity.Sign(signer, authorization.SnapshotMessage(from.Origin, from.Nonce, data))}
	_, err = verifiedSnapshot(envelope, b64(key), from, false)
	ok(t, err)
	other := from
	other.Origin = "https://chirp.second.test:443"
	if _, err := verifiedSnapshot(envelope, b64(key), other, false); err == nil {
		t.Fatal("snapshot accepted at another deployment with the same pinned key and challenge")
	}
	other = from
	other.Nonce = b64(random(32))
	if _, err := verifiedSnapshot(envelope, b64(key), other, false); err == nil {
		t.Fatal("snapshot accepted for a different challenge")
	}
}
