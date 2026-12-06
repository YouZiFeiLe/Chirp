package store

import (
	"context"
	"database/sql"
	"errors"
	"time"
)

// ClientDiagnostics describes an existing login. These timestamps and counts
// are display hints only. Reading them never renews a login, entry or lease.
type ClientDiagnostics struct {
	ServerTime          int64                 `json:"server_time"`
	CredentialExpiresAt int64                 `json:"credential_expires_at"`
	DeviceExpiresAt     int64                 `json:"device_expires_at"`
	Admission           *AdmissionDiagnostics `json:"admission"`
}

type AdmissionDiagnostics struct {
	RoomID           string `json:"room_id"`
	EntryID          string `json:"entry_id"`
	ExpiresAt        int64  `json:"admission_expires_at"`
	Uploads          int    `json:"uploads"`
	PausedUploads    int    `json:"paused_uploads"`
	PendingDownloads int    `json:"pending_downloads"`
	AttachmentStream string `json:"attachment_stream"`
}

func (s *Store) ClientDiagnostics(ctx context.Context, token string, m Member) (ClientDiagnostics, error) {
	device, err := s.LoginDevice(ctx, m.ID, m.LoginID)
	if err != nil {
		return ClientDiagnostics{}, err
	}
	var d ClientDiagnostics
	var a AdmissionDiagnostics
	// Match the bearer again after reading the device. Resuming the same login
	// replaces its bearer without changing the entry. Only count this entry's
	// own uploads and completed files still awaiting its receipt.
	err = s.db.QueryRowContext(ctx, `
		SELECT m.credential_expires_at, coalesce(a.room_id,''), coalesce(a.entry_id,''), coalesce(a.expires_at,0),
			count(*) FILTER (WHERE f.owner_identity=p.identity AND f.state IN ('reserved','uploading')),
			count(*) FILTER (WHERE f.owner_identity=p.identity AND f.state='paused'),
			count(*) FILTER (WHERE f.state='completed' AND p.state='pending' AND f.owner_identity<>p.identity)
		FROM members m
		LEFT JOIN room_admissions a ON a.member_id=m.id AND a.login_id=m.login_id AND a.expires_at>unixepoch()
			AND EXISTS(SELECT 1 FROM room_settings r WHERE r.room_id=a.room_id AND r.deleted=0)
		LEFT JOIN room_attachments f ON f.room_id=a.room_id AND f.expires_at>unixepoch()
			AND f.state IN ('reserved','uploading','paused','completed')
		LEFT JOIN attachment_recipients p ON p.attachment_id=f.id AND p.identity=a.member_id||'.'||a.login_id||'.'||a.entry_id
		WHERE m.id=? AND m.login_id=? AND m.enabled=1 AND m.credential_hash=? AND m.credential_expires_at>unixepoch()
		GROUP BY m.id`, m.ID, m.LoginID, tokenHash(token)).Scan(&d.CredentialExpiresAt,
		&a.RoomID, &a.EntryID, &a.ExpiresAt, &a.Uploads, &a.PausedUploads, &a.PendingDownloads)
	if errors.Is(err, sql.ErrNoRows) {
		return ClientDiagnostics{}, ErrNotFound
	}
	if err != nil {
		return ClientDiagnostics{}, err
	}
	d.ServerTime = time.Now().Unix()
	d.DeviceExpiresAt = device.Certificates[len(device.Certificates)-1].NotAfter
	if d.CredentialExpiresAt <= d.ServerTime || d.DeviceExpiresAt <= d.ServerTime {
		return ClientDiagnostics{}, ErrNotFound
	}
	if a.ExpiresAt > d.ServerTime {
		d.Admission = &a
	}
	return d, nil
}
