package sqliteutil

import (
	"context"
	"database/sql"
	"errors"
	"path/filepath"
	"strings"
	"testing"
)

func TestInitializeIsAtomicAndAcceptsDifferentCheckoutLineEndings(t *testing.T) {
	t.Parallel()
	ctx := t.Context()
	db, err := sql.Open("sqlite", filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	const schema = `CREATE TABLE settings(
		id INTEGER PRIMARY KEY, name TEXT NOT NULL
	);
	INSERT INTO settings VALUES (1, 'first');
	PRAGMA user_version=7;`

	rejected := errors.New("invalid settings")
	err = Initialize(ctx, db, schema, func(context.Context, *sql.Tx) error { return rejected })
	if !errors.Is(err, rejected) {
		t.Fatal("settings check did not abort initialization", err)
	}
	var empty bool
	err = db.QueryRowContext(ctx, `SELECT NOT EXISTS(SELECT 1 FROM sqlite_schema) AND user_version=0
		FROM pragma_user_version`).Scan(&empty)
	if err != nil || !empty {
		t.Fatal("partial schema committed", err)
	}

	if err := Initialize(ctx, db, strings.ReplaceAll(schema, "\n", "\r\n"), nil); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, "UPDATE settings SET name='saved'; ANALYZE"); err != nil {
		t.Fatal(err)
	}
	if err := Initialize(ctx, db, schema, nil); err != nil {
		t.Fatal("rejected current layout", err)
	}
	var name string
	if err := db.QueryRowContext(ctx, "SELECT name FROM settings WHERE id=1").Scan(&name); err != nil || name != "saved" {
		t.Fatal("reopen changed settings", err)
	}
}
