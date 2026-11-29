package httpapi

import (
	"context"
	"errors"
	"log/slog"
	"mime"
	"net/http"
	"time"

	"github.com/livekit/protocol/auth"
	"github.com/livekit/protocol/webhook"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/room"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

// LiveKitWebhook is mounted on the internal service address. Acknowledging a
// join requires checking its current admission and completing any needed kick.
func LiveKitWebhook(db *store.Store, media sessionMedia, directory *room.Directory, key, secret string, logger *slog.Logger) http.HandlerFunc {
	provider := auth.NewSimpleKeyProvider(key, secret)
	return func(w http.ResponseWriter, r *http.Request) {
		kind, _, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
		if err != nil || kind != webhook.ContentType {
			w.WriteHeader(http.StatusUnsupportedMediaType)
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
		event, err := webhook.ReceiveWebhookEvent(r, provider)
		if err != nil {
			var tooLarge *http.MaxBytesError
			if errors.As(err, &tooLarge) {
				w.WriteHeader(http.StatusRequestEntityTooLarge)
			} else {
				w.WriteHeader(http.StatusUnauthorized)
			}
			return
		}
		switch event.Event {
		case webhook.EventRoomStarted, webhook.EventRoomFinished, webhook.EventParticipantJoined, webhook.EventParticipantLeft:
		default:
			w.WriteHeader(http.StatusNoContent)
			return
		}
		id := event.GetRoom().GetName()
		participant := event.GetParticipant().GetIdentity()
		if id == "" || (event.Event == webhook.EventParticipantJoined && participant == "") {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
		defer cancel()
		known, err := db.KnownRoom(ctx, id)
		if err == nil && known {
			directory.Invalidate(id)
			db.Changes().StateChanged()
			if event.Event == webhook.EventParticipantJoined {
				err = enforceParticipant(ctx, db, media, id, participant, logger)
			}
		}
		if err != nil {
			logger.WarnContext(ctx, "Media webhook reconciliation failed", "event", "sessions.webhook_failed", "room_id", id, "error", err)
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}
}
