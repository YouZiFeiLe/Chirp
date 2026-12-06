package httpapi

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httprequest"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httpresponse"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/logging"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/store"
)

// The current deployment has exactly one API process. Bound parallel chunk IO,
// serialize writes to the same object, and exclude GC from in-flight IO. Never
// hold a SQLite write transaction across disk/network IO.
type AttachmentStorage struct {
	db                               *store.Store
	root                             *os.Root
	mu                               sync.Mutex
	inUse                            map[string]attachmentUse
	transfers                        chan struct{}
	feed                             *attachmentFeed
	uploaded, downloaded, busy, full atomic.Uint64
}

func NewAttachmentStorage(db *store.Store, directory string, protectedPaths ...string) (*AttachmentStorage, error) {
	if !filepath.IsAbs(directory) {
		return nil, errors.New("attachment storage must be an absolute directory")
	}
	if err := os.MkdirAll(directory, 0700); err != nil {
		return nil, err
	}
	info, err := os.Lstat(directory)
	if err != nil {
		return nil, err
	}
	if !info.IsDir() || info.Mode()&os.ModeSymlink != 0 {
		return nil, errors.New("attachment storage must be a private directory")
	}
	// GC owns this entire tree. Reject database overlap before changing any
	// transfer state or removing files, including aliases through parent links.
	resolved, err := filepath.EvalSymlinks(directory)
	if err != nil {
		return nil, err
	}
	for _, path := range append([]string{db.Path()}, protectedPaths...) {
		protected, err := filepath.EvalSymlinks(path)
		if err != nil {
			return nil, err
		}
		relative, err := filepath.Rel(resolved, protected)
		if err != nil {
			return nil, err
		}
		if relative != ".." && !strings.HasPrefix(relative, ".."+string(filepath.Separator)) {
			return nil, errors.New("attachment storage must not contain application databases or signing keys")
		}
	}
	if err = os.Chmod(directory, 0700); err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(directory)
	if err != nil {
		return nil, err
	}
	f := &AttachmentStorage{db: db, root: root, inUse: make(map[string]attachmentUse), transfers: make(chan struct{}, 16), feed: newAttachmentFeed()}
	if err = db.ResetAttachmentTransfers(context.Background()); err != nil {
		root.Close()
		return nil, err
	}
	if err = f.reap(context.Background(), slog.Default()); err != nil {
		root.Close()
		return nil, err
	}
	return f, nil
}

// Call after requests have drained and the attachment monitor has stopped.
func (f *AttachmentStorage) Close() error {
	return f.root.Close()
}
func (f *AttachmentStorage) Monitor(ctx context.Context, logger *slog.Logger) {
	cleanup := logging.FailureTracker{Logger: logger.With("module", "attachments"), Event: "attachments.cleanup"}
	reconcile := logging.FailureTracker{Logger: logger.With("module", "attachments"), Event: "attachments.reconcile"}
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	gc := time.NewTicker(time.Minute)
	defer gc.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case now := <-gc.C:
			f.feed.pruneRooms(now)
			cleanup.Observe(ctx, f.reap(ctx, logger))
		case <-ticker.C:
			checkCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
			reconcile.Observe(ctx, f.reconcile(checkCtx))
			cancel()
		}
	}
}
func (f *AttachmentStorage) reap(ctx context.Context, logger *slog.Logger) error {
	// Even if one transition fails, retry independent orphan removals.
	reconcileErr := f.reconcile(ctx)
	return errors.Join(reconcileErr, f.sweep(ctx, logger))
}

func (f *AttachmentStorage) sweep(ctx context.Context, logger *slog.Logger) error {
	removed, err := f.db.ReapAttachments(ctx)
	if err != nil {
		return err
	}
	f.feed.notifyRooms(removed)
	ids, err := f.db.AttachmentIDs(ctx)
	if err != nil {
		return err
	}
	directory, err := f.root.Open(".")
	if err != nil {
		return err
	}
	defer directory.Close()
	entries, err := directory.ReadDir(-1)
	if err != nil {
		return err
	}
	var failures []error
	candidates := 0
	for _, entry := range entries {
		if ids[entry.Name()] {
			continue
		}
		if err := ctx.Err(); err != nil {
			return errors.Join(append(failures, err)...)
		}
		candidates++
		if err := f.discard(ctx, entry.Name()); err != nil {
			failures = append(failures, err)
		}
	}
	if len(removed) > 0 || candidates > 0 {
		logger.Info("Attachment cache swept", "event", "attachment.reclaimed", "expired_attachments", len(removed), "cleanup_candidates", candidates)
	}
	return errors.Join(failures...)
}

func (s *Server) createAttachment(w http.ResponseWriter, r *http.Request, m store.Member) {
	var request struct {
		ID         string   `json:"id"`
		EntryID    string   `json:"entry_id"`
		Size       int64    `json:"ciphertext_size"`
		Digest     string   `json:"ciphertext_sha256"`
		Recipients []string `json:"recipients"`
	}
	if !httprequest.Object(http.MaxBytesReader(w, r.Body, 128*1024), &request) {
		s.attachmentError(w, r, store.ErrAttachmentInvalid)
		return
	}
	f := s.attachments
	if !store.ValidAttachmentID(request.ID) {
		s.attachmentError(w, r, store.ErrAttachmentInvalid)
		return
	}
	if r.Header.Get("X-Chirp-Entry") != request.EntryID {
		s.attachmentError(w, r, store.ErrAdmissionChanged)
		return
	}
	if !f.acquire(request.ID, createFile) {
		s.attachmentBusy(w)
		return
	}
	defer f.release(request.ID, createFile)
	f.feed.mu.Lock()
	online := make(map[string]bool, len(request.Recipients))
	for _, identity := range request.Recipients {
		online[identity] = f.feed.onlineLocked(identity)
	}
	a, err := s.store.CreateAttachment(r.Context(), m, r.PathValue("room"), request.EntryID, request.ID, request.Size, request.Digest, request.Recipients, online)
	f.feed.mu.Unlock()
	if err != nil {
		s.attachmentError(w, r, err)
		return
	}
	logging.Annotate(r.Context(), "room_id", a.RoomID, "attachment_id", a.ID)
	if !a.State.Terminal() {
		err = f.root.Mkdir(a.ID, 0700)
	}
	// The catalog reservation is already committed even if mkdir needs a retry.
	f.feed.notify(a.RoomID)
	if err != nil && !errors.Is(err, os.ErrExist) {
		s.internalError(w, r, fmt.Errorf("create attachment directory: %w", err))
		return
	}
	logging.Request(r, s.logger).Info("Attachment created", "event", "attachment.created", "bytes", a.Size, "recipients", len(request.Recipients))
	httpresponse.JSON(w, 201, attachmentResponse{Attachment: a.PublicState(time.Now()), Protocol: store.AttachmentProtocol, ChunkBytes: store.AttachmentChunkBytes})
}

func (s *Server) attachment(w http.ResponseWriter, r *http.Request, m store.Member) {
	token, roomID, entryID := httprequest.Bearer(r), r.PathValue("room"), r.Header.Get("X-Chirp-Entry")
	list, err := s.store.AttachmentCatalog(r.Context(), token, m, roomID, entryID, r.PathValue("attachment"))
	if err != nil {
		s.attachmentError(w, r, err)
		return
	}
	a := list[0]
	logging.Annotate(r.Context(), "room_id", a.RoomID, "attachment_id", a.ID)
	digests, err := s.store.AttachmentDigests(r.Context(), a.Attachment)
	if err != nil {
		s.attachmentError(w, r, err)
		return
	}
	reply := attachmentResponse{Attachment: a.Attachment, Protocol: store.AttachmentProtocol, ChunkBytes: store.AttachmentChunkBytes, Digests: digests, Delivery: a.Delivery}
	if a.Delivery != nil && a.State.Terminal() {
		reply.ServerCopy = s.attachments.terminalCopy(a.ID)
	}
	if err := s.store.CheckAttachmentReport(r.Context(), token, m, entryID, a.Attachment); err != nil {
		s.attachmentError(w, r, err)
		return
	}
	httpresponse.JSON(w, 200, reply)
}

// A terminal database state may precede deferred filesystem cleanup. Observe
// the staging directory while excluding recreation and never infer local copies.
func (f *AttachmentStorage) terminalCopy(id string) string {
	if !f.acquire(id, readFile) {
		return "unknown"
	}
	defer f.release(id, readFile)
	_, err := f.root.Stat(id)
	switch {
	case errors.Is(err, os.ErrNotExist):
		return "removed"
	case err == nil:
		return "cleanup_pending"
	default:
		return "unknown"
	}
}

func (s *Server) attachmentChunk(w http.ResponseWriter, r *http.Request, m store.Member) {
	index, err := strconv.ParseInt(r.PathValue("chunk"), 10, 64)
	if err != nil || index < 0 {
		s.attachmentError(w, r, store.ErrAttachmentInvalid)
		return
	}
	f := s.attachments
	// Independent recipients can download in parallel, with a fixed memory/IO
	// budget. A slow transfer must not monopolize the whole room's file service.
	select {
	case f.transfers <- struct{}{}:
		defer func() { <-f.transfers }()
	default:
		f.full.Add(1)
		s.attachmentBusy(w)
		return
	}
	id := r.PathValue("attachment")
	if !store.ValidAttachmentID(id) {
		s.attachmentError(w, r, store.ErrNotFound)
		return
	}
	access := readFile
	if r.Method == http.MethodPut {
		access = writeFile
	}
	held := f.acquire(id, access)
	if held {
		defer f.release(id, access)
	}
	a, err := s.store.Attachment(r.Context(), m, r.PathValue("room"), r.Header.Get("X-Chirp-Entry"), id)
	if err != nil {
		s.attachmentError(w, r, err)
		return
	}
	if a.State.Terminal() {
		s.attachmentTerminal(w, a.State)
		return
	}
	if access == writeFile && a.Owner != store.AdmissionIdentity(m, r.Header.Get("X-Chirp-Entry")) {
		s.attachmentError(w, r, store.ErrNotFound)
		return
	}
	if !held {
		s.attachmentBusy(w)
		return
	}
	logging.Annotate(r.Context(), "room_id", a.RoomID, "attachment_id", a.ID, "chunk", index)
	length := a.ChunkSize(index)
	if length == 0 {
		s.attachmentError(w, r, store.ErrAttachmentInvalid)
		return
	}
	name := fmt.Sprintf("%s/ciphertext", a.ID)
	if r.Method == http.MethodGet || r.Method == http.MethodHead {
		if !f.feed.online(store.AdmissionIdentity(m, r.Header.Get("X-Chirp-Entry"))) {
			s.attachmentError(w, r, store.ErrNotFound)
			return
		}
		if a.State != store.AttachmentCompleted {
			httpresponse.Error(w, 409, "ATTACHMENT_PENDING", "附件尚未上传完成")
			return
		}
		file, err := f.root.Open(name)
		if err != nil {
			logging.Request(r, s.logger).Warn("Attachment read failed", "event", "attachment.read_failed", "error", err)
			s.attachmentError(w, r, store.ErrNotFound)
			return
		}
		defer file.Close()
		info, err := file.Stat()
		if err != nil || info.Size() != a.Size {
			logging.Request(r, s.logger).Warn("Attachment file inconsistent", "event", "attachment.read_failed", "error", err, "expected_bytes", a.Size)
			s.attachmentError(w, r, store.ErrNotFound)
			return
		}
		rangeHeader := r.Header.Get("Range")
		if r.Header.Get("If-Range") != "" {
			rangeHeader = "" // A matching validator is required to serve a conditional range.
		}
		first, last, status := attachmentChunkRange(rangeHeader, length)
		var contentRange string
		switch status {
		case http.StatusRequestedRangeNotSatisfiable:
			w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", length))
			httpresponse.Error(w, status, "ATTACHMENT_INVALID", "附件块范围无效")
			return
		case http.StatusPartialContent:
			contentRange = fmt.Sprintf("bytes %d-%d/%d", first, last, length)
		}
		reader := io.NewSectionReader(file, index*store.AttachmentChunkBytes+first, last-first+1)
		s.writeAttachmentChunk(w, r, m, a, reader, contentRange)
		return
	}
	if r.ContentLength != length || r.Header.Get("Content-Type") != "application/octet-stream" {
		s.attachmentError(w, r, store.ErrAttachmentInvalid)
		return
	}
	if index > a.Uploaded {
		s.attachmentError(w, r, store.ErrAttachmentConflict)
		return
	}
	// A retry can only acknowledge exactly the same immutable ciphertext.
	if index < a.Uploaded {
		file, err := f.root.Open(name)
		if err != nil {
			s.attachmentError(w, r, store.ErrNotFound)
			return
		}
		defer file.Close()
		oldHash, newHash := sha256.New(), sha256.New()
		_, e1 := io.Copy(oldHash, io.NewSectionReader(file, index*store.AttachmentChunkBytes, length))
		body := &attachmentUploadBody{Reader: http.MaxBytesReader(w, r.Body, length), controller: http.NewResponseController(w)}
		n, e2 := io.Copy(newHash, body)
		f.uploaded.Add(uint64(n))
		if e1 != nil || e2 != nil || n != length || string(oldHash.Sum(nil)) != string(newHash.Sum(nil)) {
			s.attachmentError(w, r, store.ErrAttachmentConflict)
			return
		}
		w.WriteHeader(204)
		return
	}
	file, err := f.root.OpenFile(name, os.O_RDWR|os.O_CREATE, 0600)
	if err != nil {
		s.internalError(w, r, fmt.Errorf("open attachment storage: %w", err))
		return
	}
	defer file.Close()
	offset := index * store.AttachmentChunkBytes
	preserveTail := false
	defer func() {
		if preserveTail {
			return
		}
		if offset == 0 {
			if err := f.root.Remove(name); err != nil && !errors.Is(err, os.ErrNotExist) {
				logging.Request(r, s.logger).Warn("Attachment rollback failed", "event", "attachment.rollback_failed", "error", err)
			}
			return
		}
		if tail, err := f.root.OpenFile(name, os.O_WRONLY, 0); err == nil {
			if err := errors.Join(tail.Truncate(offset), tail.Close()); err != nil {
				logging.Request(r, s.logger).Warn("Attachment rollback failed", "event", "attachment.rollback_failed", "error", err)
			}
		} else {
			logging.Request(r, s.logger).Warn("Attachment rollback open failed", "event", "attachment.rollback_failed", "error", err)
		}
	}()
	info, err := file.Stat()
	if err != nil || info.Size() < offset {
		if err == nil {
			err = errors.New("attachment prefix is shorter than durable progress")
		}
		s.internalError(w, r, fmt.Errorf("inspect attachment prefix: %w", err))
		return
	}
	if err = file.Truncate(offset); err != nil {
		s.internalError(w, r, err)
		return
	}
	if _, err = file.Seek(offset, io.SeekStart); err != nil {
		s.internalError(w, r, err)
		return
	}
	hash := sha256.New()
	body := &attachmentUploadBody{Reader: http.MaxBytesReader(w, r.Body, length), controller: http.NewResponseController(w)}
	n, copyErr := io.CopyBuffer(io.MultiWriter(file, hash), body, make([]byte, 32*1024))
	s.attachments.uploaded.Add(uint64(n))
	if copyErr == nil {
		copyErr = file.Sync()
	}
	closeErr := file.Close()
	if copyErr != nil || closeErr != nil || n != length {
		logging.Request(r, s.logger).Warn("Attachment chunk write failed", "event", "attachment.chunk_write_failed", "chunk", index, "expected_bytes", length, "received_bytes", n, "error", errors.Join(copyErr, closeErr))
		s.attachmentError(w, r, store.ErrAttachmentInvalid)
		return
	}
	// Recheck after reading: leaving/logging out while a chunk arrives must fail.
	current, err := s.store.Attachment(r.Context(), m, a.RoomID, r.Header.Get("X-Chirp-Entry"), a.ID)
	if err != nil {
		s.attachmentError(w, r, err)
		return
	}
	if current.State.Terminal() {
		s.attachmentTerminal(w, current.State)
		return
	}
	// A commit error can be ambiguous. Keep these synced bytes once commit is
	// attempted; the next PUT truncates any tail not covered by durable progress.
	preserveTail = true
	if err = s.store.AdvanceAttachment(r.Context(), a, hex.EncodeToString(hash.Sum(nil))); err != nil {
		s.attachmentError(w, r, err)
		return
	}
	// Local jobs already report byte progress. Notify other recipients only
	// when upload state changes, never once per network block and full catalog.
	if a.Uploaded == 0 || a.State != store.AttachmentUploading {
		f.feed.notify(a.RoomID)
	}
	w.WriteHeader(204)
}

// Offsets in a single byte range refer to this chunk, including a short final chunk.
func attachmentChunkRange(header string, size int64) (first, last int64, status int) {
	unit, spec, ok := strings.Cut(header, "=")
	if !ok || !strings.EqualFold(unit, "bytes") || strings.Contains(spec, ",") {
		return 0, size - 1, http.StatusOK
	}
	start, end, ok := strings.Cut(spec, "-")
	if !ok {
		return 0, 0, http.StatusRequestedRangeNotSatisfiable
	}
	if start == "" {
		suffix, err := strconv.ParseUint(end, 10, 63)
		if err != nil || suffix == 0 {
			return 0, 0, http.StatusRequestedRangeNotSatisfiable
		}
		return size - min(int64(suffix), size), size - 1, http.StatusPartialContent
	}
	offset, err := strconv.ParseUint(start, 10, 63)
	if err != nil || int64(offset) >= size {
		return 0, 0, http.StatusRequestedRangeNotSatisfiable
	}
	last = size - 1
	if end != "" {
		limit, err := strconv.ParseUint(end, 10, 63)
		if err != nil || limit < offset {
			return 0, 0, http.StatusRequestedRangeNotSatisfiable
		}
		last = min(int64(limit), last)
	}
	return int64(offset), last, http.StatusPartialContent
}

func (s *Server) writeAttachmentChunk(w http.ResponseWriter, r *http.Request, m store.Member, a store.Attachment, reader *io.SectionReader, contentRange string) {
	entry := r.Header.Get("X-Chirp-Entry")
	token := strings.Fields(r.Header.Get("Authorization"))[1]
	identity := store.AdmissionIdentity(m, entry)
	length := reader.Size()
	buffer := make([]byte, 64*1024)
	controller := http.NewResponseController(w)
	for remaining := length; remaining > 0; {
		block := buffer[:min(int64(len(buffer)), remaining)]
		if _, err := io.ReadFull(reader, block); err != nil {
			logging.Request(r, s.logger).Warn("Attachment download read failed", "event", "attachment.read_failed", "error", err)
			if remaining == length {
				s.attachmentError(w, r, store.ErrNotFound)
			}
			return
		}
		// Check after disk I/O. Only bytes already handed to the transport can
		// outlive this decision, and the next write always starts a fresh check.
		allowed, err := s.store.AttachmentDownloadAllowed(r.Context(), m, a.RoomID, entry, a.ID, token)
		if err != nil || !allowed || !s.attachments.feed.online(identity) {
			if err != nil && r.Context().Err() == nil {
				logging.Request(r, s.logger).Warn("Attachment download authorization failed", "event", "attachment.download_failed", "error", err)
			}
			if remaining == length && r.Context().Err() == nil {
				if err == nil {
					err = store.ErrNotFound
				}
				s.attachmentError(w, r, err)
			}
			return
		}
		if remaining == length {
			w.Header().Set("Accept-Ranges", "bytes")
			w.Header().Set("Content-Type", "application/octet-stream")
			w.Header().Set("Content-Length", strconv.FormatInt(length, 10))
			w.Header().Set("X-Content-Type-Options", "nosniff")
			if contentRange != "" {
				w.Header().Set("Content-Range", contentRange)
				w.WriteHeader(http.StatusPartialContent)
			}
		}
		if r.Method == http.MethodHead {
			return
		}
		_ = controller.SetWriteDeadline(time.Now().Add(15 * time.Second))
		n, err := w.Write(block)
		s.attachments.downloaded.Add(uint64(n))
		if err != nil || n != len(block) {
			return
		}
		remaining -= int64(n)
	}
}

// Refresh an idle deadline as bytes arrive rather than timing out a slow but
// progressing 1 MiB request against the ordinary API's total read deadline.
type attachmentUploadBody struct {
	io.Reader
	controller *http.ResponseController
}

func (b *attachmentUploadBody) Read(p []byte) (int, error) {
	_ = b.controller.SetReadDeadline(time.Now().Add(15 * time.Second))
	// The ordinary response deadline also starts before the body is read.
	// Keep the receipt writable while a slow upload continues making progress.
	_ = b.controller.SetWriteDeadline(time.Now().Add(15 * time.Second))
	return b.Reader.Read(p)
}

func (s *Server) attachmentError(w http.ResponseWriter, r *http.Request, err error) {
	switch {
	case errors.Is(err, store.ErrMaintenance):
		maintenanceError(w)
	case errors.Is(err, store.ErrNotFound), errors.Is(err, store.ErrAdmissionChanged):
		httpresponse.Error(w, 404, "ATTACHMENT_UNAVAILABLE", "附件已失效或不属于本次入房")
	case errors.Is(err, store.ErrAttachmentInvalid):
		httpresponse.Error(w, 400, "ATTACHMENT_INVALID", "附件信息或分块无效")
	case errors.Is(err, store.ErrAttachmentQuota):
		httpresponse.Error(w, 413, "ATTACHMENT_QUOTA", "附件大小或存储配额已达上限")
	case errors.Is(err, store.ErrAttachmentConflict):
		httpresponse.Error(w, 409, "ATTACHMENT_CONFLICT", "附件上传状态已改变")
	default:
		s.internalError(w, r, err)
	}
}

func (s *Server) attachmentBusy(w http.ResponseWriter) {
	s.attachments.busy.Add(1)
	w.Header().Set("Retry-After", "1")
	httpresponse.Error(w, 429, "ATTACHMENT_BUSY", "附件传输繁忙，请稍后重试")
}
