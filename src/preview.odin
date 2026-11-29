package app

import "core:fmt"
import "core:os"
import "core:strings"

// A live stream's preview, when the mouse rests on its card: muted, its lowest
// quality, played by a second mpv of its own over the card's thumbnail once
// its first frame is in (Layout.previews_off turns it off). Streamlink finds
// the stream's address; mpv plays it directly, with no audio at all.

PREVIEW_DELAY_MS :: 500

Preview :: struct {
	player:      Player,
	// The player exists (made on first use), or couldn't be made.
	ready:       bool,
	failed:      bool,
	// The channel under the mouse, and since when (Assets.now_ms). Owned.
	hovered:     string,
	since:       int,
	// The channel being looked up or played. Owned.
	channel:     string,
	request:     int,
	playing:     bool,
	// A frame is in to show, over the thumbnail.
	has_frame:   bool,
	// The thumbnail's size in pixels when last drawn, for preview_prepare.
	size:        [2]i32,
}

preview_destroy :: proc(p: ^Preview) {
	if p.ready {
		player_destroy(&p.player)
	}
	delete(p.hovered)
	delete(p.channel)
}

// Over `thumb`, the preview of `channel`, whose card the mouse is on: started
// once it's rested there for PREVIEW_DELAY_MS, drawn once a frame is in.
preview_draw :: proc(app: ^App, channel: string, thumb: Rect) {
	p := &app.preview
	a := &app.assets
	if app.layout.previews_off || p.failed {
		return
	}
	if channel != p.hovered {
		preview_stop(app)
		delete(p.hovered)
		p.hovered = strings.clone(channel)
		p.since = a.now_ms
	}
	if left := p.since + PREVIEW_DELAY_MS - a.now_ms; left > 0 {
		if a.next_frame_ms < 0 || left < a.next_frame_ms {
			a.next_frame_ms = left
		}
		return
	}
	if p.channel != channel {
		delete(p.channel)
		p.channel = strings.clone(channel)
		p.request += 1
		jobs_add(
			&a.jobs,
			run_preview_job,
			Preview_Job {
				channel = strings.clone(channel),
				request = p.request,
				client_id = strings.clone(app.client_id),
				token = strings.clone(app.auth.access_token if app.signed_in else ""),
			},
		)
		return
	}
	if !p.playing || !p.has_frame {
		return
	}
	p.size = {i32(thumb.w), i32(thumb.h)}
	// Rendered before the frame's drawing (preview_prepare), as mpv's drawing
	// would upset the renderer's mid-frame.
	if p.player.target_size == p.size {
		draw_image(&a.renderer, p.player.texture, thumb)
	} else {
		// The next frame renders it at this size.
		a.next_frame_ms = 0
	}
}

// Before drawing the frame: mpv's current picture into the preview's texture,
// at the size the card had.
preview_prepare :: proc(app: ^App) {
	p := &app.preview
	if !p.ready || !p.playing || !p.has_frame || p.size.x <= 0 || p.size.y <= 0 {
		return
	}
	if p.size != p.player.target_size {
		player_resize(&p.player, p.size)
	} else {
		player_render(&p.player)
	}
}

// The mouse is on no card: any preview stops.
preview_unhover :: proc(app: ^App) {
	p := &app.preview
	if p.hovered == "" && p.channel == "" {
		return
	}
	preview_stop(app)
	delete(p.hovered)
	p.hovered = ""
}

// Stops what's playing, and any lookup under way (its answer is ignored).
preview_stop :: proc(app: ^App) {
	p := &app.preview
	if p.playing {
		player_command(&p.player, {"stop"})
		player_clear(&p.player)
	}
	p.playing = false
	p.has_frame = false
	delete(p.channel)
	p.channel = ""
	p.request += 1
}

Preview_Job :: struct {
	channel, client_id, token: string,
	request:                   int,
	url:                       string,
	ok:                        bool,
}

destroy_preview_job :: proc(p: ^Preview_Job) {
	delete(p.channel)
	delete(p.client_id)
	delete(p.token)
	delete(p.url)
}

@(private = "file")
run_preview_job :: proc(job: ^Job) {
	p := &job.payload.(Preview_Job)
	p.url, p.ok = preview_url(p.channel, p.client_id, p.token)
}

// The address of `channel`'s lowest quality, in H.264. Blocks: for a job.
@(private = "file")
preview_url :: proc(channel, client_id, token: string) -> (url: string, ok: bool) {
	command := make([dynamic]string, context.temp_allocator)
	append(&command, streamlink_program(), "--stream-url", "--loglevel", "error", "--twitch-supported-codecs", "h264")
	if token != "" {
		config := write_streamlink_config(client_id, token) or_return
		append(&command, "--config", config)
	}
	append(&command, fmt.tprintf("https://twitch.tv/%s", channel), "160p,360p,worst")
	state, stdout, _, err := os.process_exec({command = command[:]}, context.temp_allocator)
	if err != nil || state.exit_code != 0 {
		return "", false
	}
	out := strings.trim_space(string(stdout))
	if !strings.has_prefix(out, "https://") {
		return "", false
	}
	return strings.clone(out), true
}

finish_preview_job :: proc(app: ^App, job: ^Preview_Job) {
	p := &app.preview
	if job.request != p.request || app.screen != .Browse || !job.ok {
		return
	}
	if !p.ready {
		if player_init(&p.player) != .None {
			p.failed = true
			return
		}
		p.ready = true
	}
	player_load_silent(&p.player, job.url)
	p.playing = true
	p.has_frame = false
}

// mpv has events for the preview's player: handled, so its queue empties.
preview_events :: proc(app: ^App) {
	if app.preview.ready {
		_ = player_handle_events(&app.preview.player)
	}
}

// A new frame from the preview's player: drawn, once there's one.
preview_frame :: proc(app: ^App) -> (redraw: bool) {
	p := &app.preview
	if !p.ready || !p.playing {
		return false
	}
	if player_wants_redraw(&p.player) {
		p.has_frame = true
		return app.screen == .Browse
	}
	return false
}
