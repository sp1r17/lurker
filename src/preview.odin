package app

import "core:fmt"
import "core:log"
import "mpv"
import "core:strings"

// A live stream's preview, when the mouse rests on its card: muted, its lowest
// quality, played by a second mpv of its own over the card's thumbnail once
// its first frame is in (Layout.previews_off turns it off). A streamlink of its
// own fetches the stream, as for watching; mpv plays what it hands over, with
// no audio at all. (mpv fetching from Twitch's edge itself failed on some
// machines: "tls: Error decoding the received TLS packet".)

PREVIEW_DELAY_MS :: 500
// Fresh tries when a preview ends before its first frame.
PREVIEW_RETRIES :: 1
// How long a preview has to show its first frame before it counts as failed:
// streamlink takes a few seconds to start, and a stream can stall.
PREVIEW_START_MS :: 10_000

Preview :: struct {
	player:      Player,
	// The player exists (made on first use), or couldn't be made.
	ready:       bool,
	failed:      bool,
	// The channel under the mouse, and since when (Assets.now_ms). Owned.
	hovered:     string,
	since:       int,
	// The channel being played, and the streamlink fetching it. Owned.
	channel:     string,
	streamlink:  Streamlink,
	playing:     bool,
	// A frame is in to show, over the thumbnail; and it's been drawn there.
	has_frame:   bool,
	drawn:       bool,
	// Tries made again for this channel, and when the one playing started
	// (Assets.now_ms).
	retries:     int,
	started_at:  int,
	// The thumbnail's size in pixels when last drawn, for preview_prepare.
	size:        [2]i32,
}

preview_destroy :: proc(p: ^Preview) {
	if p.streamlink.running {
		streamlink_stop(&p.streamlink)
	}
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
		p.retries = 0
		log.debugf("preview of %s: starting", log_private(channel))
		preview_start(app)
		return
	}
	if p.playing && !p.has_frame {
		// No frame in time: as if it had ended (preview_failed).
		if left := p.started_at + PREVIEW_START_MS - a.now_ms; left > 0 {
			if a.next_frame_ms < 0 || left < a.next_frame_ms {
				a.next_frame_ms = left
			}
		} else {
			log.warnf("preview of %s: no picture after %d s", log_private(p.channel), PREVIEW_START_MS / 1000)
			preview_failed(app)
		}
		return
	}
	if !p.playing {
		return
	}
	p.size = {i32(thumb.w), i32(thumb.h)}
	// Rendered before the frame's drawing (preview_prepare), as mpv's drawing
	// would upset the renderer's mid-frame.
	if p.player.target_size == p.size {
		if !p.drawn {
			log.debugf("preview of %s: shown, %d × %d", log_private(p.channel), p.size.x, p.size.y)
			p.drawn = true
		}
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

// Starts streamlink on p.channel, and the preview's player on what it sends.
@(private = "file")
preview_start :: proc(app: ^App) {
	p := &app.preview
	if !p.ready {
		if err := player_init(&p.player); err != .None {
			log.warnf("preview: no player of its own (%v); previews are off", err)
			p.failed = true
			return
		}
		// Its warnings too, which say why a picture doesn't come (decoding,
		// drawing).
		mpv.request_log_messages(p.player.handle, "warn")
		p.ready = true
	}
	command := make([dynamic]string, context.temp_allocator)
	// Six segments behind live rather than streamlink's three: more in hand from
	// the start, so a late segment doesn't empty mpv's buffer. Over 4 minutes it
	// never ran dry; with three it did within 7 s.
	append(&command, streamlink_program(), "--loglevel", "error", "--twitch-supported-codecs", "h264", "--hls-live-edge", "6")
	if app.signed_in {
		if config, ok := write_streamlink_config(app.client_id, app.auth.access_token); ok {
			append(&command, "--config", config)
		}
	}
	output, output_ok := stream_output_args(&command)
	if !output_ok {
		return
	}
	append(&command, fmt.tprintf("https://twitch.tv/%s", p.channel), "160p,360p,worst")
	streamlink, started := streamlink_spawn(command[:], output)
	if !started {
		log.warnf("preview of %s: streamlink didn't start", log_private(p.channel))
		return
	}
	p.streamlink = streamlink
	player_load_silent(&p.player, streamlink_url(&p.streamlink))
	p.playing = true
	p.has_frame = false
	p.started_at = app.assets.now_ms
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

// Stops what's playing, and its streamlink.
preview_stop :: proc(app: ^App) {
	p := &app.preview
	preview_halt(p)
	delete(p.channel)
	p.channel = ""
}

@(private = "file")
preview_halt :: proc(p: ^Preview) {
	if p.playing {
		player_command(&p.player, {"stop"})
		player_clear(&p.player)
	}
	if p.streamlink.running {
		streamlink_stop(&p.streamlink)
	}
	p.playing = false
	p.has_frame = false
	p.drawn = false
}

// mpv has events for the preview's player: handled, so its queue empties. One
// that ends before showing anything is tried again with a fresh address; one
// that ends after (the stream went offline) just stops.
preview_events :: proc(app: ^App) {
	p := &app.preview
	if !p.ready {
		return
	}
	events := player_handle_events(&p.player)
	if .Ended in events && p.playing {
		log.warnf("preview of %s: ended%s", log_private(p.channel), "" if p.has_frame else " before its first picture")
		preview_failed(app)
	}
}

// The preview stopped, or never showed a frame: tried again with a fresh
// address if it never showed one and there are tries left; otherwise the
// thumbnail stays.
@(private = "file")
preview_failed :: proc(app: ^App) {
	p := &app.preview
	shown := p.has_frame
	preview_halt(p)
	if !shown && p.retries < PREVIEW_RETRIES && p.channel != "" && p.channel == p.hovered {
		p.retries += 1
		preview_start(app)
	}
}

// A new frame from the preview's player: drawn, once there's one.
preview_frame :: proc(app: ^App) -> (redraw: bool) {
	p := &app.preview
	if !p.ready || !p.playing {
		return false
	}
	if player_wants_redraw(&p.player) {
		if !p.has_frame {
			log.debugf("preview of %s: first picture", log_private(p.channel))
		}
		p.has_frame = true
		return showing(app) == .Browse
	}
	return false
}
