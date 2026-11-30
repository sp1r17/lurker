package app

import "core:os"
import "core:strings"

// Whether the app runs in the Flatpak's sandbox.
in_flatpak :: proc() -> bool {
	return os.get_env("FLATPAK_ID", context.temp_allocator) != ""
}

// Whether a streaming app is running, by each process's name in /proc. Blocks:
// for a job.
streaming_app_running :: proc() -> bool {
	entries, err := os.read_all_directory_by_path("/proc", context.temp_allocator)
	if err != nil {
		return false
	}
	for e in entries {
		if len(e.name) == 0 || e.name[0] < '0' || e.name[0] > '9' {
			continue
		}
		path := strings.concatenate({"/proc/", e.name, "/comm"}, context.temp_allocator)
		if comm, read_err := os.read_entire_file(path, context.temp_allocator); read_err == nil && streaming_app_name(string(comm)) {
			return true
		}
	}
	return false
}
