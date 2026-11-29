package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"flag"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"slices"
	"testing"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/authorization"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
)

// This test also runs unchanged against the archived full-snapshot reader or
// server. Select the corresponding expectation when substituting that source.
var interopMode = flag.String("chirp-history-interop", "changes", "expected V5 transport: changes, old-reader or old-server")

type observedRead struct {
	kind, nonce string
	roots       []string
	cursors     map[string]struct {
		Version int64
		Receipt string
		Private bool
	}
	accounts       []authorization.Account
	records, bytes int
}

func observeHistory(t *testing.T, f fixture) <-chan observedRead {
	t.Helper()
	const path = "/authorization/v5/snapshot"
	next, _ := f.mux.Handler(&http.Request{URL: &url.URL{Path: path}})
	reads := make(chan observedRead, 64)
	f.mux.HandleFunc(path, func(w http.ResponseWriter, r *http.Request) {
		data, err := io.ReadAll(r.Body)
		if err != nil {
			t.Error(err)
			return
		}
		r.Body = io.NopCloser(bytes.NewReader(data))
		var req authorization.SnapshotRequest
		if json.Unmarshal(data, &req) != nil || req.Device == nil || !identity.Verify(req.Device.LeafKey(), req.Signature, req.Message()) {
			t.Error("invalid device read proof")
			return
		}
		out := httptest.NewRecorder()
		next.ServeHTTP(out, r)
		var env struct{ Kind, Payload string }
		var body authorization.Snapshot
		if err := json.Unmarshal(out.Body.Bytes(), &env); err != nil {
			t.Error(err)
			return
		}
		payload, err := base64.StdEncoding.DecodeString(env.Payload)
		if err != nil || json.Unmarshal(payload, &body) != nil {
			t.Error("invalid snapshot payload")
			return
		}
		read := observedRead{kind: env.Kind, nonce: req.Nonce, roots: req.Roots, accounts: body.Accounts, bytes: out.Body.Len()}
		for _, a := range body.Accounts {
			read.records += len(a.Records)
		}
		if header := r.Header.Get("Chirp-Authorization-Cursors"); header != "" {
			data, err := base64.StdEncoding.Strict().DecodeString(header)
			if err != nil || b64(data) != header || len(header) > 2048 || json.Unmarshal(data, &read.cursors) != nil {
				t.Error("invalid cursor header")
				return
			}
		}
		reads <- read
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(out.Code)
		_, _ = w.Write(out.Body.Bytes())
	})
	return reads
}

func TestWindowsAuthorizationInterop(t *testing.T) {
	requireNative(t)
	f := service(t, "ws://127.0.0.1:9000")
	owner, _ := f.client(t)
	peer, _ := f.client(t)
	f.enroll(t, owner, f.account(t, "Willow"), false)
	f.enroll(t, peer, f.account(t, "Alder"), false)
	od, pd := owner.session.Device, peer.session.Device
	roots := []string{od.AccountKey, pd.AccountKey}
	ok(t, owner.social(f.ctx, "friend", peer.session.Member.ID, pd.AccountKey, "", "Alder"))
	ok(t, peer.social(f.ctx, "friend", owner.session.Member.ID, od.AccountKey, "", "Willow"))
	reads := observeHistory(t, f)
	owner.auth = authority{} // Cold reader with the original DPAPI checkpoints.
	refresh := func() observedRead {
		t.Helper()
		ok(t, owner.refreshAuth(f.ctx, roots, false))
		return <-reads
	}
	first := refresh()
	head := owner.account.SocialHead
	trust := identity.SocialEvent{Origin: f.origin, AccountID: owner.session.Member.ID, Version: head.Version + 1,
		PreviousHash: head.Hash, Operation: "trust", FriendID: peer.session.Member.ID, FriendKey: pd.AccountKey,
		DeviceKey: pd.LeafKey(), Signer: od}
	trust.Signature = owner.account.Active.sign(trust.Message())
	ok(t, owner.appendEvent(f.ctx, owner.auth.states[od.AccountKey], "social", "", &trust))
	second, third := refresh(), refresh()
	counts := []int{4, 1, 0}
	if *interopMode != "changes" {
		counts = []int{4, 5, 5}
	}
	seen := map[string]bool{}
	for i, read := range []observedRead{first, second, third} {
		wantCursor := i > 0 && *interopMode != "old-reader"
		wantChanges := i > 0 && *interopMode == "changes"
		if len(read.roots) != 2 || !slices.IsSorted(read.roots) || !slices.Contains(read.roots, od.AccountKey) || !slices.Contains(read.roots, pd.AccountKey) {
			t.Fatal("read proof did not bind the two requested roots in order")
		}
		if (read.cursors != nil) != wantCursor || (read.kind == "changes") != wantChanges || read.records != counts[i] {
			t.Fatalf("read %d: cursors=%v kind=%q records=%d", i, read.cursors != nil, read.kind, read.records)
		}
		if _, ok := identity.Bytes(read.nonce, 32); !ok || seen[read.nonce] {
			t.Fatal("missing or repeated challenge")
		}
		seen[read.nonce] = true
		if wantCursor && (len(read.cursors) != 2 || !read.cursors[od.AccountKey].Private || read.cursors[pd.AccountKey].Private) {
			t.Fatal("cursor lost the reader's view")
		}
		t.Logf("read %d: records=%d envelope=%d B", i+1, read.records, read.bytes)
	}
	if *interopMode == "changes" && (third.bytes >= second.bytes || second.bytes >= first.bytes) {
		t.Fatal("suffix reads did not reduce transmitted bytes")
	}
	check := func() {
		t.Helper()
		if !owner.authorized(owner.session.Member.ID, od) || !owner.authorized(peer.session.Member.ID, pd) ||
			len(owner.auth.states[pd.AccountKey].Social) != 0 || len(owner.auth.friends) != 1 ||
			!slices.Equal(owner.auth.friends[0].Devices, []string{pd.LeafKey()}) {
			t.Fatal("device registrations or private friend state differ")
		}
	}
	check()
	roomHash := owner.authHash(slices.Clone(roots))
	owner.auth = authority{}
	cold := refresh()
	check()
	if roomHash != owner.authHash(slices.Clone(roots)) || cold.kind != "" || cold.records != 5 {
		t.Fatal("a full read produced a different room authorization digest")
	}
	ok(t, owner.appendEvent(f.ctx, owner.auth.states[od.AccountKey], "revoke", od.LeafKey(), nil))
	if err := owner.refreshAuth(f.ctx, roots, true); !errors.Is(err, errDeviceRevoked) || owner.authorized(owner.session.Member.ID, od) {
		t.Fatal("confirmed revocation left the device authorized", err)
	}
	revoked := <-reads
	if revoked.kind != "" || revoked.records != 6 {
		t.Fatal("revocation did not switch the entire batch to full history")
	}
	for _, a := range revoked.accounts {
		for _, r := range a.Records {
			if r.Event.Operation == "social" && (r.Event.Social != nil || r.Event.SocialHash == "") {
				t.Fatal("revoked reader received private social data")
			}
		}
	}
	if owner.auth.until != 0 || !owner.account.Denied[od.LeafKey()] {
		t.Fatal("revoked reader retained a lease or lost its local denial")
	}
}
