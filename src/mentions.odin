package app

import "core:fmt"
import "core:strings"

// Every mention of the user, and message with a highlight phrase, from all the
// chats open while Lurker runs: copies, labelled with their channel, in a list
// of their own (Ctrl+M, or /mentions).
Mentions :: struct {
	open:       bool,
	view:       Chat_View,
	// From the last draw: the panel, its close button and its list.
	rect:       Rect,
	close_rect: Rect,
	list_rect:  Rect,
}

MENTIONS_HEIGHT :: 520

mentions_destroy :: proc(m: ^Mentions) {
	chat_view_destroy(&m.view)
	m^ = {}
}

mentions_toggle :: proc(app: ^App) {
	app.mentions.open = !app.mentions.open
	app.mentions.view.scroll = 0
}

// Copies the mentions just added to `p`'s chat, those numbered past `last_line`,
// into the list. Ones from before the chat joined aren't new: rejoining would
// copy them again.
mentions_collect :: proc(app: ^App, p: ^Chat_Pane, last_line: i64) {
	v := &p.view
	start := len(v.messages)
	for start > 0 && v.messages[start - 1].line > last_line {
		start -= 1
	}
	for &m in v.messages[start:] {
		if !m.mention || m.historical || m.own || m.kind == .System {
			continue
		}
		copy := clone_chat_message(m)
		// The red background would be on every line here.
		copy.mention = false
		delete(copy.label)
		copy.label = fmt.aprintf("#%s · %s", p.channel, m.label) if m.label != "" else fmt.aprintf("#%s", p.channel)
		mentions_add(app, copy)
	}
}

// Adds a copy, taking ownership, keeping what's being read in place.
@(private = "file")
mentions_add :: proc(app: ^App, m: Chat_Message) {
	list := &app.mentions
	list.view.rules = &app.layout.chat
	append(&list.view.messages, m)
	added := &list.view.messages[len(list.view.messages) - 1]
	added.line = i64(len(list.view.messages))
	added.line_unbotted = added.line
	if list.view.scroll > 0 && list.list_rect.w > 0 {
		list.view.scroll += message_layout(&app.assets, nil, added, app.scale, list.list_rect.w - 2 * CHAT_PADDING * app.scale).height + CHAT_MESSAGE_GAP * app.scale
	}
	trim_messages(&list.view)
}

// The panel, beside the chats and over the video.
draw_mentions :: proc(app: ^App) {
	list := &app.mentions
	w := &app.watch
	if !list.open || len(w.panes) == 0 {
		return
	}
	a := &app.assets
	r := &a.renderer
	scale := app.scale
	pad := 12 * scale
	size := CHAT_FONT_SIZE * scale
	small := BROWSE_CARD_TEXT_SIZE * scale
	width := USER_CARD_WIDTH * scale
	left := w.panes[0].rect
	for p in w.panes {
		left = p.rect if p.rect.x < left.x else left
	}
	height := min(MENTIONS_HEIGHT * scale, left.h - 16 * scale)
	list.rect = {max(8 * scale, left.x - width - 8 * scale), left.y + 8 * scale, width, height}
	x, y := list.rect.x, list.rect.y
	draw_rect(r, list.rect, USER_CARD_BORDER)
	draw_rect(r, {x + scale, y + scale, width - 2 * scale, height - 2 * scale}, USER_CARD_BACKGROUND)

	title_h := line_height(r, .Bold, size)
	title := "Mentions"
	draw_text(r, .Bold, size, x + pad, y + pad, title, CHAT_TEXT)
	count := fmt.tprintf("%d", len(list.view.messages))
	draw_text(r, .Regular, small, x + pad + text_width(r, .Bold, size, title) + pad / 2, y + pad + (title_h - line_height(r, .Regular, small)) / 2, count, BROWSE_DIM_TEXT)
	list.close_rect = {x + width - pad - title_h, y + pad, title_h, title_h}
	hovered := in_rect(list.close_rect, app.mouse.x, app.mouse.y)
	draw_centered(r, .Bold, size, list.close_rect, "×", BROWSE_TEXT if hovered else BROWSE_DIM_TEXT)

	top := y + pad + title_h + pad / 2
	list.list_rect = {x + scale, top, width - 2 * scale, y + height - scale - top}
	list.view.rules = &app.layout.chat
	list.view.visible = list.list_rect
	draw_chat_view(a, &list.view, list.list_rect, scale)
	if len(list.view.messages) == 0 {
		draw_centered(r, .Regular, size, list.list_rect, "No one has mentioned you yet.", CHAT_SYSTEM_TEXT)
	}
}

// A click on the panel: its close button, or a link in it. Returns false if
// it's elsewhere.
mentions_click :: proc(app: ^App, x, y: f32) -> bool {
	list := &app.mentions
	if !list.open || !in_rect(list.rect, x, y) {
		return false
	}
	if in_rect(list.close_rect, x, y) {
		list.open = false
		return true
	}
	if url, found := chat_view_link_at(&list.view, x, y); found {
		open_url(url)
		return true
	}
	chat_view_click(&list.view, x, y)
	return true
}

mentions_scroll :: proc(app: ^App, x, y, wheel_y: f32) -> bool {
	list := &app.mentions
	if !list.open || !in_rect(list.rect, x, y) {
		return false
	}
	chat_view_scroll(&list.view, wheel_y, app.scale)
	return true
}

// A copy of `m` with strings of its own, to be laid out afresh.
clone_chat_message :: proc(m: Chat_Message) -> (c: Chat_Message) {
	c = m
	c.name = strings.clone(m.name)
	c.id = strings.clone(m.id)
	c.login = strings.clone(m.login)
	c.user_id = strings.clone(m.user_id)
	c.clear_target = strings.clone(m.clear_target)
	c.reply = strings.clone(m.reply)
	c.reply_login = strings.clone(m.reply_login)
	c.reply_parent = strings.clone(m.reply_parent)
	c.thread = strings.clone(m.thread)
	c.label = strings.clone(m.label)
	c.reward_id = strings.clone(m.reward_id)
	c.source_room = strings.clone(m.source_room)
	c.badges = make([dynamic]string, 0, len(m.badges))
	for b in m.badges {
		append(&c.badges, strings.clone(b))
	}
	c.fragments = make([dynamic]Fragment, 0, len(m.fragments))
	for f in m.fragments {
		copy := f
		copy.text = strings.clone(f.text)
		copy.url_1x = strings.clone(f.url_1x)
		copy.url_2x = strings.clone(f.url_2x)
		append(&c.fragments, copy)
	}
	c.layout = {}
	c.card_layout = {}
	return
}
