package authorization

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

func snapshotResponse(t *testing.T, s *Server, request SnapshotRequest, cursors map[string]historyCursor, status int) (Envelope, []byte) {
	t.Helper()
	body, err := json.Marshal(request)
	if err != nil {
		t.Fatal(err)
	}
	r := httptest.NewRequest("POST", "/v5/snapshot", bytes.NewReader(body))
	if cursors != nil {
		data, err := json.Marshal(cursors)
		if err != nil {
			t.Fatal(err)
		}
		r.Header.Set(cursorHeader, base64.StdEncoding.EncodeToString(data))
	}
	w := httptest.NewRecorder()
	s.Handler().ServeHTTP(w, r)
	if w.Code != status {
		t.Fatalf("snapshot returned %d, want %d", w.Code, status)
	}
	var e Envelope
	if status != 200 {
		return e, nil
	}
	if err := json.Unmarshal(w.Body.Bytes(), &e); err != nil {
		t.Fatal(err)
	}
	payload, err := base64.StdEncoding.DecodeString(e.Payload)
	if err != nil {
		t.Fatal(err)
	}
	return e, payload
}

func TestCursorRequiresExactFields(t *testing.T) {
	t.Parallel()
	root := identity.Hash([]byte("root"))
	for _, test := range []struct{ name, cursor string }{
		{"null", "null"},
		{"empty", "{}"},
		{"missing version", `{"receipt":"","private":false}`},
		{"missing receipt", `{"version":0,"private":false}`},
		{"missing visibility", `{"version":0,"receipt":""}`},
		{"null visibility", `{"version":0,"receipt":"","private":null}`},
		{"unknown field", `{"version":0,"receipt":"","private":false,"extra":1}`},
		{"duplicate", `{"version":1,"version":0,"receipt":"","private":false}`},
	} {
		t.Run(test.name, func(t *testing.T) {
			header := make(http.Header)
			header.Set(cursorHeader, base64.StdEncoding.EncodeToString([]byte(`{"`+root+`":`+test.cursor+`}`)))
			if _, err := parseCursors(header, []string{root}); err == nil {
				t.Fatal("invalid cursor accepted")
			}
		})
	}
}

func TestSignedChangesBindVerifiedPrefixHeadAndVisibility(t *testing.T) {
	t.Parallel()
	a, owner, child := historyFixture(t)
	path := filepath.Join(t.TempDir(), "auth.db")
	s := openAuthority(t, path)
	seedHistory(t, s, a)
	peer := SnapshotRequest{Origin: testOrigin, Nonce: identity.Hash([]byte("peer challenge")), Roots: []string{a.Root}}
	private := peer
	private.Nonce = identity.Hash([]byte("owner challenge"))
	private.Device = &child.Device
	private.SignedAt = time.Now().Unix()
	private.Signature = identity.Sign(child.Key, private.Message())
	cursors := map[string]historyCursor{a.Root: {}}
	check := func(request SnapshotRequest, privateView bool, records int) historyCursor {
		t.Helper()
		env, payload := snapshotResponse(t, s, request, cursors, 200)
		public := base64.StdEncoding.EncodeToString(s.key[32:])
		if env.Kind != "changes" || !identity.Verify(public, env.Signature, changesMessage(testOrigin, request.Nonce, payload)) ||
			identity.Verify(public, env.Signature, SnapshotMessage(testOrigin, request.Nonce, payload)) ||
			identity.Verify(public, env.Signature, changesMessage(testOrigin, identity.Hash([]byte("wrong nonce")), payload)) {
			t.Fatal("wrong response signature domain or challenge")
		}
		var changes changesSnapshot
		if err := json.Unmarshal(payload, &changes); err != nil {
			t.Fatal(err)
		}
		if changes.Protocol != 5 || changes.Nonce != request.Nonce || changes.Origin != testOrigin || len(changes.Accounts) != 1 {
			t.Fatal("wrong snapshot scope")
		}
		c := changes.Accounts[0]
		if c.Root != a.Root || c.Base != cursors[a.Root] || c.Head.Private != privateView || c.Records == nil ||
			len(c.Records) != records || c.Head.Version != c.Base.Version+int64(records) {
			t.Fatal("unexpected changes range")
		}
		for _, r := range c.Records {
			if r.Event.Operation == "social" && ((r.Event.Social != nil) != privateView || (!privateView && r.Event.SocialHash != a.Records[2].Event.Social.Hash())) {
				t.Fatal("social visibility")
			}
		}
		return c.Head
	}
	head := check(peer, false, 3)
	cursors[a.Root] = head
	check(peer, false, 0)
	invalid := head
	invalid.Receipt = identity.Hash([]byte("different accepted prefix"))
	cursors[a.Root] = invalid
	snapshotResponse(t, s, peer, cursors, 409)
	invalid = head
	invalid.Version++
	cursors[a.Root] = invalid
	snapshotResponse(t, s, peer, cursors, 409)
	cursors[a.Root] = historyCursor{Private: true}
	ownHead := check(private, true, 3)
	if ownHead.Receipt != head.Receipt {
		t.Fatal("views disagree on history")
	}
	cursors[a.Root] = ownHead
	state, err := replay(a)
	if err != nil {
		t.Fatal(err)
	}
	if appendStatus(t, s, signedEvent(state, owner, "revoke", child.Device.LeafKey(), nil)) != 204 {
		t.Fatal("revoke")
	}
	env, payload := snapshotResponse(t, s, private, cursors, 200)
	var full Snapshot
	if env.Kind != "" || json.Unmarshal(payload, &full) != nil || len(full.Accounts) != 1 || len(full.Accounts[0].Records) != 4 ||
		full.Accounts[0].Records[2].Event.Social != nil || full.Accounts[0].Records[3].Event.Operation != "revoke" {
		t.Fatal("visibility change did not replace private view")
	}
	cursors[a.Root] = head
	check(peer, false, 1)
	snapshotResponse(t, s, peer, map[string]historyCursor{owner.Device.LeafKey(): {}}, 400)
}

type pausedBody struct {
	io.Reader
	once    sync.Once
	started chan<- struct{}
	release <-chan struct{}
}

func (b *pausedBody) Read(p []byte) (int, error) {
	b.once.Do(func() { b.started <- struct{}{}; <-b.release })
	return b.Reader.Read(p)
}

func TestSnapshotSaturationReservesAppendAndBusinessRevocationCheck(t *testing.T) {
	t.Parallel()
	s := openAuthority(t, filepath.Join(t.TempDir(), "auth.db"))
	owner := testidentity.New("separate authority pools")
	root := owner.Device.AccountKey
	initial := signedEvent(emptyState(root), owner, "enroll", "", nil)
	if appendStatus(t, s, initial) != 204 {
		t.Fatal("enroll")
	}
	req := SnapshotRequest{Origin: testOrigin, Nonce: identity.Hash([]byte("challenge")), Roots: []string{root}}
	data, _ := json.Marshal(req)
	started, release := make(chan struct{}, snapshotReaders), make(chan struct{})
	var finish sync.Once
	resume := func() { finish.Do(func() { close(release) }) }
	defer resume()
	done := make(chan int, snapshotReaders)
	for range snapshotReaders {
		go func() {
			w := httptest.NewRecorder()
			s.Handler().ServeHTTP(w, httptest.NewRequest(http.MethodPost, "/v5/snapshot", &pausedBody{Reader: bytes.NewReader(data), started: started, release: release}))
			done <- w.Code
		}()
	}
	for range snapshotReaders {
		select {
		case <-started:
		case <-time.After(3 * time.Second):
			t.Fatal("snapshots did not enter concurrently")
		}
	}
	snapshotResponse(t, s, req, nil, 429)
	state := emptyState(root)
	if err := state.Apply(initial, time.Now()); err != nil {
		t.Fatal(err)
	}
	if appendStatus(t, s, signedEvent(state, owner, "revoke", owner.Device.LeafKey(), nil)) != 204 {
		t.Fatal("snapshots blocked revoke")
	}
	if revoked, err := s.DeviceRevoked(t.Context(), root, owner.Device.LeafKey()); err != nil || !revoked {
		t.Fatal("snapshots blocked revocation check", err)
	}
	resume()
	for range snapshotReaders {
		if <-done != 200 {
			t.Fatal("concurrent snapshot failed")
		}
	}
}

func TestSnapshotRefreshesAfterConcurrentRevocationBeforeIssue(t *testing.T) {
	t.Parallel()
	a, owner, child := historyFixture(t)
	path := filepath.Join(t.TempDir(), "auth.db")
	reader, writer := openAuthority(t, path), openAuthority(t, path)
	seedHistory(t, writer, a)
	state, err := replay(a)
	if err != nil {
		t.Fatal(err)
	}
	revoke := signedEvent(state, owner, "revoke", child.Device.LeafKey(), nil)
	now := time.Now()
	writer.now = func() time.Time { return now }
	request := SnapshotRequest{Origin: testOrigin, Nonce: identity.Hash([]byte("consistent view")), Roots: []string{a.Root}, Device: &child.Device, SignedAt: now.Unix()}
	request.Signature = identity.Sign(child.Key, request.Message())
	calls := 0
	reader.now = func() time.Time {
		calls++
		if calls == 2 && appendStatus(t, writer, revoke) != 204 {
			t.Fatal("concurrent revoke failed")
		}
		return now
	}
	_, payload := snapshotResponse(t, reader, request, nil, 200)
	var snap Snapshot
	if json.Unmarshal(payload, &snap) != nil || len(snap.Accounts) != 1 || len(snap.Accounts[0].Records) != 4 || snap.Accounts[0].Records[2].Event.Social != nil {
		t.Fatal("signed stale private view")
	}
}
