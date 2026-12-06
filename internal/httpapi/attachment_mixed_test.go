package httpapi

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http/httptest"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/group"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testclient"
)

// Exercise the real HTTP control path and the same SQLite pool as downloads.
// A single participant suffices for a ready room. MLS payloads are test data,
// so this checks the coordinator and admission, not audio or client decryption.
func readyRoomPulses(t *testing.T, db *store.Store) func() (heartbeat, lease time.Duration) {
	t.Helper()
	ctx := t.Context()
	room, err := db.CreateRoom(ctx, "voice")
	if err != nil {
		t.Fatal(err)
	}
	m, token, device, err := testclient.AddMemberWithDevice(ctx, db, "speaker")
	if err != nil {
		t.Fatal(err)
	}
	entry, err := db.JoinRoom(ctx, m, room.RoomID, 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	const origin = "https://fixture.test"
	server := group.New(db, group.DefaultPolicy(), slog.Default(), origin)
	path := "/v1/group/rooms/" + room.RoomID + "/"
	req := httptest.NewRequest("GET", path+"config", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	w := httptest.NewRecorder()
	server.ServeHTTP(w, req)
	var state group.Snapshot
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &state) != nil || state.ServerID == "" {
		t.Fatal("group config", w.Code)
	}
	pub, key, err := ed25519.GenerateKey(nil)
	if err != nil {
		t.Fatal(err)
	}
	public := base64.StdEncoding.EncodeToString(pub)
	send := func(action group.Request) (int64, time.Duration) {
		t.Helper()
		action.RoomID, action.EntryID = room.RoomID, entry.EntryID
		action.ServerID, action.SessionID, action.Generation = state.ServerID, state.SessionID, state.Generation
		body, err := json.Marshal(action)
		if err != nil {
			t.Fatal(err)
		}
		stamp, nonce := strconv.FormatInt(time.Now().Unix(), 10), rand.Text()
		message := fmt.Sprintf("Chirp group request v5\n%s\nPOST\n%saction\n%s\n%s\n%x", entry.Identity(), path, stamp, nonce, sha256.Sum256(body))
		r := httptest.NewRequest("POST", path+"action", bytes.NewReader(body))
		r.Header.Set("Authorization", "Bearer "+token)
		r.Header.Set("X-Chirp-Time", stamp)
		r.Header.Set("X-Chirp-Nonce", nonce)
		r.Header.Set("X-Chirp-Key", public)
		r.Header.Set("X-Chirp-Signature", identity.Sign(key, []byte(message)))
		w := httptest.NewRecorder()
		start := time.Now()
		server.ServeHTTP(w, r)
		elapsed := time.Since(start)
		var reply struct {
			group.Snapshot
			Lease int64 `json:"lease_ms"`
		}
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &reply) != nil {
			t.Fatalf("group %s: HTTP %d", action.Operation, w.Code)
		}
		state = reply.Snapshot
		return reply.Lease, elapsed
	}
	policy := identity.MutualRoom(origin, room.RoomID)
	binding := device.Binding(policy, entry.Identity(), public)
	send(group.Request{Operation: "join", Binding: &binding, SmoothJoin: true, SmoothRotation: true})
	id := fmt.Sprintf("%s/%s/%s/%d", room.RoomID, state.ServerID, state.SessionID, state.Generation)
	roster := identity.RosterHash([]identity.EntryBinding{binding})
	packet := make([]byte, 128)
	offer := identity.RoundProof{GroupID: id, PolicyHash: policy.Hash(), RosterHash: roster, KeyPackageHash: identity.Hash(packet)}
	offer.Signature = identity.Sign(key, offer.Message())
	send(group.Request{Operation: "package", KeyPackage: base64.StdEncoding.EncodeToString(packet), Offer: &offer})
	confirmation := identity.Hash([]byte("test confirmation"))
	send(group.Request{Operation: "publish", Confirmation: confirmation})
	ready := identity.ReadyProof{GroupID: id, PolicyHash: policy.Hash(), RosterHash: roster, Confirmation: confirmation}
	ready.Signature = identity.Sign(key, ready.Message())
	send(group.Request{Operation: "ack", Confirmation: confirmation, Ready: &ready})
	return func() (time.Duration, time.Duration) {
		t.Helper()
		grant, heartbeat := send(group.Request{Operation: "heartbeat"})
		if grant != 0 || state.Phase != "ready" {
			t.Fatal("heartbeat changed the ready room or issued a lease")
		}
		grant, lease := send(group.Request{Operation: "lease", Revision: state.Revision, Confirmation: confirmation, KeyEpoch: state.KeyEpoch})
		if grant <= 0 {
			t.Fatal("active participant could not renew")
		}
		return heartbeat, lease
	}
}

func TestRoomRenewalDuringConcurrentRangeDownloads(t *testing.T) {
	f := newAttachmentAPIFixture(t)
	id := strings.Repeat("c", 32)
	data := bytes.Repeat([]byte{42}, 128<<10)
	completeDeliveryFixture(t, f, id, data, []string{f.entries[1].Identity(), f.entries[2].Identity()})
	renew := readyRoomPulses(t, f.db)
	renew()

	// Hold all transfer slots at their first write, without sleep-based timing.
	const workers = 16
	started := make(chan struct{}, workers)
	resume := make(chan struct{})
	var wg sync.WaitGroup
	defer func() { close(resume); wg.Wait() }()
	for i := range workers {
		wg.Go(func() {
			peer := 1 + i%2
			size := peer * (64 << 10)
			r := httptest.NewRequest("GET", f.base(id)+"/chunks/0", nil)
			r.Header.Set("Authorization", "Bearer "+f.tokens[peer])
			r.Header.Set("X-Chirp-Entry", f.entries[peer].EntryID)
			r.Header.Set("Range", fmt.Sprintf("bytes=0-%d", size-1))
			w := &revokingAttachmentResponse{ResponseRecorder: httptest.NewRecorder(), revoke: func() {
				started <- struct{}{}
				select {
				case <-resume:
				case <-time.After(10 * time.Second):
					t.Error("room operations blocked behind slow downloads")
				}
			}}
			f.handler.ServeHTTP(w, r)
			if w.Code != 206 || !bytes.Equal(w.Body.Bytes(), data[:size]) {
				t.Errorf("download %d: HTTP %d, %d bytes", i, w.Code, w.Body.Len())
			}
		})
	}
	timeout := time.After(5 * time.Second)
	for range workers {
		select {
		case <-started:
		case <-timeout:
			t.Fatal("downloads did not reach the write barrier")
		}
	}
	f.request(t, 1, "GET", f.base(id)+"/chunks/0", nil, 429)
	renew()
	if err := f.files.reap(t.Context(), slog.Default()); err != nil {
		t.Fatal(err)
	}
	renew()
}

// Keep the real per-member replay budget and check every renewal. Report
// handler latency for comparison on the same host, without a machine-specific
// pass threshold. The separate barrier test checks progress deterministically.
func TestRoomRenewalUnderDownloadLoad(t *testing.T) {
	if testing.Short() {
		t.Skip("mixed load sampling")
	}
	for _, readers := range []int{0, 4} {
		t.Run(fmt.Sprintf("readers=%d", readers), func(t *testing.T) {
			f := newAttachmentAPIFixture(t)
			id := strings.Repeat("d", 32)
			data := bytes.Repeat([]byte{42}, 128<<10)
			completeDeliveryFixture(t, f, id, data, []string{f.entries[1].Identity(), f.entries[2].Identity()})
			renew := readyRoomPulses(t, f.db)
			stop := make(chan struct{})
			started := make(chan struct{}, readers)
			var wg sync.WaitGroup
			defer func() { close(stop); wg.Wait() }()
			for i := range readers {
				wg.Go(func() {
					peer := 1 + i%2
					for n := 0; ; n++ {
						select {
						case <-stop:
							return
						default:
						}
						r := httptest.NewRequest("GET", f.base(id)+"/chunks/0", nil)
						r.Header.Set("Authorization", "Bearer "+f.tokens[peer])
						r.Header.Set("X-Chirp-Entry", f.entries[peer].EntryID)
						r.Header.Set("Range", "bytes=0-131071")
						w := httptest.NewRecorder()
						f.handler.ServeHTTP(w, r)
						if n == 0 {
							started <- struct{}{}
						}
						if w.Code != 206 || !bytes.Equal(w.Body.Bytes(), data) {
							t.Errorf("reader %d: HTTP %d, %d bytes", i, w.Code, w.Body.Len())
							return
						}
					}
				})
			}
			for range readers {
				<-started
			}
			const samples = 128
			var beats, leases [samples]time.Duration
			for i := range samples {
				beats[i], leases[i] = renew()
			}
			report := func(name string, values []time.Duration) {
				slices.Sort(values)
				at := func(p int) time.Duration { return values[(p*len(values)+99)/100-1] }
				t.Logf("%s n=%d p50=%s p95=%s p99=%s", name, len(values), at(50), at(95), at(99))
			}
			report("heartbeat", beats[:])
			report("lease", leases[:])
		})
	}
}
