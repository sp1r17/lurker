package app

import "core:log"
import "core:strings"

// Multistream: up to MAX_EXTRAS live streams beside the one being watched, each
// with a player and a streamlink of its own. The one being watched (App.player,
// Watch) is the one heard, and has everything else: the chat, rewinding, stats.
// The extras are only watched: muted, though their sound is decoded, so that
// switching to one needn't load it again.

MAX_EXTRAS :: 3
// What the extras play in (or Source, where there's no 480p): they're small, and
// each one is decoded and downloaded too.
EXTRA_QUALITY :: Quality{kind = .Video, height = 480, fps = 30}

Extra_Stream :: struct {
	// Made on first use, and kept for the next stream here.
	player:     Player,
	ready:      bool,
	// "" when there's no stream here. Owned.
	channel:    string,
	streamlink: Streamlink,
	// As Watch's.
	signed:     bool,
	status:     Stream_Status,
	new_frame:  bool,
	started_at: int,
	ended_at:   int,
	// Where it is, in pixels, as laid out last.
	rect:       Rect,
}

Multi :: struct {
	extras: [MAX_EXTRAS]Extra_Stream,
}

// Must be called with the window's OpenGL context current.
multi_destroy :: proc(m: ^Multi) {
	for &x in m.extras {
		streamlink_stop(&x.streamlink)
		if x.ready {
			player_destroy(&x.player)
		}
		delete(x.channel)
	}
	m^ = {}
}

// How many extras there are.
multi_count :: proc(m: ^Multi) -> (n: int) {
	for x in m.extras {
		if x.channel != "" {
			n += 1
		}
	}
	return
}

// Where `channel` could go: the first free place, beside a live stream, if it
// isn't playing already; nil otherwise.
multi_place :: proc(app: ^App, channel: string) -> ^Extra_Stream {
	if app.screen != .Watch || app.watch.playing_vod || channel == "" || strings.equal_fold(channel, app.watch.channel) {
		return nil
	}
	free: ^Extra_Stream
	for &x in app.multi.extras {
		if x.channel == "" {
			if free == nil {
				free = &x
			}
		} else if strings.equal_fold(channel, x.channel) {
			return nil
		}
	}
	return free
}

// Plays `channel` beside the stream being watched. False if it can't be added
// (multi_place), or there's no player for it.
multi_add :: proc(app: ^App, channel: string) -> bool {
	x := multi_place(app, channel)
	if x == nil {
		return false
	}
	if !x.ready {
		if err := player_init(&x.player); err != .None {
			log.warnf("multistream: no player for another stream (%v)", err)
			return false
		}
		x.ready = true
		// Before anything is loaded, so it's never heard.
		player_command(&x.player, {"set", "mute", "yes"})
	}
	x.channel = strings.clone(channel)
	extra_start(app, x, signed = app.signed_in)
	return true
}

// Stops an extra, and frees its place.
multi_remove :: proc(x: ^Extra_Stream) {
	if x.channel == "" {
		return
	}
	player_command(&x.player, {"stop"})
	streamlink_stop(&x.streamlink)
	// So the next one here doesn't start on this one's last frame.
	player_clear(&x.player)
	delete(x.channel)
	x^ = {
		player = x.player,
		ready  = x.ready,
	}
}

// Stops every extra.
multi_stop :: proc(app: ^App) {
	for &x in app.multi.extras {
		multi_remove(&x)
	}
}

@(private = "file")
extra_start :: proc(app: ^App, x: ^Extra_Stream, signed: bool) {
	x.status = .Starting
	x.signed = signed
	x.started_at = app.assets.now_ms
	x.ended_at = 0
	s: Streamlink
	ok: bool
	if signed {
		s, ok = streamlink_start(x.channel, EXTRA_QUALITY, {}, false, app.client_id, app.auth.access_token)
	} else {
		s, ok = streamlink_start(x.channel, EXTRA_QUALITY, {}, false)
	}
	if !ok {
		x.status = .Failed
		return
	}
	x.streamlink = s
	player_load_extra(&x.player, streamlink_url(&x.streamlink))
}

// Handles an event from an extra's player: false if it isn't one.
multi_event :: proc(app: ^App, type: u32, redraw: ^bool) -> bool {
	for &x in app.multi.extras {
		if !x.ready {
			continue
		}
		switch type {
		case x.player.events_event:
			events := player_handle_events(&x.player)
			if x.channel == "" {
				return true
			}
			if .Playing in events && x.status == .Starting {
				x.status = .Playing
				x.new_frame = true
				redraw^ = true
			}
			if .Ended in events && x.ended_at == 0 {
				x.ended_at = max(app.assets.now_ms, 1)
				extra_ended(app, &x)
				redraw^ = true
			}
			return true
		case x.player.redraw_event:
			if player_wants_redraw(&x.player) && x.channel != "" {
				x.new_frame = true
				redraw^ ||= showing(app) == .Watch
			}
			return true
		}
	}
	return false
}

// After an extra's player reaches the stream's end, as watch_stream_ended: says
// why once streamlink has exited. False while it's still running.
@(private = "file")
extra_ended :: proc(app: ^App, x: ^Extra_Stream) -> bool {
	outcome, done := streamlink_outcome(&x.streamlink)
	when STREAMLINK_SERVES_HTTP {
		if !done && x.status == .Starting && app.assets.now_ms - x.started_at < STREAMLINK_HTTP_WAIT_MS {
			// mpv got there before streamlink's server was up: try again shortly.
			if app.assets.now_ms - x.ended_at < STREAMLINK_HTTP_RETRY_MS {
				return false
			}
			x.ended_at = 0
			player_load_extra(&x.player, streamlink_url(&x.streamlink))
			return true
		}
		if !done && x.status == .Playing {
			// The server outlives the broadcast; mpv reaching its end is the end.
			streamlink_stop(&x.streamlink)
			outcome, done = .Ended, true
		}
	}
	if !done {
		if app.assets.now_ms - x.ended_at < STREAMLINK_EXIT_WAIT_MS {
			return false
		}
		// Still running: mpv gave up on the stream, not streamlink.
		streamlink_stop(&x.streamlink)
		outcome = .Streamlink_Failed
	}
	x.ended_at = 0
	switch outcome {
	case .None, .Ended:
		x.status = .Ended
	case .Offline:
		x.status = .Offline
	case .Streamlink_Failed:
		if x.signed && x.status == .Starting {
			// As for watching: without the sign-in beats not at all.
			log.warn("multistream: streamlink failed with the sign-in; trying without it")
			extra_start(app, x, signed = false)
		} else {
			x.status = .Failed
		}
	}
	return true
}

// Checks on extras whose streamlink is still exiting. Returns ms until the next
// check, for the main loop's wait.
multi_tick :: proc(app: ^App) -> (wait_ms: int) {
	wait_ms = -1
	for &x in app.multi.extras {
		if x.ended_at == 0 {
			continue
		}
		if extra_ended(app, &x) {
			return 0
		}
		wait_ms = STREAM_END_POLL_MS
	}
	return
}

// Where `n` streams go in `area`, the one being watched first: two side by side,
// three or four in two rows.
multi_grid :: proc(area: Rect, n: int) -> (rects: [MAX_EXTRAS + 1]Rect) {
	columns := 1 if n <= 1 else 2
	rows := 1 if n <= 2 else 2
	w, h := area.w / f32(columns), area.h / f32(rows)
	for i in 0 ..< min(n, len(rects)) {
		rects[i] = {area.x + f32(i % columns) * w, area.y + f32(i / columns) * h, w, h}
	}
	return
}

// Lays out the streams in `area`, and returns where the one being watched goes.
multi_layout :: proc(m: ^Multi, area: Rect) -> (main: Rect) {
	rects := multi_grid(area, 1 + multi_count(m))
	next := 1
	for &x in m.extras {
		x.rect = {}
		if x.channel != "" {
			x.rect = rects[next]
			next += 1
		}
	}
	return rects[0]
}

// Before drawing the frame: the extras' new pictures into their textures, as
// watch_prepare does for the stream being watched.
multi_prepare :: proc(app: ^App) {
	for &x in app.multi.extras {
		size := [2]i32{i32(x.rect.w), i32(x.rect.h)}
		if x.channel == "" || size.x <= 0 || size.y <= 0 {
			continue
		}
		if size != x.player.target_size {
			player_resize(&x.player, size)
		} else if x.new_frame {
			player_render(&x.player)
		}
		x.new_frame = false
	}
}

// The extras' pictures, or why there's none.
draw_extras :: proc(app: ^App) {
	r := &app.assets.renderer
	for &x in app.multi.extras {
		if x.channel == "" || x.rect.w <= 0 {
			continue
		}
		label: string
		switch x.status {
		case .Playing:
			draw_image(r, x.player.texture, x.rect)
			continue
		case .Starting:
			label = "Loading"
		case .Offline:
			label = "Offline"
		case .Ended:
			label = "Ended"
		case .Failed:
			label = "Couldn't play it"
		}
		size := BROWSE_CARD_TEXT_SIZE * app.scale
		text := strings.concatenate({x.channel, " · ", label}, context.temp_allocator)
		draw_centered(r, .Regular, size, x.rect, fit_text(r, .Regular, size, text, x.rect.w), BROWSE_DIM_TEXT)
	}
}

// After the window's buffers are swapped: tells the extras' players, as the
// main one is told.
multi_report_swap :: proc(m: ^Multi) {
	for &x in m.extras {
		if x.ready {
			player_report_swap(&x.player)
		}
	}
}
