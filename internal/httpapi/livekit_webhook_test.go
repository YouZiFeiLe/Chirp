package httpapi

import (
	"bytes"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"slices"
	"testing"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testclient"

	"github.com/livekit/protocol/auth"
	"github.com/livekit/protocol/webhook"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/room"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/testdb"
)

func TestLiveKitWebhookAuthenticatesBodyAndRechecksCurrentEntry(t *testing.T) {
	ctx := t.Context()
	db, err := store.Open(ctx, testdb.Path(t))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	m, _, err := testclient.AddMember(ctx, db, "Member")
	if err != nil {
		t.Fatal(err)
	}
	old, err := db.JoinRoom(ctx, m, store.DefaultRoomID, 1, 0)
	if err != nil {
		t.Fatal(err)
	}
	current, err := db.JoinRoom(ctx, m, store.DefaultRoomID, 2, 0)
	if err != nil {
		t.Fatal(err)
	}
	const key, secret = "webhook-test", "isolated-signing-credential-for-webhook-test"
	media := &sessionTestMedia{}
	handler := LiveKitWebhook(db, media, room.NewDirectory(media, nil, slog.Default()), key, secret, slog.Default())
	payload := func(kind, roomID, id string) []byte {
		t.Helper()
		body, err := json.Marshal(map[string]any{"event": kind, "room": map[string]string{"name": roomID}, "participant": map[string]string{"identity": id}})
		if err != nil {
			t.Fatal(err)
		}
		return body
	}
	sign := func(body []byte, signingKey, signingSecret string) string {
		t.Helper()
		sum := sha256.Sum256(body)
		token, err := auth.NewAccessToken(signingKey, signingSecret).SetValidFor(time.Minute).SetSha256(base64.StdEncoding.EncodeToString(sum[:])).ToJWT()
		if err != nil {
			t.Fatal(err)
		}
		return token
	}
	post := func(body []byte, token, contentType string, status int) {
		t.Helper()
		r := httptest.NewRequest(http.MethodPost, "/internal/livekit/webhook", bytes.NewReader(body))
		r.Header.Set("Content-Type", contentType)
		r.Header.Set("Authorization", token)
		w := httptest.NewRecorder()
		handler(w, r)
		if w.Code != status {
			t.Fatalf("HTTP %d, want %d", w.Code, status)
		}
	}
	stale := payload(webhook.EventParticipantJoined, old.RoomID, old.Identity())
	valid := payload(webhook.EventParticipantJoined, current.RoomID, current.Identity())
	watch := db.Changes().State()
	post(stale, "", webhook.ContentType, 401)
	post(stale, sign(stale, key, "another-test-secret"), webhook.ContentType, 401)
	post(stale, sign(stale, "unknown-key", secret), webhook.ContentType, 401)
	post(stale, sign(valid, key, secret), webhook.ContentType, 401)
	post(stale, sign(stale, key, secret), "application/json", 415)
	post(bytes.Repeat([]byte(" "), (1<<20)+1), "", webhook.ContentType, 413)
	foreign := payload(webhook.EventParticipantJoined, "another-application", old.Identity())
	post(foreign, sign(foreign, key, secret), webhook.ContentType, 204)
	select {
	case <-watch:
		t.Fatal("unverified or foreign webhook invalidated state")
	default:
	}
	post(valid, sign(valid, key, secret), webhook.ContentType, 204)
	select {
	case <-watch:
	default:
		t.Fatal("verified presence did not wake directory readers")
	}
	// Delayed and duplicate messages can only remove the superseded entry.
	for range 2 {
		post(stale, sign(stale, key, secret), webhook.ContentType, 204)
	}
	left := payload(webhook.EventParticipantLeft, current.RoomID, current.Identity())
	post(left, sign(left, key, secret), webhook.ContentType, 204)
	if !slices.Equal(media.removed, []string{old.RoomID + ":" + old.Identity(), old.RoomID + ":" + old.Identity()}) {
		t.Fatal("media removals did not match superseded entry", media.removed)
	}
	if ok, err := db.AdmissionAllowed(ctx, current.RoomID, current.Identity()); err != nil || !ok {
		t.Fatal("webhook changed SQLite authority", err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	post(valid, sign(valid, key, secret), webhook.ContentType, 503)
}
