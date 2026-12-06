package httpapi

import (
	"errors"
	"net/http"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httprequest"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httpresponse"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func (s *Server) diagnostics(w http.ResponseWriter, r *http.Request, m store.Member) {
	if r.URL.RawQuery != "" {
		httpresponse.Error(w, http.StatusBadRequest, "BAD_REQUEST", "不接受查询参数")
		return
	}
	d, err := s.store.ClientDiagnostics(r.Context(), httprequest.Bearer(r), m)
	if errors.Is(err, store.ErrNotFound) {
		httpresponse.Error(w, http.StatusUnauthorized, "UNAUTHORIZED", "登录已失效，请重新认证")
		return
	}
	if err != nil {
		s.identityError(w, r, err)
		return
	}
	if a := d.Admission; a != nil {
		a.AttachmentStream = "unavailable"
		if s.attachments != nil {
			a.AttachmentStream = s.attachments.feed.connectionState(store.AdmissionIdentity(m, a.EntryID))
		}
	}
	httpresponse.JSON(w, http.StatusOK, d)
}

// Do not wait behind transfer reconciliation to present a stale status.
// Observing a disconnected stream never starts or extends its grace period.
func (f *attachmentFeed) connectionState(identity string) string {
	if !f.mu.TryLock() {
		return "unknown"
	}
	defer f.mu.Unlock()
	if f.streams[identity] != nil {
		return "connected"
	}
	if f.onlineLocked(identity) {
		return "grace"
	}
	return "disconnected"
}
