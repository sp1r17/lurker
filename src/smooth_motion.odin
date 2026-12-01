package app

import sdl "vendor:sdl3"

// Smooth motion (Layout.smooth_motion): mpv times the video to the screen's
// refreshes, and where they don't divide evenly (60 fps at 144 Hz) blends the
// frames on either side, instead of showing some for longer than others. Not
// with low latency, as it holds frames back.

// The refresh rate to time the video to; 0 for not doing so. `hidden` is for a
// window that can't be seen: its frames don't wait for the screen, which mpv
// relies on.
smooth_motion_rate :: proc(wanted, watching, low_latency, hidden: bool, rate: f64) -> f64 {
	return rate if wanted && watching && !low_latency && !hidden && rate > 0 else 0
}

// A refresh rate in Hz, exactly (59.94 rather than 60) when it's known so: mpv
// plays badly with one that's slightly off. 0 if it isn't known.
refresh_rate :: proc(rounded: f32, numerator, denominator: i32) -> f64 {
	if numerator > 0 && denominator > 0 {
		return f64(numerator) / f64(denominator)
	}
	return max(f64(rounded), 0)
}

// Turns smooth motion on or off as what's playing, the window and the screen it's
// on change. Nothing's ever due: what changes those wakes the main loop.
smooth_motion_tick :: proc(app: ^App) -> (wait_ms: int) {
	rate: f64
	hidden: bool
	if app.layout.smooth_motion && app.screen == .Watch {
		flags := sdl.GetWindowFlags(app.window)
		hidden = .MINIMIZED in flags || .OCCLUDED in flags || .HIDDEN in flags
		if mode := sdl.GetCurrentDisplayMode(sdl.GetDisplayForWindow(app.window)); mode != nil {
			rate = refresh_rate(mode.refresh_rate, i32(mode.refresh_rate_numerator), i32(mode.refresh_rate_denominator))
		}
	}
	low_latency := app.layout.low_latency && !app.watch.playing_vod
	player_set_short_buffer(&app.player, app.layout.smooth_motion && app.screen == .Watch && !low_latency)
	player_set_smooth(&app.player, smooth_motion_rate(app.layout.smooth_motion, app.screen == .Watch, low_latency, hidden, rate))
	return -1
}
