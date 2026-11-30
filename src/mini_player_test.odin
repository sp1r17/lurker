package app

import "core:testing"

@(test)
the_browse_screen_shows_behind_the_mini_player :: proc(t: ^testing.T) {
	app: App
	app.screen = .Watch
	testing.expect_value(t, showing(&app), Screen.Watch)
	app.watch.minimized = true
	testing.expect_value(t, showing(&app), Screen.Browse)
	// Keys waited for in Settings go by what's showing.
	app.browse.view = .Settings
	testing.expect(t, settings_shown(&app))
	app.watch.minimized = false
	testing.expect(t, !settings_shown(&app))
}

@(test)
only_a_stream_playing_or_starting_is_kept :: proc(t: ^testing.T) {
	w: Watch
	for status in Stream_Status {
		w.status = status
		testing.expect_value(t, worth_minimizing(&w), status == .Playing || status == .Starting)
	}
	// Starting, but only to see whether it's back.
	w.status = .Starting
	w.retrying = true
	testing.expect(t, !worth_minimizing(&w))
}

@(test)
menus_over_the_mini_player_take_the_mouse :: proc(t: ^testing.T) {
	app: App
	app.scale = 1
	app.screen = .Watch
	app.watch.mini_rect = {100, 100, 160, 90}
	testing.expect(t, !on_mini_player(&app, 150, 150))
	testing.expect_value(t, mini_player_room(&app), 0)
	app.watch.minimized = true
	testing.expect(t, on_mini_player(&app, 150, 150))
	testing.expect(t, !on_mini_player(&app, 50, 150))
	testing.expect_value(t, mini_player_room(&app), 90 + MINI_PLAYER_MARGIN)
	app.menu_rect = {140, 140, 50, 50}
	testing.expect(t, !on_mini_player(&app, 150, 150))
	testing.expect(t, on_mini_player(&app, 110, 110))
}

@(test)
the_mini_player_switch_is_read_from_the_layout :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	l: Layout
	defer layout_destroy(&l)
	parse_layout(transmute([]byte)string(`{"mini_player_off":true}`), &l)
	testing.expect(t, l.mini_player_off)
}
