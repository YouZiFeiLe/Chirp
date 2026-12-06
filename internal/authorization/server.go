package authorization

import (
	"context"
	"crypto/ed25519"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"slices"
	"strconv"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/httprequest"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/telemetry"
)

const snapshotReaders = 4

type Server struct {
	db              *sql.DB
	key             ed25519.PrivateKey
	origin          string
	now             func() time.Time
	readers         chan *historyConn
	checks          chan *historyConn
	writer          chan *historyConn
	writeRequests   chan struct{}
	connections     []*historyConn
	snapshotLatency telemetry.Latency
}

func Open(path, origin string, key ed25519.PrivateKey) (*Server, error) {
	normalized, err := identity.NormalizeOrigin(origin)
	encodedOrigin, _ := json.Marshal(origin)
	if err != nil || normalized != origin || len(encodedOrigin) > 2048 || len(key) != ed25519.PrivateKeySize {
		return nil, ErrInvalid
	}
	db, err := openDatabase(path)
	if err != nil {
		return nil, err
	}
	s := &Server{
		db: db, origin: origin, key: slices.Clone(key), now: time.Now,
		readers:       make(chan *historyConn, snapshotReaders),
		checks:        make(chan *historyConn, 1),
		writer:        make(chan *historyConn, 1),
		writeRequests: make(chan struct{}, 2),
	}
	// One extra connection remains available for health checks.
	db.SetMaxOpenConns(snapshotReaders + 3)
	ctx := context.Background()
	for _, pool := range []chan *historyConn{s.readers, s.checks, s.writer} {
		for range cap(pool) {
			conn, err := db.Conn(ctx)
			if err != nil {
				s.Close()
				return nil, err
			}
			c := &historyConn{Conn: conn}
			s.connections = append(s.connections, c)
			pool <- c
		}
	}
	return s, nil
}

func (s *Server) Close() error {
	for _, c := range s.connections {
		_ = c.Close()
	}
	return s.db.Close()
}

func (s *Server) Ping(ctx context.Context) error { return s.db.PingContext(ctx) }

func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		if s.Ping(r.Context()) != nil {
			http.Error(w, "unavailable", http.StatusServiceUnavailable)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	})
	mux.HandleFunc("POST /v5/snapshot", func(w http.ResponseWriter, r *http.Request) {
		defer s.snapshotLatency.ObserveSince(time.Now())
		select {
		case c := <-s.readers:
			defer func() { s.readers <- c }()
			s.snapshot(w, r, c)
		default:
			http.Error(w, "busy", http.StatusTooManyRequests)
		}
	})
	mux.HandleFunc("POST /v5/append", func(w http.ResponseWriter, r *http.Request) {
		select {
		case s.writeRequests <- struct{}{}:
			defer func() { <-s.writeRequests }()
			s.appendEvent(w, r)
		default:
			http.Error(w, "busy", http.StatusTooManyRequests)
		}
	})
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		mux.ServeHTTP(w, r)
	})
}

func read(w http.ResponseWriter, r *http.Request, value any) bool {
	if !httprequest.Object(http.MaxBytesReader(w, r.Body, 64<<10), value) {
		http.Error(w, "invalid request", http.StatusBadRequest)
		return false
	}
	return true
}

// readHistories reads all requested roots at one committed WAL snapshot.
func (s *Server) readHistories(ctx context.Context, c *historyConn, roots []string) ([]*history, error) {
	tx, err := c.begin(ctx, true)
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	histories := make([]*history, 0, len(roots))
	for _, root := range roots {
		h, err := c.get(ctx, tx, s.origin, root)
		if err != nil {
			return nil, err
		}
		histories = append(histories, h)
	}
	return histories, tx.Commit()
}

// Tie the issue time to a WAL snapshot that was still current at that instant.
// A concurrent commit during cold replay gets one retry before failing closed.
func (s *Server) currentHistories(ctx context.Context, c *historyConn, roots []string) ([]*history, time.Time, error) {
	for range 2 {
		histories, err := s.readHistories(ctx, c, roots)
		if err != nil {
			return nil, time.Time{}, err
		}
		issuedAt := s.now()
		var current int64
		if err = c.QueryRowContext(ctx, "PRAGMA main.data_version").Scan(&current); err != nil {
			return nil, time.Time{}, err
		}
		if current == c.generation {
			return histories, issuedAt, nil
		}
	}
	return nil, time.Time{}, errors.New("authorization database changed during snapshot")
}

func (s *Server) DeviceRevoked(ctx context.Context, root, deviceKey string) (bool, error) {
	select {
	case c := <-s.checks:
		defer func() { s.checks <- c }()
		h, err := s.readHistories(ctx, c, []string{root})
		if err != nil {
			return false, err
		}
		return h[0].state.Revoked[deviceKey], nil
	default:
		return false, errors.New("authorization service is busy")
	}
}

func (s *Server) appendEvent(w http.ResponseWriter, r *http.Request) {
	var e Event
	if !read(w, r, &e) {
		return
	}
	if e.Origin != s.origin {
		http.Error(w, "invalid origin", http.StatusForbidden)
		return
	}
	if _, ok := identity.Bytes(e.Signer.AccountKey, 32); !ok {
		http.Error(w, "invalid signer", http.StatusForbidden)
		return
	}
	select {
	case c := <-s.writer:
		defer func() { s.writer <- c }()
		if err := s.append(r.Context(), c, e); err != nil {
			status := http.StatusServiceUnavailable
			switch {
			case errors.Is(err, ErrConflict):
				status = http.StatusConflict
			case errors.Is(err, ErrInvalid):
				status = http.StatusForbidden
			}
			http.Error(w, http.StatusText(status), status)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	case <-r.Context().Done():
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
	}
}

func (s *Server) append(ctx context.Context, c *historyConn, e Event) (err error) {
	tx, err := c.begin(ctx, false) // BEGIN IMMEDIATE also serializes independent server processes.
	if err != nil {
		return err
	}
	defer tx.Rollback()
	h, err := c.get(ctx, tx, s.origin, e.Signer.AccountKey)
	if err != nil {
		return err
	}
	if e.Version > 0 && e.Version <= h.state.Version && h.account.Records[e.Version-1].Event.Hash() == e.Hash() {
		return nil
	}
	now := s.now().Unix()
	if now < h.lastTime() {
		return errors.New("authority clock moved backwards")
	}
	record := Record{Event: e, AcceptedAt: now}
	data, err := json.Marshal(record)
	if err != nil {
		return err
	}
	version := h.state.Version
	if err = h.add(s.origin, record, len(data)); err != nil {
		return err
	}
	// The writer owns this mutable copy. A failed statement or commit must
	// discard it; readers use other connections and immutable copies.
	defer func() {
		if err != nil {
			c.recent = nil
		}
	}()
	if version == 0 {
		var count int
		if err = tx.QueryRowContext(ctx, "SELECT count(*) FROM authorization_accounts").Scan(&count); err != nil {
			return err
		}
		if count >= maxAccounts {
			return errCapacity
		}
		if err = execOne(ctx, tx, insertHead, h.account.Root); err != nil {
			return err
		}
	}
	if err = execOne(ctx, tx, insertRecord, h.account.Root, e.Version, data); err != nil {
		return err
	}
	if err = execOne(ctx, tx, advanceHead, e.Version, h.state.Head, h.receipt(e.Version), h.size, h.account.Root, version, e.PreviousHash, h.receipt(version)); err != nil {
		return err
	}
	if err = tx.Commit(); err != nil {
		return err
	}
	if version == 0 {
		c.remember(h)
	}
	return nil
}

type SnapshotRequest struct {
	Origin    string           `json:"origin"`
	Nonce     string           `json:"nonce"`
	Roots     []string         `json:"roots"`
	Device    *identity.Device `json:"device,omitempty"`
	SignedAt  int64            `json:"signed_at,omitempty"`
	Signature string           `json:"signature,omitempty"`
}

func (r SnapshotRequest) Message() []byte {
	if r.Device == nil {
		return nil
	}
	roots := slices.Clone(r.Roots)
	slices.Sort(roots)
	fields := []string{r.Origin, r.Nonce, r.Device.Hash(), strconv.FormatInt(r.SignedAt, 10)}
	return identity.Message("Chirp authorization read v5", append(fields, roots...)...)
}

type Snapshot struct {
	Protocol int       `json:"protocol"`
	Origin   string    `json:"origin"`
	Nonce    string    `json:"nonce"`
	IssuedAt int64     `json:"issued_at"`
	Accounts []Account `json:"accounts"`
}

type Envelope struct {
	Kind      string `json:"kind,omitempty"`
	Payload   string `json:"payload"`
	Signature string `json:"signature"`
}

func SnapshotMessage(origin, nonce string, payload []byte) []byte {
	return identity.Message("Chirp authorization snapshot v5", origin, nonce, identity.Hash(payload))
}

func (s *Server) snapshot(w http.ResponseWriter, r *http.Request, c *historyConn) {
	var request SnapshotRequest
	if !read(w, r, &request) {
		return
	}
	_, nonceOK := identity.Bytes(request.Nonce, 32)
	if request.Origin != s.origin || !nonceOK || len(request.Roots) == 0 || len(request.Roots) > 2 {
		http.Error(w, "invalid request", http.StatusBadRequest)
		return
	}
	slices.Sort(request.Roots)
	for i, root := range request.Roots {
		if _, ok := identity.Bytes(root, 32); !ok || (i > 0 && request.Roots[i-1] == root) {
			http.Error(w, "invalid roots", http.StatusBadRequest)
			return
		}
	}
	now := s.now()
	if request.Device != nil {
		if request.SignedAt < now.Add(-time.Minute).Unix() || request.SignedAt > now.Add(time.Minute).Unix() ||
			request.Device.Validate(now) != nil || !identity.Verify(request.Device.LeafKey(), request.Signature, request.Message()) {
			http.Error(w, "invalid read proof", http.StatusForbidden)
			return
		}
	} else if request.SignedAt != 0 || request.Signature != "" {
		http.Error(w, "invalid read proof", http.StatusForbidden)
		return
	}
	cursors, err := parseCursors(r.Header, request.Roots)
	if err != nil {
		http.Error(w, "invalid cursors", http.StatusBadRequest)
		return
	}
	histories, now, err := s.currentHistories(r.Context(), c, request.Roots)
	if err != nil {
		http.Error(w, "unavailable", http.StatusServiceUnavailable)
		return
	}
	if request.Device != nil && (request.SignedAt < now.Add(-time.Minute).Unix() || request.SignedAt > now.Add(time.Minute).Unix()) {
		http.Error(w, "expired read proof", http.StatusForbidden)
		return
	}
	private := make([]bool, len(histories))
	useDelta := cursors != nil
	for i, h := range histories {
		if h.lastTime() > now.Unix() {
			http.Error(w, "authority clock moved backwards", http.StatusServiceUnavailable)
			return
		}
		private[i] = request.Device != nil && request.Device.AccountKey == h.account.Root && h.state.Active(*request.Device, now)
		if cursors != nil {
			base := cursors[h.account.Root]
			if base.Version > h.state.Version || base.Receipt != h.receipt(base.Version) {
				http.Error(w, "authorization prefix changed", http.StatusConflict)
				return
			}
			if base.Private != private[i] {
				useDelta = false
			}
		}
	}
	var payload []byte
	kind := ""
	if useDelta {
		result := changesSnapshot{Protocol: 5, Origin: s.origin, Nonce: request.Nonce, IssuedAt: now.Unix()}
		for i, h := range histories {
			base := cursors[h.account.Root]
			head := historyCursor{h.state.Version, h.receipt(h.state.Version), private[i]}
			result.Accounts = append(result.Accounts, accountChanges{h.account.Root, base, head, h.recordsSince(base.Version, private[i])})
		}
		payload, err = json.Marshal(result)
		kind = "changes"
	} else {
		result := Snapshot{Protocol: 5, Origin: s.origin, Nonce: request.Nonce, IssuedAt: now.Unix()}
		for i, h := range histories {
			result.Accounts = append(result.Accounts, Account{h.account.Root, h.recordsSince(0, private[i])})
		}
		payload, err = json.Marshal(result)
	}
	if err != nil || len(payload) > 6*1024*1024 {
		http.Error(w, "snapshot too large", http.StatusServiceUnavailable)
		return
	}
	var message []byte
	if useDelta {
		message = changesMessage(s.origin, request.Nonce, payload)
	} else {
		message = SnapshotMessage(s.origin, request.Nonce, payload)
	}
	envelope := Envelope{Payload: base64.StdEncoding.EncodeToString(payload), Signature: identity.Sign(s.key, message), Kind: kind}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(envelope)
}
