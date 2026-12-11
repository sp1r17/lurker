package app

// How Twitch's closed captions look (Layout.captions turns them on). They come
// as subtitles that place themselves, at the top left on most streams; mpv's
// own placement only counts once their tags are stripped, which also drops
// any italics in them.

Caption_Position :: enum {
	Bottom,
	Top,
	// Where the stream puts them, only their colour and size changed.
	Stream,
}

Caption_Size :: enum {
	Medium,
	Small,
	Large,
}

Caption_Colour :: enum {
	White,
	Yellow,
	Cyan,
	Green,
}

Caption_Background :: enum {
	// A dark box behind each line, as on TV.
	Box,
	// Outlined text, with nothing behind it.
	Outline,
}

CAPTION_POSITION_LABELS :: [Caption_Position]string {
	.Bottom = "Bottom",
	.Top    = "Top",
	.Stream = "As the stream sends them",
}

CAPTION_SIZE_LABELS :: [Caption_Size]string {
	.Small  = "Small",
	.Medium = "Medium",
	.Large  = "Large",
}

CAPTION_COLOUR_LABELS :: [Caption_Colour]string {
	.White  = "White",
	.Yellow = "Yellow",
	.Cyan   = "Cyan",
	.Green  = "Green",
}

CAPTION_BACKGROUND_LABELS :: [Caption_Background]string {
	.Box     = "Dark box",
	.Outline = "Outline only",
}

// mpv's sub-font-size for each size: its scaled pixels at a 720-pixel-high
// video, where its own default is 38.
@(private = "file")
CAPTION_FONT_SIZES :: [Caption_Size]cstring {
	.Small  = "30",
	.Medium = "40",
	.Large  = "54",
}

@(private = "file")
CAPTION_COLOURS :: [Caption_Colour]cstring {
	.White  = "#FFFFFF",
	.Yellow = "#FFFF00",
	.Cyan   = "#00FFFF",
	.Green  = "#00FF00",
}

// The mpv options, as name and value, that make captions look as `l` says.
caption_style_options :: proc(l: ^Layout) -> [6][2]cstring {
	sizes := CAPTION_FONT_SIZES
	colours := CAPTION_COLOURS
	// "force" applies mpv's style but leaves the stream's placement; "strip"
	// takes all of it away.
	override: cstring = "force" if l.caption_position == .Stream else "strip"
	align_y: cstring = "top" if l.caption_position == .Top else "bottom"
	border: cstring = "outline-and-shadow" if l.caption_background == .Outline else "background-box"
	return {
		{"sub-ass-override", override},
		{"sub-align-x", "center"},
		{"sub-align-y", align_y},
		{"sub-font-size", sizes[l.caption_size]},
		{"sub-color", colours[l.caption_colour]},
		{"sub-border-style", border},
	}
}

// Styles the player's captions as the settings say.
player_set_caption_style :: proc(p: ^Player, l: ^Layout) {
	for option in caption_style_options(l) {
		player_command(p, {"set", option[0], option[1]})
	}
}
