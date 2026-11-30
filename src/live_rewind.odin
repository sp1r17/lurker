package app

import "core:encoding/json"
import "core:fmt"

// Rewinding a live stream, within what mpv keeps of it in memory
// (LIVE_CACHE_OPTIONS): Left and Right, End for back to live, and a bar with the
// controls. Pausing leaves the stream behind live too.
//
// How far behind is told by the lag, the clock less mpv's position: it stays
// the same while playing live, however unevenly the stream arrives, and grows
// by what's rewound or paused. It's followed while live, and kept as it was
// from then on until the stream is back.

LIVE_SEEK_SECONDS :: 10
// Closer to live than this is live.
LIVE_EDGE_SECONDS :: 1.0
// How near its target the position must come for a seek to be done, and how
// long it gets: mpv says a seek worked even when it did nothing.
LIVE_SEEK_NEAR :: 1.5
LIVE_SEEK_WAIT :: 5.0

// What mpv holds of the stream, from its demuxer-cache-state.
Player_Cache :: struct {
	// The stretch that can be seeked in, in seconds. Its end is the last
	// keyframe or so, short of the newest video; mpv ignores seeks past it.
	start, end:  f64,
	known:       bool,
	// Bytes buffered ahead of the position.
	ahead_bytes: i64,
}

Live_Seek :: struct {
	target:  f64,
	forward: bool,
	// Back to live, rather than within what's kept.
	to_live: bool,
	// When it was asked for, in seconds.
	at:      f64,
}

Live_Rewind :: struct {
	// The lag while last live; nil until it has played.
	lag:    Maybe(f64),
	// Rewound or paused, and not back at live since.
	behind: bool,
	// A seek mpv hasn't got to yet.
	seek:   Maybe(Live_Seek),
	// What's buffered ahead reached its limit, so mpv stopped reading for a
	// while: its newest video may be well short of live.
	full:   bool,
}

// demuxer-cache-state, as mpv gives it in JSON.
parse_player_cache :: proc(text: string) -> (c: Player_Cache) {
	state: struct {
		ranges:   []struct {
			start, end: f64,
		} `json:"seekable-ranges"`,
		fw_bytes: i64 `json:"fw-bytes"`,
	}
	if text == "" || json.unmarshal_string(text, &state, allocator = context.temp_allocator) != nil {
		return {}
	}
	c.ahead_bytes = state.fw_bytes
	// The newest, should there be more than one.
	for r in state.ranges {
		if !c.known || r.end > c.end {
			c.start, c.end, c.known = r.start, r.end, true
		}
	}
	return
}

// Takes where the player is at `now` (seconds).
live_rewind_update :: proc(b: ^Live_Rewind, now: f64, position: Maybe(f64), paused: bool, cache: Player_Cache) {
	if cache.ahead_bytes >= LIVE_AHEAD_BYTES / 10 * 9 {
		b.full = true
	}
	pos, has_pos := position.?
	if seek, seeking := b.seek.?; seeking {
		landed := has_pos && (pos > seek.target - LIVE_SEEK_NEAR if seek.forward else pos < seek.target + LIVE_SEEK_NEAR)
		switch {
		case landed && !(seek.to_live && paused):
			b.seek = nil
			if seek.to_live {
				b.behind = false
			}
		case now - seek.at >= LIVE_SEEK_WAIT:
			b.seek = nil
		case:
			return
		}
	}
	if !has_pos {
		return
	}
	lag, has_lag := b.lag.?
	if !has_lag {
		b.lag = now - pos
		lag = now - pos
	}
	switch {
	case paused:
		b.behind = true
	case !b.behind:
		// Not for less: each seek back to live lands a little late (about 0.2 s),
		// which would add up over many.
		if abs(now - pos - lag) >= LIVE_EDGE_SECONDS {
			b.lag = now - pos
		}
	case now - pos - lag < LIVE_EDGE_SECONDS:
		b.behind = false
	}
}

// Where playback is, or is about to be, and how many seconds behind live that
// is (0 while live). False until it's known.
live_rewind_at :: proc(b: Live_Rewind, now: f64, position: Maybe(f64)) -> (pos, behind: f64, ok: bool) {
	if seek, seeking := b.seek.?; seeking {
		pos = seek.target
		if seek.to_live {
			return pos, 0, true
		}
	} else {
		pos = position.? or_return
	}
	lag := b.lag.? or_return
	if b.behind {
		behind = max(now - pos - lag, 0)
	}
	return pos, behind, true
}

// Where seeking to `target` goes: no further back than what's kept. `live` when
// that's as good as live, for going there instead.
live_rewind_target :: proc(target, pos, behind: f64, cache: Player_Cache) -> (to: f64, live: bool) {
	if target >= pos + behind - LIVE_EDGE_SECONDS || target > cache.end {
		// A step back while live can be past the seekable end, which is short of
		// the position itself: that's still a step back.
		if target < pos {
			return max(cache.end, cache.start), false
		}
		return pos + behind, true
	}
	return max(target, cache.start), false
}

@(private = "file")
now_seconds :: proc(app: ^App) -> f64 {
	return f64(app.assets.now_ms) / 1000
}

// A live stream is playing, rather than a video.
@(private = "file")
playing_live :: proc(w: ^Watch) -> bool {
	return !w.playing_vod && w.status == .Playing
}

// Follows the live stream. Returns ms until it's next due, for the main loop's
// wait.
live_rewind_tick :: proc(app: ^App) -> (wait_ms: int) {
	w := &app.watch
	if app.screen != .Watch || !playing_live(w) {
		return -1
	}
	now := now_seconds(app)
	live_rewind_update(&w.rewind, now, app.player.position, player_paused(&app.player), app.player.cache)
	catch_up_tick(app, now)
	return BUFFERING_CHECK_MS
}

// Left and Right (`seconds`), while a live stream plays.
live_seek_by :: proc(app: ^App, seconds: f64) {
	w := &app.watch
	// Up to date first: it may be a while since the last tick.
	live_rewind_tick(app)
	if pos, _, ok := live_rewind_at(w.rewind, now_seconds(app), app.player.position); ok {
		live_seek_to(app, pos + seconds)
	}
}

live_seek_to :: proc(app: ^App, target: f64) {
	w := &app.watch
	now := now_seconds(app)
	pos, behind, ok := live_rewind_at(w.rewind, now, app.player.position)
	cache := app.player.cache
	if !playing_live(w) || !ok || !cache.known {
		return
	}
	to, live := live_rewind_target(target, pos, behind, cache)
	if live {
		if w.rewind.behind {
			live_seek_end(app)
		}
		return
	}
	// The direction from where mpv is now, not from a seek still under way.
	from := app.player.position.? or_else pos
	w.rewind.behind = true
	w.rewind.seek = Live_Seek{target = to, forward = to > from, at = now}
	player_command(&app.player, {"seek", fmt.ctprintf("%.3f", to), "absolute+exact"})
}

// Back to live, playing (End, or "Go live").
live_seek_end :: proc(app: ^App) {
	w := &app.watch
	live_rewind_tick(app)
	if !playing_live(w) || !w.rewind.behind {
		return
	}
	now := now_seconds(app)
	_, _, ok := live_rewind_at(w.rewind, now, app.player.position)
	position, has_pos := app.player.position.?
	lag, has_lag := w.rewind.lag.?
	if player_paused(&app.player) {
		app.player.stepping = false
		player_command(&app.player, {"set", "pause", "no"})
	}
	if !ok || !has_pos || !has_lag || w.rewind.full {
		restart_stream(app)
		return
	}
	// As far behind as before, rather than the newest video: with nothing in
	// hand, it would stop to buffer. With low latency, live can be just past the
	// seekable end, which is then up to a keyframe (2 s) further behind; mpv's
	// drop-buffers gets closer, but freezes meanwhile and stutters after.
	to := min(now - lag, app.player.cache.end)
	if to <= position {
		// What's there is as live as it gets.
		w.rewind.seek = nil
		w.rewind.behind = false
		return
	}
	w.rewind.seek = Live_Seek{target = to, forward = true, to_live = true, at = now}
	player_command(&app.player, {"seek", fmt.ctprintf("%.3f", to), "absolute+exact"})
}

// A click at `x` on the bar.
live_bar_click :: proc(app: ^App, x: f32) {
	w := &app.watch
	live_rewind_tick(app)
	pos, behind, ok := live_rewind_at(w.rewind, now_seconds(app), app.player.position)
	if !ok || w.seek_bar.w <= 0 {
		return
	}
	start := app.player.cache.start
	at := f64(clamp((x - w.seek_bar.x) / w.seek_bar.w, 0, 1))
	live_seek_to(app, start + at * (pos + behind - start))
}

// "Live" (and catching up after a stall, catch_up.odin), or how far behind it
// playback is. Allocated with the temp allocator.
live_label :: proc(behind: f64, is_behind, paused, catching_up: bool) -> string {
	if !is_behind {
		return "Live  ·  Catching up" if catching_up else "Live"
	}
	label := fmt.tprintf("-%s  ·  Go live", format_clock(int(behind + 0.5)))
	return fmt.tprintf("%s  ·  Paused", label) if paused else label
}

// While a live stream plays, with the controls: how far behind live it is,
// which goes back to live when clicked, and a bar of what can be rewound to.
// `right` is where the quality button begins. After draw_vod_seek, which clears
// the bar.
draw_live_seek :: proc(app: ^App, right: f32) {
	w := &app.watch
	w.go_live_button = {}
	cache := app.player.cache
	if !playing_live(w) || !controls_visible(app) || !cache.known {
		return
	}
	pos, behind, ok := live_rewind_at(w.rewind, now_seconds(app), app.player.position)
	if !ok {
		return
	}
	r := &app.assets.renderer
	scale := app.scale
	size := BROWSE_CARD_TEXT_SIZE * scale
	lh := line_height(r, .Bold, size)
	v := w.video_rect
	pad := 16 * scale
	seek, seeking := w.rewind.seek.?
	is_behind := w.rewind.behind && !(seeking && seek.to_live)
	label := live_label(behind, is_behind, player_paused(&app.player), w.catch_up.active)
	panel := Rect{v.x + pad, v.y + v.h - pad - lh - 12 * scale, text_width(r, .Bold, size, label) + 24 * scale, lh + 12 * scale}
	color := LIVE_RED
	if is_behind {
		w.go_live_button = panel
		color = MENU_HOVER if in_rect(panel, app.mouse.x, app.mouse.y) else CHAT_TOGGLE_BACKGROUND
	}
	draw_rect(r, panel, color)
	draw_text(r, .Bold, size, panel.x + 12 * scale, panel.y + 6 * scale, label, BROWSE_TEXT)

	length := pos + behind - cache.start
	bar_x := panel.x + panel.w + pad
	bar_w := right - pad - bar_x
	if length < LIVE_SEEK_SECONDS || bar_w < 40 * scale {
		return
	}
	// Taller than it looks, to be easy to click.
	w.seek_bar = {bar_x, panel.y, bar_w, panel.h}
	track_h := VOD_BAR_HEIGHT * scale
	track := Rect{bar_x, panel.y + (panel.h - track_h) / 2, bar_w, track_h}
	draw_rect(r, track, CHAT_TOGGLE_BACKGROUND)
	draw_rect(r, {track.x, track.y, track.w * f32(clamp((pos - cache.start) / length, 0, 1)), track.h}, BROWSE_ACCENT)
	if in_rect(w.seek_bar, app.mouse.x, app.mouse.y) {
		// Where a click would go.
		draw_rect(r, {app.mouse.x - scale, track.y - 4 * scale, 2 * scale, track.h + 8 * scale}, BROWSE_TEXT)
	}
}
