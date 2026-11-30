package app

import "core:testing"

@(private = "file")
CACHE :: Player_Cache{start = 1000, end = 1058, known = true}

// Playing live at position 1060, when the clock says 100.
@(private = "file")
live :: proc() -> (b: Live_Rewind) {
	live_rewind_update(&b, 90, 1050.0, false, CACHE)
	live_rewind_update(&b, 100, 1060.0, false, CACHE)
	return
}

@(test)
live_rewind_parses_the_cache :: proc(t: ^testing.T) {
	c := parse_player_cache(`{"cache-end":1060.5,"seekable-ranges":[{"start":1000.0,"end":1058.0},{"start":10.0,"end":20.0}],"eof":false,"fw-bytes":1234,"total-bytes":99}`)
	testing.expect_value(t, c, Player_Cache{start = 1000, end = 1058, known = true, ahead_bytes = 1234})
	testing.expect(t, !parse_player_cache(`{"seekable-ranges":[],"fw-bytes":5}`).known)
	testing.expect(t, !parse_player_cache("").known)
	testing.expect(t, !parse_player_cache("nonsense").known)
}

@(test)
live_rewind_counts_seeks_and_pauses :: proc(t: ^testing.T) {
	b := live()
	_, behind, ok := live_rewind_at(b, 100, 1060.0)
	testing.expect(t, ok && behind == 0 && !b.behind)
	// A stall while live isn't being rewound.
	live_rewind_update(&b, 103, 1060.0, false, CACHE)
	testing.expect(t, !b.behind)

	b = live()
	b.behind = true
	b.seek = Live_Seek{target = 1050, at = 100}
	// Before mpv gets there, its old position doesn't count as back at live.
	live_rewind_update(&b, 100.25, 1060.25, false, CACHE)
	testing.expect(t, b.behind && b.seek != nil)
	live_rewind_update(&b, 101, 1051.0, false, CACHE)
	testing.expect(t, b.behind && b.seek == nil)
	_, behind, _ = live_rewind_at(b, 101, 1051.0)
	testing.expect_value(t, behind, 10)
	// Pausing adds to it.
	live_rewind_update(&b, 106, 1051.0, true, CACHE)
	_, behind, _ = live_rewind_at(b, 106, 1051.0)
	testing.expect_value(t, behind, 15)

	// Pausing alone leaves live; a moment's pause doesn't.
	b = live()
	live_rewind_update(&b, 100.5, 1060.0, true, CACHE)
	testing.expect(t, b.behind)
	live_rewind_update(&b, 101, 1060.5, false, CACHE)
	testing.expect(t, !b.behind)
}

@(test)
live_rewind_goes_back_to_live :: proc(t: ^testing.T) {
	b := live()
	b.behind = true
	b.seek = Live_Seek{target = 1060, forward = true, to_live = true, at = 100}
	_, behind, _ := live_rewind_at(b, 100, 1040.0)
	testing.expect_value(t, behind, 0)
	live_rewind_update(&b, 100.25, 1040.0, false, CACHE)
	testing.expect(t, b.behind && b.seek != nil)
	live_rewind_update(&b, 101, 1060.0, false, CACHE)
	testing.expect(t, !b.behind && b.seek == nil)

	// Landing a little late doesn't make that live for the next time, but a
	// stall does.
	lag := b.lag
	live_rewind_update(&b, 102, 1060.75, false, CACHE)
	testing.expect_value(t, b.lag, lag)
	live_rewind_update(&b, 105, 1060.75, false, CACHE)
	testing.expect_value(t, b.lag.? or_else 0, 105 - 1060.75)

	// A seek mpv ignored is given up on, still behind.
	b = live()
	b.behind = true
	b.seek = Live_Seek{target = 1060, forward = true, to_live = true, at = 100}
	live_rewind_update(&b, 100 + LIVE_SEEK_WAIT, 1045.0, false, CACHE)
	testing.expect(t, b.behind && b.seek == nil)
}

@(test)
live_rewind_notices_a_full_buffer :: proc(t: ^testing.T) {
	b := live()
	full := CACHE
	full.ahead_bytes = LIVE_AHEAD_BYTES
	live_rewind_update(&b, 101, 1061.0, false, full)
	testing.expect(t, b.full)
	// Until the stream starts again.
	live_rewind_update(&b, 102, 1062.0, false, CACHE)
	testing.expect(t, b.full)
}

@(test)
live_rewind_stays_within_what_is_kept :: proc(t: ^testing.T) {
	Case :: struct {
		target, pos, behind, to: f64,
		live:                    bool,
	}
	cases := [?]Case {
		// Back from live, and from the start of what's kept.
		{1050, 1060, 0, 1050, false},
		{995, 1005, 55, 1000, false},
		// Past the seekable end, but back from the position.
		{1059.5, 1062, 0, 1058, false},
		// On, and on to live; more than that is live too.
		{1040, 1030, 30, 1040, false},
		{1060, 1050, 10, 1060, true},
		{1070, 1060, 0, 1060, true},
	}
	for c in cases {
		to, is_live := live_rewind_target(c.target, c.pos, c.behind, CACHE)
		testing.expectf(t, to == c.to && is_live == c.live, "%v: got %v, %v", c, to, is_live)
	}
}
