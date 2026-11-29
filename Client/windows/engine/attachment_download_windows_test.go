package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestAttachmentDownloadRebudgetsTheFailedRange(t *testing.T) {
	s := attachmentFixture(t)
	v := fixtureFile(s, 401, 1)
	v.credential = "fixture"
	ok(t, s.register(v))
	data := random(256<<10 + 19)
	var mu sync.Mutex
	var requests []string
	var controlAddr atomic.Value
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/control" {
			controlAddr.Store(r.RemoteAddr)
			w.WriteHeader(http.StatusNoContent)
			return
		}
		if r.RemoteAddr == controlAddr.Load() || r.URL.Path != "/"+v.d.Info.ID+"/chunks/1" ||
			r.Header.Get("Authorization") != "Bearer fixture" || r.Header.Get("X-Chirp-Entry") != "entry_a" {
			t.Error("unexpected download connection, path or credentials")
		}
		bounds := r.Header.Get("Range")
		mu.Lock()
		requests = append(requests, bounds)
		mu.Unlock()
		if bounds == "bytes=131072-262143" {
			s.media.mu.Lock()
			s.media.members = map[string]bool{"speaker": true}
			track := s.media.trackLocked("mic", "speaker")
			track.microphone, track.subscribed, track.jitter = true, true, metric(40)
			s.media.mu.Unlock()
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		w.Header().Set("Content-Type", "application/octet-stream")
		http.ServeContent(w, r, "chunk", time.Time{}, bytes.NewReader(data))
	}))
	defer server.Close()
	response, err := client.Get(server.URL + "/control")
	ok(t, err)
	ok(t, response.Body.Close())

	v.base = server.URL
	block := make([]byte, len(data))
	ok(t, v.chunk(v.ctx, 1, block))
	mu.Lock()
	defer mu.Unlock()
	want := []string{"bytes=0-131071", "bytes=131072-262143", "bytes=131072-196607", "bytes=196608-262143", "bytes=262144-262162"}
	if !slices.Equal(requests, want) || !bytes.Equal(block, data) {
		t.Fatalf("unexpected range sequence or block contents: %v", requests)
	}
}

func TestAttachmentDownloadRechecksMediaPermit(t *testing.T) {
	for _, size := range []int{16, fileChunk} {
		t.Run(fmt.Sprintf("%d_bytes", size), func(t *testing.T) {
			s := attachmentFixture(t)
			v := fixtureFile(s, 402, 1)
			ok(t, s.register(v))
			v.running = true
			paused := make(chan struct{}, 1)
			s.notify = func(name string, value any) {
				if name == "transfer" && value.(obj)["network"] == "paused" {
					paused <- struct{}{}
				}
			}
			var requests atomic.Int32
			data := make([]byte, size)
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				requests.Add(1)
				s.media.pause()
				w.Header().Set("Content-Type", "application/octet-stream")
				http.ServeContent(w, r, "chunk", time.Time{}, bytes.NewReader(data))
			}))
			defer server.Close()
			v.base = server.URL
			done := make(chan error, 1)
			go func() { done <- v.chunk(v.ctx, 0, make([]byte, size)) }()
			select {
			case <-paused:
			case err := <-done:
				t.Fatalf("download finished without a fresh media lease: %v", err)
			case <-time.After(2 * time.Second):
				t.Fatal("download did not enter the paused state")
			}
			s.revoke()
			select {
			case err := <-done:
				if !errors.Is(err, context.Canceled) || requests.Load() != 1 {
					t.Fatalf("revoked download made %d requests and returned %v", requests.Load(), err)
				}
			case <-time.After(time.Second):
				t.Fatal("revoked download kept waiting")
			}
		})
	}
}

func TestAttachmentDownloadRechecksPermitAfterPolicyNotification(t *testing.T) {
	s := attachmentFixture(t)
	v := fixtureFile(s, 404, 1)
	ok(t, s.register(v))
	v.running, v.networkPolicy = true, "paused"
	s.notify = func(name string, value any) {
		if name == "transfer" {
			if value.(obj)["network"] == "" {
				s.media.pause()
			} else {
				s.revoke()
			}
		}
	}
	var reads atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		reads.Add(1)
		w.WriteHeader(http.StatusForbidden)
	}))
	defer server.Close()
	v.base = server.URL
	ctx, cancel := context.WithTimeout(v.ctx, time.Second)
	defer cancel()
	if err := v.chunk(ctx, 0, make([]byte, 16)); !errors.Is(err, context.Canceled) || reads.Load() != 0 {
		t.Fatalf("request escaped a revoked permit: reads=%d error=%v", reads.Load(), err)
	}
}

func TestAttachmentDownloadResumesAtVerifiedBlock(t *testing.T) {
	s := attachmentFixture(t)
	plain := random(fileChunk + 160<<10 + 1)
	v := fixtureFile(s, 403, int64(len(plain)))
	var sealed bytes.Buffer
	ok(t, v.d.transform(t.Context(), bytes.NewReader(plain), &sealed, true, t.Context().Err))
	ciphertext := sealed.Bytes()
	v.d.Info.Digest = fmt.Sprintf("%x", sha256.Sum256(ciphertext))
	ok(t, s.register(v))
	remote := fixtureRemote(v, "completed", 1)
	blocks := [][]byte{ciphertext[:fileChunk], ciphertext[fileChunk:]}
	for _, b := range blocks {
		remote.Hashes = append(remote.Hashes, fmt.Sprintf("%x", sha256.Sum256(b)))
	}

	var firstBlockReads, tailStarts, receipts atomic.Int32
	var interrupted atomic.Bool
	inFlight := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/octet-stream")
		switch {
		case strings.HasSuffix(r.URL.Path, "/chunks/0"):
			firstBlockReads.Add(1)
			http.ServeContent(w, r, "chunk", time.Time{}, bytes.NewReader(blocks[0]))
		case strings.HasSuffix(r.URL.Path, "/chunks/1"):
			if r.Header.Get("Range") == "bytes=0-131071" {
				tailStarts.Add(1)
			} else if interrupted.CompareAndSwap(false, true) {
				close(inFlight)
				<-r.Context().Done()
				return
			}
			http.ServeContent(w, r, "chunk", time.Time{}, bytes.NewReader(blocks[1]))
		case strings.HasSuffix(r.URL.Path, "/received"):
			receipts.Add(1)
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(fixtureRemote(v, "delivered", 2))
		default:
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(remote)
		}
	}))
	defer func() { s.cancel(); s.workers.Wait(); server.Close() }()
	v.base = server.URL
	a := args{ID: v.d.Info.ID, Entry: s.entry, Revision: s.revision}
	ok(t, s.start(v, "", false))
	select {
	case <-inFlight:
	case <-time.After(3 * time.Second):
		t.Fatal("download did not reach the second range of the short final block")
	}
	_, err := s.command(t.Context(), "pauseFile", a)
	ok(t, err)
	prefix, err := os.ReadFile(v.cache)
	ok(t, err)
	if !bytes.Equal(prefix, blocks[0]) || receipts.Load() != 0 {
		t.Fatal("paused transfer persisted a partial block or sent a receipt")
	}
	_, err = s.command(t.Context(), "resumeFile", a)
	ok(t, err)
	s.workers.Wait()
	if !v.cached || !v.acknowledged || v.lastError != "" {
		t.Fatalf("resumed transfer did not finish receipt: %s", v.lastError)
	}
	dest := filepath.Join(t.TempDir(), "export")
	ok(t, v.download(t.Context(), dest))
	exported, err := os.ReadFile(dest)
	ok(t, err)
	if firstBlockReads.Load() != 8 || tailStarts.Load() != 2 || receipts.Load() != 1 || !bytes.Equal(exported, plain) {
		t.Fatalf("resume produced incorrect content or requests: first block %d, tail starts %d, receipts %d", firstBlockReads.Load(), tailStarts.Load(), receipts.Load())
	}
}
