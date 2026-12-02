package main

import (
	"crypto/ed25519"
	"encoding/base64"
	"encoding/json"
	jsonv2 "encoding/json/v2"
	"errors"
	"io"
	"os"
)

type trustConfiguration struct {
	PublicKey string `json:"public_key"`
}

// Exported pins are client build inputs. CI verifies the configured server seed
// against them automatically; custom deployments replace both together.
func manageTrust(public ed25519.PublicKey, expectedPath string, export bool, output io.Writer) error {
	entry := trustConfiguration{PublicKey: base64.StdEncoding.EncodeToString(public)}
	if expectedPath != "" {
		file, err := os.Open(expectedPath)
		if err != nil {
			return err
		}
		defer file.Close()
		data, err := io.ReadAll(io.LimitReader(file, 65537))
		if err != nil || len(data) > 65536 {
			return errors.New("invalid client trust configuration size")
		}
		var expected trustConfiguration
		if jsonv2.Unmarshal(data, &expected, jsonv2.RejectUnknownMembers(true)) != nil {
			return errors.New("invalid client trust configuration")
		}
		if expected != entry {
			return errors.New("authorization signing key differs from the client public key; configure both together")
		}
	}
	if export {
		encoder := json.NewEncoder(output)
		encoder.SetIndent("", "  ")
		return encoder.Encode(entry)
	}
	return nil
}
