package authorization

import (
	"context"
	"database/sql"
	"encoding/json"
	jsonv2 "encoding/json/v2"
	"errors"
	"slices"
	"strconv"
	"sync/atomic"
	"time"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
)

const (
	maxAccountBytes  = 2 << 20
	maxOrdinaryBytes = 512 << 10
	maxAccounts      = 4096
)

var errCapacity = errors.New("authorization capacity reached")
var errInvalidHistory = errors.New("invalid committed authorization history")

type history struct {
	account  Account
	state    *State
	receipts []string
	size     int // Length of the equivalent V5 full account JSON, including separators.
}

func newHistory(root string) (*history, error) {
	a := Account{Root: root, Records: []Record{}}
	state, err := newState(root)
	if err != nil {
		return nil, err
	}
	data, err := json.Marshal(a)
	if err != nil {
		return nil, err
	}
	return &history{account: a, state: state, size: len(data)}, nil
}

func (h *history) lastTime() int64 {
	if len(h.account.Records) == 0 {
		return 0
	}
	return h.account.Records[len(h.account.Records)-1].AcceptedAt
}

func (h *history) receipt(version int64) string {
	if version == 0 {
		return ""
	}
	return h.receipts[version-1]
}

func (h *history) add(origin string, r Record, recordBytes int) error {
	if h.state.Version != 0 {
		recordBytes++ // comma between records
	}
	if h.size+recordBytes > maxAccountBytes || (r.Event.Operation != "revoke" && h.size+recordBytes > maxOrdinaryBytes) {
		return errCapacity
	}
	if r.AcceptedAt <= 0 || r.AcceptedAt < h.lastTime() || r.Event.Origin != origin {
		return ErrInvalid
	}
	if err := h.state.Apply(r.Event, time.Unix(r.AcceptedAt, 0)); err != nil {
		return err
	}
	previous := h.receipt(int64(len(h.receipts)))
	h.receipts = append(h.receipts, identity.Hash(identity.Message("Chirp authorization receipt v5", previous, h.state.Head, strconv.FormatInt(r.AcceptedAt, 10))))
	h.account.Records = append(h.account.Records, r)
	h.size += recordBytes
	return nil
}

func loadHistory(ctx context.Context, tx *sql.Tx, origin, root string) (*history, error) {
	h, err := newHistory(root)
	if err != nil {
		return nil, err
	}
	var version int64
	var head, receipt string
	var storedBytes int
	err = tx.QueryRowContext(ctx, "SELECT version,head,receipt,account_bytes FROM authorization_accounts WHERE root=?", root).Scan(&version, &head, &receipt, &storedBytes)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return nil, err
	}
	// A committed account must contain at least one event. For absent
	// accounts, still check for orphaned records before signing an empty log.
	if err == nil && (version <= 0 || version > MaxRecords) {
		return nil, errInvalidHistory
	}
	rows, err := tx.QueryContext(ctx, "SELECT version, CASE WHEN length(record)<=? THEN record END FROM authorization_records WHERE root=? ORDER BY version", maxAccountBytes, root)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var index int64
		var data []byte
		if err := rows.Scan(&index, &data); err != nil {
			return nil, err
		}
		var record Record
		if index != h.state.Version+1 || index > version ||
			jsonv2.Unmarshal(data, &record, jsonv2.RejectUnknownMembers(true)) != nil ||
			h.add(origin, record, len(data)) != nil {
			return nil, errInvalidHistory
		}
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	// The summary is for capacity reporting. Always reconstruct and enforce
	// the actual byte budget from verified records, including reserved revocations.
	if h.state.Version != version || h.state.Head != head || h.receipt(h.state.Version) != receipt || (version > 0 && storedBytes != h.size) {
		return nil, errInvalidHistory
	}
	return h, nil
}

// A lane is checked out by one request at a time. data_version is comparable
// only on the same physical connection. Reading it inside the transaction pins
// the WAL snapshot used for all roots. Other connections' commits invalidate
// even a change to an old record's acceptance time with the same event hash.
type historyConn struct {
	*sql.Conn
	generation   int64
	recent       []*history
	hits, misses atomic.Uint64
}

func (c *historyConn) begin(ctx context.Context, readOnly bool) (*sql.Tx, error) {
	tx, err := c.BeginTx(ctx, &sql.TxOptions{ReadOnly: readOnly})
	if err != nil {
		return nil, err
	}
	var version int64
	if err = tx.QueryRowContext(ctx, "PRAGMA main.data_version").Scan(&version); err != nil {
		tx.Rollback()
		return nil, err
	}
	if c.generation != version {
		c.generation, c.recent = version, nil
	}
	return tx, nil
}

func (c *historyConn) get(ctx context.Context, tx *sql.Tx, origin, root string) (*history, error) {
	for i, h := range c.recent {
		if h.account.Root == root {
			c.hits.Add(1)
			copy(c.recent[1:i+1], c.recent[:i])
			c.recent[0] = h
			return h, nil
		}
	}
	c.misses.Add(1)
	h, err := loadHistory(ctx, tx, origin, root)
	if err == nil && h.state.Version > 0 {
		c.remember(h)
	}
	return h, err
}

func (c *historyConn) remember(h *history) {
	// Two full accounts per connection. Requests for unregistered roots never evict a verified account.
	if len(c.recent) == 2 {
		c.recent = c.recent[:1]
	}
	c.recent = slices.Insert(c.recent, 0, h)
}
