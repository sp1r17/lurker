package app

import "core:testing"

@(test)
a_stream_is_only_added_beside_a_live_one :: proc(t: ^testing.T) {
	app := new(App)
	defer free(app)
	testing.expect(t, multi_place(app, "a") == nil)
	app.screen = .Watch
	app.watch.channel = "main"
	testing.expect(t, multi_place(app, "a") == &app.multi.extras[0])
	testing.expect(t, multi_place(app, "") == nil)
	// Not twice.
	testing.expect(t, multi_place(app, "Main") == nil)
	app.multi.extras[0].channel = "a"
	testing.expect(t, multi_place(app, "A") == nil)
	testing.expect(t, multi_place(app, "b") == &app.multi.extras[1])
	// Nor one that's playing after a free place.
	app.multi.extras[2].channel = "c"
	testing.expect(t, multi_place(app, "c") == nil)
	testing.expect_value(t, multi_count(&app.multi), 2)
	app.multi.extras[1].channel = "b"
	testing.expect(t, multi_place(app, "d") == nil)
	app.multi.extras[0].channel = ""
	testing.expect(t, multi_place(app, "d") == &app.multi.extras[0])
	app.watch.playing_vod = true
	testing.expect(t, multi_place(app, "d") == nil)
}

@(test)
streams_fill_the_video_without_overlapping :: proc(t: ^testing.T) {
	area := Rect{10, 20, 1600, 900}
	testing.expect_value(t, multi_grid(area, 1)[0], area)
	two := multi_grid(area, 2)
	testing.expect_value(t, two[0], Rect{10, 20, 800, 900})
	testing.expect_value(t, two[1], Rect{810, 20, 800, 900})
	four := multi_grid(area, 4)
	testing.expect_value(t, four[0], Rect{10, 20, 800, 450})
	testing.expect_value(t, four[1], Rect{810, 20, 800, 450})
	testing.expect_value(t, four[2], Rect{10, 470, 800, 450})
	testing.expect_value(t, four[3], Rect{810, 470, 800, 450})
	testing.expect_value(t, multi_grid(area, 3)[3], Rect{})
}

@(test)
a_freed_place_leaves_no_gap :: proc(t: ^testing.T) {
	m := new(Multi)
	defer free(m)
	area := Rect{0, 0, 1600, 900}
	testing.expect_value(t, multi_layout(m, area), area)
	// The first place is free: the second's stream goes right beside the main one.
	m.extras[1].channel = "b"
	m.extras[0].rect = {1, 1, 1, 1}
	testing.expect_value(t, multi_layout(m, area), Rect{0, 0, 800, 900})
	testing.expect_value(t, m.extras[0].rect, Rect{})
	testing.expect_value(t, m.extras[1].rect, Rect{800, 0, 800, 900})
}
