package group

import (
	"context"
	"errors"
	"log/slog"
	"maps"
	"net/http"
	"sync"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httprequest"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httpresponse"
	v5 "gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/logging"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/telemetry"
)

// Store provides live admissions, device identities and atomic reservations.
type Store interface {
	reservationStore
	LoginDevice(context.Context, string, string) (v5.Device, error)
	Changes() *store.Changes
	StreamAdmission(context.Context, string, store.Member, string, string) (time.Time, error)
	MemberByCredential(context.Context, string) (store.Member, error)
	AdmissionAllowed(context.Context, string, string) (bool, error)
	ActiveAdmissions(context.Context) (map[string]string, error)
	TouchAdmission(context.Context, string, string) error
	Room(context.Context, string) (store.RoomConfig, error)
}

type Server struct {
	db                          Store
	hubs                        map[string]*roomHub
	logger                      *slog.Logger
	handler                     http.Handler
	mu                          sync.Mutex
	policy                      Policy
	origin                      string
	totals                      runtimeTotals
	leaseLatency, commitLatency telemetry.Latency
}

// New serves mutual-trust groups bound to the normalized public login origin.
func New(db Store, policy Policy, logger *slog.Logger, origin string) *Server {
	s := &Server{db: db, hubs: make(map[string]*roomHub), policy: policy, logger: logger, origin: origin}
	s.hubs[store.DefaultRoomID] = s.newHub(store.DefaultRoomID)
	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/group/rooms/{room}/config", s.config)
	mux.HandleFunc("POST /v1/group/rooms/{room}/action", s.action)
	mux.HandleFunc("POST /v1/group/rooms/{room}/events", s.events)
	s.handler = mux
	return s
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	if r.URL.RawQuery != "" {
		httpresponse.Error(w, 400, "BAD_REQUEST", "不接受查询参数")
		return
	}
	s.handler.ServeHTTP(w, r)
}

func (s *Server) member(w http.ResponseWriter, r *http.Request) (store.Member, bool) {
	token := httprequest.Bearer(r)
	if token == "" {
		httpresponse.Error(w, 401, "UNAUTHORIZED", "请重新使用 Passkey 登录")
		return store.Member{}, false
	}
	m, err := s.db.MemberByCredential(r.Context(), token)
	if errors.Is(err, store.ErrNotFound) {
		httpresponse.Error(w, 401, "UNAUTHORIZED", "登录已失效，请重新认证")
		return m, false
	}
	if err != nil {
		logging.Request(r, s.logger).Error("Group identity lookup failed", "event", "group.identity_failed", "error", err)
		httpresponse.Error(w, 503, "UNAVAILABLE", "无法验证成员身份")
		return m, false
	}
	if !m.Enabled {
		httpresponse.Error(w, 403, "MEMBER_DISABLED", "成员已停用")
		return m, false
	}
	logging.Annotate(r.Context(), "member_id", m.ID)
	return m, true
}

func (s *Server) config(w http.ResponseWriter, r *http.Request) {
	if _, ok := s.member(w, r); !ok {
		return
	}
	hub, release := s.publicHub(w, r)
	if hub == nil {
		return
	}
	defer release()
	if hub.identityPolicy.Validate() != nil {
		httpresponse.Error(w, 503, "UNAVAILABLE", "服务端房间身份配置无效")
		return
	}
	httpresponse.JSON(w, 200, struct {
		RoomID         string         `json:"room_id"`
		Protocol       string         `json:"protocol"`
		ServerID       string         `json:"server_id"`
		HeartbeatMS    int            `json:"heartbeat_ms"`
		MaxLeaseMS     int64          `json:"max_lease_ms"`
		LeaseRefreshMS int            `json:"lease_refresh_ms"`
		SmoothJoin     bool           `json:"smooth_join"`
		SmoothRotation bool           `json:"smooth_rotation"`
		IdentityPolicy *v5.RoomPolicy `json:"identity_policy"`
	}{
		RoomID: hub.roomID, Protocol: Protocol, ServerID: hub.serverID, IdentityPolicy: hub.identityPolicy,
		HeartbeatMS: 2000, MaxLeaseMS: hub.policy.Lease.Milliseconds(), LeaseRefreshMS: 1000,
		SmoothJoin: true, SmoothRotation: true,
	})
}

// Control is implemented in process. No administrative group routes are exposed.
type Control interface {
	Send(context.Context, string, string, string) error
}

func (s *Server) Send(ctx context.Context, operation, roomID, identity string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if operation != "end" && operation != "remove" {
		return errors.New("unknown group control operation")
	}
	if operation == "remove" && identity == "" {
		return errors.New("a participant identity is required")
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if operation == "end" {
		if hub := s.hubs[roomID]; hub != nil {
			hub.end()
		}
	} else if roomID != "" {
		if hub := s.hubs[roomID]; hub != nil {
			hub.remove(identity)
		}
	} else {
		for _, hub := range s.hubs {
			hub.removeLogin(identity)
		}
	}
	return nil
}

func (s *Server) Monitor(ctx context.Context) {
	health := logging.FailureTracker{Logger: s.logger, Event: "group.authority"}
	ticker := time.NewTicker(500 * time.Millisecond)
	defer ticker.Stop()
	cleanup := time.NewTicker(time.Minute)
	defer cleanup.Stop()
	changed := s.db.Changes().Admissions()
	for {
		select {
		case <-ctx.Done():
			return
		case now := <-cleanup.C:
			s.pruneIdleHubs(now)
			continue
		case <-ticker.C:
		case <-changed:
		}
		changed = s.db.Changes().Admissions()
		// Capture participants before reading authority. A join committed after
		// the batch read must not be removed using that older database snapshot.
		hubs := s.hubSnapshot()
		members := make(map[string][]string, len(hubs))
		for roomID, hub := range hubs {
			members[roomID] = hub.identities()
		}
		check, cancel := context.WithTimeout(ctx, 2*time.Second)
		admissions, err := s.db.ActiveAdmissions(check)
		cancel()
		health.Observe(ctx, err)
		for roomID, hub := range hubs {
			allowed := make(map[string]bool)
			if err == nil {
				for _, id := range members[roomID] {
					allowed[id] = admissions[id] == roomID
				}
			}
			hub.reconcile(allowed, err == nil)
			if err == nil {
				hub.checkReservation(ctx, s.db)
			}
		}
	}
}

func (s *Server) hubSnapshot() map[string]*roomHub {
	s.mu.Lock()
	defer s.mu.Unlock()
	return maps.Clone(s.hubs)
}

// LiveIdentities lists recent signaling participants without creating a hub,
// refreshing a heartbeat, or advancing the room's key schedule.
func (s *Server) LiveIdentities(roomID string) []string {
	s.mu.Lock()
	hub := s.hubs[roomID]
	s.mu.Unlock()
	if hub == nil {
		return nil
	}
	hub.mu.Lock()
	defer hub.mu.Unlock()
	now := hub.now()
	ids := make([]string, 0, len(hub.members))
	for id, member := range hub.members {
		if now.Sub(member.lastSeen) < hub.policy.HeartbeatTimeout {
			ids = append(ids, id)
		}
	}
	return ids
}

// Keep recently issued config IDs usable across the config-to-join gap.
// The default room is permanent, but its expired proofs can also be freed.
func (s *Server) pruneIdleHubs(now time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for id, hub := range s.hubs {
		if hub.requests != 0 {
			continue
		}
		hub.mu.Lock()
		if len(hub.members) == 0 && len(hub.streams) == 0 {
			hub.pruneNoncesLocked(now)
			if id != store.DefaultRoomID && hub.usedCount == 0 && now.Sub(hub.lastRequest) >= nonceLifetime {
				delete(s.hubs, id)
			}
		}
		hub.mu.Unlock()
	}
}

func (s *Server) publicHub(w http.ResponseWriter, r *http.Request) (*roomHub, func()) {
	id := r.PathValue("room")
	if _, err := s.db.Room(r.Context(), id); err != nil {
		if errors.Is(err, store.ErrNotFound) {
			httpresponse.Error(w, 404, "ROOM_NOT_FOUND", "房间不存在")
		} else {
			logging.Request(r, s.logger).Error("Group room lookup failed", "event", "group.room_lookup_failed", "error", err)
			httpresponse.Error(w, 503, "UNAVAILABLE", "无法验证房间")
		}
		return nil, nil
	}
	logging.Annotate(r.Context(), "room_id", id)
	s.mu.Lock()
	defer s.mu.Unlock()
	hub := s.hubs[id]
	if hub == nil {
		hub = s.newHub(id)
		s.hubs[id] = hub
	}
	hub.requests++
	return hub, func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		hub.requests--
		hub.lastRequest = time.Now()
	}
}

func (s *Server) newHub(id string) *roomHub {
	hub := newHub(id, s.policy, s.origin, s.logger)
	hub.totals = &s.totals
	hub.presenceChanged = s.db.Changes().StateChanged
	return hub
}
