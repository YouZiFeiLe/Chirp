package authorization

import (
	"encoding/base64"
	jsonv2 "encoding/json/v2"
	"net/http"
	"slices"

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

// A cursor requests changes after a verified prefix. The signed response
// repeats that prefix. Visibility is always derived from the read proof.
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
	// Every field is required, even for an empty public history.
	var entries map[string]struct {
		Version *int64  `json:"version"`
		Receipt *string `json:"receipt"`
		Private *bool   `json:"private"`
	}
	if jsonv2.Unmarshal(data, &entries, jsonv2.RejectUnknownMembers(true)) != nil || len(entries) != len(roots) {
		return nil, ErrInvalid
	}
	cursors := make(map[string]historyCursor, len(roots))
	for _, root := range roots {
		entry := entries[root]
		if entry.Version == nil || entry.Receipt == nil || entry.Private == nil {
			return nil, ErrInvalid
		}
		c := historyCursor{Version: *entry.Version, Receipt: *entry.Receipt, Private: *entry.Private}
		_, hashOK := identity.Bytes(c.Receipt, 32)
		if c.Version < 0 || c.Version > MaxRecords || (c.Version == 0 && c.Receipt != "") || (c.Version > 0 && !hashOK) {
			return nil, ErrInvalid
		}
		cursors[root] = c
	}
	return cursors, nil
}

func (h *history) recordsSince(version int64, private bool) []Record {
	records := h.account.Records[version:]
	if private {
		return records
	}
	redacted := slices.Clone(records)
	for i := range redacted {
		e := &redacted[i].Event
		if e.Social != nil {
			e.SocialHash = e.Social.Hash()
			e.Social = nil
		}
	}
	return redacted
}
