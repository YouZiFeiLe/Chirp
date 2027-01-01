//go:build windows && amd64 && integration

package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// Observe ciphertext supplied by the real PUT reader, without interfering
// with the reader's own clock or its pacing function.
type uploadProbe struct {
	http.RoundTripper
	started, release chan struct{}
	supplied         atomic.Int64
	once             sync.Once
}

type observedUpload struct {
	io.ReadCloser
	probe *uploadProbe
	ctx   context.Context
}

func (u *observedUpload) Read(dst []byte) (int, error) {
	n, err := u.ReadCloser.Read(dst)
	if n > 0 {
		u.probe.supplied.Add(int64(n))
		u.probe.once.Do(func() {
			close(u.probe.started)
			select {
			case <-u.probe.release:
			case <-u.ctx.Done():
			}
		})
	}
	return n, err
}

func (u *uploadProbe) RoundTrip(r *http.Request) (*http.Response, error) {
	if r.Method == http.MethodPut {
		r = r.Clone(r.Context())
		r.Body = &observedUpload{r.Body, u, r.Context()}
	}
	return u.RoundTripper.RoundTrip(r)
}

func TestWindowsContendedUpload(t *testing.T) {
	f := gateway(t)
	a, _ := f.register(t, "River", nil)
	b, _ := f.register(t, "Hill", a)
	verifyFriends(t, a, b)
	probe := &uploadProbe{RoundTripper: a.t.outer.Transport, started: make(chan struct{}), release: make(chan struct{})}
	a.t.outer.Transport = probe
	resume := sync.OnceFunc(func() { close(probe.release) })
	defer resume()
	var arm atomic.Bool
	relayRoom(t, a, nil, func(ctx context.Context, path string, _ []byte) (int, []byte) {
		if path == "/room/group/permit" && arm.CompareAndSwap(true, false) {
			_ = waitFor(ctx, 1450*time.Millisecond)
		}
		return 0, nil
	})
	x := enterTest(t, a)
	x.liveRound(t, 1)
	y := enterTest(t, b)
	group := y.liveRound(t, 2)
	x.liveRound(t, 2)
	u, d := x.files.(*library), y.files.(*library)
	path := filepath.Join(t.TempDir(), "transfer.bin")
	data := bytes.Repeat([]byte("Chirp"), 256000)
	check(t, os.WriteFile(path, data, 0600))
	id, err := u.send(path, "application/octet-stream", x.viewData()["audience"].(string), 1, a.lobby.Load().Maintenance.Revision, nil)
	check(t, err)
	select {
	case <-probe.started:
	case <-time.After(8 * time.Second):
		t.Fatal("upload never started")
	}
	arm.Store(true)
	x.wakePermit()
	x.wait(t, func(_ obj) bool { return !arm.Load() && u.speed() == congestedFileRate })
	first := probe.supplied.Load()
	resume()
	x.wait(t, func(_ obj) bool { return u.speed() == 0 })
	// Allow a read that already passed its speed check to be observed.
	check(t, waitFor(t.Context(), 100*time.Millisecond))
	paused := probe.supplied.Load()
	if paused <= first || paused-first > 256<<10 {
		t.Fatal("in-flight upload did not slow down", first, paused)
	}
	check(t, waitFor(t.Context(), 650*time.Millisecond))
	if probe.supplied.Load() != paused || u.speed() != 0 {
		t.Fatal("upload kept filling the socket during the stall", paused, probe.supplied.Load())
	}
	waitTransfer(t, d, id, func(v *transfer) bool { return v.cached && v.reported && !v.running })
	dir := t.TempDir()
	name, err := d.save(t.Context(), id, dir)
	check(t, err)
	got, err := os.ReadFile(filepath.Join(dir, name))
	check(t, err)
	if !bytes.Equal(got, data) || x.liveRound(t, 2) != group || y.liveRound(t, 2) != group {
		t.Fatal("lost file contents or room membership after resuming")
	}
	t.Logf("PUT throttled after %d bytes, paused at %d bytes, %d plaintext bytes verified", first, paused, len(got))
}

func TestWindowsPendingOffer(t *testing.T) {
	testWindowsPendingStep(t, "/room/group/offer")
}

func TestWindowsPendingPair(t *testing.T) {
	testWindowsPendingStep(t, "/room/group/pair")
}

func TestWindowsPendingPin(t *testing.T) {
	testWindowsPendingStep(t, "/sync/put")
}

// Observe the real HTTP/2 trace and watchdog. Only the in-memory test journal
// is enabled, and no application settings or user log files are involved.
func TestWindowsPermitTiming(t *testing.T) {
	f := gateway(t)
	a, _ := f.register(t, "Brook", nil)
	var phase atomic.Int32
	relayRoom(t, a, nil, func(ctx context.Context, path string, _ []byte) (int, []byte) {
		if path == "/room/group/permit" {
			if phase.CompareAndSwap(1, 2) {
				_ = waitFor(ctx, 350*time.Millisecond)
			} else if phase.CompareAndSwap(2, 3) {
				_ = waitFor(ctx, 3500*time.Millisecond)
			}
		}
		return 0, nil
	})
	log := &clientLog{now: time.Now}
	log.generation.Store(1)
	a.t.log = log
	x := enterTest(t, a)
	x.liveRound(t, 1)
	phase.Store(1)
	select {
	case <-x.ctx.Done():
	case <-time.After(6 * time.Second):
		t.Fatal("missing hard deadline")
	}
	check(t, x.leave(t.Context()))
	log.mu.Lock()
	defer log.mu.Unlock()
	var slow, ended int
	for _, row := range log.pending {
		switch row.op {
		case logOp{"room", "permitTiming"}:
			if row.outcome != "succeeded" {
				continue
			}
			if row.duration == nil || *row.duration < 350000 {
				continue
			}
			d := row.details.(obj)
			var last int64
			for _, name := range []string{"prepared_us", "wrote_us", "first_byte_us", "reply_us", "relocked_us"} {
				v, ok := d[name].(int64)
				if !ok || v < last || v > *row.duration {
					t.Fatal("invalid or missing stage", name, d)
				}
				last = v
			}
			if d["old_left_us"].(int64) <= last {
				t.Fatal("success after expiry")
			}
			slow++
		case logOp{"room", "ended"}:
			source := row.details.(obj)["source"]
			if row.code != "GROUP_LEASE_EXPIRED" || source != "permit" && source != "expiry" {
				t.Fatal("secondary cancellation obscured the cause", source, row.code)
			}
			ended++
		}
	}
	if phase.Load() != 3 || slow != 1 || ended != 1 {
		t.Fatal("missing or duplicate samples", phase.Load(), slow, ended)
	}
}

func TestWindowsPermitBusy(t *testing.T) {
	f := gateway(t)
	a, _ := f.register(t, "Bay", nil)
	var arm atomic.Bool
	var busyAt, recoveredAt atomic.Int64
	relayRoom(t, a, func(_ context.Context, path string, _ []byte) (int, []byte) {
		if path == "/room/group/permit" {
			if arm.CompareAndSwap(true, false) {
				busyAt.Store(ticks())
				return http.StatusTooManyRequests, pack("BUSY")
			}
			if busyAt.Load() != 0 {
				recoveredAt.CompareAndSwap(0, ticks())
			}
		}
		return 0, nil
	}, nil)
	x := enterTest(t, a)
	group := x.liveRound(t, 1)
	arm.Store(true)
	x.wait(t, func(_ obj) bool {
		x.gate.Lock()
		defer x.gate.Unlock()
		return x.traffic.cooldown > 0 && x.renewals.backoff
	})
	for range 15 {
		x.wakePermit()
		check(t, waitFor(t.Context(), 20*time.Millisecond))
	}
	x.wait(t, func(_ obj) bool {
		x.gate.Lock()
		defer x.gate.Unlock()
		return recoveredAt.Load() != 0 && x.renewals != nil && !x.renewals.backoff
	})
	x.gate.Lock()
	defer x.gate.Unlock()
	if recoveredAt.Load()-busyAt.Load() < 900 || x.traffic.afterBusy != 2 || x.traffic.cooldown <= continuousTime() ||
		!x.allowed() || x.live.name != group {
		t.Fatal("BUSY was bypassed or disturbed an authorized call")
	}
}

// The coordinator processed the request, but the original member has not
// seen the acknowledgement. Ordinary chat must still arrive in order.
func testWindowsPendingStep(t *testing.T, step string) {
	for _, withdrawal := range []bool{false, true} {
		name := "complete"
		if withdrawal {
			name = "withdraw"
		}
		t.Run(name, func(t *testing.T) {
			f := gateway(t)
			a, _ := f.register(t, "River", nil)
			b, _ := f.register(t, "Hill", a)
			c, _ := f.register(t, "Oak", a)
			var hold atomic.Bool
			waiting, release := make(chan struct{}), make(chan struct{})
			unblock := sync.OnceFunc(func() { close(release) })
			defer unblock()
			cancelled := make(chan struct{})
			relayRoom(t, a, nil, func(ctx context.Context, path string, _ []byte) (int, []byte) {
				if path == step && hold.CompareAndSwap(true, false) {
					close(waiting)
					select {
					case <-release:
					case <-ctx.Done():
						close(cancelled)
					}
				}
				return 0, nil
			})
			x := enterTest(t, a)
			x.liveRound(t, 1)
			y := enterTest(t, b)
			old := x.liveRound(t, 2)
			if y.liveRound(t, 2) != old {
				t.Fatal("not in same room")
			}
			hold.Store(true)
			z := enterTest(t, c)
			select {
			case <-waiting:
			case <-time.After(5 * time.Second):
				t.Fatal("did not hold", step)
			}
			for _, text := range []string{"first", "second"} {
				check(t, y.sendMessage(t.Context(), old, chatText, []byte(text)))
				x.message(t, text, 1)
			}
			if z.viewData()["ready"] == true || x.viewData()["group"] != old {
				t.Fatal("early activation")
			}
			if withdrawal {
				check(t, z.leave(t.Context()))
				select {
				case <-cancelled:
				case <-time.After(3 * time.Second):
					t.Fatal("obsolete request still blocks ordered events")
				}
				unblock()
				if x.liveRound(t, 2) != old {
					t.Fatal("late reply replaced the valid roster")
				}
				return
			}
			unblock()
			if x.liveRound(t, 3) != z.liveRound(t, 3) || x.liveRound(t, 3) != y.liveRound(t, 3) {
				t.Fatal("late decision")
			}
		})
	}
}

func TestWindowsWeakNetwork(t *testing.T) {
	t.Run("single 2100", func(t *testing.T) { testPermitSequence(t, false, 2100) })
	t.Run("single 2300", func(t *testing.T) { testPermitSequence(t, false, 2300) })
	t.Run("successive 1100 1800", func(t *testing.T) { testPermitSequence(t, false, 1100, 1800) })
	t.Run("successive 1100 1850", func(t *testing.T) { testPermitSequence(t, false, 1100, 1850) })
	t.Run("successive 1100 1900", func(t *testing.T) { testPermitSequence(t, true, 1100, 1900) })
	t.Run("over deadline", func(t *testing.T) { testPermitSequence(t, true, 3200) })
}

// Only the first four numbers in each row come from observed successful
// operations. The cancelled request's actual completion time is unknown.
// The fifth delay is synthetic: the observed wait plus 25 ms.
func TestWindowsPermitHistory(t *testing.T) {
	var vectors struct {
		DecisionCases []struct {
			ID       string
			DelaysMS [][]int
		}
	}
	loadNetworkCases(t, &vectors)
	var history [][]int
	for _, tc := range vectors.DecisionCases {
		if tc.ID == "W27" {
			history = append(history, tc.DelaysMS...)
		}
	}
	if len(history) != 5 {
		t.Fatal("missing delay histories")
	}
	for i, row := range history {
		if len(row) != 5 {
			t.Fatal("incomplete delay history")
		}
		for _, ms := range row {
			if ms <= 0 || ms > 3000 {
				t.Fatal("delay outside the test window")
			}
		}
		t.Run("H"+strconv.Itoa(i+1), func(t *testing.T) { testPermitSequence(t, false, row...) })
	}
}

// Consecutive stalls can leave less than 50 ms for the gateway,
// scheduling and native checks combined. Collect timings after the
// admission has shut down. No on-disk journal or automatic retry.
func traceFailedPermits(t *testing.T, l *login) {
	t.Helper()
	start := time.Now().UnixMilli()
	log := &clientLog{now: time.Now}
	log.generation.Store(1)
	l.t.log = log
	t.Cleanup(func() {
		if !t.Failed() {
			return
		}
		log.mu.Lock()
		defer log.mu.Unlock()
		for _, row := range log.pending {
			switch row.op {
			case logOp{"room", "permitTiming"}:
				t.Logf("+%d ms permit %s %s in %d us: %v", row.ms-start, row.outcome, row.code, *row.duration, row.details)
			case logOp{"room", "ended"}:
				t.Logf("+%d ms ended %s %v", row.ms-start, row.code, row.details)
			}
		}
	})
}

// Use the real gateway, native single-use tickets and ordered room stream.
// Delays are after server processing, not fake HTTP successes. Run serially
// so the tight budget in the double-spike case is measurable.
func testPermitSequence(t *testing.T, expire bool, delays ...int) {
	t.Helper()
	f := gateway(t)
	l, _ := f.register(t, "Solo", nil)
	var armed atomic.Bool
	var attempts atomic.Int32
	var inFlight atomic.Int32
	var lastOld atomic.Int64
	var x *roomTest
	relayRoom(t, l, nil, func(ctx context.Context, path string, _ []byte) (int, []byte) {
		if path != "/room/group/permit" || !armed.Load() {
			return 0, nil
		}
		if inFlight.Add(1) > 1 {
			t.Error("overlapping renewal")
		}
		defer inFlight.Add(-1)
		i := int(attempts.Add(1)) - 1
		if i < len(delays) {
			x.gate.Lock()
			until := x.grant
			x.gate.Unlock()
			lastOld.Store(until)
			_ = waitFor(ctx, time.Duration(delays[i])*time.Millisecond)
		}
		return 0, nil
	})
	traceFailedPermits(t, l)
	x = enterTest(t, l)
	group := x.liveRound(t, 1)
	check(t, x.intent(group, "mute", false))
	armed.Store(true)
	if expire {
		select {
		case <-x.ctx.Done():
		case <-time.After(5 * time.Second):
			t.Fatal("no expiry")
		}
		if !errors.Is(context.Cause(x.ctx), failure("GROUP_LEASE_EXPIRED")) || l.ctx.Err() != nil ||
			x.viewData()["ready"] == true || int(attempts.Load()) != len(delays) || ticks() < lastOld.Load() {
			t.Fatal("wrong terminal boundary", context.Cause(x.ctx), l.ctx.Err(), attempts.Load())
		}
		if x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) { t.Error("sent after expiry") }) {
			t.Fatal("used expired grant")
		}
		return
	}
	x.wait(t, func(v obj) bool {
		if int(attempts.Load()) < len(delays) || inFlight.Load() != 0 {
			return false
		}
		x.gate.Lock()
		defer x.gate.Unlock()
		return lastOld.Load() > 0 && x.grant > lastOld.Load() && x.allowed()
	})
	x.gate.Lock()
	defer x.gate.Unlock()
	if x.live.name != group || !x.mic || x.suspended || x.ctx.Err() != nil {
		t.Fatal("lost original call or microphone")
	}
	now := ticks()
	t.Logf("renewal observed with %d ms to old deadline, next grant has %d ms left", lastOld.Load()-now, x.grant-now)
}

// A shared outage has a fixed end, independent of when the client sends
// its next request. Hold all finite responses on the authenticated tunnel.
func TestWindowsSharedStall(t *testing.T) {
	for _, tc := range []struct {
		name             string
		offset, span     time.Duration
		renewed, expired bool
	}{
		{"short outage", 0, 2700 * time.Millisecond, false, false},
		{"long outage", 0, 3300 * time.Millisecond, false, true},
		{"before refresh", 400 * time.Millisecond, 2700 * time.Millisecond, false, true},
		{"after refresh", 700 * time.Millisecond, 2700 * time.Millisecond, true, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := gateway(t)
			l, _ := f.register(t, "Solo", nil)
			var blockedUntil atomic.Int64
			var delayedPermit, delayedHeartbeat atomic.Bool
			relayRoom(t, l, nil, func(ctx context.Context, path string, _ []byte) (int, []byte) {
				until := time.Duration(blockedUntil.Load())
				if d := until - continuousTime(); d > 0 {
					switch path {
					case "/room/group/permit":
						delayedPermit.Store(true)
					case "/room/heartbeat":
						delayedHeartbeat.Store(true)
					}
					_ = waitFor(ctx, d)
				}
				return 0, nil
			})
			x := enterTest(t, l)
			group := x.liveRound(t, 1)
			check(t, x.intent(group, "mute", false))
			var first int64
			x.wait(t, func(obj) bool {
				x.gate.Lock()
				defer x.gate.Unlock()
				p := x.renewals
				first = x.grant
				return p != nil && !p.inFlight && p.sequence > 0 && first-ticks() > 2900
			})
			// Anchor the outage to a full grant, not to the next RPC. In
			// the 700 ms case only an intervening renewal can save the call.
			start := time.Duration(first-3000)*time.Millisecond + tc.offset
			if wait := start - continuousTime(); wait > 0 {
				check(t, waitFor(t.Context(), wait))
			}
			x.gate.Lock()
			grant := x.grant
			blockedUntil.Store(int64(start + tc.span))
			x.gate.Unlock()
			if late := continuousTime() - start; late >= 100*time.Millisecond {
				t.Fatal("missed outage phase", late)
			}
			if (grant > first) != tc.renewed {
				t.Fatal("unexpected renewal before the fault", first, grant)
			}
			if tc.expired {
				select {
				case <-x.ctx.Done():
				case <-time.After(5 * time.Second):
					t.Fatal("watchdog did not stop")
				}
				if !errors.Is(context.Cause(x.ctx), failure("GROUP_LEASE_EXPIRED")) || ticks() < grant || x.viewData()["ready"] == true ||
					x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
					t.Fatal("outage bridged old authorization", context.Cause(x.ctx))
				}
			} else {
				x.wait(t, func(v obj) bool {
					return v["ready"] == true && v["group"] == group && v["muted"] == false && v["deadline"].(int64) > grant
				})
				if !x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
					t.Fatal("no audio after the shared outage")
				}
			}
			if !delayedHeartbeat.Load() || !delayedPermit.Load() {
				t.Fatal("fault did not cover both control paths")
			}
			t.Logf("offset %v, outage ends at +%v, deadline advanced by %d ms before outage, expired=%v", tc.offset, tc.offset+tc.span, grant-first, tc.expired)
		})
	}
}

// A cross-traffic burst occupies the link until a fixed deadline. Stop
// bytes at the loopback TCP socket, below both TLS layers, WebSocket, HTTP/2
// and the room stream. No changes to the host network or other processes.
type linkStall struct {
	until atomic.Int64
	hits  atomic.Int32
	queue atomic.Pointer[downloadQueue]
	hold  atomic.Pointer[recordBarrier]
}

type recordBarrier struct {
	arrived, resume chan struct{}
}

func (s *linkStall) holdNext() (<-chan struct{}, func()) {
	b := &recordBarrier{make(chan struct{}), make(chan struct{})}
	s.hold.Store(b)
	return b.arrived, sync.OnceFunc(func() { close(b.resume) })
}

func (s *linkStall) delay(ctx context.Context, n int) {
	if b := s.hold.Swap(nil); b != nil {
		close(b.arrived)
		select {
		case <-ctx.Done():
		case <-b.resume:
		}
	}
	if q := s.queue.Load(); q != nil {
		q.wait(ctx, n, true)
	}
	s.pause(ctx)
}

func (s *linkStall) pause(ctx context.Context) {
	if d := time.Duration(s.until.Load()) - continuousTime(); d > 0 {
		s.hits.Add(1)
		_ = waitFor(ctx, d)
	}
}

type stalledSocket struct {
	net.Conn
	ctx      context.Context
	up, down *linkStall
}

func (c *stalledSocket) Read(p []byte) (int, error) {
	n, err := c.Conn.Read(p)
	if n > 0 {
		c.down.delay(c.ctx, n)
	}
	return n, err
}

func (c *stalledSocket) Write(p []byte) (int, error) {
	c.up.delay(c.ctx, len(p))
	return c.Conn.Write(p)
}

// Release an already-arrived reply while another HTTP/2 stream has its
// first write stuck below both TLS layers. The old cutoff still applies.
func TestWindowsReplyDuringBlockedWrite(t *testing.T) {
	f := gateway(t)
	var up, down linkStall
	f.wrap = func(c net.Conn) net.Conn { return &stalledSocket{c, t.Context(), &up, &down} }
	l, _ := f.register(t, "Sail", nil)
	x := enterTest(t, l)
	group := x.liveRound(t, 1)
	check(t, x.intent(group, "mute", false))
	var old int64
	x.wait(t, func(v obj) bool {
		x.gate.Lock()
		defer x.gate.Unlock()
		old = x.grant
		return x.renewals != nil && x.renewals.sequence >= 2 && !x.renewals.inFlight && old-ticks() > 2850
	})
	reply, read := down.holdNext()
	defer read()
	select {
	case <-reply:
	case <-time.After(time.Second):
		t.Fatal("missing incoming reply")
	}
	x.gate.Lock()
	current := x.renewals != nil && x.renewals.inFlight && x.grant == old
	x.gate.Unlock()
	if !current {
		t.Fatal("did not stop a permit reply")
	}
	write, release := up.holdNext()
	defer release()
	done := make(chan error, 1)
	go func() { done <- l.t.post(x.ctx, "/room/heartbeat", x.address(), nil) }()
	select {
	case <-write:
	case <-time.After(time.Second):
		t.Fatal("missing concurrent write")
	}
	start := continuousTime()
	read()
	for {
		v := x.viewData()
		if v["ready"] == true && v["group"] == group && v["deadline"].(int64) > old {
			break
		}
		if continuousTime()-start > 600*time.Millisecond {
			t.Fatal("the stalled upload blocked processing of a received grant")
		}
		time.Sleep(2 * time.Millisecond)
	}
	t.Log("reply applied with upload still blocked after", continuousTime()-start)
	check(t, x.intent(group, "mute", true))
	release()
	check(t, <-done)
	x.wait(t, func(v obj) bool { return v["deadline"].(int64) > old+750 && v["muted"] == true && v["group"] == group })
}

func TestWindowsContendedLink(t *testing.T) {
	for _, tc := range []struct {
		name         string
		up, down     int
		mute, expire bool
	}{
		{"download", 0, 2300, false, false},
		{"upload and mute", 2300, 0, true, false},
		{"asymmetric", 1200, 2400, false, false},
		{"offline", 3400, 3400, false, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := gateway(t)
			var up, down linkStall
			f.wrap = func(c net.Conn) net.Conn { return &stalledSocket{c, t.Context(), &up, &down} }
			l, _ := f.register(t, "Harbour", nil)
			x := enterTest(t, l)
			group := x.liveRound(t, 1)
			check(t, x.intent(group, "mute", false))
			var before uint64
			var grant int64
			x.wait(t, func(v obj) bool {
				x.gate.Lock()
				defer x.gate.Unlock()
				p := x.renewals
				if p == nil || p.inFlight || p.sequence < 2 || x.grant-ticks() < 2850 {
					return false
				}
				before, grant = p.sequence, x.grant
				now := continuousTime()
				up.until.Store(int64(now + time.Duration(tc.up)*time.Millisecond))
				down.until.Store(int64(now + time.Duration(tc.down)*time.Millisecond))
				return true
			})
			// A control request must be in flight for long enough to yield
			// the attachment bandwidth even though there is no remote track.
			x.wait(t, func(v obj) bool {
				x.gate.Lock()
				defer x.gate.Unlock()
				return x.renewals != nil && x.renewals.inFlight && x.fileRate(continuousTime()) == 0
			})
			if tc.mute {
				check(t, x.intent(group, "mute", true))
				if x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
					t.Fatal("local mute waited on the blocked socket")
				}
			}
			if tc.expire {
				select {
				case <-x.ctx.Done():
				case <-time.After(4 * time.Second):
					t.Fatal("expiry blocked by network writer")
				}
				if !errors.Is(context.Cause(x.ctx), failure("GROUP_LEASE_EXPIRED")) || ticks() < grant ||
					x.viewData()["ready"] == true || up.hits.Load() == 0 {
					t.Fatal("old authorization survived a blocked write", context.Cause(x.ctx))
				}
				// Give the delayed bytes a chance to arrive.
				_ = waitFor(t.Context(), 650*time.Millisecond)
				if x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
					t.Fatal("late network completion revived the sender")
				}
				return
			}
			x.wait(t, func(v obj) bool {
				x.gate.Lock()
				defer x.gate.Unlock()
				return x.renewals != nil && x.renewals.sequence >= before+2 && !x.renewals.inFlight &&
					x.grant > grant && x.allowed() && x.fileRate(continuousTime()) == fastFileRate
			})
			x.gate.Lock()
			defer x.gate.Unlock()
			if x.live.name != group || x.wantMic == tc.mute || x.mic == tc.mute || x.suspended ||
				tc.up > 0 && up.hits.Load() == 0 || tc.down > 0 && down.hits.Load() == 0 {
				t.Fatal("room, choice or injected stall", x.mic, up.hits.Load(), down.hits.Load())
			}
			t.Logf("same entry, mic=%t, attachment rate recovered, stalled writes=%d reads=%d", x.mic, up.hits.Load(), down.hits.Load())
		})
	}
}

// A shared FIFO, served at 128 KiB/s. Four local HTTP downloads continuously
// enqueue up to 16 KiB each while real encrypted room records use the same
// queue. This is a model of bottleneck delay, not an OS-wide traffic policy.
type downloadQueue struct {
	mu      sync.Mutex
	next    time.Time
	delayed int
	longest time.Duration
	bulk    int64
}

func (q *downloadQueue) wait(ctx context.Context, n int, room bool) {
	_ = waitFor(ctx, time.Until(q.reserve(n, room)))
}

func (q *downloadQueue) reserve(n int, room bool) time.Time {
	q.mu.Lock()
	defer q.mu.Unlock()
	now := time.Now()
	if q.next.Before(now) {
		q.next = now
	}
	if d := q.next.Sub(now); room && d > 0 {
		q.delayed++
		q.longest = max(q.longest, d)
	}
	if !room {
		q.bulk += int64(n)
	}
	q.next = q.next.Add(time.Duration(n) * time.Second / (128 << 10))
	return q.next
}

func competingDownloads(t *testing.T, down *linkStall) {
	t.Helper()
	runDownloads(t, t.Context(), down, 192<<10, 16<<10, 250*time.Millisecond)
}

func runDownloads(t *testing.T, ctx context.Context, down *linkStall, size, chunk int, minDelay time.Duration) {
	t.Helper()
	content := bytes.Repeat([]byte{0x7b}, min(64<<10, size))
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Length", strconv.Itoa(size))
		for sent := 0; sent < size; {
			n, err := w.Write(content[:min(len(content), size-sent)])
			if err != nil {
				return
			}
			sent += n
		}
	}))
	defer server.Close()
	client := server.Client()
	client.Timeout = 12*time.Second + time.Duration(4*size)*time.Second/(128<<10)
	q := new(downloadQueue)
	down.queue.Store(q)
	defer down.queue.Store(nil)
	start := time.Now()
	var workers sync.WaitGroup
	for range 4 {
		workers.Go(func() {
			res, err := client.Get(server.URL)
			if err != nil {
				t.Error(err)
				return
			}
			defer res.Body.Close()
			buf := make([]byte, chunk)
			for index := 0; index < size; index += len(buf) {
				if ctx.Err() != nil {
					return
				}
				n, err := io.ReadFull(res.Body, buf[:min(size-index, len(buf))])
				if err != nil {
					t.Error(err)
					return
				}
				q.wait(ctx, n, false)
			}
		})
	}
	workers.Wait()
	q.mu.Lock()
	defer q.mu.Unlock()
	if ctx.Err() != nil {
		return
	}
	if q.delayed < 3 || q.longest < minDelay {
		t.Errorf("background transfers did not compete with the room: %d, %v", q.delayed, q.longest)
	}
	t.Logf("4 downloads, %d bytes in %v, room I/O delayed %d times, max queue %v", 4*size, time.Since(start), q.delayed, q.longest)
}

func TestWindowsCompetingDownloads(t *testing.T) {
	f := gateway(t)
	var up, down linkStall
	f.wrap = func(c net.Conn) net.Conn { return &stalledSocket{c, t.Context(), &up, &down} }
	a, _ := f.register(t, "Marina", nil)
	x := enterTest(t, a)
	group := x.liveRound(t, 1)
	check(t, x.intent(group, "mute", false))
	x.gate.Lock()
	before := x.grant
	x.gate.Unlock()
	competingDownloads(t, &down)
	x.gate.Lock()
	defer x.gate.Unlock()
	if !x.allowed() || x.live.name != group || !x.mic || x.grant <= before || !x.traffic.slow {
		t.Fatal("lost the call, failed to renew or missed the sustained pressure")
	}
}

// A deliberately harsh gateway model. Each TCP write must finish waiting
// behind the downloads before the next write can enter the queue.
func TestWindowsSoloWriteBacklog(t *testing.T) {
	offsets := []int{1250}
	if os.Getenv("CHIRP_TEST_DOWNLOAD_SWEEP") == "1" {
		offsets = []int{0, 75, 260, 425, 600, 875, 1075, 1250, 1500, 1700, 1830, 1950}
	}
	for _, offset := range offsets {
		t.Run("start"+strconv.Itoa(offset), func(t *testing.T) {
			link := &busyListener{ctx: t.Context()}
			f := gatewayWithListener(t, func(inner net.Listener) net.Listener {
				link.Listener = inner
				return link
			})
			l, _ := f.register(t, "Brook", nil)
			l.watch(func(string, any) {})
			x := enterTest(t, l)
			group := x.liveRound(t, 1)
			check(t, x.intent(group, "mute", false))
			check(t, waitFor(t.Context(), time.Duration(offset)*time.Millisecond))
			x.gate.Lock()
			before := x.grant
			x.gate.Unlock()
			runDownloads(t, t.Context(), &link.download, 384<<10, 16<<10, 250*time.Millisecond)
			x.gate.Lock()
			advanced := x.allowed() && x.traffic.slow && x.grant > before && x.live.name == group && x.mic
			x.gate.Unlock()
			if !advanced || !x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
				t.Fatal("did not keep the active sender through congestion", context.Cause(x.ctx))
			}
			x.wait(t, func(obj) bool {
				x.gate.Lock()
				defer x.gate.Unlock()
				return x.allowed() && x.fileRate(continuousTime()) == fastFileRate && x.live.name == group && x.mic
			})
		})
	}
}

// An administrator uses a separate healthy session. The affected endpoint
// must stop on removal while its last grant still has time left, even if
// responses that were already on the wire arrive after the interruption.
func TestWindowsRevocationDuringDownloads(t *testing.T) {
	f := gateway(t)
	admin, _ := f.register(t, "Ridge", nil)
	var up, down linkStall
	f.wrap = func(c net.Conn) net.Conn { return &stalledSocket{c, t.Context(), &up, &down} }
	l, _ := f.register(t, "River", admin)
	l.watch(func(string, any) {})
	x := enterTest(t, l)
	group := x.liveRound(t, 1)
	check(t, x.intent(group, "mute", false))
	fresh := l.auth.Load()
	ctx, cancel := context.WithCancel(t.Context())
	var wg sync.WaitGroup
	wg.Go(func() { runDownloads(t, ctx, &down, 1152<<10, 16<<10, 250*time.Millisecond) })
	defer func() { cancel(); wg.Wait() }()
	select {
	case <-x.ctx.Done():
		t.Fatal("left before removal", context.Cause(x.ctx))
	case <-time.After(25 * time.Second):
	}
	q := down.queue.Load()
	if q == nil || l.auth.Load() == fresh {
		t.Fatal("missing traffic or background identity scan")
	}
	q.mu.Lock()
	n, maxDelay := q.delayed, q.longest
	q.mu.Unlock()
	if n < 15 || maxDelay < 250*time.Millisecond || !x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
		t.Fatal("did not renew and send during contention", n, maxDelay)
	}
	intent, err := admin.prepare(ctx, "ban-account", obj{"account": l.own.Account})
	check(t, err)
	var deadline int64
	x.wait(t, func(obj) bool {
		x.gate.Lock()
		defer x.gate.Unlock()
		deadline = x.grant
		return x.allowed() && deadline-ticks() > 1500
	})
	start := ticks()
	check(t, admin.commit(ctx, intent))
	select {
	case <-x.ctx.Done():
	case <-time.After(3 * time.Second):
		t.Fatal("server removal did not stop admission")
	}
	if ticks() >= deadline {
		t.Fatal("could not distinguish removal from expiry", context.Cause(x.ctx))
	}
	t.Logf("downlink delayed %d times up to %v, stopped in %d ms, %d ms before old expiry", n, maxDelay, ticks()-start, deadline-ticks())
	stopped := func() {
		t.Helper()
		if x.viewData()["ready"] == true || x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) || x.intent(group, "mute", false) == nil {
			t.Fatal("removed entry still usable")
		}
	}
	stopped()
	cancel()
	wg.Wait()
	check(t, waitFor(t.Context(), time.Second))
	stopped()
}

// Impair only one endpoint. The other member can keep sending ordered
// messages while this client is behind, including during a local mute.
func TestWindowsOneWeakPeer(t *testing.T) {
	f := gateway(t)
	var up, down linkStall
	f.wrap = func(c net.Conn) net.Conn { return &stalledSocket{c, t.Context(), &up, &down} }
	a, _ := f.register(t, "Dune", nil)
	f.wrap = nil
	b, _ := f.register(t, "Cliff", a)
	verifyFriends(t, a, b)
	a.watch(func(string, any) {})
	b.watch(func(string, any) {})
	x := enterTest(t, a)
	x.liveRound(t, 1)
	y := enterTest(t, b)
	group := x.liveRound(t, 2)
	y.liveRound(t, 2)
	for _, member := range []*roomTest{x, y} {
		member.expectSecurity(t, "verified", 1, 1)
		check(t, member.intent(group, "mute", false))
	}
	first := x.viewData()["deadline"].(int64)
	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan struct{})
	go func() {
		defer close(done)
		runDownloads(t, ctx, &down, 512<<10, 4<<10, 80*time.Millisecond)
	}()
	defer func() { cancel(); <-done }()
	x.wait(t, func(obj) bool { return down.queue.Load() != nil })
	var longest time.Duration
	for i, span := range []struct{ down, up int64 }{
		{350, 180}, {1050, 320}, {280, 850}, {750, 600}, {1100, 200}, {460, 920},
	} {
		reads := down.hits.Load()
		start := continuousTime()
		down.until.Store(int64(start + time.Duration(span.down)*time.Millisecond))
		for j := range 2 {
			text := fmt.Sprintf("burst-%d-%d", i, j)
			check(t, y.sendMessage(ctx, group, chatText, []byte(text)))
			y.message(t, text, 1)
		}
		muted := i%2 == 0
		check(t, x.intent(group, "mute", muted))
		if x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) == muted {
			t.Fatal("microphone did not follow local intent", i)
		}
		for j := range 2 {
			x.message(t, fmt.Sprintf("burst-%d-%d", i, j), 1)
		}
		longest = max(longest, continuousTime()-start)
		writes := up.hits.Load()
		up.until.Store(int64(continuousTime() + time.Duration(span.up)*time.Millisecond))
		reply := fmt.Sprintf("heard-%d", i)
		check(t, x.sendMessage(ctx, group, chatText, []byte(reply)))
		y.message(t, reply, 1)
		x.message(t, reply, 1)
		if up.hits.Load() == writes || down.hits.Load() == reads || down.queue.Load() == nil {
			t.Fatal("did not exercise both directions during downloads", i)
		}
		if v := x.viewData(); v["group"] != group || v["ready"] != true || v["muted"] != muted {
			t.Fatal("lost call or microphone choice", i)
		}
	}
	<-done
	x.wait(t, func(v obj) bool {
		x.gate.Lock()
		defer x.gate.Unlock()
		return x.allowed() && x.mic && x.grant > first && x.fileRate(continuousTime()) == fastFileRate
	})
	for _, member := range []*roomTest{x, y} {
		member.expectSecurity(t, "verified", 1, 1)
		if member.liveRound(t, 2) != group || len(member.chat) != 0 {
			t.Fatal("unexpected round or duplicate chat")
		}
	}
	t.Logf("12 ordered messages and 6 replies, slowest pair %v, %d stalled reads, %d stalled writes", longest, down.hits.Load(), up.hits.Load())
}

// The independent protocol processes run their production transport. Put
// the TCP queues at the server socket, before TLS, and drop encrypted RTP
// with the same isolated observation hook as TestLiveKitLoss.
type busyListener struct {
	net.Listener
	ctx              context.Context
	upload, download linkStall
}

func (l *busyListener) Accept() (net.Conn, error) {
	c, err := l.Listener.Accept()
	if err != nil {
		return nil, err
	}
	// At the server a write competes with downloads, a read with uploads.
	return &stalledSocket{c, l.ctx, &l.download, &l.upload}, nil
}

func TestLiveKitWeakNetwork(t *testing.T) {
	long := os.Getenv("CHIRP_TEST_LONG_DOWNLOADS") == "1"
	if os.Getenv("CHIRP_TEST_REPEAT_IMMEDIATE") == "1" {
		// W39: a brief recovery 5–6 seconds after the switch, followed
		// immediately by competition from four long downloads.
		for i := range 12 {
			t.Run("immediate"+strconv.Itoa(i), func(t *testing.T) { testLiveDownload(t, 0, 0, true) })
		}
		return
	}
	if os.Getenv("CHIRP_TEST_JOIN_SWEEP") == "1" {
		// Vary the phase of the login monitors independently of the
		// room timers. Keep the same download start in every trial.
		for _, ms := range []int{0, 800, 1500, 2500, 3600, 4900, 6900, 8500, 9400, 10400, 12300, 15800} {
			t.Run("join"+strconv.Itoa(ms), func(t *testing.T) {
				testLiveDownload(t, time.Duration(ms)*time.Millisecond, 1750*time.Millisecond, long)
			})
		}
		return
	}
	if long {
		t.Run("sharedLong", func(t *testing.T) { testSharedMediaQueue(t, true, false) })
		t.Run("sharedSegments", func(t *testing.T) { testSharedMediaQueue(t, true, true) })
	} else {
		t.Run("sharedUDP", func(t *testing.T) { testSharedMediaQueue(t, false, false) })
	}
	if os.Getenv("CHIRP_TEST_DOWNLOAD_SWEEP") == "1" {
		for _, ms := range []int{0, 50, 125, 250, 375, 500, 750, 1000, 1250, 1500, 1750, 2000} {
			t.Run("start"+strconv.Itoa(ms), func(t *testing.T) {
				testLiveDownload(t, 0, time.Duration(ms)*time.Millisecond, long)
			})
		}
		return
	}
	testLiveDownload(t, 0, 0, long)
}

func competingMediaRoom(t *testing.T, n int) (*mediaRoom, *busyListener) {
	t.Helper()
	t.Setenv("CHIRP_TEST_RTP_LOSS", "5")
	link := &busyListener{ctx: t.Context()}
	f := gatewayWithListener(t, func(inner net.Listener) net.Listener {
		link.Listener = inner
		return link
	})
	return mediaRoomAt(t, f, n, false), link
}

func startWeakCall(t *testing.T, joinDelay time.Duration) (*mediaRoom, *busyListener, string, func()) {
	t.Helper()
	m, link := competingMediaRoom(t, 2)
	if joinDelay > 0 {
		check(t, waitFor(t.Context(), joinDelay))
	}
	m.join(0)
	m.ready(1, 0)
	m.join(1)
	m.ready(2, 0)
	a, b := m.clients[0], m.clients[1]
	a.compare(b)
	group := m.ready(2, 1)
	m.mic(0, true)
	m.mic(1, true)
	return m, link, group, m.play(2, false)
}

// A failed throughput assertion must still flush the two child traces.
// Capture the first shutdown cause and relative permit/heartbeat times
// before test cleanup cancels the protocol processes.
func (m *mediaRoom) finishWeakCall(stop func()) {
	stop()
	if !m.t.Failed() {
		return
	}
	for _, p := range m.clients {
		if p.cmd != nil {
			// There may still be a state reply in the pipe. close drains
			// all replies and lets the observer collect the trace.
			p.issue("shutdown", nil)
			p.close()
		}
	}
}

func testLiveDownload(t *testing.T, joinDelay, offset time.Duration, long bool) {
	m, link, group, stop := startWeakCall(t, joinDelay)
	defer m.finishWeakCall(stop)
	a, b := m.clients[0], m.clients[1]
	packets := func() [2]int {
		m.mu.Lock()
		defer m.mu.Unlock()
		var count [2]int
		for i, path := range []mediaPath{{group, a.entry, b.entry}, {group, b.entry, a.entry}} {
			if row := m.paths[path]; row != nil {
				count[i] = row.packets
			}
		}
		return count
	}
	await := func(condition func() bool) {
		t.Helper()
		for end := time.Now().Add(8 * time.Second); !condition(); {
			if time.Now().After(end) {
				t.Fatal("media did not reach the next checkpoint", packets())
			}
			for _, p := range m.clients {
				p.rpc("state", nil)
				if p.view["group"] != group || p.view["entry"] != p.entry || p.view["muted"] != false {
					t.Fatal("entry, group or microphone changed during a short stall")
				}
			}
			time.Sleep(50 * time.Millisecond)
		}
	}
	await(func() bool { c := packets(); return min(c[0], c[1]) >= 20 })
	for _, tc := range []struct {
		name     string
		up, down int64
	}{
		{"download", 0, 1850}, {"upload", 1750, 0}, {"asymmetric", 950, 1800},
	} {
		var old [2]int64
		await(func() bool {
			for i, p := range m.clients {
				deadline, _ := p.view["deadline"].(float64)
				old[i] = int64(deadline)
				if old[i]-ticks() < max(tc.up, tc.down)+250 || p.view["mediaReady"] != true {
					return false
				}
			}
			return true
		})
		before, written, read := packets(), link.download.hits.Load(), link.upload.hits.Load()
		now := continuousTime()
		link.upload.until.Store(int64(now + time.Duration(tc.up)*time.Millisecond))
		link.download.until.Store(int64(now + time.Duration(tc.down)*time.Millisecond))
		check(t, waitFor(t.Context(), time.Duration(max(tc.down, tc.up))*time.Millisecond))
		after := packets()
		if tc.up > 0 && link.upload.hits.Load() <= read || tc.down > 0 && link.download.hits.Load() <= written {
			t.Fatal("test traffic missed the queue", tc.name)
		}
		if min(after[0]-before[0], after[1]-before[1]) < 12 {
			t.Fatalf("%s: audio failed to advance in both directions, before %v after %v", tc.name, before, after)
		}
		await(func() bool {
			for i, p := range m.clients {
				deadline, _ := p.view["deadline"].(float64)
				if int64(deadline) <= old[i] || p.view["mediaReady"] != true {
					return false
				}
			}
			return true
		})
		if m.ready(2, 1) != group {
			t.Fatal("call had to restart")
		}
		t.Logf("%s: authenticated during stall %d / %d, both permits advanced", tc.name, after[0]-before[0], after[1]-before[1])
	}
	check(t, waitFor(t.Context(), offset))
	before := packets()
	minPackets := 200
	if long {
		minPackets = 400
		runDownloads(t, t.Context(), &link.download, 384<<10, 16<<10, 250*time.Millisecond)
	} else {
		competingDownloads(t, &link.download)
	}
	after := packets()
	for _, p := range m.clients {
		p.rpc("state", nil)
	}
	if min(after[0]-before[0], after[1]-before[1]) < minPackets || m.ready(2, 1) != group {
		t.Fatal("lost authenticated traffic during background transfers", before, after)
	}
	t.Logf("authenticated during downloads %d / %d", after[0]-before[0], after[1]-before[1])
	m.text(2)
	m.file(2, 0)
	stop()
	m.decode(2, group, false)
	m.end()
	var dropped [2]int
	for _, path := range m.trace.tracks {
		if path["kind"] == "loss" {
			dropped[path["slot"].(int)] += len(path["times"].([]any))
		}
	}
	if min(dropped[0], dropped[1]) == 0 {
		t.Fatal("missing RTP loss injection", dropped)
	}
	t.Log("RTP losses injected per endpoint", dropped)
}

// Keep four downloads active across directory reads, candidate preparation,
// the natural switch and the full five seconds following it. In addition to
// the standing queue, inject short interruptions on the way to the server
// and on the return path. Use the same cutover checks as the clean soak.
func TestLiveKitWeakRotation(t *testing.T) {
	if os.Getenv("CHIRP_TEST_JOIN_SWEEP") == "1" {
		for _, ms := range []int{1800, 7200, 10600, 12300, 13200, 14400, 15400, 16200, 18100} {
			t.Run("join"+strconv.Itoa(ms), func(t *testing.T) {
				testWeakRotation(t, time.Duration(ms)*time.Millisecond)
			})
		}
		return
	}
	testWeakRotation(t, 0)
}

// Keep one receiver queue for the entire soak. A full transfer can take
// longer than a rotation. Waiting for it between rounds would bunch up
// successive outages and cease to exercise their intended phases.
func (m *mediaRoom) sustainedDownloads(link *busyListener, group string, rounds int) func() {
	m.mu.Lock()
	start := m.views[fmt.Sprint(0, group)]["switch"] + 12000
	m.mu.Unlock()
	ctx, cancel := context.WithCancel(m.t.Context())
	done := make(chan struct{})
	go func() {
		defer close(done)
		if waitFor(ctx, time.Duration(start-ticks())*time.Millisecond) == nil {
			// More than 64 s per round even without competing control traffic.
			runDownloads(m.t, ctx, &link.download, (70*rounds+15)*(32<<10), 2<<10, 40*time.Millisecond)
		}
	}()
	return sync.OnceFunc(func() { cancel(); <-done })
}

func queuedTraffic(link *busyListener) (int64, int, time.Duration) {
	q := link.download.queue.Load()
	if q == nil {
		return 0, 0, 0
	}
	q.mu.Lock()
	defer q.mu.Unlock()
	return q.bulk, q.delayed, q.longest
}

// Schedule each burst relative to the actual switch, never the end of
// a previous transfer.
func (m *mediaRoom) congestedRotation(link *busyListener, group string, n int, repeat bool) string {
	t := m.t
	m.mu.Lock()
	base := m.views[fmt.Sprint(0, group)]["switch"]
	m.mu.Unlock()
	ctx, cancel := context.WithCancel(t.Context())
	var traffic sync.WaitGroup
	defer func() { cancel(); traffic.Wait() }()
	bulk, delayed, _ := queuedTraffic(link)
	if !repeat {
		traffic.Go(func() {
			runDownloads(t, ctx, &link.download, 2304<<10, 2<<10, 40*time.Millisecond)
		})
	}
	traffic.Go(func() {
		for _, b := range []struct {
			at, up, down int64
		}{
			// Let upstream traffic resume while the downstream is still
			// blocked, so the second half of the burst really holds a reply.
			{14600, 1200, 0}, {30900, 0, 1500}, {47700, 900, 1500}, {59700, 0, 550},
		} {
			if waitFor(ctx, time.Duration(base+b.at-ticks())*time.Millisecond) != nil {
				return
			}
			writes, reads := link.download.hits.Load(), link.upload.hits.Load()
			now := continuousTime()
			at := now.Milliseconds() - base
			if at < b.at-1 || at > b.at+100 {
				t.Errorf("missed congestion phase %d, started at %d ms", b.at, at)
				return
			}
			link.upload.until.Store(int64(now + time.Duration(b.up)*time.Millisecond))
			link.download.until.Store(int64(now + time.Duration(b.down)*time.Millisecond))
			t.Logf("queue interruption at %d ms, upstream %d ms, downstream %d ms", at, b.up, b.down)
			if waitFor(ctx, time.Duration(max(b.up, b.down))*time.Millisecond) != nil {
				return
			}
			if b.up > 0 && link.upload.hits.Load() == reads || b.down > 0 && link.download.hits.Load() == writes {
				t.Error("missed scheduled congestion", b.at)
			}
		}
	})
	if !repeat {
		m.text(n)
		m.file(n, 0)
	}
	next := m.rotate(n, group)
	if link.download.queue.Load() == nil {
		t.Fatal("downloads ended before the switch observation window")
	}
	if repeat {
		total, count, longest := queuedTraffic(link)
		if total-bulk < 3<<20 || count-delayed < 100 || longest < 40*time.Millisecond {
			t.Fatal("missing sustained cross traffic", total-bulk, count-delayed, longest)
		}
		t.Logf("shared queue, %d download bytes and %d delayed writes this round", total-bulk, count-delayed)
	}
	m.text(n)
	traffic.Wait()
	return next
}

func testWeakRotation(t *testing.T, joinDelay time.Duration) {
	m, link, group, stop := startWeakCall(t, joinDelay)
	defer m.finishWeakCall(stop)
	next := m.congestedRotation(link, group, 2, false)
	stop()
	m.decode(2, group, false)
	m.decode(2, next, false)
	for _, p := range m.clients {
		p.rpc("state", nil)
		if p.view["group"] != next || p.view["entry"] != p.entry || p.view["muted"] != false || p.view["mediaReady"] != true {
			t.Fatal("lost the original entry or microphone during rotation")
		}
	}
	entries := [2]string{m.clients[0].entry, m.clients[1].entry}
	m.end()
	for i := range 2 {
		lost := 0
		for _, row := range m.trace.tracks {
			if row["slot"] == i && row["kind"] == "loss" {
				lost += len(row["times"].([]any))
			}
		}
		before := m.paths[mediaPath{group, entries[i], entries[1-i]}]
		after := m.paths[mediaPath{next, entries[i], entries[1-i]}]
		if lost < 100 || before == nil || after == nil || before.packets < 2200 || after.packets < 200 {
			t.Fatal("insufficient continuous audio or missing loss injection", i, lost)
		}
	}
}
