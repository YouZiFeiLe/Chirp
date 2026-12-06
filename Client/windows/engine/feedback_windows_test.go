package main

import (
	"context"
	"crypto/ed25519"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/group"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func feedbackAdmin(t *testing.T, f fixture) string {
	t.Helper()
	a := store.PasskeyAccount{ID: store.NewPasskeyID(), Nickname: "Operator", CredentialID: random(16), CredentialJSON: []byte("{}")}
	reg, err := f.db.RegisterPasskey(f.ctx, a)
	ok(t, err)
	_, err = f.db.BootstrapAdministrator(f.ctx, reg.RequestID)
	ok(t, err)
	id := rawURL(random(32))
	_, err = f.db.FinishPasskeyLogin(f.ctx, a, a.CredentialJSON, id, time.Now().Add(time.Hour))
	ok(t, err)
	return id
}

func TestFeedbackDiscovery(t *testing.T) {
	var omitted atomic.Value
	_, key, err := ed25519.GenerateKey(nil)
	ok(t, err)
	f := serviceWithHTTP(t, "ws://127.0.0.1:9000", key, func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			rec := httptest.NewRecorder()
			next.ServeHTTP(rec, r)
			var reply map[string]any
			if err := json.Unmarshal(rec.Body.Bytes(), &reply); err != nil {
				t.Error(err)
				return
			}
			if missing, ok := omitted.Load().(string); ok {
				delete(reply["capabilities"].(map[string]any), missing)
			}
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(reply)
		})
	})
	_, err = detect(f.ctx, f.origin, true)
	ok(t, err)
	for _, missing := range []string{"diagnostics", "attachment_delivery_summary", "join_queue", "maintenance"} {
		t.Run(missing, func(t *testing.T) {
			omitted.Store(missing)
			if _, err := detect(f.ctx, f.origin, true); !errors.Is(err, invalid) {
				t.Fatalf("missing capability accepted: %v", err)
			}
		})
	}
}

func TestFeedbackMaintenanceAndDiagnostics(t *testing.T) {
	requireNative(t)
	f := service(t, "ws://127.0.0.1:9000")
	admin := feedbackAdmin(t, f)
	e, _ := f.client(t)
	f.enroll(t, e, f.account(t, "Alice"), false)
	owner := e.session
	window, err := f.db.SetMaintenance(f.ctx, admin, 0, 3)
	ok(t, err)
	_, err = e.handle(f.ctx, command{Op: "state"})
	ok(t, err)
	if e.maintenance != window || !e.maintenance.Active {
		t.Fatal("missing window")
	}
	for _, op := range []string{"join", "upload"} {
		if _, err := e.handle(f.ctx, command{Op: op}); !errors.Is(err, errMaintenance) {
			t.Fatalf("%s: %v", op, err)
		}
	}
	data, err := e.handle(f.ctx, command{Op: "diagnostics"})
	ok(t, err)
	reply := data.(obj)
	d := reply["report"].(store.ClientDiagnostics)
	if reply["login"] != owner.Identity || d.Admission != nil || d.CredentialExpiresAt != owner.Expires || d.DeviceExpiresAt == 0 || e.session != owner || e.room != nil {
		t.Fatal("diagnostic sample changed or mismatched login")
	}
	_, err = f.db.SetMaintenance(f.ctx, admin, window.Revision, 0)
	ok(t, err)
	_, err = e.handle(f.ctx, command{Op: "state"})
	ok(t, err)
	if e.maintenance.Active {
		t.Fatal("explicit reopen ignored")
	}
	refusal := &apiError{code: "MAINTENANCE_ACTIVE", status: 503, authenticated: true}
	calls := 0
	err = retryAttachment(f.ctx, func(context.Context) error { calls++; return refusal })
	if err != refusal || calls != 1 || retryableJoinReply(err) || signedOutError(err) {
		t.Fatal("maintenance treated as transient or sign-out")
	}
}

func TestMaintenanceRequiresExplicitCurrentWindow(t *testing.T) {
	e := engine{directoryServer: "server", maintenance: store.MaintenanceWindow{Active: true, Revision: 3, StartedAt: 10, DeadlineAt: 20}}
	for _, raw := range []string{
		`{"revision":4,"started_at":0,"deadline_at":0}`,
		`{"revision":4,"active":false}`,
		`{"revision":2,"active":false,"started_at":0,"deadline_at":0}`,
		`{"revision":3,"active":false,"started_at":0,"deadline_at":0}`,
		`{"revision":4,"active":true,"started_at":20,"deadline_at":20}`,
	} {
		var w directoryWindow
		if json.Unmarshal([]byte(raw), &w) == nil && e.acceptWindow(&w, "server", 30) {
			t.Fatalf("accepted incomplete or stale window %s", raw)
		}
	}
	for _, raw := range []string{
		`{"revision":3,"active":true,"started_at":10,"deadline_at":20}`,
		`{"revision":4,"active":false,"started_at":0,"deadline_at":0}`,
	} {
		var w directoryWindow
		ok(t, json.Unmarshal([]byte(raw), &w))
		if !e.acceptWindow(&w, "server", 30) {
			t.Fatal("rejected overdue or explicitly reopened window")
		}
	}
}

func TestFeedbackQueueAndApproval(t *testing.T) {
	valid := group.Snapshot{QueuePosition: 2, RetryAfterMS: 500, QueueIdleMS: 4000}
	if !validQueue(valid) {
		t.Fatal("valid queue rejected")
	}
	for _, change := range []func(*group.Snapshot){
		func(s *group.Snapshot) { s.QueuePosition = 0 }, func(s *group.Snapshot) { s.QueuePosition = 65 },
		func(s *group.Snapshot) { s.RetryAfterMS = 0 }, func(s *group.Snapshot) { s.QueueIdleMS = 499 },
		func(s *group.Snapshot) { s.Join = &group.JoinCandidate{} },
	} {
		s := valid
		change(&s)
		if validQueue(s) {
			t.Fatal("invalid queue accepted")
		}
	}
	var e engine
	if !errors.Is(e.waitForJoin(t.Context(), time.Second, ticks()+10), errJoinTimeout) {
		t.Fatal("wait exceeded admission budget")
	}
	if !errors.Is(e.confirmFallback(t.Context(), &activeRoom{}, time.Now().Unix(), joinDeclined), errJoinTimeout) {
		t.Fatal("expired proof offered ordinary admission")
	}
	for _, accept := range []bool{false, true} {
		a := e.joins.begin(t.Context(), "current")
		e.notify = func(event string, data any) {
			if event != "joinProgress" || data.(obj)["phase"] != "fallback" {
				t.Fatal("missing confirmation")
			}
			e.joins.approveFallback("old")
			if len(a.approval) != 0 {
				t.Fatal("wrong approval applied")
			}
			if accept {
				e.joins.approveFallback("current")
			} else {
				e.joins.cancel("current")
			}
		}
		err := e.confirmFallback(a.ctx, &activeRoom{attemptKey: a.key}, time.Now().Unix()+5, joinDeclined)
		if accept && err != nil || !accept && !errors.Is(err, context.Canceled) {
			t.Fatalf("approval %v: %v", accept, err)
		}
		e.joins.finish(a)
	}
}

func TestMaintenanceOnlyStopsUnreservedFiles(t *testing.T) {
	s := attachmentFixture(t)
	pending, active := fixtureFile(s, 1, 64), fixtureFile(s, 2, 64)
	pending.source, active.source = "selected", "selected"
	active.reservationAttempted = true
	s.files[pending.d.Info.ID], s.files[active.d.Info.ID] = pending, active
	s.blockUnreserved()
	if !errors.Is(pending.publish(s.ctx, pending.d), errMaintenance) || active.blockedBeforeReservation {
		t.Fatal("maintenance must stop only work without a submitted reservation")
	}
}

func TestFeedbackDeliveryScopeAndRetention(t *testing.T) {
	s := attachmentFixture(t)
	v := fixtureFile(s, 9, 64)
	id := v.d.Info.ID
	r := fixtureRemote(v, "delivered", 3)
	r.Delivery = &deliveryCounts{Pending: new(0), Received: new(1), Skipped: new(1)}
	v.source = "selected"
	v.recipients = []string{"first", "second"}
	s.files[id] = v
	s.rememberSent(v, r)
	delete(s.files, id)
	sent := s.sent[id]
	if sent.report(r, s.room, id, false) == nil || sent.report(r, s.room, id, true) != nil {
		t.Fatal("catalog cannot prove cleanup")
	}
	for _, change := range []func(*remoteFile){
		func(r *remoteFile) { r.Delivery = nil }, func(r *remoteFile) { r.Digest = "other" },
		func(r *remoteFile) { r.Delivery = &deliveryCounts{Received: new(2)} },
		func(r *remoteFile) { r.Delivery = &deliveryCounts{Pending: new(0), Received: new(3), Skipped: new(0)} },
		func(r *remoteFile) { r.Delivery = &deliveryCounts{Pending: new(1), Received: new(1), Skipped: new(0)} },
		func(r *remoteFile) { r.ServerCopy = "removed" },
	} {
		other := r
		change(&other)
		if sent.report(other, s.room, id, false) != nil {
			t.Fatal("unmatched delivery displayed")
		}
	}
	s.credential = "fixture"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.Method != "GET" || req.URL.Path != "/"+id || req.Header.Get("X-Chirp-Entry") != "entry_a" || req.Header.Get("Authorization") != "Bearer fixture" {
			t.Error("detail scope")
		}
		detail := r
		detail.ServerCopy = "cleanup_pending"
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(detail)
	}))
	defer server.Close()
	s.base = server.URL
	a := args{Entry: s.entry, Revision: s.revision, ID: id}
	data, err := s.command(s.ctx, "deliveryDetail", a)
	ok(t, err)
	if data.(obj)["report"].(*deliveryReport).Copy != "cleanup_pending" {
		t.Fatal("incorrect cleanup state")
	}
	old := a
	old.Revision = "retired"
	if _, err = s.command(s.ctx, "deliveryDetail", old); err == nil {
		t.Fatal("retired cache accepted")
	}
	s.publishDeliveries(s.sent, nil)
	if _, err = s.command(s.ctx, "deliveryDetail", a); err == nil {
		t.Fatal("forgotten delivery remained queryable")
	}
}
