package authorization

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
	_ "modernc.org/sqlite"
)

const indexedTables = `CREATE TABLE authorization_accounts(
	root TEXT PRIMARY KEY, version INTEGER NOT NULL, head TEXT NOT NULL, receipt TEXT NOT NULL
);
CREATE TABLE authorization_records(
	root TEXT NOT NULL REFERENCES authorization_accounts(root), version INTEGER NOT NULL,
	record BLOB NOT NULL, PRIMARY KEY(root, version)
) WITHOUT ROWID;`

const insertHead = "INSERT INTO authorization_accounts(root,version,head,receipt) VALUES(?,0,'','')"
const insertRecord = "INSERT INTO authorization_records(root,version,record) VALUES(?,?,?)"
const advanceHead = `UPDATE authorization_accounts SET version=?,head=?,receipt=?
	WHERE root=? AND version=? AND head=? AND receipt=?`

func execOne(ctx context.Context, tx *sql.Tx, query string, args ...any) error {
	result, err := tx.ExecContext(ctx, query, args...)
	if err != nil {
		return err
	}
	rows, err := result.RowsAffected()
	if err != nil {
		return err
	}
	if rows != 1 {
		return errInvalidHistory
	}
	return nil
}

func openDatabase(path string, create bool) (*sql.DB, error) {
	if strings.TrimSpace(path) == "" || path == ":memory:" || strings.HasPrefix(path, "file:") || strings.ContainsRune(path, 0) {
		return nil, errors.New("authorization requires a database file path")
	}
	path, err := filepath.Abs(path)
	if err != nil {
		return nil, err
	}
	mode := os.O_RDWR
	if create {
		mode |= os.O_CREATE
	}
	file, err := os.OpenFile(path, mode, 0600)
	if err != nil {
		return nil, err
	}
	if err = file.Close(); err != nil {
		return nil, err
	}
	params := url.Values{"mode": {"rw"}, "cache": {"private"}, "_pragma": {"busy_timeout(5000)", "foreign_keys(ON)", "synchronous(FULL)"}, "_txlock": {"immediate"}}
	u := url.URL{Scheme: "file", Host: "localhost", Path: filepath.ToSlash(path), RawQuery: params.Encode()}
	db, err := sql.Open("sqlite", u.String())
	if err != nil {
		return nil, err
	}
	if !create {
		return db, nil
	} // Offline conversion preserves the existing journal mode.
	var modeName string
	if err = db.QueryRow("PRAGMA journal_mode=WAL").Scan(&modeName); err != nil || modeName != "wal" {
		db.Close()
		if err == nil {
			err = errors.New("authorization database requires WAL")
		}
		return nil, err
	}
	return db, nil
}

// Change layouts in one write transaction. Never initialize an empty log beside a
// newer layout. The old binary's SELECT document fails closed on indexed tables.
func changeLayout(ctx context.Context, db *sql.DB, origin string, toBlob bool) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var version int
	if err = tx.QueryRowContext(ctx, "PRAGMA user_version").Scan(&version); err != nil {
		return err
	}
	var objects, accountColumns, recordColumns int
	if err = tx.QueryRowContext(ctx, `SELECT
		(SELECT count(*) FROM sqlite_schema WHERE name NOT GLOB 'sqlite_*'),
		(SELECT count(*) FROM pragma_table_xinfo('authorization_accounts')),
		(SELECT count(*) FROM pragma_table_xinfo('authorization_records'))`).Scan(&objects, &accountColumns, &recordColumns); err != nil {
		return err
	}
	switch version {
	case 0:
		if objects == 0 && !toBlob {
			_, err = tx.ExecContext(ctx, indexedTables+"PRAGMA user_version=1")
		} else {
			// Renaming and dropping a customized table could discard columns,
			// indexes or triggers, or retarget foreign keys in another table.
			if objects != 1 || accountColumns != 2 || recordColumns != 0 {
				return errors.New("unrecognized legacy authorization schema")
			}
			if _, err = tx.ExecContext(ctx, "SELECT root,document FROM authorization_accounts LIMIT 0"); err != nil {
				return err
			}
			if !toBlob {
				err = importBlobs(ctx, tx, origin)
			}
		}
	case 1:
		// Check both tables even when there is no history to read.
		if _, err = tx.ExecContext(ctx, "SELECT a.head,a.version,a.receipt,r.record,r.version FROM authorization_accounts a JOIN authorization_records r USING(root) LIMIT 0"); err != nil {
			return err
		}
		if toBlob {
			if objects != 2 || accountColumns != 4 || recordColumns != 3 {
				return errors.New("unrecognized indexed authorization schema")
			}
			err = restoreBlobs(ctx, tx, origin)
		}
	default:
		return fmt.Errorf("unsupported authorization database version %d", version)
	}
	if err != nil {
		return err
	}
	return tx.Commit()
}

func accountRoots(ctx context.Context, tx *sql.Tx) ([]string, error) {
	rows, err := tx.QueryContext(ctx, "SELECT root FROM authorization_accounts ORDER BY root")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var roots []string
	for rows.Next() {
		var root string
		if err := rows.Scan(&root); err != nil {
			return nil, err
		}
		roots = append(roots, root)
	}
	return roots, rows.Err()
}

func importBlobs(ctx context.Context, tx *sql.Tx, origin string) error {
	roots, err := accountRoots(ctx, tx)
	if err != nil {
		return err
	}
	if _, err = tx.ExecContext(ctx, "ALTER TABLE authorization_accounts RENAME TO authorization_legacy;"+indexedTables); err != nil {
		return err
	}
	for _, root := range roots {
		var data []byte
		if err = tx.QueryRowContext(ctx, "SELECT CASE WHEN length(document)<=? THEN document END FROM authorization_legacy WHERE root=?", maxAccountBytes, root).Scan(&data); err != nil {
			return err
		}
		var a Account
		if !decodeJSON(bytes.NewReader(data), &a) || a.Root != root || len(a.Records) > MaxRecords {
			return errInvalidHistory
		}
		h, err := newHistory(root)
		if err != nil {
			return err
		}
		if err = execOne(ctx, tx, insertHead, root); err != nil {
			return err
		}
		for _, record := range a.Records {
			encoded, err := json.Marshal(record)
			if err != nil {
				return err
			}
			if err = h.add(origin, record, len(encoded)); err != nil {
				return fmt.Errorf("validate legacy authorization record: %w", err)
			}
			if err = execOne(ctx, tx, insertRecord, root, record.Event.Version, encoded); err != nil {
				return err
			}
		}
		if err = execOne(ctx, tx, advanceHead, h.state.Version, h.state.Head, h.receipt(h.state.Version), root, 0, "", ""); err != nil {
			return err
		}
	}
	_, err = tx.ExecContext(ctx, "DROP TABLE authorization_legacy; PRAGMA user_version=1")
	return err
}

func restoreBlobs(ctx context.Context, tx *sql.Tx, origin string) error {
	roots, err := accountRoots(ctx, tx)
	if err != nil {
		return err
	}
	var orphans int
	if err = tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM pragma_foreign_key_check)").Scan(&orphans); err != nil {
		return err
	}
	if orphans != 0 {
		return errInvalidHistory
	}
	if _, err = tx.ExecContext(ctx, "CREATE TABLE authorization_legacy(root TEXT PRIMARY KEY,document BLOB NOT NULL)"); err != nil {
		return err
	}
	for _, root := range roots {
		h, err := loadHistory(ctx, tx, origin, root)
		if err != nil {
			return err
		}
		data, err := json.Marshal(h.account)
		if err != nil {
			return err
		}
		if err = execOne(ctx, tx, "INSERT INTO authorization_legacy VALUES(?,?)", root, data); err != nil {
			return err
		}
	}
	_, err = tx.ExecContext(ctx, "DROP TABLE authorization_records; DROP TABLE authorization_accounts; ALTER TABLE authorization_legacy RENAME TO authorization_accounts; PRAGMA user_version=0")
	return err
}

// ConvertDatabase checks and converts an existing authorization database in place.
// A legacy conversion includes all events committed since the upgrade.
func ConvertDatabase(ctx context.Context, path, origin string, restoreLegacy bool) error {
	normalized, err := identity.NormalizeOrigin(origin)
	if err != nil {
		return err
	}
	db, err := openDatabase(path, false)
	if err != nil {
		return err
	}
	defer db.Close()
	return changeLayout(ctx, db, normalized, restoreLegacy)
}
