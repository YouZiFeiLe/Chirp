//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"testing"
	"time"
)

type heldProjection struct{ started, release chan struct{} }

func (p heldProjection) MarshalJSON() ([]byte, error) {
	close(p.started)
	<-p.release
	return []byte("1"), nil
}

func TestControlProjectionDoesNotExcludeAudio(t *testing.T) {
	var dst bytes.Buffer
	w := writer{dst: &dst, stop: func() { t.Error("writer failed") }}
	p := heldProjection{make(chan struct{}), make(chan struct{})}
	done := make(chan struct{})
	go func() {
		defer close(done)
		w.event("room", p)
	}()
	<-p.started
	w.event("audio", obj{"deadline": ticks()})
	w.event("audio", obj{"deadline": ticks() + 160})
	close(p.release)
	<-done
	d := json.NewDecoder(&dst)
	for _, want := range []string{"audio", "room"} {
		var message obj
		if err := d.Decode(&message); err != nil || message["event"] != want {
			t.Fatal("unexpected delivery during control projection", message, err)
		}
	}
	if d.More() {
		t.Fatal("expired frame or duplicate message")
	}
}

func TestInterruptScope(t *testing.T) {
	for _, test := range []struct {
		op, active string
		same, want bool
	}{
		{"leave", "saveFile", true, true},
		{"leave", "saveFile", false, false},
		{"leave", "preview", true, true},
		{"leave", "preview", false, false},
		{"leave", "enter", true, false},
		{"stopReconnect", "resumeSaved", true, true},
		{"stopReconnect", "saveFile", true, false},
		{"cancelEnter", "preflight", true, true},
		{"cancelEnter", "preflight", false, false},
		{"cancelEnter", "enter", false, false},
		{"cancelEnter", "enter", true, true},
		{"cancelEnter", "saveFile", true, false},
		{"shutdown", "saveFile", false, true},
		{"lock", "logout", false, false},
		{"lock", "preview", false, true},
	} {
		c := command{Op: test.op, Args: arguments{Entry: "current", Attempt: "a"}}
		other := command{Op: test.active, Args: arguments{Entry: "previous", Attempt: "b"}}
		if test.same {
			other.Args.Entry = c.Args.Entry
			other.Args.Attempt = c.Args.Attempt
		}
		if c.interrupts(other) != test.want {
			t.Fatalf("unexpected %s scope for %s (same entry %t)", test.op, test.active, test.same)
		}
	}
}

func TestReconnectCadence(t *testing.T) {
	v := continuity{next: 1000}
	times := []int64{1000, 2000, 3000, 5000, 7000, 11000, 15000, 22500, 30000, 37500, 45000, 52500, 60000}
	for index, start := range times {
		if v.next != start || v.retry(start, start, failedDial{}) != (index+1 < len(times)) {
			t.Fatal("changed recovery horizon", index, v.next)
		}
	}
	for _, err := range []error{offline, context.DeadlineExceeded, &serviceError{status: 429, code: busy}} {
		v := continuity{}
		if !v.retry(0, 20, err) || v.next != 2020 || v.regular != 0 {
			t.Fatal("extra probe on an ambiguous or busy response")
		}
	}
	v = continuity{}
	if !v.retry(0, 501, failedDial{}) || v.next != 2501 || v.regular != 0 {
		t.Fatal("shortened backoff on a slow connection")
	}
	v = continuity{}
	v.retry(0, 0, failedDial{})
	if !v.retry(2001, 2002, failedDial{}) || v.next != 4002 {
		t.Fatal("late wake caused a catch-up burst")
	}
	v = continuity{}
	v.retry(0, 0, failedDial{})
	if !v.retry(1000, 1001, &serviceError{status: 429, code: busy}) || v.next != 5001 || v.regular != 0 {
		t.Fatal("extra probe bypassed service backoff")
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	err := &net.OpError{Net: "tcp", Op: "dial", Err: errors.New("private endpoint")}
	if !errors.Is(dialFailure(t.Context(), err), failedDial{}) || dialFailure(ctx, err) != offline ||
		dialFailure(t.Context(), &net.OpError{Net: "tcp", Op: "read", Err: io.EOF}) != offline ||
		dialFailure(t.Context(), errors.New("handshake")) != offline {
		t.Fatal("misclassified transport error")
	}
}

func TestReconnectAfterRouteFailure(t *testing.T) {
	f := gateway(t)
	a := activeApp(t, f, nil, "Coast")
	invoke(t, a, "enter", previewRoom(t, a, "friends", ""))
	x := &roomTest{admission: a.room.Load()}
	x.liveRound(t, 1)
	marker := bytes.Clone(a.l.marker)
	a.l.cancel(offline)
	a.loginEnded()
	if a.resume == nil || a.room.Load() != nil {
		t.Fatal("old admission not retired")
	}
	a.transport = func() *http.Transport {
		tr := f.transport()
		tr.DialContext = func(context.Context, string, string) (net.Conn, error) {
			return nil, &net.OpError{Net: "tcp", Op: "dial", Err: errors.New("private endpoint")}
		}
		return tr
	}
	err := a.reconnect(t.Context(), false)
	if !errors.Is(err, failedDial{}) || err.Error() != string(offline) || errorCode(err) != string(offline) ||
		a.resume == nil || a.resume.regular-a.resume.next != 1000 || a.l != nil || a.t != nil {
		t.Fatal("failed dial was not sanitized or rescheduled", err)
	}
	a.transport = f.transport
	check(t, a.reconnect(t.Context(), false))
	if a.resume != nil || !bytes.Equal(a.l.marker, marker) || a.room.Load() != nil {
		t.Fatal("expected same authenticated identity with no room")
	}
}

// With the control loop inside a stalled discovery, sign-out must never
// wait for the HTTP deadline. This uses no public server or external DNS.
func TestInterruptReconnect(t *testing.T) {
	for _, op := range []string{"lock", "stopReconnect", "shutdown"} {
		t.Run(op, func(t *testing.T) {
			f := gateway(t)
			a := activeApp(t, f, nil, "Carol")
			a.l.cancel(offline)
			a.loginEnded()
			if a.resume == nil {
				t.Fatal("no continuity")
			}
			if state := a.state(); state["reconnecting"] != true || state["accounts"] != nil || state["sites"] != nil {
				t.Fatal("unexpected sign-in choices during reconnect")
			}
			a.resume.next = 0
			dialed := make(chan struct{}, 1)
			release := make(chan struct{})
			defer close(release)
			a.transport = func() *http.Transport {
				tr := f.transport()
				tr.DialContext = func(ctx context.Context, network, addr string) (net.Conn, error) {
					select {
					case dialed <- struct{}{}:
					default:
					}
					select {
					case <-ctx.Done():
					case <-release:
					}
					return nil, offline
				}
				return tr
			}
			ctx, stop := context.WithTimeout(t.Context(), 7*time.Second)
			in, send := io.Pipe()
			recv, out := io.Pipe()
			w := &writer{dst: out, stop: stop}
			a.notify = w.event
			done := make(chan struct{})
			go func() { defer close(done); defer out.Close(); a.serve(ctx, in, w) }()
			defer func() { stop(); send.Close(); recv.Close(); <-done }()
			select {
			case <-dialed:
			case <-ctx.Done():
				t.Fatal("reconnect did not start")
			}
			var reply obj
			result := make(chan error, 1)
			go func() {
				if err := json.NewEncoder(send).Encode(obj{"op": op, "id": 7}); err != nil {
					result <- err
					return
				}
				result <- json.NewDecoder(recv).Decode(&reply)
			}()
			select {
			case e := <-result:
				check(t, e)
			case <-time.After(2 * time.Second):
				t.Fatal("control action waited for network")
			}
			if reply["id"] != float64(7) || reply["error"] != nil {
				t.Fatalf("stale reconnect won against %s", op)
			}
			if op != "shutdown" {
				state := reply["data"].(map[string]any)
				if state["me"] != nil || state["reconnecting"] != nil || state["expired"] != nil || op == "lock" && state["site"] != nil {
					t.Fatal("auth survived interruption")
				}
				if accounts, _ := state["accounts"].([]any); op == "stopReconnect" && len(accounts) != 1 {
					t.Fatal("missing account after cancelling reconnect")
				}
			}
		})
	}
}
