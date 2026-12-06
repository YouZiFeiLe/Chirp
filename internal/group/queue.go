package group

import (
	"errors"
	"slices"
	"time"
)

const (
	maxWaiting = 64
	queueRetry = 500 * time.Millisecond
	queueIdle  = 4 * time.Second
)

var errQueueFull = errors.New("room admission queue full")

// A place only orders prepare requests. It carries no roster, consent, key
// package or admission. A new signed prepare with the same binding must still
// pass the database reservation check before the head can start a candidate.
type queuedJoin struct {
	identity, publicKey, bindingHash string
	until                            time.Time
}

func (h *roomHub) pruneQueueLocked(now time.Time) {
	h.queue = slices.DeleteFunc(h.queue, func(q *queuedJoin) bool { return !now.Before(q.until) })
}

// Position 1 is next after the active candidate. A zero result grants the
// caller its turn to evaluate the current roster, never the roster at enqueue.
func (h *roomHub) takeTurnLocked(id, key string, r Request, now time.Time) (int, error) {
	if h.pending != nil && h.pending.entrant == id {
		return 0, nil // Retry of the active candidate, checked against its own binding.
	}
	h.pruneQueueLocked(now)
	for i, q := range h.queue {
		if q.identity != id {
			continue
		}
		if q.publicKey != key || q.bindingHash != r.Binding.Hash() {
			return 0, ErrBinding
		}
		if i == 0 && h.pending == nil {
			h.queue = slices.Delete(h.queue, 0, 1)
			return 0, nil
		}
		q.until = now.Add(queueIdle)
		return i + 1, nil
	}
	if h.pending == nil && len(h.queue) == 0 {
		return 0, nil
	}
	if len(h.queue) >= maxWaiting {
		return 0, errQueueFull
	}
	h.queue = append(h.queue, &queuedJoin{identity: id, publicKey: key, bindingHash: r.Binding.Hash(), until: now.Add(queueIdle)})
	return len(h.queue), nil
}

// A queue cancellation can never cancel a promoted candidate. The caller also
// releases the exact database reservation with leave, including on lost replies.
func (h *roomHub) cancelWaitLocked(id, key string) error {
	for i, q := range h.queue {
		if q.identity == id {
			if q.publicKey != key {
				return ErrBinding
			}
			h.queue = slices.Delete(h.queue, i, i+1)
			break
		}
	}
	return nil
}
