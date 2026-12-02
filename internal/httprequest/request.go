// Package httprequest decodes the wire formats shared by Chirp's HTTP handlers.
package httprequest

import (
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json/jsontext"
	"encoding/json/v2"
	"io"
	"net/http"
	"strings"
)

// Object decodes exactly one JSON object from an already size-limited body.
// Field names are case sensitive. Duplicate and unknown fields are invalid.
func Object(body io.Reader, target any) bool {
	d := jsontext.NewDecoder(body)
	if d.PeekKind() != '{' || json.UnmarshalDecode(d, target, json.RejectUnknownMembers(true)) != nil {
		return false
	}
	_, err := d.ReadToken()
	return err == io.EOF
}

// DeviceKey converts an unpadded Base64URL path segment to the signed key format.
func DeviceKey(path string) (string, bool) {
	if len(path) != base64.RawURLEncoding.EncodedLen(ed25519.PublicKeySize) {
		return "", false
	}
	key, err := base64.RawURLEncoding.Strict().DecodeString(path)
	if err != nil || len(key) != ed25519.PublicKeySize {
		return "", false
	}
	return base64.StdEncoding.EncodeToString(key), true
}

// Bearer returns the credential from a single Authorization header.
func Bearer(r *http.Request) string {
	values := r.Header.Values("Authorization")
	if len(values) != 1 {
		return ""
	}
	parts := strings.Fields(values[0])
	if len(parts) != 2 || !strings.EqualFold(parts[0], "Bearer") || len(parts[1]) > 128 {
		return ""
	}
	return parts[1]
}
