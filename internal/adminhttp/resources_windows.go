package adminhttp

import "golang.org/x/sys/windows"

func freeSpace(path string) *uint64 {
	if path == "" {
		return nil
	}
	p, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return nil
	}
	var n uint64
	if windows.GetDiskFreeSpaceEx(p, &n, nil, nil) != nil {
		return nil
	}
	return &n
}

func processCPU() *int64 {
	var created, exited, kernel, user windows.Filetime
	if windows.GetProcessTimes(windows.CurrentProcess(), &created, &exited, &kernel, &user) != nil {
		return nil
	}
	ticks := func(f windows.Filetime) int64 { return int64(f.HighDateTime)<<32 | int64(f.LowDateTime) }
	ms := (ticks(kernel) + ticks(user)) / 10000
	return &ms
}
