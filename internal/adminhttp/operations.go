package adminhttp

import (
	"context"
	"errors"
	"log/slog"
	"net/http"
	"strings"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/browserauth"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/group"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httpresponse"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/logging"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/room"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func (s *Server) adminOperations(w http.ResponseWriter, r *http.Request) {
	ops, err := s.store.AdminOperations(r.Context())
	if err != nil {
		s.internalError(w, r, err)
		return
	}
	httpresponse.JSON(w, http.StatusOK, struct {
		Operations []store.AdminOperation `json:"operations"`
	}{ops})
}

func (s *Server) adminOperation(w http.ResponseWriter, r *http.Request) {
	op, err := s.store.AdminOperation(r.Context(), r.PathValue("operation"))
	if err != nil {
		s.operationError(w, r, err)
		return
	}
	httpresponse.JSON(w, http.StatusOK, op)
}

func (s *Server) retryOperation(w http.ResponseWriter, r *http.Request) {
	if !readAdminJSON(w, r, &struct{}{}) {
		return
	}
	cookie, err := r.Cookie(browserauth.SessionCookie)
	if err != nil {
		s.loginRequired(w, r)
		return
	}
	op, err := s.store.RetryAdminOperation(r.Context(), cookie.Value, r.PathValue("operation"))
	if err != nil {
		s.operationError(w, r, err)
		return
	}
	s.audit(r, "admin.cleanup_requeued", "operation_id", op.ID)
	httpresponse.JSON(w, http.StatusAccepted, op)
}

func (s *Server) operationError(w http.ResponseWriter, r *http.Request, err error) {
	switch {
	case errors.Is(err, store.ErrAdminSession):
		s.loginRequired(w, r)
	case errors.Is(err, store.ErrNotFound):
		httpresponse.Error(w, 404, "OPERATION_NOT_FOUND", "操作不存在或记录已过期")
	case errors.Is(err, store.ErrOperationNotRetryable):
		httpresponse.Error(w, 409, "OPERATION_NOT_RETRYABLE", "只有需要人工处理的操作才能重试")
	default:
		s.internalError(w, r, err)
	}
}

func (s *Server) adminRemoveParticipant(w http.ResponseWriter, r *http.Request) {
	roomID, identity := r.PathValue("room"), r.PathValue("id")
	if _, _, _, ok := store.SplitAdmissionIdentity(identity); !ok || !store.ValidRoomID(roomID) {
		httpresponse.Error(w, 400, "BAD_REQUEST", "无效的房间或入房身份")
		return
	}
	s.revokeAndTrack(w, r, store.RemoveParticipant, roomID, identity, "admin.admission_revoked")
}

func (s *Server) adminEndRoom(w http.ResponseWriter, r *http.Request) {
	if !readAdminJSON(w, r, &struct{}{}) {
		return
	}
	s.revokeAndTrack(w, r, store.EndRoomCall, r.PathValue("room"), "", "admin.room_ended")
}

func (s *Server) revokeAndTrack(w http.ResponseWriter, r *http.Request, kind, roomID, identity, event string) {
	cookie, err := r.Cookie(browserauth.SessionCookie)
	if err != nil {
		s.loginRequired(w, r)
		return
	}
	op, err := s.store.RevokeAndTrack(r.Context(), cookie.Value, kind, roomID, identity)
	switch {
	case errors.Is(err, store.ErrAdminSession):
		s.loginRequired(w, r)
	case errors.Is(err, store.ErrAdmissionChanged):
		httpresponse.Error(w, 409, "ADMIN_TARGET_CHANGED", "该登录或入房已变化，请刷新并查看原操作状态")
	case errors.Is(err, store.ErrNotFound):
		httpresponse.Error(w, 404, "ROOM_NOT_FOUND", "房间不存在")
	case err != nil:
		s.internalError(w, r, err)
	default:
		s.audit(r, event, "operation_id", op.ID, "room_id", op.RoomID, "target_member_id", op.MemberID, "target_count", op.TargetCount)
		w.Header().Set("Location", "/admin/api/operations/"+op.ID)
		httpresponse.JSON(w, http.StatusAccepted, op)
	}
}

// MonitorOperations is the sole cleanup consumer. Revocation wakes both the
// ordinary session monitors and this worker. The timer also picks up explicit
// retries, due backoff and changes made outside the process.
func MonitorOperations(ctx context.Context, db *store.Store, media room.AdminBackend, control group.Control, logger *slog.Logger) {
	logger = logger.With("module", "admin_cleanup")
	health := logging.FailureTracker{Logger: logger, Event: "admin.cleanup_worker"}
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	for ctx.Err() == nil {
		changed := db.Changes().Admissions()
		worked, err := runCleanup(ctx, db, media, control, logger)
		if ctx.Err() != nil {
			return
		}
		health.Observe(ctx, err)
		if worked && err == nil {
			continue
		}
		select {
		case <-ctx.Done():
			return
		case <-changed:
		case <-tick.C:
		}
	}
}

func runCleanup(ctx context.Context, db *store.Store, media room.AdminBackend, control group.Control, logger *slog.Logger) (bool, error) {
	op, targets, err := db.NextAdminCleanup(ctx)
	if errors.Is(err, store.ErrNotFound) {
		return false, nil
	}
	if err != nil {
		return false, err
	}

	work, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	// Finish local removals before a slow media service can consume the
	// attempt's deadline. Recheck both stages against the original grants.
	canRemove := func(identity string) bool {
		inactive, err := db.AdminTargetInactive(work, op, identity)
		return err == nil && inactive
	}
	for i := range targets {
		if work.Err() != nil {
			break
		}
		t := &targets[i]
		if !t.GroupDone && canRemove(t.Identity) {
			// Empty room selects an exact login across all hubs. A room end
			// only removes captured entries, including on the first attempt.
			t.GroupDone = control.Send(work, "remove", op.RoomID, t.Identity) == nil
		}
	}
	for i := range targets {
		if work.Err() != nil {
			break
		}
		t := &targets[i]
		if !t.MediaDone && canRemove(t.Identity) {
			if op.Kind == store.RevokeLogin {
				t.MediaDone = removeLoginMedia(work, db, media, t.Identity) == nil
			} else {
				t.MediaDone = media.RemoveParticipant(work, op.RoomID, t.Identity) == nil
			}
		}
	}
	if ctx.Err() != nil {
		return false, ctx.Err()
	}
	if err = db.FinishAdminCleanup(ctx, op, targets); err != nil {
		return false, err
	}
	// Never log the remote error text, which may include transport details.
	for _, t := range targets {
		if !t.GroupDone || !t.MediaDone {
			logger.WarnContext(ctx, "Administrator cleanup incomplete", "event", "admin.cleanup_incomplete", "operation_id", op.ID, "attempt", op.Attempts+1)
			return true, nil
		}
	}
	logger.InfoContext(ctx, "Administrator cleanup completed", "event", "admin.cleanup_completed", "operation_id", op.ID, "attempt", op.Attempts+1)
	return true, nil
}

// A revoked login can still have old entries in previous rooms. Only examine
// rooms belonging to this database, including tombstones. The independent
// session monitor continues to handle delayed SFU reconnects after completion.
func removeLoginMedia(ctx context.Context, db *store.Store, media room.AdminBackend, login string) error {
	ids, err := media.ListRooms(ctx)
	if err != nil {
		return err
	}
	var first error
	for _, roomID := range ids {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		known, err := db.KnownRoom(ctx, roomID)
		if err != nil || !known {
			if first == nil {
				first = err
			}
			continue
		}
		participants, err := media.Participants(ctx, roomID)
		if err != nil {
			if first == nil {
				first = err
			}
			continue
		}
		for _, p := range participants {
			if strings.HasPrefix(p.ID, login+".") {
				if err = media.RemoveParticipant(ctx, roomID, p.ID); err != nil && first == nil {
					first = err
				}
			}
		}
	}
	return first
}
