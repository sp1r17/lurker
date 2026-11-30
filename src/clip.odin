package app

import "core:encoding/endian"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"

// Saving the last minute of a live stream (V), up to what's on screen, from what
// mpv keeps of it for rewinding (live_rewind.odin): as it came, without encoding
// it again, into an MP4 beside the screenshots. Less when less is kept.

CLIP_SECONDS :: 60.0
// Shorter than this isn't worth saving: the stream has only just started.
CLIP_MIN_SECONDS :: 2.0

// The clip mpv is writing.
Clip :: struct {
	// Where; "" for none. Owned.
	path:    string,
	seconds: int,
}

// Checks the clip mpv has written.
Clip_Job :: struct {
	// Owned.
	path:    string,
	seconds: int,
	saved:   bool,
}

destroy_clip_job :: proc(p: ^Clip_Job) {
	delete(p.path)
}

// The stretch to save with the video at `position`. False when there's too
// little.
clip_range :: proc(position: f64, cache: Player_Cache) -> (start, end: f64, ok: bool) {
	if !cache.known {
		return 0, 0, false
	}
	// mpv adds what's left up to the next keyframe, or of the stream so far.
	end = min(position, cache.end)
	start = max(end - CLIP_SECONDS, cache.start)
	return start, end, end - start >= CLIP_MIN_SECONDS
}

// Saves the last minute of the live stream; the notice says how it went.
watch_save_clip :: proc(app: ^App) {
	w := &app.watch
	// One at a time: mpv gives up on one when asked for the next.
	if w.playing_vod || w.status != .Playing || app.clip.path != "" {
		return
	}
	position, has_position := player_position(&app.player)
	start, end, enough := clip_range(position, app.player.cache)
	if !has_position || !enough {
		save_done(app, .Clip_Too_Short)
		return
	}
	path, ok := save_path(w.channel, "mp4")
	if !ok || !player_dump(&app.player, start, end, path) {
		save_done(app, .Clip_Failed)
		return
	}
	app.clip = {strings.clone(path), int(end - start + 0.5)}
}

// mpv is done with the clip, even if the stream has been left since. Whether it
// worked is told by the file: mpv says so with the disk full too.
clip_written :: proc(app: ^App) {
	if app.clip.path == "" {
		return
	}
	jobs_add(&app.assets.jobs, run_clip_job, Clip_Job{path = app.clip.path, seconds = app.clip.seconds})
	app.clip = {}
}

@(private = "file")
run_clip_job :: proc(job: ^Job) {
	p := &job.payload.(Clip_Job)
	p.saved = mp4_complete(p.path)
	if !p.saved {
		// Without its path, which has the channel in it.
		log.warn("the clip wasn't written whole (is the disk full?): removing it")
		_ = os.remove(p.path)
	}
}

finish_clip_job :: proc(app: ^App, p: ^Clip_Job) {
	if p.saved {
		app.watch.clip_seconds = p.seconds
	}
	save_done(app, .Clip if p.saved else .Clip_Failed)
}

// Whether the MP4 at `path` was written to its end: its boxes fill the file
// exactly, and its index (moov), which comes last, is one of them. Reads only
// their headers.
mp4_complete :: proc(path: string) -> bool {
	f, err := os.open(path)
	if err != nil {
		return false
	}
	defer os.close(f)
	size, size_err := os.file_size(f)
	if size_err != nil {
		return false
	}
	has_index := false
	at: i64 = 0
	for at < size {
		header: [16]byte
		n, _ := os.read_at(f, header[:], at)
		if n < 8 {
			return false
		}
		length := i64(endian.get_u32(header[:4], .Big) or_else 0)
		smallest: i64 = 8
		if length == 1 && n == 16 {
			// A 64-bit size after the type.
			length = i64(endian.get_u64(header[8:], .Big) or_else 0)
			smallest = 16
		}
		if length < smallest || length > size - at {
			return false
		}
		if string(header[4:8]) == "moov" {
			has_index = true
		}
		at += length
	}
	return has_index
}

// What the notice says after saving a clip. Allocated with the temp allocator.
clip_saved_label :: proc(seconds: int, folder: string) -> string {
	if seconds >= int(CLIP_SECONDS) {
		return fmt.tprintf("Last minute saved in %s", folder)
	}
	return fmt.tprintf("Last %d seconds saved in %s", seconds, folder)
}
