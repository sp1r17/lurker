package app

import "core:slice"
import sdl "vendor:sdl3"

// Keyboard navigation. Whatever can be clicked registers itself as it's drawn
// (hover, focusable), so Tab and the arrow keys can move a focus ring between
// this frame's targets, and Enter or Space clicks the focused one through the
// same code as the mouse (left_press). The ring shows once a key has moved it,
// until the mouse moves; the focused control looks hovered meanwhile, as it
// would under the mouse, and things waiting for the mouse to stay (an armed
// Unfollow) wait for the focus to stay instead.
//
// While a menu or the settings window over the stream is open, only what's in
// it can be focused, as only it takes clicks.

Focus :: struct {
	// Set while drawing: this frame's clickable rects, in the order drawn.
	targets: [dynamic]Rect,
	// The focused rect as last drawn. The rects are rebuilt each frame, so it's
	// found again among the next frame's by nearness.
	rect:    Rect,
	active:  bool,
	// Where the mouse was when a key took over: only moving away from there
	// hides the ring, not motion the compositor reports as things change.
	mouse:   [2]f32,
	// A move that found nothing and scrolled instead, to try after the next draw.
	pending: Focus_Move,
	// Frames left to scroll the focused rect into view.
	reveal:  int,
}

Focus_Move :: enum {
	None,
	Up,
	Down,
	Left,
	Right,
	Next,
	Previous,
}

// How far the mouse moves before it takes over from the keyboard, in pixels.
@(private = "file")
FOCUS_MOUSE_SLACK :: 4
// How many frames scrolling into view may take, should it never get there.
@(private = "file")
FOCUS_REVEAL_FRAMES :: 30

// Registers `rect` as something the keyboard can focus. Returns whether it's
// the one focused.
focusable :: proc(app: ^App, rect: Rect) -> bool {
	if rect.w <= 0 || rect.h <= 0 {
		return false
	}
	// Some are asked about twice a frame (drawn, and whether still armed).
	known := false
	for t in app.focus.targets {
		if same_rect(t, rect) {
			known = true
			break
		}
	}
	if !known {
		append(&app.focus.targets, rect)
	}
	return app.focus.active && same_rect(app.focus.rect, rect)
}

// Registers `rect` (see focusable). Returns whether it should look hovered:
// under the mouse, or focused.
hover :: proc(app: ^App, rect: Rect) -> bool {
	focused := focusable(app, rect)
	return focused || in_rect(rect, app.mouse.x, app.mouse.y)
}

@(private = "file")
same_rect :: proc(a, b: Rect) -> bool {
	return abs(a.x - b.x) < 0.5 && abs(a.y - b.y) < 0.5 && abs(a.w - b.w) < 0.5 && abs(a.h - b.h) < 0.5
}

@(private = "file")
center :: proc(r: Rect) -> [2]f32 {
	return {r.x + r.w / 2, r.y + r.h / 2}
}

// Where focus is confined: an open menu, or the settings window over the
// stream. False for anywhere.
@(private = "file")
focus_region :: proc(app: ^App) -> (region: Rect, ok: bool) {
	if app.menu_rect.w > 0 {
		return app.menu_rect, true
	}
	sw := &app.watch.settings_window
	if showing(app) == .Watch && sw.open {
		return sw.rect, true
	}
	return {}, false
}

// This frame's targets that can be focused now, in reading order (what Tab
// follows): rows top to bottom, each left to right. Allocated with the temp
// allocator.
@(private = "file")
focus_candidates :: proc(app: ^App) -> []Rect {
	region, confined := focus_region(app)
	inside := make([dynamic]Rect, context.temp_allocator)
	for t in app.focus.targets {
		c := center(t)
		if !confined || in_rect(region, c.x, c.y) {
			append(&inside, t)
		}
	}
	slice.stable_sort_by(inside[:], proc(a, b: Rect) -> bool {
		ca, cb := center(a), center(b)
		// Level with each other: the same row.
		if abs(ca.y - cb.y) < min(a.h, b.h) / 2 {
			return ca.x < cb.x
		}
		return ca.y < cb.y
	})
	return inside[:]
}

// Called at the start of each drawing pass.
focus_begin :: proc(app: ^App) {
	clear(&app.focus.targets)
}

// The ring around the focused control, drawn over everything.
draw_focus_ring :: proc(app: ^App, screen: Rect) {
	f := &app.focus
	if !f.active || f.rect.w <= 0 {
		return
	}
	r := &app.assets.renderer
	t := max(2 * app.scale, 2)
	// Just outside the control, but inside the window.
	x0 := max(f.rect.x - t, screen.x)
	y0 := max(f.rect.y - t, screen.y)
	x1 := min(f.rect.x + f.rect.w + t, screen.x + screen.w)
	y1 := min(f.rect.y + f.rect.h + t, screen.y + screen.h)
	draw_rect(r, {x0, y0, x1 - x0, t}, BROWSE_ACCENT)
	draw_rect(r, {x0, y1 - t, x1 - x0, t}, BROWSE_ACCENT)
	draw_rect(r, {x0, y0, t, y1 - y0}, BROWSE_ACCENT)
	draw_rect(r, {x1 - t, y0, t, y1 - y0}, BROWSE_ACCENT)
}

// After a frame is drawn: finds the focused control again among the new
// targets, makes a move that waited for this frame, and scrolls the focused
// control into view. Returns true if another frame is needed.
focus_settle :: proc(app: ^App, screen: Rect) -> (again: bool) {
	f := &app.focus
	if !f.active {
		f.pending = .None
		return false
	}
	targets := focus_candidates(app)
	if len(targets) == 0 {
		return false
	}
	region, confined := focus_region(app)
	c := center(f.rect)
	found := -1
	if !confined || in_rect(region, c.x, c.y) {
		found = nearest(targets, f.rect)
	}
	if found < 0 {
		// Into a menu that just opened, or back out of one that closed.
		found = 0
	}
	if !same_rect(targets[found], f.rect) {
		f.rect = targets[found]
		again = true
	}
	if f.pending != .None {
		move := f.pending
		f.pending = .None
		if focus_step(app, targets, move) {
			again = true
		}
	}
	// Into view, a wheel notch a frame, until it's in or stops moving.
	if f.reveal > 0 {
		f.reveal -= 1
		top, bottom := focus_view(app, screen)
		c = center(f.rect)
		switch {
		case f.rect.y < top:
			wheel_at(app, c.x, max(c.y, top), 1)
			again = true
		case f.rect.y + f.rect.h > bottom:
			wheel_at(app, c.x, min(c.y, bottom - 1), -1)
			again = true
		case:
			f.reveal = 0
		}
	}
	return
}

// The top and bottom of what scrolls where the focus is, in pixels.
@(private = "file")
focus_view :: proc(app: ^App, screen: Rect) -> (top, bottom: f32) {
	if region, confined := focus_region(app); confined {
		return region.y, region.y + region.h
	}
	if showing(app) == .Browse {
		return app.browse.header_h, screen.y + screen.h
	}
	return screen.y, screen.y + screen.h
}

// Where the focus starts without the mouse on anything: the first in reading
// order for Tab, but for the arrows while browsing, the first card, not the
// header.
@(private = "file")
focus_first :: proc(app: ^App, targets: []Rect, move: Focus_Move) -> int {
	if move == .Next || move == .Previous || showing(app) != .Browse {
		return 0
	}
	if _, confined := focus_region(app); confined {
		return 0
	}
	for t, i in targets {
		if center(t).y > app.browse.header_h {
			return i
		}
	}
	return 0
}

// The target nearest `rect`: itself if it's still there.
@(private = "file")
nearest :: proc(targets: []Rect, rect: Rect) -> int {
	best, best_d := -1, f32(0)
	c := center(rect)
	for t, i in targets {
		if same_rect(t, rect) {
			return i
		}
		tc := center(t)
		d := (tc.x - c.x) * (tc.x - c.x) + (tc.y - c.y) * (tc.y - c.y)
		if best < 0 || d < best_d {
			best, best_d = i, d
		}
	}
	return best
}

// Moves the focus among `targets`. Returns false if there was nowhere to go.
@(private = "file")
focus_step :: proc(app: ^App, targets: []Rect, move: Focus_Move) -> bool {
	f := &app.focus
	if len(targets) == 0 {
		return false
	}
	current := -1
	for t, i in targets {
		if same_rect(t, f.rect) {
			current = i
			break
		}
	}
	next := -1
	switch move {
	case .None:
		return false
	case .Next:
		next = (current + 1) % len(targets)
	case .Previous:
		next = current - 1 if current > 0 else len(targets) - 1
	case .Up, .Down, .Left, .Right:
		if current < 0 {
			next = 0
		} else {
			next = focus_neighbour(targets, f.rect, move)
		}
	}
	if next < 0 {
		return false
	}
	f.rect = targets[next]
	f.reveal = FOCUS_REVEAL_FRAMES
	return true
}

// The target nearest `from` in the direction of `move`, or -1. Ones level with
// it (overlapping across the move) come first, then the nearest by distance
// along the move, with sideways distance counting double.
focus_neighbour :: proc(targets: []Rect, from: Rect, move: Focus_Move) -> int {
	best, best_score := -1, f32(0)
	c := center(from)
	for t, i in targets {
		if same_rect(t, from) {
			continue
		}
		tc := center(t)
		along, across: f32
		overlap: bool
		#partial switch move {
		case .Up:
			along = c.y - tc.y
			across = abs(tc.x - c.x)
			overlap = t.x < from.x + from.w && from.x < t.x + t.w
		case .Down:
			along = tc.y - c.y
			across = abs(tc.x - c.x)
			overlap = t.x < from.x + from.w && from.x < t.x + t.w
		case .Left:
			along = c.x - tc.x
			across = abs(tc.y - c.y)
			overlap = t.y < from.y + from.h && from.y < t.y + t.h
		case .Right:
			along = tc.x - c.x
			across = abs(tc.y - c.y)
			overlap = t.y < from.y + from.h && from.y < t.y + t.h
		}
		// Ahead of it: past its middle, not beside it.
		if along < 1 {
			continue
		}
		score := along + 2 * across
		if overlap {
			score = along
		} else if move == .Left || move == .Right {
			// Sideways only along the row: past its end there's nothing.
			continue
		} else {
			// Up and down, anything level comes first, then the nearest (the
			// tabs above the cards, say).
			score += 100000
		}
		if best < 0 || score < best_score {
			best, best_score = i, score
		}
	}
	return best
}

// A key, when nothing is being typed into. Returns true if it moved or used
// the focus; other keys go on to the shortcuts.
focus_key :: proc(app: ^App, key: sdl.KeyboardEvent) -> bool {
	f := &app.focus
	shift := key.mod & sdl.KMOD_SHIFT != {}
	if key.mod & (SHORTCUT_MOD | sdl.KMOD_ALT) != {} {
		return false
	}
	move := Focus_Move.None
	switch key.key {
	case sdl.K_TAB:
		move = .Previous if shift else .Next
	case sdl.K_UP:
		move = .Up
	case sdl.K_DOWN:
		move = .Down
	case sdl.K_LEFT:
		move = .Left
	case sdl.K_RIGHT:
		move = .Right
	}
	if !f.active {
		// The arrows seek and change the volume while watching, so there only Tab
		// starts; elsewhere the arrows do too.
		if move == .None || (move != .Next && move != .Previous && showing(app) == .Watch && !settings_shown(app)) {
			return false
		}
		f.active = true
		f.mouse = app.mouse
		targets := focus_candidates(app)
		if len(targets) == 0 {
			f.active = false
			return false
		}
		// From the control under the mouse, if any, else from the first.
		start := -1
		for t, i in targets {
			if in_rect(t, app.mouse.x, app.mouse.y) {
				start = i
			}
		}
		if start >= 0 {
			f.rect = targets[start]
			if move == .Next || move == .Previous {
				focus_step(app, targets, move)
			}
		} else {
			f.rect = targets[focus_first(app, targets, move)]
			f.reveal = FOCUS_REVEAL_FRAMES
		}
		return true
	}
	switch key.key {
	case sdl.K_RETURN, sdl.K_KP_ENTER, sdl.K_SPACE:
		c := center(f.rect)
		left_press(app, c.x, c.y, 1)
		left_release(app)
		return true
	case sdl.K_APPLICATION:
		focus_right_click(app)
		return true
	case sdl.K_F10:
		if shift {
			focus_right_click(app)
			return true
		}
	case sdl.K_ESCAPE:
		if _, confined := focus_region(app); confined {
			// Esc closes the menu as it would anyway; the focus stays.
			return false
		}
		f.active = false
		return true
	}
	if move == .None {
		return false
	}
	targets := focus_candidates(app)
	if !focus_step(app, targets, move) {
		// Nothing further that way on screen: scroll, and try again once drawn.
		c := center(f.rect)
		#partial switch move {
		case .Up:
			wheel_at(app, c.x, c.y, 1)
			f.pending = move
		case .Down:
			wheel_at(app, c.x, c.y, -1)
			f.pending = move
		}
	}
	return true
}

// The menu key or Shift+F10: what a right-click on the focused control does,
// which is the follow and block menu on a card.
@(private = "file")
focus_right_click :: proc(app: ^App) {
	c := center(app.focus.rect)
	if showing(app) == .Browse && app.signed_in {
		browse_right_click(app, c.x, c.y)
	}
}

// The mouse moved to (x, y): far enough from where it was when a key took
// over, it takes over again.
focus_mouse_moved :: proc(app: ^App, x, y: f32) {
	f := &app.focus
	if f.active && (abs(x - f.mouse.x) > FOCUS_MOUSE_SLACK || abs(y - f.mouse.y) > FOCUS_MOUSE_SLACK) {
		f.active = false
	}
}

// Whether the keyboard's focus is on something inside `rect`.
focus_within :: proc(app: ^App, rect: Rect) -> bool {
	f := &app.focus
	c := center(f.rect)
	return f.active && in_rect(rect, c.x, c.y)
}
