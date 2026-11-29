package authorization

import (
	"bytes"
	"encoding/base64"
	"net/http"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/identity"
)

const cursorHeader = "Chirp-Authorization-Cursors"

type historyCursor struct {
	Version int64  `json:"version"`
	Receipt string `json:"receipt"`
	Private bool   `json:"private"`
}
type accountChanges struct {
	Root    string        `json:"root"`
	Base    historyCursor `json:"base"`
	Head    historyCursor `json:"head"`
	Records []Record      `json:"records"`
}
type changesSnapshot struct {
	Protocol int              `json:"protocol"`
	Origin   string           `json:"origin"`
	Nonce    string           `json:"nonce"`
	IssuedAt int64            `json:"issued_at"`
	Accounts []accountChanges `json:"accounts"`
}

func changesMessage(origin, nonce string, payload []byte) []byte {
	return identity.Message("Chirp authorization changes v5", origin, nonce, identity.Hash(payload))
}

// The header is an optional transport hint. Original V5 servers ignore it.
// A signed changes response repeats the exact base under a separate domain.
func parseCursors(header http.Header, roots []string) (map[string]historyCursor, error) {
	values := header.Values(cursorHeader)
	if len(values) == 0 {
		return nil, nil
	}
	if len(values) != 1 || len(values[0]) > 2048 {
		return nil, ErrInvalid
	}
	data, err := base64.StdEncoding.Strict().DecodeString(values[0])
	if err != nil {
		return nil, ErrInvalid
	}
	var cursors map[string]historyCursor
	if !decodeJSON(bytes.NewReader(data), &cursors) || len(cursors) != len(roots) {
		return nil, ErrInvalid
	}
	for _, root := range roots {
		c, ok := cursors[root]
		_, hashOK := identity.Bytes(c.Receipt, 32)
		if !ok || c.Version < 0 || c.Version > MaxRecords || (c.Version == 0 && c.Receipt != "") || (c.Version > 0 && !hashOK) {
			return nil, ErrInvalid
		}
	}
	return cursors, nil
}

func (h *history) recordsSince(version int64, private bool) []Record {
	records := h.account.Records[version:]
	if private {
		return records
	}
	redacted := make([]Record, len(records))
	copy(redacted, records)
	for i := range redacted {
		e := &redacted[i].Event
		if e.Social != nil {
			e.SocialHash = e.Social.Hash()
			e.Social = nil
		}
	}
	return redacted
}
