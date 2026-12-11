package app

import "core:testing"

@(test)
caption_style_follows_settings :: proc(t: ^testing.T) {
	option :: proc(options: [6][2]cstring, name: cstring) -> cstring {
		for o in options {
			if o[0] == name {
				return o[1]
			}
		}
		return ""
	}
	l: Layout
	// The defaults: at the bottom, white on a dark box.
	o := caption_style_options(&l)
	testing.expect_value(t, option(o, "sub-ass-override"), "strip")
	testing.expect_value(t, option(o, "sub-align-y"), "bottom")
	testing.expect_value(t, option(o, "sub-color"), "#FFFFFF")
	testing.expect_value(t, option(o, "sub-border-style"), "background-box")
	testing.expect_value(t, option(o, "sub-font-size"), "40")

	l.caption_position, l.caption_size, l.caption_colour, l.caption_background = .Top, .Large, .Yellow, .Outline
	o = caption_style_options(&l)
	testing.expect_value(t, option(o, "sub-ass-override"), "strip")
	testing.expect_value(t, option(o, "sub-align-y"), "top")
	testing.expect_value(t, option(o, "sub-color"), "#FFFF00")
	testing.expect_value(t, option(o, "sub-border-style"), "outline-and-shadow")
	testing.expect_value(t, option(o, "sub-font-size"), "54")

	// Where the stream puts them: styled, but not stripped of their placement.
	l.caption_position = .Stream
	testing.expect_value(t, option(caption_style_options(&l), "sub-ass-override"), "force")
}
