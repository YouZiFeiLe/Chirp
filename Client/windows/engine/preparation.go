//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"context"
	"errors"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/group"
)

// A candidate has at most one preparation step in progress. Only the room loop
// reads or changes the candidate and invokes commit. The worker gets a
// frozen request and a private reply, never the live roster or native keys.
type preparationResult struct {
	owner     *candidate
	startedIn *group.State
	op        string
	commit    func() error
	err       error
}

func (r *admission) prepareStep(c *candidate, op string, q group.Request, dst any, commit func() error) error {
	if (op == "publish" || op == "ready") && (!c.built || !c.pinned || c.trustBoxes == nil) {
		return changed
	}
	q.Room, q.Entry, q.Round = r.room, r.entry, c.name
	var request any = q
	if op == "ready" {
		request = group.ReportRequest{Request: q, TrustBoxes: c.trustBoxes}
	}
	body, err := enc.Marshal(request)
	if err != nil {
		return invalid
	}
	return r.runPreparation(c, op, func(ctx context.Context) error {
		return r.l.t.postBytes(ctx, "/room/group/"+op, body, "", dst)
	}, commit)
}

func (r *admission) runPreparation(c *candidate, op string, work func(context.Context) error, commit func() error) error {
	if r.preparation != nil || r.confirmation != nil || c.end <= ticks() || !r.trustsCandidate(c) || !c.preparing(r.current, c.roster) {
		return changed
	}
	result := preparationResult{owner: c, startedIn: r.current, op: op, commit: commit}
	done := make(chan preparationResult, 1)
	ctx, cancel := context.WithTimeout(r.ctx, 5*time.Second)
	c.cancel, r.preparation = cancel, done
	r.wg.Go(func() {
		defer cancel()
		result.err = work(ctx)
		done <- result
	})
	return nil
}

// Wait for a new state or the ordinary room tick on the existing "not
// ready" responses. If state already advanced during I/O, recheck now.
func (r *admission) prepared(result preparationResult) (wait bool, err error) {
	c := result.owner
	if c != r.next || c.end <= ticks() || !r.trustsCandidate(c) || !c.preparing(r.current, c.roster) {
		return false, changed
	}
	err = result.err
	if result.op != "pin" && !c.retryStep && status(err, 429) && errors.Is(err, busy) {
		c.retryStep = true
		r.retry = time.After(250 * time.Millisecond)
		return true, nil
	}
	c.retryStep = false
	if conflictingStep(err) {
		switch result.op {
		case "pair":
			return result.startedIn == r.current, nil
		case "offer":
			if len(c.roster) > 2 && c.kind != "rotate" {
				return result.startedIn == r.current, nil
			}
		case "offers", "consents":
			if len(c.roster) > 1 {
				return result.startedIn == r.current, nil
			}
		case "welcome":
			return result.startedIn == r.current, nil
		}
	}
	if err != nil {
		return false, err
	}
	return false, result.commit()
}

// The local discard is complete. An acknowledgement for the exact failed
// addition may still be in transit when the next ordered state arrives.
func (r *admission) abortAddition(c *candidate) {
	q := group.Request{Room: r.room, Entry: r.entry, Round: c.name}
	ctx, cancel := context.WithCancel(r.ctx)
	done := make(chan error, 1)
	c.cancel, r.aborting = cancel, done
	r.wg.Go(func() {
		defer cancel()
		err := r.l.t.post(ctx, "/room/group/abort", q, nil)
		if status(err, 429) && errors.Is(err, busy) && waitFor(ctx, 250*time.Millisecond) == nil {
			err = r.l.t.post(ctx, "/room/group/abort", q, nil)
		}
		if temporaryRoundError(err) || status(err, 403) && errors.Is(err, denied) {
			err = nil
		}
		done <- err
	})
}
