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
	testing.expect_value(t, multi_rects(.Grid, area, 1)[0], area)
	two := multi_rects(.Grid, area, 2)
	testing.expect_value(t, two[0], Rect{10, 20, 800, 900})
	testing.expect_value(t, two[1], Rect{810, 20, 800, 900})
	four := multi_rects(.Grid, area, 4)
	testing.expect_value(t, four[0], Rect{10, 20, 800, 450})
	testing.expect_value(t, four[1], Rect{810, 20, 800, 450})
	testing.expect_value(t, four[2], Rect{10, 470, 800, 450})
	testing.expect_value(t, four[3], Rect{810, 470, 800, 450})
	testing.expect_value(t, multi_rects(.Grid, area, 3)[3], Rect{})
}

@(test)
a_freed_place_leaves_no_gap :: proc(t: ^testing.T) {
	m := new(Multi)
	defer free(m)
	area := Rect{0, 0, 1600, 900}
	testing.expect_value(t, multi_layout(m, .Grid, area), area)
	// The first place is free: the second's stream goes right beside the main one.
	m.extras[1].channel = "b"
	m.extras[0].rect = {1, 1, 1, 1}
	testing.expect_value(t, multi_layout(m, .Grid, area), Rect{0, 0, 800, 900})
	testing.expect_value(t, m.extras[0].rect, Rect{})
	testing.expect_value(t, m.extras[1].rect, Rect{800, 0, 800, 900})
}

@(test)
the_stream_being_watched_is_replaced_first :: proc(t: ^testing.T) {
	app := new(App)
	defer free(app)
	app.screen = .Watch
	w := &app.watch
	w.status = .Playing
	w.started_at = 1000
	app.assets.now_ms = 2000
	e := &app.multi.extras[1]
	e^ = {channel = "a", status = .Playing, full = true, full_at = 2000}

	// Not before its renditions are known, or have taken too long.
	main, x, wait := multi_spare_next(app)
	testing.expect(t, !main && x == nil)
	testing.expect_value(t, wait, SPARE_QUALITIES_MS - 1000)
	app.assets.now_ms = 1000 + SPARE_QUALITIES_MS
	main, x, _ = multi_spare_next(app)
	testing.expect(t, main && x == nil)
	// A video is never replaced.
	w.playing_vod = true
	main, _, _ = multi_spare_next(app)
	testing.expect(t, !main)
	w.playing_vod = false

	// Then what was being watched, once it's been a while.
	w.full = true
	main, x, wait = multi_spare_next(app)
	testing.expect(t, !main && x == nil)
	testing.expect_value(t, wait, 2000 + FULL_KEEP_MS - app.assets.now_ms)
	app.assets.now_ms = 2000 + FULL_KEEP_MS
	main, x, _ = multi_spare_next(app)
	testing.expect(t, !main && x == e)
	// Only while it plays, and only if it needs it.
	e.status = .Ended
	main, x, wait = multi_spare_next(app)
	testing.expect(t, !main && x == nil && wait == -1)
	e.status, e.full = .Playing, false
	_, x, _ = multi_spare_next(app)
	testing.expect(t, x == nil)
}

@(test)
each_stream_has_its_own_start :: proc(t: ^testing.T) {
	app := new(App)
	defer free(app)
	app.assets.now_ms = 5000
	testing.expect_value(t, stream_started_now(app), 5000)
	// Not the one that the points watched so far are for.
	app.watch.started_at = 5000
	app.points.started_at = 5001
	testing.expect_value(t, stream_started_now(app), 5002)
}

@(test)
the_large_stream_leaves_room_for_a_column :: proc(t: ^testing.T) {
	area := Rect{10, 20, 1600, 900}
	testing.expect_value(t, multi_rects(.Large, area, 1)[0], area)
	two := multi_rects(.Large, area, 2)
	testing.expect_value(t, two[0], Rect{10, 20, 1200, 900})
	testing.expect_value(t, two[1], Rect{1210, 20 + 337, 400, 225})
	four := multi_rects(.Large, area, 4)
	// Nothing changes size as more are added.
	testing.expect_value(t, four[0], two[0])
	testing.expect_value(t, four[1], Rect{1210, 20 + 112, 400, 225})
	testing.expect_value(t, four[3], Rect{1210, 20 + 112 + 450, 400, 225})
}

@(test)
every_layout_fits_every_window :: proc(t: ^testing.T) {
	inside :: proc(a, b: Rect) -> bool {
		return a.x >= b.x && a.y >= b.y && a.x + a.w <= b.x + b.w && a.y + a.h <= b.y + b.h
	}
	overlap :: proc(a, b: Rect) -> bool {
		return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h
	}
	// Ordinary, wide and short, tall and narrow, and odd sizes.
	for area in ([]Rect{{0, 0, 2560, 1440}, {0, 0, 3440, 600}, {0, 0, 500, 1300}, {3, 5, 1337, 751}}) {
		for view in Multi_View {
			for n in 2 ..= MAX_EXTRAS + 1 {
				rects := multi_rects(view, area, n)
				for i in 0 ..< n {
					r := rects[i]
					testing.expectf(t, r.w >= 1 && r.h >= 1 && inside(r, area), "%v of %d in %v: %v", view, n, area, r)
					testing.expectf(t, r.w == f32(int(r.w)) && r.h == f32(int(r.h)), "%v: %v isn't in whole pixels", view, r)
					for j in 0 ..< i {
						testing.expectf(t, !overlap(r, rects[j]), "%v of %d in %v: %v and %v overlap", view, n, area, r, rects[j])
					}
				}
			}
		}
	}
}

@(test)
the_info_bar_covers_the_streams :: proc(t: ^testing.T) {
	m := new(Multi)
	defer free(m)
	area := Rect{0, 0, 1600, 900}
	m.extras[0].channel = "a"
	m.extras[2].channel = "b"
	multi_layout(m, .Grid, area)
	// The watched one is first; then these.
	testing.expect(t, multi_at(m, area, 0, 100, 100) == nil)
	testing.expect(t, multi_at(m, area, 0, 900, 30) == &m.extras[0])
	testing.expect(t, multi_at(m, area, 0, 100, 500) == &m.extras[2])
	// Nothing in the free quarter.
	testing.expect(t, multi_at(m, area, 0, 900, 500) == nil)
	// Not through the bar, but below it.
	testing.expect(t, multi_at(m, area, 60, 900, 30) == nil)
	testing.expect(t, multi_at(m, area, 60, 900, 60) == &m.extras[0])
}

@(test)
the_layout_only_changes_with_several_streams :: proc(t: ^testing.T) {
	app := new(App)
	defer free(app)
	multi_next_view(app)
	testing.expect_value(t, app.layout.multi_view, Multi_View.Grid)
}
