package main

import (
	"bytes"
	"crypto/ed25519"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/group"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

// Three independent Windows protocol processes and a real loopback SFU.
// The control requests ordinary admission after reservation.
func TestSmoothJoinVoiceLatency(t *testing.T) {
	if *startupProtocol == "" {
		t.Skip("set -chirp-startup-protocol to measure the three Windows clients")
	}
	for _, smooth := range []bool{false, true} {
		name := "ordinary"
		if smooth {
			name = "smooth"
		}
		t.Run(name, func(t *testing.T) { measureTrustedJoin(t, smooth) })
	}
}

// Return the current protocol's ordinary admission decision at preparation.
func ordinaryAdmission(handler http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/action") {
			data, err := io.ReadAll(r.Body)
			if err != nil {
				http.Error(w, "invalid action", http.StatusBadRequest)
				return
			}
			r.Body = io.NopCloser(bytes.NewReader(data))
			var q group.Request
			if json.Unmarshal(data, &q) == nil && q.Operation == "admit_prepare" {
				w.Header().Set("Content-Type", "application/json")
				_ = json.NewEncoder(w).Encode(group.Snapshot{Protocol: group.Protocol, RoomID: q.RoomID, ServerID: q.ServerID, JoinStatus: "fallback"})
				return
			}
		}
		handler.ServeHTTP(w, r)
	})
}

func TestRoomRequiresCurrentServerFields(t *testing.T) {
	requireNative(t)
	_, signer, err := ed25519.GenerateKey(nil)
	ok(t, err)
	var missing atomic.Value
	missing.Store("")
	var admissions atomic.Int32
	f := serviceWithHTTP(t, "ws://127.0.0.1:9000", signer, func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if strings.HasSuffix(r.URL.Path, "/reserve") || strings.HasSuffix(r.URL.Path, "/join") {
				admissions.Add(1)
				http.Error(w, "unexpected admission", http.StatusBadRequest)
				return
			}
			field := missing.Load().(string)
			if field == "" || !(strings.HasSuffix(r.URL.Path, "/config") || r.URL.Path == "/v1/state") {
				next.ServeHTTP(w, r)
				return
			}
			rec := httptest.NewRecorder()
			next.ServeHTTP(rec, r)
			var reply obj
			if rec.Code != http.StatusOK || json.Unmarshal(rec.Body.Bytes(), &reply) != nil {
				t.Error("invalid room fixture")
				http.Error(w, "invalid room fixture", http.StatusInternalServerError)
				return
			}
			if field == "description" {
				delete(reply["rooms"].([]any)[0].(map[string]any), field)
			} else {
				delete(reply, field)
			}
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(reply)
		})
	})
	client, _ := f.client(t)
	f.enroll(t, client, f.account(t, "Maple"), false)
	missing.Store("description")
	if _, err := client.handle(f.ctx, command{Op: "state"}); !errors.Is(err, invalid) {
		t.Fatal("accepted a directory without room descriptions", err)
	}
	for _, field := range []string{"smooth_join", "smooth_rotation"} {
		missing.Store(field)
		if err := client.joinRoom(f.ctx, store.DefaultRoomID, ""); !errors.Is(err, invalid) || admissions.Load() != 0 {
			t.Fatal("attempted admission without", field, err)
		}
	}
}

func measureTrustedJoin(t *testing.T, smooth bool) {
	requireNative(t)
	_, signer, err := ed25519.GenerateKey(nil)
	ok(t, err)
	var commits atomic.Int64
	oldPacket, err := hex.DecodeString(testVoicedOpusFrame)
	ok(t, err)
	// Equivalent one-frame Opus packets with distinguishable framing (code 0 / code 3).
	// Receiver-side UI events can legitimately label in-flight old audio with the active permit.
	newPacket := append([]byte{oldPacket[0] | 3, 1}, oldPacket[1:]...)
	f := serviceWithHTTP(t, startSFU(t), signer, func(handler http.Handler) http.Handler {
		if !smooth {
			handler = ordinaryAdmission(handler)
		}
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if *startupHTTPDelay > 0 {
				select {
				case <-time.After(*startupHTTPDelay):
				case <-r.Context().Done():
					return
				}
			}
			if strings.HasSuffix(r.URL.Path, "/media-token") {
				commits.Add(1)
			}
			handler.ServeHTTP(w, r)
		})
	})
	clients := startJoinClients(t, f, false)
	a, b, c := clients[0], clients[1], clients[2]
	start := time.Now()
	aID := a.join(t).state().Identity
	waitForStartupGroup(t, start, clients[:1], aID)
	start = time.Now()
	bID := b.join(t).state().Identity
	_, old := waitForStartupGroup(t, start, clients[:2], bID)
	a.call(t, "mute", args{Entry: aID, Group: old})
	b.call(t, "mute", args{Entry: bID, Group: old})
	tick := time.NewTicker(20 * time.Millisecond)
	defer tick.Stop()
	alarm := time.NewTimer(30 * time.Second)
	defer alarm.Stop()
	sendGroup := [2]string{old, old}
	var count [2]int
	var lastOld, firstNew [2]time.Time
	var clicked, joined, firstGuest time.Time
	var lastFrame [2]time.Time
	var maxGap [2]time.Duration
	var cID string
	before := commits.Load()
	type lease struct {
		Group, PreviousGroup, Entry string
		Deadline                    int64
	}
	record := func(i int, m startupFrame, open bool) {
		t.Helper()
		if !open || m.Error != "" || m.Event == "fatal" || m.Event == "signedOut" || m.Event == "roomError" {
			t.Fatalf("client %d: event=%s error=%s data=%s", i, m.Event, m.Error, m.Data)
		}
		if m.Event == "joined" && i == 2 {
			cID = m.state().Identity
			joined = m.at
			return
		}
		if i < 2 {
			if m.Event == "room" {
				s := m.state()
				if s.Ready && len(s.Peers) == 3 && s.Group != "" {
					sendGroup[i] = s.Group
				}
			}
			if m.Event == "mediaLease" {
				var l lease
				_ = json.Unmarshal(m.Data, &l)
				if l.Deadline > 0 && l.PreviousGroup == sendGroup[i] && l.PreviousGroup != "" {
					sendGroup[i] = l.Group
				}
			}
		}
		if m.Event != "audio" {
			return
		}
		s := m.state()
		ids := []string{aID, bID, cID}
		sender := aID
		if i == 0 {
			sender = bID
		}
		if s.Sender != sender || s.Entry != ids[i] {
			return
		}
		oldVoice := bytes.Equal(s.Packet, oldPacket)
		if !oldVoice && !bytes.Equal(s.Packet, newPacket) {
			t.Fatal("unexpected decrypted Opus frame")
		}
		if i == 2 {
			if clicked.IsZero() || s.Group == old || oldVoice {
				t.Fatal("entrant received pre-join voice")
			}
			if firstGuest.IsZero() {
				firstGuest = m.at
			}
			return
		}
		if !lastFrame[i].IsZero() && !clicked.IsZero() && firstNew[i].IsZero() {
			maxGap[i] = max(maxGap[i], m.at.Sub(lastFrame[i]))
		}
		lastFrame[i] = m.at
		if oldVoice {
			count[i]++
			if firstNew[i].IsZero() {
				lastOld[i] = m.at
			}
			return
		}
		if clicked.IsZero() || s.Group == "" || s.Group == old {
			t.Fatal("wrong generation")
		}
		if firstNew[i].IsZero() {
			firstNew[i] = m.at
		}
	}
	for firstNew[0].IsZero() || firstNew[1].IsZero() || firstGuest.IsZero() {
		select {
		case <-alarm.C:
			t.Fatalf("voice timeout: warm=%v joined=%v old groups=%v/%v new voice=%v/%v guest=%v", count, cID != "", sendGroup[0] == old, sendGroup[1] == old, !firstNew[0].IsZero(), !firstNew[1].IsZero(), !firstGuest.IsZero())
		case <-tick.C:
			for i, p := range clients[:2] {
				packet := newPacket
				if sendGroup[i] == old {
					packet = oldPacket
				}
				ok(t, p.input.Encode(command{Op: "voice", Args: args{Group: sendGroup[i], Packet: packet}}))
			}
		case m, open := <-a.out:
			record(0, m, open)
		case m, open := <-b.out:
			record(1, m, open)
		case m, open := <-c.out:
			record(2, m, open)
		}
		if clicked.IsZero() && min(count[0], count[1]) >= 25 {
			c.seq++
			clicked = time.Now()
			ok(t, c.input.Encode(command{ID: c.seq, Op: "join", Args: args{ID: store.DefaultRoomID, Key: "measure"}}))
		}
	}
	var entrant struct{ Ready, Muted bool }
	ok(t, json.Unmarshal(c.call(t, "room", args{}).Data, &entrant))
	if !entrant.Ready || !entrant.Muted {
		t.Fatal("entrant's initial microphone or lease state")
	}
	if (commits.Load() > before) != smooth {
		t.Fatal("unexpected admission path")
	}
	t.Logf("VOICE A_to_B_ms=%d B_to_A_ms=%d C_click_to_first_A_ms=%d C_click_to_joined_ms=%d A_to_B_max_ms=%d B_to_A_max_ms=%d", firstNew[1].Sub(lastOld[1]).Milliseconds(), firstNew[0].Sub(lastOld[0]).Milliseconds(), firstGuest.Sub(clicked).Milliseconds(), joined.Sub(clicked).Milliseconds(), maxGap[1].Milliseconds(), maxGap[0].Milliseconds())
}

func startJoinClients(t *testing.T, f fixture, missingTrust bool) []*startupClient {
	t.Helper()
	var devices []startupDevice
	for _, name := range []string{"Alice", "Bob", "Charlie"} {
		devices = append(devices, enrollStartupDevice(t, f, name))
	}
	for i, d := range devices {
		for j, peer := range devices {
			if i != j && !(missingTrust && i == 1 && j == 2) {
				s := peer.enrolled.session
				ok(t, d.enrolled.social(f.ctx, "trust", s.Member.ID, s.Device.AccountKey, s.Device.LeafKey(), s.Member.Name))
			}
		}
	}
	var clients []*startupClient
	for _, d := range devices {
		clients = append(clients, startProtocol(t, f, d))
	}
	return clients
}

// Interrupt the real candidate after the server has accepted it and before
// the entrant even knows the target generation. Retry with B missing trust in C.
func TestSmoothJoinCancelAndMissingTrust(t *testing.T) {
	if *startupProtocol == "" {
		t.Skip("set -chirp-startup-protocol to run the three Windows clients")
	}
	requireNative(t)
	_, signer, err := ed25519.GenerateKey(nil)
	ok(t, err)
	var intercept, observing, loseCommitReply atomic.Bool
	var declines, packages atomic.Int64
	type reservation struct{ entry, bearer string }
	held := make(chan reservation, 1)
	f := serviceWithHTTP(t, startSFU(t), signer, func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if (observing.Load() || loseCommitReply.Load()) && strings.HasSuffix(r.URL.Path, "/action") {
				data, err := io.ReadAll(r.Body)
				if err != nil {
					return
				}
				r.Body = io.NopCloser(bytes.NewReader(data))
				var q group.Request
				if json.Unmarshal(data, &q) == nil {
					if q.Operation == "admit_commit" && loseCommitReply.CompareAndSwap(true, false) {
						rec := httptest.NewRecorder()
						next.ServeHTTP(rec, r)
						var s group.Snapshot
						if rec.Code != 200 || json.Unmarshal(rec.Body.Bytes(), &s) != nil || s.JoinStatus != "committed" {
							t.Error("expected committed reply before simulated transport loss")
						}
						http.Error(w, "transient transport failure", http.StatusServiceUnavailable)
						return
					}
					if q.Operation == "admit_prepare" && intercept.CompareAndSwap(true, false) {
						rec := httptest.NewRecorder()
						next.ServeHTTP(rec, r)
						var s group.Snapshot
						if rec.Code != 200 || json.Unmarshal(rec.Body.Bytes(), &s) != nil || s.Join == nil {
							t.Error("did not establish candidate")
						}
						held <- reservation{q.EntryID, strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")}
						select {
						case <-r.Context().Done():
						case <-time.After(8 * time.Second):
						}
						return
					}
					if q.Operation == "admit_consent" && q.Consent != nil && !q.Consent.Approved {
						declines.Add(1)
					}
					if observing.Load() && q.Operation == "admit_package" {
						packages.Add(1)
					}
				}
			}
			next.ServeHTTP(w, r)
		})
	})
	clients := startJoinClients(t, f, true)
	a, b, c := clients[0], clients[1], clients[2]
	start := time.Now()
	aID := a.join(t).state().Identity
	waitForStartupGroup(t, start, clients[:1], aID)
	start = time.Now()
	loseCommitReply.Store(true)
	bID := b.join(t).state().Identity
	_, old := waitForStartupGroup(t, start, clients[:2], bID)
	if loseCommitReply.Load() {
		t.Fatal("entrant skipped commit retry test")
	}
	// The first prepared admission uses slot 1. Its following routine epoch uses slot 0.
	for _, p := range clients[:2] {
		p.wait(t, start, "first rotation after admission", func(m startupFrame) bool {
			if m.Event != "room" {
				return false
			}
			var s struct {
				Ready       bool
				Group       string
				Information group.RoomInformation
			}
			return json.Unmarshal(m.Data, &s) == nil && s.Ready && s.Group == old && s.Information.KeyEpoch >= 1
		})
	}
	firstVoice(t, a, b, aID, bID, old)
	observing.Store(true)
	intercept.Store(true)
	c.seq++
	ok(t, c.input.Encode(command{ID: c.seq, Op: "join", Args: args{ID: store.DefaultRoomID, Key: "cancel-probe"}}))
	var hold reservation
	select {
	case hold = <-held:
	case <-time.After(10 * time.Second):
		t.Fatal("entrant did not prepare")
	}
	list, err := f.db.ActiveRoomMembers(f.ctx)
	ok(t, err)
	if len(list) != 2 {
		t.Fatal("candidate entered directory")
	}
	_, err = request(f.ctx, "test", "POST", f.origin+"/v1/rooms/"+store.DefaultRoomID+"/media-token", obj{"entry_id": hold.entry}, hold.bearer, nil, nil, 65536)
	var remote *apiError
	if !errors.As(err, &remote) || remote.status != 409 {
		t.Fatal("candidate had media access", err)
	}
	c.call(t, "cancelJoin", args{Key: "cancel-probe"})
	for _, p := range clients[:2] {
		s := p.call(t, "room", args{}).state()
		if !s.Ready || s.Group != old || len(s.Peers) != 2 {
			t.Fatal("canceled candidate interrupted the original room")
		}
	}
	// Inspect the exact reservation after cancellation, before the new attempt.
	member, err := f.db.MemberByCredential(f.ctx, hold.bearer)
	ok(t, err)
	reserved, err := f.db.ReservationAllowed(f.ctx, store.DefaultRoomID, member, hold.entry)
	ok(t, err)
	if reserved {
		t.Fatal("reservation survived user cancellation")
	}
	start = time.Now()
	startFeedbackJoin(t, c, "declined")
	joinPhase(t, c, start, "declined", "fallback")
	c.call(t, "cancelJoin", args{Key: "declined"})
	for _, p := range clients[:2] {
		s := p.call(t, "room", args{}).state()
		if !s.Ready || s.Group != old || len(s.Peers) != 2 {
			t.Fatal("declining ordinary admission interrupted the original call")
		}
	}
	start = time.Now()
	startFeedbackJoin(t, c, "retry")
	joinPhase(t, c, start, "retry", "fallback")
	c.call(t, "continueJoin", args{Key: "retry"})
	for _, p := range clients {
		p.room(t, start, "ordinary mutual-trust verification", func(s startupState) bool { return !s.Ready && s.Status == "verify" && len(s.Peers) == 3 })
	}
	if declines.Load() == 0 || packages.Load() != 0 {
		t.Fatal("incomplete trust began distributing candidate key packages")
	}
}

func TestSmoothJoinBeforeScheduledSwitch(t *testing.T) {
	if *startupProtocol == "" {
		t.Skip("set -chirp-startup-protocol to run the three Windows clients")
	}
	requireNative(t)
	f := service(t, startSFU(t))
	clients := startJoinClients(t, f, false)
	a, b, c := clients[0], clients[1], clients[2]
	start := time.Now()
	aID := a.join(t).state().Identity
	waitForStartupGroup(t, start, clients[:1], aID)
	start = time.Now()
	bID := b.join(t).state().Identity
	_, old := waitForStartupGroup(t, start, clients[:2], bID)
	var info group.RoomInformation
	a.wait(t, start, "fully prepared two-member routine rotation", func(m startupFrame) bool {
		if m.Event != "room" || m.state().Group != old {
			return false
		}
		var s struct{ Information group.RoomInformation }
		if json.Unmarshal(m.Data, &s) != nil || s.Information.RotationPhase != "ready" {
			return false
		}
		info = s.Information
		return true
	})
	click := time.Now()
	cID := c.join(t).state().Identity
	ready, id := waitForStartupGroup(t, click, clients, cID)
	if id == old || ready.UnixMilli() >= info.NextRotationAtMS {
		t.Fatal("addition waited for the previous scheduled switch")
	}
	firstVoice(t, a, c, aID, cID, id)
}
