package main

import (
	"context"
	"errors"
	"net/http"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

// A cancelled upload can lose its local transfer and key before the server
// removes the staging directory. Retain only enough to match the original
// reservation until it disappears from this entry's catalog.
type sentFile struct {
	size       int64
	digest     string
	recipients int
}

// Omitted counts mean unknown, even if the remaining fields happen to sum to
// the audience size. Never convert an incomplete report into zero receipts.
type deliveryCounts struct {
	Pending  *int `json:"pending"`
	Received *int `json:"received"`
	Skipped  *int `json:"skipped"`
}

type deliveryReport struct {
	store.DeliverySummary
	State   string `json:"state"`
	Version uint64 `json:"version"`
	Expires int64  `json:"expires"`
	Copy    string `json:"copy,omitempty"`
}

func (f sentFile) report(r remoteFile, room, id string, detail bool) *deliveryReport {
	d := r.Delivery
	if d == nil || r.ID != id || r.Room != room || r.Size != f.size || r.Digest != f.digest || r.Protocol != 3 || r.Chunk != fileChunk || r.Revision == 0 || r.Expires <= 0 {
		return nil
	}
	for _, n := range []*int{d.Pending, d.Received, d.Skipped} {
		if n == nil || *n < 0 || *n > f.recipients {
			return nil
		}
	}
	counts := store.DeliverySummary{Pending: *d.Pending, Received: *d.Received, Skipped: *d.Skipped}
	if counts.Pending+counts.Received+counts.Skipped != f.recipients {
		return nil
	}
	switch r.State {
	case "reserved", "uploading", "paused", "completed":
		if r.ServerCopy != "" {
			return nil
		}
	case "delivered", "expired", "cancelled":
		if counts.Pending != 0 {
			return nil
		}
		if detail {
			switch r.ServerCopy {
			case "removed", "cleanup_pending", "unknown":
			default:
				return nil
			}
		} else if r.ServerCopy != "" {
			return nil
		}
	default:
		return nil
	}
	return &deliveryReport{counts, r.State, r.Revision, r.Expires, r.ServerCopy}
}

func (s *attachmentSession) rememberSent(t *transfer, r remoteFile) {
	s.mu.Lock()
	if !s.closed && s.files[r.ID] == t && t.source != "" && t.d.Info.Sender == s.entry {
		if s.sent == nil {
			s.sent = make(map[string]sentFile)
		}
		s.sent[r.ID] = sentFile{r.Size, r.Digest, len(t.recipients)}
	}
	s.mu.Unlock()
	s.wakeCatalog()
}

// Only the catalog worker emits these snapshots. Never infer a receipt from
// progress, completion or the presence of a local file.
func (s *attachmentSession) publishDeliveries(known map[string]sentFile, files []remoteFile) {
	if len(known) == 0 {
		return
	}
	reports := map[string]*deliveryReport{}
	for _, r := range files {
		if f, ok := known[r.ID]; ok {
			reports[r.ID] = f.report(r, s.room, r.ID, false)
		}
	}
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	for id, f := range known {
		if _, ok := reports[id]; !ok && s.sent[id] == f {
			delete(s.sent, id)
		}
	}
	s.mu.Unlock()
	s.report("deliveries", obj{"reports": reports})
}

func (s *attachmentSession) deliveryDetail(ctx context.Context, id string) (any, error) {
	unavailable := errors.New("ATTACHMENT_UNAVAILABLE")
	s.mu.Lock()
	sent, ok := s.sent[id]
	s.mu.Unlock()
	if !ok || !fileID.MatchString(id) {
		return nil, unavailable
	}
	work, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	var r remoteFile
	_, err := request(work, "attachmentStatus", "GET", s.base+"/"+id, nil, s.credential, http.Header{"X-Chirp-Entry": {admissionEntry(s.entry)}}, &r, 256<<10)
	if err != nil {
		var remote *apiError
		if errors.As(err, &remote) && (remote.status == 401 || remote.status == 403 || remote.status == 404 || remote.status == 410) {
			s.wakeCatalog()
			return nil, unavailable
		}
		return nil, err
	}
	report := sent.report(r, s.room, id, true)
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed || s.ctx.Err() != nil || s.sent[id] != sent || report == nil {
		return nil, unavailable
	}
	return obj{"id": id, "entry": s.entry, "revision": s.revision, "report": report}, nil
}
