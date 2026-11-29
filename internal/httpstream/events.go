// Package httpstream writes bounded, unbuffered SSE notifications.
package httpstream

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"time"
)

func Start(w http.ResponseWriter) {
	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("X-Accel-Buffering", "no")
}

func Write(w http.ResponseWriter, event string, revision uint64, value any) error {
	data, err := json.Marshal(value)
	if err != nil {
		return err
	}
	if len(data) > 4096 {
		return errors.New("event notification exceeds limit")
	}
	controller := http.NewResponseController(w)
	if err := controller.SetWriteDeadline(time.Now().Add(3 * time.Second)); err != nil && !errors.Is(err, http.ErrNotSupported) {
		return err
	}
	// Bound the write, not the idle stream: HTTP/2 otherwise resets an idle
	// response when this timer expires before the next keepalive.
	defer controller.SetWriteDeadline(time.Time{})
	if _, err := fmt.Fprintf(w, "event: %s\nid: %d\ndata: %s\n\n", event, revision, data); err != nil {
		return err
	}
	return controller.Flush()
}

func Ping(w http.ResponseWriter) error {
	controller := http.NewResponseController(w)
	if err := controller.SetWriteDeadline(time.Now().Add(3 * time.Second)); err != nil && !errors.Is(err, http.ErrNotSupported) {
		return err
	}
	defer controller.SetWriteDeadline(time.Time{})
	if _, err := fmt.Fprint(w, ": keepalive\n\n"); err != nil {
		return err
	}
	return controller.Flush()
}

// Waiter keeps transport heartbeats independent of authority and content reads.
// An access notification or deadline always returns control to the caller to
// revalidate the original request before sending another revision.
type Waiter struct {
	replaced, access <-chan struct{}
	keepalive        *time.Ticker
	check            *time.Timer
}

func NewWaiter(replaced, access <-chan struct{}, keepalive time.Duration) *Waiter {
	return &Waiter{replaced: replaced, access: access, keepalive: time.NewTicker(keepalive), check: time.NewTimer(keepalive)}
}

func (s *Waiter) Stop() {
	s.keepalive.Stop()
	s.check.Stop()
}

func (s *Waiter) Wait(ctx context.Context, w http.ResponseWriter, changed <-chan struct{}, recheckAfter time.Duration) bool {
	s.check.Reset(recheckAfter)
	for {
		select {
		case <-ctx.Done():
			return false
		case <-s.replaced:
			return false
		case <-s.access:
			return true
		case <-changed:
			return true
		case <-s.check.C:
			return true
		case <-s.keepalive.C:
			if Ping(w) != nil {
				return false
			}
		}
	}
}
