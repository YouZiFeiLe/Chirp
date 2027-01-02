//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestRoomRejoinPolicy(t *testing.T) {
	reset := &net.OpError{Net: "tcp", Op: "read", Err: errors.New("connection reset")}
	for _, err := range []error{nil, offline, context.Canceled, io.EOF, io.ErrUnexpectedEOF, net.ErrClosed,
		&net.OpError{Net: "tcp", Op: "read", Err: io.EOF},
		denied, revoked, changed, stale, noRoom, mediaFailure, failure("ROOM_STREAM_OVERFLOW"),
		&websocket.CloseError{Code: websocket.CloseNormalClosure}, &serviceError{status: 403, code: denied},
		&serviceError{status: 429, code: busy}, &serviceError{status: 503, code: offline}} {
		if roomNetworkError(err) {
			t.Fatalf("accepted non-network failure %v", err)
		}
	}
	dial := dialFailure(t.Context(), &net.OpError{Op: "dial", Net: "tcp", Err: context.DeadlineExceeded})
	if errors.Is(dial, failedDial{}) || !errors.Is(dial, offline) {
		t.Fatal("slow dial became a fast probe")
	}
	for _, err := range []error{reset, dial, context.DeadlineExceeded, &websocket.CloseError{Code: websocket.CloseAbnormalClosure}} {
		if !roomNetworkError(err) {
			t.Fatalf("lost transport evidence %v", err)
		}
	}
	l := &login{ctx: t.Context(), t: &tunnel{}}
	l.auth.Store(&directory{until: ticks() + 60000, wall: nowMS() + 60000})
	expired := failure("GROUP_LEASE_EXPIRED")
	for _, tc := range []struct {
		name, source string
		err          error
		block        func(*admission)
		want         string
	}{
		{"permit", "permit", expired, nil, "lease"},
		{"watchdog", "expiry", expired, nil, "lease"},
		{"socket", "events", reset, nil, "events"},
		{"signal", "signal", reset, nil, "signal"},
		{"heartbeat", "heartbeat", context.DeadlineExceeded, nil, "heartbeat"},
		{"not-connected", "events", reset, func(r *admission) { r.connected.Store(false) }, ""},
		{"wrong-source", "events", expired, nil, ""},
		{"round-limit", "expiry", expired, func(r *admission) { r.grant = r.live.deadline }, ""},
		{"no-lease", "expiry", expired, func(r *admission) { r.grant = 0 }, ""},
		{"valid-lease", "expiry", expired, func(r *admission) { r.grant = ticks() + 1000 }, ""},
		{"round-expired", "expiry", expired, func(r *admission) { r.live.deadline = ticks() }, ""},
		{"denied", "expiry", expired, func(r *admission) { r.deniedAt = 1 }, ""},
		{"suspended", "events", reset, func(r *admission) { r.suspended = true }, ""},
		{"forced", "events", reset, func(r *admission) { r.forcedMute = true }, ""},
		{"interrupted", "events", reset, func(r *admission) { r.interrupted = true }, ""},
		{"local", "events", reset, func(r *admission) { r.noReturn.Store(true) }, ""},
		{"authority", "events", revoked, nil, ""},
		{"closed", "events", io.EOF, nil, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			r := l.admission("friends", hx(id()), nil, nil)
			r.live, r.grant = &activeRound{deadline: ticks() + 30000}, ticks()-1
			r.connected.Store(true)
			if tc.block != nil {
				tc.block(r)
			}
			r.end(tc.source, tc.err)
			r.end("events", reset)
			if got := r.recoverableLoss(); got != tc.want {
				t.Fatalf("got %q", got)
			}
		})
	}
	p := roomRejoin{until: 60000}
	for i, delay := range []int64{400, 1000, 2000} {
		p.attempts = i
		if !p.schedule(100) || p.next != 100+delay || p.schedule(p.until-delay) {
			t.Fatal("bad backoff", i)
		}
	}
	p.attempts = 3
	if p.schedule(1) {
		t.Fatal("fourth attempt")
	}
	cancel := command{Op: "cancelRejoin", Args: arguments{ID: "one"}}
	if !cancel.interrupts(command{Op: "rejoin", Args: arguments{ID: "one"}}) ||
		cancel.interrupts(command{Op: "rejoin", Args: arguments{ID: "two"}}) ||
		cancel.interrupts(command{Op: "reconnect"}) {
		t.Fatal("cancellation escaped its outage")
	}
}

func returnMedia() roomMedia { return &microphoneMedia{rtc: newRTC()} }

// Run the real gateway and native group. Only the physical media binding
// is stubbed. Fault hooks run on the test HTTP/2 hop before signing in to
// the room, never against a user's server or saved login.
func rejoinApp(t *testing.T, f *fixture, before, after roomHook) *application {
	t.Helper()
	l, _ := f.register(t, "Dune", nil)
	if before != nil || after != nil {
		relayRoom(t, l, before, after)
	}
	l.t.log = &clientLog{now: time.Now}
	e := &application{l: l, site: &l.t.site, t: l.t, v: l.v, clock: l.t.clock,
		transport: f.transport, media: returnMedia, log: l.t.log, cache: t.TempDir(), notify: func(string, any) {}}
	l.watch(e.notify)
	t.Cleanup(func() {
		ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
		defer cancel()
		e.disconnect(ctx, true)
	})
	return e
}

func connectRoom(t *testing.T, e *application) *admission {
	t.Helper()
	invoke(t, e, "enter", previewRoom(t, e, "friends", ""))
	r := e.room.Load()
	(&roomTest{admission: r}).liveRound(t, 1)
	handled, err := e.immediate(command{Op: "roomReady", Args: arguments{Entry: r.entry}})
	if !handled {
		t.Fatal("missing ready acknowledgement")
	}
	check(t, err)
	return r
}

func rejoinArgs(t *testing.T, e *application) arguments {
	t.Helper()
	if e.visit == nil || e.visit.retry == nil {
		t.Fatal("missing room recovery")
	}
	p := e.visit.retry
	if left := p.next - ticks(); left > 0 {
		time.Sleep(time.Duration(left+1) * time.Millisecond)
	}
	return arguments{ID: p.id, Room: e.visit.room, Session: e.l.sessionID, Index: int64(p.attempts + 1)}
}

func TestRoomRejoinLease(t *testing.T) {
	var stall, recovering atomic.Bool
	var steps sync.Map
	e := rejoinApp(t, gateway(t), func(ctx context.Context, path string, _ []byte) (int, []byte) {
		if recovering.Load() {
			steps.Store(path, true)
		}
		if stall.Load() && path == "/room/group/permit" {
			<-ctx.Done()
			return 0, nil
		}
		return 0, nil
	}, nil)
	old := connectRoom(t, e)
	group := old.viewData()["group"].(string)
	check(t, old.intent(group, "mute", false))
	stall.Store(true)
	select {
	case <-old.ctx.Done():
	case <-time.After(6 * time.Second):
		t.Fatal("installed grant did not expire")
	}
	stall.Store(false)
	if !errors.Is(context.Cause(old.ctx), failure("GROUP_LEASE_EXPIRED")) {
		t.Fatal(context.Cause(old.ctx))
	}
	e.roomEnded(t.Context())
	if old.leaveKind != "admission" || old.viewData()["ready"] == true || e.room.Load() != nil {
		t.Fatal("old call is still active")
	}
	recovering.Store(true)
	e.log.generation.Store(1)
	traces := func() int {
		e.log.mu.Lock()
		defer e.log.mu.Unlock()
		count := 0
		for _, row := range e.log.pending {
			if row.op != (logOp{"room", "rejoin"}) {
				continue
			}
			d := row.details.(obj)
			if len(d) != 3 || d["attempt"] != 1 || d["loginRestored"] != false || d["cause"] != "lease" ||
				row.duration == nil || row.outcome != "succeeded" {
				t.Fatal("incomplete or identifying diagnostic")
			}
			count++
		}
		return count
	}
	a := rejoinArgs(t, e)
	row := invoke(t, e, "rejoin", a)
	fresh := e.room.Load()
	if fresh == nil || fresh.entry == old.entry || row["entry"] != fresh.entry || fresh.connected.Load() {
		t.Fatal("no fresh admission or premature success")
	}
	next := (&roomTest{admission: fresh}).liveRound(t, 1)
	if next == group || fresh.viewData()["muted"] != true || fresh.connected.Load() || traces() != 0 {
		t.Fatal("old group or microphone reused, or budget reset at first grant")
	}
	for _, path := range []string{"/me", "/state", "/status/targets", "/room/preflight", "/room/reserve", "/room/events", "/room/group/permit"} {
		if _, ok := steps.Load(path); !ok {
			t.Fatal("skipped", path)
		}
	}
	check(t, fresh.confirmConnected())
	check(t, fresh.confirmConnected())
	if traces() != 1 {
		t.Fatal("expected one diagnostic at playable media")
	}
	check(t, fresh.intent(next, "mute", false))
	if !fresh.sealVoice(next, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
		t.Fatal("new sender not usable")
	}
	fresh.end("heartbeat", context.DeadlineExceeded)
	e.roomEnded(t.Context())
	if e.visit == nil || e.visit.retry.id == a.ID || e.visit.retry.attempts != 0 {
		t.Fatal("new outage inherited old budget")
	}
	invoke(t, e, "cancelRejoin", a)
	if e.visit == nil {
		t.Fatal("stale cancellation stopped the next outage")
	}
	invoke(t, e, "cancelRejoin", arguments{ID: e.visit.retry.id})
	if e.visit != nil {
		t.Fatal("cancel did not retire visit")
	}
}

func TestRoomRejoinBudget(t *testing.T) {
	var reserves atomic.Int32
	e := rejoinApp(t, gateway(t), func(_ context.Context, path string, _ []byte) (int, []byte) {
		if path == "/room/reserve" {
			reserves.Add(1)
		}
		return 0, nil
	}, nil)
	old := connectRoom(t, e)
	old.end("events", context.DeadlineExceeded)
	e.roomEnded(t.Context())
	original := e.visit.retry
	for i := 1; i <= 3; i++ {
		a := rejoinArgs(t, e)
		invoke(t, e, "rejoin", a)
		r := e.room.Load()
		(&roomTest{admission: r}).liveRound(t, 1)
		if e.visit.retry != original || original.attempts != i || r.readyBy == 0 ||
			r.readyBy > min(ticks()+20000, original.until) {
			t.Fatal("reset budget at admission", i)
		}
		r.end("signal", context.DeadlineExceeded)
		e.roomEnded(t.Context())
	}
	if e.visit != nil || e.room.Load() != nil || reserves.Load() != 4 {
		t.Fatal("unbounded reservations")
	}
	if _, err := e.rejoin(t.Context(), arguments{ID: original.id, Index: 4}); err == nil {
		t.Fatal("fourth rejoin accepted")
	}
}

func TestRoomRejoinPreflight(t *testing.T) {
	var returning atomic.Bool
	var checks, reserves atomic.Int32
	e := rejoinApp(t, gateway(t), func(ctx context.Context, path string, _ []byte) (int, []byte) {
		if returning.Load() {
			switch path {
			case "/room/preflight":
				if checks.Add(1) == 1 {
					<-ctx.Done() // actual finite response timeout, not a server rejection
					return 503, nil
				}
			case "/room/reserve":
				reserves.Add(1)
			}
		}
		return 0, nil
	}, nil)
	r := connectRoom(t, e)
	r.end("events", context.DeadlineExceeded)
	e.roomEnded(t.Context())
	returning.Store(true)
	a := rejoinArgs(t, e)
	until := e.visit.retry.until
	for _, edit := range []func(*arguments){
		func(x *arguments) { x.Session = "old" }, func(x *arguments) { x.Room = "other" },
		func(x *arguments) { x.ID = "old" }, func(x *arguments) { x.Index++ },
	} {
		other := a
		edit(&other)
		if _, err := e.rejoin(t.Context(), other); err == nil || e.visit == nil || e.visit.retry.attempts != 0 {
			t.Fatal("foreign request used or cancelled the pending return")
		}
	}
	first := invoke(t, e, "rejoin", a)
	retry, _ := first["retry"].(obj)
	if retry["id"] != a.ID || retry["number"] != 2 || retry["until"] != until || reserves.Load() != 0 {
		t.Fatal("incorrect retry after a preflight timeout")
	}
	next := rejoinArgs(t, e)
	invoke(t, e, "rejoin", next)
	if checks.Load() != 2 || reserves.Load() != 1 || e.room.Load().entry == r.entry {
		t.Fatal("failed preflight consumed or reused a seat")
	}
	fresh := e.room.Load()
	(&roomTest{admission: fresh}).liveRound(t, 1)
	invoke(t, e, "cancelRejoin", next)
	if e.room.Load() != nil || e.visit != nil || fresh.leaveKind != "admission" {
		t.Fatal("cancellation after the grant did not release the exact seat")
	}
}

func TestRoomRejoinDeadline(t *testing.T) {
	e := rejoinApp(t, gateway(t), nil, nil)
	r := connectRoom(t, e)
	r.end("events", context.DeadlineExceeded)
	e.roomEnded(t.Context())
	invoke(t, e, "rejoin", rejoinArgs(t, e))
	fresh := e.room.Load()
	(&roomTest{admission: fresh}).liveRound(t, 1)
	fresh.gate.Lock()
	fresh.readyBy = ticks() + 25
	current, _ := fresh.receiveDeadlines()
	capped := current == fresh.readyBy
	fresh.readyBy = ticks()
	current, previous := fresh.receiveDeadlines()
	blocked := !fresh.allowed() && current == 0 && previous == 0
	fresh.gate.Unlock()
	fresh.rearmExpiry()
	if !capped || !blocked || fresh.confirmConnected() == nil {
		t.Fatal("late media escaped the attempt deadline")
	}
	select {
	case <-fresh.ctx.Done():
	case <-time.After(time.Second):
		t.Fatal("deadline did not stop media preparation")
	}
	e.roomEnded(t.Context())
	if e.visit != nil || fresh.connected.Load() {
		t.Fatal("unconfirmed media reset the attempt budget")
	}
}

func TestRoomRejoinPermitDenied(t *testing.T) {
	var refuse atomic.Bool
	e := rejoinApp(t, gateway(t), func(_ context.Context, path string, _ []byte) (int, []byte) {
		if refuse.Load() && path == "/room/group/permit" {
			return 403, pack("DENIED")
		}
		return 0, nil
	}, nil)
	r := connectRoom(t, e)
	refuse.Store(true)
	select {
	case <-r.ctx.Done():
	case <-time.After(6 * time.Second):
		t.Fatal("permit refusal did not terminate the room")
	}
	e.roomEnded(t.Context())
	if !r.noReturn.Load() || e.visit != nil || e.state()["rejoin"] != nil {
		t.Fatal("permit refusal became a recoverable timeout")
	}
}

type rejoinListener struct {
	net.Listener
	mu          sync.Mutex
	connections []net.Conn
}

func (l *rejoinListener) Accept() (net.Conn, error) {
	conn, err := l.Listener.Accept()
	if err == nil {
		l.mu.Lock()
		l.connections = append(l.connections, conn)
		l.mu.Unlock()
	}
	return conn, err
}

func (l *rejoinListener) cut() {
	l.mu.Lock()
	defer l.mu.Unlock()
	for _, conn := range l.connections {
		conn.Close()
	}
	l.connections = nil
}

func TestRoomRejoinTunnel(t *testing.T) {
	link := &rejoinListener{}
	f := gatewayWithListener(t, func(raw net.Listener) net.Listener { link.Listener = raw; return link })
	e := rejoinApp(t, f, nil, nil)
	old := connectRoom(t, e)
	marker := bytes.Clone(e.l.marker)
	link.cut()
	select {
	case <-e.l.ctx.Done():
	case <-time.After(5 * time.Second):
		t.Fatal("cut tunnel still usable")
	}
	t.Logf("login=%T room=%T", context.Cause(e.l.ctx), context.Cause(old.ctx))
	e.loginEnded()
	if e.resume == nil || e.visit == nil || e.state()["rejoin"] == nil {
		t.Fatal("lost pending return on network disconnect")
	}
	check(t, e.reconnect(t.Context(), false))
	if !bytes.Equal(marker, e.l.marker) || e.l.sessionID == old.l.sessionID || e.l.lastExit.pending {
		t.Fatal("incorrect login continuity")
	}
	row := invoke(t, e, "rejoin", rejoinArgs(t, e))
	if row["entry"] == old.entry || e.room.Load().room != old.room {
		t.Fatal("replayed old room")
	}
	(&roomTest{admission: e.room.Load()}).liveRound(t, 1)
}

func TestRoomRejoinDenied(t *testing.T) {
	for _, stage := range []string{"absent", "wrong-kind", "foreign-entry", "leave", "identity", "preflight", "reserve", "cancel", "timeout", "late"} {
		t.Run(stage, func(t *testing.T) {
			var returning atomic.Bool
			var reserves, released atomic.Int32
			var old string
			req, cancel := context.WithCancel(t.Context())
			defer cancel()
			e := rejoinApp(t, gateway(t), func(_ context.Context, path string, _ []byte) (int, []byte) {
				if !returning.Load() {
					return 0, nil
				}
				if path == "/room/reserve" {
					reserves.Add(1)
				}
				if path == "/room/"+stage {
					return 403, pack("DENIED")
				}
				if stage == "identity" && path == "/me" {
					return 200, pack(me{Account: id(), Device: id(), Name: "Guest"})
				}
				return 0, nil
			}, func(_ context.Context, path string, data []byte) (int, []byte) {
				if !returning.Load() {
					return 0, nil
				}
				if path == "/room/leave" {
					released.Add(1)
					switch stage {
					case "absent":
						return 200, pack(obj{"entry_id": old, "released": "absent"})
					case "wrong-kind":
						return 200, pack(obj{"entry_id": old, "released": "reservation"})
					case "foreign-entry":
						return 200, pack(obj{"entry_id": hx(id()), "released": "admission"})
					}
				}
				if stage == "late" && path == "/room/reserve" {
					cancel()
				}
				return 0, nil
			})
			r := connectRoom(t, e)
			old = r.entry
			returning.Store(true)
			r.end("events", context.DeadlineExceeded)
			e.roomEnded(t.Context())
			want := int32(0)
			switch stage {
			case "absent", "wrong-kind", "foreign-entry", "leave":
			case "cancel":
				invoke(t, e, "cancelRejoin", arguments{ID: e.visit.retry.id})
			case "timeout":
				e.visit.retry.until = ticks()
				e.tick(t.Context())
			default:
				if stage == "reserve" || stage == "late" {
					want = 1
				}
				if result, err := e.rejoin(req, rejoinArgs(t, e)); err == nil || result != nil {
					t.Fatal("denied or cancelled attempt retried")
				}
			}
			if e.visit != nil || e.room.Load() != nil || reserves.Load() != want {
				t.Fatal("retained visit or unexpected reserve", reserves.Load())
			}
			if stage == "late" && (released.Load() != 2 || e.l.lastExit.entry == old || e.l.lastExit.pending) {
				t.Fatal("late reservation was not released exactly")
			}
		})
	}
}

func TestRoomRejoinRemoval(t *testing.T) {
	for _, action := range []string{"leave", "room/kick", "ban-account", "ban-device", "race"} {
		t.Run(action, func(t *testing.T) {
			f := gateway(t)
			admin := activeApp(t, f, nil, "Sky")
			e := activeApp(t, f, admin.l, "Wind")
			e.media = returnMedia
			r := connectRoom(t, e)
			if action == "leave" {
				invoke(t, e, "leave", arguments{Entry: r.entry})
			} else {
				form := adminForm{Action: action, Account: hx(e.l.own.Account)}
				if action == "ban-device" {
					form.Device = hx(e.l.own.ID)
				}
				if action == "race" || action == "room/kick" {
					form = adminForm{Action: "room/kick", Room: r.room, Entry: r.entry}
				}
				if action == "race" {
					r.end("events", context.DeadlineExceeded)
				}
				adminWrite(t, admin, form)
				select {
				case <-r.ctx.Done():
				case <-time.After(6 * time.Second):
					t.Fatal("removal did not end call")
				}
				e.roomEnded(t.Context())
				if action == "race" && r.leaveKind != "absent" {
					t.Fatal("did not exercise kick before release")
				}
			}
			if e.room.Load() != nil || e.visit != nil || e.state()["rejoin"] != nil {
				t.Fatal("rejoined after removal")
			}
		})
	}
}

func TestRoomRejoinPassword(t *testing.T) {
	e := rejoinApp(t, gateway(t), nil, nil)
	const secret = "only-this-visit"
	setPassword := func(password string) {
		t.Helper()
		change, err := e.l.prepare(t.Context(), "room/password", obj{"room": "friends", "password": password})
		check(t, err)
		check(t, e.l.commit(t.Context(), change))
	}
	setPassword(secret)
	var name string
	for end := time.Now().Add(3 * time.Second); time.Now().Before(end) && name == ""; {
		for _, room := range e.l.lobby.Load().Rooms {
			if room.RoomID == "friends" && room.PasswordRequired {
				name = room.DisplayName
			}
		}
		if name == "" {
			time.Sleep(5 * time.Millisecond)
		}
	}
	attempt := hx(id()[:16])
	plan := invoke(t, e, "preflight", arguments{Room: "friends", Name: name, Attempt: attempt, Password: secret})
	invoke(t, e, "enter", arguments{ID: plan["id"].(string), Attempt: attempt})
	mem := e.visit.password
	for i := 0; i < 2; i++ {
		r := e.room.Load()
		(&roomTest{admission: r}).liveRound(t, 1)
		check(t, r.confirmConnected())
		r.end("events", context.DeadlineExceeded)
		e.roomEnded(t.Context())
		if bytes.Contains(pack(e.visit.offer()), []byte(secret)) {
			t.Fatal("password exposed in recovery offer")
		}
		if i == 0 {
			invoke(t, e, "rejoin", rejoinArgs(t, e))
			continue
		}
		setPassword("changed-before-return")
		if _, err := e.rejoin(t.Context(), rejoinArgs(t, e)); !errors.Is(err, denied) {
			t.Fatal("changed password accepted", err)
		}
	}
	if e.visit != nil || !bytes.Equal(mem, make([]byte, len(secret))) {
		t.Fatal("password retained after terminal failure")
	}
}
