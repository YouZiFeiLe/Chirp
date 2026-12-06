package authorization

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/sqliteutil"
)

// SchemaVersion is the only supported authorization database format.
const SchemaVersion = 2

const schemaDDL = `CREATE TABLE authorization_accounts(
	root TEXT PRIMARY KEY, version INTEGER NOT NULL, head TEXT NOT NULL, receipt TEXT NOT NULL,
	account_bytes INTEGER NOT NULL CHECK(account_bytes >= 0)
);
CREATE TABLE authorization_records(
	root TEXT NOT NULL REFERENCES authorization_accounts(root), version INTEGER NOT NULL,
	record BLOB NOT NULL, PRIMARY KEY(root, version)
) WITHOUT ROWID;`

var schemaSQL = schemaDDL + fmt.Sprintf("\nPRAGMA user_version=%d;\n", SchemaVersion)

const insertHead = "INSERT INTO authorization_accounts(root,version,head,receipt,account_bytes) VALUES(?,0,'','',0)"
const insertRecord = "INSERT INTO authorization_records(root,version,record) VALUES(?,?,?)"
const advanceHead = `UPDATE authorization_accounts SET version=?,head=?,receipt=?,account_bytes=?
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

func openDatabase(path string) (*sql.DB, error) {
	if strings.TrimSpace(path) == "" || path == ":memory:" || strings.HasPrefix(path, "file:") || strings.ContainsRune(path, 0) {
		return nil, errors.New("authorization requires a database file path")
	}
	path, err := filepath.Abs(path)
	if err != nil {
		return nil, err
	}
	file, err := os.OpenFile(path, os.O_RDWR|os.O_CREATE, 0600)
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
	if err := sqliteutil.Initialize(context.Background(), db, schemaSQL, nil); err != nil {
		db.Close()
		return nil, err
	}
	return db, nil
}
