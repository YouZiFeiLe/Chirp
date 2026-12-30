//go:build darwin && cgo && chirp_native

package main

import "os"

func openUpload(path string, _ os.FileInfo) (*os.File, error) { return os.Open(path) }

func markDownload(string) error              { return nil }
func publishDownload(tmp, path string) error { return os.Link(tmp, path) }
