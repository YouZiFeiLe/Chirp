//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"errors"
	"io"
	"net/http"
	"sync/atomic"
	"testing"
)

func TestAccountDeletionLocalScope(t *testing.T) {
	t.Parallel()
	siteA, own := trustSample()
	siteB, other := trustSample()
	l := &login{t: &tunnel{site: siteA}, own: own}
	for _, tc := range []struct {
		name   string
		paired *device
	}{
		{"matching pairing", own}, {"unrelated pairing", other},
	} {
		t.Run(tc.name, func(t *testing.T) {
			db := emptyDB()
			slot, scope := siteA.slot(own.Account), siteA.scope()
			db.Sites[scope] = siteA
			db.Accounts[slot] = &account{Active: own, Pending: &device{ID: id()}, Review: []string{"pending"}}
			db.History[slot] = history{Revision: 1}
			db.Launch = &launchChoice{Slot: slot, Device: hx(own.ID), Avatar: &savedAvatar{PNG: id()}}
			db.Attempts[scope] = pairingAttempt{tc.paired.Account, tc.paired.ID}
			db.Pickup[scope] = &pickup{ID: tc.paired.ID, Key: id()}
			keep := []string{siteA.slot(other.Account), siteB.slot(own.Account)}
			for _, key := range keep {
				db.Accounts[key] = &account{}
				db.History[key] = history{Revision: 3}
			}
			check(t, l.removeDeletedAccount(db))
			if db.Accounts[slot] != nil || db.Launch != nil || !db.Sites[scope].same(siteA) {
				t.Fatal("wrong identity or saved server after deletion")
			}
			if _, ok := db.History[slot]; ok {
				t.Fatal("kept deleted account history")
			}
			for _, key := range keep {
				if db.Accounts[key] == nil || db.History[key].Revision != 3 {
					t.Fatal("removed unrelated identity or history")
				}
			}
			_, attempt := db.Attempts[scope]
			if attempt != (tc.paired != own) || (db.Pickup[scope] != nil) != attempt {
				t.Fatal("wrong pairing removed")
			}
		})
	}
}

func TestAccountDeletionReceipt(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name   string
		status int
		body   []byte
		want   error
	}{
		{"exact null", 200, []byte{0xf6}, nil},
		{"empty map", 200, pack(obj{}), deletionUncertain},
		{"trailing data", 200, []byte{0xf6, 0xf6}, deletionUncertain},
		{"missing receipt", 200, nil, deletionUncertain},
		{"no content", 204, nil, deletionUncertain},
		{"server error", 503, pack("INTERNAL"), deletionUncertain},
		{"request interrupted", 0, nil, deletionUncertain},
		{"unsupported", 404, pack("NOT_FOUND"), deletionUnavailable},
		{"denied", 403, pack("DENIED"), denied},
		{"last admin", 409, pack("LAST_ADMIN"), failure("LAST_ADMIN")},
	} {
		t.Run(tc.name, func(t *testing.T) {
			mac := digest(id())
			var requests atomic.Int32
			h2 := directoryHTTP2(t, func(w http.ResponseWriter, r *http.Request) {
				requests.Add(1)
				data, err := io.ReadAll(r.Body)
				if err != nil || r.URL.Path != "/account/delete" || r.Method != "POST" || !bytes.Equal(data, pack(obj{"mac": mac})) {
					t.Error("expected only the device proof")
				}
				if tc.status == 0 {
					panic(http.ErrAbortHandler)
				}
				w.Header().Set("Content-Type", cborType)
				w.WriteHeader(tc.status)
				_, _ = w.Write(tc.body)
			})
			conn := &tunnel{site: site{Origin: "https://fixture.test"}, h2: h2}
			err := conn.submitAccountDeletion(t.Context(), mac)
			if !errors.Is(err, tc.want) || requests.Load() != 1 {
				t.Fatalf("got %v after %d requests, want %v after one", err, requests.Load(), tc.want)
			}
		})
	}
}
