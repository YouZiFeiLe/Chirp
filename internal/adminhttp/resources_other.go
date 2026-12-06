//go:build !linux && !darwin && !windows

package adminhttp

func freeSpace(string) *uint64 { return nil }
func processCPU() *int64       { return nil }
