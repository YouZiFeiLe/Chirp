//go:build windows && amd64 && integration

package main

import (
	"bytes"
	"context"
	"errors"
	"net"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/pion/webrtc/v4"
	"github.com/pion/webrtc/v4/pkg/media"
)

// Delay encrypted UDP packets on the same downstream FIFO as the control
// bytes and HTTP downloads. The test sender can continue at 20 ms/frame
// while the simulated router is full. Never queue real microphone data.
type queuedDatagram struct {
	at   time.Time
	data []byte
	addr net.Addr
}

type competingUDP struct {
	net.PacketConn
	down             *linkStall
	out              chan queuedDatagram
	mu               sync.Mutex
	packets, dropped int
	longest          time.Duration
}

func (u *competingUDP) WriteTo(p []byte, addr net.Addr) (int, error) {
	u.mu.Lock()
	defer u.mu.Unlock()
	var at time.Time
	if q := u.down.queue.Load(); q != nil {
		// Only drop RTP, leaving STUN, DTLS and RTCP intact. No payload
		// inspection or modification, and no shared statistics with TCP.
		if len(p) >= 12 && p[0]>>6 == 2 && (p[1] < 192 || p[1] > 223) {
			u.packets++
			if u.packets%10 == 0 {
				u.dropped++
				return len(p), nil
			}
		}
		at = q.reserve(len(p), false)
		u.longest = max(u.longest, time.Until(at))
	}
	select {
	case u.out <- queuedDatagram{at, bytes.Clone(p), addr}:
		return len(p), nil
	default:
		return 0, errors.New("simulated UDP queue overflow")
	}
}

func (u *competingUDP) deliver(ctx context.Context) error {
	for {
		select {
		case <-ctx.Done():
			return nil
		case d := <-u.out:
			if delta := time.Until(d.at); delta > 0 && waitFor(ctx, delta) != nil {
				return nil
			}
			if _, err := u.PacketConn.WriteTo(d.data, d.addr); err != nil {
				return err
			}
		}
	}
}

// Queue the encrypted stream independently of the application's Read size.
// A read of several TLS records can take many segments. Adjacent segments
// can already be waiting in the FIFO before the first is delivered.
type segmentReceiver struct {
	net.Conn
	input  net.Conn
	cancel context.CancelFunc
	wg     sync.WaitGroup
}

func (r *segmentReceiver) Read(p []byte) (int, error) { return r.input.Read(p) }
func (r *segmentReceiver) SetReadDeadline(d time.Time) error {
	return r.input.SetReadDeadline(d)
}
func (r *segmentReceiver) SetDeadline(d time.Time) error {
	if err := r.SetReadDeadline(d); err != nil {
		return err
	}
	return r.Conn.SetWriteDeadline(d)
}
func (r *segmentReceiver) Close() error {
	r.cancel()
	r.input.Close()
	err := r.Conn.Close()
	r.wg.Wait()
	return err
}

type segmentStats struct {
	count atomic.Int32
	burst atomic.Bool
}

func (s *segmentStats) receive(ctx context.Context, raw net.Conn, down *linkStall) net.Conn {
	ctx, cancel := context.WithCancel(ctx)
	input, output := net.Pipe()
	c := &segmentReceiver{Conn: raw, input: input, cancel: cancel}
	type segment struct {
		at   time.Time
		data []byte
	}
	queue := make(chan segment, 48)
	c.wg.Go(func() {
		defer close(queue)
		var buffer [1400]byte
		for {
			n, err := raw.Read(buffer[:])
			if n > 0 {
				block := segment{data: bytes.Clone(buffer[:n])}
				if q := down.queue.Load(); q != nil {
					block.at = q.reserve(n, true)
					s.count.Add(1)
					if len(queue) >= 2 {
						s.burst.Store(true)
					}
				}
				select {
				case queue <- block:
				case <-ctx.Done():
					return
				}
			}
			if err != nil {
				return
			}
		}
	})
	c.wg.Go(func() {
		defer output.Close()
		for block := range queue {
			if d := time.Until(block.at); d > 0 && waitFor(ctx, d) != nil {
				return
			}
			down.pause(ctx)
			if ctx.Err() != nil {
				return
			}
			if _, err := output.Write(block.data); err != nil {
				return
			}
		}
	})
	return c
}

// The Test-RoomMedia overlay also restricts the client SDK to loopback.
func testSharedMediaQueue(t *testing.T, long, segments bool) {
	g := gateway(t)
	var up, down linkStall
	var stats segmentStats
	g.wrap = func(c net.Conn) net.Conn {
		if segments {
			// The receiver already applies the entire downstream delay.
			return &stalledSocket{stats.receive(t.Context(), c, &down), t.Context(), &up, new(linkStall)}
		}
		return &stalledSocket{c, t.Context(), &up, &down}
	}
	conn, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	check(t, err)
	t.Cleanup(func() { _ = conn.Close() })
	u := &competingUDP{PacketConn: conn, down: &down, out: make(chan queuedDatagram, 128)}
	ctx, stop := context.WithCancel(t.Context())
	var workers sync.WaitGroup
	defer func() { stop(); workers.Wait() }()
	workers.Go(func() {
		if e := u.deliver(ctx); e != nil && ctx.Err() == nil {
			t.Error("UDP queue", e)
		}
	})
	r, m, other, group, audio := beginWebRTCAt(t, "", g, u, traceFailedPermits)
	if long {
		r.l.watch(func(string, any) {})
		other.l.watch(func(string, any) {})
	}
	m.revealLocal()
	var remote *webrtc.TrackLocalStaticSample
	select {
	case remote = <-m.track:
	case err := <-m.failure:
		t.Fatal(err)
	case <-time.After(10 * time.Second):
		t.Fatal("missing WebRTC subscription")
	}
	check(t, other.intent(group, "mute", false))
	var heard atomic.Int32
	var longestGap atomic.Int64
	var loss, slow atomic.Bool
	workers.Go(func() {
		ticker := time.NewTicker(20 * time.Millisecond)
		defer ticker.Stop()
		last := int64(0)
		for {
			select {
			case <-ctx.Done():
				return
			case err := <-m.failure:
				t.Error(err)
				return
			case <-audio:
				now := ticks()
				if last > 0 {
					longestGap.Store(max(longestGap.Load(), now-last))
				}
				last = now
				heard.Add(1)
			case <-ticker.C:
				other.sealVoice(group, []byte{0xf8, 0xff, 0xfe}, func(data []byte) {
					if e := remote.WriteSample(media.Sample{Data: data, Duration: 20 * time.Millisecond}); e != nil {
						t.Error(e)
					}
				})
				if m.attachmentRate() == congestedFileRate {
					loss.Store(true)
				}
				r.gate.Lock()
				if r.fileRate(continuousTime()) == congestedFileRate {
					slow.Store(true)
				}
				r.gate.Unlock()
			}
		}
	})
	x := &roomTest{admission: r}
	x.wait(t, func(obj) bool { return heard.Load() >= 30 })
	r.gate.Lock()
	before := r.grant
	r.gate.Unlock()
	first := heard.Load()
	required, received := 250, int32(180)
	if long {
		required, received = 1600, 1300
		a, b := r.l.auth.Load(), other.l.auth.Load()
		// Cross two ordinary directory polls. Add asymmetric interruptions
		// to TCP while the UDP leg shares the actual bottleneck queue.
		workers.Go(func() {
			for _, p := range []struct{ delta, up, down int64 }{
				{9100, 600, 0}, {4600, 0, 850}, {5100, 490, 720}, {10800, 0, 730},
			} {
				if waitFor(ctx, time.Duration(p.delta)*time.Millisecond) != nil {
					return
				}
				now := continuousTime()
				up.until.Store(int64(now + time.Duration(p.up)*time.Millisecond))
				down.until.Store(int64(now + time.Duration(p.down)*time.Millisecond))
			}
		})
		runDownloads(t, ctx, &down, 1152<<10, 16<<10, 250*time.Millisecond)
		if segments {
			t.Logf("shared queue charged %d TCP segments of at most 1400 bytes", stats.count.Load())
			if stats.count.Load() < 100 || !stats.burst.Load() {
				t.Fatal("missed segmented backlog")
			}
		}
		advanceA := r.l.auth.Load().until - a.until
		advanceB := other.l.auth.Load().until - b.until
		if advanceA <= 0 || advanceB <= 0 || r.ctx.Err() != nil || other.ctx.Err() != nil ||
			up.hits.Load() == 0 || down.hits.Load() == 0 {
			t.Fatalf("directory advances %d/%d ms, calls %v/%v, logins %v/%v, stalled writes/reads %d/%d, received %d",
				advanceA, advanceB, context.Cause(r.ctx), context.Cause(other.ctx), context.Cause(r.l.ctx),
				context.Cause(other.l.ctx), up.hits.Load(), down.hits.Load(), heard.Load()-first)
		}
		t.Logf("both directories renewed, %d stalled reads and %d stalled writes", down.hits.Load(), up.hits.Load())
	} else {
		competingDownloads(t, &down)
	}
	during := heard.Load() - first
	u.mu.Lock()
	packets, dropped, delay := u.packets, u.dropped, u.longest
	u.mu.Unlock()
	if packets < required || dropped != packets/10 || delay < 250*time.Millisecond || during < received || !loss.Load() || !slow.Load() {
		t.Fatal("missed shared congestion", packets, dropped, delay, during, loss.Load(), slow.Load())
	}
	x.wait(t, func(obj) bool {
		r.gate.Lock()
		defer r.gate.Unlock()
		return r.allowed() && r.live.name == group && r.grant > before && heard.Load() >= first+during+150 &&
			r.fileRate(continuousTime()) == fastFileRate && m.attachmentRate() == fastFileRate
	})
	t.Logf("shared downstream: %d RTP, %d dropped, %v max UDP queue, %d authenticated during downloads, longest delivery gap %d ms, both rates recovered", packets, dropped, delay, during, longestGap.Load())
}
