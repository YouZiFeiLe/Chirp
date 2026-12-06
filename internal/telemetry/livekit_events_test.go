package telemetry

import (
	"encoding/json"
	"strings"
	"testing"
	"time"

	"github.com/livekit/protocol/livekit"
	"github.com/livekit/protocol/webhook"
)

func TestLiveKitRoomEvents(t *testing.T) {
	m := NewLiveKit("enabled")
	now := time.Now()
	send := func(id, kind, identity, session string, ago int64, reason livekit.DisconnectReason) {
		m.ObserveEvent(&livekit.WebhookEvent{Id: id, Event: kind, CreatedAt: now.Unix() - ago,
			Room:        &livekit.Room{Name: "private-room"},
			Participant: &livekit.ParticipantInfo{Identity: identity, Sid: session, DisconnectReason: reason}}, identity)
	}
	send("bad", "participant_left", "private-name", "a", 18, livekit.DisconnectReason_CONNECTION_TIMEOUT)
	send("bad", "participant_left", "private-name", "a", 18, livekit.DisconnectReason_CONNECTION_TIMEOUT)
	send("new", "participant_joined", "private-name", "b", 9, 0)
	send("normal", "participant_left", "normal", "c", 15, livekit.DisconnectReason_CLIENT_INITIATED)
	send("normal-join", "participant_joined", "normal", "d", 10, 0)
	send("removed", "participant_left", "kicked", "e", 14, livekit.DisconnectReason_PARTICIPANT_REMOVED)
	send("unknown", "participant_left", "unknown", "f", 10, 0)
	send("aborted", webhook.EventParticipantConnectionAborted, "failed", "g", 11, 0)
	send("late", "participant_left", "slow", "h", 90, livekit.DisconnectReason_MEDIA_FAILURE)
	send("late-join", "participant_joined", "slow", "i", 5, 0)
	send("same-join", "participant_joined", "same", "j", 5, 0)
	send("same-left", "participant_left", "same", "j", 5, livekit.DisconnectReason_SIGNAL_CLOSE)
	send("out-of-order-join", "participant_joined", "another", "l", 30, 0)
	send("out-of-order-left", "participant_left", "another", "k", 35, livekit.DisconnectReason_STATE_MISMATCH)
	v := m.Stats(time.Now())
	e := v.Short.Events
	if e == nil || e.Aborted != 1 || e.Abnormal != 4 || e.Unknown != 1 || e.Rejoined != 2 || e.LastGap != 9 || e.LastRejoin != now.Unix()-9 || e.Reasons["timeout"] != 1 || e.Reasons["media"] != 1 {
		t.Fatal(e)
	}
	if v.Short.Connections != nil || v.LastEvent == 0 {
		t.Fatal("event availability must be independent from metrics")
	}
	data, err := json.Marshal(v)
	if err != nil || strings.Contains(string(data), "private-") {
		t.Fatal("identifying data in report", err)
	}
	later := m.Stats(now.Add(6 * time.Minute))
	if later.Short.Events.Abnormal != 0 || later.Hour.Events.Abnormal != 4 {
		t.Fatal("event windows did not advance")
	}
}
