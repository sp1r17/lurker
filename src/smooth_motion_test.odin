package app

import "core:testing"

@(test)
smooth_motion_only_when_it_can :: proc(t: ^testing.T) {
	testing.expect_value(t, smooth_motion_rate(true, true, false, false, 144), 144)
	// Off, browsing, with low latency, hidden, or on a screen of unknown rate.
	testing.expect_value(t, smooth_motion_rate(false, true, false, false, 144), 0)
	testing.expect_value(t, smooth_motion_rate(true, false, false, false, 144), 0)
	testing.expect_value(t, smooth_motion_rate(true, true, true, false, 144), 0)
	testing.expect_value(t, smooth_motion_rate(true, true, false, true, 144), 0)
	testing.expect_value(t, smooth_motion_rate(true, true, false, false, 0), 0)
}

@(test)
refresh_rate_is_exact_when_known :: proc(t: ^testing.T) {
	testing.expect_value(t, refresh_rate(59.94, 60000, 1001), 60000.0 / 1001.0)
	testing.expect_value(t, refresh_rate(144, 0, 0), 144)
	testing.expect_value(t, refresh_rate(144, 144, 0), 144)
	testing.expect_value(t, refresh_rate(0, 0, 0), 0)
}
