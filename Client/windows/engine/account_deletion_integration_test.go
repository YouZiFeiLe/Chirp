//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"errors"
	"io"
	"net/http"
	"path/filepath"
	"testing"
)

func deletionArgs(e *application) arguments {
	l := e.l
	return arguments{Action: "delete-my-site-account", Confirmed: true, Scope: e.site.scope(), Session: l.sessionID,
		Account: hx(l.own.Account), Device: hx(l.own.ID), Fingerprint: hx(l.own.fingerprint())}
}

func assertAccountDeleted(t *testing.T, admin *tunnel, a arguments) {
	t.Helper()
	if err := admin.post(t.Context(), "/status", obj{"account": key(a.Account), "device": key(a.Device), "nonce": id()}, new([]byte)); !status(err, 404) {
		t.Fatalf("deleted account still visible: %v", err)
	}
}

func TestAccountDeletionGateway(t *testing.T) {
	f := gateway(t)
	admin := activeApp(t, f, nil, "Gull")
	invoke(t, admin, "setLaunch", arguments{Enabled: true})
	if _, err := admin.command(t.Context(), command{1, "deleteAccount", deletionArgs(admin)}); !errors.Is(err, failure("LAST_ADMIN")) {
		t.Fatalf("expected administrator protection, got %v", err)
	}
	if !admin.v.snapshot().Launch.Enabled || admin.l == nil {
		t.Fatal("a rejected deletion changed the login")
	}
	e := activeApp(t, f, admin.l, "Finch")
	a := deletionArgs(e)
	for _, tc := range []struct {
		name string
		edit func(*arguments)
		want error
	}{
		{"no acknowledgement", func(a *arguments) { a.Confirmed = false }, denied},
		{"wrong action", func(a *arguments) { a.Action = "erase-all-local-identities" }, denied},
		{"wrong server", func(a *arguments) { a.Scope = "" }, changed},
		{"another login", func(a *arguments) { a.Session = admin.l.sessionID }, changed},
		{"another account", func(a *arguments) { a.Account = hx(admin.l.own.Account) }, changed},
		{"another device", func(a *arguments) { a.Device = hx(id()) }, changed},
		{"different certificate", func(a *arguments) { a.Fingerprint = "" }, changed},
	} {
		t.Run(tc.name, func(t *testing.T) {
			wrong := a
			tc.edit(&wrong)
			if _, err := e.command(t.Context(), command{1, "deleteAccount", wrong}); !errors.Is(err, tc.want) {
				t.Fatalf("got %v, want %v", err, tc.want)
			}
		})
	}
	invoke(t, e, "setLaunch", arguments{Enabled: true})
	invoke(t, e, "enter", previewRoom(t, e, "friends", ""))
	result := invoke(t, e, "deleteAccount", a)
	if result["accountDeletion"] != "deleted" || result["lastLogin"] != nil || result["me"] != nil ||
		e.room.Load() != nil || e.t != nil || e.resume != nil || e.v.snapshot().Accounts[f.s.slot(key(a.Account))] != nil {
		t.Fatalf("deletion did not finish cleanly: %v", result["accountDeletion"])
	}
	if _, err := e.command(t.Context(), command{1, "deleteAccount", a}); !errors.Is(err, noLogin) {
		t.Fatal("confirmation could be reused")
	}
	assertAccountDeleted(t, admin.t, a)
}

func TestAccountDeletionProtectedVault(t *testing.T) {
	f := gateway(t)
	admin := activeApp(t, f, nil, "Robin")
	e := activeApp(t, f, admin.l, "Finch")
	secret := enableTestHello(t, e.v)
	a := deletionArgs(e)
	for _, invalidSecret := range [][]byte{nil, id()} {
		a.Secret = invalidSecret
		if _, err := e.command(t.Context(), command{1, "deleteAccount", a}); !errors.Is(err, denied) {
			t.Fatalf("missing or incorrect local verification: %v", err)
		}
	}
	a.Secret = secret
	result := invoke(t, e, "deleteAccount", a)
	if result["accountDeletion"] != "deleted" || e.v.snapshot() != nil {
		t.Fatal("expected confirmed deletion and a locked vault")
	}
	check(t, e.v.unlock(secret))
	if e.v.snapshot().Accounts[f.s.slot(key(a.Account))] != nil {
		t.Fatal("deleted identity survived reload")
	}
	assertAccountDeleted(t, admin.t, a)
}

func TestAccountDeletionLocalWriteFailure(t *testing.T) {
	f := gateway(t)
	admin := activeApp(t, f, nil, "Robin")
	e := activeApp(t, f, admin.l, "Finch")
	a := deletionArgs(e)
	invoke(t, e, "setLaunch", arguments{Enabled: false})
	e.v.mu.Lock()
	e.v.protect = func([]byte, bool) ([]byte, error) { return nil, storeError }
	e.v.mu.Unlock()
	result := invoke(t, e, "deleteAccount", a)
	if result["accountDeletion"] != "localCleanupIncomplete" || e.l != nil ||
		e.v.snapshot().lastIdentity() == nil || e.v.snapshot().Launch.Enabled {
		t.Fatal("expected deletion with incomplete local cleanup")
	}
	assertAccountDeleted(t, admin.t, a)
}

func TestAccountDeletionLostReceipt(t *testing.T) {
	f := gateway(t)
	admin, _ := f.register(t, "Robin", nil)
	l, _ := f.register(t, "Finch", admin)
	check(t, l.v.update(func(db *database) error {
		db.Launch = &launchChoice{Slot: f.s.slot(l.own.Account), Device: hx(l.own.ID), Enabled: true}
		return nil
	}))
	// Relay the real, authenticated mutation but lose its response after commit.
	original := l.t
	h2 := directoryHTTP2(t, func(w http.ResponseWriter, r *http.Request) {
		data, err := io.ReadAll(r.Body)
		if err != nil || r.URL.Path == "/account/delete/challenge" && !bytes.Equal(data, pack(obj{})) {
			t.Error("unexpected challenge body")
		}
		body, err := original.request(r.Context(), r.URL.Path, data, "", false)
		if err != nil {
			t.Error(err)
			return
		}
		defer body.Close()
		w.Header().Set("Content-Type", cborType)
		if r.URL.Path == "/account/delete" {
			panic(http.ErrAbortHandler)
		}
		_, _ = io.Copy(w, body)
	})
	l.t = &tunnel{site: f.s, core: original.core, h2: h2, outer: original.outer}
	e := &application{dir: filepath.Dir(l.v.path), protect: testProtection, clock: fixtureClock(), l: l, v: l.v, t: l.t, site: &f.s}
	a := deletionArgs(e)
	result := invoke(t, e, "deleteAccount", a)
	if result["accountDeletion"] != "uncertain" || e.l != nil || e.resume != nil || !e.attemptedLaunch ||
		e.v.snapshot().lastIdentity() == nil || e.v.snapshot().Launch.Enabled {
		t.Fatal("lost receipt must keep the identity and disarm automatic login")
	}
	assertAccountDeleted(t, admin.t, a)
}
