package app

import "core:strings"

// Streamer mode: while it's on, whispers, link previews, mention sounds and
// the account's details stay off screen (and off the stream's audio). It's on,
// off, or on while OBS (or Streamlabs) runs, where Lurker can see other
// programs: not from inside the Flatpak's sandbox.

Streamer_Mode :: enum {
	Off,
	On,
	Obs,
}

STREAMER_MODE_LABELS :: [Streamer_Mode]string {
	.Off = "Off",
	.On  = "On",
	.Obs = "While OBS is running",
}

// How often to look for OBS.
STREAMER_CHECK_MS :: 5_000

Streamer :: struct {
	// OBS was running at the last look, which is under way while `pending`.
	obs_running: bool,
	pending:     bool,
	next_at:     int,
}

// Whether streamer mode is on now.
streamer_active :: proc(app: ^App) -> bool {
	switch app.layout.streamer_mode {
	case .Off:
		return false
	case .On:
		return true
	case .Obs:
		return app.streamer.obs_running
	}
	return false
}

// Whether Lurker can tell OBS is running: not in the Flatpak, whose sandbox
// shows it only its own processes.
streamer_detection_available :: proc() -> bool {
	when ODIN_OS == .Linux {
		return !in_flatpak()
	}
	return true
}

// Looks for OBS when it's time, while that's what turns streamer mode on.
// Returns ms until it's next due, for the main loop's wait.
streamer_tick :: proc(app: ^App) -> (wait_ms: int) {
	s := &app.streamer
	if app.layout.streamer_mode != .Obs || !streamer_detection_available() {
		s.obs_running = false
		return -1
	}
	if s.pending {
		return -1
	}
	now := app.assets.now_ms
	if now < s.next_at {
		return s.next_at - now
	}
	s.pending = true
	s.next_at = now + STREAMER_CHECK_MS
	jobs_add(&app.assets.jobs, run_streamer_job, Streamer_Job{})
	return STREAMER_CHECK_MS
}

Streamer_Job :: struct {
	running: bool,
}

@(private = "file")
run_streamer_job :: proc(job: ^Job) {
	p := &job.payload.(Streamer_Job)
	p.running = streaming_app_running()
}

finish_streamer_job :: proc(app: ^App, p: ^Streamer_Job) {
	app.streamer.pending = false
	app.streamer.obs_running = p.running
}

// Whether a process name ("obs64.exe", "OBS", "obs") is a streaming app's.
streaming_app_name :: proc(name: string) -> bool {
	lower := strings.to_lower(strings.trim_space(name), context.temp_allocator)
	switch lower {
	case "obs", "obs64.exe", "obs32.exe", "obs.exe", "streamlabs obs.exe", "streamlabs desktop.exe":
		return true
	}
	return false
}

// Flips streamer mode from the quality menu: off when it's on (however it
// got on), on when it's off.
streamer_toggle :: proc(app: ^App) {
	app.layout.streamer_mode = .Off if streamer_active(app) else .On
	layout_save(&app.layout)
}
