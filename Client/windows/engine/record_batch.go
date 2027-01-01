//go:build windows || (darwin && cgo && chirp_native)

package main

import (
	"bytes"
	"encoding/binary"
	"net"
	"time"

	"golang.org/x/net/http2"
)

type recordSocket interface {
	ReadMessage() (int, []byte, error)
	SetWriteDeadline(time.Time) error
	WriteMessage(int, []byte) error
	Close() error
}

// x/net normally flushes a POST's HEADERS separately from its DATA. Only
// recognize a single complete, non-final HEADERS frame on a client stream.
// Follow the local writer's boundaries from the preface, never guess from
// a body fragment. An unfamiliar or split write disables the optimization
// for this connection. No HPACK or body content is inspected or retained.
type frameWrites struct {
	started, split bool
}

func (c *frameWrites) requestHeader(p []byte) bool {
	if c.split || len(p) == 0 {
		return false
	}
	alone := c.started
	if !c.started {
		header, ok := bytes.CutPrefix(p, []byte(http2.ClientPreface))
		if !ok {
			c.split = true
			return false
		}
		c.started, p = true, header
	}
	for len(p) > 0 {
		const size = 9
		if len(p) < size {
			c.split = true
			return false
		}
		n := size + int(binary.BigEndian.Uint32(p)>>8)
		if n > len(p) {
			c.split = true
			return false
		}
		if alone && n == len(p) && n > size && n <= 1024 {
			return p[3] == byte(http2.FrameHeaders) && p[4] == byte(http2.FlagHeadersEndHeaders) &&
				p[5]&0x80 == 0 && p[8]&1 != 0
		}
		p, alone = p[n:], false
	}
	return false
}

type headerBatch struct {
	lastSlow, until time.Time
	pending         *headerRecords
}

type headerRecords struct {
	data  []byte
	timer *time.Timer
}

// These methods run with wire held. A slow downlink alone must not change
// writes. Require two actual socket stalls within two seconds. A one-off
// delay, a slow server or a slow permit validator isn't enough.
func (s *recordStream) transmit(data []byte) error {
	start := time.Now()
	s.writeErr = s.sendRecords(data)
	done := time.Now()
	if s.writeErr == nil && done.Sub(start) >= 50*time.Millisecond {
		if done.Sub(s.batch.lastSlow) < 2*time.Second {
			s.batch.until = done.Add(2 * time.Second)
		}
		s.batch.lastSlow = done
	}
	return s.writeErr
}

// At most one small, already encrypted header can wait for its following
// records. Never hold a request body. A TLS reply or any intervening write
// also flushes the header, in order. The timer covers flow control, request
// cancellation or any sender that doesn't immediately supply another frame.
func (s *recordStream) writeRecords(data []byte, header bool) error {
	if s.writeErr != nil {
		return s.writeErr
	}
	if h := s.batch.pending; h != nil {
		s.batch.pending = nil
		h.timer.Stop()
		data = append(h.data, data...)
	} else if header && len(data) <= 2048 && time.Now().Before(s.batch.until) {
		h := &headerRecords{data: data}
		s.batch.pending = h
		h.timer = time.AfterFunc(time.Millisecond, func() {
			s.wire.Lock()
			defer s.wire.Unlock()
			if s.batch.pending != h {
				return
			}
			s.batch.pending = nil
			if s.transmit(h.data) != nil {
				// There is no caller to return this asynchronous error to.
				s.ws.Close()
			}
		})
		return nil
	}
	return s.transmit(data)
}

func (s *recordStream) Close() error {
	// Interrupt a blocked writer before taking its mutex.
	err := s.ws.Close()
	s.wire.Lock()
	defer s.wire.Unlock()
	if h := s.batch.pending; h != nil {
		s.batch.pending = nil
		h.timer.Stop()
	}
	if s.writeErr == nil {
		s.writeErr = net.ErrClosed
	}
	return err
}
