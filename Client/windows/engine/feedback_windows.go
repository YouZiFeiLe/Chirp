package main

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

var errMaintenance = errors.New("MAINTENANCE_ACTIVE")

// Reopening requires an explicit false. A partial directory must never look
// like the initial inactive window just because Go zero-initializes booleans.
type directoryWindow struct{ store.MaintenanceWindow }

func (w *directoryWindow) UnmarshalJSON(data []byte) error {
	var v struct {
		Revision *int64 `json:"revision"`
		Active   *bool  `json:"active"`
		Start    *int64 `json:"started_at"`
		Deadline *int64 `json:"deadline_at"`
	}
	if json.Unmarshal(data, &v) != nil || v.Revision == nil || v.Active == nil || v.Start == nil || v.Deadline == nil {
		return invalid
	}
	w.MaintenanceWindow = store.MaintenanceWindow{Revision: *v.Revision, Active: *v.Active, StartedAt: *v.Start, DeadlineAt: *v.Deadline}
	if w.Revision < 0 || (!w.Active && (w.StartedAt != 0 || w.DeadlineAt != 0)) {
		return invalid
	}
	// The operator may leave an overdue window open indefinitely.
	if w.Active && (w.Revision == 0 || w.StartedAt <= 0 || w.DeadlineAt <= w.StartedAt) {
		return invalid
	}
	return nil
}

func (e *engine) acceptWindow(w *directoryWindow, server string, now int64) bool {
	if w == nil || now <= 0 {
		return false
	}
	return server != e.directoryServer || w.Revision > e.maintenance.Revision || w.MaintenanceWindow == e.maintenance
}

// Diagnostic timestamps are display hints only. Never copy them into the
// session, the admission or the media lease. Keep the request off the room actor.
func personalDiagnostics(parent context.Context, conn *connection, login *session) (obj, error) {
	if login.Expires <= time.Now().Unix() {
		return nil, errSessionExpired
	}
	ctx, stop := context.WithTimeout(parent, 4*time.Second)
	defer stop()
	var wire struct {
		store.ClientDiagnostics
		Entry json.RawMessage `json:"admission"`
	}
	if _, err := request(ctx, "diagnostics", "GET", conn.api("v1/diagnostics"), nil, login.Credential, nil, &wire, 16<<10); err != nil {
		return nil, err
	}
	d := wire.ClientDiagnostics
	certs := login.Device.Certificates
	if len(certs) == 0 || d.ServerTime <= 0 || d.CredentialExpiresAt != login.Expires || d.DeviceExpiresAt != certs[len(certs)-1].NotAfter || min(d.CredentialExpiresAt, d.DeviceExpiresAt) <= d.ServerTime {
		return nil, invalid
	}
	if string(wire.Entry) != "null" {
		a := &store.AdmissionDiagnostics{Uploads: -1, PausedUploads: -1, PendingDownloads: -1}
		if json.Unmarshal(wire.Entry, a) != nil {
			return nil, invalid
		}
		if !store.ValidRoomID(a.RoomID) || !store.ValidEntryID(a.EntryID) || a.ExpiresAt <= d.ServerTime || a.ExpiresAt > d.CredentialExpiresAt || min(a.Uploads, a.PausedUploads, a.PendingDownloads) < 0 {
			return nil, invalid
		}
		switch a.AttachmentStream {
		case "connected", "grace", "disconnected", "unavailable", "unknown":
		default:
			a.AttachmentStream = "unknown"
		}
		d.Admission = a
	}
	return obj{"login": login.Identity, "sampledAt": ticks(), "report": d}, nil
}
