package httpapi

import (
	"context"
	"fmt"
	"log/slog"
	"time"

	"golang.org/x/sync/errgroup"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/logging"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/room"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

type sessionMedia interface {
	room.RoomLister
	Participants(context.Context, string) ([]room.Participant, error)
	RemoveParticipant(context.Context, string, string) error
}

// Check SQLite even for a signed webhook. Delayed events and cached JWTs can
// refer to an entry superseded by a room switch or a newer login.
func enforceParticipant(ctx context.Context, db *store.Store, media sessionMedia, roomID, identity string, logger *slog.Logger) error {
	allowed, err := db.AdmissionAllowed(ctx, roomID, identity)
	if err != nil {
		return fmt.Errorf("check admission in room %s: %w", roomID, err)
	}
	if allowed {
		return nil
	}
	if err := media.RemoveParticipant(ctx, roomID, identity); err != nil {
		return fmt.Errorf("remove revoked participant in room %s: %w", roomID, err)
	}
	logger.InfoContext(ctx, "Revoked media participant removed", "event", "sessions.participant_removed", "room_id", roomID, "participant_id", identity)
	return nil
}

func EnforceSessions(ctx context.Context, db *store.Store, media sessionMedia, loggers ...*slog.Logger) error {
	logger := slog.Default()
	if len(loggers) > 0 {
		logger = loggers[0]
	}
	listCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
	ids, err := media.ListRooms(listCtx)
	cancel()
	if err != nil {
		return fmt.Errorf("list open media rooms: %w", err)
	}
	var workers errgroup.Group
	workers.SetLimit(8)
	for _, roomID := range ids {
		workers.Go(func() error {
			check, cancel := context.WithTimeout(ctx, 5*time.Second)
			defer cancel()
			known, err := db.KnownRoom(check, roomID)
			if err != nil || !known {
				return err
			}
			participants, err := media.Participants(check, roomID)
			if err != nil {
				return fmt.Errorf("list media participants in room %s: %w", roomID, err)
			}
			var firstErr error
			for _, p := range participants {
				if err := enforceParticipant(check, db, media, roomID, p.ID, logger); err != nil && firstErr == nil {
					firstErr = err
				}
			}
			return firstErr
		})
	}
	return workers.Wait()
}

func MonitorSessions(ctx context.Context, db *store.Store, media sessionMedia, logger *slog.Logger) {
	health := logging.FailureTracker{Logger: logger.With("module", "sessions"), Event: "sessions.enforcement"}
	ticker := time.NewTicker(store.RecheckInterval)
	defer ticker.Stop()
	for ctx.Err() == nil {
		changed := db.Changes().Admissions()
		health.Observe(ctx, EnforceSessions(ctx, db, media, logger))
		select {
		case <-ctx.Done():
			return
		case <-changed:
		case <-ticker.C:
		}
	}
}
