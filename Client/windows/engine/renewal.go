//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"errors"
	"time"
)

// Room traffic only affects scheduling. No value here is evidence of
// membership, permission to send, or a substitute for the expiry watchdog.
// All fields are owned by admission.gate.
type roomTraffic struct {
	cooldown, severeUntil time.Duration
	afterBusy, healthy    int
	slow                  bool
}

func (q *roomTraffic) congested(now time.Duration, severe bool) {
	q.slow, q.healthy = true, 0
	if severe {
		q.severeUntil = max(q.severeUntil, now+2*time.Second)
	}
}

func (q *roomTraffic) permitResult(done, elapsed time.Duration, err error, ordinary bool) {
	if status(err, 429) && errors.Is(err, busy) {
		q.cooldown, q.afterBusy = done+10*time.Second, 3
	}
	if q.cooldown > 0 {
		if err != nil {
			q.afterBusy = 3
		} else if ordinary {
			q.afterBusy = max(0, q.afterBusy-1)
			if q.afterBusy == 0 && done >= q.cooldown {
				q.cooldown = 0
			}
		}
	}
	if err != nil || elapsed >= 250*time.Millisecond {
		q.congested(done, err != nil || elapsed >= time.Second)
	} else if ordinary && q.slow {
		q.healthy++
		if q.healthy >= 3 {
			q.slow = false
		}
	}
}

// The native proof and voice ledgers each retain eight sends per direction.
// Leave one position for a control wake. Count all tickets, including failed
// requests and the post-switch burst. A one-person round has no peer rows.
type permitPacing struct {
	starts                   [7]time.Duration
	count                    int
	recent                   [4]time.Duration
	backoff, transportFailed bool
	fallback, retryBudget    time.Duration
	started                  time.Duration
}

func (p *permitPacing) begin(now time.Duration) {
	p.started = now
	p.transportFailed = false
	copy(p.starts[:], p.starts[1:])
	p.starts[len(p.starts)-1] = now
	p.count = min(p.count+1, len(p.starts))
}

func (p *permitPacing) canAdvance(at time.Duration, solo bool) bool {
	return solo || p.count < len(p.starts) || at-p.starts[0] >= 5*time.Second
}

func (p *permitPacing) ordinary(start, done, scheduled, until time.Duration, solo, heartbeatPending bool) time.Duration {
	// With peers, leave a short gap for other streams. A lone member
	// normally needs all available time for the next spike. Only space
	// out a slow reply overlapping a heartbeat, with ample time left.
	period, gap := 750*time.Millisecond, 50*time.Millisecond
	if solo {
		period = 500 * time.Millisecond
		if !heartbeatPending || done-start < 750*time.Millisecond || until-done <= 1250*time.Millisecond {
			gap = 0
		}
	} else if until-done <= max(300*time.Millisecond, done-start+gap) {
		// Don't spend the inter-stream gap if another round trip as
		// slow as this one would then miss the new grant's deadline.
		gap = 0
	}
	at := max(start+period, done+gap)
	if at < scheduled && p.canAdvance(at, solo) {
		return at
	}
	return scheduled
}

// Only advance a completed transient failure once. Recheck the budget at
// dispatch, since the timer can wake late. Never cancel a request to retry it.
func (p *permitLoop) retryEarly(done, until time.Duration, solo bool) {
	at := done + 150*time.Millisecond
	if p.backoff || !p.transportFailed || at >= p.next || !p.canAdvance(at, solo) {
		return
	}
	budget := 300 * time.Millisecond
	for _, d := range p.recent {
		budget = max(budget, d+100*time.Millisecond)
	}
	if until-at > budget {
		p.fallback, p.retryBudget, p.next = p.next, budget, at
	}
}

func (p *permitLoop) wait(now, until time.Duration) time.Duration {
	if p.retryBudget > 0 && until-now <= p.retryBudget {
		p.next = p.fallback
		p.retryBudget = 0
	}
	if (p.quick > 0 || p.backoff) && p.next > now {
		return p.next - now
	}
	// If the timer and a wake became ready together, one fresh request
	// under gate sees both. Do not leave a second trigger for the next tick.
	select {
	case <-p.wakeup:
	default:
	}
	return 0
}

func (r *admission) scheduleRenewal(p *permitLoop, start, done time.Duration, err error) {
	burst := p.quick > 0
	p.schedule(start, done, err, r.nextEvidenceExpiry())
	p.retryBudget = 0
	r.traffic.permitResult(done, done-start, err, !burst)
	if !burst && r.traffic.cooldown == 0 {
		solo := len(r.live.members) == 1
		if err == nil {
			p.next = p.ordinary(start, done, p.next, time.Duration(r.grant)*time.Millisecond, solo, r.heartbeatPending.Load())
			// Offer the first fast reply after a severe stall to the identity
			// monitor while bulk traffic is still paused. Never wait for it.
			if r.l != nil && done < r.traffic.severeUntil && r.traffic.slow && r.traffic.healthy == 1 &&
				done-start < 125*time.Millisecond && r.grant-done.Milliseconds() > 2000 && !r.suspended && r.replacing == nil {
				select {
				case r.l.trustWindow <- struct{}{}:
				default:
				}
			}
		} else if r.grant != 0 {
			p.retryEarly(done, time.Duration(r.grant)*time.Millisecond, solo)
		}
	}
	p.backoff = err != nil
	if err != nil {
		p.recent = [4]time.Duration{}
	} else if !burst {
		copy(p.recent[:], p.recent[1:])
		p.recent[len(p.recent)-1] = done - start
	}
}
