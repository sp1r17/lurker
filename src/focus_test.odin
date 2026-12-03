package app

import "core:testing"

// A header row (a tab and, far right, a settings link) over two rows of two
// cards.
@(private = "file")
TARGETS :: [?]Rect {
	{10, 10, 60, 30}, // 0: tab
	{500, 10, 60, 30}, // 1: settings link
	{10, 60, 200, 150}, // 2: card, top left
	{220, 60, 200, 150}, // 3: card, top right
	{10, 220, 200, 150}, // 4: card, bottom left
	{220, 220, 200, 150}, // 5: card, bottom right
}

@(test)
arrows_move_along_the_grid :: proc(t: ^testing.T) {
	targets := TARGETS
	testing.expect_value(t, focus_neighbour(targets[:], targets[2], .Right), 3)
	testing.expect_value(t, focus_neighbour(targets[:], targets[3], .Left), 2)
	testing.expect_value(t, focus_neighbour(targets[:], targets[2], .Down), 4)
	testing.expect_value(t, focus_neighbour(targets[:], targets[5], .Up), 3)
}

// Sideways stops at the row's end, rather than jumping to another row.
@(test)
arrows_stop_at_the_end_of_a_row :: proc(t: ^testing.T) {
	targets := TARGETS
	testing.expect_value(t, focus_neighbour(targets[:], targets[3], .Right), -1)
	testing.expect_value(t, focus_neighbour(targets[:], targets[4], .Left), -1)
	testing.expect_value(t, focus_neighbour(targets[:], targets[4], .Down), -1)
}

// Up and down reach what isn't level with the focus too: what's level first
// (the tab above the left card), else the nearest (the settings link, nearer
// the right card than the tab).
@(test)
arrows_reach_the_header :: proc(t: ^testing.T) {
	targets := TARGETS
	testing.expect_value(t, focus_neighbour(targets[:], targets[2], .Up), 0)
	testing.expect_value(t, focus_neighbour(targets[:], targets[3], .Up), 1)
	testing.expect_value(t, focus_neighbour(targets[:], targets[1], .Down), 3)
	testing.expect_value(t, focus_neighbour(targets[:], targets[0], .Down), 2)
}
