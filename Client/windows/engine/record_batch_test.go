//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"errors"
	"net"
	"slices"
	"sync"
	"testing"
	"testing/synctest"
	"time"

	"golang.org/x/net/http2"
)

func TestRecordFrameBoundaries(t *testing.T) {
	var b bytes.Buffer
	f := http2.NewFramer(&b, nil)
	check(t, f.WriteHeaders(http2.HeadersFrameParam{StreamID: 1, EndHeaders: true, BlockFragment: []byte{0x83}}))
	header := bytes.Clone(b.Bytes())
	b.Reset()
	check(t, f.WriteData(1, true, header))
	body := bytes.Clone(b.Bytes())
	c := frameWrites{}
	if c.requestHeader([]byte(http2.ClientPreface)) || !c.requestHeader(header) {
		t.Fatal("did not recognize a complete request header")
	}
	for _, p := range [][]byte{
		body, bytes.Join([][]byte{header, body}, nil), bytes.Join([][]byte{body, header}, nil),
		bytes.Join([][]byte{header, header}, nil), nil,
	} {
		if c.requestHeader(p) || !c.requestHeader(header) {
			t.Fatal("misidentified a complete write", p)
		}
	}
	for _, i := range []int{3, 4, 5, 8} {
		p := bytes.Clone(header)
		p[i] ^= 1
		if i == 5 {
			p[i] = 0x80 // reserved stream bit
		}
		if c.requestHeader(p) {
			t.Fatal("accepted non-request or final header", p)
		}
	}
	for _, length := range []int{1024, 1025} {
		b.Reset()
		check(t, f.WriteHeaders(http2.HeadersFrameParam{
			StreamID: 3, EndHeaders: true, BlockFragment: make([]byte, length-9),
		}))
		if c.requestHeader(b.Bytes()) != (length == 1024) {
			t.Fatal("wrong size limit", length)
		}
	}
	// After an incomplete write, even a DATA tail identical to a valid
	// header must be sent immediately, as must all subsequent records.
	for n := 1; n < len(body); n++ {
		x := c
		if x.requestHeader(body[:n]) || x.requestHeader(body[n:]) || x.requestHeader(header) {
			t.Fatal("guessed alignment after a split", n)
		}
	}
	unknown := frameWrites{}
	if unknown.requestHeader(header) || unknown.requestHeader([]byte(http2.ClientPreface)) || unknown.requestHeader(header) {
		t.Fatal("missing preface")
	}
}

type batchSocket struct {
	delay  time.Duration
	err    error
	writes []string
	closed bool
}

func (w *batchSocket) ReadMessage() (int, []byte, error) { return 0, nil, net.ErrClosed }
func (w *batchSocket) SetWriteDeadline(time.Time) error  { return nil }
func (w *batchSocket) Close() error                      { w.closed = true; return nil }
func (w *batchSocket) WriteMessage(_ int, b []byte) error {
	time.Sleep(w.delay)
	w.writes = append(w.writes, string(b))
	return w.err
}

func writeTestRecords(s *recordStream, data string, header bool) error {
	s.wire.Lock()
	defer s.wire.Unlock()
	return s.writeRecords([]byte(data), header)
}

func TestRecordHeaderBatch(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		w := &batchSocket{delay: 50 * time.Millisecond}
		s := &recordStream{ws: w}
		snapshot := func() []string {
			s.wire.Lock()
			defer s.wire.Unlock()
			return slices.Clone(w.writes)
		}
		check(t, writeTestRecords(s, "a", true))
		time.Sleep(1950 * time.Millisecond)
		check(t, writeTestRecords(s, "b", true)) // 2 s apart, no batching
		check(t, writeTestRecords(s, "c", true))
		w.delay = 0
		check(t, writeTestRecords(s, "h", true))
		if !slices.Equal(snapshot(), []string{"a", "b", "c"}) {
			t.Fatal("wrong onset", snapshot())
		}
		check(t, writeTestRecords(s, "data", false))
		check(t, writeTestRecords(s, "h2", true))
		// A TLS response or another stream may intervene before the body.
		check(t, writeTestRecords(s, "reply", false))
		check(t, writeTestRecords(s, "more", false))
		check(t, writeTestRecords(s, "alone", true))
		time.Sleep(time.Millisecond - 1)
		synctest.Wait()
		want := []string{"a", "b", "c", "hdata", "h2reply", "more"}
		if !slices.Equal(snapshot(), want) {
			t.Fatal("lost, delayed or reordered a record", snapshot())
		}
		time.Sleep(1)
		synctest.Wait()
		want = append(want, "alone")
		if !slices.Equal(snapshot(), want) {
			t.Fatal("timer did not flush exactly once", snapshot())
		}
		time.Sleep(2*time.Second - time.Millisecond)
		check(t, writeTestRecords(s, "clear", true))
		if !slices.Equal(snapshot(), append(want, "clear")) {
			t.Fatal("still batching after recovery")
		}
	})
}

func TestRecordHeaderClose(t *testing.T) {
	t.Run("blocked timer write", func(t *testing.T) {
		synctest.Test(t, func(t *testing.T) {
			w := &blockedHeaderSocket{started: make(chan struct{}), closed: make(chan struct{})}
			s := &recordStream{ws: w}
			s.batch.until = time.Now().Add(time.Second)
			check(t, writeTestRecords(s, "head", true))
			<-w.started
			// Close must interrupt pending I/O before waiting for wire.
			check(t, s.Close())
			synctest.Wait()
			if writeTestRecords(s, "body", false) != net.ErrClosed {
				t.Fatal("failed to stop the original writer")
			}
		})
	})
	for _, mode := range []string{"timer", "following", "close"} {
		t.Run(mode, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				w := &batchSocket{err: errors.New("test write error")}
				s := &recordStream{ws: w}
				s.batch.until = time.Now().Add(time.Second)
				check(t, writeTestRecords(s, "head", true))
				want := w.err
				count := 1
				switch mode {
				case "following":
					if writeTestRecords(s, "tail", false) != want {
						t.Fatal("lost synchronous error")
					}
				case "close":
					check(t, s.Close())
					want, count = net.ErrClosed, 0
				}
				time.Sleep(time.Second)
				synctest.Wait()
				if writeTestRecords(s, "late", false) != want || len(w.writes) != count ||
					s.batch.pending != nil || mode != "following" && !w.closed {
					t.Fatal("wrote after shutdown or lost an asynchronous error", w)
				}
			})
		})
	}
}

type blockedHeaderSocket struct {
	batchSocket
	started, closed chan struct{}
	once            sync.Once
}

func (w *blockedHeaderSocket) WriteMessage(int, []byte) error {
	close(w.started)
	<-w.closed
	return net.ErrClosed
}

func (w *blockedHeaderSocket) Close() error {
	w.once.Do(func() { close(w.closed) })
	return nil
}
