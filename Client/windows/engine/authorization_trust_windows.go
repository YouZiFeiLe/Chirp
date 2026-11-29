package main

import (
	"bytes"
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/authorization"
	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
)

// The sole trust input is installed beside the protocol executable. Discovery
// supplies connection information and never selects a snapshot verification key.
func bundledAuthorizationKey(applicationDir string) (string, error) {
	file, err := os.Open(filepath.Join(applicationDir, "AuthorizationTrust.json"))
	if err != nil {
		return "", err
	}
	defer file.Close()
	const limit = 65536
	data, err := io.ReadAll(io.LimitReader(file, limit+1))
	if err != nil {
		return "", err
	}
	if len(data) > limit {
		return "", invalid
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	open, err := decoder.Token()
	if err != nil || open != json.Delim('{') {
		return "", invalid
	}
	name, err := decoder.Token()
	if err != nil || name != "public_key" {
		return "", invalid
	}
	var key string
	if err := decoder.Decode(&key); err != nil || decoder.More() {
		return "", invalid
	}
	if _, err := decoder.Token(); err != nil {
		return "", invalid
	}
	if _, err := decoder.Token(); err != io.EOF {
		return "", invalid
	}
	if _, valid := identity.Bytes(key, ed25519.PublicKeySize); !valid {
		return "", invalid
	}
	return key, nil
}

func (c *connection) authorizationEndpoint(operation string) string {
	origin := c.origin
	if strings.HasPrefix(origin, "https://") {
		origin = strings.TrimSuffix(origin, ":443")
	} else if strings.HasPrefix(origin, "http://") {
		origin = strings.TrimSuffix(origin, ":80")
	}
	return origin + "/authorization/v5/" + operation
}

const cursorHeader = "Chirp-Authorization-Cursors"

type historyCursor struct {
	Version int64  `json:"version"`
	Receipt string `json:"receipt"`
	Private bool   `json:"private"`
}

// All three fields are signed, including zero, the empty receipt and false.
func (c *historyCursor) UnmarshalJSON(data []byte) error {
	var fields struct {
		Version *int64  `json:"version"`
		Receipt *string `json:"receipt"`
		Private *bool   `json:"private"`
	}
	if json.Unmarshal(data, &fields) != nil || fields.Version == nil || fields.Receipt == nil || fields.Private == nil {
		return invalid
	}
	*c = historyCursor{*fields.Version, *fields.Receipt, *fields.Private}
	if c.Version < 0 || c.Version > authorization.MaxRecords || c.Version == 0 && c.Receipt != "" {
		return invalid
	}
	if _, ok := identity.Bytes(c.Receipt, 32); c.Version != 0 && !ok {
		return invalid
	}
	return nil
}

type snapshotAccount struct {
	Root    string                 `json:"root"`
	Base    *historyCursor         `json:"base,omitempty"`
	Head    *historyCursor         `json:"head,omitempty"`
	Records []authorization.Record `json:"records"`
}

type snapshotBody struct {
	Protocol int               `json:"protocol"`
	Origin   string            `json:"origin"`
	Nonce    string            `json:"nonce"`
	IssuedAt int64             `json:"issued_at"`
	Accounts []snapshotAccount `json:"accounts"`
}

type snapshotEnvelope struct {
	Kind      json.RawMessage `json:"kind,omitempty"`
	Payload   string          `json:"payload"`
	Signature string          `json:"signature"`
}

func verifiedSnapshot(envelope snapshotEnvelope, key string, req authorization.SnapshotRequest, sentCursors bool) (snapshotBody, error) {
	var snap snapshotBody
	changes := envelope.Kind != nil
	if changes {
		var kind string
		if !sentCursors || json.Unmarshal(envelope.Kind, &kind) != nil || kind != "changes" {
			return snap, invalid
		}
	}
	if len(envelope.Payload) > base64.StdEncoding.EncodedLen(6<<20) {
		return snap, invalid
	}
	raw, err := base64.StdEncoding.Strict().DecodeString(envelope.Payload)
	if err != nil || len(raw) > 6<<20 || b64(raw) != envelope.Payload {
		return snap, invalid
	}
	var message []byte
	if changes {
		message = identity.Message("Chirp authorization changes v5", req.Origin, req.Nonce, identity.Hash(raw))
	} else {
		message = authorization.SnapshotMessage(req.Origin, req.Nonce, raw)
	}
	if !identity.Verify(key, envelope.Signature, message) {
		return snap, invalid
	}
	if json.Unmarshal(raw, &snap) != nil || snap.Protocol != 5 || snap.Origin != req.Origin || snap.Nonce != req.Nonce ||
		snap.IssuedAt <= 0 || len(req.Roots) < 1 || len(req.Roots) > 2 || len(snap.Accounts) != len(req.Roots) {
		return snap, invalid
	}
	seen := make(map[string]bool, len(req.Roots))
	for _, a := range snap.Accounts {
		if !slices.Contains(req.Roots, a.Root) || seen[a.Root] || a.Records == nil ||
			(a.Base != nil) != changes || (a.Head != nil) != changes {
			return snap, invalid
		}
		seen[a.Root] = true
	}
	return snap, nil
}
