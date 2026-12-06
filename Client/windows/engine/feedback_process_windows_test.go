package main

import (
	"bytes"
	"crypto/ed25519"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/group"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func startFeedbackJoin(t *testing.T, p *startupClient, key string) uint64 {
	t.Helper()
	p.seq++
	ok(t, p.input.Encode(command{ID: p.seq, Op: "join", Args: args{Key: key, ID: store.DefaultRoomID, AskFallback: true}}))
	return p.seq
}

func joinPhase(t *testing.T, p *startupClient, since time.Time, key, phase string) int {
	t.Helper()
	var progress struct {
		Key, Room, Phase string
		Position         int
		Until            int64
	}
	p.wait(t, since, phase, func(m startupFrame) bool {
		return m.Event == "joinProgress" && json.Unmarshal(m.Data, &progress) == nil && progress.Key == key && progress.Room == store.DefaultRoomID && progress.Phase == phase
	})
	if progress.Until <= ticks() {
		t.Fatal("missing join budget")
	}
	return progress.Position
}

func checkJoinPhases(t *testing.T, p *startupClient, key string, want ...string) {
	t.Helper()
	var got []string
	for _, m := range p.read {
		var progress struct{ Key, Phase string }
		if m.Event == "joinProgress" && json.Unmarshal(m.Data, &progress) == nil && progress.Key == key {
			got = append(got, progress.Phase)
		}
	}
	if !slices.Equal(got, want) {
		t.Fatalf("join %s reported %v, want %v", key, got, want)
	}
}

func TestFeedbackProcessQueueCancellation(t *testing.T) {
	if *startupProtocol == "" {
		t.Skip("requires three Windows protocol processes")
	}
	_, key, err := ed25519.GenerateKey(nil)
	ok(t, err)
	var hold atomic.Bool
	entered, release := make(chan struct{}), make(chan struct{}, 1)
	defer close(release)
	f := serviceWithHTTP(t, startSFU(t), key, func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if hold.Load() && strings.HasSuffix(r.URL.Path, "/action") {
				b, _ := io.ReadAll(r.Body)
				r.Body = io.NopCloser(bytes.NewReader(b))
				var q group.Request
				if json.Unmarshal(b, &q) == nil && q.Operation == "admit_prepare" && hold.CompareAndSwap(true, false) {
					rec := httptest.NewRecorder()
					next.ServeHTTP(rec, r)
					var snap group.Snapshot
					if rec.Code != 200 || json.Unmarshal(rec.Body.Bytes(), &snap) != nil || snap.JoinStatus != "pending" {
						t.Error("candidate not prepared")
					}
					close(entered)
					select {
					case <-release:
					case <-r.Context().Done():
						return
					}
					w.Header().Set("Content-Type", "application/json")
					_, _ = w.Write(rec.Body.Bytes())
					return
				}
			}
			next.ServeHTTP(w, r)
		})
	})
	clients := startJoinClients(t, f, false)
	a, b, c := clients[0], clients[1], clients[2]
	start := time.Now()
	startFeedbackJoin(t, a, "empty")
	first := a.wait(t, start, "empty room", func(m startupFrame) bool { return m.Event == "joined" }).state().Identity
	checkJoinPhases(t, a, "empty", "checkingRoom", "confirming", "joining")
	waitForStartupGroup(t, start, clients[:1], first)
	hold.Store(true)
	start = time.Now()
	startFeedbackJoin(t, b, "preparing")
	select {
	case <-entered:
	case <-time.After(5 * time.Second):
		t.Fatal("no candidate")
	}
	id := startFeedbackJoin(t, c, "waiting")
	if joinPhase(t, c, start, "waiting", "waiting") != 1 {
		t.Fatal("wrong queue position")
	}
	var sample struct{ Report store.ClientDiagnostics }
	ok(t, json.Unmarshal(c.call(t, "diagnostics", args{}).Data, &sample))
	if sample.Report.Admission != nil {
		t.Fatal("waiting entry became a formal admission")
	}
	c.call(t, "cancelJoin", args{Key: "waiting"})
	result := c.wait(t, start, "cancelled join", func(m startupFrame) bool { return m.ID == id })
	if result.Error != "JOIN_CANCELLED" {
		t.Fatalf("cancellation: %s", result.Error)
	}
	release <- struct{}{}
	second := b.wait(t, start, "promoted peer", func(m startupFrame) bool { return m.Event == "joined" }).state().Identity
	checkJoinPhases(t, b, "preparing", "checking", "preparing", "confirming", "joining")
	waitForStartupGroup(t, start, clients[:2], second)
}

func TestFeedbackProcessBackoffFallbackAndMaintenance(t *testing.T) {
	if *startupProtocol == "" {
		t.Skip("requires Windows protocol process")
	}
	_, key, err := ed25519.GenerateKey(nil)
	ok(t, err)
	type attempt struct {
		at    time.Time
		nonce string
		body  []byte
	}
	var first atomic.Pointer[attempt]
	var retried atomic.Bool
	f := serviceWithHTTP(t, startSFU(t), key, func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			// The room looked empty at click time. A participant becomes
			// visible during backoff, before the ordinary admission decision.
			if retried.Load() && r.URL.Path == "/v1/state" {
				rec := httptest.NewRecorder()
				next.ServeHTTP(rec, r)
				var state obj
				if rec.Code != 200 || json.Unmarshal(rec.Body.Bytes(), &state) != nil {
					t.Error("invalid directory fixture")
					return
				}
				target := state["rooms"].([]any)[0].(map[string]any)
				target["participants"] = []obj{{"id": "member_peer", "display_name": "Peer"}}
				w.Header().Set("Content-Type", "application/json")
				_ = json.NewEncoder(w).Encode(state)
				return
			}
			if !retried.Load() && strings.HasSuffix(r.URL.Path, "/action") {
				b, _ := io.ReadAll(r.Body)
				r.Body = io.NopCloser(bytes.NewReader(b))
				var q group.Request
				if json.Unmarshal(b, &q) == nil && q.Operation == "admit_prepare" {
					current := &attempt{time.Now(), r.Header.Get("X-Chirp-Nonce"), b}
					if first.CompareAndSwap(nil, current) {
						w.Header().Set("Retry-After", "1")
						w.Header().Set("Content-Type", "application/json")
						w.WriteHeader(429)
						_, _ = io.WriteString(w, `{"error":{"code":"JOIN_QUEUE_FULL"}}`)
						return
					}
					prev := first.Load()
					if current.at.Sub(prev.at) < 950*time.Millisecond || current.nonce == "" || current.nonce == prev.nonce || !bytes.Equal(current.body, prev.body) {
						t.Error("retry timing, nonce or binding mismatch")
					}
					retried.Store(true)
				}
			}
			next.ServeHTTP(w, r)
		})
	})
	admin := feedbackAdmin(t, f)
	p := startProtocol(t, f, enrollStartupDevice(t, f, "Alice"))
	p.call(t, "state", args{})
	start := time.Now()
	id := startFeedbackJoin(t, p, "prompt")
	joinPhase(t, p, start, "prompt", "full")
	joinPhase(t, p, start, "prompt", "fallback")
	p.call(t, "continueJoin", args{Key: "old"})
	p.call(t, "state", args{})
	p.call(t, "continueJoin", args{Key: "prompt"})
	reply := p.wait(t, start, "confirmed join", func(m startupFrame) bool { return m.ID == id })
	if reply.Error != "" || !retried.Load() {
		t.Fatalf("join failed: %s", reply.Error)
	}
	entry := p.wait(t, start, "joined", func(m startupFrame) bool { return m.Event == "joined" }).state().Identity
	_, groupID := waitForStartupGroup(t, start, []*startupClient{p}, entry)
	// Keep the switch pending at its explicit decision. The same actor must
	// still process the original call and a fresh directory observation.
	target, err := f.db.CreateRoom(f.ctx, "Second")
	ok(t, err)
	p.seq++
	switchID := p.seq
	ok(t, p.input.Encode(command{ID: switchID, Op: "join", Args: args{ID: target.RoomID, Key: "switch", AskFallback: true}}))
	p.wait(t, start, "switch decision", func(m startupFrame) bool {
		var progress struct{ Key, Room, Phase string }
		return m.Event == "joinProgress" && json.Unmarshal(m.Data, &progress) == nil && progress.Key == "switch" && progress.Room == target.RoomID && progress.Phase == "fallback"
	})
	p.room(t, time.Now().Add(3100*time.Millisecond), "original call while waiting", func(s startupState) bool { return s.Ready && s.Entry == entry && s.Group == groupID })
	window, err := f.db.SetMaintenance(f.ctx, admin, 0, 1)
	ok(t, err)
	p.call(t, "state", args{})
	stopped := p.wait(t, start, "maintenance ends uncommitted switch", func(m startupFrame) bool { return m.ID == switchID })
	if stopped.Error != "MAINTENANCE_ACTIVE" {
		t.Fatalf("switch result %s", stopped.Error)
	}
	var sample struct {
		Login  string
		Report store.ClientDiagnostics
	}
	ok(t, json.Unmarshal(p.call(t, "diagnostics", args{}).Data, &sample))
	if a := sample.Report.Admission; a == nil || sample.Login+"."+a.EntryID != entry || a.RoomID != store.DefaultRoomID {
		t.Fatal("wrong diagnostic entry")
	}
	p.seq++
	ok(t, p.input.Encode(command{ID: p.seq, Op: "upload"}))
	rejected := p.wait(t, start, "maintenance rejection", func(m startupFrame) bool { return m.ID == p.seq })
	if rejected.Error != "MAINTENANCE_ACTIVE" {
		t.Fatalf("unexpected upload result %s", rejected.Error)
	}
	p.room(t, time.Now().Add(3100*time.Millisecond), "renewed call during maintenance", func(s startupState) bool { return s.Ready && s.Entry == entry && s.Group == groupID })
	_, err = f.db.SetMaintenance(f.ctx, admin, window.Revision, 0)
	ok(t, err)
	p.call(t, "state", args{})
	p.call(t, "leave", args{})
}
