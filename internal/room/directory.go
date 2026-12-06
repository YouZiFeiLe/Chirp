package room

import (
	"context"
	"fmt"
	"log/slog"
	"maps"
	"slices"
	"strings"
	"sync"
	"time"

	"golang.org/x/sync/errgroup"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/logging"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/telemetry"
)

type Overview struct {
	store.RoomConfig
	Participants    []Participant `json:"participants"`
	MediaStatus     string        `json:"media_status"`
	MaxParticipants int           `json:"max_participants"`
	KeyProtocol     string        `json:"key_protocol"`
}

type Directory struct {
	mu                  sync.Mutex
	fetched             time.Time
	loading             chan struct{}
	dirty               map[string]bool
	media               DirectoryBackend
	liveGroupIdentities func(string) []string
	cached              map[string][]Participant
	cacheKey            string
	health              logging.FailureTracker
	refreshLatency      telemetry.Latency
	refreshStats        RefreshStats
}

// A successful partial refresh says nothing about rooms it did not query.
// Count failed attempts once, even when several rooms were unavailable.
type RefreshStats struct {
	Failures          uint64 `json:"failures"`
	LastFailureAt     int64  `json:"last_failure_at"`
	LastFullSuccessAt int64  `json:"last_full_success_at"`
}

func (d *Directory) RefreshStats() RefreshStats {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.refreshStats
}

// RefreshLatency includes partial refreshes and failed media lookups. Reading
// the metric does not trigger directory work.
func (d *Directory) RefreshLatency() telemetry.LatencyStats { return d.refreshLatency.Stats() }

func NewDirectory(media DirectoryBackend, liveGroupIdentities func(string) []string, logger *slog.Logger) *Directory {
	return &Directory{media: media, liveGroupIdentities: liveGroupIdentities, health: logging.FailureTracker{Logger: logger, Event: "media.directory"}}
}

// Invalidate marks a room for an authoritative reread. Duplicate or out-of-order
// webhooks never install a roster. Readers already rebuilding retain a new hint.
func (d *Directory) Invalidate(id string) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if _, tracked := d.cached[id]; !tracked && d.loading == nil {
		return
	}
	if d.dirty == nil {
		d.dirty = make(map[string]bool)
	}
	d.dirty[id] = true
}

func (d *Directory) mediaSnapshot(ctx context.Context, configs []store.RoomConfig) map[string][]Participant {
	ids := make([]string, len(configs))
	for i, cfg := range configs {
		ids[i] = cfg.RoomID
	}
	key := strings.Join(ids, ",")
	for {
		d.mu.Lock()
		if done := d.loading; done != nil {
			d.mu.Unlock()
			select {
			case <-done:
				continue
			case <-ctx.Done():
				return nil
			}
		}
		full := d.cached == nil || d.cacheKey != key || time.Since(d.fetched) >= store.RecheckInterval
		if !full && len(d.dirty) == 0 {
			cached := d.cached
			d.mu.Unlock()
			return cached
		}
		previous, dirty := d.cached, d.dirty
		d.dirty = nil
		d.loading = make(chan struct{})
		d.mu.Unlock()

		snapshot, err := d.refresh(ctx, ids, full, previous, dirty)
		d.health.Observe(ctx, err)
		d.mu.Lock()
		if ctx.Err() == nil {
			d.cached, d.cacheKey = snapshot, key
			if err != nil {
				d.refreshStats.Failures++
				d.refreshStats.LastFailureAt = time.Now().Unix()
			}
			if full {
				d.fetched = time.Now()
				if err == nil {
					d.refreshStats.LastFullSuccessAt = d.fetched.Unix()
				}
			}
		} else {
			// A cancelled reader must not poison the shared cache or lose a hint.
			d.fetched = time.Time{}
		}
		close(d.loading)
		d.loading = nil
		d.mu.Unlock()
		return snapshot
	}
}

func (d *Directory) refresh(ctx context.Context, ids []string, full bool, previous map[string][]Participant, dirty map[string]bool) (map[string][]Participant, error) {
	defer d.refreshLatency.ObserveSince(time.Now())
	var snapshot map[string][]Participant
	var open map[string]bool
	if full {
		snapshot = make(map[string][]Participant, len(ids))
		names, err := d.media.ListRooms(ctx)
		if err != nil {
			for _, id := range ids {
				snapshot[id] = nil
			}
			return snapshot, fmt.Errorf("list open media rooms: %w", err)
		}
		open = make(map[string]bool, len(names))
		for _, id := range names {
			open[id] = true
		}
	} else {
		snapshot = maps.Clone(previous)
	}
	var group errgroup.Group
	group.SetLimit(8)
	var mu sync.Mutex
	for _, id := range ids {
		if !full && !dirty[id] {
			continue
		}
		if full && !open[id] {
			mu.Lock()
			snapshot[id] = []Participant{}
			mu.Unlock()
			continue
		}
		group.Go(func() error {
			list, err := d.media.Participants(ctx, id)
			if err != nil {
				list = nil
			} else if list == nil {
				list = []Participant{}
			}
			mu.Lock()
			snapshot[id] = list
			mu.Unlock()
			return err
		})
	}
	return snapshot, group.Wait()
}

// Only metadata is exposed. Reading this directory neither admits a participant
// nor touches crypto membership, heartbeats, leases, or key material.
func (d *Directory) Rooms(ctx context.Context, db *store.Store, protocol string) ([]Overview, error) {
	configs, err := db.Rooms(ctx)
	if err != nil {
		return nil, err
	}
	media := d.mediaSnapshot(ctx, configs)
	current, err := db.ActiveRoomMembers(ctx)
	if err != nil {
		return nil, err
	}
	allowed := make(map[string]store.RoomMember, len(current))
	for _, m := range current {
		allowed[m.Identity] = m
	}
	result := make([]Overview, 0, len(configs))
	for _, cfg := range configs {
		r := Overview{RoomConfig: cfg, MaxParticipants: 0, KeyProtocol: protocol, MediaStatus: "available"}
		list := media[cfg.RoomID]
		if list == nil {
			r.MediaStatus = "unavailable"
		} else {
			// Devices exchange verification messages before connecting to the SFU.
			present := make(map[string]struct{}, len(list))
			for _, p := range list {
				present[p.ID] = struct{}{}
			}
			if d.liveGroupIdentities != nil {
				for _, id := range d.liveGroupIdentities(cfg.RoomID) {
					present[id] = struct{}{}
				}
			}
			r.Participants = make([]Participant, 0, len(present))
			for id := range present {
				if m, ok := allowed[id]; ok && m.RoomID == cfg.RoomID {
					r.Participants = append(r.Participants, Participant{ID: id, DisplayName: m.DisplayName})
				}
			}
			slices.SortFunc(r.Participants, func(a, b Participant) int { return strings.Compare(a.ID, b.ID) })
		}
		result = append(result, r)
	}
	return result, nil
}
