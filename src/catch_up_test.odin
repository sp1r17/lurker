package app

import "core:testing"

// Plays from `now^` for `seconds` at a steady lag, the buffer swinging between
// `low` and 4 s more every 6 s, as without low latency. Returns whether it ever
// wanted to play faster.
@(private = "file")
play :: proc(c: ^Catch_Up, now: ^f64, seconds, lag, low: f64, steady := true) -> (ever: bool) {
	for end := now^ + seconds; now^ < end; now^ += 0.25 {
		swing := now^ - f64(int(now^ / 6)) * 6
		if catch_up_update(c, now^, lag, low + 4 - swing * 4 / 6, steady) {
			ever = true
		}
	}
	return
}

@(test)
catch_up_after_a_stall :: proc(t: ^testing.T) {
	c: Catch_Up
	now := 0.0
	testing.expect(t, !play(&c, &now, 30, 100, 1))
	testing.expect(t, c.usual != nil)
	// Stalled: nothing buffered and ever further behind.
	for i in 0 ..< 24 {
		testing.expect(t, !catch_up_update(&c, now, 100 + f64(i) * 0.25, 0, true))
		now += 0.25
	}
	// Not at once, while it may stall again.
	testing.expect(t, !play(&c, &now, 5, 106, 7))
	testing.expect(t, play(&c, &now, 20, 106, 7))
	testing.expect(t, c.active)
	// Caught up, playing on as before.
	lag, low := 106.0, 7.0
	for c.active && now < 1000 {
		play(&c, &now, 1, lag, low)
		lag -= 0.05
		low -= 0.05
	}
	testing.expectf(t, lag > 99.9 && lag < 101, "stopped at lag %v", lag)
	testing.expect(t, !play(&c, &now, 60, lag, low))
}

@(test)
catch_up_needs_something_to_spare :: proc(t: ^testing.T) {
	c: Catch_Up
	now := 0.0
	play(&c, &now, 30, 100, 1)
	// Further behind, with no more buffered: video that never came.
	testing.expect(t, !play(&c, &now, 60, 110, 1))
	// More buffered, but no further behind.
	c = {}
	play(&c, &now, 30, 100, 1)
	testing.expect(t, !play(&c, &now, 60, 100, 8))
	// What there is to spare running out stops it.
	c = {}
	play(&c, &now, 30, 100, 1)
	play(&c, &now, 30, 106, 7)
	testing.expect(t, c.active)
	catch_up_update(&c, now, 106, 0.5, true)
	testing.expect(t, !c.active)
}

@(test)
catch_up_leaves_rewinding_alone :: proc(t: ^testing.T) {
	c: Catch_Up
	now := 0.0
	play(&c, &now, 30, 100, 1)
	testing.expect(t, !play(&c, &now, 60, 130, 31, steady = false))
	// Back at live: what was buffered while rewound doesn't count.
	testing.expect(t, !play(&c, &now, 60, 100.2, 1))
	// Rewinding while catching up stops it at once.
	play(&c, &now, 30, 106, 7)
	testing.expect(t, c.active)
	testing.expect(t, !catch_up_update(&c, now, 116, 17, false))
}

@(test)
catch_up_follows_the_stream_changing_its_time :: proc(t: ^testing.T) {
	c: Catch_Up
	now := 0.0
	play(&c, &now, 30, 100, 1)
	for lag in ([?]f64{5000, 40}) {
		testing.expect(t, !play(&c, &now, 30, lag, 8))
		testing.expect_value(t, c.home, lag)
	}
	// Stalled before it had settled: home is after the stall.
	c = {}
	play(&c, &now, 3, 100, 1)
	testing.expect(t, !play(&c, &now, 60, 106, 7))
	testing.expect_value(t, c.home, 106)
}

@(test)
catch_up_ignores_the_buffer_filling_at_the_start :: proc(t: ^testing.T) {
	c: Catch_Up
	now := 0.0
	// Nearly empty at first, then never under 2 s.
	for ; now < 2; now += 0.25 {
		catch_up_update(&c, now, 100, 0.1, true)
	}
	play(&c, &now, 40, 100, 2)
	usual, settled := c.usual.?
	testing.expectf(t, settled && usual >= 2, "usual is %v", c.usual)
	// So being further behind doesn't make that 2 s something to spare.
	testing.expect(t, !play(&c, &now, 60, 110, 2))
}
