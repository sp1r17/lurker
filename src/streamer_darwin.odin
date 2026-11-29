package app

import "core:path/filepath"
import "core:sys/darwin"
import "core:sys/posix"

in_flatpak :: proc() -> bool {
	return false
}

// Whether a streaming app is running, by each process's executable name. Blocks:
// for a job.
streaming_app_running :: proc() -> bool {
	pids: [4096]i32
	n := darwin.proc_listallpids(&pids[0], size_of(pids))
	if n <= 0 {
		return false
	}
	path: [1024]u8
	for pid in pids[:min(int(n), len(pids))] {
		length := darwin.proc_pidpath(posix.pid_t(pid), &path[0], len(path))
		if length > 0 && streaming_app_name(filepath.base(string(path[:length]))) {
			return true
		}
	}
	return false
}
