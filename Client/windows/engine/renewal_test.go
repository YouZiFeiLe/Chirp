//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func loadNetworkCases(t *testing.T, dst any) {
	t.Helper()
	const path = "docs/weak-network/Chirp-V6-Network-Cases.json"
	data, err := os.ReadFile("../../../" + path)
	if errors.Is(err, os.ErrNotExist) {
		data, err = os.ReadFile(path)
	}
	check(t, err)
	check(t, json.Unmarshal(data, dst))
}

func TestWindowsRenewalVectors(t *testing.T) {
	var vectors struct {
		TimingCases []struct {
			ID                                       string
			HistoryMS                                []int64
			NextCostMS, OldDeadlineMS, ExistingDueMS int64
			BeginsInWindow                           int
			Cooldown, HeartbeatPending               bool
			Expected                                 map[string]struct {
				PlanMS, MarginMS int64
				Outcome          string
			}
		}
	}
	loadNetworkCases(t, &vectors)
	if len(vectors.TimingCases) != 27 {
		t.Fatal("missing Windows scenarios")
	}
	const s = 10 * time.Second
	for _, tc := range vectors.TimingCases {
		for name, n := range map[string]int{"W_solo": 1, "W_multi": 2} {
			t.Run(tc.ID+"/"+name, func(t *testing.T) {
				r := admission{live: &activeRound{members: make([]store.Place, n)}, grant: s.Milliseconds() + tc.OldDeadlineMS}
				r.heartbeatPending.Store(tc.HeartbeatPending)
				var p permitLoop
				for i := tc.BeginsInWindow - 1; i >= 0; i-- {
					p.begin(s - time.Duration(i)*500*time.Millisecond)
				}
				if tc.Cooldown {
					r.traffic.cooldown = s + 2*time.Second
				}
				if tc.ExistingDueMS != 0 {
					r.security.expires = s.Milliseconds() + tc.ExistingDueMS + 300
				}
				r.scheduleRenewal(&p, s, s+time.Duration(tc.HistoryMS[len(tc.HistoryMS)-1])*time.Millisecond, nil)
				planned := (p.next - s).Milliseconds()
				margin := tc.OldDeadlineMS - planned - tc.NextCostMS
				outcome := "in_time"
				if planned >= tc.OldDeadlineMS {
					outcome = "stop_before_send"
				} else if margin <= 0 {
					outcome = "miss"
				}
				want := tc.Expected[name]
				if planned != want.PlanMS || margin != want.MarginMS || outcome != want.Outcome {
					t.Fatalf("got %d ms / %d ms / %s, want %+v", planned, margin, outcome, want)
				}
			})
		}
	}
}

func TestWindowsDirectoryPoll(t *testing.T) {
	const s = time.Second
	l := &login{}
	for _, tc := range []struct {
		period, lead time.Duration
	}{
		{15 * s, 6 * s}, {20 * s, 3 * s},
	} {
		p := directoryPoll{interval: tc.period, lead: tc.lead}
		const installed = 10 * s
		const target = installed + 60*s
		start := target - tc.period
		l.active.Store(nil)
		p.schedule(l, start, nil)
		if p.due != target {
			t.Fatal("accelerated outside an active room")
		}
		ctx, cancel := context.WithCancel(t.Context())
		r := &admission{ctx: ctx}
		l.active.Store(r)
		p.schedule(l, start, nil)
		if p.due != target {
			t.Fatal("used an uninstalled round")
		}
		r.switchTime.Store(int64(installed))
		for offset := -tc.period; offset <= tc.period; offset += time.Millisecond {
			at := start + offset
			p.schedule(l, at, nil)
			if p.regular != at+tc.period || p.due > p.regular || p.due-at < tc.period-tc.lead-2*s {
				t.Fatal("poll postponed or too close", tc, offset, p)
			}
			advance := offset >= s-tc.lead && offset <= 2*s
			if (p.due < p.regular) != advance || advance && p.due != target-tc.lead {
				t.Fatal("wrong phase", tc, offset, p)
			}
		}
		p.schedule(l, start, nil)
		p.schedule(l, p.due, offline)
		if p.due != target {
			t.Fatal("lost regular opportunity after early failure")
		}
		p.schedule(l, target, offline)
		if p.due != target+tc.period {
			t.Fatal("repeated fast retry")
		}
		p.schedule(l, start, nil)
		p.schedule(l, target+s, offline)
		if p.due != target+s+tc.period {
			t.Fatal("late wake caught up stale polls")
		}
		p.schedule(l, start, nil)
		p.schedule(l, p.due, nil)
		if p.due != target-tc.lead+tc.period {
			t.Fatal("duplicated a successful early poll")
		}
		cancel()
		p.schedule(l, start, nil)
		if p.due != target {
			t.Fatal("advanced for retired room")
		}
	}
}

func TestWindowsTrustWindow(t *testing.T) {
	const s = time.Second
	const period = 15 * s
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	r := &admission{ctx: ctx}
	l := &login{}
	l.active.Store(r)
	r.switchTime.Store(int64(s))
	p := directoryPoll{interval: period, lead: 6 * s}
	p.schedule(l, s, nil)
	at := s + 5*s
	if p.advance(l, at-1) || !p.advance(l, at) || p.due != at || p.regular != s+period || p.advance(l, at+s) {
		t.Fatal("advanced too soon, too often or lost the original poll")
	}
	p.schedule(l, at, offline)
	if p.due != s+period {
		t.Fatal("failed opportunity lost the regular poll")
	}
	p.schedule(l, s, nil)
	if p.advance(l, p.due) || p.advance(l, p.due+s) {
		t.Fatal("replayed a late hint")
	}
	p.schedule(l, at, nil)
	if p.due != at+period || p.regular != p.due {
		t.Fatal("did not count from the successful early poll")
	}
	if p.advance(l, at+period/2-1) || !p.advance(l, at+period/2) {
		t.Fatal("repeated congestion bypassed the minimum spacing")
	}
	// A normal poll might start in the middle of an outage. A clear
	// connection a moment later is useful, without enabling a retry loop.
	p.schedule(l, 30*s, nil)
	if p.advance(l, 31*s-1) || !p.advance(l, 31*s) {
		t.Fatal("wrong spacing after a scheduled poll")
	}
	p.schedule(l, 31*s, nil)
	if p.due != 46*s || p.advance(l, 32*s) || p.advance(l, 31*s+period/2-1) {
		t.Fatal("recovery created redundant scans")
	}
	p.schedule(l, 46*s, nil)
	if p.advance(l, 54*s) || p.due != 55*s {
		t.Fatal("displaced the existing pre-rotation poll")
	}
	p.schedule(l, 49*s, nil)
	if p.advance(l, 55*s) || p.advance(l, 57*s) || p.due != 64*s {
		t.Fatal("started optional work during rotation")
	}
	// Two congested peers recovered roughly 5.85 seconds from their
	// respective switches. Later opportunities can be lost to downloads.
	p = directoryPoll{interval: period, lead: 6 * s}
	p.schedule(l, s, nil)
	if !p.advance(l, s+5850*time.Millisecond) {
		t.Fatal("missed recovery just after the initial exchange")
	}
	p = directoryPoll{interval: period, lead: 6 * s}
	p.schedule(l, s, nil)
	r.switchTime.Store(0)
	if p.advance(l, at) {
		t.Fatal("advanced before the initial switch")
	}
	r.switchTime.Store(int64(s))
	cancel()
	if p.advance(l, at) {
		t.Fatal("advanced for a retired admission")
	}
}

func TestWindowsRecoverySignal(t *testing.T) {
	const ms = time.Millisecond
	const now = 10000 * ms
	for _, tc := range []struct {
		name               string
		severe             bool
		age, elapsed, left int64
		want               bool
	}{
		{"mild", false, 100, 60, 2900, false},
		{"fast", true, 500, 60, 2900, true},
		{"last_chance", true, 1999, 124, 2001, true},
		{"stale_hint", true, 2000, 60, 2900, false},
		{"slow_recovery", true, 500, 125, 2900, false},
		{"short_grant", true, 500, 60, 2000, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			// A buffer in this test stands in for the waiting monitor.
			l := &login{trustWindow: make(chan struct{}, 2)}
			r := admission{l: l, live: &activeRound{members: make([]store.Place, 1)}, grant: now.Milliseconds() + tc.left}
			r.traffic.congested(now-time.Duration(tc.age)*ms, tc.severe)
			var p permitLoop
			r.scheduleRenewal(&p, now-time.Duration(tc.elapsed)*ms, now, nil)
			if (len(l.trustWindow) != 0) != tc.want {
				t.Fatal("wrong recovery notification", len(l.trustWindow))
			}
			received := len(l.trustWindow)
			r.grant += 500
			r.scheduleRenewal(&p, now+450*ms, now+500*ms, nil)
			if len(l.trustWindow) != received {
				t.Fatal("signalled again in the same recovery")
			}
		})
	}
}

func TestWindowsRenewalLimits(t *testing.T) {
	const ms = time.Millisecond
	for _, solo := range []bool{true, false} {
		p := permitLoop{wakeup: make(chan struct{}, 1)}
		period := 750 * ms
		if solo {
			period = 500 * ms
		}
		for _, cost := range []time.Duration{30 * ms, period - ms, period, 1100 * ms, 1474 * ms, 1475 * ms, 1480 * ms, 2699 * ms, 2700 * ms, 2800 * ms} {
			at := p.ordinary(time.Second, time.Second+cost, 5*time.Second, 4*time.Second, solo, false)
			earliest := cost
			if !solo && cost < 1475*ms {
				earliest += 50 * ms
			}
			if at != time.Second+max(earliest, period) {
				t.Fatal("wrong spacing after successful permit", solo, cost, at)
			}
			p.next = at
			p.wake()
			if p.wait(at, 4*time.Second) != 0 || len(p.wakeup) != 0 {
				t.Fatal("duplicate timer and control wake")
			}
		}
	}
	r := admission{live: &activeRound{members: make([]store.Place, 2)}, grant: 3000}
	p := permitLoop{quick: 4, wakeup: make(chan struct{}, 1)}
	for _, at := range []int{0, 100, 300, 600, 1600, 2350, 3100, 4100} {
		s := time.Duration(at) * ms
		if p.next != s {
			t.Fatalf("expected %v, got %v", s, p.next)
		}
		p.begin(s)
		r.scheduleRenewal(&p, s, s+20*ms, nil)
	}
	// Seven existing sends exclude optional advances. Once the oldest
	// leaves the five second interval it no longer counts.
	if p.canAdvance(5099*ms, false) || !p.canAdvance(5100*ms, false) {
		t.Fatal("wrong echo boundary")
	}
	if !p.canAdvance(4101*ms, true) {
		t.Fatal("solo has no peer ledger")
	}
	p.begin(6 * time.Second)
	r.scheduleRenewal(&p, 6*time.Second, 6050*ms, &serviceError{status: 429, code: busy})
	p.wake()
	if len(p.wakeup) != 0 || p.next != 7*time.Second || p.wait(6100*ms, 0) != 900*ms {
		t.Fatal("BUSY backoff bypassed")
	}
	// A new round has independent tickets but inherits room congestion.
	p = permitLoop{}
	for _, tc := range []struct{ start, want time.Duration }{
		{7 * time.Second, 8 * time.Second}, {16 * time.Second, 17 * time.Second}, {17 * time.Second, 17750 * ms},
	} {
		p.begin(tc.start)
		r.scheduleRenewal(&p, tc.start, tc.start+12*ms, nil)
		if p.next != tc.want {
			t.Fatalf("cooldown at %v, next %v", tc.start, p.next)
		}
	}
}

func TestWindowsBoundedPermitRetry(t *testing.T) {
	for _, tc := range []struct {
		name                  string
		until, dispatch, want int64
		transport             bool
	}{
		{"S17", 3000, 1250, 1250, true},
		{"S18", 1750, 1250, 2000, true},
		{"late timer", 1800, 1300, 2000, true},
		{"no prior grant", 0, 1250, 2000, true},
		{"local failure", 3000, 1250, 2000, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			const ms = time.Millisecond
			r := admission{live: &activeRound{members: make([]store.Place, 1)}, grant: tc.until}
			var p permitLoop
			p.begin(time.Second)
			p.recent[0] = 400 * ms
			p.transportFailed = tc.transport
			r.scheduleRenewal(&p, time.Second, 1100*ms, offline)
			now := time.Duration(tc.dispatch) * ms
			if at := now + p.wait(now, time.Duration(tc.until)*ms); at.Milliseconds() != tc.want {
				t.Fatalf("retry at %v", at)
			}
			s := p.next
			p.begin(s)
			p.transportFailed = true
			r.scheduleRenewal(&p, s, s+10*ms, offline)
			if p.next != s+time.Second {
				t.Fatal("accelerated twice without a success")
			}
		})
	}
}

func TestWindowsPermitBudget(t *testing.T) {
	ctx, stop := context.WithCancelCause(t.Context())
	defer stop(nil)
	r := &admission{ctx: ctx, stop: stop, l: &login{}, live: &activeRound{deadline: ticks() + 20000}}
	r.l.auth.Store(&directory{until: ticks() + 30000, wall: nowMS() + 30000})
	r.grant = ticks()
	if _, err := r.timeLeft(); !errors.Is(err, failure("GROUP_LEASE_EXPIRED")) {
		t.Fatal("equal deadline authorized", err)
	}
	if !errors.Is(r.permitCallError(invalid), failure("GROUP_LEASE_EXPIRED")) || r.permitCallError(nativeError) != nativeError {
		t.Fatal("lost the cause of a native failure at expiry")
	}
	r.grant = ticks() + 5000
	if r.permitCallError(invalid) != invalid {
		t.Fatal("unexpired ticket rejection must be terminal")
	}
	r.live.deadline = ticks() + 300
	if left, err := r.timeLeft(); err != nil || left > 300 {
		t.Fatalf("round limit not honored %v %v", left, err)
	}
}
