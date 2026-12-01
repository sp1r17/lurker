package app

import "core:fmt"
import "core:strings"

// The mini player: going back from a stream keeps it playing in a small window
// over the browse screen's bottom right (Layout.mini_player_off turns that off,
// and back stops it as before). Clicking it goes back to the stream; its × stops
// it.
//
// The stream stays what it was: app.screen is still .Watch, so chat, the
// stream's end, retries, points and the rest go on; only what's on screen and
// where input goes follow showing(app).

MINI_PLAYER_WIDTH :: 360
// No wider than this part of the window.
MINI_PLAYER_MAX_SHARE :: 0.3
MINI_PLAYER_MARGIN :: 16

// The screen on display: the browse screen while a stream plays in the mini
// player, otherwise app.screen.
showing :: proc(app: ^App) -> Screen {
	if app.screen == .Watch && app.watch.minimized {
		return .Browse
	}
	return app.screen
}

// Leaving the stream as "back" does: into the mini player, or stopped when that's
// off or there's nothing playing to keep.
watch_back :: proc(app: ^App) {
	if app.layout.mini_player_off || !worth_minimizing(&app.watch) {
		watch_stop(app)
		return
	}
	watch_minimize(app)
}

// Playing, or about to: not offline, ended (or only being checked for coming
// back) or failed.
worth_minimizing :: proc(w: ^Watch) -> bool {
	return (w.status == .Playing || w.status == .Starting) && !w.retrying
}

// Watches `channel` live, as clicking it on the browse screen does: if that's
// what's in the mini player, back to it rather than starting it again.
watch_open :: proc(app: ^App, channel: string, info: ^Stream = nil) {
	w := &app.watch
	if app.screen == .Watch && w.minimized && w.channel == channel && !w.playing_vod && !w.vod_pending && worth_minimizing(w) {
		watch_restore(app)
		return
	}
	watch_start(app, channel, info = info)
}

// Starts watching `channel` without being asked to (a raid, another account):
// what was in the mini player stays there, rather than taking over the screen.
watch_start_over :: proc(app: ^App, channel: string) {
	minimized := app.screen == .Watch && app.watch.minimized
	// A copy: it may be the watch's own, which starting over frees.
	watch_start(app, strings.clone(channel, context.temp_allocator))
	app.watch.minimized = minimized
}

// Shrinks the stream into the mini player, closing what was open over it.
watch_minimize :: proc(app: ^App) {
	w := &app.watch
	if app.screen != .Watch || w.minimized {
		return
	}
	w.minimized = true
	multi_suspend(app)
	w.quality_menu = false
	w.chapter_menu = false
	w.overlay_drag = {}
	user_card_close(app)
	message_menu_close(&w.message_menu)
	box_unfocus(app)
	settings_window_close(app)
	app.mentions.open = false
	browse_refresh(app)
}

// Back to the stream from the mini player.
watch_restore :: proc(app: ^App) {
	w := &app.watch
	if app.screen != .Watch || !w.minimized {
		return
	}
	w.minimized = false
	multi_resume(app)
	// Nothing on the browse screen keeps the keys, or stays open behind.
	browse_search_unfocus(app)
	settings_unfocus(app)
	app.rebinding = nil
	card_menu_close(&app.browse.card_menu)
	app.browse.language_menu.open = false
	preview_unhover(app)
	// Drawn again at the full size.
	w.new_video_frame = true
}

// Where the mini player goes on `screen`: 16:9 in the bottom right.
@(private = "file")
mini_player_rect :: proc(app: ^App, screen: Rect) -> Rect {
	scale := app.scale
	width := min(MINI_PLAYER_WIDTH * scale, screen.w * MINI_PLAYER_MAX_SHARE)
	height := width * 9 / 16
	margin := MINI_PLAYER_MARGIN * scale
	return {screen.x + screen.w - width - margin, screen.y + screen.h - height - margin, width, height}
}

// Whether (x, y) is on the mini player, and not on a menu open over it.
on_mini_player :: proc(app: ^App, x, y: f32) -> bool {
	if app.screen != .Watch || !app.watch.minimized || !in_rect(app.watch.mini_rect, x, y) {
		return false
	}
	return app.menu_rect.w <= 0 || !in_rect(app.menu_rect, x, y)
}

// How much further the browse screen's pages scroll, so that what's at their end
// can be seen above the mini player.
mini_player_room :: proc(app: ^App) -> f32 {
	if app.screen != .Watch || !app.watch.minimized {
		return 0
	}
	return app.watch.mini_rect.h + MINI_PLAYER_MARGIN * app.scale
}

// Before drawing the frame: the stream's picture into the player's texture at
// the mini player's size (as watch_prepare does at the full size).
mini_player_prepare :: proc(app: ^App, screen: Rect) {
	w := &app.watch
	if app.screen != .Watch || !w.minimized {
		return
	}
	w.mini_rect = mini_player_rect(app, screen)
	size := [2]i32{i32(w.mini_rect.w), i32(w.mini_rect.h)}
	if size != app.player.target_size {
		player_resize(&app.player, size)
	} else if w.new_video_frame {
		player_render(&app.player)
	}
	w.new_video_frame = false
}

// Over the browse screen: the picture, and while the mouse is on it, the
// channel and the × that stops it.
draw_mini_player :: proc(app: ^App) {
	w := &app.watch
	w.mini_close = {}
	if app.screen != .Watch || !w.minimized || w.mini_rect.w <= 0 {
		return
	}
	r := &app.assets.renderer
	scale := app.scale
	box := w.mini_rect
	draw_rect(r, {box.x - scale, box.y - scale, box.w + 2 * scale, box.h + 2 * scale}, USER_CARD_BORDER)
	draw_rect(r, box, {0, 0, 0, 255})
	label: string
	switch w.status {
	case .Playing:
		draw_image(r, app.player.texture, box)
	case .Starting:
		label = "Loading…"
	case .Offline:
		label = "Offline"
	case .Ended:
		label = "Ended"
	case .Failed:
		label = "Couldn't play it"
	}
	if label != "" {
		draw_centered(r, .Regular, BROWSE_CARD_TEXT_SIZE * scale, box, label, BROWSE_DIM_TEXT)
	}
	// The mouse is hidden from what's under the mini player (draw).
	mouse := app.real_mouse
	if !on_mini_player(app, mouse.x, mouse.y) {
		return
	}
	// The channel along the top, and the × at its right.
	size := BROWSE_CARD_TEXT_SIZE * scale
	bar_h := line_height(r, .Bold, size) + 10 * scale
	bar := Rect{box.x, box.y, box.w, bar_h}
	draw_rect(r, bar, VIEWERS_BACKGROUND)
	w.mini_close = {bar.x + bar.w - bar_h, bar.y, bar_h, bar_h}
	title := w.info.user_name if w.has_info && w.info.user_name != "" else w.channel
	if w.playing_vod {
		title = fmt.tprintf("%s · video", title)
	}
	draw_text(r, .Bold, size, bar.x + 8 * scale, bar.y + 5 * scale, fit_text(r, .Bold, size, title, bar.w - bar_h - 16 * scale), BROWSE_TEXT)
	hovered := in_rect(w.mini_close, mouse.x, mouse.y)
	draw_centered(r, .Bold, size * 1.3, w.mini_close, "×", BROWSE_TEXT if hovered else BROWSE_DIM_TEXT)
}

// A click on the browse screen: on the mini player's ×, it stops; elsewhere on
// it, back to the stream. False if it's not on the mini player.
mini_player_click :: proc(app: ^App, x, y: f32) -> bool {
	w := &app.watch
	if !on_mini_player(app, x, y) {
		return false
	}
	if w.mini_close.w > 0 && in_rect(w.mini_close, x, y) {
		watch_stop(app)
	} else {
		watch_restore(app)
	}
	return true
}
