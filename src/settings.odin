package app

import "core:fmt"
import "core:slice"
import "core:strings"
import sdl "vendor:sdl3"

// The switches on the Settings page.
Setting_Switch :: enum {
	Notifications,
	Update_Checks,
	Low_Latency,
	Follow_Raids,
	Chat_Timestamps,
	Chat_Highlight_Staff,
	Chat_Hide_Bots,
	Chat_Alternate_Lines,
	Chat_Hide_Badges,
	Chat_Highlight_Own,
	Chat_Separators,
	Chat_Still_Emotes,
	Chat_Chatter_Count,
	Chat_Mention_Sound,
	Chat_Mention_Flash,
	Chat_Pinned,
	Chat_Prediction,
	Chat_Poll,
	Chat_Mod_Buttons,
	Chat_Link_Previews,
	Chat_Logs,
	Chat_Overlay,
	Chat_Sync,
	Next_Clip,
	Stream_Previews,
	Mini_Player,
	Watch_Points,
	Normalize_Audio,
	Notify_Changes,
	Auto_Quality,
	Catch_Up,
	Smooth_Motion,
	Captions,
	Claim_Bonus,
	Claim_Drops,
}

// Settings with a few values, shown as the value; a click moves to the next.
Setting_Choice :: enum {
	Latency_Buffer,
	Max_Quality,
	Video_Enhancement,
	Audio_Device,
	Audio_Delay,
	Caption_Position,
	Caption_Size,
	Caption_Colour,
	Caption_Background,
	Chat_Overlay_Position,
	Chat_Overlay_Size,
	Chat_Overlay_Background,
	Notify_For,
	Streamer_Mode,
	Start_View,
	Theme,
	Accent,
}

// The Settings page's lists, each with a box to add to it and a button on each
// entry to take it out.
Setting_List :: enum {
	Highlights,
	// Chosen people and badges, each in a colour (chat_highlights.odin).
	Highlight_People,
	Highlight_Badges,
	Ignored,
	// Phrases that hide messages, or are replaced (chat_ignores.odin).
	Ignored_Phrases,
	// Names of the user's own for people (chat_nicknames.odin).
	Nicknames,
	// The user's own chat commands (chat_custom.odin).
	Custom_Commands,
	Blocked_Channels,
	Blocked_Categories,
	// The channels muted, or chosen, for live notifications (Layout.notify_only).
	Notify_Channels,
}

// Everything that's set once and kept: switches, the text size, the language,
// chat highlights and ignores, what's blocked, and signing out.
Settings_Page :: struct {
	// Where its back button goes.
	back_view:  Browse_View,
	inputs:     [Setting_List]Text_Input,
	box_scroll: [Setting_List]f32,
	// Set while drawing.
	boxes:      [Setting_List]Rect,
	remove:     [Setting_List][dynamic]Rect,
	// Each chosen person's or badge's colour, clicked to change it.
	swatches:   [Setting_List][dynamic]Rect,
	switches:   [Setting_Switch]Rect,
	choices:    [Setting_Choice]Rect,
	// Each action's key, clicked to change it (bindings.odin).
	shortcuts:  [Shortcut_Action]Rect,
	smaller:    Rect,
	larger:     Rect,
	copy_log:   Rect,
	log_folder: Rect,
	chat_logs_folder: Rect,
	// When the Copy log button goes back from saying "Copied", in assets.now_ms.
	copied_until: int,
	// What the setting under the mouse does, and since when it's been there
	// (draw_setting_tip).
	tip:          string,
	tip_since:    int,
}

// How wide a setting's description can be, in logical pixels.
SETTING_TIP_WIDTH :: 420

LOG_COPIED_MS :: 2000

// When the "Copied" on the Copy log button is due to go, for the main loop.
settings_wait :: proc(app: ^App) -> int {
	left := app.browse.settings.copied_until - app.assets.now_ms
	return left if left > 0 else -1
}

settings_page_destroy :: proc(p: ^Settings_Page) {
	for list in Setting_List {
		input_destroy(&p.inputs[list])
		delete(p.remove[list])
		delete(p.swatches[list])
	}
}

browse_open_settings :: proc(app: ^App) {
	b := &app.browse
	if b.view == .Settings {
		return
	}
	app.rebinding = nil
	if b.view == .Search {
		browse_search_close(app)
	}
	b.settings.back_view = b.view
	b.settings.tip = ""
	b.view = .Settings
	b.hovered = -1
}

settings_back :: proc(app: ^App) {
	b := &app.browse
	settings_unfocus(app)
	b.view = b.settings.back_view
	b.hovered = -1
}

// The add box being typed in, if any.
settings_focused :: proc(b: ^Browse) -> (list: Setting_List, ok: bool) {
	for l in Setting_List {
		if b.settings.inputs[l].focused {
			return l, true
		}
	}
	return {}, false
}

settings_typing :: proc(b: ^Browse) -> bool {
	_, typing := settings_focused(b)
	return typing
}

@(private = "file")
settings_focus :: proc(app: ^App, list: Setting_List) {
	browse_search_unfocus(app)
	settings_unfocus(app)
	app.browse.settings.inputs[list].focused = true
	_ = sdl.StartTextInput(app.window)
}

settings_unfocus :: proc(app: ^App) {
	p := &app.browse.settings
	if _, focused := settings_focused(&app.browse); !focused {
		return
	}
	for list in Setting_List {
		p.inputs[list].focused = false
	}
	_ = sdl.StopTextInput(app.window)
}

settings_text :: proc(app: ^App, text: string) {
	if list, ok := settings_focused(&app.browse); ok {
		input_insert(&app.browse.settings.inputs[list], text)
	}
}

// Keys while typing in an add box: Enter adds what's typed, Esc stops typing.
settings_key :: proc(app: ^App, key: sdl.KeyboardEvent) {
	list, ok := settings_focused(&app.browse)
	if !ok {
		return
	}
	ti := &app.browse.settings.inputs[list]
	switch key.key {
	case sdl.K_ESCAPE:
		settings_unfocus(app)
	case sdl.K_RETURN, sdl.K_KP_ENTER:
		if settings_add(app, list, input_text(ti)) {
			input_clear(ti)
		}
	case:
		text_box_key(ti, key)
	}
}

// The entries of `list`.
@(private = "file")
settings_entries :: proc(app: ^App, list: Setting_List) -> []string {
	switch list {
	case .Highlights:
		return app.layout.chat.highlights[:]
	case .Highlight_People:
		return highlight_entry_names(app.layout.chat.people[:])
	case .Highlight_Badges:
		return highlight_entry_names(app.layout.chat.badges[:])
	case .Ignored:
		return app.layout.chat.ignored[:]
	case .Ignored_Phrases:
		return app.layout.chat.ignored_phrases[:]
	case .Nicknames:
		return nickname_entries(app.layout.chat.nicknames[:])
	case .Custom_Commands:
		return app.layout.chat.commands[:]
	case .Blocked_Channels:
		return blocked_list(&app.blocked, .Channel)[:]
	case .Blocked_Categories:
		return blocked_list(&app.blocked, .Category)[:]
	case .Notify_Channels:
		l := &app.layout
		return l.notify_chosen[:] if l.notify_only else l.notify_muted[:]
	}
	return nil
}

// Adds what was typed in `list`'s box, as the chat commands and the right-click
// menu would. Returns whether it was taken.
settings_add :: proc(app: ^App, list: Setting_List, typed: string) -> bool {
	text := strings.trim_space(typed)
	switch list {
	case .Highlights:
		phrase := normalize_phrase(text)
		if phrase == "" {
			return false
		}
		rule_add(&app.layout.chat.highlights, phrase)
		layout_save(&app.layout)
		return true
	case .Highlight_People:
		login := strings.to_lower(strings.trim_left(text, "@"), context.temp_allocator)
		if !valid_login(login) {
			return false
		}
		highlight_entry_add(&app.layout.chat.people, login)
		layout_save(&app.layout)
		return true
	case .Highlight_Badges:
		set := badge_set_name(text)
		if set == "" {
			return false
		}
		highlight_entry_add(&app.layout.chat.badges, set)
		layout_save(&app.layout)
		return true
	case .Ignored:
		login := strings.to_lower(strings.trim_left(text, "@"), context.temp_allocator)
		if !valid_login(login) {
			return false
		}
		chat_ignore(app, login)
		return true
	case .Ignored_Phrases:
		phrase := normalize_ignore(text)
		if phrase == "" {
			return false
		}
		chat_ignore_phrase(app, phrase)
		return true
	case .Custom_Commands:
		command := normalize_custom_command(text)
		if command == "" {
			return false
		}
		// A new text for a name that has one replaces it.
		trigger, _, _ := split_custom_command(command)
		for i := len(app.layout.chat.commands) - 1; i >= 0; i -= 1 {
			if old, _, _ := split_custom_command(app.layout.chat.commands[i]); old == trigger {
				delete(app.layout.chat.commands[i])
				ordered_remove(&app.layout.chat.commands, i)
			}
		}
		rule_add(&app.layout.chat.commands, command)
		layout_save(&app.layout)
		return true
	case .Nicknames:
		login, nickname, ok := parse_nickname(text)
		if !ok {
			return false
		}
		nickname_set(&app.layout.chat.nicknames, login, nickname)
		chat_nicknames_changed(app)
		return true
	case .Blocked_Channels:
		return block(app, .Channel, text)
	case .Blocked_Categories:
		return block(app, .Category, text)
	case .Notify_Channels:
		login := strings.to_lower(strings.trim_left(text, "@"), context.temp_allocator)
		if !valid_login(login) {
			return false
		}
		if slice.contains(settings_entries(app, list), login) {
			return true
		}
		notify_toggle(app, login)
		return true
	}
	return false
}

@(private = "file")
settings_remove :: proc(app: ^App, list: Setting_List, i: int) {
	entries := settings_entries(app, list)
	if i < 0 || i >= len(entries) {
		return
	}
	switch list {
	case .Highlights:
		rule_remove(&app.layout.chat.highlights, strings.clone(entries[i], context.temp_allocator))
		layout_save(&app.layout)
	case .Highlight_People:
		highlight_entry_remove(&app.layout.chat.people, i)
		layout_save(&app.layout)
	case .Highlight_Badges:
		highlight_entry_remove(&app.layout.chat.badges, i)
		layout_save(&app.layout)
	case .Ignored:
		chat_unignore(app, strings.clone(entries[i], context.temp_allocator))
	case .Ignored_Phrases:
		rule_remove(&app.layout.chat.ignored_phrases, strings.clone(entries[i], context.temp_allocator))
		layout_save(&app.layout)
	case .Custom_Commands:
		rule_remove(&app.layout.chat.commands, strings.clone(entries[i], context.temp_allocator))
		layout_save(&app.layout)
	case .Nicknames:
		nickname_remove(&app.layout.chat.nicknames, i)
		chat_nicknames_changed(app)
	case .Blocked_Channels:
		unblock(app, .Channel, i)
	case .Blocked_Categories:
		unblock(app, .Category, i)
	case .Notify_Channels:
		notify_toggle(app, strings.clone(entries[i], context.temp_allocator))
	}
}

@(private = "file")
setting_on :: proc(app: ^App, s: Setting_Switch) -> bool {
	l := &app.layout
	switch s {
	case .Notifications:
		return !l.notifications_off
	case .Update_Checks:
		return !l.update_checks_off
	case .Low_Latency:
		return l.low_latency
	case .Follow_Raids:
		return !l.raids_off
	case .Chat_Timestamps:
		return l.chat.timestamps
	case .Chat_Highlight_Staff:
		return l.chat.highlight_staff
	case .Chat_Hide_Bots:
		return l.chat.hide_bots
	case .Chat_Alternate_Lines:
		return l.chat.alternate_lines
	case .Chat_Hide_Badges:
		return l.chat.hide_badges
	case .Chat_Highlight_Own:
		return l.chat.highlight_own
	case .Chat_Separators:
		return l.chat.separators
	case .Chat_Still_Emotes:
		return l.chat.still_emotes
	case .Chat_Chatter_Count:
		return l.chat.chatter_count
	case .Chat_Mention_Sound:
		return l.chat.mention_sound
	case .Chat_Mention_Flash:
		return l.chat.mention_flash
	case .Chat_Pinned:
		return !l.chat.pinned_off
	case .Chat_Prediction:
		return !l.chat.prediction_off
	case .Chat_Poll:
		return !l.chat.poll_off
	case .Chat_Mod_Buttons:
		return !l.chat.mod_buttons_off
	case .Chat_Link_Previews:
		return l.chat.link_previews
	case .Chat_Logs:
		return l.chat_logs
	case .Chat_Overlay:
		return l.chat_overlay
	case .Chat_Sync:
		return l.chat_sync
	case .Next_Clip:
		return !l.next_clip_off
	case .Stream_Previews:
		return !l.previews_off
	case .Mini_Player:
		return !l.mini_player_off
	case .Watch_Points:
		return !l.points_off
	case .Normalize_Audio:
		return l.normalize_audio
	case .Notify_Changes:
		return l.notify_changes
	case .Auto_Quality:
		return !l.auto_quality_off
	case .Catch_Up:
		return !l.catch_up_off
	case .Smooth_Motion:
		return l.smooth_motion
	case .Captions:
		return l.captions
	case .Claim_Bonus:
		return !l.bonus_off
	case .Claim_Drops:
		return !l.drops_off
	}
	return false
}

// The choice's value, as shown.
@(private = "file")
setting_value :: proc(app: ^App, c: Setting_Choice) -> string {
	l := &app.layout
	switch c {
	case .Latency_Buffer:
		if l.latency_buffer_ms == 0 {
			return "None"
		}
		return fmt.tprintf("%d s", l.latency_buffer_ms / 1000)
	case .Max_Quality:
		if l.max_height == 0 {
			return "No limit"
		}
		return fmt.tprintf("%dp", l.max_height)
	case .Video_Enhancement:
		labels := VIDEO_ENHANCEMENT_LABELS
		return labels[l.video_enhancement]
	case .Audio_Device:
		if l.audio_device == "" {
			return "System default"
		}
		for d in app.player.audio_devices {
			if d.name == l.audio_device {
				return d.description
			}
		}
		return "Not connected: system default for now"
	case .Audio_Delay:
		return "None" if l.audio_delay_ms == 0 else fmt.tprintf("%d ms", l.audio_delay_ms)
	case .Caption_Position:
		labels := CAPTION_POSITION_LABELS
		return labels[l.caption_position]
	case .Caption_Size:
		labels := CAPTION_SIZE_LABELS
		return labels[l.caption_size]
	case .Caption_Colour:
		labels := CAPTION_COLOUR_LABELS
		return labels[l.caption_colour]
	case .Caption_Background:
		labels := CAPTION_BACKGROUND_LABELS
		return labels[l.caption_background]
	case .Chat_Overlay_Position:
		if l.chat_overlay_box[2] > 0 {
			return "Custom (dragged)"
		}
		labels := CHAT_OVERLAY_POSITION_LABELS
		return labels[l.chat_overlay_position]
	case .Chat_Overlay_Size:
		if l.chat_overlay_box[2] > 0 {
			return "Custom (resized)"
		}
		labels := CHAT_OVERLAY_SIZE_LABELS
		return labels[l.chat_overlay_size]
	case .Chat_Overlay_Background:
		labels := CHAT_OVERLAY_BACKGROUND_LABELS
		return labels[l.chat_overlay_background]
	case .Notify_For:
		return "Only channels you choose" if app.layout.notify_only else "All followed channels"
	case .Streamer_Mode:
		labels := STREAMER_MODE_LABELS
		if l.streamer_mode == .Obs && streamer_active(app) {
			return "While OBS is running (on now)"
		}
		return labels[l.streamer_mode]
	case .Start_View:
		return BROWSE_TAB_LABELS[app.layout.start_view]
	case .Theme:
		labels := THEME_LABELS
		return labels[l.theme]
	case .Accent:
		return fmt.tprint(l.accent)
	}
	return ""
}

// Moves the choice on to its next value, after the last back to the first.
@(private = "file")
setting_next :: proc(app: ^App, c: Setting_Choice) {
	next :: proc(values: []int, current: int) -> int {
		for v, i in values {
			if v == current {
				return values[(i + 1) % len(values)]
			}
		}
		return values[0]
	}
	l := &app.layout
	switch c {
	case .Latency_Buffer:
		buffers := LOW_LATENCY_BUFFERS
		l.latency_buffer_ms = next(buffers[:], l.latency_buffer_ms)
		// Only low latency keeps a buffer.
		if l.low_latency {
			settings_stream_changed(app)
		}
	case .Max_Quality:
		heights := MAX_HEIGHTS
		l.max_height = next(heights[:], l.max_height)
		settings_stream_changed(app)
	case .Video_Enhancement:
		l.video_enhancement = Video_Enhancement((int(l.video_enhancement) + 1) % len(Video_Enhancement))
		if l.video_enhancement == .Sharp && !UPSCALE_SUPPORTED {
			l.video_enhancement = .Off
		}
		settings_stream_changed(app)
	case .Audio_Device:
		// The system's choice, then each output; one no longer there goes back to
		// the system's.
		names := make([dynamic]string, context.temp_allocator)
		append(&names, "")
		for d in app.player.audio_devices {
			append(&names, d.name)
		}
		next_name := ""
		for name, i in names {
			if name == l.audio_device {
				next_name = names[(i + 1) % len(names)]
			}
		}
		delete(l.audio_device)
		l.audio_device = strings.clone(next_name)
		player_set_audio_device(&app.player, l.audio_device)
	case .Audio_Delay:
		delays := AUDIO_DELAYS
		l.audio_delay_ms = next(delays[:], l.audio_delay_ms)
		player_set_audio_delay(&app.player, l.audio_delay_ms)
	case .Caption_Position:
		l.caption_position = Caption_Position((int(l.caption_position) + 1) % len(Caption_Position))
		player_set_caption_style(&app.player, l)
	case .Caption_Size:
		l.caption_size = Caption_Size((int(l.caption_size) + 1) % len(Caption_Size))
		player_set_caption_style(&app.player, l)
	case .Caption_Colour:
		l.caption_colour = Caption_Colour((int(l.caption_colour) + 1) % len(Caption_Colour))
		player_set_caption_style(&app.player, l)
	case .Caption_Background:
		l.caption_background = Caption_Background((int(l.caption_background) + 1) % len(Caption_Background))
		player_set_caption_style(&app.player, l)
	case .Chat_Overlay_Position:
		// A dragged box goes back to the corner shown before it was dragged.
		if l.chat_overlay_box[2] > 0 {
			l.chat_overlay_box = {}
		} else {
			l.chat_overlay_position = Chat_Overlay_Position((int(l.chat_overlay_position) + 1) % len(Chat_Overlay_Position))
		}
	case .Chat_Overlay_Size:
		if l.chat_overlay_box[2] > 0 {
			l.chat_overlay_box = {}
		} else {
			l.chat_overlay_size = Chat_Overlay_Size((int(l.chat_overlay_size) + 1) % len(Chat_Overlay_Size))
		}
	case .Chat_Overlay_Background:
		l.chat_overlay_background = Chat_Overlay_Background((int(l.chat_overlay_background) + 1) % len(Chat_Overlay_Background))
	case .Notify_For:
		l.notify_only = !l.notify_only
	case .Streamer_Mode:
		// Off, on, and while OBS runs where that can be seen.
		next := Streamer_Mode((int(l.streamer_mode) + 1) % len(Streamer_Mode))
		if next == .Obs && !streamer_detection_available() {
			next = .Off
		}
		l.streamer_mode = next
	case .Theme:
		l.theme = Theme((int(l.theme) + 1) % len(Theme))
		apply_theme(l.theme, l.accent)
	case .Accent:
		l.accent = Accent((int(l.accent) + 1) % len(Accent))
		apply_theme(l.theme, l.accent)
	case .Start_View:
		views := START_VIEWS
		at := 0
		for v, i in views {
			if v == l.start_view {
				at = i
			}
		}
		l.start_view = views[(at + 1) % len(views)]
	}
	// The stream settings start a stream playing again (settings_stream_changed);
	// otherwise the next stream picks them up.
	layout_save(l)
}

@(private = "file")
setting_toggle :: proc(app: ^App, s: Setting_Switch) {
	switch s {
	case .Notifications:
		live_notifications_toggle(app)
	case .Update_Checks:
		update_checks_toggle(app)
	case .Low_Latency:
		app.layout.low_latency = !app.layout.low_latency
		layout_save(&app.layout)
		settings_stream_changed(app)
	case .Follow_Raids:
		app.layout.raids_off = !app.layout.raids_off
		layout_save(&app.layout)
		watch_listen(app)
	case .Chat_Timestamps:
		app.layout.chat.timestamps = !app.layout.chat.timestamps
		layout_save(&app.layout)
	case .Chat_Highlight_Staff:
		app.layout.chat.highlight_staff = !app.layout.chat.highlight_staff
		layout_save(&app.layout)
	case .Chat_Hide_Bots:
		app.layout.chat.hide_bots = !app.layout.chat.hide_bots
		layout_save(&app.layout)
	case .Chat_Alternate_Lines:
		app.layout.chat.alternate_lines = !app.layout.chat.alternate_lines
		layout_save(&app.layout)
	case .Chat_Hide_Badges:
		app.layout.chat.hide_badges = !app.layout.chat.hide_badges
		layout_save(&app.layout)
	case .Chat_Highlight_Own:
		app.layout.chat.highlight_own = !app.layout.chat.highlight_own
		layout_save(&app.layout)
	case .Chat_Separators:
		app.layout.chat.separators = !app.layout.chat.separators
		layout_save(&app.layout)
	case .Chat_Still_Emotes:
		app.layout.chat.still_emotes = !app.layout.chat.still_emotes
		layout_save(&app.layout)
	case .Chat_Chatter_Count:
		app.layout.chat.chatter_count = !app.layout.chat.chatter_count
		layout_save(&app.layout)
	case .Chat_Mention_Sound:
		app.layout.chat.mention_sound = !app.layout.chat.mention_sound
		layout_save(&app.layout)
		// Played once on switching it on, to hear what it sounds like.
		if app.layout.chat.mention_sound {
			mention_alert(app, 1)
		}
	case .Chat_Mention_Flash:
		app.layout.chat.mention_flash = !app.layout.chat.mention_flash
		layout_save(&app.layout)
	case .Chat_Pinned:
		app.layout.chat.pinned_off = !app.layout.chat.pinned_off
		layout_save(&app.layout)
	case .Chat_Prediction:
		app.layout.chat.prediction_off = !app.layout.chat.prediction_off
		layout_save(&app.layout)
	case .Chat_Poll:
		app.layout.chat.poll_off = !app.layout.chat.poll_off
		layout_save(&app.layout)
	case .Chat_Mod_Buttons:
		app.layout.chat.mod_buttons_off = !app.layout.chat.mod_buttons_off
		layout_save(&app.layout)
	case .Chat_Link_Previews:
		app.layout.chat.link_previews = !app.layout.chat.link_previews
		layout_save(&app.layout)
	case .Chat_Logs:
		app.layout.chat_logs = !app.layout.chat_logs
		layout_save(&app.layout)
	case .Chat_Overlay:
		if app.screen == .Watch {
			// As O does, showing the chats again when they come back beside it.
			watch_toggle_overlay(app)
		} else {
			app.layout.chat_overlay = !app.layout.chat_overlay
			layout_save(&app.layout)
		}
	case .Chat_Sync:
		app.layout.chat_sync = !app.layout.chat_sync
		layout_save(&app.layout)
	case .Next_Clip:
		app.layout.next_clip_off = !app.layout.next_clip_off
		layout_save(&app.layout)
	case .Stream_Previews:
		app.layout.previews_off = !app.layout.previews_off
		layout_save(&app.layout)
	case .Mini_Player:
		app.layout.mini_player_off = !app.layout.mini_player_off
		layout_save(&app.layout)
	case .Claim_Drops:
		app.layout.drops_off = !app.layout.drops_off
		layout_save(&app.layout)
	case .Claim_Bonus:
		app.layout.bonus_off = !app.layout.bonus_off
		layout_save(&app.layout)
	case .Auto_Quality:
		app.layout.auto_quality_off = !app.layout.auto_quality_off
		layout_save(&app.layout)
	case .Catch_Up:
		app.layout.catch_up_off = !app.layout.catch_up_off
		layout_save(&app.layout)
	case .Smooth_Motion:
		app.layout.smooth_motion = !app.layout.smooth_motion
		layout_save(&app.layout)
	case .Captions:
		set_captions(app, !app.layout.captions)
	case .Notify_Changes:
		app.layout.notify_changes = !app.layout.notify_changes
		layout_save(&app.layout)
	case .Normalize_Audio:
		app.layout.normalize_audio = !app.layout.normalize_audio
		player_set_normalize(&app.player, app.layout.normalize_audio)
		layout_save(&app.layout)
	case .Watch_Points:
		app.layout.points_off = !app.layout.points_off
		layout_save(&app.layout)
	}
}

// A left click on the Settings page. Returns true if it hit something.
settings_click :: proc(app: ^App, x, y: f32) -> bool {
	b := &app.browse
	p := &b.settings
	for list in Setting_List {
		if in_rect(p.boxes[list], x, y) {
			settings_focus(app, list)
			return true
		}
	}
	settings_unfocus(app)
	// A click anywhere stops waiting for a key; on an action, waits for its.
	app.rebinding = nil
	for a in Shortcut_Action {
		if in_rect(p.shortcuts[a], x, y) {
			app.rebinding = a
			return true
		}
	}
	for s in Setting_Switch {
		if in_rect(p.switches[s], x, y) {
			setting_toggle(app, s)
			return true
		}
	}
	for c in Setting_Choice {
		if in_rect(p.choices[c], x, y) {
			setting_next(app, c)
			return true
		}
	}
	if in_rect(p.copy_log, x, y) {
		if log_copy() {
			p.copied_until = app.assets.now_ms + LOG_COPIED_MS
		}
		return true
	}
	if in_rect(p.chat_logs_folder, x, y) {
		chat_logs_open_folder()
		return true
	}
	if in_rect(p.log_folder, x, y) {
		log_open_folder()
		return true
	}
	if in_rect(p.smaller, x, y) {
		set_text_size(app, app.layout.text_size - TEXT_SIZE_STEP)
		return true
	}
	if in_rect(p.larger, x, y) {
		set_text_size(app, app.layout.text_size + TEXT_SIZE_STEP)
		return true
	}
	for list in Setting_List {
		for rect, i in p.remove[list] {
			if rect.w > 0 && in_rect(rect, x, y) {
				settings_remove(app, list, i)
				return true
			}
		}
		for rect, i in p.swatches[list] {
			if rect.w > 0 && in_rect(rect, x, y) {
				highlight_entry_recolor(&app.layout.chat.people if list == .Highlight_People else &app.layout.chat.badges, i)
				layout_save(&app.layout)
				return true
			}
		}
	}
	return false
}

// The language row's value: the language, and what's done with the others.
@(private = "file")
language_setting_label :: proc(app: ^App) -> string {
	if app.layout.language == "" {
		return "Any language"
	}
	others := "others hidden" if app.layout.language_hide else "others grayed out"
	return fmt.tprintf("%s, %s", language_name(app.layout.language), others)
}

// The Settings page in `content`: the browse screen's, or `floating` in the
// settings window over a stream (settings_window.odin), with a close button
// rather than a back button and no account row. Returns its heading's strip.
draw_settings :: proc(app: ^App, content: Rect, floating := false) -> (heading: Rect) {
	r := &app.assets.renderer
	b := &app.browse
	p := &b.settings
	scale := app.scale
	pad := BROWSE_PADDING * scale
	tab_size := BROWSE_TAB_SIZE * scale
	text_size := BROWSE_CARD_TEXT_SIZE * scale
	name_size := BROWSE_CARD_TITLE_SIZE * scale
	lh := line_height(r, .Bold, tab_size)
	heading_h := lh + pad

	// A back button and the heading, like a category's; floating, the heading
	// and a close button at the right.
	heading = {content.x, content.y, content.w, pad / 2 + heading_h}
	button_w := 36 * scale * r.text_scale
	if floating {
		b.back_button = {content.x + content.w - pad / 2 - button_w, content.y + pad / 2, button_w, heading_h}
	} else {
		b.back_button = {content.x + pad / 2, content.y + pad / 2, button_w, heading_h}
	}
	if hover(app, b.back_button) {
		draw_rect(r, b.back_button, BROWSE_CARD_HOVER)
	}
	draw_centered(r, .Bold, tab_size * (1.2 if floating else 1.6), b.back_button, "×" if floating else "‹", BROWSE_TEXT)
	title_x := content.x + pad if floating else b.back_button.x + b.back_button.w + 8 * scale
	draw_text(r, .Bold, tab_size, title_x, content.y + pad / 2 + (heading_h - lh) / 2, "Settings", BROWSE_TEXT)
	top := content.y + pad / 2 + heading_h
	rest := Rect{content.x, top, content.w, content.y + content.h - top}

	box_h := line_height(r, .Regular, CHAT_FONT_SIZE * scale) + 2 * CHAT_PADDING * scale
	lh_name := line_height(r, .Bold, name_size)
	lh_text := line_height(r, .Regular, text_size)
	row_pad := 8 * scale
	row_h := max(lh_name, box_h) + 2 * row_pad
	entry_h := lh_name + 2 * row_pad
	row_gap := 4 * scale
	section_gap := 2 * pad
	list_w := min(rest.w - 2 * pad, BROWSE_RESULTS_WIDTH * scale * r.text_scale)
	box_w := min(list_w / 2, BROWSE_SEARCH_WIDTH * scale * r.text_scale)

	switch_labels := [Setting_Switch]string {
		.Notifications = "Notify when a channel you follow goes live",
		.Update_Checks = "Check for new versions",
		.Low_Latency   = "Low latency",
		.Follow_Raids  = "Follow raids to the raided channel",
		.Chat_Timestamps      = "Show when each message was sent",
		.Chat_Highlight_Staff = "Highlight the streamer's and moderators' messages",
		.Chat_Hide_Bots       = "Hide bots and !commands",
		.Chat_Alternate_Lines = "Alternate message backgrounds",
		.Chat_Hide_Badges     = "Hide badges",
		.Chat_Highlight_Own   = "Highlight your own messages",
		.Chat_Separators      = "Lines between messages",
		.Chat_Still_Emotes    = "Still emotes instead of animated ones",
		.Chat_Chatter_Count   = "Show how many are in the chat, above it",
		.Chat_Mention_Sound   = "Sound on mentions",
		.Chat_Mention_Flash   = "Flash in the taskbar on mentions",
		.Chat_Pinned          = "Show the pinned message above the chat",
		.Chat_Prediction      = "Show predictions above the chat",
		.Chat_Poll            = "Show polls above the chat",
		.Chat_Mod_Buttons     = "Moderation buttons on messages",
		.Chat_Link_Previews   = "Preview links on hover",
		.Chat_Logs            = "Save chats to log files",
		.Chat_Overlay         = "Chat over the video (O)",
		.Chat_Sync     = "Delay chat to match the stream",
		.Next_Clip     = "Play the next clip when one ends",
		.Stream_Previews = "Preview streams on hover",
		.Mini_Player = "Mini player while browsing",
		.Watch_Points  = "Earn channel points from watch time",
		.Normalize_Audio = "Even out loudness between streams and alerts",
		.Notify_Changes  = "Also when a live channel changes its title or category",
		.Auto_Quality    = "Lower the quality when the stream keeps buffering",
		.Catch_Up        = "Catch up after the stream stalls",
		.Smooth_Motion   = "Smooth motion on high refresh rate screens",
		.Captions        = "Closed captions (J)",
		.Claim_Bonus     = "Claim channel point bonuses automatically",
		.Claim_Drops     = "Claim finished drops automatically",
	}
	choice_labels := [Setting_Choice]string {
		.Latency_Buffer = "Low latency buffer",
		.Max_Quality    = "Highest quality",
		.Video_Enhancement = "Video enhancement",
		.Audio_Device   = "Sound output",
		.Audio_Delay    = "Show the video later, for Bluetooth headphones",
		.Caption_Position        = "Captions: where",
		.Caption_Size            = "Captions: size",
		.Caption_Colour          = "Captions: colour",
		.Caption_Background      = "Captions: background",
		.Chat_Overlay_Position   = "Chat over the video: where",
		.Chat_Overlay_Size       = "Chat over the video: size",
		.Chat_Overlay_Background = "Chat over the video: background",
		.Notify_For     = "Notify for",
		.Streamer_Mode  = "Streamer mode",
		.Start_View     = "Start page",
		.Theme          = "Theme",
		.Accent         = "Accent colour",
	}
	// What each does, shown when it's hovered.
	switch_tips := [Setting_Switch]string {
		.Notifications = "A desktop notification when a followed channel goes live. Which channels is under Live notifications.",
		.Update_Checks = "Looks on GitHub for a newer Lurker when it starts and now and then after, and offers it at the top of the browse screen.",
		.Low_Latency   = "Plays closer to live: video is fetched before each piece of it is finished, and little is kept in hand. Can stutter on an uneven connection. Starts with the next stream.",
		.Follow_Raids  = "When the channel you're watching raids another, Lurker goes along to the raided channel.",
		.Chat_Timestamps      = "The time each chat message was sent, before it.",
		.Chat_Highlight_Staff = "Makes messages from the streamer and moderators stand out.",
		.Chat_Hide_Bots       = "Leaves out messages from known bots, such as Nightbot and StreamElements, and messages starting with \"!\".",
		.Chat_Alternate_Lines = "Every other chat message on a lighter background, to tell them apart.",
		.Chat_Hide_Badges     = "Leaves out the subscriber, moderator and other badges before names.",
		.Chat_Highlight_Own   = "Makes your own chat messages stand out.",
		.Chat_Separators      = "A thin line between chat messages.",
		.Chat_Still_Emotes    = "Animated emotes stay on their first frame, for a calmer chat.",
		.Chat_Chatter_Count   = "How many people are in the chat of the channel you're watching, above it.",
		.Chat_Mention_Sound   = "A short chime when a message mentions you or has one of your highlight phrases.",
		.Chat_Mention_Flash   = "Lurker's taskbar entry flashes when a message mentions you or has one of your highlight phrases, until you switch to it.",
		.Chat_Pinned          = "The message the channel's moderators pinned, above its chat. Click it to minimize or expand it.",
		.Chat_Prediction      = "A running prediction and how the channel points are split, above the chat. Click it to minimize or expand it.",
		.Chat_Poll            = "A running poll with a bar for each choice, and its result for a minute after. Click it to minimize or expand it.",
		.Chat_Mod_Buttons     = "In chats you moderate, buttons before each message to delete it, time its sender out for 10 minutes, or ban them.",
		.Chat_Logs            = "Every chat you have open, a file per channel per day: \"[12:34:56] name: message\". Not the messages from before you joined, or chat replay.",
		.Chat_Link_Previews   = "A link's title, description and picture when you rest the mouse on it. Lurker fetches the page itself, so its site sees your IP address. Pictures only come from Twitch, YouTube, Wikipedia, Imgur and a few other big sites.",
		.Chat_Overlay         = "Chat on top of the video instead of beside it. O turns it on and off while watching.",
		.Chat_Sync     = "Holds chat back by the stream's delay, so it reacts to what you see instead of ahead of it.",
		.Next_Clip     = "When a clip ends, the next one in the list plays.",
		.Stream_Previews = "Resting the mouse on a live stream's card plays it there, muted, at its lowest quality.",
		.Mini_Player = "Going back from a stream or video keeps it playing in the corner. Click it to go back to it, or its × to stop it.",
		.Watch_Points  = "Tells Twitch each minute you watch a live stream, so you earn channel points as on the website. Paused and buffering time doesn't count.",
		.Normalize_Audio = "Evens out loudness between streams, and between quiet talk and loud alerts within one.",
		.Notify_Changes  = "A notification too when a followed channel that's live changes its title or category.",
		.Auto_Quality    = "When a live stream stalls 3 times in a minute, it plays a step lower until you pick a quality again. The quality you picked stays saved.",
		.Catch_Up        = "Plays a live stream 5% faster after a stall, until it's as close to live as before. Not after rewinding or pausing.",
		.Smooth_Motion   = "Matches the video to your screen's refresh rate, blending frames where they don't line up, such as 60 fps at 144 Hz. Uses more of the graphics card. Not with low latency.",
		.Captions        = "Shows the captions a streamer sends with the stream, over the video. Most streams have none. J turns them on and off while watching.",
		.Claim_Bonus     = "Claims the bonus channel points Twitch offers every so often while you watch.",
		.Claim_Drops     = "Claims drops as soon as you've finished earning them, and says so in chat.",
	}
	choice_tips := [Setting_Choice]string {
		.Latency_Buffer = "With low latency: how much video is kept in hand. More rides out an uneven connection but plays about that much further behind live.",
		.Max_Quality    = "Streams never play above this, to save bandwidth or spare a slower computer.",
		.Video_Enhancement = "Balanced smooths the banding Twitch's compression leaves in skies and gradients, and scales more sharply. Sharp adds NVIDIA Image Scaling (on any graphics card): it upscales the video when it's shown bigger than it is, such as 720p in a large window, and sharpens it otherwise. Both use more of the graphics card." when UPSCALE_SUPPORTED else "Balanced smooths the banding Twitch's compression leaves in skies and gradients, and scales more sharply. Uses more of the graphics card.",
		.Audio_Device   = "Where the sound plays. System default follows whatever your system is set to.",
		.Audio_Delay    = "Shows the video this much later, to match Bluetooth headphones that play the sound late.",
		.Caption_Position        = "Where closed captions show over the video. As the stream sends them, they go where the streamer's captioning puts them, often the top left.",
		.Caption_Size            = "How big closed captions are. They grow and shrink with the video.",
		.Caption_Colour          = "The colour of closed captions' text.",
		.Caption_Background      = "A dark box behind closed captions keeps them readable over bright pictures; an outline covers less of the video.",
		.Chat_Overlay_Position   = "Which corner chat over the video sits in. Drag it on the video to put it anywhere.",
		.Chat_Overlay_Size       = "How much of the video chat over it covers. Drag its edges on the video for any size.",
		.Chat_Overlay_Background = "How see-through the background of chat over the video is.",
		.Notify_For     = "Every followed channel but the ones you mute, or only the ones you choose. The list is below.",
		.Streamer_Mode  = "Hides whispers (they show once it's off), link previews, your account's name and the sign-in code, and mutes the mention sound. \"While OBS is running\" isn't offered in the Flatpak, which can't see other programs.",
		.Start_View     = "The tab Lurker opens on.",
		.Theme          = "Dark, or Black: pure black behind everything, for OLED screens.",
		.Accent         = "The colour of buttons, links, tabs and selected text.",
	}
	TEXT_SIZE_TIP :: "Makes all of Lurker's text larger or smaller. Ctrl and the mouse wheel do it too."
	LANGUAGE_TIP :: "Streams in other languages are grayed out or hidden in the stream lists. Channels you follow show whatever their language."
	LOG_TIP :: "What Lurker has been doing, to paste into a bug report. The copy leaves out the channels you watched, links you opened and your account and folder names; the files in the log folder keep everything."
	lists := [Setting_List]struct {
		label, hint, none, tip: string,
	} {
		.Highlights         = {"Highlight phrases", "Add a word or phrase", "Only mentions of you are highlighted.", "Chat messages with any of these in them stand out, as mentions of you do. Whole words, ignoring case; or write a regular expression between slashes, /like this/, with an i after it to ignore case."},
		.Highlight_People   = {"Highlighted people", "Add a login", "No one is highlighted.", "Everyone's messages from these people stand out, each in its own colour. Click a colour to change it."},
		.Highlight_Badges   = {"Highlighted badges", "vip, sub, mod, founder...", "No badges are highlighted.", "Messages from everyone with one of these badges stand out, each in its own colour. Click a colour to change it."},
		.Ignored            = {"Ignored users", "Add a login", "No one is ignored.", "Messages from these people are hidden in every chat."},
		.Ignored_Phrases    = {"Ignored phrases", "Add a phrase, or phrase -> words", "No phrases are ignored.", "Chat messages with any of these in them are hidden. Write phrase -> other words to show those words in its place instead, or phrase -> to take it out. Phrases are as highlight phrases are: whole words ignoring case, or /a regular expression/."},
		.Nicknames          = {"Nicknames", "name -> nickname", "No one has a nickname.", "Your own names for people, shown in chat in place of theirs. Replies and mentions still use their real name; Ctrl+F finds them by either."},
		.Custom_Commands    = {"Commands", "/name -> text", "No commands of your own.", "Typing /name sends the text. {1} is the first word typed after it, {2+} the second on, {channel} the chat's channel and {me} your name. The text can be a command itself, as in /tm -> /timeout {1} 10m."},
		.Blocked_Channels   = {"Channels", "Block a channel by its login", "No channels blocked.", "Left out of the stream lists, search, your offline follows and live notifications."},
		.Blocked_Categories = {"Categories", "Block a category by its name", "No categories blocked.", "Left out of the categories, and streams in them out of the stream lists and search."},
		.Notify_Channels    = {"Muted channels", "Mute a channel by its login", "No channels muted.", "Followed channels that don't notify when they go live."},
	}
	if app.layout.notify_only {
		lists[.Notify_Channels] = {"Chosen channels", "Choose a channel by its login", "No channels chosen: none will notify.", "The only channels that notify when they go live."}
	}
	Section :: struct {
		title:    string,
		switches: []Setting_Switch,
		choices:  []Setting_Choice,
		lists:    []Setting_List,
		// The text size, the language, the account, the log, the shortcut and the
		// chat logs' folder rows.
		text_size, language, account, log, shortcuts, chat_logs: bool,
		// Shown only where there are notifications (NOTIFICATIONS_SUPPORTED).
		notifications: bool,
	}
	general_switches := []Setting_Switch{.Notifications, .Update_Checks} if NOTIFICATIONS_SUPPORTED else []Setting_Switch{.Update_Checks}
	all_sections := [?]Section {
		{title = "General", switches = general_switches, choices = {.Start_View, .Theme, .Accent}, text_size = true},
		{title = "Streams", switches = {.Low_Latency, .Auto_Quality, .Catch_Up, .Smooth_Motion, .Captions, .Normalize_Audio, .Follow_Raids, .Next_Clip, .Stream_Previews, .Mini_Player, .Watch_Points, .Claim_Bonus, .Claim_Drops}, choices = {.Latency_Buffer, .Max_Quality, .Video_Enhancement, .Audio_Device, .Audio_Delay, .Caption_Position, .Caption_Size, .Caption_Colour, .Caption_Background}, language = true},
		{title = "Live notifications", switches = {.Notify_Changes}, choices = {.Notify_For}, lists = {.Notify_Channels}, notifications = true},
		{title = "Chat", switches = {.Chat_Sync, .Chat_Timestamps, .Chat_Highlight_Staff, .Chat_Highlight_Own, .Chat_Hide_Bots, .Chat_Hide_Badges, .Chat_Alternate_Lines, .Chat_Separators, .Chat_Still_Emotes, .Chat_Chatter_Count, .Chat_Mention_Sound, .Chat_Mention_Flash, .Chat_Pinned, .Chat_Prediction, .Chat_Poll, .Chat_Mod_Buttons, .Chat_Link_Previews, .Chat_Overlay}, choices = {.Chat_Overlay_Position, .Chat_Overlay_Size, .Chat_Overlay_Background}, lists = {.Highlights, .Highlight_People, .Highlight_Badges, .Ignored, .Ignored_Phrases, .Nicknames, .Custom_Commands}},
		{title = "Shortcuts", shortcuts = true},
		{title = "Blocked", lists = {.Blocked_Channels, .Blocked_Categories}},
		{title = "Streamer mode", choices = {.Streamer_Mode}},
		{title = "Account", account = true},
		{title = "Chat logs", switches = {.Chat_Logs}, chat_logs = true},
		{title = "Bug reports", log = true},
	}
	sections := make([dynamic]Section, context.temp_allocator)
	for s in all_sections {
		// Signing out mid-stream is left to the browse screen's page.
		if (NOTIFICATIONS_SUPPORTED || !s.notifications) && !(floating && s.account) {
			append(&sections, s)
		}
	}

	// The height first, for scrolling.
	total_h := pad
	for s in sections {
		total_h += lh + row_gap
		total_h += f32(len(s.switches) + len(s.choices) + int(s.text_size) + int(s.language) + (account_rows(app) if s.account else 0) + int(s.log) + int(s.chat_logs) + (len(Shortcut_Action) if s.shortcuts else 0)) * (row_h + row_gap)
		for list in s.lists {
			n := len(settings_entries(app, list))
			total_h += row_h + row_gap + (f32(n) * (entry_h + row_gap) if n > 0 else lh_text + row_gap)
		}
		total_h += section_gap
	}
	total_h += pad
	scroll := &b.scroll[.Settings]
	b.max_scroll[.Settings] = max(0, total_h + mini_player_room(app) - rest.h)
	scroll^ = clamp(scroll^, 0, b.max_scroll[.Settings])

	p.switches = {}
	p.choices = {}
	p.shortcuts = {}
	p.smaller, p.larger = {}, {}
	p.copy_log, p.log_folder = {}, {}
	p.chat_logs_folder = {}
	// The language menu opens below it (browse_click, draw_language_menu).
	b.language_button = {}
	sign_in_clear_buttons(&app.sign_in)
	visible :: proc(rect, area: Rect) -> bool {
		return rect.y + rect.h >= area.y && rect.y <= area.y + area.h
	}
	// The row under the mouse, or with the keyboard's focus, and what its
	// setting does.
	tip, tip_row := "", Rect{}
	hovering :: proc(app: ^App, row, area: Rect) -> bool {
		if focus_within(app, row) {
			return true
		}
		return in_rect(area, app.mouse.x, app.mouse.y) && in_rect(row, app.mouse.x, app.mouse.y)
	}

	clip_begin(r, rest)
	x := rest.x + pad
	y := rest.y + pad - scroll^
	for s in sections {
		draw_text(r, .Bold, tab_size, x, y, s.title, BROWSE_TEXT)
		y += lh + row_gap

		for sw in s.switches {
			row := Rect{x, y, list_w, row_h}
			y += row_h + row_gap
			draw_rect(r, row, BROWSE_PLACEHOLDER)
			draw_text(r, .Regular, name_size, row.x + row_pad, row.y + (row.h - lh_name) / 2, switch_labels[sw], BROWSE_TEXT)
			rect := draw_switch(app, row.x + row.w - row_pad, row.y + row.h / 2, setting_on(app, sw))
			if visible(row, rest) {
				p.switches[sw] = rect
			}
			if hovering(app, row, rest) {
				tip, tip_row = switch_tips[sw], row
			}
		}

		for c in s.choices {
			row := Rect{x, y, list_w, row_h}
			y += row_h + row_gap
			draw_rect(r, row, BROWSE_PLACEHOLDER)
			draw_text(r, .Regular, name_size, row.x + row_pad, row.y + (row.h - lh_name) / 2, choice_labels[c], BROWSE_TEXT)
			// A long value (a sound output's name) is cut short before the label.
			label_w := text_width(r, .Regular, name_size, choice_labels[c])
			value := fit_text(r, .Regular, text_size, setting_value(app, c), max(row.w - label_w - 2 * row_pad - 24 * scale, 0))
			vw := text_width(r, .Regular, text_size, value)
			button := Rect{row.x + row.w - row_pad - vw, row.y + (row.h - lh_text) / 2, vw, lh_text}
			hovered := hover(app, button)
			draw_text(r, .Regular, text_size, button.x, button.y, value, BROWSE_TEXT if hovered else BROWSE_ACCENT)
			if visible(row, rest) {
				p.choices[c] = button
			}
			if hovering(app, row, rest) {
				tip, tip_row = choice_tips[c], row
			}
		}

		if s.shortcuts {
			for a in Shortcut_Action {
				row := Rect{x, y, list_w, row_h}
				y += row_h + row_gap
				draw_rect(r, row, BROWSE_PLACEHOLDER)
				label := SHORTCUT_DEFAULTS[a].label
				draw_text(r, .Regular, name_size, row.x + row_pad, row.y + (row.h - lh_name) / 2, label, BROWSE_TEXT)
				waiting := app.rebinding == a
				value := key_binding_label(shortcut_binding(app, a))
				switch {
				case waiting:
					value = "Press a key · Esc cancels · Backspace resets"
				case app.layout.shortcuts[a].key == 0:
					// Its default key given to another action: it has none now.
					for o in Shortcut_Action {
						if o != a && app.layout.shortcuts[o] == SHORTCUT_DEFAULTS[a].binding {
							value = fmt.tprintf("None (%s went to %s)", value, SHORTCUT_DEFAULTS[o].label)
						}
					}
				case app.layout.shortcuts[a].key != 0:
					if other, taken := shortcut_taken_from(app, a); taken {
						value = fmt.tprintf("%s (instead of %s)", value, SHORTCUT_DEFAULTS[other].label)
					} else {
						value = fmt.tprintf("%s (was %s)", value, key_binding_label(SHORTCUT_DEFAULTS[a].binding))
					}
				}
				label_w := text_width(r, .Regular, name_size, label)
				value = fit_text(r, .Regular, text_size, value, max(row.w - label_w - 2 * row_pad - 24 * scale, 0))
				vw := text_width(r, .Regular, text_size, value)
				button := Rect{row.x + row.w - row_pad - vw, row.y + (row.h - lh_text) / 2, vw, lh_text}
				hovered := hover(app, button)
				draw_text(r, .Regular, text_size, button.x, button.y, value, BROWSE_TEXT if hovered || waiting else BROWSE_ACCENT)
				if visible(row, rest) {
					p.shortcuts[a] = button
				}
			}
		}

		if s.text_size {
			row := Rect{x, y, list_w, row_h}
			y += row_h + row_gap
			draw_rect(r, row, BROWSE_PLACEHOLDER)
			draw_text(r, .Regular, name_size, row.x + row_pad, row.y + (row.h - lh_name) / 2, "Text size", BROWSE_TEXT)
			bh := line_height(r, .Bold, text_size) + 12 * scale
			bw := bh * 1.4
			right := row.x + row.w - row_pad
			larger := Rect{right - bw, row.y + (row.h - bh) / 2, bw, bh}
			value := fmt.tprintf("%d%%", app.layout.text_size)
			vw := text_width(r, .Bold, text_size, "200%") + 16 * scale
			smaller := Rect{larger.x - vw - bw, larger.y, bw, bh}
			for button, i in ([2]Rect{smaller, larger}) {
				hovered := hover(app, button)
				draw_rect(r, button, SIGN_IN_BUTTON_HOVER if hovered else SIGN_IN_BUTTON)
				draw_centered(r, .Bold, text_size, button, "−" if i == 0 else "+", BUTTON_TEXT)
			}
			draw_centered(r, .Bold, text_size, {smaller.x + bw, larger.y, vw, bh}, value, BROWSE_TEXT)
			if visible(row, rest) {
				p.smaller, p.larger = smaller, larger
			}
			if hovering(app, row, rest) {
				tip, tip_row = TEXT_SIZE_TIP, row
			}
		}

		if s.language {
			row := Rect{x, y, list_w, row_h}
			y += row_h + row_gap
			draw_rect(r, row, BROWSE_PLACEHOLDER)
			draw_text(r, .Regular, name_size, row.x + row_pad, row.y + (row.h - lh_name) / 2, "Primary language", BROWSE_TEXT)
			label := language_setting_label(app)
			lw := text_width(r, .Regular, text_size, label)
			button := Rect{row.x + row.w - row_pad - lw, row.y + (row.h - lh_text) / 2, lw, lh_text}
			hovered := hover(app, button) || b.language_menu.open
			draw_text(r, .Regular, text_size, button.x, button.y, label, BROWSE_TEXT if hovered else BROWSE_ACCENT)
			if visible(row, rest) {
				b.language_button = button
			}
			if hovering(app, row, rest) {
				tip, tip_row = LANGUAGE_TIP, row
			}
		}

		for list in s.lists {
			l := lists[list]
			row := Rect{x, y, list_w, row_h}
			y += row_h + row_gap
			draw_text(r, .Regular, name_size, row.x, row.y + (row.h - lh_name) / 2, l.label, BROWSE_TEXT)
			p.boxes[list] = {row.x + row.w - box_w, row.y + (row.h - box_h) / 2, box_w, box_h}
			draw_text_box(app, &p.inputs[list], &p.box_scroll[list], p.boxes[list], l.hint)
			if !visible(p.boxes[list], rest) {
				p.boxes[list] = {}
			}
			focusable(app, p.boxes[list])
			if hovering(app, row, rest) {
				tip, tip_row = l.tip, row
			}
			entries := settings_entries(app, list)
			resize(&p.remove[list], len(entries))
			resize(&p.swatches[list], len(entries) if list == .Highlight_People || list == .Highlight_Badges else 0)
			if len(entries) == 0 {
				draw_text(r, .Regular, text_size, x + row_pad, y, l.none, BROWSE_DIM_TEXT)
				y += lh_text + row_gap
			}
			for name, i in entries {
				entry := Rect{x, y, list_w, entry_h}
				y += entry_h + row_gap
				p.remove[list][i] = {}
				if i < len(p.swatches[list]) {
					p.swatches[list][i] = {}
				}
				if !visible(entry, rest) {
					continue
				}
				label := "Unblock" if list == .Blocked_Channels || list == .Blocked_Categories else "Remove"
				button := remove_button(app, entry, label)
				p.remove[list][i] = button
				draw_rect(r, entry, BROWSE_PLACEHOLDER)
				hovered := hover(app, button)
				draw_rect(r, button, SIGN_IN_BUTTON_HOVER if hovered else SIGN_IN_BUTTON)
				draw_centered(r, .Bold, text_size, button, label, BUTTON_TEXT)
				tw := button.x - 12 * scale - (entry.x + row_pad)
				// A chosen person or badge: its colour, before Remove.
				if i < len(p.swatches[list]) {
					colors := app.layout.chat.people[:] if list == .Highlight_People else app.layout.chat.badges[:]
					side := button.h
					swatch := Rect{button.x - 10 * scale - side, button.y, side, side}
					p.swatches[list][i] = swatch
					if hover(app, swatch) {
						draw_rect(r, {swatch.x - 2 * scale, swatch.y - 2 * scale, swatch.w + 4 * scale, swatch.h + 4 * scale}, BROWSE_TEXT)
					}
					draw_rect(r, swatch, highlight_swatch(colors[i].color))
					tw = swatch.x - 12 * scale - (entry.x + row_pad)
				}
				draw_text(r, .Bold, name_size, entry.x + row_pad, entry.y + row_pad, fit_text(r, .Bold, name_size, name, tw), BROWSE_TEXT)
			}
		}

		if s.account {
			si := &app.sign_in
			hidden := streamer_active(app)
			// A purple button, at `rect`.
			account_button :: proc(app: ^App, rect: Rect, label: string, size: f32) {
				r := &app.assets.renderer
				hovered := hover(app, rect)
				draw_rect(r, rect, SIGN_IN_BUTTON_HOVER if hovered else SIGN_IN_BUTTON)
				draw_centered(r, .Bold, size, rect, label, BUTTON_TEXT)
			}
			// Left of `right`, as remove_button places one at the row's end.
			before :: proc(app: ^App, row, right: Rect, label: string) -> Rect {
				b := remove_button(app, row, label)
				b.x = right.x - 8 * app.scale - b.w
				return b
			}

			// The account signed in.
			row := Rect{x, y, list_w, row_h}
			y += row_h + row_gap
			draw_rect(r, row, BROWSE_PLACEHOLDER)
			signed_in := "Signed in (name hidden: streamer mode)" if hidden else fmt.tprintf("Signed in as %s", app.auth.login)
			draw_text(r, .Regular, name_size, row.x + row_pad, row.y + (row.h - lh_name) / 2, signed_in, BROWSE_TEXT)
			button := remove_button(app, row, "Sign out")
			account_button(app, button, "Sign out", text_size)
			if visible(row, rest) {
				si.sign_out = button
			}

			// The others saved, to switch to.
			for other, i in app.accounts {
				row = {x, y, list_w, row_h}
				y += row_h + row_gap
				draw_rect(r, row, BROWSE_PLACEHOLDER)
				name := fmt.tprintf("Account %d", i + 2) if hidden else other.login
				draw_text(r, .Regular, name_size, row.x + row_pad, row.y + (row.h - lh_name) / 2, name, BROWSE_TEXT)
				remove := remove_button(app, row, "Remove")
				switch_to := before(app, row, remove, "Switch")
				account_button(app, remove, "Remove", text_size)
				account_button(app, switch_to, "Switch", text_size)
				if visible(row, rest) {
					si.switch_buttons[i] = switch_to
					si.remove_buttons[i] = remove
				}
			}

			// Adding another: a button, then the code to enter.
			if len(app.accounts) < MAX_ACCOUNTS - 1 {
				row = {x, y, list_w, row_h}
				y += row_h + row_gap
				draw_rect(r, row, BROWSE_PLACEHOLDER)
				text_y := row.y + (row.h - lh_name) / 2
				#partial switch si.state {
				case .Requesting:
					draw_text(r, .Regular, name_size, row.x + row_pad, text_y, "Getting a sign-in code…", BROWSE_DIM_TEXT)
				case .Waiting:
					cancel := remove_button(app, row, "Cancel")
					open := before(app, row, cancel, "Open twitch.tv/activate")
					account_button(app, cancel, "Cancel", text_size)
					account_button(app, open, "Open twitch.tv/activate", text_size)
					left := fmt.tprintf("%d:%02d", max(0, (si.expires_at - app.assets.now_ms) / 1000) / 60, max(0, (si.expires_at - app.assets.now_ms) / 1000) % 60)
					text_room := (open.x - 8 * scale) - (row.x + row_pad)
					if hidden && !si.code_shown {
						show := before(app, row, open, "Show code")
						account_button(app, show, "Show code", text_size)
						if visible(row, rest) {
							si.show_code = show
						}
						text_room = (show.x - 8 * scale) - (row.x + row_pad)
						draw_text(r, .Regular, name_size, row.x + row_pad, text_y, fit_text(r, .Regular, name_size, fmt.tprintf("Code hidden: streamer mode · %s", left), text_room), BROWSE_TEXT)
					} else {
						draw_text(r, .Regular, name_size, row.x + row_pad, text_y, fit_text(r, .Regular, name_size, fmt.tprintf("Enter the code %s · %s", si.code.user_code, left), text_room), BROWSE_TEXT)
					}
					if visible(row, rest) {
						si.link = open
						si.add_button = {}
						// Cancel: the sign-out slot isn't used while adding.
						si.cancel_button = cancel
					}
				case:
					label := "Couldn't add it; try again" if si.state == .Failed else "Add another account"
					draw_text(r, .Regular, name_size, row.x + row_pad, text_y, label, BROWSE_TEXT)
					add := remove_button(app, row, "Add")
					account_button(app, add, "Add", text_size)
					if visible(row, rest) {
						si.add_button = add
					}
				}
			}
		}
		if s.chat_logs {
			row := Rect{x, y, list_w, row_h}
			y += row_h + row_gap
			draw_rect(r, row, BROWSE_PLACEHOLDER)
			where_ := "In the chat-logs folder"
			if dir, ok := chat_logs_dir(); ok {
				where_ = dir
			}
			folder := remove_button(app, row, "Open folder")
			draw_text(r, .Regular, name_size, row.x + row_pad, row.y + (row.h - lh_name) / 2, fit_text(r, .Regular, name_size, where_, folder.x - 8 * scale - (row.x + row_pad)), BROWSE_TEXT)
			hovered := hover(app, folder)
			draw_rect(r, folder, SIGN_IN_BUTTON_HOVER if hovered else SIGN_IN_BUTTON)
			draw_centered(r, .Bold, text_size, folder, "Open folder", BUTTON_TEXT)
			if visible(row, rest) {
				p.chat_logs_folder = folder
			}
		}
		if s.log {
			row := Rect{x, y, list_w, row_h}
			y += row_h + row_gap
			draw_rect(r, row, BROWSE_PLACEHOLDER)
			draw_text(r, .Regular, name_size, row.x + row_pad, row.y + (row.h - lh_name) / 2, fmt.tprintf("Lurker %s's log", APP_VERSION), BROWSE_TEXT)
			copy_label := "Copied" if app.assets.now_ms < p.copied_until else "Copy log"
			folder := remove_button(app, row, "Open log folder")
			// As wide as it is with "Copy log", so it doesn't jump on "Copied".
			copy_w := remove_button(app, row, "Copy log").w
			copy := Rect{folder.x - 8 * scale - copy_w, folder.y, copy_w, folder.h}
			for button, i in ([2]Rect{copy, folder}) {
				hovered := hover(app, button)
				draw_rect(r, button, SIGN_IN_BUTTON_HOVER if hovered else SIGN_IN_BUTTON)
				draw_centered(r, .Bold, text_size, button, copy_label if i == 0 else "Open log folder", BUTTON_TEXT)
			}
			if visible(row, rest) {
				p.copy_log, p.log_folder = copy, folder
			}
			if hovering(app, row, rest) {
				tip, tip_row = LOG_TIP, row
			}
		}
		y += section_gap
	}
	clip_end(r)
	// Not over the language menu, which opens below its row.
	if b.language_menu.open {
		tip = ""
	}
	draw_setting_tip(app, tip, tip_row, rest, text_size)
	return
}

// What the hovered setting does, below its row (above it without room there),
// once the mouse has rested on the row for TOOLTIP_DELAY_MS.
@(private = "file")
draw_setting_tip :: proc(app: ^App, tip: string, row, area: Rect, size: f32) {
	a := &app.assets
	p := &app.browse.settings
	if tip != p.tip {
		p.tip = tip
		p.tip_since = a.now_ms
	}
	if tip == "" {
		return
	}
	if left := p.tip_since + TOOLTIP_DELAY_MS - a.now_ms; left > 0 {
		if a.next_frame_ms < 0 || left < a.next_frame_ms {
			a.next_frame_ms = left
		}
		return
	}
	r := &a.renderer
	pad := 8 * app.scale
	gap := 2 * app.scale
	max_w := min(row.w - 4 * pad, SETTING_TIP_WIDTH * app.scale * r.text_scale)
	lines := wrap_words(a, .Regular, size, tip, max_w)
	w: f32
	for line in lines {
		w = max(w, text_line_width(a, .Regular, size, line))
	}
	lh := line_height(r, .Regular, size)
	box := Rect{row.x + pad, row.y + row.h + gap, w + 2 * pad, f32(len(lines)) * lh + 2 * pad}
	if box.y + box.h > area.y + area.h {
		box.y = row.y - gap - box.h
	}
	box.y = max(box.y, area.y)
	draw_rect(r, box, MENU_HOVER)
	for line, i in lines {
		draw_text_line(a, .Regular, size, box.x + pad, box.y + pad + f32(i) * lh, line, BROWSE_TEXT, max_w)
	}
}

// A button at the right end of `row`.
@(private = "file")
remove_button :: proc(app: ^App, row: Rect, label: string) -> Rect {
	r := &app.assets.renderer
	scale := app.scale
	size := BROWSE_CARD_TEXT_SIZE * scale
	bw := text_width(r, .Bold, size, label) + 24 * scale
	bh := line_height(r, .Bold, size) + 12 * scale
	return {row.x + row.w - 8 * scale - bw, row.y + (row.h - bh) / 2, bw, bh}
}

// An on/off switch with its right edge at `right`, centred on `mid_y`: a track
// with a knob at the right when on. Returns where it is.
@(private = "file")
draw_switch :: proc(app: ^App, right, mid_y: f32, on: bool) -> Rect {
	r := &app.assets.renderer
	scale := app.scale
	h := line_height(r, .Bold, BROWSE_CARD_TEXT_SIZE * scale) + 4 * scale
	w := 2 * h
	track := Rect{right - w, mid_y - h / 2, w, h}
	hovered := hover(app, track)
	color := SIGN_IN_BUTTON if on else USER_CARD_BORDER
	if hovered {
		color = SIGN_IN_BUTTON_HOVER if on else MENU_HOVER
	}
	draw_rect(r, track, color)
	inset := 3 * scale
	knob := h - 2 * inset
	kx := track.x + track.w - inset - knob if on else track.x + inset
	draw_rect(r, {kx, track.y + inset, knob, knob}, BROWSE_TEXT)
	return track
}
