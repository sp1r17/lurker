package app

// Themes: Dark (Lurker's own), or Black for OLED screens, with an accent colour
// for buttons, links, selection and focus. The colours they change are
// variables (BROWSE_BACKGROUND and the rest) that apply_theme sets; everything
// else is the same in each. Text meets WCAG's 4.5:1 on every surface of both
// themes, as does BUTTON_TEXT on each accent's buttons (theme_test.odin).

Theme :: enum {
	Dark,
	Black,
}

THEME_LABELS :: [Theme]string {
	.Dark  = "Dark",
	.Black = "Black (OLED)",
}

Accent :: enum {
	Purple,
	Blue,
	Green,
	Orange,
	Pink,
	Red,
}

// Labels on filled buttons and badges (the accent's, LIVE_RED, MENTION_BADGE,
// predictions'): white, as BROWSE_TEXT falls short of 4.5:1 on some of them.
BUTTON_TEXT :: Color{0xff, 0xff, 0xff, 255}
// Red text (LIVE, Unfollow, errors): LIVE_RED is too dark to read as text on
// the dark surfaces, though fine as a dot or behind BUTTON_TEXT.
RED_TEXT :: Color{0xff, 0x80, 0x80, 255}

// Text in the accent (links, values, tabs), its buttons, and those hovered.
@(rodata)
ACCENTS := [Accent]struct {
	text, button, hover: Color,
} {
	.Purple = {{0xbf, 0x94, 0xff, 255}, {0x91, 0x47, 0xff, 255}, {0x77, 0x2c, 0xe8, 255}},
	.Blue   = {{0x8f, 0xb8, 0xff, 255}, {0x2f, 0x6f, 0xe0, 255}, {0x24, 0x59, 0xbd, 255}},
	.Green  = {{0x7f, 0xdc, 0x9a, 255}, {0x15, 0x80, 0x3d, 255}, {0x11, 0x66, 0x32, 255}},
	.Orange = {{0xff, 0xb4, 0x6b, 255}, {0xb4, 0x54, 0x0a, 255}, {0x92, 0x44, 0x08, 255}},
	.Pink   = {{0xff, 0x8f, 0xc8, 255}, {0xc2, 0x30, 0x7f, 255}, {0xa0, 0x27, 0x68, 255}},
	.Red    = {{0xff, 0x8f, 0x8f, 255}, {0xc6, 0x28, 0x28, 255}, {0xa3, 0x20, 0x20, 255}},
}

// The surfaces each theme has: what's behind everything, the chat, cards and
// rows, inputs, menus and popups.
@(private)
Surfaces :: struct {
	browse_background, card_hover, placeholder:         Color,
	chat_background, chat_header, chat_divider:         Color,
	more_bar, tooltip, picker:                          Color,
	card, card_border, input, menu_hover, toggle:       Color,
	following, following_hover:                         Color,
}

@(private, rodata)
SURFACES := [Theme]Surfaces {
	.Dark = {
		browse_background = {0x0e, 0x0e, 0x10, 255},
		card_hover        = {0x26, 0x26, 0x2c, 255},
		placeholder       = {0x1f, 0x1f, 0x23, 255},
		chat_background   = {0x18, 0x18, 0x1b, 255},
		chat_header       = {0x1f, 0x1f, 0x23, 255},
		chat_divider      = {0x0e, 0x0e, 0x10, 255},
		more_bar          = {0x2a, 0x2a, 0x30, 235},
		tooltip           = {0x0e, 0x0e, 0x10, 245},
		picker            = {0x0e, 0x0e, 0x10, 255},
		card              = {0x18, 0x18, 0x1b, 250},
		card_border       = {0x3a, 0x3a, 0x40, 255},
		input             = {0x26, 0x26, 0x2c, 255},
		menu_hover        = {0x3a, 0x3a, 0x44, 255},
		toggle            = {0x18, 0x18, 0x1b, 220},
		following         = {0x3a, 0x3a, 0x44, 255},
		following_hover   = {0x4a, 0x4a, 0x56, 255},
	},
	// Pure black where it's large, so OLED pixels are off; rows and inputs just
	// lift off it.
	.Black = {
		browse_background = {0x00, 0x00, 0x00, 255},
		card_hover        = {0x1a, 0x1a, 0x1e, 255},
		placeholder       = {0x0f, 0x0f, 0x12, 255},
		chat_background   = {0x00, 0x00, 0x00, 255},
		chat_header       = {0x0f, 0x0f, 0x12, 255},
		chat_divider      = {0x1a, 0x1a, 0x1e, 255},
		more_bar          = {0x1f, 0x1f, 0x24, 240},
		tooltip           = {0x00, 0x00, 0x00, 245},
		picker            = {0x00, 0x00, 0x00, 255},
		card              = {0x0a, 0x0a, 0x0c, 250},
		card_border       = {0x2e, 0x2e, 0x34, 255},
		input             = {0x16, 0x16, 0x1a, 255},
		menu_hover        = {0x26, 0x26, 0x2e, 255},
		toggle            = {0x0a, 0x0a, 0x0c, 225},
		following         = {0x2a, 0x2a, 0x32, 255},
		following_hover   = {0x3a, 0x3a, 0x44, 255},
	},
}

// Sets the theme's and accent's colours. Called at start and on each change.
apply_theme :: proc(theme: Theme, accent: Accent) {
	s := SURFACES[theme]
	BROWSE_BACKGROUND = s.browse_background
	BROWSE_CARD_HOVER = s.card_hover
	BROWSE_PLACEHOLDER = s.placeholder
	CHAT_BACKGROUND = s.chat_background
	CHAT_HEADER = s.chat_header
	CHAT_DIVIDER = s.chat_divider
	CHAT_MORE_BAR = s.more_bar
	CHAT_TOOLTIP_BACKGROUND = s.tooltip
	PICKER_BACKGROUND = s.picker
	USER_CARD_BACKGROUND = s.card
	USER_CARD_BORDER = s.card_border
	INPUT_BACKGROUND = s.input
	MENU_HOVER = s.menu_hover
	CHAT_TOGGLE_BACKGROUND = s.toggle
	FOLLOWING_BUTTON = s.following
	FOLLOWING_BUTTON_HOVER = s.following_hover

	a := ACCENTS[accent]
	BROWSE_ACCENT = a.text
	SIGN_IN_BUTTON = a.button
	SIGN_IN_BUTTON_HOVER = a.hover
	SELECTION_BACKGROUND = {a.button.r, a.button.g, a.button.b, 110}
	POLL_FILL = {a.button.r, a.button.g, a.button.b, 85}
	POLL_WINNER_FILL = {a.button.r, a.button.g, a.button.b, 160}
}
