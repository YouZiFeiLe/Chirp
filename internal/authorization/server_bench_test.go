package authorization

import (
	"bytes"
	"crypto/ed25519"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

// Use the same legacy database and challenge format on both sides of an upgrade.
func BenchmarkAuthorizationSnapshot(b *testing.B) {
	owner := testidentity.New("snapshot-benchmark")
	root := owner.Device.AccountKey
	now := time.Now()
	state := emptyState(root)
	account := Account{Root: root}
	receipt, socialHead := "", ""
	for i := 0; i < 64; i++ {
		event := signedEvent(state, owner, "enroll", "", nil)
		if i > 0 {
			social := identity.SocialEvent{Origin: testOrigin, AccountID: "owner", Version: int64(i), PreviousHash: socialHead, Operation: "friend", FriendID: "friend", FriendKey: root, Signer: owner.Device}
			social.Signature = identity.Sign(owner.Key, social.Message())
			event = signedEvent(state, owner, "social", "", &social)
			socialHead = social.Hash()
		}
		if err := state.Apply(event, now); err != nil {
			b.Fatal(err)
		}
		account.Records = append(account.Records, Record{event, now.Unix()})
		receipt = identity.Hash(identity.Message("Chirp authorization receipt v5", receipt, event.Hash(), strconv.FormatInt(now.Unix(), 10)))
	}
	path := filepath.Join(b.TempDir(), "authorization.db")
	db, err := sql.Open("sqlite", path)
	if err != nil {
		b.Fatal(err)
	}
	data, _ := json.Marshal(account)
	if _, err = db.Exec("CREATE TABLE authorization_accounts(root TEXT PRIMARY KEY, document BLOB NOT NULL)"); err != nil {
		b.Fatal(err)
	}
	if _, err = db.Exec("INSERT INTO authorization_accounts VALUES(?,?)", root, data); err != nil {
		b.Fatal(err)
	}
	if err = db.Close(); err != nil {
		b.Fatal(err)
	}
	s, err := Open(path, testOrigin, ed25519.NewKeyFromSeed(make([]byte, 32)))
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	handler := s.Handler()
	body, _ := json.Marshal(SnapshotRequest{Origin: testOrigin, Nonce: identity.Hash([]byte("bench")), Roots: []string{root}})
	cursors, _ := json.Marshal(map[string]any{root: map[string]any{"version": 64, "receipt": receipt, "private": false}})
	for _, mode := range []string{"full", "unchanged"} {
		b.Run(mode, func(b *testing.B) {
			b.ReportAllocs()
			var size int
			call := func() {
				r := httptest.NewRequest("POST", "/v5/snapshot", bytes.NewReader(body))
				if mode == "unchanged" {
					r.Header.Set("Chirp-Authorization-Cursors", base64.StdEncoding.EncodeToString(cursors))
				}
				w := httptest.NewRecorder()
				handler.ServeHTTP(w, r)
				if w.Code != 200 {
					b.Fatal(w.Code)
				}
				size = w.Body.Len()
			}
			for range 5 {
				call()
			}
			for b.Loop() {
				call()
			}
			b.ReportMetric(float64(size), "wire-B/op")
		})
	}
}
