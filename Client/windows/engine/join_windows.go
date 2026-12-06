package main

import (
	"context"
	"errors"
	"math"
	"strings"
	"sync"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

var errJoinCancelled = errors.New("JOIN_CANCELLED")

func validAdmissionProof(proof string) bool {
	payload, signature, ok := strings.Cut(proof, ".")
	if !ok || payload == "" || signature == "" || len(proof) > 2048 {
		return false
	}
	for _, segment := range []string{payload, signature} {
		for _, c := range []byte(segment) {
			if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
				return false
			}
		}
	}
	return true
}

type joinAttempt struct {
	key      string
	ctx      context.Context
	stop     context.CancelFunc
	approval chan struct{}
}

// Registration happens on the pipe reader, before either command enters the
// room actor. A cancellation can therefore interrupt an HTTP or RTC wait.
type joinRequests struct {
	mu       sync.Mutex
	current  *joinAttempt
	login    string
	sequence int64
}

// An abandoned HTTP request can still commit after a newer request starts.
// Use a strictly increasing sequence within this login, including failed and
// cancelled attempts, so a delayed request cannot replace the newer admission.
func (j *joinRequests) next(login string, server int64) (int64, error) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.login != login {
		j.login = login
		j.sequence = 0
	}
	if server < 0 || max(server, j.sequence) == math.MaxInt64 {
		return 0, invalid
	}
	j.sequence = max(server, j.sequence) + 1
	return j.sequence, nil
}

func (j *joinRequests) begin(parent context.Context, key string) *joinAttempt {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.current != nil {
		j.current.stop()
	}
	ctx, stop := context.WithCancel(parent)
	j.current = &joinAttempt{key: key, ctx: ctx, stop: stop}
	return j.current
}

func (j *joinRequests) cancel(key string) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.current != nil && j.current.key == key {
		j.current.stop()
	}
}

func (j *joinRequests) stopCurrent() {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.current != nil {
		j.current.stop()
	}
}

func (j *joinRequests) approveFallback(key string) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if a := j.current; a != nil && a.key == key && a.approval != nil {
		select {
		case a.approval <- struct{}{}:
		default:
		}
	}
}

var errJoinTimeout = errors.New("JOIN_TIMED_OUT")

// The actor can service the current call while the candidate is idle. A nil
// done channel denotes the outer loop. Only one admission can be suspended.
type joinPause struct {
	done, approved <-chan struct{}
	timer          <-chan time.Time
}

func (p joinPause) timeout() error {
	if p.approved != nil {
		return errJoinTimeout
	}
	return nil
}

func (e *engine) waitJoin(ctx context.Context, delay time.Duration, approved <-chan struct{}) error {
	timer := time.NewTimer(delay)
	defer timer.Stop()
	p := joinPause{ctx.Done(), approved, timer.C}
	if e.pump != nil {
		err := e.pump(p)
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return err
	}
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return p.timeout()
	case <-approved:
		return ctx.Err()
	}
}

func (e *engine) joinProgress(r *activeRoom, phase string, position int, until int64) {
	if e.notify != nil {
		e.notify("joinProgress", obj{"key": r.attemptKey, "room": r.policy.RoomID, "phase": phase, "position": position, "until": until})
	}
}

func (e *engine) confirmFallback(ctx context.Context, r *activeRoom, expires int64, outcome joinOutcome) error {
	deadline := time.Unix(expires, 0)
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if time.Until(deadline) <= 0 {
		return errJoinTimeout
	}
	// Presence at click time can be stale after queueing. A declined candidate
	// already proves there were peers, even if media presence lags the roster.
	var state *directoryState
	if outcome == joinDirect && e.room == nil {
		e.joinProgress(r, "checkingRoom", 0, 0)
		check, stop := context.WithTimeout(ctx, min(2*time.Second, time.Until(deadline)))
		var err error
		state, err = e.readDirectory(check)
		stop()
		if err != nil && !temporarilyUnavailable(err) {
			return err
		}
	}
	if e.maintenance.Active {
		return errMaintenance
	}
	remaining := time.Until(deadline)
	if remaining <= 0 {
		return errJoinTimeout
	}
	if state.knownEmpty(r.policy.RoomID) {
		return ctx.Err()
	}
	e.joins.mu.Lock()
	a := e.joins.current
	if a == nil || a.ctx != ctx || a.key != r.attemptKey || ctx.Err() != nil {
		e.joins.mu.Unlock()
		return errJoinCancelled
	}
	ch := make(chan struct{}, 1)
	a.approval = ch
	e.joins.mu.Unlock()
	e.joinProgress(r, "fallback", 0, ticks()+remaining.Milliseconds())
	if err := e.waitJoin(ctx, remaining, ch); err != nil {
		return err
	}
	if time.Now().Unix() >= expires {
		return errJoinTimeout
	}
	return ctx.Err()
}

func (j *joinRequests) finish(a *joinAttempt) {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.current == a {
		j.current = nil
	}
	a.stop()
}

// Linearize the handoff from preparation to the active room. A subsequent
// join may supersede a pending attempt, but cannot cancel a committed call.
func (j *joinRequests) commit(ctx context.Context) bool {
	j.mu.Lock()
	defer j.mu.Unlock()
	if ctx.Err() != nil {
		return false
	}
	if j.current != nil && j.current.ctx == ctx {
		j.current = nil
	}
	return true
}

func (e *engine) runJoin(parent context.Context, c command) error {
	a := c.join
	if a == nil {
		return invalid
	}
	// The session monitor can also retire this attempt while the actor waits.
	stop := context.AfterFunc(parent, a.stop)
	defer stop()
	defer e.joins.finish(a)
	err := e.prepareRoom(a.ctx, parent, c.Args)
	if a.ctx.Err() != nil {
		return errJoinCancelled
	}
	return err
}

func (e *engine) cancelCommittedJoin(ctx context.Context, key string) error {
	if key != "" && e.room != nil && e.room.attemptKey == key {
		e.leaveRoom(ctx)
	}
	return nil
}

// A server may already have committed an admission when the caller cancels
// its wait. Drain the response separately and release only that entry.
func claimAdmission(ctx, lifetime context.Context, base, credential, id string, seq int64, proof string) (admission, error) {
	return requestAdmission(ctx, lifetime, base, credential, id, seq, proof, "join")
}

func requestAdmission(ctx, lifetime context.Context, base, credential, id string, seq int64, proof, operation string) (admission, error) {
	if ctx.Err() != nil {
		return admission{}, errJoinCancelled
	}
	type result struct {
		join admission
		err  error
	}
	replies := make(chan result)
	base = strings.TrimRight(base, "/") + "/"
	go func() {
		var j admission
		work, stop := context.WithTimeout(lifetime, 10*time.Second)
		defer stop()
		_, err := request(work, "admission", "POST", base+operation, obj{"join_sequence": seq, "preflight_proof": proof}, credential, nil, &j, 2<<20)
		select {
		case replies <- result{j, err}:
		case <-ctx.Done():
			if err == nil && j.Room == id && j.Sequence == seq && store.ValidEntryID(j.Entry) {
				cleanup, cancel := context.WithTimeout(context.WithoutCancel(lifetime), 3*time.Second)
				defer cancel()
				_, _ = request(cleanup, "leave", "POST", base+"leave", obj{"entry_id": j.Entry}, credential, nil, nil, 65536)
			}
		}
	}()
	select {
	case v := <-replies:
		return v.join, v.err
	case <-ctx.Done():
		return admission{}, errJoinCancelled
	}
}
