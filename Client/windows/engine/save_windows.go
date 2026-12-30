//go:build windows

package main

import (
	"os"
	"syscall"

	"golang.org/x/sys/windows"
)

func openUpload(path string, info os.FileInfo) (*os.File, error) {
	attrs := info.Sys().(*syscall.Win32FileAttributeData)
	if attrs.FileAttributes&windows.FILE_ATTRIBUTE_TEMPORARY == 0 {
		return os.Open(path)
	}
	// The composer keeps pasted PNGs open with DeleteOnClose. Allow that
	// handle to close after sendFile replies, while encryption is still reading.
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return nil, err
	}
	h, err := windows.CreateFile(name, windows.GENERIC_READ,
		windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE,
		nil, windows.OPEN_EXISTING, windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		return nil, err
	}
	return os.NewFile(uintptr(h), path), nil
}

func markDownload(tmp string) error {
	return os.WriteFile(tmp+":Zone.Identifier", []byte("[ZoneTransfer]\r\nZoneId=3\r\n"), 0600)
}

// Do not replace an existing file, including one created during decoding.
func publishDownload(tmp, path string) error {
	a, e := windows.UTF16PtrFromString(tmp)
	if e != nil {
		return e
	}
	b, e := windows.UTF16PtrFromString(path)
	if e != nil {
		return e
	}
	return windows.MoveFile(a, b)
}
