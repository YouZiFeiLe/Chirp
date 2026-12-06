//go:build linux || darwin

package adminhttp

import "golang.org/x/sys/unix"

func freeSpace(path string) *uint64 {
	var fs unix.Statfs_t
	if unix.Statfs(path, &fs) != nil {
		return nil
	}
	n := uint64(fs.Bavail) * uint64(fs.Bsize)
	return &n
}

func processCPU() *int64 {
	var usage unix.Rusage
	if unix.Getrusage(unix.RUSAGE_SELF, &usage) != nil {
		return nil
	}
	ms := (usage.Utime.Nano() + usage.Stime.Nano()) / 1e6
	return &ms
}
