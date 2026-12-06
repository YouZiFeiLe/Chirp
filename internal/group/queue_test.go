package group

import (
	"bytes"
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	v5 "gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testadmin"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testclient"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testdb"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testidentity"
)

type queuePeer struct {
	hubPeer
	prepare Request
}

func newQueuePeer(h *roomHub, name string) queuePeer {
	p := peer(name)
	b := testidentity.New(name).Binding(*h.identityPolicy, p.identity(), base64.StdEncoding.EncodeToString(p.key))
	return queuePeer{p, Request{Operation: "admit_prepare", RoomID: h.roomID, EntryID: testEntryID, ServerID: h.serverID,
		SmoothJoin: true, SmoothRotation: true, Binding: &b}}
}

func (p queuePeer) send(h *roomHub, r Request) (Snapshot, error) {
	return h.applyAdmission(p.member, p.key, randomID(), r, nil)
}

func (p queuePeer) expect(t *testing.T, h *roomHub, status string, position int) Snapshot {
	t.Helper()
	s, err := p.send(h, p.prepare)
	if err != nil || s.JoinStatus != status || s.QueuePosition != position {
		t.Fatalf("%s: got %q position %d, %v", p.member.ID, s.JoinStatus, s.QueuePosition, err)
	}
	if position > 0 && (s.Join != nil || len(s.Members) != 0 || s.Welcome != "" || s.LeaseMS != 0 ||
		s.RetryAfterMS != 500 || s.QueueIdleMS != 4000) {
		t.Fatal("invalid waiting response")
	}
	return s
}

func readyQueue(t *testing.T) (*Server, *roomHub, *time.Time) {
	t.Helper()
	s := New(&identityStore{}, DefaultPolicy(), slog.Default(), testOrigin)
	h := s.hubs[store.DefaultRoomID]
	now := time.Now()
	h.now = func() time.Time { return now }
	resident := peer("resident")
	complete(t, h, resident)
	bindHTTPPeer(h, resident)
	return s, h, &now
}

func TestQueueOrderBindingAndCancellation(t *testing.T) {
	s, h, _ := readyQueue(t)
	a, b, c, d := newQueuePeer(h, "a"), newQueuePeer(h, "b"), newQueuePeer(h, "c"), newQueuePeer(h, "d")
	active := a.expect(t, h, "pending", 0)
	changed := h.changed
	b.expect(t, h, "busy", 1)
	c.expect(t, h, "busy", 2)
	b.expect(t, h, "busy", 1)
	if retry := a.expect(t, h, "pending", 0); retry.Join.Generation != active.Join.Generation {
		t.Fatal("candidate retry lost its turn")
	}
	if stats := s.RuntimeStats(); stats.Waiting != 2 || stats.PendingJoins != 1 || stats.Participants != 1 || stats.ActiveRooms != 1 || changed != h.changed {
		t.Fatal("queue altered resident state", stats)
	}
	other := newQueuePeer(h, "b")
	if _, err := other.send(h, other.prepare); !errors.Is(err, ErrBinding) {
		t.Fatal("another binding claimed a waiting position", err)
	}
	cancel := Request{Operation: "admit_cancel", ServerID: h.serverID, RoomID: h.roomID, EntryID: testEntryID}
	if _, err := other.send(h, cancel); !errors.Is(err, ErrBinding) {
		t.Fatal("another key cancelled a waiting position", err)
	}
	if result, err := b.send(h, cancel); err != nil || result.JoinStatus != "aborted" {
		t.Fatal("queue cancellation failed", err)
	}
	c.expect(t, h, "busy", 1)
	h.remove(a.identity())
	d.expect(t, h, "busy", 2) // A new arrival cannot overtake the head.
	next := c.expect(t, h, "pending", 0)
	if next.Join.Generation == active.Join.Generation || next.Join.Entrant != c.identity() {
		t.Fatal("reused the cancelled candidate")
	}
	if _, err := c.send(h, cancel); !errors.Is(err, ErrStale) || h.pending == nil {
		t.Fatal("late queue cancellation affected the new candidate", err)
	}
	h.removeLogin(d.member.ParticipantIdentity())
	if stats := s.RuntimeStats(); stats.Waiting != 0 || stats.PendingJoins != 1 {
		t.Fatal("login removal lost its scope", stats)
	}
}

func TestQueueExpiryAndRuntimeReadOnly(t *testing.T) {
	s, h, now := readyQueue(t)
	a, b, c := newQueuePeer(h, "a"), newQueuePeer(h, "b"), newQueuePeer(h, "c")
	a.expect(t, h, "pending", 0)
	b.expect(t, h, "busy", 1)
	c.expect(t, h, "busy", 2)
	*now = now.Add(time.Second)
	c.expect(t, h, "busy", 2)
	*now = now.Add(queueIdle - time.Second)
	if stats := s.RuntimeStats(); stats.Waiting != 1 || len(h.queue) != 2 {
		t.Fatal("sampling should ignore stale positions without mutating the room", stats)
	}
	b.expect(t, h, "busy", 2)
	c.expect(t, h, "busy", 1)
	h.reconcile(nil, false)
	h.reconcile(nil, false)
	stats := s.RuntimeStats()
	if stats.Waiting != 0 || stats.PendingJoins != 0 || stats.SuspendedRooms != 1 || stats.AuthorityPauses != 1 {
		t.Fatal("suspension did not release attempts or counted the same pause twice", stats)
	}
	*now = now.Add(h.policy.HeartbeatTimeout)
	if stats := s.RuntimeStats(); stats.Participants != 0 || stats.ActiveRooms != 0 || len(h.members) != 1 {
		t.Fatal("dashboard expired or counted a stale member", stats)
	}
}

func TestConcurrentQueueHasOneCandidateAndBoundedDistinctPositions(t *testing.T) {
	s, h, _ := readyQueue(t)
	type result struct {
		state Snapshot
		err   error
	}
	out := make(chan result, maxWaiting+2)
	start := make(chan struct{})
	var wg sync.WaitGroup
	for i := range cap(out) {
		p := newQueuePeer(h, fmt.Sprintf("entrant%d", i))
		wg.Go(func() {
			<-start
			state, err := p.send(h, p.prepare)
			_ = s.RuntimeStats()
			out <- result{state, err}
		})
	}
	close(start)
	wg.Wait()
	close(out)
	positions := map[int]bool{}
	var full, active int
	for result := range out {
		switch {
		case errors.Is(result.err, errQueueFull):
			full++
		case result.err != nil:
			t.Fatal(result.err)
		case result.state.JoinStatus == "pending":
			active++
		case result.state.JoinStatus == "busy":
			pos := result.state.QueuePosition
			if pos < 1 || pos > maxWaiting || positions[pos] {
				t.Fatal("invalid position", pos)
			}
			positions[pos] = true
		default:
			t.Fatal("unexpected status", result.state.JoinStatus)
		}
	}
	if full != 1 || active != 1 || len(positions) != maxWaiting {
		t.Fatal("unexpected capacity", full, active, len(positions))
	}
	h.end()
	if stats := s.RuntimeStats(); stats.Waiting != 0 || stats.PendingJoins != 0 {
		t.Fatal("ending the room retained admission attempts", stats)
	}
}

// Exercise actual SQLite reservations, the HTTP signatures and the same
// request retries native clients send. Only the established resident is mocked.
func TestQueueHTTPRechecksExactReservationOnEveryPrepare(t *testing.T) {
	ctx := t.Context()
	db, err := store.Open(ctx, testdb.Path(t))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	s := New(db, DefaultPolicy(), slog.Default(), testOrigin)
	h := s.hubs[store.DefaultRoomID]
	resident := peer("resident")
	complete(t, h, resident)
	bindHTTPPeer(h, resident)
	type applicant struct {
		member store.Member
		entry  store.RoomAdmission
		send   func(operation string) *httptest.ResponseRecorder
	}
	reserve := func(name string) applicant {
		t.Helper()
		m, token, device, err := testclient.AddMemberWithDevice(ctx, db, name)
		if err != nil {
			t.Fatal(err)
		}
		entry, err := db.ReserveRoom(ctx, m, h.roomID, 1, 0)
		if err != nil {
			t.Fatal(err)
		}
		pub, key, err := ed25519.GenerateKey(nil)
		if err != nil {
			t.Fatal(err)
		}
		public := base64.StdEncoding.EncodeToString(pub)
		binding := device.Binding(*h.identityPolicy, entry.Identity(), public)
		return applicant{m, entry, func(operation string) *httptest.ResponseRecorder {
			r := Request{Operation: operation, ServerID: h.serverID, RoomID: h.roomID, EntryID: entry.EntryID}
			if operation == "admit_prepare" {
				r.SmoothJoin, r.SmoothRotation, r.Binding = true, true, &binding
			}
			body, err := json.Marshal(r)
			if err != nil {
				t.Fatal(err)
			}
			req := httptest.NewRequest("POST", "/v1/group/rooms/"+h.roomID+"/action", bytes.NewReader(body))
			stamp, nonce := strconv.FormatInt(time.Now().Unix(), 10), randomID()
			req.Header.Set("Authorization", "Bearer "+token)
			req.Header.Set("X-Chirp-Time", stamp)
			req.Header.Set("X-Chirp-Nonce", nonce)
			req.Header.Set("X-Chirp-Key", public)
			req.Header.Set("X-Chirp-Signature", v5.Sign(key, proofMessage(entry.Identity(), h.roomID, "action", stamp, nonce, body)))
			rec := httptest.NewRecorder()
			s.ServeHTTP(rec, req)
			return rec
		}}
	}
	a, b, c := reserve("Alice"), reserve("Bob"), reserve("Carol")
	if w := a.send("admit_prepare"); w.Code != 200 || !strings.Contains(w.Body.String(), `"join_status":"pending"`) {
		t.Fatal("first candidate", w.Code, w.Body.String())
	}
	for i, applicant := range []applicant{b, c} {
		w := applicant.send("admit_prepare")
		body := w.Body.String()
		if w.Code != 200 || !strings.Contains(body, `"join_status":"busy"`) || !strings.Contains(body, fmt.Sprintf(`"queue_position":%d`, i+1)) ||
			!strings.Contains(body, `"retry_after_ms":500`) || !strings.Contains(body, `"queue_idle_ms":4000`) ||
			strings.Contains(body, a.entry.Identity()) || strings.Contains(body, resident.identity()) || strings.Contains(body, "join_candidate") {
			t.Fatal("unexpected queue response", w.Code, body)
		}
		if ok, err := db.AdmissionAllowed(ctx, h.roomID, applicant.entry.Identity()); err != nil || ok {
			t.Fatal("queued caller has an active admission", err)
		}
	}
	if w := b.send("lease"); w.Code != 409 || !strings.Contains(w.Body.String(), "ADMISSION_EXPIRED") {
		t.Fatal("waiting entry received a lease", w.Code)
	}
	if w := b.send("admit_commit"); w.Code != 403 || !strings.Contains(w.Body.String(), "V5_IDENTITY_INVALID") {
		t.Fatal("expected candidate identity check for commit", w.Code)
	}
	if stats := s.RuntimeStats(); stats.LeaseLatency.Count != 1 || stats.CommitLatency.Count != 1 || stats.JoinsCommitted != 0 {
		t.Fatal("request latency and successful joins must be counted separately", stats)
	}
	if _, err := db.ReserveRoom(ctx, b.member, h.roomID, 2, 0); err != nil {
		t.Fatal(err)
	}
	if w := b.send("admit_prepare"); w.Code != 409 || !strings.Contains(w.Body.String(), "ADMISSION_EXPIRED") {
		t.Fatal("superseded reservation remained usable", w.Code)
	}
	if err := db.CancelReservation(ctx, a.member, h.roomID, a.entry.EntryID); err != nil {
		t.Fatal(err)
	}
	h.checkReservation(ctx, db)
	if w := c.send("admit_prepare"); w.Code != 200 || !strings.Contains(w.Body.String(), `"join_status":"pending"`) || h.pending.entrant != c.entry.Identity() {
		t.Fatal("next valid reservation did not advance", w.Code, w.Body.String())
	}
	d := reserve("Dana")
	if w := d.send("admit_prepare"); w.Code != 200 || !strings.Contains(w.Body.String(), `"join_status":"busy"`) {
		t.Fatal("expected waiter", w.Code)
	}
	admin := testadmin.Session(t, db)
	if _, err := db.SetMaintenance(ctx, admin.Value, 0, 5); err != nil {
		t.Fatal(err)
	}
	h.checkReservation(ctx, db)
	if stats := s.RuntimeStats(); stats.Waiting != 0 || stats.PendingJoins != 0 || stats.Participants != 1 {
		t.Fatal("maintenance must preserve the resident only", stats)
	}
	if _, err := db.SetMaintenance(ctx, admin.Value, 1, 0); err != nil {
		t.Fatal(err)
	}
	for _, old := range []applicant{c, d} {
		if w := old.send("admit_prepare"); w.Code != 409 || !strings.Contains(w.Body.String(), "ADMISSION_EXPIRED") {
			t.Fatal("maintenance revived an old attempt", w.Code)
		}
	}
}
