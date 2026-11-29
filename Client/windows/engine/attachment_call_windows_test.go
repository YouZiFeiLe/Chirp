package main

import (
	"bytes"
	"context"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// The receiver's attachment GETs and group responses share a 320 KiB/s FIFO.
// Streaming endpoints and the sender use the normal local test service.
type attachmentTestDownlink struct {
	enabled               atomic.Bool
	bearer                atomic.Value
	mu                    sync.Mutex
	next, first, last     time.Time
	leases, failed, joins int
	slowest               time.Duration
}

func (link *attachmentTestDownlink) wrap(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		chunk := r.Method == http.MethodGet && strings.Contains(r.URL.Path, "/chunks/")
		action := r.Method == http.MethodPost && strings.HasSuffix(r.URL.Path, "/action")
		if !link.enabled.Load() || (!chunk && !action) {
			next.ServeHTTP(w, r)
			return
		}
		if chunk {
			link.bearer.Store(r.Header.Get("Authorization"))
		}
		if r.Header.Get("Authorization") != link.bearer.Load() {
			next.ServeHTTP(w, r)
			return
		}

		var command struct{ Operation string }
		if action {
			body, err := io.ReadAll(r.Body)
			r.Body.Close()
			if err != nil || json.Unmarshal(body, &command) != nil {
				http.Error(w, "invalid group request", http.StatusBadRequest)
				return
			}
			r.Body = io.NopCloser(bytes.NewReader(body))
		}
		start := time.Now()
		response := httptest.NewRecorder()
		next.ServeHTTP(response, r)
		link.mu.Lock()
		now := time.Now()
		if link.next.Before(now) {
			link.next = now
		}
		link.next = link.next.Add(time.Duration(response.Body.Len()) * time.Second / (320 << 10))
		due := link.next
		if chunk && link.first.IsZero() {
			link.first = start
		}
		link.mu.Unlock()

		var err error
		select {
		case <-time.After(time.Until(due)):
			for key, values := range response.Header() {
				w.Header()[key] = values
			}
			w.WriteHeader(response.Code)
			_, err = w.Write(response.Body.Bytes())
		case <-r.Context().Done():
			err = r.Context().Err()
		}
		link.mu.Lock()
		defer link.mu.Unlock()
		if chunk {
			link.last = time.Now()
		}
		switch command.Operation {
		case "lease":
			if err == nil && response.Code == http.StatusOK {
				link.leases++
				link.slowest = max(link.slowest, time.Since(start))
			} else {
				link.failed++
			}
		case "join":
			link.joins++
		}
	})
}

func withAttachmentTestVoice(t *testing.T, sender, receiver *startupClient, group string, wait func()) {
	t.Helper()
	packet, err := hex.DecodeString(testVoicedOpusFrame)
	ok(t, err)
	voice := command{Op: "voice", Args: args{Group: group, Packet: packet}}
	ctx, stop := context.WithCancel(t.Context())
	done := make(chan error, 1)
	// Only the audio pump writes commands while wait reads download events.
	go func() {
		tick := time.NewTicker(100 * time.Millisecond)
		defer tick.Stop()
		for {
			select {
			case <-ctx.Done():
				done <- nil
				return
			case <-tick.C:
				for _, client := range []*startupClient{sender, receiver} {
					if err := client.input.Encode(voice); err != nil {
						done <- err
						return
					}
				}
			}
		}
	}()
	defer func() { stop(); ok(t, <-done) }()
	wait()
}

func (link *attachmentTestDownlink) check(t *testing.T, sender, receiver *startupClient, group string) {
	t.Helper()
	link.mu.Lock()
	defer link.mu.Unlock()
	if link.leases < 3 || link.failed != 0 || link.joins != 0 {
		t.Fatalf("receiver renewals=%d failures=%d rejoins=%d", link.leases, link.failed, link.joins)
	}
	for _, client := range []*startupClient{sender, receiver} {
		audio, grants := 0, 0
		for _, frame := range client.read {
			if frame.at.Before(link.first) || frame.at.After(link.last) {
				continue
			}
			switch frame.Event {
			case "audio":
				if state := frame.state(); state.Group == group && hex.EncodeToString(state.Packet) == testVoicedOpusFrame {
					audio++
				}
			case "mediaLease":
				var lease struct {
					Group    string
					Deadline int64
				}
				ok(t, json.Unmarshal(frame.Data, &lease))
				if lease.Group != group || lease.Deadline == 0 {
					t.Fatal("media lease lost during download")
				}
				grants++
			}
		}
		if audio < 2 || grants < 2 {
			t.Fatalf("missing audio or media grants during download: audio=%d grants=%d", audio, grants)
		}
	}
	t.Logf("320 KiB/s Windows receive: %d successful renewals, slowest %s, %d failed, %d rejoins", link.leases, link.slowest.Round(time.Millisecond), link.failed, link.joins)
}
