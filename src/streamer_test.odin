package app

import "core:testing"

@(test)
streaming_apps_are_known_by_name :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for name in ([]string{"obs", "obs\n", "OBS", "obs64.exe", "OBS64.EXE", "obs32.exe", "Streamlabs OBS.exe", "Streamlabs Desktop.exe"}) {
		testing.expectf(t, streaming_app_name(name), "%q should be a streaming app", name)
	}
	for name in ([]string{"", "obsidian", "jobs", "obs-ffmpeg-mux", "lurker"}) {
		testing.expectf(t, !streaming_app_name(name), "%q shouldn't be", name)
	}
}

@(test)
streamer_mode_is_saved_and_followed :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App
	defer layout_destroy(&app.layout)
	testing.expect(t, !streamer_active(&app))
	app.layout.streamer_mode = .On
	testing.expect(t, streamer_active(&app))
	app.layout.streamer_mode = .Obs
	testing.expect(t, !streamer_active(&app))
	app.streamer.obs_running = true
	testing.expect(t, streamer_active(&app))

	l: Layout
	defer layout_destroy(&l)
	parse_layout(transmute([]byte)string(`{"streamer_mode":"Obs"}`), &l)
	testing.expect_value(t, l.streamer_mode, Streamer_Mode.Obs)
	m: Layout
	defer layout_destroy(&m)
	parse_layout(transmute([]byte)string(`{"streamer_mode":"nonsense"}`), &m)
	testing.expect_value(t, m.streamer_mode, Streamer_Mode.Off)
}

// Whispers during streamer mode aren't shown or marked seen, so they show once
// it's off; each is noted only once.
@(test)
whispers_wait_for_streamer_mode :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App
	defer whispers_destroy(&app.whispers)
	app.layout.streamer_mode = .On
	job := Whispers_Job{}
	defer delete(job.whispers)
	append(&job.whispers, Whisper{id = "w1", name = "Friend", text = "hi"})
	finish_whispers_job(&app, &job)
	testing.expect(t, "w1" not_in app.whispers.seen)
	testing.expect(t, "w1" in app.whispers.held)
	app.layout.streamer_mode = .Off
	finish_whispers_job(&app, &job)
	testing.expect(t, "w1" in app.whispers.seen)
}
