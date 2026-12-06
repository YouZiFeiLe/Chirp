package group

import (
	"encoding/base64"
	"fmt"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

// Measure the locked state machine without HTTP, signing or database time.
// Freeze time and remove each synthetic nonce to keep the replay budget stable.
func BenchmarkRoomUpdates(b *testing.B) {
	for _, n := range []int{4, 20} {
		for _, phase := range []string{"stable", "rotating", "joining"} {
			b.Run(fmt.Sprintf("%d/%s", n, phase), func(b *testing.B) {
				h := newHub("friends", DefaultPolicy(), testOrigin, nil)
				now := time.Now()
				h.now = func() time.Time { return now }
				peers := make([]hubPeer, n)
				for i := range peers {
					peers[i] = peer(fmt.Sprintf("p%d", i))
				}
				s := complete(b, h, peers...)
				switch phase {
				case "rotating":
					h.readyAt = now.Add(-h.policy.Rotation + time.Second)
					h.expireLocked(now)
					if h.rotation == nil {
						b.Fatal("rotation did not start")
					}
				case "joining":
					for _, p := range peers {
						device := testidentity.New(p.member.ID)
						binding := device.Binding(*h.identityPolicy, p.identity(), base64.StdEncoding.EncodeToString(p.key))
						h.members[p.identity()].Binding = &binding
					}
					entrant := peer("new")
					key := base64.StdEncoding.EncodeToString(entrant.key)
					device := testidentity.New(entrant.member.ID)
					binding := device.Binding(*h.identityPolicy, entrant.identity(), key)
					if h.startAdmission(entrant.member, key, Request{EntryID: testEntryID, Binding: &binding}, now) != "pending" {
						b.Fatal("admission did not start")
					}
				}
				p := peers[0]
				id, key := p.identity(), base64.StdEncoding.EncodeToString(p.key)
				b.Run("events", func(b *testing.B) {
					b.ReportAllocs()
					for b.Loop() {
						if _, _, ok := h.watch(id, key, s.SessionID); !ok {
							b.Fatal("lost membership")
						}
					}
				})
				for _, op := range []string{"heartbeat", "lease"} {
					b.Run(op, func(b *testing.B) {
						r := roundRequest(s, op)
						r.Revision, r.Confirmation, r.KeyEpoch = s.Revision, s.Confirmation, s.KeyEpoch
						b.ReportAllocs()
						for b.Loop() {
							state, err := h.apply(p.member, p.key, "bench", r)
							if err != nil {
								b.Fatal(err)
							}
							if op == "lease" && state.LeaseMS <= 0 {
								b.Fatal("lost the active lease")
							}
							delete(h.used[p.member.ID], "bench")
							h.usedCount--
						}
					})
				}
			})
		}
	}
}
