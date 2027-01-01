//go:build windows && amd64 && integration

package main

import (
	"context"
	"errors"
	"net/http"
	"sync/atomic"
	"testing"
	"time"
)

// Lose two replies after the authenticated gateway has acted. Abort only
// those two HTTP/2 streams. The ordered room subscription stays connected.
func TestWindowsPermitStreamReset(t *testing.T) {
	f := gateway(t)
	a, _ := f.register(t, "Island", nil)
	b, _ := f.register(t, "Lake", a)
	var x *roomTest
	var armed atomic.Bool
	var calls atomic.Int32
	type sample struct {
		start, ticket, due, end time.Duration
		grant                   int64
		sequence                uint64
	}
	replies := make(chan sample, 3)
	relayRoom(t, a, nil, func(_ context.Context, path string, _ []byte) (int, []byte) {
		if path != "/room/group/permit" || !armed.Load() {
			return 0, nil
		}
		n := calls.Add(1)
		if n <= 3 {
			x.gate.Lock()
			p := x.renewals
			if p == nil || !p.inFlight || p.timing == nil {
				x.gate.Unlock()
				t.Error("no pending permit")
				return http.StatusBadRequest, pack("INVALID")
			}
			// The scheduler starts before local checks. The native ticket
			// follows them, so subtracting two ticket times also adds the
			// difference in preparation costs to the backoff under test.
			replies <- sample{p.timing.start, p.started, p.next, continuousTime(), x.grant, p.sequence}
			x.gate.Unlock()
			if n <= 2 {
				panic(http.ErrAbortHandler)
			}
		}
		return 0, nil
	})
	a.t.log = &clientLog{now: time.Now}
	a.t.log.generation.Store(1)
	x = enterTest(t, a)
	x.liveRound(t, 1)
	y := enterTest(t, b)
	group := x.liveRound(t, 2)
	y.liveRound(t, 2)
	check(t, x.intent(group, "mute", false))
	x.wait(t, func(obj) bool {
		x.gate.Lock()
		defer x.gate.Unlock()
		p := x.renewals
		if p == nil || p.inFlight || p.quick != 0 || p.sequence < 2 || x.grant-ticks() < 2650 {
			return false
		}
		armed.Store(true)
		return true
	})
	var rows [3]sample
	for i := range rows {
		select {
		case rows[i] = <-replies:
		case <-x.ctx.Done():
			t.Fatal(context.Cause(x.ctx))
		case <-time.After(3 * time.Second):
			t.Fatal("did not resume the permit exchange")
		}
		if i == 0 {
			check(t, x.intent(group, "mute", true))
		}
	}
	first, retry, regular := rows[0], rows[1], rows[2]
	early, fallback := retry.start-first.end, regular.start-retry.start
	for _, r := range rows {
		if r.ticket < r.start || r.ticket > r.end {
			t.Fatal("ticket outside the request", r)
		}
	}
	if retry.due < first.end+150*time.Millisecond || retry.start < retry.due || early >= 750*time.Millisecond ||
		regular.due < retry.start+time.Second || regular.start < regular.due ||
		first.grant != retry.grant || first.grant != regular.grant ||
		first.sequence+1 != retry.sequence || retry.sequence+1 != regular.sequence {
		t.Fatal("wrong retry timing, sequence or grant", rows)
	}
	x.wait(t, func(obj) bool {
		x.gate.Lock()
		defer x.gate.Unlock()
		return x.grant > first.grant && x.allowed() && x.live.name == group && !x.mic && !x.wantMic
	})
	if x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) || y.liveRound(t, 2) != group {
		t.Fatal("retry changed the microphone or room")
	}
	t.Logf("two lost responses: retry after %v, regular interval %v, ticket interval %v, original room and mute retained", early, fallback, regular.ticket-retry.ticket)
}

// After 1480 ms, another comparable wait and a 50 ms pause would
// exhaust a 3000 ms grant. Use real replies and require new authority
// and sender progress, even if the old proof display has to expire.
func TestWindowsPeerSpikes(t *testing.T) {
	f := gateway(t)
	a, _ := f.register(t, "Delta", nil)
	b, _ := f.register(t, "Lake", a)
	var armed atomic.Bool
	var calls atomic.Int32
	var previous atomic.Int64
	var x *roomTest
	relayRoom(t, a, nil, func(ctx context.Context, path string, _ []byte) (int, []byte) {
		if path != "/room/group/permit" || !armed.Load() {
			return 0, nil
		}
		switch calls.Add(1) {
		case 1:
			_ = waitFor(ctx, 1480*time.Millisecond)
		case 2:
			x.gate.Lock()
			previous.Store(x.grant)
			x.gate.Unlock()
			_ = waitFor(ctx, 1470*time.Millisecond)
		}
		return 0, nil
	})
	traceFailedPermits(t, a)
	x = enterTest(t, a)
	x.liveRound(t, 1)
	y := enterTest(t, b)
	group := x.liveRound(t, 2)
	y.liveRound(t, 2)
	check(t, x.intent(group, "mute", false))
	x.wait(t, func(obj) bool {
		x.gate.Lock()
		defer x.gate.Unlock()
		p := x.renewals
		if p == nil || p.inFlight || p.quick != 0 || p.sequence < 4 || x.grant-ticks() < 2650 {
			return false
		}
		armed.Store(true)
		return true
	})
	x.wait(t, func(obj) bool {
		x.gate.Lock()
		defer x.gate.Unlock()
		return previous.Load() > 0 && x.grant > previous.Load() && x.allowed() && x.live.name == group && x.mic
	})
	t.Logf("renewed with %d ms observed before old deadline", previous.Load()-ticks())
	if y.liveRound(t, 2) != group || !x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
		t.Fatal("lost original sender or receiver")
	}
}

// An early reply is not enough. The shorter ordinary TTL must immediately
// rearm the watchdog, and neither the host lock nor native work can bridge
// it. The in-memory trace confirms which part of the request actually waited.
func TestWindowsRenewalCommitDeadline(t *testing.T) {
	for _, phase := range []string{"shorter", "relock", "native", "malformed"} {
		t.Run(phase, func(t *testing.T) {
			f := gateway(t)
			l, _ := f.register(t, "Shore", nil)
			var x *roomTest
			var arm atomic.Bool
			var count atomic.Int32
			relayRoom(t, l, nil, func(_ context.Context, path string, data []byte) (int, []byte) {
				if path != "/room/group/permit" || !arm.Load() {
					return 0, nil
				}
				switch count.Add(1) {
				case 1:
					var reply permit
					if unpack(data, &reply) != nil {
						t.Error("missing initial permit")
						return http.StatusBadRequest, pack("INVALID")
					}
					reply.TTL = 1200
					if phase == "shorter" {
						reply.TTL = 350
					}
					return http.StatusOK, pack(reply)
				case 2:
					if phase == "malformed" {
						var reply permit
						if unpack(data, &reply) != nil {
							t.Error("missing second permit")
							return http.StatusBadRequest, pack("INVALID")
						}
						reply.Refresh = 500
						return http.StatusOK, pack(reply)
					}
					if phase != "shorter" {
						x.gate.Lock()
						left := x.grant - ticks()
						release := x.gate.Unlock
						if phase == "native" {
							x.gate.Unlock()
							l.t.core.lifetime.Lock()
							release = l.t.core.lifetime.Unlock
						}
						// The HTTP response still returns immediately over the
						// test relay, independently of these client-side locks.
						time.AfterFunc(time.Duration(left+60)*time.Millisecond, release)
					}
				}
				return 0, nil
			})
			log := &clientLog{now: time.Now}
			log.generation.Store(1)
			l.t.log = log
			x = enterTest(t, l)
			group := x.liveRound(t, 1)
			check(t, x.intent(group, "mute", false))
			x.gate.Lock()
			first := x.grant
			x.gate.Unlock()
			arm.Store(true)
			var shorter int64
			x.wait(t, func(_ obj) bool {
				x.gate.Lock()
				defer x.gate.Unlock()
				shorter = x.grant
				return shorter > ticks() && shorter < first
			})
			select {
			case <-x.ctx.Done():
			case <-time.After(3 * time.Second):
				t.Fatal("renewal crossed the previous deadline")
			}
			if phase == "malformed" {
				if !errors.Is(context.Cause(x.ctx), invalid) || ticks() >= shorter || count.Load() != 2 ||
					x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
					t.Fatal("accepted or retried a malformed reply", context.Cause(x.ctx))
				}
				check(t, x.leave(t.Context()))
				return
			}
			if !errors.Is(context.Cause(x.ctx), failure("GROUP_LEASE_EXPIRED")) || ticks() < shorter || l.ctx.Err() != nil ||
				x.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func([]byte) {}) {
				t.Fatal("wrong deadline or post-expiry media", context.Cause(x.ctx))
			}
			check(t, x.leave(t.Context()))
			if phase == "shorter" {
				if count.Load() != 1 {
					t.Fatal("sent after shortened TTL")
				}
				return
			}
			log.mu.Lock()
			defer log.mu.Unlock()
			for _, row := range log.pending {
				if row.op != (logOp{"room", "permitTiming"}) || row.duration == nil || row.outcome == "succeeded" {
					continue
				}
				d := row.details.(obj)
				left, _ := d["old_left_us"].(int64)
				reply, _ := d["reply_us"].(int64)
				lock, _ := d["relocked_us"].(int64)
				if reply > 0 && reply < left && lock >= reply && *row.duration >= left &&
					(phase == "relock" && lock >= left || phase == "native" && lock < left) {
					t.Logf("remaining %d us, reply %d us, relocked %d us, finished %d us", left, reply, lock, *row.duration)
					return
				}
			}
			t.Fatal("injection did not cross the deadline at the expected stage")
		})
	}
}
