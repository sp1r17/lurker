package app

import "core:fmt"
import "core:log"
import "core:strings"
import sdl "vendor:sdl3"

// Twitch's limit for ordinary chatters; going over locks the account out of chat
// for 30 minutes, so the app refuses first.
CHAT_RATE_LIMIT :: 20
CHAT_RATE_WINDOW_MS :: 30_000
INPUT_BACKGROUND := Color{0x26, 0x26, 0x2c, 255}
SELECTION_BACKGROUND := Color{0x91, 0x47, 0xff, 110}
// The chats never take more of the window than this; with many splits, each gets
// narrower.
MAX_CHAT_SHARE :: 0.6
// With chats hidden, the tab to show them appears while the mouse is this close to
// the window's right edge.
SHOW_CHAT_ZONE :: 80
SHOW_CHAT_TAB :: [2]f32{28, 64}
VOLUME_STEP :: 5
// How long the volume bar shows after a change.
VOLUME_OSD_MS :: 1500
VOLUME_BAR_WIDTH :: 160
// The video's controls (the quality button) show this long after the mouse moves.
CONTROLS_MS :: 2000
// And this long when a stream starts, to show what's playing.
CONTROLS_START_MS :: 3000
// How often streamlink is checked for exiting once the stream has ended.
STREAM_END_POLL_MS :: 50
// After a live stream ends, it's checked for coming back after each of these in
// turn, then every last one: a quick restart is caught quickly, and a stream
// that's over isn't checked for as often.
STREAM_RETRY_MS :: [?]int{5_000, 10_000, 20_000, 40_000, 80_000, 160_000, 300_000}
MENU_ITEM_HEIGHT :: 34
MENU_WIDTH :: 160
MENU_HOVER := Color{0x3a, 0x3a, 0x44, 255}
// The part of the volume bar above 100%.
VOLUME_BOOST :: Color{0xff, 0x9f, 0x43, 255}
CHAT_TOGGLE_BACKGROUND := Color{0x18, 0x18, 0x1b, 220}

Stream_Status :: enum {
	// Streamlink is starting, or waiting out pre-roll ads.
	Starting,
	Playing,
	Offline,
	Ended,
	Failed,
}

// Watching one channel: its video, its chat, and any other chats split beside it.
Watch :: struct {
	channel:         string,
	status:          Stream_Status,
	streamlink:      Streamlink,
	// Streamlink was given the sign-in (for Turbo); cleared if that failed and
	// it's running anonymously instead.
	signed_stream:   bool,
	new_video_frame: bool,
	// Playing in the mini player over the browse screen (mini_player.odin), where
	// it is and its close button (from the last draw).
	minimized:       bool,
	mini_rect:       Rect,
	mini_close:      Rect,
	show_chat:       bool,
	// The chats over the video were hidden with C, for this watch
	// (chat_overlay.odin).
	overlay_hidden:  bool,
	// Where the chats over the video are, and the screen they're over, as laid out
	// last; and their box being moved or resized (chat_overlay.odin).
	overlay_rect:    Rect,
	overlay_screen:  Rect,
	overlay_drag:    Chat_Overlay_Drag,
	// The header button switching between the two, from the last draw.
	overlay_button:  Rect,
	// panes[0] is the watched channel's chat; the rest are splits (Ctrl+T).
	panes:           [dynamic]^Chat_Pane,
	// The pane keys like Enter and Ctrl+F act on.
	focus:           int,
	card:            User_Card,
	// The right-click menu for a chat message (chat_copy.odin).
	message_menu:    Message_Menu,
	// When recent messages were sent (Assets.now_ms), for the rate limit.
	sent_at:         [dynamic]int,
	// The stream's title, game, viewers and start time, if known; when they were
	// last looked up (Assets.now_ms, 0 for never), and whether a lookup is running.
	info:             Stream,
	has_info:         bool,
	info_at:          int,
	info_pending:     bool,
	// The channel was live at the last lookup (stream_info_tick).
	live_now:         bool,
	// Until when (Assets.now_ms) the volume bar shows.
	volume_osd_until: int,
	// What's pinned and predicted, shown above the chat (chat_banner.odin).
	banner:           Chat_Banner,
	// The channel points balance, and asking for it (bonus.odin); and checking
	// for finished drops (drops.odin).
	bonus:            Bonus,
	drops:            Drops,
	// Stalls of the live stream, and the quality it was lowered to for them
	// (buffering.odin); nil for the saved one.
	buffering:        Buffering,
	quality_override: Maybe(Quality),
	// Until when the notice after a screenshot (S) or clip (V) shows, what it
	// says (screenshot.odin), and how long the clip is.
	screenshot_until: int,
	save_result:      Save_Result,
	clip_seconds:     int,
	// The notice from switching upscaling with U, or captions with J, and when
	// it goes, in assets.now_ms.
	notice:           Watch_Notice,
	notice_until:     int,
	// Where the stream stats end, for the volume bar and that notice to go
	// below them; 0 while they're hidden. Set while drawing.
	stats_bottom:     f32,
	// Until when the video's controls show; the quality menu is open.
	controls_until:   int,
	// When mpv reached the stream's end (Assets.now_ms), while streamlink is still
	// exiting; 0 otherwise.
	ended_at:         int,
	// When the stream was started, for STREAMLINK_SERVES_HTTP's retries.
	started_at:       int,
	// After the live stream ended: when to check for it coming back (Assets.now_ms;
	// 0 for not checking), how many checks found it still offline, and whether a
	// check is under way (the stream is starting again).
	retry_at:         int,
	retries:          int,
	retrying:         bool,
	quality_menu:     bool,
	// The renditions the stream playing has (none until known), and the page they
	// were looked up for. Owned.
	qualities:        Renditions,
	qualities_page:   string,
	// The live stream was started before its renditions were known: it's
	// restarted if it isn't in the one quality_playing picks once they are.
	started_blind:    bool,
	// From the last draw, in pixels (zero size when hidden).
	quality_button:   Rect,
	// The layout of several streams (multi.odin).
	view_button:      Rect,
	// The quality menu's choices (quality_choices) and where each was drawn.
	quality_choices:  [MAX_RENDITIONS + 2]Quality,
	quality_items:    [MAX_RENDITIONS + 2]Rect,
	latency_item:     Rect,
	raids_item:       Rect,
	stats_item:       Rect,
	streamer_item:    Rect,
	// "All settings", opening the settings window (settings_window.odin).
	settings_item:    Rect,
	settings_window:  Settings_Window,
	// When this channel's watch began (Assets.now_ms), for the stats.
	watching_since:   int,
	// Ping to Twitch, measured while the stats show (ping_tick), and the latency
	// to broadcaster (latency_tick).
	ping:             Ping_Stats,
	latency:          Latency_Stats,
	// Listens for the channel raiding another, to follow it (raid.odin), and
	// AutoMod's held messages (automod.odin); nil when not listening. The
	// session it has open, and what that's subscribed to: raids, and AutoMod in
	// these channels (IDs). All owned.
	eventsub:         ^Eventsub_Listener,
	eventsub_session: string,
	raids_subscribed: bool,
	automod_rooms:    [dynamic]string,
	// Told to sign in again for AutoMod, once.
	automod_warned:   bool,
	back_button:      Rect,
	// Whether the user follows the channel, and its user ID for changing that;
	// whether a lookup or change is running, and whether a click would unfollow.
	follow:           Follow_State,
	channel_id:       string,
	follow_pending:   bool,
	unfollow_armed:   bool,
	follow_button:    Rect,
	// The channel's last broadcast (owned), looked up once it's offline; whether
	// it's what's playing, and whether its address is being looked up. From the
	// last draw: the button to watch it, and its seek bar.
	vod:              Vod,
	vod_state:        Vod_State,
	playing_vod:      bool,
	vod_pending:      bool,
	vod_button:       Rect,
	// The video's chapters and preview frames (vod_extras.odin), owned, and which
	// video they're for; the playback speed; the chapter list's state and, from
	// the last draw, its button, items and the speed button.
	chapters:         [dynamic]Chapter,
	// The past broadcast's muted stretches (vod_extras.odin). Owned.
	muted:            [dynamic]Muted_Segment,
	storyboard:       Storyboard,
	extras_id:        string,
	speed:            f64,
	chapter_menu:     bool,
	chapters_button:  Rect,
	chapter_items:    [dynamic]Rect,
	speed_button:     Rect,
	// "From the start" is looking up the broadcast being recorded; until when the
	// notice that there's none shows; from the last draw, the button.
	rewinding:        bool,
	no_rewind_until:  int,
	live_button:      Rect,
	// The info bar's button for the channel's video page.
	channel_videos_button: Rect,
	// Until when (Assets.now_ms) the "Resumed at" notice shows, and from where.
	resumed_until:    int,
	resumed_from:     int,
	resume_notice:    Rect,
	videos_button:    Rect,
	seek_bar:         Rect,
	// Rewinding the live stream; and the button back to live, from the last draw
	// (live_rewind.odin).
	rewind:           Live_Rewind,
	go_live_button:   Rect,
	// Catching up after a stall (catch_up.odin).
	catch_up:         Catch_Up,
	// The past broadcast's chat, in place of the live chat while it plays.
	replay:           Chat_Replay,
	// From the last draw, in pixels: the video, the header button that hides the
	// chats, and the tab that shows them again (zero size when not shown).
	video_rect:      Rect,
	// The stream's own picture: all of that, unless there are others beside it
	// (multi.odin).
	main_rect:       Rect,
	// The stream was started as the one being watched, rather than beside it: in
	// the quality picked, and kept for rewinding.
	full:            bool,
	hide_button:     Rect,
	show_tab:        Rect,
}

// Starts watching `channel`, with the splits last open with it unless not
// `restore`. `info`, if known (from the browse screen), shows right away. Each
// watch is a new session: jobs started for an earlier one are ignored when they
// finish.
// Without `live`, the stream isn't started: a past broadcast is played instead
// (watch_start_vod).
watch_start :: proc(app: ^App, channel: string, restore := true, info: ^Stream = nil, live := true) {
	if app.screen == .Watch {
		watch_stop(app)
	}
	preview_unhover(app)
	app.session += 1
	w := &app.watch
	w^ = watch_new(app, channel)
	if info != nil {
		watch_set_info(app, info^)
		// Just fetched by the browse screen: the next lookup can wait.
		w.info_at = max(app.assets.now_ms, 1)
	}
	if live {
		start_stream(app, signed = app.signed_in)
		entry := History_Entry{kind = .Live, id = channel, login = channel}
		if info != nil {
			entry.channel_name, entry.title, entry.game = info.user_name, info.title, info.game_name
		}
		history_add(&app.history, entry)
	}
	watch_join(app, restore)
}

// A watch of `channel`, with nothing started.
watch_new :: proc(app: ^App, channel: string) -> Watch {
	return {
		channel        = strings.clone(channel),
		status         = .Starting,
		show_chat      = !app.layout.hide_chat,
		speed          = 1,
		watching_since = app.assets.now_ms,
	}
}

// Everything about the watched channel besides its stream: its chat, with the
// splits last open with it if `restore`, whether it's followed, and raids.
watch_join :: proc(app: ^App, restore: bool) {
	w := &app.watch
	follow_lookup(app)
	p := pane_new(app)
	pane_join(app, p, w.channel)
	append(&w.panes, p)
	if restore {
		for split in layout_splits(app, w.channel) {
			watch_add_split(app, split)
		}
	}
	set_title(app, w.channel)
	app.screen = .Watch
	watch_listen(app)
}

// Opens `channel`'s chat as a split.
watch_add_split :: proc(app: ^App, channel: string) {
	p := pane_new(app)
	pane_join(app, p, channel)
	append(&app.watch.panes, p)
}

// Stops the video and chats and goes back to browsing.
watch_stop :: proc(app: ^App) {
	w := &app.watch
	watched_note(app)
	multi_stop(app)
	player_command(&app.player, {"stop"})
	streamlink_stop(&w.streamlink)
	// So the next channel doesn't start on this one's last frame.
	player_clear(&app.player)
	watch_leave(app)
	set_title(app, "")
	app.screen = .Browse
}

// Closes everything about the watched channel besides its stream (watch_join),
// and forgets it. Jobs started for it are ignored when they finish.
watch_leave :: proc(app: ^App) {
	w := &app.watch
	watch_eventsub_stop(app)
	user_card_close(app)
	message_menu_close(&w.message_menu)
	box_unfocus(app)
	settings_window_close(app)
	for p in w.panes {
		pane_destroy(app, p)
	}
	delete(w.panes)
	delete(w.sent_at)
	if w.has_info {
		destroy_stream(w.info)
	}
	delete(w.channel)
	delete(w.channel_id)
	delete(w.qualities_page)
	latency_reset(&w.latency)
	destroy_vod(w.vod)
	replay_destroy(&w.replay)
	vod_extras_clear(app)
	chat_banner_destroy(&w.banner)
	delete(w.chapter_items)
	w^ = {}
	app.session += 1
}

// Adds a split that asks which channel to join.
watch_add_pane :: proc(app: ^App) {
	w := &app.watch
	watch_show_chat(app, true)
	p := pane_new(app)
	append(&w.panes, p)
	w.focus = len(w.panes) - 1
	box_focus(app, p, .Chat)
}

// Closes a split. The watched channel's own chat (panes[0]) stays.
watch_close_pane :: proc(app: ^App, p: ^Chat_Pane) {
	w := &app.watch
	for pane, i in w.panes {
		if pane != p || i == 0 {
			continue
		}
		if w.card.open && w.card.pane == p.id {
			user_card_close(app)
		}
		had_channel := p.channel != ""
		pane_destroy(app, p)
		ordered_remove(&w.panes, i)
		w.focus = min(w.focus, len(w.panes) - 1)
		if had_channel {
			layout_remember(app)
		}
		return
	}
}

// The pane with this ID, or nil if it has closed.
find_pane :: proc(app: ^App, id: int) -> ^Chat_Pane {
	for p in app.watch.panes {
		if p.id == id {
			return p
		}
	}
	return nil
}

set_title :: proc(app: ^App, channel: string) {
	title := fmt.tprintf("%s - %s", channel, APP_NAME) if channel != "" else APP_NAME
	sdl.SetWindowTitle(app.window, strings.clone_to_cstring(title, context.temp_allocator))
}

start_stream :: proc(app: ^App, signed: bool) {
	w := &app.watch
	w.status = .Starting
	w.signed_stream = signed
	w.ended_at = 0
	w.started_at = app.assets.now_ms
	// Another rendition, or the stream started over: its anchor is taken again.
	latency_reset(&w.latency)
	w.rewind = {}
	w.catch_up = {}
	// Not the last video's, nor the last stream's if it was catching up.
	player_set_speed(&app.player, 1)
	w.retry_at = 0
	s: Streamlink
	ok: bool
	l := &app.layout
	qualities_request(app, fmt.tprintf("https://twitch.tv/%s", w.channel))
	w.started_blind = !renditions_known(w.qualities)
	if signed {
		s, ok = streamlink_start(w.channel, watch_quality(app), w.qualities, l.low_latency, app.client_id, app.auth.access_token)
	} else {
		s, ok = streamlink_start(w.channel, watch_quality(app), w.qualities, l.low_latency)
	}
	if !ok {
		w.status = .Failed
		return
	}
	w.streamlink = s
	w.full = true
	player_load(&app.player, streamlink_url(&w.streamlink), l.low_latency, l.latency_buffer_ms, l.video_enhancement)
}

// Switches the stream to `q` (restarting it) and remembers it for every channel.
watch_set_quality :: proc(app: ^App, q: Quality) {
	w := &app.watch
	w.quality_menu = false
	was := quality_playing(watch_quality(app), w.qualities)
	// Picking one undoes lowering it for buffering.
	lowered := w.quality_override != nil
	w.quality_override = nil
	if q == app.layout.quality && !lowered {
		return
	}
	app.layout.quality = q
	layout_save(&app.layout)
	// Source, say, may be the rendition already playing.
	if !renditions_known(w.qualities) || quality_playing(q, w.qualities) != was {
		restart_stream(app)
	}
}

// The live stream's renditions are known now: if it was started without them and
// isn't in the one the quality picks, it starts again in that one.
watch_renditions_found :: proc(app: ^App) {
	w := &app.watch
	if !w.started_blind || w.playing_vod {
		return
	}
	w.started_blind = false
	q := watch_quality(app)
	if quality_blind(q, w.qualities) != quality_playing(q, w.qualities) {
		restart_stream(app)
	}
}

// Turns low latency on or off (restarting the stream) and remembers it.
watch_toggle_low_latency :: proc(app: ^App) {
	app.watch.quality_menu = false
	app.layout.low_latency = !app.layout.low_latency
	layout_save(&app.layout)
	restart_stream(app)
}

restart_stream :: proc(app: ^App) {
	if app.watch.playing_vod {
		// Picks up where it was, in the new quality.
		watch_play_vod(app, vod_position(app))
		return
	}
	player_command(&app.player, {"stop"})
	streamlink_stop(&app.watch.streamlink)
	start_stream(app, signed = app.signed_in)
}

// The mouse moved over the window: show the video's controls for a while.
watch_mouse_moved :: proc(app: ^App, x, y: f32) {
	if in_rect(app.watch.video_rect, x, y) {
		app.watch.controls_until = app.assets.now_ms + CONTROLS_MS
	}
}

// ms until the controls hide, for the main loop's wait; -1 if they aren't showing.
controls_wait :: proc(app: ^App) -> int {
	w := &app.watch
	left := w.controls_until - app.assets.now_ms
	return left if app.screen == .Watch && !w.quality_menu && left > 0 else -1
}

// Whether (x, y) is on the video's controls, which take clicks rather than
// dragging the window.
on_controls :: proc(app: ^App, x, y: f32) -> bool {
	w := &app.watch
	if on_settings_window(app, x, y) {
		return true
	}
	if on_extra(app, x, y) || (w.view_button.w > 0 && in_rect(w.view_button, x, y)) {
		return true
	}
	if w.quality_button.w > 0 && in_rect(w.quality_button, x, y) {
		return true
	}
	if w.back_button.w > 0 && in_rect(w.back_button, x, y) {
		return true
	}
	if w.follow_button.w > 0 && in_rect(w.follow_button, x, y) {
		return true
	}
	if (w.live_button.w > 0 && in_rect(w.live_button, x, y)) || (w.go_live_button.w > 0 && in_rect(w.go_live_button, x, y)) {
		return true
	}
	if w.channel_videos_button.w > 0 && in_rect(w.channel_videos_button, x, y) {
		return true
	}
	if (w.chapters_button.w > 0 && in_rect(w.chapters_button, x, y)) || (w.speed_button.w > 0 && in_rect(w.speed_button, x, y)) {
		return true
	}
	for item in w.chapter_items {
		if in_rect(item, x, y) {
			return true
		}
	}
	if (w.seek_bar.w > 0 && in_rect(w.seek_bar, x, y)) || (w.vod_button.w > 0 && in_rect(w.vod_button, x, y)) || (w.videos_button.w > 0 && in_rect(w.videos_button, x, y)) {
		return true
	}
	if w.quality_menu {
		for item in w.quality_items {
			if item.w > 0 && in_rect(item, x, y) {
				return true
			}
		}
		if in_rect(w.latency_item, x, y) || in_rect(w.raids_item, x, y) || in_rect(w.stats_item, x, y) || in_rect(w.streamer_item, x, y) || in_rect(w.settings_item, x, y) {
			return true
		}
	}
	return false
}

// A click on the controls. Returns true if it was used; any click elsewhere
// closes the menu.
@(private = "file")
controls_click :: proc(app: ^App, x, y: f32) -> bool {
	w := &app.watch
	if chapter_menu_click(app, x, y) {
		w.quality_menu = false
		return true
	}
	if w.speed_button.w > 0 && in_rect(w.speed_button, x, y) {
		// The next speed up, back to the slowest after the fastest.
		next := VOD_SPEEDS[0]
		for speed in VOD_SPEEDS {
			if speed > w.speed {
				next = speed
				break
			}
		}
		vod_set_speed(app, next)
		return true
	}
	if !w.quality_menu && vod_click(app, x, y) {
		return true
	}
	if w.quality_menu {
		for item, i in w.quality_items {
			if item.w > 0 && in_rect(item, x, y) {
				watch_set_quality(app, w.quality_choices[i])
				return true
			}
		}
		if in_rect(w.latency_item, x, y) {
			watch_toggle_low_latency(app)
			return true
		}
		if in_rect(w.raids_item, x, y) {
			watch_toggle_raids(app)
			return true
		}
		if in_rect(w.streamer_item, x, y) {
			w.quality_menu = false
			streamer_toggle(app)
			return true
		}
		if in_rect(w.stats_item, x, y) {
			watch_toggle_stats(app)
			return true
		}
		if in_rect(w.settings_item, x, y) {
			settings_window_open(app)
			return true
		}
	}
	if w.quality_button.w > 0 && in_rect(w.quality_button, x, y) {
		w.quality_menu = !w.quality_menu
		return true
	}
	if w.view_button.w > 0 && in_rect(w.view_button, x, y) {
		w.quality_menu = false
		multi_next_view(app)
		return true
	}
	if w.back_button.w > 0 && in_rect(w.back_button, x, y) {
		watch_back(app)
		return true
	}
	if w.follow_button.w > 0 && in_rect(w.follow_button, x, y) {
		follow_click(app)
		return true
	}
	if w.quality_menu {
		w.quality_menu = false
		return true
	}
	return false
}

// The quality button at the video's bottom right, and its menu above it.
@(private = "file")
draw_controls :: proc(app: ^App) {
	w := &app.watch
	w.quality_button = {}
	w.view_button = {}
	w.quality_items = {}
	w.latency_item = {}
	w.raids_item = {}
	w.stats_item = {}
	w.streamer_item = {}
	w.settings_item = {}
	w.go_live_button = {}
	if !controls_visible(app) {
		return
	}
	r := &app.assets.renderer
	scale := app.scale
	size := BROWSE_CARD_TEXT_SIZE * scale
	pad := 12 * scale
	playing := quality_playing(watch_quality(app), w.qualities)
	label := quality_label(playing)
	lh := line_height(r, .Bold, size)
	// A chevron after the label, drawn: Noto Sans has no "▼".
	arrow := lh * 0.4
	gap := lh * 0.35
	lw := text_width(r, .Bold, size, label)
	bw := lw + gap + arrow + 2 * pad
	bh := lh + pad
	v := w.video_rect
	w.quality_button = {v.x + v.w - bw - 16 * scale, v.y + v.h - bh - 16 * scale, bw, bh}
	hovered := hover(app, w.quality_button)
	draw_rect(r, w.quality_button, MENU_HOVER if hovered || w.quality_menu else CHAT_TOGGLE_BACKGROUND)
	b := w.quality_button
	draw_text(r, .Bold, size, b.x + pad, b.y + (b.h - lh) / 2, label, BROWSE_TEXT)
	ax := b.x + pad + lw + gap
	ay := b.y + b.h / 2 - arrow / 4
	stroke := max(1.5, 2 * scale * r.text_scale)
	draw_line(r, ax, ay, ax + arrow / 2, ay + arrow / 2, stroke, BROWSE_TEXT)
	draw_line(r, ax + arrow / 2, ay + arrow / 2, ax + arrow, ay, stroke, BROWSE_TEXT)
	right := w.quality_button.x
	if multi_count(&app.multi) > 0 {
		view := "Grid" if app.layout.multi_view == .Grid else "One large"
		view_w := text_width(r, .Bold, size, view) + 2 * pad
		w.view_button = {right - 8 * scale - view_w, b.y, view_w, b.h}
		draw_rect(r, w.view_button, MENU_HOVER if hover(app, w.view_button) else CHAT_TOGGLE_BACKGROUND)
		draw_centered(r, .Bold, size, w.view_button, view, BROWSE_TEXT)
		right = w.view_button.x
	}
	draw_vod_seek(app, right)
	draw_live_seek(app, right)
	if !w.quality_menu {
		return
	}

	// The qualities, a divider, then the low latency, raid, stats and streamer
	// mode switches, and all the settings when signed in.
	divider := 9 * scale
	choices, items := quality_choices(watch_quality(app), w.qualities)
	extras := 5 if app.signed_in else 4
	// Grows with the text size, to fit its labels, as far as there's room above
	// the button.
	top := 8 * scale
	item_h := menu_item_height(app, items + extras, divider, w.quality_button.y - 6 * scale - top)
	w.quality_choices = choices
	labels: [len(choices)]string
	menu_w := max(MENU_WIDTH * scale * r.text_scale, bw)
	for c, i in choices[:items] {
		labels[i] = quality_label(quality_playing(c, w.qualities))
		if c.kind == .Source && renditions_known(w.qualities) {
			// Unless the highest allowed left Source out.
			labels[i] = fmt.tprintf("%s (%s)", labels[i], "highest allowed" if w.qualities.capped else "Source")
		}
		// Room for the check mark too (draw_menu_item).
		lh_regular := line_height(r, .Regular, size)
		menu_w = max(menu_w, text_width(r, .Bold, size, labels[i]) + 2 * pad + lh_regular * 0.55 + 8 * scale)
	}
	menu_h := item_h * f32(items + extras) + divider
	menu := Rect{w.quality_button.x + w.quality_button.w - menu_w, max(w.quality_button.y - 6 * scale - menu_h, top), menu_w, menu_h}
	hidden := menu_hover_begin(app, menu)
	defer menu_hover_end(app, hidden)
	draw_rect(r, menu, USER_CARD_BACKGROUND)
	for c, i in choices[:items] {
		item := Rect{menu.x, menu.y + f32(i) * item_h, menu.w, item_h}
		w.quality_items[i] = item
		draw_menu_item(app, item, labels[i], quality_playing(c, w.qualities) == playing)
	}
	line_y := menu.y + item_h * f32(items) + divider / 2
	draw_rect(r, {menu.x + pad, line_y, menu.w - 2 * pad, scale}, USER_CARD_BORDER)
	below := menu.y + item_h * f32(items) + divider
	w.latency_item = {menu.x, below, menu.w, item_h}
	draw_menu_item(app, w.latency_item, "Low latency", app.layout.low_latency)
	w.raids_item = {menu.x, below + item_h, menu.w, item_h}
	draw_menu_item(app, w.raids_item, "Follow raids", !app.layout.raids_off)
	w.stats_item = {menu.x, below + 2 * item_h, menu.w, item_h}
	draw_menu_item(app, w.stats_item, "Stream stats", app.layout.stats)
	w.streamer_item = {menu.x, below + 3 * item_h, menu.w, item_h}
	draw_menu_item(app, w.streamer_item, "Streamer mode", streamer_active(app))
	if app.signed_in {
		w.settings_item = {menu.x, below + 4 * item_h, menu.w, item_h}
		draw_menu_item(app, w.settings_item, "All settings…", false)
	}
}

// The height of a menu's items: MENU_ITEM_HEIGHT, grown with the text, but
// less when `count` of them and `extra` (dividers) wouldn't fit in `room`, as
// with large text in a small window. Never less than a line of text.
menu_item_height :: proc(app: ^App, count: int, extra, room: f32) -> f32 {
	r := &app.assets.renderer
	scale := app.scale
	item_h := MENU_ITEM_HEIGHT * scale * r.text_scale
	if count <= 0 {
		return item_h
	}
	least := line_height(r, .Regular, BROWSE_CARD_TEXT_SIZE * scale) + 4 * scale
	return max(min(item_h, (room - extra) / f32(count)), least)
}

draw_menu_item :: proc(app: ^App, item: Rect, label: string, checked: bool, color := BROWSE_TEXT) {
	r := &app.assets.renderer
	scale := app.scale
	size := BROWSE_CARD_TEXT_SIZE * scale
	pad := 12 * scale
	if hover(app, item) {
		draw_rect(r, item, MENU_HOVER)
	}
	lh := line_height(r, .Regular, size)
	ty := item.y + (item.h - lh) / 2
	// Room for the check mark, which grows with the text.
	mark := lh * 0.55
	if checked {
		// Drawn: Noto Sans has no "✓".
		mx := item.x + pad
		my := item.y + (item.h - mark) / 2
		stroke := max(1.5, 2 * scale * r.text_scale)
		draw_line(r, mx, my + mark * 0.55, mx + mark * 0.38, my + mark * 0.9, stroke, BROWSE_ACCENT)
		draw_line(r, mx + mark * 0.38, my + mark * 0.9, mx + mark, my + mark * 0.1, stroke, BROWSE_ACCENT)
	}
	draw_text(r, .Bold if checked else .Regular, size, item.x + pad + mark + 8 * scale, ty, label, color)
}

// Acts on what mpv reports: the stream showing, or ending.
watch_player_events :: proc(app: ^App, events: Player_Events) {
	w := &app.watch
	if app.screen != .Watch {
		return
	}
	// Also sent after mpv catches up (as after a seek): only the first time shows
	// the controls.
	if .Playing in events && w.status == .Starting {
		w.status = .Playing
		w.controls_until = app.assets.now_ms + CONTROLS_START_MS
		if w.playing_vod && w.resumed_from > 0 {
			w.resumed_until = app.assets.now_ms + RESUME_NOTICE_MS
		}
		// The first frame is ready: draw it now rather than on mpv's next redraw.
		w.new_video_frame = true
		if w.retrying {
			w.retrying = false
			w.retries = 0
			pane_notice(app, w.panes[0], "The stream is back.")
		}
	}
	if .Ended in events && w.ended_at == 0 {
		w.ended_at = max(app.assets.now_ms, 1)
		watch_stream_ended(app)
	}
}

// After mpv reaches the stream's end: says why, once streamlink has exited, which
// takes a moment. Checked without waiting, so the window doesn't freeze meanwhile;
// returns false while it's still running.
@(private = "file")
watch_stream_ended :: proc(app: ^App) -> bool {
	w := &app.watch
	outcome, done := streamlink_outcome(&w.streamlink)
	when STREAMLINK_SERVES_HTTP {
		if !done && w.status == .Starting && !w.playing_vod && app.assets.now_ms - w.started_at < STREAMLINK_HTTP_WAIT_MS {
			// mpv got there before streamlink's server was up: try again shortly.
			if app.assets.now_ms - w.ended_at < STREAMLINK_HTTP_RETRY_MS {
				return false
			}
			w.ended_at = 0
			player_load(&app.player, streamlink_url(&w.streamlink), app.layout.low_latency, app.layout.latency_buffer_ms, app.layout.video_enhancement)
			return true
		}
		if !done && w.status == .Playing {
			// The server outlives the broadcast; mpv reaching its end is the end.
			streamlink_stop(&w.streamlink)
			outcome, done = .Ended, true
		}
	}
	if !done {
		if app.assets.now_ms - w.ended_at < STREAMLINK_EXIT_WAIT_MS {
			return false
		}
		// Still running: mpv gave up on the stream, not streamlink.
		streamlink_stop(&w.streamlink)
		outcome = .Streamlink_Failed
	}
	w.ended_at = 0
	switch outcome {
	case .None, .Ended, .Offline:
		if w.retrying || (outcome != .Offline && !w.playing_vod) {
			// The live stream ended while watching it, or a check found it still
			// offline.
			stream_retry_later(app)
		} else if outcome == .Ended && watch_play_next_clip(app) {
			return true
		} else {
			w.status = .Offline if outcome == .Offline else .Ended
		}
		vod_lookup(app)
	case .Streamlink_Failed:
		if w.signed_stream && w.status == .Starting {
			// Twitch may refuse the sign-in for playback; watching without it beats
			// not watching (streamlink still cuts the ads).
			log.warn("streamlink failed with the sign-in; trying without it")
			start_stream(app, signed = false)
			return true
		}
		if w.retrying {
			stream_retry_later(app)
			return true
		}
		w.status = .Failed
	}
	return true
}

// Shows the stream as ended, and checks for it coming back after the next of
// STREAM_RETRY_MS.
stream_retry_later :: proc(app: ^App) {
	w := &app.watch
	if w.retrying {
		w.retries += 1
	}
	w.retrying = false
	w.status = .Ended
	delays := STREAM_RETRY_MS
	w.retry_at = app.assets.now_ms + delays[min(w.retries, len(delays) - 1)]
}

// Starts the stream again once a check for it coming back is due. Returns ms
// until then, for the main loop's wait.
stream_retry_tick :: proc(app: ^App) -> int {
	w := &app.watch
	if app.screen != .Watch || w.retry_at == 0 || w.playing_vod {
		return -1
	}
	if left := w.retry_at - app.assets.now_ms; left > 0 {
		return left
	}
	w.retrying = true
	streamlink_stop(&w.streamlink)
	start_stream(app, signed = app.signed_in)
	return -1
}

// ms until streamlink is next checked for exiting after the stream's end, for the
// main loop's wait; 0 when it just has, to draw the outcome; -1 if not waiting.
stream_end_tick :: proc(app: ^App) -> int {
	w := &app.watch
	if app.screen != .Watch || w.ended_at == 0 {
		return -1
	}
	return 0 if watch_stream_ended(app) else STREAM_END_POLL_MS
}

// Takes new messages from every chat.
watch_chat_arrived :: proc(app: ^App) {
	if app.screen != .Watch {
		return
	}
	for p in app.watch.panes {
		pane_chat_arrived(app, p)
	}
	// Whether the user moderates a chat is known once it's joined.
	watch_listen(app)
}

// Keys when not typing. Returns true if the key was used.
watch_key :: proc(app: ^App, key: sdl.KeyboardEvent) -> bool {
	w := &app.watch
	focused := w.panes[w.focus]
	if key.mod & SHORTCUT_MOD != {} {
		switch key.key {
		case sdl.K_T:
			watch_add_pane(app)
		case sdl.K_W:
			watch_close_pane(app, focused)
		case sdl.K_COMMA:
			settings_window_toggle(app)
		case sdl.K_M:
			mentions_toggle(app)
		case sdl.K_C:
			for p in w.panes {
				if p.view.selection.shown {
					copy_text(chat_selection_text(&p.view))
				}
			}
		case:
			return false
		}
		return true
	}
	switch key.key {
	case sdl.K_ESCAPE:
		switch {
		case w.settings_window.open && app.browse.language_menu.open:
			app.browse.language_menu.open = false
		case w.settings_window.open:
			settings_window_close(app)
		case w.quality_menu:
			w.quality_menu = false
		case w.chapter_menu:
			w.chapter_menu = false
		case w.message_menu.open:
			message_menu_close(&w.message_menu)
		case w.card.open:
			user_card_close(app)
		case app.mentions.open:
			app.mentions.open = false
		case focused.searching:
			search_close(app, focused)
		case:
			watch_back(app)
		}
	case sdl.K_SPACE:
		player_toggle_pause(&app.player)
	case sdl.K_M:
		set_volume(app, app.layout.volume, !app.layout.muted)
	case sdl.K_UP:
		set_volume(app, app.layout.volume + VOLUME_STEP, false)
	case sdl.K_DOWN:
		set_volume(app, app.layout.volume - VOLUME_STEP, app.layout.muted)
	case sdl.K_C:
		watch_toggle_chats(app, !chats_shown(app))
	case sdl.K_O:
		watch_toggle_overlay(app)
	case sdl.K_R:
		// A frozen or stuttering stream, started again; a video, from where it is.
		restart_stream(app)
	case sdl.K_I:
		watch_toggle_stats(app)
	case sdl.K_S:
		watch_screenshot(app)
	case sdl.K_V:
		watch_save_clip(app)
	case sdl.K_G:
		multi_next_view(app)
	case sdl.K_U:
		watch_toggle_upscaling(app)
	case sdl.K_J:
		watch_toggle_captions(app)
	case sdl.K_RETURN, sdl.K_KP_ENTER:
		if (w.status == .Offline || w.status == .Ended) && w.vod_state == .Found {
			watch_play_vod(app)
		} else {
			box_focus(app, focused, .Chat)
		}
	case:
		return vod_key(app, key)
	}
	return true
}

// Sets mpv's volume (0 to MAX_VOLUME; above 100 boosts) and mute, shows the
// volume bar, and saves both. Raising the volume unmutes, as in most players.
set_volume :: proc(app: ^App, volume: int, muted: bool) {
	l := &app.layout
	l.volume = clamp(volume, 0, MAX_VOLUME)
	l.muted = muted
	apply_volume(app)
	app.watch.volume_osd_until = app.assets.now_ms + VOLUME_OSD_MS
	// They show in the same place.
	app.watch.notice_until = 0
	layout_save(l)
}

// Tells mpv everything saved about the sound, and the captions, as for a player
// that's now the one heard and watched.
apply_player_settings :: proc(app: ^App) {
	player_set_captions(&app.player, app.layout.captions)
	player_set_caption_style(&app.player, &app.layout)
	player_set_normalize(&app.player, app.layout.normalize_audio)
	player_set_audio_device(&app.player, app.layout.audio_device)
	player_set_audio_delay(&app.player, app.layout.audio_delay_ms)
	apply_volume(app)
}

// Tells mpv the saved volume and mute.
apply_volume :: proc(app: ^App) {
	volume := strings.clone_to_cstring(fmt.tprint(app.layout.volume), context.temp_allocator)
	player_command(&app.player, {"set", "volume", volume})
	player_command(&app.player, {"set", "mute", "yes" if app.layout.muted else "no"})
}

// The volume bar, at the video's top left: a speaker level or "Muted".
@(private = "file")
draw_volume :: proc(app: ^App) {
	w := &app.watch
	if app.assets.now_ms >= w.volume_osd_until {
		return
	}
	r := &app.assets.renderer
	scale := app.scale
	size := BROWSE_CARD_TEXT_SIZE * scale
	pad := 10 * scale
	lh := line_height(r, .Bold, size)
	label := "Muted" if app.layout.muted else fmt.tprintf("Volume %d%%", app.layout.volume)
	bar_w := VOLUME_BAR_WIDTH * scale
	top := osd_top(app)
	panel := Rect{w.video_rect.x + 16 * scale, top + 16 * scale, bar_w + 2 * pad, lh + 14 * scale + 2 * pad}
	draw_rect(r, panel, CHAT_TOGGLE_BACKGROUND)
	draw_text(r, .Bold, size, panel.x + pad, panel.y + pad, label, BROWSE_TEXT)
	// The bar spans 0 to MAX_VOLUME, with a tick at 100% and the boost above it in
	// orange.
	track := Rect{panel.x + pad, panel.y + pad + lh + 6 * scale, bar_w, 6 * scale}
	draw_rect(r, track, INPUT_BACKGROUND)
	full := track.w * 100 / MAX_VOLUME
	if !app.layout.muted {
		level := track.w * f32(app.layout.volume) / MAX_VOLUME
		draw_rect(r, {track.x, track.y, min(level, full), track.h}, BROWSE_ACCENT)
		if level > full {
			draw_rect(r, {track.x + full, track.y, level - full, track.h}, VOLUME_BOOST)
		}
	}
	draw_rect(r, {track.x + full - scale, track.y - 3 * scale, 2 * scale, track.h + 6 * scale}, BROWSE_TEXT)
}

// ms until the volume bar hides, for the main loop's wait; -1 if it isn't showing.
volume_osd_wait :: proc(app: ^App) -> int {
	left := max(app.watch.volume_osd_until, app.watch.notice_until) - app.assets.now_ms
	return left if app.screen == .Watch && left > 0 else -1
}

// Switches the upscaling shader on or off for what's playing, whatever the
// setting, to compare the two on the same picture, and says which it is now.
@(private = "file")
watch_toggle_upscaling :: proc(app: ^App) {
	w := &app.watch
	if w.status != .Playing {
		return
	}
	if !player_set_upscaling(&app.player, !app.player.upscaling) {
		return
	}
	watch_notice(app, .Sharp)
}

// Shows Twitch's closed captions, or hides them, and remembers it.
set_captions :: proc(app: ^App, on: bool) {
	app.layout.captions = on
	player_set_captions(&app.player, on)
	layout_save(&app.layout)
}

// Turns the captions on or off while watching, and says which they are now.
@(private = "file")
watch_toggle_captions :: proc(app: ^App) {
	set_captions(app, !app.layout.captions)
	watch_notice(app, .Captions)
}

// What the notice where the volume bar shows is about.
Watch_Notice :: enum {
	Sharp,
	Captions,
}

// Shows the notice about `n`, in place of the volume bar.
@(private = "file")
watch_notice :: proc(app: ^App, n: Watch_Notice) {
	w := &app.watch
	w.notice = n
	w.notice_until = app.assets.now_ms + VOLUME_OSD_MS
	w.volume_osd_until = 0
}

// Where the volume bar and the U and J notices go, 16 px above their top:
// below the stream info bar while that's showing, and below the stream stats.
@(private = "file")
osd_top :: proc(app: ^App) -> f32 {
	w := &app.watch
	top := w.video_rect.y + (stream_info_height(app) if controls_visible(app) else 0)
	if w.stats_bottom > 0 {
		top = max(top, w.stats_bottom - 8 * app.scale)
	}
	return top
}

// The notice from U or J, where the volume bar shows: what upscaling is doing
// now, or whether captions are on.
@(private = "file")
draw_notice :: proc(app: ^App) {
	w := &app.watch
	if app.assets.now_ms >= w.notice_until {
		return
	}
	r := &app.assets.renderer
	scale := app.scale
	size := BROWSE_CARD_TEXT_SIZE * scale
	pad := 10 * scale
	lh := line_height(r, .Bold, size)
	label: string
	switch w.notice {
	case .Sharp:
		s := app.player.stats
		label = fmt.tprintf("Sharp: %s", upscaling_text(app.player.upscaling, {s.width.? or_else 0, s.height.? or_else 0}, {w.video_rect.w, w.video_rect.h}))
	case .Captions:
		label = "Captions on" if app.layout.captions else "Captions off"
	}
	top := osd_top(app)
	panel := Rect{w.video_rect.x + 16 * scale, top + 16 * scale, text_width(r, .Bold, size, label) + 2 * pad, lh + 2 * pad}
	draw_rect(r, panel, CHAT_TOGGLE_BACKGROUND)
	draw_text(r, .Bold, size, panel.x + pad, panel.y + pad, label, BROWSE_TEXT)
}

// Shows or hides the chats, and remembers it for every channel.
watch_show_chat :: proc(app: ^App, show: bool) {
	w := &app.watch
	w.show_chat = show
	if !show {
		box_unfocus(app)
		user_card_close(app)
	}
	if app.layout.hide_chat == !show {
		return
	}
	app.layout.hide_chat = !show
	layout_save(&app.layout)
}

// Whether the mouse is where the show-chat tab appears.
show_tab_hovered :: proc(app: ^App, screen_w: f32) -> bool {
	return !chats_shown(app) && app.mouse.x >= screen_w - SHOW_CHAT_ZONE * app.scale && app.mouse.x < screen_w
}

// The pane under (x, y), or nil.
pane_at :: proc(app: ^App, x, y: f32) -> (p: ^Chat_Pane, index: int) {
	if !chats_shown(app) {
		return nil, -1
	}
	for pane, i in app.watch.panes {
		if in_rect(pane.rect, x, y) {
			return pane, i
		}
	}
	return nil, -1
}

watch_click :: proc(app: ^App, x, y: f32) {
	w := &app.watch
	// Over everything.
	if settings_window_click(app, x, y) {
		return
	}
	if message_menu_click(app, x, y) {
		return
	}
	if w.card.open && in_rect(w.card.rect, x, y) {
		user_card_click(app, x, y)
		return
	}
	if mentions_click(app, x, y) {
		return
	}
	// The chats over the video are drawn over its buttons, so they take the click.
	if !on_chat_overlay(app, x, y) && controls_click(app, x, y) {
		return
	}
	// A header or an edge of the chats over the video moves or resizes them.
	if chat_overlay_press(app, x, y) {
		return
	}
	if chats_shown(app) && w.hide_button.w > 0 && in_rect(w.hide_button, x, y) {
		watch_toggle_chats(app, false)
		return
	}
	if chats_shown(app) && w.overlay_button.w > 0 && in_rect(w.overlay_button, x, y) {
		watch_toggle_overlay(app)
		return
	}
	if !chats_shown(app) && w.show_tab.w > 0 && in_rect(w.show_tab, x, y) {
		watch_toggle_chats(app, true)
		return
	}
	if !on_chat_overlay(app, x, y) && multi_click(app, x, y) {
		return
	}
	p, i := pane_at(app, x, y)
	for other in w.panes {
		if other != p {
			emote_panel_close(app, other)
		}
	}
	if p == nil {
		box_unfocus(app)
		user_card_dismiss(app)
		return
	}
	w.focus = i
	pane_click(app, p, x, y)
}

// A right-click: on a chat message, its menu.
watch_right_click :: proc(app: ^App, x, y: f32) {
	message_menu_close(&app.watch.message_menu)
	if on_settings_window(app, x, y) {
		return
	}
	if user_card_right_click(app, x, y) {
		return
	}
	p, i := pane_at(app, x, y)
	if p == nil || !in_rect(p.messages_rect, x, y) {
		return
	}
	if m, found := chat_view_message_at(&p.view, x, y); found {
		app.watch.focus = i
		message_menu_open(app, p, m, x, y)
	}
}

// Leaves the stream for `login`'s video page.
watch_open_videos :: proc(app: ^App, login, name: string) {
	// Copies: they may point into what stopping the stream frees.
	channel := strings.clone(login, context.temp_allocator)
	display := strings.clone(name, context.temp_allocator)
	watch_back(app)
	browse_open_videos(app, channel, display)
}

// The wheel scrolls a chat, or over the video, changes the volume as in mpv.
watch_scroll :: proc(app: ^App, x, y, wheel_y: f32) {
	if settings_window_scroll(app, x, y, wheel_y) {
		return
	}
	if user_card_scroll(app, x, y, wheel_y) {
		return
	}
	if mentions_scroll(app, x, y, wheel_y) {
		return
	}
	if p, _ := pane_at(app, x, y); p != nil {
		if emote_panel_scroll(app, p, x, y, wheel_y) {
			return
		}
		if in_rect(p.messages_rect, x, y) {
			chat_view_scroll(&p.view, wheel_y, app.scale)
		}
		return
	}
	if in_rect(app.watch.video_rect, x, y) && wheel_y != 0 {
		step := VOLUME_STEP if wheel_y > 0 else -VOLUME_STEP
		set_volume(app, app.layout.volume + step, false if step > 0 else app.layout.muted)
	}
}

// Lays out the screen and has mpv draw its frame. Call before renderer_begin: mpv
// changes the OpenGL viewport and framebuffer while it draws.
watch_prepare :: proc(app: ^App, screen: Rect) {
	w := &app.watch
	n := f32(len(w.panes)) if chats_shown(app) else 0
	app.assets.chat_background = CHAT_BACKGROUND
	if chat_overlay_on(app) {
		// The video fills the screen, the chats over it (chat_overlay.odin).
		l := &app.layout
		w.video_rect = screen
		box := chat_overlay_box(app, screen)
		w.overlay_rect, w.overlay_screen = box, screen
		app.assets.chat_background = chat_overlay_background(l.chat_overlay_background)
		box_pane_w := box.w / max(n, 1)
		for p, i in w.panes {
			pane_layout(app, p, {box.x + f32(i) * box_pane_w, box.y, box_pane_w, box.h})
		}
	} else {
		w.overlay_rect, w.overlay_screen = {}, {}
		pane_w := min(f32(i32(CHAT_WIDTH * app.scale)), screen.w * MAX_CHAT_SHARE / max(n, 1))
		chats_w := pane_w * n
		w.video_rect = {0, 0, screen.w - chats_w, screen.h}
		for p, i in w.panes {
			pane_layout(app, p, {w.video_rect.w + f32(i) * pane_w, 0, pane_w, screen.h})
		}
	}

	// A resize draws the frame again at the new size.
	w.main_rect = multi_layout(&app.multi, app.layout.multi_view, w.video_rect)
	video_size := [2]i32{i32(w.main_rect.w), i32(w.main_rect.h)}
	if video_size != app.player.target_size {
		player_resize(&app.player, video_size)
	} else if w.new_video_frame {
		player_render(&app.player)
	}
	w.new_video_frame = false
	multi_prepare(app)
}

draw_watch :: proc(app: ^App) {
	a := &app.assets
	w := &app.watch
	video := w.video_rect
	picture := w.main_rect
	text_size := BROWSE_CARD_TEXT_SIZE * app.scale
	// The video's buttons don't light up under the chats over it, which take the
	// clicks there (watch_click).
	mouse := app.mouse
	if on_chat_overlay(app, mouse.x, mouse.y) {
		app.mouse = {-1, -1}
	}
	switch w.status {
	case .Playing:
		if quality_playing(watch_quality(app), w.qualities).kind == .Audio {
			draw_centered(&a.renderer, .Regular, text_size, picture, fmt.tprintf("Audio only · %s", w.channel), BROWSE_DIM_TEXT)
		} else {
			draw_image(&a.renderer, app.player.texture, picture)
		}
	case .Starting:
		if w.retrying {
			draw_centered(&a.renderer, .Regular, text_size, picture, "The stream has ended. Checking whether it's back...", BROWSE_DIM_TEXT)
			draw_vod_offer(app, picture)
			break
		}
		loading := fmt.tprintf("Loading the %s...", strings.to_lower(VIDEO_KIND_NAMES[w.vod.kind], context.temp_allocator)) if w.playing_vod else fmt.tprintf("Loading %s...", w.channel)
		draw_centered(&a.renderer, .Regular, text_size, picture, loading, BROWSE_DIM_TEXT)
	case .Ended:
		ended := "The stream has ended. Esc to go back."
		switch {
		case w.playing_vod:
			ended = fmt.tprintf("That's the end of the %s. Esc to go back.", strings.to_lower(VIDEO_KIND_NAMES[w.vod.kind], context.temp_allocator))
		case w.retry_at != 0:
			ended = "The stream has ended. Lurker will play it if it comes back."
		}
		draw_centered(&a.renderer, .Regular, text_size, picture, ended, BROWSE_DIM_TEXT)
		draw_vod_offer(app, picture)
	case .Offline:
		draw_centered(&a.renderer, .Regular, text_size, picture, fmt.tprintf("%s is offline. Esc to go back.", w.channel), BROWSE_DIM_TEXT)
		draw_vod_offer(app, picture)
	case .Failed:
		draw_centered(&a.renderer, .Regular, text_size, picture, "Couldn't load the stream. Esc to go back.", BROWSE_DIM_TEXT)
	}
	draw_extras(app)
	r := &a.renderer
	scale := app.scale
	if w.status != .Offline && w.status != .Ended && !w.retrying {
		w.vod_button = {}
		w.videos_button = {}
	}
	draw_stream_info(app)
	draw_stream_stats(app)
	draw_volume(app)
	draw_notice(app)
	draw_resume_notice(app)
	draw_screenshot_notice(app)
	draw_controls(app)
	app.mouse = mouse
	w.hide_button = {}
	w.overlay_button = {}
	w.show_tab = {}
	if !chats_shown(app) {
		// A tab at the right edge, only while the mouse is near it and has moved
		// lately, or is on the tab itself.
		size := SHOW_CHAT_TAB * scale
		tab := Rect{video.w - size.x, (video.h - size.y) / 2, size.x, size.y}
		hovered := hover(app, tab)
		// Unread mentions keep it showing, with their count.
		unread := 0
		for p in w.panes {
			unread += p.unread_mentions
		}
		if unread > 0 || (show_tab_hovered(app, video.w) && (controls_visible(app) || hovered)) {
			w.show_tab = tab
			draw_rect(r, w.show_tab, CHAT_TOGGLE_BACKGROUND)
			draw_centered(r, .Bold, 20 * scale, w.show_tab, "«", BROWSE_TEXT if hovered else BROWSE_DIM_TEXT)
			if unread > 0 {
				draw_mention_badge(app, tab.x + tab.w, tab.y - 4 * scale - line_height(r, .Bold, BROWSE_CARD_TEXT_SIZE * scale) / 2, unread)
			}
		}
		return
	}
	for p, i in w.panes {
		draw_pane(app, p, i == w.focus)
		if i > 0 {
			draw_rect(r, {p.rect.x, p.rect.y, scale, p.rect.h}, CHAT_DIVIDER)
		}
	}
	// "»" at the first header's left end hides the chats.
	h := w.panes[0].header_rect
	w.hide_button = {h.x, h.y, h.h, h.h}
	hovered := hover(app, w.hide_button)
	draw_centered(r, .Bold, 18 * scale, w.hide_button, "»", BROWSE_TEXT if hovered else BROWSE_DIM_TEXT)
	// Beside it, the button putting them over the video or back beside it.
	w.overlay_button = {h.x + h.h, h.y, h.h, h.h}
	draw_overlay_button(app, w.overlay_button)
	draw_mentions(app)
	draw_user_card(app)
	if w.card.open {
		screen := Rect{0, 0, w.video_rect.w, w.video_rect.h}
		for p in w.panes {
			screen.w = max(screen.w, p.rect.x + p.rect.w)
		}
		draw_chat_tooltip(&app.assets, &w.card.hits, w.card.list_rect, screen, app.mouse.x, app.mouse.y, scale)
	} else {
		// Over everything, so it can reach past its own split.
		screen := Rect{0, 0, w.video_rect.w, w.video_rect.h}
		on_link := false
		for p in w.panes {
			screen.w = max(screen.w, p.rect.x + p.rect.w)
			screen.h = max(screen.h, p.rect.y + p.rect.h)
		}
		for p in w.panes {
			if !pane_covered(p, app.mouse.x, app.mouse.y) {
				if app.layout.chat.link_previews && !streamer_active(app) && in_rect(p.messages_rect, app.mouse.x, app.mouse.y) {
					if url, rect, found := chat_view_link_hit_at(&p.view, app.mouse.x, app.mouse.y); found {
						on_link = true
						if preview := link_preview_for(app, url); preview != nil {
							draw_link_preview(app, preview, rect, screen)
						}
					}
				}
				draw_chat_tooltip(&app.assets, &p.view, p.messages_rect, screen, app.mouse.x, app.mouse.y, scale)
				if p.banner_rect.w > 0 && w.banner.hits.visible.w > 0 {
					draw_chat_tooltip(&app.assets, &w.banner.hits, w.banner.hits.visible, screen, app.mouse.x, app.mouse.y, scale)
				}
			}
		}
		if !on_link {
			link_preview_unhover(app)
		}
	}
	screen := Rect{0, 0, w.video_rect.w, w.video_rect.h}
	for p in w.panes {
		screen.w = max(screen.w, p.rect.x + p.rect.w)
		screen.h = max(screen.h, p.rect.y + p.rect.h)
	}
	draw_message_menu(app, screen)
}
