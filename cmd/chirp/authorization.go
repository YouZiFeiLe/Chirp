package main

import (
	"context"
	"crypto/ed25519"
	"encoding/base64"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"

	"gitlab.youzifeile.cn/chirp/chirp-go/internal/authorization"
)

// Authorization maintenance runs offline, without business or media configuration.
func manageAuthorization(args []string, output io.Writer) error {
	flags := flag.NewFlagSet("authorization", flag.ContinueOnError)
	flags.SetOutput(output)
	keyPath := os.Getenv("CHIRP_AUTHORIZATION_KEY_FILE")
	if keyPath == "" {
		keyPath = "/run/secrets/authorization-key"
	}
	keyFile := flags.String("key-file", keyPath, "owner-only Ed25519 seed file")
	generate := flags.Bool("generate-key", false, "create key file exclusively and print public key")
	exportTrust := flags.Bool("export-trust", false, "print public Apple trust configuration")
	verifyTrust := flags.String("verify-trust", "", "require this client configuration to match the signing key")
	upgradeDB := flags.String("upgrade-db", "", "upgrade an existing stopped authorization database to indexed history")
	restoreDB := flags.String("restore-legacy-db", "", "restore the previous V5 database layout on this stopped authorization database")
	origin := flags.String("origin", os.Getenv("CHIRP_PUBLIC_ORIGIN"), "public origin for validating the database history")
	if err := flags.Parse(args); err != nil {
		return err
	}
	if *upgradeDB != "" || *restoreDB != "" {
		if (*upgradeDB != "" && *restoreDB != "") || flags.NArg() != 0 || *generate || *exportTrust || *verifyTrust != "" || *origin == "" {
			return errors.New("choose one database conversion with the original public -origin")
		}
		if *restoreDB != "" {
			return authorization.ConvertDatabase(context.Background(), *restoreDB, *origin, true)
		}
		return authorization.ConvertDatabase(context.Background(), *upgradeDB, *origin, false)
	}
	if flags.NArg() != 0 || (*generate && (*exportTrust || *verifyTrust != "")) || (!*generate && !*exportTrust && *verifyTrust == "") {
		return errors.New("choose -generate-key, -export-trust, -verify-trust, -upgrade-db or -restore-legacy-db; run chirp authorization -h")
	}
	if *generate {
		public, err := authorization.GenerateKeyFile(*keyFile)
		if err != nil {
			return err
		}
		_, err = fmt.Fprintln(output, base64.StdEncoding.EncodeToString(public))
		return err
	}
	key, err := authorization.ReadKeyFile(*keyFile)
	if err != nil {
		return err
	}
	defer clear(key)
	return manageTrust(key.Public().(ed25519.PublicKey), *verifyTrust, *exportTrust, output)
}
