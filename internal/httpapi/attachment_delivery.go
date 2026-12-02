package httpapi

import (
	"net/http"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httprequest"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httpresponse"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/logging"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

func (s *Server) receiveAttachment(w http.ResponseWriter, r *http.Request, m store.Member) {
	var body struct {
		Digest string `json:"ciphertext_sha256"`
	}
	if !httprequest.Object(http.MaxBytesReader(w, r.Body, 1024), &body) {
		s.attachmentError(w, r, store.ErrAttachmentInvalid)
		return
	}
	f := s.attachments
	if !f.mu.TryRLock() {
		s.attachmentBusy(w)
		return
	}
	defer f.mu.RUnlock()
	a, err := s.store.ReceiveAttachment(r.Context(), m, r.PathValue("room"), r.Header.Get("X-Chirp-Entry"), r.PathValue("attachment"), body.Digest)
	if err != nil {
		s.attachmentError(w, r, err)
		return
	}
	f.feed.notify(a.RoomID)
	logging.Request(r, s.logger).Info("Attachment receipt accepted", "event", "attachment.received", "room_id", a.RoomID, "attachment_id", a.ID, "state", a.State)
	if a.State == store.AttachmentDelivered {
		if err := f.root.RemoveAll(a.ID); err != nil {
			s.internalError(w, r, err)
			return
		}
	}
	httpresponse.JSON(w, 200, attachmentResponse{Attachment: a, Protocol: store.AttachmentProtocol, ChunkBytes: store.AttachmentChunkBytes})
}
