package group

import (
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json/v2"
	"errors"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httpresponse"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httpstream"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/logging"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func proofMessage(identity, roomID, endpoint, timestamp, nonce string, body []byte) []byte {
	digest := sha256.Sum256(body)
	return []byte("Chirp group request v5\n" + identity + "\nPOST\n/v1/group/rooms/" + roomID + "/" + endpoint + "\n" + timestamp + "\n" + nonce + "\n" + hex.EncodeToString(digest[:]))
}

func (s *Server) action(w http.ResponseWriter, r *http.Request) { s.request(w, r, false) }
func (s *Server) events(w http.ResponseWriter, r *http.Request) { s.request(w, r, true) }

func (s *Server) request(w http.ResponseWriter, r *http.Request, stream bool) {
	started := time.Now()
	m, ok := s.member(w, r)
	if !ok {
		return
	}
	hub, release := s.publicHub(w, r)
	if hub == nil {
		return
	}
	defer release()
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 256*1024))
	if err != nil {
		httpresponse.Error(w, 400, "BAD_REQUEST", "群组消息过大或无效")
		return
	}
	var request Request
	if err := json.Unmarshal(body, &request, json.RejectUnknownMembers(true)); err != nil ||
		request.RoomID != hub.roomID || !store.ValidEntryID(request.EntryID) {
		httpresponse.Error(w, 400, "BAD_REQUEST", "无效的房间或入房请求")
		return
	}
	endpoint := "action"
	if stream {
		endpoint = "events"
	}
	if stream != (request.Operation == "watch") {
		httpresponse.Error(w, 400, "BAD_REQUEST", "事件订阅操作无效")
		return
	}
	var reservedOp bool
	switch request.Operation {
	case "join", "leave", "heartbeat", "lease", "snapshot", "watch", "refresh", "package", "publish", "ack",
		"rotation_package", "rotation_publish", "rotation_ack", "rotation_activate":
	case "admit_prepare", "admit_status", "admit_cancel", "admit_abort", "admit_consent",
		"admit_package", "admit_publish", "admit_ack", "admit_commit":
		reservedOp = true
	default:
		httpresponse.Error(w, 400, "BAD_REQUEST", "不支持此群组操作")
		return
	}
	identity := store.AdmissionIdentity(m, request.EntryID)
	logging.Annotate(r.Context(), "group_operation", request.Operation)
	stamp, nonce := r.Header.Get("X-Chirp-Time"), r.Header.Get("X-Chirp-Nonce")
	timestamp, err := strconv.ParseInt(stamp, 10, 64)
	key, keyErr := base64.StdEncoding.Strict().DecodeString(r.Header.Get("X-Chirp-Key"))
	signature, sigErr := base64.StdEncoding.Strict().DecodeString(r.Header.Get("X-Chirp-Signature"))
	if err != nil || keyErr != nil || sigErr != nil || len(key) != ed25519.PublicKeySize || len(signature) != ed25519.SignatureSize || len(nonce) < 16 || len(nonce) > 64 || strings.ContainsAny(nonce, "\r\n") || time.Since(time.Unix(timestamp, 0)).Abs() > time.Minute || !ed25519.Verify(key, proofMessage(identity, hub.roomID, endpoint, stamp, nonce, body), signature) {
		httpresponse.Error(w, 403, "INVALID_PROOF", "客户端签名或请求时效无效")
		return
	}
	if (request.Operation == "join" || request.Operation == "admit_prepare") && (!request.SmoothJoin || !request.SmoothRotation) {
		httpresponse.Error(w, 400, "BAD_REQUEST", "入房必须支持平滑入房和平滑换钥")
		return
	}
	switch request.Operation {
	case "lease":
		defer s.leaseLatency.ObserveSince(started)
	case "admit_commit":
		defer s.commitLatency.ObserveSince(started)
	}
	if request.Operation == "admit_status" && request.Revision != 0 {
		hub.waitAdmission(r.Context(), identity, base64.StdEncoding.EncodeToString(key), request)
	}
	var allowed bool
	if request.Operation == "admit_prepare" {
		// Each poll must still own the original reservation. A live entry can
		// participate as a resident but cannot enqueue itself as an entrant.
		allowed, err = s.db.ReservationAllowed(r.Context(), hub.roomID, m, request.EntryID)
	} else {
		allowed, err = s.db.AdmissionAllowed(r.Context(), hub.roomID, identity)
		if err == nil && !allowed && reservedOp {
			allowed, err = s.db.ReservationAllowed(r.Context(), hub.roomID, m, request.EntryID)
		}
	}
	if err != nil {
		logging.Request(r, s.logger).Warn("Admission authority unavailable", "event", "group.admission_failed", "error", err)
		hub.reconcile(nil, false)
		// Only already-bound peers can observe paused state. Neither notifications
		// nor an authority outage renew persistent admission or grant a media lease.
		if request.Operation == "snapshot" || request.Operation == "heartbeat" || request.Operation == "lease" {
			state, applyErr := hub.apply(m, key, identity+"|"+nonce, request)
			if applyErr == nil && state.Suspended && state.LeaseMS == 0 {
				reply(w, request, state)
				return
			}
		}
		httpresponse.Error(w, 503, "UNAVAILABLE", "无法验证入房授权")
		return
	}
	if !allowed {
		httpresponse.Error(w, 409, "ADMISSION_EXPIRED", "本次入房已失效，请重新加入")
		return
	}
	if !s.verifyIdentity(w, r, hub, m, base64.StdEncoding.EncodeToString(key), request) {
		return
	}
	var state Snapshot
	if reservedOp {
		state, err = hub.applyAdmission(m, key, identity+"|"+nonce, request, func(residents []string) error {
			return s.db.CommitReservation(r.Context(), hub.roomID, m, request.EntryID, residents)
		})
	} else {
		state, err = hub.apply(m, key, identity+"|"+nonce, request)
	}
	if err != nil {
		if errors.Is(err, store.ErrMaintenance) {
			httpresponse.Error(w, 503, "MAINTENANCE_ACTIVE", "服务维护中，暂不接受新的入房")
			return
		}
		if errors.Is(err, store.ErrAdmissionChanged) {
			httpresponse.Error(w, 409, "ADMISSION_EXPIRED", "本次入房已失效")
			return
		}
		if errors.Is(err, ErrBudget) {
			w.Header().Set("Retry-After", "1")
			httpresponse.Error(w, 429, "GROUP_BUDGET", "成员请求过于频繁")
			return
		}
		if errors.Is(err, errQueueFull) {
			w.Header().Set("Retry-After", "1")
			httpresponse.Error(w, 429, "JOIN_QUEUE_FULL", "入房等待人数已满，请稍后重试")
			return
		}
		code := "GROUP_CONFLICT"
		if errors.Is(err, ErrStale) {
			code = "GROUP_CHANGED"
		}
		if errors.Is(err, ErrReplay) {
			code = "REPLAYED_REQUEST"
		}
		if errors.Is(err, ErrBinding) {
			code = "IDENTITY_KEY_CHANGED"
		}
		httpresponse.Error(w, 409, code, "安全会话已变化，请同步或重新加入")
		return
	}
	if request.Operation == "join" || request.Operation == "heartbeat" {
		if err := s.db.TouchAdmission(r.Context(), hub.roomID, identity); err != nil {
			logging.Request(r, s.logger).Warn("Admission renewal failed", "event", "group.renewal_failed", "error", err)
			if errors.Is(err, store.ErrAdmissionChanged) {
				hub.remove(identity)
				httpresponse.Error(w, 409, "ADMISSION_EXPIRED", "本次入房已失效，请重新加入")
			} else if paused, ok := hub.suspendSnapshot(identity, request.Operation == "heartbeat"); ok {
				reply(w, request, paused)
			} else {
				httpresponse.Error(w, 503, "UNAVAILABLE", "无法续期入房授权")
			}
			return
		}
	}
	if stream {
		s.stream(w, r, hub, m, key, request)
		return
	}
	reply(w, request, state)
}

type pulse struct {
	RoomID           string           `json:"room_id"`
	Protocol         string           `json:"protocol"`
	ServerID         string           `json:"server_id"`
	SessionID        string           `json:"session_id"`
	Generation       uint64           `json:"generation"`
	Revision         uint64           `json:"revision"`
	Phase            string           `json:"phase"`
	Suspended        bool             `json:"suspended"`
	LeaseMS          int64            `json:"lease_ms"`
	KeyEpoch         uint64           `json:"key_epoch,omitempty"`
	RotationRevision uint64           `json:"rotation_revision,omitempty"`
	JoinSource       uint64           `json:"join_source,omitempty"`
	RoomInformation  *RoomInformation `json:"room_information,omitempty"`
}

func reply(w http.ResponseWriter, request Request, state Snapshot) {
	if request.Operation == "heartbeat" || request.Operation == "lease" {
		lease, epoch := int64(0), state.KeyEpoch
		if request.Operation == "lease" {
			// A sender may already have activated the next epoch while peers switch.
			lease, epoch = state.LeaseMS, request.KeyEpoch
		}
		httpresponse.JSON(w, 200, pulse{RoomID: state.RoomID, Protocol: Protocol, ServerID: state.ServerID, SessionID: state.SessionID,
			Generation: state.Generation, Revision: state.Revision, Phase: state.Phase, Suspended: state.Suspended,
			LeaseMS: lease, JoinSource: state.JoinSource, KeyEpoch: epoch, RotationRevision: state.RotationRevision, RoomInformation: state.RoomInformation})
		return
	}
	httpresponse.JSON(w, 200, state)
}

type roomEvent struct {
	RoomID           string `json:"room_id"`
	ServerID         string `json:"server_id"`
	Revision         uint64 `json:"revision"`
	RotationRevision uint64 `json:"rotation_revision,omitempty"`
	Generation       uint64 `json:"generation,omitempty"`
	JoinSource       uint64 `json:"join_source,omitempty"`
}

func (s *Server) stream(w http.ResponseWriter, r *http.Request, hub *roomHub, m store.Member, key ed25519.PublicKey, request Request) {
	identity := store.AdmissionIdentity(m, request.EntryID)
	stop, unregister := hub.registerStream(identity)
	defer unregister()
	httpstream.Start(w)
	access, unwatch := s.db.Changes().WatchAccess(m.ID, hub.roomID)
	defer unwatch()
	token := strings.Fields(r.Header.Get("Authorization"))[1]
	waiter := httpstream.NewWaiter(stop, access, 10*time.Second)
	defer waiter.Stop()
	var sent, sentRotation uint64
	publicKey := base64.StdEncoding.EncodeToString(key)
	for {
		deadline, err := s.db.StreamAdmission(r.Context(), token, m, hub.roomID, request.EntryID)
		if r.Context().Err() != nil {
			// A disconnected reader says nothing about the room's authority.
			return
		}
		if errors.Is(err, store.ErrAdmissionChanged) {
			// A bearer rotation can revoke this stream while the entry stays valid.
			_ = httpstream.Write(w, "revoked", sent, map[string]bool{"revoked": true})
			return
		}
		if err != nil {
			hub.reconcile(nil, false)
			deadline = time.Now().Add(store.RecheckInterval)
		}
		state, changed, ok := hub.watch(identity, publicKey, request.SessionID)
		if !ok {
			_ = httpstream.Write(w, "revoked", sent, map[string]bool{"revoked": true})
			return
		}
		if sent != state.Revision || sentRotation != state.RotationRevision {
			if err := httpstream.Write(w, "state", state.Revision, state); err != nil {
				return
			}
			sent = state.Revision
			sentRotation = state.RotationRevision
		}
		if !waiter.Wait(r.Context(), w, changed, min(store.RecheckInterval, time.Until(deadline))) {
			return
		}
	}
}
