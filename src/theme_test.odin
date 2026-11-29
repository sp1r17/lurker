package app

import "core:math"
import "core:testing"

// The only test that changes the theme's colours, so none race.
@(test)
dark_purple_is_lurkers_own_colours :: proc(t: ^testing.T) {
	before := [?]Color {
		BROWSE_BACKGROUND, BROWSE_CARD_HOVER, BROWSE_PLACEHOLDER, CHAT_BACKGROUND, CHAT_HEADER, CHAT_DIVIDER, CHAT_MORE_BAR,
		CHAT_TOOLTIP_BACKGROUND, PICKER_BACKGROUND, USER_CARD_BACKGROUND, USER_CARD_BORDER, INPUT_BACKGROUND, MENU_HOVER,
		CHAT_TOGGLE_BACKGROUND, FOLLOWING_BUTTON, FOLLOWING_BUTTON_HOVER, BROWSE_ACCENT, SIGN_IN_BUTTON, SIGN_IN_BUTTON_HOVER,
		SELECTION_BACKGROUND, POLL_FILL, POLL_WINNER_FILL,
	}
	apply_theme(.Black, .Green)
	testing.expect_value(t, BROWSE_BACKGROUND, Color{0, 0, 0, 255})
	testing.expect_value(t, CHAT_BACKGROUND, Color{0, 0, 0, 255})
	testing.expect(t, SIGN_IN_BUTTON != before[17])
	apply_theme(.Dark, .Purple)
	after := [?]Color {
		BROWSE_BACKGROUND, BROWSE_CARD_HOVER, BROWSE_PLACEHOLDER, CHAT_BACKGROUND, CHAT_HEADER, CHAT_DIVIDER, CHAT_MORE_BAR,
		CHAT_TOOLTIP_BACKGROUND, PICKER_BACKGROUND, USER_CARD_BACKGROUND, USER_CARD_BORDER, INPUT_BACKGROUND, MENU_HOVER,
		CHAT_TOGGLE_BACKGROUND, FOLLOWING_BUTTON, FOLLOWING_BUTTON_HOVER, BROWSE_ACCENT, SIGN_IN_BUTTON, SIGN_IN_BUTTON_HOVER,
		SELECTION_BACKGROUND, POLL_FILL, POLL_WINNER_FILL,
	}
	for c, i in before {
		testing.expectf(t, after[i] == c, "colour %d: %v after, %v before", i, after[i], c)
	}
}

@(private = "file")
luminance :: proc(c: Color) -> f64 {
	channel :: proc(v: u8) -> f64 {
		x := f64(v) / 255
		return x / 12.92 if x <= 0.03928 else math.pow((x + 0.055) / 1.055, 2.4)
	}
	return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
}

@(private = "file")
contrast :: proc(a, b: Color) -> f64 {
	la, lb := luminance(a), luminance(b)
	return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
}

// WCAG's 4.5:1 for every accent: white on its buttons, its text on both themes'
// backgrounds.
@(test)
accents_are_readable :: proc(t: ^testing.T) {
	white := Color{255, 255, 255, 255}
	for a, accent in ACCENTS {
		testing.expectf(t, contrast(white, a.button) >= 4.5, "%v: white on its button is %.2f", accent, contrast(white, a.button))
		testing.expectf(t, contrast(white, a.hover) >= 4.5, "%v: white on its hover is %.2f", accent, contrast(white, a.hover))
		for background in ([]Color{{0x0e, 0x0e, 0x10, 255}, {0, 0, 0, 255}, {0x1f, 0x1f, 0x23, 255}}) {
			testing.expectf(t, contrast(a.text, background) >= 4.5, "%v: its text on %v is %.2f", accent, background, contrast(a.text, background))
		}
	}
}

@(test)
theme_is_saved :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	l: Layout
	defer layout_destroy(&l)
	parse_layout(transmute([]byte)string(`{"theme":"Black","accent":"Orange"}`), &l)
	testing.expect_value(t, l.theme, Theme.Black)
	testing.expect_value(t, l.accent, Accent.Orange)
	m: Layout
	defer layout_destroy(&m)
	parse_layout(transmute([]byte)string(`{"theme":"Neon","accent":"Plaid"}`), &m)
	testing.expect_value(t, m.theme, Theme.Dark)
	testing.expect_value(t, m.accent, Accent.Purple)
}
