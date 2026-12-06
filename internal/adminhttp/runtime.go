package adminhttp

import (
	"context"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"runtime/metrics"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/authorization"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/browserauth"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/group"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httpapi"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httpresponse"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/room"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/telemetry"
)

type RuntimeSources struct {
	HTTP           *telemetry.HTTP
	LiveKit        *telemetry.LiveKit
	API            *httpapi.Server
	Authority      *authorization.Server
	AuthorityPath  string
	AttachmentPath string
}

type databaseFiles struct {
	Bytes *int64  `json:"bytes"`
	WAL   *int64  `json:"wal_bytes"`
	Free  *uint64 `json:"free_bytes"`
}

func size(path string, optional bool) *int64 {
	info, err := os.Stat(path)
	if optional && errors.Is(err, os.ErrNotExist) {
		return new(int64)
	}
	if err != nil || !info.Mode().IsRegular() {
		return nil
	}
	n := info.Size()
	return &n
}

func files(path string) databaseFiles {
	if path == "" {
		return databaseFiles{}
	}
	return databaseFiles{size(path, false), size(path+"-wal", true), freeSpace(filepath.Dir(path))}
}

type runtimeReport struct {
	LiveKit               *telemetry.LiveKitStats     `json:"livekit"`
	HTTP                  *telemetry.HTTPStats        `json:"http"`
	DirectoryLatency      telemetry.LatencyStats      `json:"directory_latency"`
	Directory             room.RefreshStats           `json:"directory"`
	ServerTime            int64                       `json:"server_time"`
	SampledAtMS           int64                       `json:"sampled_at_ms"`
	StartedAt             int64                       `json:"started_at"`
	Uptime                int64                       `json:"uptime_seconds"`
	CPU                   *int64                      `json:"cpu_ms"`
	Heap                  uint64                      `json:"heap_bytes"`
	GoMemory              uint64                      `json:"go_memory_bytes"`
	GCCycles              uint64                      `json:"gc_cycles"`
	Goroutines            int                         `json:"goroutines"`
	Database              databaseFiles               `json:"database"`
	AuthorizationDatabase databaseFiles               `json:"authorization_database"`
	AttachmentFree        *uint64                     `json:"attachment_free_bytes"`
	Store                 store.RuntimeStats          `json:"store"`
	Groups                *group.RuntimeStats         `json:"groups"`
	Transfers             *httpapi.RuntimeStats       `json:"transfers"`
	Authority             *authorization.RuntimeStats `json:"authority"`
	MediaParticipants     *int                        `json:"media_participants"`
	Drain                 string                      `json:"drain"`
}

// During maintenance query the SFU directly. The ordinary directory can be
// stale and intentionally hides disconnected/revoked identities. Only count
// managed rooms, including their tombstones. Never return partial totals.
func (s *Server) mediaCount(ctx context.Context) *int {
	rooms, err := s.media.ListRooms(ctx)
	if err != nil {
		return nil
	}
	n := 0
	for _, id := range rooms {
		known, err := s.store.KnownRoom(ctx, id)
		if err != nil {
			return nil
		}
		if !known {
			continue
		}
		members, err := s.media.Participants(ctx, id)
		if err != nil {
			return nil
		}
		n += len(members)
	}
	return &n
}

// Advisory only. A deployment must check the current window again. The
// deadline never ends sessions and unavailable components never imply idle.
func (v runtimeReport) drainStatus() string {
	s := v.Store
	if !s.Maintenance.Active {
		return "off"
	}
	if s.Admissions+s.Reservations+s.Uploads+s.Deliveries+s.UnfinishedOperations > 0 {
		return "draining"
	}
	if v.Groups == nil || v.Transfers == nil || v.Transfers.Limit == 0 || v.Authority == nil || v.MediaParticipants == nil {
		return "unknown"
	}
	g := v.Groups
	if g.Participants+g.Waiting+g.PendingJoins+v.Transfers.InFlight+v.Transfers.ActiveFiles+*v.MediaParticipants > 0 {
		return "draining"
	}
	return "ready"
}

func (s *Server) adminRuntime(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 4*time.Second)
	defer cancel()
	status, err := s.store.RuntimeStats(ctx)
	if err != nil {
		s.internalError(w, r, err)
		return
	}
	v := runtimeReport{Store: status, StartedAt: s.started.Unix(),
		Database: files(s.store.Path()), AuthorizationDatabase: files(s.runtime.AuthorityPath), AttachmentFree: freeSpace(s.runtime.AttachmentPath)}
	v.DirectoryLatency = s.directory.RefreshLatency()
	v.Directory = s.directory.RefreshStats()
	if g, ok := s.groupControl.(interface{ RuntimeStats() group.RuntimeStats }); ok {
		n := g.RuntimeStats()
		v.Groups = &n
	}
	if s.runtime.API != nil {
		n := s.runtime.API.RuntimeStats()
		v.Transfers = &n
	}
	if s.runtime.Authority != nil {
		brief, stop := context.WithTimeout(ctx, 500*time.Millisecond)
		stats, err := s.runtime.Authority.RuntimeStats(brief)
		stop()
		if err == nil {
			v.Authority = &stats
		}
	}
	if status.Maintenance.Active {
		v.MediaParticipants = s.mediaCount(ctx)
		// Do not show "ready" for a superseded window after slow media calls.
		current, err := s.store.RuntimeStats(r.Context())
		if err != nil {
			s.internalError(w, r, err)
			return
		}
		if current.Maintenance.Revision != status.Maintenance.Revision {
			httpresponse.Error(w, 409, "MAINTENANCE_CHANGED", "维护设置已变化，请刷新")
			return
		}
		v.Store = current
	}
	v.Drain = v.drainStatus()
	if s.runtime.HTTP != nil {
		stats := s.runtime.HTTP.Stats()
		v.HTTP = &stats
	}
	samples := []metrics.Sample{
		{Name: "/memory/classes/heap/objects:bytes"}, {Name: "/memory/classes/total:bytes"},
		{Name: "/memory/classes/heap/released:bytes"}, {Name: "/gc/cycles/total:gc-cycles"},
	}
	metrics.Read(samples)
	v.Heap = samples[0].Value.Uint64()
	v.GoMemory = samples[1].Value.Uint64() - samples[2].Value.Uint64()
	v.GCCycles = samples[3].Value.Uint64()
	v.Goroutines = runtime.NumGoroutine()
	v.CPU = processCPU()
	now := time.Now()
	v.LiveKit = s.runtime.LiveKit.Stats(now)
	v.ServerTime, v.SampledAtMS = now.Unix(), now.UnixMilli()
	v.Uptime = int64(now.Sub(s.started).Seconds())
	httpresponse.JSON(w, 200, v)
}

func (s *Server) adminMaintenance(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Revision *int64 `json:"revision"`
		Minutes  *int   `json:"minutes"`
	}
	if !readAdminJSON(w, r, &in) {
		return
	}
	if in.Revision == nil || in.Minutes == nil {
		httpresponse.Error(w, 400, "BAD_REQUEST", "请提供当前维护版本和分钟数")
		return
	}
	cookie, err := r.Cookie(browserauth.SessionCookie)
	if err != nil {
		s.loginRequired(w, r)
		return
	}
	window, err := s.store.SetMaintenance(r.Context(), cookie.Value, *in.Revision, *in.Minutes)
	switch {
	case errors.Is(err, store.ErrWindowChanged):
		httpresponse.Error(w, 409, "MAINTENANCE_CHANGED", "其他管理员已更新维护设置，请刷新")
	case errors.Is(err, store.ErrWindowInvalid):
		httpresponse.Error(w, 400, "BAD_REQUEST", "维护时长可选 1 至 1440 分钟，填 0 解除维护")
	case errors.Is(err, store.ErrAdminSession):
		s.loginRequired(w, r)
	case err != nil:
		s.internalError(w, r, err)
	default:
		s.audit(r, "admin.maintenance_changed", "revision", window.Revision, "active", window.Active, "deadline_at", window.DeadlineAt)
		httpresponse.JSON(w, 200, window)
	}
}
