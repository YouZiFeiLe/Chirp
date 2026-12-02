package authorization

import (
	"bytes"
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

func BenchmarkAuthorizationSnapshot(b *testing.B) {
	owner := testidentity.New("snapshot-benchmark")
	root := owner.Device.AccountKey
	now := time.Now()
	state := emptyState(root)
	account := Account{Root: root}
	receipt, socialHead := "", ""
	for i := range 64 {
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
	s := openAuthority(b, filepath.Join(b.TempDir(), "authorization.db"))
	seedHistory(b, s, account)
	handler := s.Handler()
	body, _ := json.Marshal(SnapshotRequest{Origin: testOrigin, Nonce: identity.Hash([]byte("bench")), Roots: []string{root}})
	cursors, _ := json.Marshal(map[string]historyCursor{root: {Version: 64, Receipt: receipt}})
	for _, mode := range []string{"full", "unchanged"} {
		b.Run(mode, func(b *testing.B) {
			b.ReportAllocs()
			var size int
			call := func() {
				r := httptest.NewRequest("POST", "/v5/snapshot", bytes.NewReader(body))
				if mode == "unchanged" {
					r.Header.Set(cursorHeader, base64.StdEncoding.EncodeToString(cursors))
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
