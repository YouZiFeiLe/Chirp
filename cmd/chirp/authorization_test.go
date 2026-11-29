package main

import (
	"bytes"
	"database/sql"
	"encoding/base64"
	"io"
	"os"
	"path/filepath"
	"testing"
)

func TestAuthorizationMaintenanceUsesUnifiedBinaryWithoutMediaConfig(t *testing.T) {
	t.Setenv("LIVEKIT_API_SECRET", "")
	t.Setenv("CHIRP_PUBLIC_ORIGIN", "not-required-to-export-public-key")
	key := filepath.Join(t.TempDir(), "key")
	var output bytes.Buffer
	if err := run([]string{"authorization", "-generate-key", "-key-file", key}, &output); err != nil {
		t.Fatal(err)
	}
	if public, err := base64.StdEncoding.DecodeString(output.String()[:output.Len()-1]); err != nil || len(public) != 32 {
		t.Fatal("invalid public key output", err)
	}
	before, err := os.ReadFile(key)
	if err != nil {
		t.Fatal(err)
	}
	if err := run([]string{"authorization", "-generate-key", "-key-file", key}, &output); err == nil {
		t.Fatal("existing key replaced")
	}
	after, _ := os.ReadFile(key)
	if !bytes.Equal(before, after) {
		t.Fatal("existing key changed")
	}
	output.Reset()
	t.Setenv("CHIRP_AUTHORIZATION_KEY_FILE", key)
	args := []string{"authorization"}
	if err := run(append(args, "-export-trust"), &output); err != nil {
		t.Fatal(err)
	}
	pin := filepath.Join(t.TempDir(), "trust.json")
	if err := os.WriteFile(pin, output.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	if err := run(append(args, "-verify-trust", pin), &output); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{{"authorization"}, {"authorization", "-generate-key", "-export-trust"}, {"authorization", "serve"}} {
		if err := run(args, &output); err == nil {
			t.Fatal("invalid authorization command accepted", args)
		}
	}
}

func TestAuthorizationDatabaseConversionCommands(t *testing.T) {
	t.Setenv("CHIRP_PUBLIC_ORIGIN", "https://fixture.test")
	path := filepath.Join(t.TempDir(), "authorization.db")
	invoke := func(args ...string) error { return run(append([]string{"authorization"}, args...), io.Discard) }
	if err := invoke("-upgrade-db", path); err == nil {
		t.Fatal("created a missing database")
	}
	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err = db.Exec("CREATE TABLE authorization_accounts(root TEXT PRIMARY KEY, document BLOB NOT NULL)"); err != nil {
		t.Fatal(err)
	}
	version := func(want int) {
		t.Helper()
		var n int
		if err := db.QueryRow("PRAGMA user_version").Scan(&n); err != nil || n != want {
			t.Fatalf("version %d, want %d: %v", n, want, err)
		}
	}
	if err := invoke("-upgrade-db", path); err != nil {
		t.Fatal(err)
	}
	version(1)
	for _, args := range [][]string{{"-restore-legacy-db", path, "-generate-key"}, {"-upgrade-db", path, "-restore-legacy-db", path}, {"-restore-legacy-db", path, "-origin", "invalid"}} {
		if err := invoke(args...); err == nil {
			t.Fatalf("accepted incompatible arguments %v", args)
		}
	}
	version(1)
	if err := invoke("-restore-legacy-db", path); err != nil {
		t.Fatal(err)
	}
	version(0)
}
