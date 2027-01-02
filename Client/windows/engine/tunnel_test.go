//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	"golang.org/x/net/http2"
)

type countedSocket struct {
	net.Conn
	reads, largest int
}

func (s *countedSocket) Read(p []byte) (int, error) {
	s.reads++
	s.largest = max(s.largest, len(p))
	return s.Conn.Read(p)
}

func TestTunnelReadAhead(t *testing.T) {
	if tunnelDial(nil) != nil {
		t.Fatal("changed the default dialer")
	}
	fail := tunnelDial(func(context.Context, string, string) (net.Conn, error) { return nil, offline })
	if conn, err := fail(t.Context(), "tcp", "test"); conn != nil || err != offline {
		t.Fatal("lost dial failure", err)
	}
	synctest.Test(t, func(t *testing.T) {
		a, b := net.Pipe()
		defer b.Close()
		raw := &countedSocket{Conn: a}
		ctx := t.Context()
		dial := tunnelDial(func(got context.Context, network, address string) (net.Conn, error) {
			if got != ctx || network != "tcp" || address != "proxy.test:443" {
				t.Fatal("changed dial arguments")
			}
			return raw, nil
		})
		c, err := dial(ctx, "tcp", "proxy.test:443")
		check(t, err)
		defer c.Close()
		// A directory response nearly fills the TLS reader. The following
		// bytes must be available to the next read without another syscall.
		payload := append(bytes.Repeat([]byte{1}, 18243), bytes.Repeat([]byte{2}, 594)...)
		done := make(chan error, 1)
		go func() { _, e := b.Write(payload); done <- e }()
		got := make([]byte, len(payload))
		_, err = io.ReadFull(c, got[:18432])
		check(t, err)
		_, err = io.ReadFull(c, got[18432:])
		check(t, err)
		check(t, <-done)
		if raw.reads != 1 || raw.largest > 32<<10 || !bytes.Equal(got, payload) {
			t.Fatal("lost or split queued bytes", raw.reads, raw.largest)
		}
		// One byte must suffice even when the peer stays connected.
		go func() { _, e := b.Write([]byte{3}); done <- e }()
		if n, err := c.Read(got); n != 1 || got[0] != 3 || err != nil {
			t.Fatal("waited for a full buffer", n, err)
		}
		check(t, <-done)
		check(t, c.SetReadDeadline(time.Now().Add(time.Second)))
		if _, err := c.Read(got); err == nil {
			t.Fatal("read deadline ignored")
		}
		check(t, c.SetReadDeadline(time.Time{}))
		go func() { _, e := c.Read(got); done <- e }()
		synctest.Wait()
		sent := make(chan error, 1)
		go func() { _, e := c.Write([]byte{4}); sent <- e }()
		var one [1]byte
		if n, err := b.Read(one[:]); err != nil || n != 1 || one[0] != 4 {
			t.Fatal("read blocked independent write", n, err)
		}
		check(t, <-sent)
		check(t, c.Close())
		if err := <-done; err == nil {
			t.Fatal("close did not interrupt read")
		}
	})
	synctest.Test(t, func(t *testing.T) {
		a, b := net.Pipe()
		defer b.Close()
		dial := tunnelDial(func(context.Context, string, string) (net.Conn, error) { return a, nil })
		c, err := dial(t.Context(), "tcp", "test")
		check(t, err)
		go func() { _, _ = b.Write([]byte{1, 2}) }()
		var one [1]byte
		if n, err := c.Read(one[:]); err != nil || n != 1 || one[0] != 1 {
			t.Fatal("unexpected first byte", n, err)
		}
		check(t, c.Close())
		if n, err := c.Read(one[:]); n != 0 || err == nil {
			t.Fatal("delivered queued bytes after close", n, err)
		}
	})
}

func directoryHTTP2(t *testing.T, handler http.HandlerFunc) *http2.ClientConn {
	t.Helper()
	client, server := net.Pipe()
	done := make(chan struct{})
	go func() {
		defer close(done)
		(&http2.Server{}).ServeConn(server, &http2.ServeConnOpts{Handler: handler})
	}()
	h2, err := (&http2.Transport{DisableCompression: true}).NewClientConn(client)
	check(t, err)
	t.Cleanup(func() { h2.Close(); client.Close(); <-done })
	return h2
}

func TestRoomControlAdmission(t *testing.T) {
	if cap(ordinarySlots(32)) != 24 || cap(ordinarySlots(9)) != 1 || cap(ordinarySlots(0)) != 1 {
		t.Fatal("ordinary request limits")
	}
	started, release := make(chan struct{}), make(chan struct{})
	var uploads atomic.Int32
	conn := directoryHTTP2(t, func(w http.ResponseWriter, r *http.Request) {
		_, _ = io.Copy(io.Discard, r.Body)
		if r.URL.Path == "/files/ticket" {
			if uploads.Add(1) == 1 {
				close(started)
			}
			select {
			case <-r.Context().Done():
				return
			case <-release:
			}
		}
		w.Header().Set("Content-Type", cborType)
		_, _ = w.Write(pack(obj{}))
	})
	tr := tunnel{site: site{Origin: "https://fixture.invalid"}, h2: conn, ordinary: ordinarySlots(9)}
	ctx, stop := context.WithTimeout(t.Context(), 3*time.Second)
	defer stop()
	done := make(chan error, 1)
	go func() { done <- tr.post(ctx, "/files/ticket", nil, nil) }()
	select {
	case <-ctx.Done():
		t.Fatal("first request did not start")
	case <-started:
	}
	// Waiting for an ordinary spot is cancellable, including before the
	// first byte has left the process.
	aborted, cancel := context.WithCancel(ctx)
	cancel()
	if err := tr.post(aborted, "/files/ticket", nil, nil); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	for _, path := range []string{"/room/heartbeat", "/room/group/permit", "/room/group/accept", "/room/group/chat", "/room/leave", "/status"} {
		check(t, tr.post(ctx, path, nil, nil))
	}
	close(release)
	check(t, <-done)
	if uploads.Load() != 1 || len(tr.ordinary) != 0 {
		t.Fatal("leaked or reused a position")
	}
}

// Even a complete CBOR value cannot be acted on before END_STREAM. Closing
// the request must not cancel the parent, a sibling, or waive the final read.
func TestRoomControlResponse(t *testing.T) {
	for _, tc := range []struct {
		name string
		code int
		want error
	}{
		{"success", 200, nil}, {"trailing", 200, invalid}, {"reset", 200, offline},
		{"unfinished", 200, context.DeadlineExceeded}, {"denied", 403, denied},
		{"busy", 429, busy}, {"unfinished denial", 403, context.DeadlineExceeded},
	} {
		t.Run(tc.name, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				served := make(chan struct{})
				h2 := directoryHTTP2(t, func(w http.ResponseWriter, r *http.Request) {
					_, _ = io.Copy(io.Discard, r.Body)
					w.Header().Set("Content-Type", cborType)
					if r.URL.Path == "/room/heartbeat" {
						<-served
						time.Sleep(2 * time.Second)
						_, _ = w.Write(pack(obj{}))
						return
					}
					w.WriteHeader(tc.code)
					b := pack(obj{})
					if tc.code == 403 {
						b = pack("DENIED")
					} else if tc.code == 429 {
						b = pack("BUSY")
					}
					_, _ = w.Write(b)
					checkFlush := http.NewResponseController(w).Flush()
					close(served)
					if checkFlush != nil {
						t.Error(checkFlush)
					}
					time.Sleep(500 * time.Millisecond)
					switch tc.name {
					case "trailing":
						_, _ = w.Write([]byte{0})
					case "reset":
						panic(http.ErrAbortHandler)
					case "unfinished", "unfinished denial":
						<-r.Context().Done()
					}
				})
				tr := tunnel{site: site{Origin: "https://fixture.test"}, h2: h2}
				peer := make(chan error, 1)
				go func() { peer <- tr.post(t.Context(), "/room/heartbeat", nil, nil) }()
				start := time.Now()
				ctx, cancel := context.WithTimeout(t.Context(), time.Second)
				defer cancel()
				err := tr.post(ctx, "/room/group/permit", nil, nil)
				if time.Since(start) < 500*time.Millisecond {
					t.Fatal("used a value before EOF")
				}
				if tc.name == "reset" {
					if !transient(err) || status(err, 200) {
						t.Fatal("reset accepted as a final response", err)
					}
				} else if !errors.Is(err, tc.want) {
					t.Fatal("unexpected control result", err)
				}
				if tc.code >= 400 && (!status(err, tc.code) || roomNetworkError(err)) {
					t.Fatal("lost refusal on a partial response", err)
				}
				if tc.want != context.DeadlineExceeded && (ctx.Err() != nil || tc.code >= 400 && !status(err, tc.code)) {
					t.Fatal("lost caller or service status", ctx.Err(), err)
				}
				check(t, <-peer)
			})
		})
	}
}

func TestDirectoryTunnel(t *testing.T) {
	own, a, b, end := directorySample()
	seq := bytes.Join([][]byte{pack(a), pack(b), pack(end)}, nil)
	for _, tc := range []struct {
		name, mime string
		code       int
		body       []byte
		want       failure
	}{
		{"ok", seqType, 200, seq, ""},
		{"wrong type", cborType, 200, seq, directoryInvalid},
		{"truncated", seqType, 200, seq[:len(seq)-1], directoryInvalid},
		{"no EOF", seqType, 200, seq, offline},
		{"reset after end", seqType, 200, seq, offline},
		{"late byte", seqType, 200, seq, directoryInvalid},
		{"over budget", seqType, 200, nil, directoryLimit},
		{"limit", cborType, 413, pack("DIRECTORY_LIMIT"), directoryLimit},
		{"denied", cborType, 403, pack("DENIED"), denied},
	} {
		t.Run(tc.name, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				h2 := directoryHTTP2(t, func(w http.ResponseWriter, r *http.Request) {
					data, err := io.ReadAll(r.Body)
					if err != nil || r.Method != "POST" || r.URL.RequestURI() != "/status/targets" ||
						r.Header.Get("Content-Type") != cborType || !bytes.Equal(data, []byte{0xa0}) {
						t.Error("wrong directory request")
					}
					w.Header().Set("Content-Type", tc.mime)
					if tc.name == "over budget" {
						w.Header().Set("Content-Length", "8388609")
					}
					if tc.name == "no EOF" {
						time.Sleep(9 * time.Second)
					}
					w.WriteHeader(tc.code)
					_, _ = w.Write(tc.body)
					_ = http.NewResponseController(w).Flush()
					switch tc.name {
					case "no EOF":
						<-r.Context().Done()
					case "late byte":
						time.Sleep(time.Second)
						_, _ = w.Write([]byte{0})
					case "reset after end":
						panic(http.ErrAbortHandler)
					}
				})
				conn := tunnel{site: site{Origin: "https://fixture.test"}, h2: h2}
				start := time.Now()
				rows, err := conn.statusTargets(t.Context(), own)
				if tc.want == "" {
					check(t, err)
					if len(rows) != 1 || len(rows[0].Devices) != 33 {
						t.Fatal("incomplete directory")
					}
					return
				}
				if rows != nil || err == nil || errorCode(err) != string(tc.want) || transient(err) != (tc.want == offline) {
					t.Fatalf("unexpected directory result: %d rows, %v", len(rows), err)
				}
				if tc.name == "no EOF" && (time.Since(start) != 12*time.Second || !errors.Is(err, context.DeadlineExceeded)) {
					t.Fatalf("wrong timeout: %v after %v", err, time.Since(start))
				}
				if tc.code != 200 && !status(err, tc.code) {
					t.Fatal("lost HTTP error status")
				}
			})
		})
	}
}

// Substitute just the inner HTTP/2 peer. The real TLS gateway is covered
// by TestGatewayRegistration and must never need a compatibility switch.
func TestTunnelProfileReply(t *testing.T) {
	const mismatch = "PROFILE_MISMATCH"
	wire := []byte("\xa1\x67profile\x76chirp-room-security-v1")
	for _, tc := range []struct {
		name string
		code int
		mime string
		body []byte
		want string
	}{
		{"exact", 200, cborType, wire, ""},
		{"legacy pre-login", 403, cborType, pack("DENIED"), mismatch},
		{"no route", 404, "text/plain", nil, mismatch},
		{"no content", 204, cborType, nil, mismatch},
		{"redirect", 307, cborType, wire, mismatch},
		{"required", 409, cborType, pack("PROFILE_REQUIRED"), mismatch},
		{"mismatch", 409, cborType, pack(mismatch), mismatch},
		{"wrong type", 200, seqType, wire, mismatch},
		{"missing", 200, cborType, pack(obj{}), mismatch},
		{"wrong value", 200, cborType, pack(obj{"profile": "chirp-room-security-v2"}), mismatch},
		{"extra field", 200, cborType, pack(obj{"profile": "chirp-room-security-v1", "x": 1}), mismatch},
		{"noncanonical", 200, cborType, append([]byte{0xb8, 1}, wire[1:]...), mismatch},
		{"trailing", 200, cborType, append(bytes.Clone(wire), 0), mismatch},
		{"truncated", 200, cborType, wire[:len(wire)-1], mismatch},
		{"disconnected", 0, "", nil, "CONNECTION_LOST"},
		{"unavailable", 503, cborType, pack("BUSY"), "BUSY"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var calls atomic.Int32
			client, server := net.Pipe()
			handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				calls.Add(1)
				got, err := io.ReadAll(r.Body)
				if err != nil || r.Method != "POST" || r.URL.RequestURI() != "/session/profile" ||
					r.Header.Get("Content-Type") != cborType || !bytes.Equal(got, wire) {
					t.Error("unexpected first request")
				}
				if tc.code == 0 {
					server.Close()
					return
				}
				w.Header().Set("Content-Type", tc.mime)
				w.WriteHeader(tc.code)
				_, _ = w.Write(tc.body)
			})
			done := make(chan struct{})
			go func() {
				defer close(done)
				(&http2.Server{}).ServeConn(server, &http2.ServeConnOpts{Handler: handler})
			}()
			defer func() { client.Close(); <-done }()
			h2, err := (&http2.Transport{}).NewClientConn(client)
			check(t, err)
			defer h2.Close()
			ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
			defer cancel()
			conn := tunnel{site: site{Origin: "https://fixture.test"}, h2: h2}
			err = conn.checkProfile(ctx)
			if calls.Load() != 1 || (err == nil) != (tc.want == "") || err != nil && errorCode(err) != tc.want {
				t.Fatalf("profile requests=%d, error=%v, want %q", calls.Load(), err, tc.want)
			}
			if transient(err) != (tc.code == 0 || tc.code == 503) {
				t.Fatalf("wrong retry classification: %v", err)
			}
		})
	}
}
