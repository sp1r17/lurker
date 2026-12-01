package app

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"

@(test)
clip_range_is_the_last_minute_kept :: proc(t: ^testing.T) {
	cache := Player_Cache{start = 1000, end = 1100, known = true}
	start, end, ok := clip_range(1090, cache)
	testing.expect(t, ok && start == 1030 && end == 1090)
	// Live can be past the seekable end.
	start, end, ok = clip_range(1101.5, cache)
	testing.expect(t, ok && start == 1040 && end == 1100)
	// Less when rewound near the start of what's kept, or just started.
	start, end, ok = clip_range(1020, cache)
	testing.expect(t, ok && start == 1000 && end == 1020)
	_, _, ok = clip_range(1001, cache)
	testing.expect(t, !ok)
	_, _, ok = clip_range(1090, {})
	testing.expect(t, !ok)
}

@(test)
clip_is_checked_for_being_whole :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	tmp, _ := os.temp_directory(context.temp_allocator)
	path := fmt.tprintf("%s/lurker-clip-test-%d.mp4", tmp, time.now()._nsec)
	defer os.remove(path)
	check :: proc(path: string, data: string) -> bool {
		_ = os.write_entire_file(path, data)
		return mp4_complete(path)
	}
	ftyp :: "\x00\x00\x00\x0cftypisom"
	mdat :: "\x00\x00\x00\x0amdatxx"
	wide :: "\x00\x00\x00\x01mdat\x00\x00\x00\x00\x00\x00\x00\x12xx"
	moov :: "\x00\x00\x00\x0cmoovabcd"
	testing.expect(t, check(path, ftyp + mdat + moov))
	testing.expect(t, check(path, ftyp + wide + moov))
	// Cut short: no index, part of it, or a size never filled in.
	testing.expect(t, !check(path, ftyp + mdat))
	testing.expect(t, !check(path, ftyp + mdat + "\x00\x00\x00\x0cmoovab"))
	testing.expect(t, !check(path, ftyp + mdat + "\x00\x00"))
	testing.expect(t, !check(path, ftyp + "\x00\x00\x00\x00mdatxx" + moov))
	testing.expect(t, !check(path, ""))
	testing.expect(t, !mp4_complete(fmt.tprintf("%s.missing", path)))
}

@(test)
clip_label_says_how_much :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	testing.expect_value(t, clip_saved_label(60, "~/Pictures/Lurker"), "Last minute saved in ~/Pictures/Lurker")
	testing.expect_value(t, clip_saved_label(23, "~/Pictures/Lurker"), "Last 23 seconds saved in ~/Pictures/Lurker")
}
