package app

// Catching up after a live stream stalls (Layout.catch_up_off): the stall leaves
// it further behind live, for good, with the video that came in late waiting in
// the buffer (a 10 s stall left 6 to 8 s of each). It plays slightly faster
// until it's as far behind as before. Never after rewinding or pausing: that's
// where the user wants it.
//
// It takes both being further behind and having that much more buffered. Further
// behind alone can be video that never came (an ad cut out, say); playing faster
// would then only use up what keeps the stream from stalling.

CATCH_UP_SPEED :: 1.05
// How far behind where it was the stream must be, with as much to spare, to
// start; and how near to either running out to stop.
CATCH_UP_START :: 1.5
CATCH_UP_STOP :: 0.25
// Further behind than this isn't a stall, but the stream's own time changing.
CATCH_UP_MOST :: 60.0
// The stream arrives unevenly (6 s at a time without low latency), so what's
// buffered is told by the least in one or two of these, in seconds.
CATCH_UP_WINDOW :: 7.0

Catch_Up :: struct {
	// How far behind the stream was when it had settled, as a lag (see
	// live_rewind.odin), and the least buffered then, in seconds; nil until it
	// has.
	home:         f64,
	usual:        Maybe(f64),
	// The least buffered in this window and the one before (nil until there's
	// been one), and when this one began (nil for not begun).
	low:          f64,
	last_low:     Maybe(f64),
	window_start: Maybe(f64),
	// How many windows have ended since they were started over.
	windows:      int,
	// Playing faster now.
	active:       bool,
}

// Starts the windows over.
@(private = "file")
windows_reset :: proc(c: ^Catch_Up) {
	c.last_low = nil
	c.window_start = nil
	c.windows = 0
}

// Takes the player's `lag` and what it has buffered `ahead`, in seconds, at
// `now`. Without `steady` (rewound, paused or seeking) it doesn't catch up, and
// what's buffered says nothing. Returns whether to play faster.
catch_up_update :: proc(c: ^Catch_Up, now, lag, ahead: f64, steady: bool) -> bool {
	if !steady {
		windows_reset(c)
		c.active = false
		return false
	}
	start, begun := c.window_start.?
	switch {
	case !begun:
		c.window_start = now
		c.low = ahead
	case now - start >= CATCH_UP_WINDOW:
		c.last_low = c.low
		c.windows += 1
		c.window_start = now
		c.low = ahead
	case:
		c.low = min(c.low, ahead)
	}

	usual, settled := c.usual.?
	// Not settled yet, or the stream's time moved: where it is now is home, once
	// it has stayed there for a while.
	if moved := lag - c.home; !begun && !settled {
		c.home = lag
	} else if moved < -CATCH_UP_START || moved > CATCH_UP_MOST || (!settled && abs(moved) >= CATCH_UP_STOP) {
		c^ = {home = lag}
		return false
	}
	last_low, known := c.last_low.?
	if !known {
		c.active = false
		return false
	}
	low := min(c.low, last_low)
	if !settled {
		// Not from the first window, when the buffer is still filling: too low
		// a usual makes what it needs look like something to spare.
		if c.windows >= 2 {
			c.usual = low
		}
		return false
	}
	behind := lag - c.home
	spare := low - usual
	if c.active {
		c.active = min(behind, spare) > CATCH_UP_STOP
	} else {
		c.active = min(behind, spare) >= CATCH_UP_START
	}
	return c.active
}

// Plays the live stream faster, or not, as it needs. From live_rewind_tick.
catch_up_tick :: proc(app: ^App, now: f64) {
	w := &app.watch
	position, has_position := app.player.position.?
	ahead, has_ahead := app.player.stats.buffer.?
	steady := has_position && has_ahead && !app.layout.catch_up_off && !w.rewind.behind && w.rewind.seek == nil && !player_paused(&app.player)
	was := w.catch_up.active
	active := catch_up_update(&w.catch_up, now, now - position, ahead, steady)
	if active != was {
		player_set_speed(&app.player, CATCH_UP_SPEED if active else 1)
	}
	if active {
		// Live, for rewinding, comes nearer with it.
		w.rewind.lag = now - position
	}
}
