package app

import "core:math"
import "core:slice"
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

// The opaque surfaces text is drawn on, in both themes.
@(private = "file")
text_surfaces :: proc(theme: Theme) -> []Color {
	s := SURFACES[theme]
	return slice.clone([]Color{s.browse_background, s.card_hover, s.placeholder, s.chat_background, s.chat_header, s.picker, s.input, s.menu_hover, {s.card.r, s.card.g, s.card.b, 255}, {s.tooltip.r, s.tooltip.g, s.tooltip.b, 255}}, context.temp_allocator)
}

// WCAG's 4.5:1 for every accent: BUTTON_TEXT on its buttons, and its text on
// every surface of both themes.
@(test)
accents_are_readable :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for a, accent in ACCENTS {
		testing.expectf(t, contrast(BUTTON_TEXT, a.button) >= 4.5, "%v: button text on its button is %.2f", accent, contrast(BUTTON_TEXT, a.button))
		testing.expectf(t, contrast(BUTTON_TEXT, a.hover) >= 4.5, "%v: button text on its hover is %.2f", accent, contrast(BUTTON_TEXT, a.hover))
		for theme in Theme {
			for background in text_surfaces(theme) {
				testing.expectf(t, contrast(a.text, background) >= 4.5, "%v: its text on %v is %.2f", accent, background, contrast(a.text, background))
			}
		}
	}
}

// WCAG's 4.5:1 for the text colours the themes don't change, on every surface,
// and for BUTTON_TEXT on the fills it's drawn on besides the accent's.
@(test)
text_is_readable :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	texts := [?]Color{BROWSE_TEXT, BROWSE_DIM_TEXT, CHAT_TEXT, CHAT_SYSTEM_TEXT, CHAT_LINK, RED_TEXT, PREDICTION_BLUE_TEXT, PREDICTION_PINK_TEXT}
	for theme in Theme {
		for background in text_surfaces(theme) {
			for text in texts {
				testing.expectf(t, contrast(text, background) >= 4.5, "%v on %v (%v) is %.2f", text, background, theme, contrast(text, background))
			}
		}
	}
	for fill in ([]Color{LIVE_RED, MENTION_BADGE, PREDICTION_BLUE, PREDICTION_PINK}) {
		testing.expectf(t, contrast(BUTTON_TEXT, fill) >= 4.5, "button text on %v is %.2f", fill, contrast(BUTTON_TEXT, fill))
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
