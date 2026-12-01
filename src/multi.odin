package app

import "core:log"
import "core:math"
import "core:strings"

// Multistream: up to MAX_EXTRAS live streams beside the one being watched, each
// with a player and a streamlink of its own. The one being watched (App.player,
// Watch) is the one heard, and has everything else: the chat, rewinding, stats.
// The extras are only watched: muted, though their sound is decoded.
//
// Switching to an extra (multi_switch) swaps the two players, with their
// streamlinks, so neither stream starts again: mpv's callbacks only know their
// player's event numbers, which go with it. Both then play as they were
// started: an extra in a low quality, with little kept to rewind. So a spare
// player starts the same stream again as it should be, unseen, and takes over
// once it has a picture (multi_spare_tick).

MAX_EXTRAS :: 3
// What the extras play in (or Source, where there's no 480p): they're small, and
// each one is decoded and downloaded too.
EXTRA_QUALITY :: Quality{kind = .Video, height = 480, fps = 30}

// How long what was being watched stays as it was, beside: switching back
// meanwhile needs nothing started again.
FULL_KEEP_MS :: 30_000
// How long to wait for the stream's renditions before replacing it without.
SPARE_QUALITIES_MS :: 10_000
// How long after a spare fails before trying another, and how long one has to
// show a picture (an ad can hold it up).
SPARE_RETRY_MS :: 30_000
SPARE_START_MS :: 60_000
// How often the spare is checked on.
SPARE_CHECK_MS :: 500

// How the streams are laid out (Layout.multi_view).
Multi_View :: enum {
	// All the same size.
	Grid,
	// The one being watched large, the others in a column at its right.
	Large,
}

// The most of the width that column takes.
MULTI_COLUMN_SHARE :: 0.25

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
	// As Watch's: it was being watched, until `full_at`. For the spare: it's for
	// the stream being watched.
	full:       bool,
	full_at:    int,
	// A picture has been drawn since it started playing.
	drawn:      bool,
	// Stopped while the mini player shows, to start again after.
	suspended:  bool,
	// Where it is, in pixels, as laid out last; and the × that removes it, from
	// the last draw (zero size when not shown).
	rect:       Rect,
	close:      Rect,
}

Multi :: struct {
	extras:         [MAX_EXTRAS]Extra_Stream,
	// Takes over from the player of the stream with its channel.
	spare:          Extra_Stream,
	// No spare is started before then, after one failed (Assets.now_ms).
	spare_retry_at: int,
}

// Every player but the main one, used or not.
@(private = "file")
multi_players :: proc(m: ^Multi) -> (all: [MAX_EXTRAS + 1]^Extra_Stream) {
	for &x, i in m.extras {
		all[i] = &x
	}
	all[MAX_EXTRAS] = &m.spare
	return
}

// Must be called with the window's OpenGL context current.
multi_destroy :: proc(m: ^Multi) {
	for x in multi_players(m) {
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
	if !extra_ready(x) {
		return false
	}
	x.channel = strings.clone(channel)
	extra_start(app, x, signed = app.signed_in)
	return true
}

// Makes the extra's player, if it has none.
@(private = "file")
extra_ready :: proc(x: ^Extra_Stream) -> bool {
	if x.ready {
		return true
	}
	if err := player_init(&x.player); err != .None {
		log.warnf("multistream: no player for another stream (%v)", err)
		return false
	}
	x.ready = true
	// Before anything is loaded, so it's never heard.
	player_set_behind(&x.player)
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

// Stops every extra, and the spare.
multi_stop :: proc(app: ^App) {
	for x in multi_players(&app.multi) {
		multi_remove(x)
	}
	app.multi.spare_retry_at = 0
}

// Stops the extras, keeping their places, as they aren't shown in the mini
// player; and the spare, which is never drawn there.
multi_suspend :: proc(app: ^App) {
	multi_remove(&app.multi.spare)
	for &x in app.multi.extras {
		if x.channel == "" {
			continue
		}
		player_command(&x.player, {"stop"})
		streamlink_stop(&x.streamlink)
		player_clear(&x.player)
		x.status = .Starting
		x.ended_at = 0
		x.full = false
		x.suspended = true
	}
}

// Starts the extras again, back from the mini player.
multi_resume :: proc(app: ^App) {
	for &x in app.multi.extras {
		if x.suspended {
			extra_start(app, &x, signed = app.signed_in)
		}
	}
}

// Makes extra `x` the stream being watched, with its sound and chat, and what
// was being watched an extra in its place; a video that was playing stops.
// False if there's no stream there.
multi_switch :: proc(app: ^App, x: ^Extra_Stream) -> bool {
	w := &app.watch
	if app.screen != .Watch || x.channel == "" || x == &app.multi.spare {
		return false
	}
	// Live again, while it's still the main one.
	live_seek_end(app)
	watched_note(app)
	// The spare was for how things were.
	multi_remove(&app.multi.spare)
	app.multi.spare_retry_at = 0

	was_video := w.playing_vod || w.vod_pending
	checking := w.retrying
	minimized, show_chat, overlay_hidden := w.minimized, w.show_chat, w.overlay_hidden
	old := Extra_Stream {
		player     = app.player,
		ready      = true,
		channel    = strings.clone(w.channel),
		streamlink = w.streamlink,
		signed     = w.signed_stream,
		status     = w.status,
		new_frame  = true,
		started_at = w.started_at,
		ended_at   = w.ended_at,
		full       = w.full,
		full_at    = app.assets.now_ms,
	}
	w.streamlink = {}
	watch_leave(app)

	next := x^
	x^ = old
	player_set_behind(&x.player)
	if was_video {
		multi_remove(x)
	} else if checking {
		// It had ended, and was only being checked for coming back.
		player_command(&x.player, {"stop"})
		streamlink_stop(&x.streamlink)
		x.status = .Ended
		x.ended_at = 0
	}

	app.player = next.player
	w^ = watch_new(app, next.channel)
	delete(next.channel)
	w.streamlink = next.streamlink
	w.signed_stream = next.signed
	w.status = next.status
	w.ended_at = next.ended_at
	w.full = next.full
	w.new_video_frame = true
	w.minimized, w.show_chat, w.overlay_hidden = minimized, show_chat, overlay_hidden
	// Its own, even if both were started at once: the channel points go by it.
	w.started_at = stream_started_now(app)
	w.controls_until = app.assets.now_ms + CONTROLS_START_MS
	apply_sound(app)
	qualities_request(app, strings.concatenate({"https://twitch.tv/", w.channel}, context.temp_allocator))
	history_add(&app.history, History_Entry{kind = .Live, id = w.channel, login = w.channel})
	watch_join(app, restore = true)
	#partial switch w.status {
	case .Ended:
		stream_retry_later(app)
		vod_lookup(app)
	case .Offline:
		vod_lookup(app)
	}
	return true
}

// Changes how the streams are laid out, and remembers it.
multi_set_view :: proc(app: ^App, view: Multi_View) {
	if view == app.layout.multi_view {
		return
	}
	app.layout.multi_view = view
	layout_save(&app.layout)
}

// Now, as Watch.started_at, but never the one it or the channel points have.
stream_started_now :: proc(app: ^App) -> int {
	now := app.assets.now_ms
	for now == app.watch.started_at || now == app.points.started_at {
		now += 1
	}
	return now
}

// What a spare is needed for: the stream being watched, if it isn't as it
// should be, or else an extra that was being watched a while ago. `main` is
// for the first, `x` for the second; neither for nothing. `wait_ms` is until
// that may change by itself, -1 for not.
multi_spare_next :: proc(app: ^App) -> (main: bool, x: ^Extra_Stream, wait_ms: int) {
	w := &app.watch
	now := app.assets.now_ms
	wait_ms = -1
	if !w.full && w.status == .Playing && !w.playing_vod {
		if renditions_known(w.qualities) || now - w.started_at >= SPARE_QUALITIES_MS {
			return true, nil, -1
		}
		return false, nil, SPARE_QUALITIES_MS - (now - w.started_at)
	}
	for &e in app.multi.extras {
		if e.channel == "" || !e.full || e.status != .Playing {
			continue
		}
		left := e.full_at + FULL_KEEP_MS - now
		if left <= 0 {
			return false, &e, -1
		}
		if wait_ms < 0 || left < wait_ms {
			wait_ms = left
		}
	}
	return false, nil, wait_ms
}

// The extra the spare is for; nil if that's the stream being watched, or gone.
@(private = "file")
spare_target :: proc(app: ^App) -> ^Extra_Stream {
	s := &app.multi.spare
	if s.channel == "" || s.full {
		return nil
	}
	for &x in app.multi.extras {
		if x.channel == s.channel && x.full && x.status == .Playing {
			return &x
		}
	}
	return nil
}

// Starts a spare when one's needed, and has it take over once it's ready.
// Returns ms until it's next due, for the main loop's wait.
multi_spare_tick :: proc(app: ^App) -> (wait_ms: int) {
	if showing(app) != .Watch {
		return -1
	}
	w := &app.watch
	m := &app.multi
	s := &m.spare
	now := app.assets.now_ms
	if s.channel == "" {
		main, x, wait := multi_spare_next(app)
		if !main && x == nil {
			return wait
		}
		if now < m.spare_retry_at {
			return m.spare_retry_at - now
		}
		if !extra_ready(s) {
			m.spare_retry_at = now + SPARE_RETRY_MS
			return SPARE_RETRY_MS
		}
		s.channel = strings.clone(w.channel if main else x.channel)
		s.full = main
		extra_start(app, s, signed = app.signed_in)
		return SPARE_CHECK_MS
	}

	target := spare_target(app)
	for_main := s.full && s.channel == w.channel && !w.full && w.status == .Playing && !w.playing_vod
	if !for_main && target == nil {
		// Switched, stopped or started again meanwhile.
		multi_remove(s)
		return 0
	}
	// Audio only has no picture to wait for.
	audio := s.full && quality_playing(watch_quality(app), w.qualities).kind == .Audio
	ready := s.status == .Playing && (s.drawn || audio)
	if (s.status != .Starting && s.status != .Playing) || (!ready && now - s.started_at >= SPARE_START_MS) {
		log.warnf("multistream: couldn't replace a stream (%v)", s.status)
		multi_remove(s)
		m.spare_retry_at = now + SPARE_RETRY_MS
		return SPARE_RETRY_MS
	}
	// Not while a clip is being written, which one of them may be doing; nor
	// while what's on screen isn't live.
	if !ready || app.clip.path != "" || (for_main && (w.rewind.behind || player_paused(&app.player))) {
		return SPARE_CHECK_MS
	}
	if for_main {
		spare_take_main(app)
	} else {
		player_set_behind(&s.player)
		target.player, s.player = s.player, target.player
		target.streamlink, s.streamlink = s.streamlink, target.streamlink
		target.signed = s.signed
		target.started_at = s.started_at
		target.ended_at = 0
		target.full = false
		target.new_frame = true
	}
	// With the player it took over from.
	player_set_behind(&s.player)
	multi_remove(s)
	return 0
}

@(private = "file")
spare_take_main :: proc(app: ^App) {
	w := &app.watch
	s := &app.multi.spare
	app.player, s.player = s.player, app.player
	w.streamlink, s.streamlink = s.streamlink, w.streamlink
	w.signed_stream = s.signed
	w.full = true
	w.ended_at = 0
	w.new_video_frame = true
	// Everything that went by the last one's positions.
	w.rewind = {}
	w.catch_up = {}
	buffering_reset(&w.buffering)
	latency_reset(&w.latency)
	started_at := stream_started_now(app)
	if app.points.started_at == w.started_at {
		// Still the same stream, for what's been watched of it.
		app.points.started_at = started_at
		app.points.last_pos = nil
	}
	w.started_at = started_at
	apply_sound(app)
}

@(private = "file")
extra_start :: proc(app: ^App, x: ^Extra_Stream, signed: bool) {
	x.status = .Starting
	x.signed = signed
	x.started_at = app.assets.now_ms
	x.ended_at = 0
	x.drawn = false
	x.suspended = false
	quality, renditions, low_latency := EXTRA_QUALITY, Renditions{}, false
	if x == &app.multi.spare && x.full {
		quality, renditions, low_latency = watch_quality(app), app.watch.qualities, app.layout.low_latency
	} else if x != &app.multi.spare {
		x.full = false
	}
	s: Streamlink
	ok: bool
	if signed {
		s, ok = streamlink_start(x.channel, quality, renditions, low_latency, app.client_id, app.auth.access_token)
	} else {
		s, ok = streamlink_start(x.channel, quality, renditions, low_latency)
	}
	if !ok {
		x.status = .Failed
		return
	}
	x.streamlink = s
	extra_load(app, x)
}

@(private = "file")
extra_load :: proc(app: ^App, x: ^Extra_Stream) {
	url := streamlink_url(&x.streamlink)
	if x.full {
		l := &app.layout
		player_load(&x.player, url, l.low_latency, l.latency_buffer_ms, l.video_enhancement)
	} else {
		player_load_extra(&x.player, url)
	}
}

// Handles an event from an extra's player: false if it isn't one.
multi_event :: proc(app: ^App, type: u32, redraw: ^bool) -> bool {
	for x in multi_players(&app.multi) {
		if !x.ready {
			continue
		}
		switch type {
		case x.player.events_event:
			events := player_handle_events(&x.player)
			if .Dumped in events {
				// A clip begun before switching away.
				clip_written(app)
			}
			if x.channel == "" || x.suspended {
				return true
			}
			if .Playing in events && x.status == .Starting {
				x.status = .Playing
				x.new_frame = true
				redraw^ = true
			}
			if .Ended in events && x.ended_at == 0 {
				x.ended_at = max(app.assets.now_ms, 1)
				extra_ended(app, x)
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
			extra_load(app, x)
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
	for x in multi_players(&app.multi) {
		if x.ended_at == 0 {
			continue
		}
		if extra_ended(app, x) {
			return 0
		}
		wait_ms = STREAM_END_POLL_MS
	}
	return
}

// Where `count` streams go in `area`, the one being watched first, in whole pixels
// as mpv draws them. In a grid, two are side by side, and three or four in two
// rows. In a column, the others are 16:9 and as large however many there are,
// so none changes size as more are added.
multi_rects :: proc(view: Multi_View, area: Rect, count: int) -> (rects: [MAX_EXTRAS + 1]Rect) {
	n := min(count, len(rects))
	if n <= 1 {
		rects[0] = area
		return
	}
	switch view {
	case .Grid:
		rows := 1 if n <= 2 else 2
		w, h := math.floor(area.w / 2), math.floor(area.h / f32(rows))
		for i in 0 ..< n {
			rects[i] = {area.x + f32(i % 2) * w, area.y + f32(i / 2) * h, w, h}
		}
	case .Large:
		// All of them fit, however wide and short the area is.
		w := math.floor(min(area.w * MULTI_COLUMN_SHARE, area.h / MAX_EXTRAS * 16 / 9))
		h := math.floor(w * 9 / 16)
		rects[0] = {area.x, area.y, area.w - w, area.h}
		top := area.y + math.floor((area.h - h * f32(n - 1)) / 2)
		for i in 1 ..< n {
			rects[i] = {area.x + area.w - w, top + f32(i - 1) * h, w, h}
		}
	}
	return
}

// Lays out the streams in `area`, and returns where the one being watched goes.
multi_layout :: proc(m: ^Multi, view: Multi_View, area: Rect) -> (main: Rect) {
	rects := multi_rects(view, area, 1 + multi_count(m))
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
	// The spare at the size it'll have. It's drawn though it isn't shown, as mpv
	// waits for each picture to be.
	s := &app.multi.spare
	s.rect = {}
	if target := spare_target(app); target != nil {
		s.rect = target.rect
	} else if s.full {
		s.rect = app.watch.main_rect
	}
	for x in multi_players(&app.multi) {
		size := [2]i32{i32(x.rect.w), i32(x.rect.h)}
		if x.channel == "" || size.x <= 0 || size.y <= 0 {
			continue
		}
		if size != x.player.target_size {
			player_resize(&x.player, size)
		} else if x.new_frame {
			player_render(&x.player)
		}
		x.drawn ||= x.new_frame && x.status == .Playing
		x.new_frame = false
	}
}

// The extra at (x, y), in `area` under the info bar, which takes `covered` from
// its top (0 when it isn't showing); nil for none.
multi_at :: proc(m: ^Multi, area: Rect, covered, x, y: f32) -> ^Extra_Stream {
	if y < area.y + covered {
		return nil
	}
	for &e in m.extras {
		if e.channel != "" && e.rect.w > 0 && in_rect(e.rect, x, y) {
			return &e
		}
	}
	return nil
}

// How much of the video's top the info bar covers.
@(private = "file")
multi_covered :: proc(app: ^App) -> f32 {
	return stream_info_height(app) if controls_visible(app) else 0
}

// Whether (x, y) is on an extra, which takes clicks rather than dragging the
// window.
on_extra :: proc(app: ^App, x, y: f32) -> bool {
	return multi_at(&app.multi, app.watch.video_rect, multi_covered(app), x, y) != nil
}

// A click on an extra: on its ×, it's removed; elsewhere on it, it's the one
// watched. False if it's not on one.
multi_click :: proc(app: ^App, x, y: f32) -> bool {
	e := multi_at(&app.multi, app.watch.video_rect, multi_covered(app), x, y)
	if e == nil {
		return false
	}
	if e.close.w > 0 && in_rect(e.close, x, y) {
		multi_remove(e)
	} else {
		multi_switch(app, e)
	}
	return true
}

// G, or the layout button: the next layout, when there are streams to lay out.
multi_next_view :: proc(app: ^App) {
	if multi_count(&app.multi) > 0 {
		multi_set_view(app, .Large if app.layout.multi_view == .Grid else .Grid)
	}
}

// The extras' pictures, or why there's none. With the controls, an outline
// around the stream being watched, and the name of the one under the mouse,
// with an × to remove it.
draw_extras :: proc(app: ^App) {
	if multi_count(&app.multi) == 0 {
		return
	}
	r := &app.assets.renderer
	scale := app.scale
	size := BROWSE_CARD_TEXT_SIZE * scale
	covered := multi_covered(app)
	area := app.watch.video_rect
	hovered: ^Extra_Stream
	if controls_visible(app) {
		hovered = multi_at(&app.multi, area, covered, app.mouse.x, app.mouse.y)
	}
	for &x in app.multi.extras {
		x.close = {}
		if x.channel == "" || x.rect.w <= 0 {
			continue
		}
		label: string
		switch x.status {
		case .Playing:
			draw_image(r, x.player.texture, x.rect)
		case .Starting:
			label = "Loading"
		case .Offline:
			label = "Offline"
		case .Ended:
			label = "Ended"
		case .Failed:
			label = "Couldn't play it"
		}
		if label != "" {
			text := strings.concatenate({x.channel, " · ", label}, context.temp_allocator)
			draw_centered(r, .Regular, size, x.rect, fit_text(r, .Regular, size, text, x.rect.w), BROWSE_DIM_TEXT)
		}
		if &x != hovered {
			continue
		}
		draw_outline(r, x.rect, 2 * scale, BROWSE_TEXT)
		bar_h := line_height(r, .Bold, size) + 10 * scale
		// Below the info bar, which would cover it.
		bar := Rect{x.rect.x, max(x.rect.y, area.y + covered), x.rect.w, bar_h}
		draw_rect(r, bar, VIEWERS_BACKGROUND)
		x.close = {bar.x + bar.w - bar_h, bar.y, bar_h, bar_h}
		draw_text(r, .Bold, size, bar.x + 8 * scale, bar.y + 5 * scale, fit_text(r, .Bold, size, x.channel, bar.w - bar_h - 16 * scale), BROWSE_TEXT)
		on_close := in_rect(x.close, app.mouse.x, app.mouse.y)
		draw_centered(r, .Bold, size * 1.3, x.close, "×", BROWSE_TEXT if on_close else BROWSE_DIM_TEXT)
	}
	if controls_visible(app) {
		draw_outline(r, app.watch.main_rect, 2 * scale, BROWSE_ACCENT)
	}
}

// A line `width` thick just inside `rect`'s edges.
@(private = "file")
draw_outline :: proc(r: ^Renderer, rect: Rect, width: f32, color: Color) {
	draw_rect(r, {rect.x, rect.y, rect.w, width}, color)
	draw_rect(r, {rect.x, rect.y + rect.h - width, rect.w, width}, color)
	draw_rect(r, {rect.x, rect.y, width, rect.h}, color)
	draw_rect(r, {rect.x + rect.w - width, rect.y, width, rect.h}, color)
}

// After the window's buffers are swapped: tells the extras' players, as the
// main one is told.
multi_report_swap :: proc(m: ^Multi) {
	for x in multi_players(m) {
		if x.ready {
			player_report_swap(&x.player)
		}
	}
}
