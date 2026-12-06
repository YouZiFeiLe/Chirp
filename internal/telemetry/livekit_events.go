package telemetry

import (
	"crypto/sha256"
	"time"

	"github.com/livekit/protocol/livekit"
	"github.com/livekit/protocol/webhook"
)

// Webhook delivery can be retried or delayed. Use the receipt time for the
// dashboard window, and the signed event times to match a short rejoin.
// Neither an identity nor a room name is retained in the history or returned.
type mediaEvents struct {
	Aborted    int            `json:"aborted"`
	Abnormal   int            `json:"abnormal"`
	Unknown    int            `json:"unknown"`
	Reasons    map[string]int `json:"reasons,omitempty"`
	Rejoined   int            `json:"rejoined"`
	LastRejoin int64          `json:"last_rejoin_at,omitempty"`
	LastGap    int64          `json:"last_gap_seconds,omitempty"`
}

func (e *mediaEvents) merge(other mediaEvents) {
	e.Aborted += other.Aborted
	e.Abnormal += other.Abnormal
	e.Unknown += other.Unknown
	e.Rejoined += other.Rejoined
	if other.LastRejoin > e.LastRejoin {
		e.LastRejoin, e.LastGap = other.LastRejoin, other.LastGap
	}
	for key, count := range other.Reasons {
		if e.Reasons == nil {
			e.Reasons = make(map[string]int)
		}
		e.Reasons[key] += count
	}
}

func abnormalReason(reason livekit.DisconnectReason) string {
	switch reason {
	case livekit.DisconnectReason_CONNECTION_TIMEOUT:
		return "timeout"
	case livekit.DisconnectReason_MEDIA_FAILURE:
		return "media"
	case livekit.DisconnectReason_SIGNAL_CLOSE:
		return "signal"
	case livekit.DisconnectReason_STATE_MISMATCH:
		return "mismatch"
	case livekit.DisconnectReason_JOIN_FAILURE:
		return "join"
	case livekit.DisconnectReason_SERVER_SHUTDOWN:
		return "shutdown"
	}
	return ""
}

type recentEvent struct {
	joined  bool
	at      int64
	session [32]byte
}
type eventTracker struct {
	last, cleaned int64
	seen          map[[32]byte]int64
	recent        map[[32]byte]recentEvent
}

func (e *eventTracker) expire(now int64) {
	if now-e.cleaned < mediaStep {
		return
	}
	e.cleaned = now
	for id, at := range e.seen {
		if at <= now-3600 {
			delete(e.seen, id)
		}
	}
	for id, event := range e.recent {
		if event.at < now-120 {
			delete(e.recent, id)
		}
	}
}

// ObserveEvent accepts only authenticated events from managed rooms. An
// empty loginKey allows aggregate counts but disables rejoin matching.
func (m *LiveKit) ObserveEvent(event *livekit.WebhookEvent, loginKey string) {
	if m == nil || m.url == "" {
		return
	}
	switch event.GetEvent() {
	case webhook.EventParticipantJoined, webhook.EventParticipantLeft, webhook.EventParticipantConnectionAborted:
	default:
		return
	}
	if event.GetId() == "" || event.GetRoom().GetName() == "" {
		return
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	now := time.Now().Unix()
	e := &m.events
	e.expire(now)
	id := sha256.Sum256([]byte(event.Id))
	if _, seen := e.seen[id]; seen {
		return
	}
	// Bound both caches even if a node sends an unexpected event volume.
	if len(e.seen) >= 32768 {
		for old := range e.seen {
			delete(e.seen, old)
			break
		}
	}
	e.seen[id], e.last = now, now
	m.cached = nil
	counts := &m.slot(now / mediaStep).events
	switch event.Event {
	case webhook.EventParticipantConnectionAborted:
		counts.Aborted++
		return
	case webhook.EventParticipantLeft:
		reason := event.GetParticipant().GetDisconnectReason()
		if reason == livekit.DisconnectReason_UNKNOWN_REASON {
			counts.Unknown++
		}
		key := abnormalReason(reason)
		if key == "" {
			return
		}
		counts.Abnormal++
		if counts.Reasons == nil {
			counts.Reasons = make(map[string]int)
		}
		counts.Reasons[key]++
	}

	at := event.GetCreatedAt()
	if loginKey == "" || event.GetParticipant().GetSid() == "" || at < now-120 || at > now+60 {
		return
	}
	key := sha256.Sum256([]byte(event.Room.Name + "\x00" + loginKey))
	current := recentEvent{joined: event.Event == webhook.EventParticipantJoined, at: at,
		session: sha256.Sum256([]byte(event.GetParticipant().GetSid()))}
	previous, found := e.recent[key]
	if found && previous.joined != current.joined {
		leave, join := previous, current
		if previous.joined {
			leave, join = current, previous
		}
		// Webhook times have second precision. A join and disconnect of
		// the same participant in one second is not a second session.
		if gap := join.at - leave.at; gap >= 0 && gap <= 60 && join.session != leave.session {
			counts.Rejoined++
			if join.at >= counts.LastRejoin {
				counts.LastRejoin, counts.LastGap = join.at, gap
			}
			delete(e.recent, key)
			return
		}
	}
	if (!found || current.at >= previous.at) && len(e.recent) < 8192 {
		e.recent[key] = current
	}
}
