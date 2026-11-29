package app

import win "core:sys/windows"
import "core:unicode/utf16"

in_flatpak :: proc() -> bool {
	return false
}

// Whether a streaming app is running, from a snapshot of the processes. Blocks:
// for a job.
streaming_app_running :: proc() -> bool {
	snapshot := win.CreateToolhelp32Snapshot(win.TH32CS_SNAPPROCESS, 0)
	if snapshot == win.INVALID_HANDLE_VALUE {
		return false
	}
	defer win.CloseHandle(snapshot)
	entry := win.PROCESSENTRY32W {
		dwSize = size_of(win.PROCESSENTRY32W),
	}
	for ok := win.Process32FirstW(snapshot, &entry); ok; ok = win.Process32NextW(snapshot, &entry) {
		name: [len(entry.szExeFile) * 4]u8
		length := 0
		for length < len(entry.szExeFile) && entry.szExeFile[length] != 0 {
			length += 1
		}
		n := utf16.decode_to_utf8(name[:], entry.szExeFile[:length])
		if streaming_app_name(string(name[:n])) {
			return true
		}
	}
	return false
}
