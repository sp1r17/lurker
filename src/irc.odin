package app

import "core:fmt"
import "core:hash"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

// One IRC line, with Twitch's IRCv3 tags. All strings point into the line.
Irc_Message :: struct {
	tags:    string,
	prefix:  string,
	command: string,
	params:  []string,
}

// Splits an IRC line into tags, prefix, command and params. The trailing param (after
// " :") is the last one. Params are allocated with the temp allocator.
parse_irc :: proc(line: string) -> (msg: Irc_Message, ok: bool) {
	rest := strings.trim_right(line, "\r\n")
	if strings.has_prefix(rest, "@") {
		end := strings.index_byte(rest, ' ')
		if end < 0 {
			return {}, false
		}
		msg.tags = rest[1:end]
		rest = strings.trim_left(rest[end:], " ")
	}
	if strings.has_prefix(rest, ":") {
		end := strings.index_byte(rest, ' ')
		if end < 0 {
			return {}, false
		}
		msg.prefix = rest[1:end]
		rest = strings.trim_left(rest[end:], " ")
	}

	params := make([dynamic]string, context.temp_allocator)
	for rest != "" {
		if strings.has_prefix(rest, ":") {
			append(&params, rest[1:])
			break
		}
		end := strings.index_byte(rest, ' ')
		if end < 0 {
			append(&params, rest)
			break
		}
		append(&params, rest[:end])
		rest = strings.trim_left(rest[end:], " ")
	}
	if len(params) == 0 {
		return {}, false
	}
	msg.command = params[0]
	msg.params = params[1:]
	return msg, true
}

// The last param, which is the message text for PRIVMSG, NOTICE and USERNOTICE.
irc_trailing :: proc(msg: Irc_Message) -> string {
	return msg.params[len(msg.params) - 1] if len(msg.params) > 0 else ""
}

// Looks up a tag's value, unescaped (IRCv3 escapes ; space \ CR LF). The value is
// allocated with the temp allocator.
irc_tag :: proc(msg: Irc_Message, key: string) -> (value: string, found: bool) {
	tags := msg.tags
	for tag in strings.split_iterator(&tags, ";") {
		k, _, v := strings.partition(tag, "=")
		if k == key {
			return unescape_tag(v), true
		}
	}
	return "", false
}

// A tag value as IRC writes it: the inverse of unescape_tag. Allocated with the
// temp allocator.
escape_tag :: proc(value: string) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< len(value) {
		switch value[i] {
		case ';':
			strings.write_string(&sb, "\\:")
		case ' ':
			strings.write_string(&sb, "\\s")
		case '\\':
			strings.write_string(&sb, "\\\\")
		case '\r':
			strings.write_string(&sb, "\\r")
		case '\n':
			strings.write_string(&sb, "\\n")
		case:
			strings.write_byte(&sb, value[i])
		}
	}
	return strings.to_string(sb)
}

@(private = "file")
unescape_tag :: proc(value: string) -> string {
	if strings.index_byte(value, '\\') < 0 {
		return value
	}
	sb := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(value); i += 1 {
		if value[i] != '\\' || i + 1 == len(value) {
			strings.write_byte(&sb, value[i])
			continue
		}
		i += 1
		switch value[i] {
		case ':':
			strings.write_byte(&sb, ';')
		case 's':
			strings.write_byte(&sb, ' ')
		case 'r':
			strings.write_byte(&sb, '\r')
		case 'n':
			strings.write_byte(&sb, '\n')
		case:
			strings.write_byte(&sb, value[i])
		}
	}
	return strings.to_string(sb)
}

// The nick in a "nick!user@host" prefix.
irc_nick :: proc(msg: Irc_Message) -> string {
	nick, _, _ := strings.partition(msg.prefix, "!")
	return nick
}

Color :: [4]u8

Chat_Message_Kind :: enum {
	Chat,
	// /me messages, drawn in the sender's colour.
	Action,
	// Notices from Twitch (subs, raids, errors) and from the app (connection state).
	System,
}

// Messages Twitch marks out, drawn on a background of their own with a line saying
// why above them.
Message_Accent :: enum {
	None,
	// Someone's first message in the channel.
	First,
	// Sent with bits.
	Cheer,
	// A paid, pinned message (Hype Chat).
	Paid,
	// Sent with the "Highlight my message" channel points reward.
	Highlighted,
	// Sent with a channel's own channel points reward (Chat_Message.reward_id).
	Reward,
	// A moderator's announcement, in the colour they chose (Twitch's "primary"
	// is the channel's colour, which isn't known here: purple, Twitch's own).
	Announcement_Blue,
	Announcement_Green,
	Announcement_Orange,
	Announcement_Purple,
}

Fragment_Kind :: enum {
	Text,
	Emote,
}

// A run of text, or one emote. Strings are owned by the message.
Fragment :: struct {
	kind:       Fragment_Kind,
	// The text, or the emote's name (shown if its image fails to load).
	text:       string,
	url_1x:     string,
	url_2x:     string,
	zero_width: bool,
	// For an emote, where it's from: Twitch, or `source` if third_party.
	third_party: bool,
	source:     Emote_Source,
	// An emoji image, sized like text rather than like an emote.
	emoji:      bool,
	// No whitespace between this and the fragment before ("hi😀").
	attached:   bool,
	// A GIF from GIPHY (Twitch's "gifs" tag): url_1x is its address, `text` its
	// title in brackets, as Twitch writes it in the message.
	gif:        bool,
}

// What a moderation message does to earlier messages.
Clear_Kind :: enum {
	None,
	// One message, by ID (CLEARMSG).
	Message,
	// Everything a user said (CLEARCHAT with a user: a timeout or ban).
	User,
	// The whole chat (CLEARCHAT without a user).
	All,
	// The user's own latest message: AutoMod is holding it for moderators
	// (NOTICE msg_rejected), or blocked it outright (msg_rejected_mandatory).
	Held,
	Blocked,
}

// A message AutoMod held back: the user's own, or, for moderators, someone
// else's waiting for them to allow or deny it (automod.odin).
Held_State :: enum {
	None,
	Held,
	Allowed,
	Denied,
	Expired,
	Blocked,
}

// A message for the chat view. Strings are owned; free with destroy_chat_message.
Chat_Message :: struct {
	kind:      Chat_Message_Kind,
	name:      string,
	color:     Color,
	// Twitch's message ID, and the sender's login and user ID; empty for system
	// messages and our own.
	id:        string,
	login:     string,
	user_id:   string,
	// Removed by a moderator: drawn faded.
	deleted:   bool,
	// Held back by AutoMod, and what became of it.
	held:      Held_State,
	// Mentions the signed-in user.
	mention:   bool,
	// Sent by the person using Lurker (chat_view_add).
	own:       bool,
	// In a Shared Chat session, the channel it was sent in, by ID, when that's
	// another than this chat's (shared_chat.odin); "" otherwise. Owned.
	source_room: string,
	// Said before the chat joined (chat_history.odin): drawn dimmed.
	historical: bool,
	// Why it's marked out ("First message"), shown above it, or "".
	accent:    Message_Accent,
	label:     string,
	// The channel points reward it was sent with (Twitch's ID), or "". Owned.
	reward_id: string,
	// For moderation messages: what to clear when this arrives, and whose
	// (a message ID or a login).
	clear:     Clear_Kind,
	clear_target: string,
	// "set/version" badge keys, e.g. "subscriber/12".
	badges:    [dynamic]string,
	// For a reply: "Replying to @name: their message", shown above it, and whose
	// message it is.
	reply:       string,
	reply_login: string,
	// For a reply: the message it replies to, and the one that started its thread
	// (Twitch's IDs). Empty otherwise.
	reply_parent: string,
	thread:       string,
	fragments: [dynamic]Fragment,
	// When it was sent, in Unix milliseconds: Twitch's time, or when it arrived.
	sent_ms:   i64,
	// Its place in the chat view, counting every message and leaving out bots'
	// (hidden_as_bot), for the alternating backgrounds: each message keeps its
	// shade as others arrive.
	line:          i64,
	line_unbotted: i64,
	// Cached by the chat view, and by the user card, which is narrower.
	layout:      Message_Layout,
	card_layout: Message_Layout,
}

destroy_chat_message :: proc(m: Chat_Message) {
	delete(m.name)
	delete(m.id)
	delete(m.login)
	delete(m.user_id)
	delete(m.clear_target)
	delete(m.reply)
	delete(m.reply_login)
	delete(m.reply_parent)
	delete(m.thread)
	delete(m.label)
	delete(m.reward_id)
	delete(m.source_room)
	for b in m.badges {
		delete(b)
	}
	delete(m.badges)
	destroy_fragments(m.fragments[:])
	delete(m.fragments)
	delete(m.layout.items)
	delete(m.card_layout.items)
	delete(m.layout.stamp)
	delete(m.card_layout.stamp)
	delete(m.layout.source)
	delete(m.card_layout.source)
}

destroy_fragments :: proc(fragments: []Fragment) {
	for f in fragments {
		delete(f.text)
		delete(f.url_1x)
		delete(f.url_2x)
	}
}

system_message :: proc(text: string) -> Chat_Message {
	m := Chat_Message {
		kind = .System,
	}
	append(&m.fragments, Fragment{kind = .Text, text = strings.clone(text)})
	return m
}

// Builds a chat message from a PRIVMSG, or the user's part of a USERNOTICE.
privmsg_to_chat :: proc(msg: Irc_Message) -> Chat_Message {
	// USERNOTICEs come from tmi.twitch.tv, so the sender is only in the login tag.
	login, has_login := irc_tag(msg, "login")
	if !has_login {
		login = irc_nick(msg)
	}
	name, has_name := irc_tag(msg, "display-name")
	// Some display names are in scripts that don't match the login (e.g. Korean);
	// Chatterino shows both then. Plain differences in case show just the display name.
	if !has_name || name == "" {
		name = login
	} else if strings.to_lower(name, context.temp_allocator) != login {
		name = strings.concatenate({name, " (", login, ")"}, context.temp_allocator)
	}

	text := irc_trailing(msg)
	kind := Chat_Message_Kind.Chat
	if strings.has_prefix(text, "\x01ACTION ") {
		kind = .Action
		text = strings.trim_suffix(text[len("\x01ACTION "):], "\x01")
	}

	tag_color, _ := irc_tag(msg, "color")
	color, color_ok := parse_hex_color(tag_color)
	if !color_ok {
		color = default_name_color(login)
	}

	id, _ := irc_tag(msg, "id")
	user_id, _ := irc_tag(msg, "user-id")
	sent_tag, _ := irc_tag(msg, "tmi-sent-ts")
	sent_ms, has_sent := strconv.parse_i64(sent_tag, 10)
	if !has_sent {
		sent_ms = time.to_unix_nanoseconds(time.now()) / 1e6
	}
	m := Chat_Message {
		kind    = kind,
		sent_ms = sent_ms,
		name    = strings.clone(name),
		color   = readable_on_dark(color),
		id      = strings.clone(id),
		login   = strings.clone(login),
		user_id = strings.clone(user_id),
		source_room = strings.clone(shared_source_room(msg)),
	}
	badges, _ := irc_tag(msg, "badges")
	for badge in strings.split_iterator(&badges, ",") {
		if badge != "" {
			append(&m.badges, strings.clone(badge))
		}
	}
	emotes_tag, _ := irc_tag(msg, "emotes")
	gifs_tag, _ := irc_tag(msg, "gifs")
	twitch_emote_fragments(text, emotes_tag, &m.fragments, gifs_tag)
	if parent, is_reply := irc_tag(msg, "reply-parent-display-name"); is_reply {
		parent_login, _ := irc_tag(msg, "reply-parent-user-login")
		body, _ := irc_tag(msg, "reply-parent-msg-body")
		if parent == "" {
			parent = parent_login
		}
		m.reply = fmt.aprintf("Replying to @%s: %s", parent, body)
		m.reply_login = strings.clone(parent_login)
		parent_id, _ := irc_tag(msg, "reply-parent-msg-id")
		thread, has_thread := irc_tag(msg, "reply-thread-parent-msg-id")
		m.reply_parent = strings.clone(parent_id)
		m.thread = strings.clone(thread if has_thread else parent_id)
		strip_reply_mention(&m, parent, parent_login)
	}
	if amount, paid := irc_tag(msg, "pinned-chat-paid-amount"); paid {
		currency, _ := irc_tag(msg, "pinned-chat-paid-currency")
		exponent, _ := irc_tag(msg, "pinned-chat-paid-exponent")
		m.accent = .Paid
		m.label = fmt.aprintf("Hype Chat · %s %s", format_amount(amount, exponent), currency)
	} else if bits, cheer := irc_tag(msg, "bits"); cheer {
		m.accent = .Cheer
		m.label = fmt.aprintf("Cheered %s bits", bits)
	} else if msg_id, _ := irc_tag(msg, "msg-id"); msg_id == "highlighted-message" {
		m.accent = .Highlighted
		m.label = strings.clone("Highlighted message")
	} else if reward, _ := irc_tag(msg, "custom-reward-id"); reward != "" {
		// Named once the channel's rewards are known (rewards.odin).
		m.accent = .Reward
		m.reward_id = strings.clone(reward)
		m.label = reward_label(nil, reward)
	} else if first, _ := irc_tag(msg, "first-msg"); first == "1" {
		m.accent = .First
		m.label = strings.clone("First message")
	}
	return m
}

// "5.00" from an amount in the currency's smallest unit ("500") and how many
// decimal places it has ("2"). Allocated with the temp allocator.
format_amount :: proc(amount, exponent: string) -> string {
	n, n_ok := strconv.parse_int(amount, 10)
	places, places_ok := strconv.parse_int(exponent, 10)
	if !n_ok || !places_ok || places <= 0 || places > 6 {
		return amount
	}
	unit := 1
	for _ in 0 ..< places {
		unit *= 10
	}
	cents := fmt.tprintf("%d", n % unit)
	for len(cents) < places {
		cents = strings.concatenate({"0", cents}, context.temp_allocator)
	}
	return fmt.tprintf("%d.%s", n / unit, cents)
}

// Twitch starts a reply's text with "@name " for clients that don't show
// replies; the reply line above it says that already.
@(private = "file")
strip_reply_mention :: proc(m: ^Chat_Message, names: ..string) {
	if len(m.fragments) == 0 || m.fragments[0].kind != .Text {
		return
	}
	f := &m.fragments[0]
	for name in names {
		mention := strings.concatenate({"@", name, " "}, context.temp_allocator)
		if name == "" || len(f.text) < len(mention) || !strings.equal_fold(f.text[:len(mention)], mention) {
			continue
		}
		rest := strings.clone(f.text[len(mention):])
		delete(f.text)
		f.text = rest
		if rest == "" {
			ordered_remove(&m.fragments, 0)
			delete(rest)
		}
		return
	}
}

// A CLEARCHAT or CLEARMSG as a message: the moderation to apply, and for timeouts
// and bans, a line saying so.
moderation_message :: proc(msg: Irc_Message) -> (m: Chat_Message, ok: bool) {
	switch msg.command {
	case "CLEARMSG":
		target, has_target := irc_tag(msg, "target-msg-id")
		if !has_target {
			return {}, false
		}
		return {kind = .System, clear = .Message, clear_target = strings.clone(target)}, true
	case "CLEARCHAT":
		if len(msg.params) < 2 {
			m = system_message("Chat was cleared by a moderator.")
			m.clear = .All
			return m, true
		}
		login := irc_trailing(msg)
		if seconds, has_duration := irc_tag(msg, "ban-duration"); has_duration {
			n, _ := strconv.parse_int(seconds, 10)
			m = system_message(fmt.tprintf("%s has been timed out for %s.", login, format_duration(n)))
		} else {
			m = system_message(fmt.tprintf("%s has been permanently banned.", login))
		}
		m.clear = .User
		m.clear_target = strings.clone(login)
		return m, true
	}
	return {}, false
}

// "45s", "10m", "1h 30m", "7d": how Chatterino words timeouts.
format_duration :: proc(seconds: int) -> string {
	switch {
	case seconds < 60:
		return fmt.tprintf("%ds", seconds)
	case seconds < 3600:
		return fmt.tprintf("%dm", seconds / 60)
	case seconds < 86400:
		if seconds % 3600 / 60 == 0 {
			return fmt.tprintf("%dh", seconds / 3600)
		}
		return fmt.tprintf("%dh %dm", seconds / 3600, seconds % 3600 / 60)
	case:
		return fmt.tprintf("%dd", seconds / 86400)
	}
}

// Whether the message's text mentions `login`, as a word ("@login", "login,").
mentions :: proc(m: ^Chat_Message, login: string) -> bool {
	if login == "" || m.kind == .System || m.login == login {
		return false
	}
	// A reply to us: its "@name" is gone (strip_reply_mention).
	if m.reply_login != "" && strings.equal_fold(m.reply_login, login) {
		return true
	}
	for f in m.fragments {
		if f.kind != .Text {
			continue
		}
		rest := f.text
		for word in strings.fields_iterator(&rest) {
			w := strings.trim_left(word, "@")
			w = strings.trim_right(w, ",.!?:;")
			if strings.equal_fold(w, login) {
				return true
			}
		}
	}
	return false
}

TWITCH_EMOTE_URL :: "https://static-cdn.jtvnw.net/emoticons/v2/%s/default/dark/%s"

// Splits `text` into text and emote fragments using the emotes tag, which looks like
// "25:0-4,12-16/1902:6-10": emote IDs with the inclusive character (not byte) ranges
// where they appear. Ranges that don't fit the text are ignored.
twitch_emote_fragments :: proc(text, emotes_tag: string, out: ^[dynamic]Fragment, gifs_tag := "") {
	Placement :: struct {
		id:         string,
		start, end: int, // character indices, end exclusive
		// A GIF's address, or "" for an emote.
		gif_url:    string,
	}
	placements := make([dynamic]Placement, context.temp_allocator)
	// GIFs: "start-end|giphy id|url", comma-separated (one per message so far).
	gifs := gifs_tag
	for entry in strings.split_iterator(&gifs, ",") {
		parts := strings.split(entry, "|", context.temp_allocator)
		if len(parts) != 3 || !giphy_url_allowed(parts[2]) {
			continue
		}
		a, _, b := strings.partition(parts[0], "-")
		start, ok_a := strconv.parse_int(a, 10)
		end, ok_b := strconv.parse_int(b, 10)
		if ok_a && ok_b && start <= end {
			append(&placements, Placement{parts[1], start, end + 1, parts[2]})
		}
	}
	rest := emotes_tag
	for entry in strings.split_iterator(&rest, "/") {
		id, _, ranges := strings.partition(entry, ":")
		for r in strings.split_iterator(&ranges, ",") {
			a, _, b := strings.partition(r, "-")
			start, ok_a := strconv.parse_int(a, 10)
			end, ok_b := strconv.parse_int(b, 10)
			if ok_a && ok_b && start <= end {
				append(&placements, Placement{id, start, end + 1, ""})
			}
		}
	}
	slice.sort_by(placements[:], proc(x, y: Placement) -> bool {return x.start < y.start})

	// Character index -> byte offset, with one extra entry for the end.
	offsets := make([dynamic]int, context.temp_allocator)
	for i in 0 ..< len(text) {
		if !utf8.rune_start(text[i]) {
			continue
		}
		append(&offsets, i)
	}
	append(&offsets, len(text))
	char_count := len(offsets) - 1

	byte_pos := 0
	char_pos := 0
	for p in placements {
		if p.start < char_pos || p.end > char_count {
			continue
		}
		if p.start > char_pos {
			append(out, Fragment{kind = .Text, text = strings.clone(text[byte_pos:offsets[p.start]])})
		}
		name := text[offsets[p.start]:offsets[p.end]]
		if p.gif_url != "" {
			// Twitch asks that the address be used just as it's given.
			append(out, Fragment{kind = .Emote, text = strings.clone(name), url_1x = strings.clone(p.gif_url), gif = true})
		} else {
			append(
				out,
				Fragment {
					kind = .Emote,
					text = strings.clone(name),
					url_1x = fmt.aprintf(TWITCH_EMOTE_URL, p.id, "1.0"),
					url_2x = fmt.aprintf(TWITCH_EMOTE_URL, p.id, "2.0"),
				},
			)
		}
		byte_pos = offsets[p.end]
		char_pos = p.end
	}
	if byte_pos < len(text) {
		append(out, Fragment{kind = .Text, text = strings.clone(text[byte_pos:])})
	}
}

// Whether a GIF's address is GIPHY's, over https: the only GIFs Twitch sends,
// and so the only ones shown.
giphy_url_allowed :: proc(url: string) -> bool {
	if !strings.has_prefix(url, "https://") {
		return false
	}
	rest := url[len("https://"):]
	host := rest
	if end := strings.index_any(rest, "/?#"); end >= 0 {
		host = rest[:end]
	}
	if strings.contains_any(host, "@:") {
		return false
	}
	host = strings.to_lower(host, context.temp_allocator)
	return host == "giphy.com" || strings.has_suffix(host, ".giphy.com")
}

// Replaces words in the message's text fragments that name a third-party emote,
// the channel's (`channel`, may be nil) or global. For the user's own messages,
// which come without Twitch's emote positions, `own` (may be nil) are the
// user's Twitch emotes, tried first: those they can use in `own_channel`, as
// others see only those as emotes.
apply_third_party_emotes :: proc(m: ^Chat_Message, channel, global: ^Emotes, own: ^User_Emotes = nil, own_channel := "") {
	if m.kind == .System {
		return
	}
	old := m.fragments
	m.fragments = make([dynamic]Fragment)
	pending := strings.builder_make(context.temp_allocator)
	// Whether the next fragment joins the one before: an emoji's neighbour keeps that
	// when this runs again, after more emotes have loaded (chat_view_refresh_emotes).
	glue := false
	flush :: proc(pending: ^strings.Builder, out: ^[dynamic]Fragment, glue: ^bool) {
		if strings.builder_len(pending^) > 0 {
			append(out, Fragment{kind = .Text, text = strings.clone(strings.to_string(pending^)), attached = glue^})
			strings.builder_reset(pending)
			glue^ = false
		}
	}
	for f in old {
		if f.kind != .Text {
			append(&m.fragments, f)
			continue
		}
		glue = f.attached && len(f.text) > 0 && f.text[0] != ' '
		rest := f.text
		for word in strings.fields_iterator(&rest) {
			e: User_Emote
			is_own := false
			if own != nil {
				e, is_own = own[word]
				is_own = is_own && user_emote_usable(e, own_channel)
			}
			if is_own {
				flush(&pending, &m.fragments, &glue)
				append(
					&m.fragments,
					Fragment{kind = .Emote, text = strings.clone(word), url_1x = strings.clone(e.emote.url_1x), url_2x = strings.clone(e.emote.url_2x)},
				)
				glue = false
			} else if emote, source, found := emote_lookup(channel, global, word); found {
				flush(&pending, &m.fragments, &glue)
				append(
					&m.fragments,
					Fragment {
						kind = .Emote,
						text = strings.clone(word),
						url_1x = strings.clone(emote.url_1x),
						url_2x = strings.clone(emote.url_2x),
						zero_width = emote.zero_width,
						third_party = true,
						source = source,
						attached = glue,
					},
				)
				glue = false
			} else {
				if strings.builder_len(pending) > 0 {
					strings.write_byte(&pending, ' ')
				}
				strings.write_string(&pending, word)
			}
		}
		flush(&pending, &m.fragments, &glue)
		delete(f.text)
	}
	delete(old)
}

parse_hex_color :: proc(s: string) -> (color: Color, ok: bool) {
	if len(s) != 7 || s[0] != '#' {
		return {}, false
	}
	rgb := strconv.parse_u64_of_base(s[1:], 16) or_return
	return {u8(rgb >> 16), u8(rgb >> 8), u8(rgb), 255}, true
}

// Twitch's palette for users who never picked a colour. Twitch picks one per user on
// its side; a hash of the login keeps each user's colour stable here.
@(rodata)
DEFAULT_NAME_COLORS := [?]Color {
	{0xFF, 0x00, 0x00, 255}, // Red
	{0x00, 0x00, 0xFF, 255}, // Blue
	{0x00, 0x80, 0x00, 255}, // Green
	{0xB2, 0x22, 0x22, 255}, // FireBrick
	{0xFF, 0x7F, 0x50, 255}, // Coral
	{0x9A, 0xCD, 0x32, 255}, // YellowGreen
	{0xFF, 0x45, 0x00, 255}, // OrangeRed
	{0x2E, 0x8B, 0x57, 255}, // SeaGreen
	{0xDA, 0xA5, 0x20, 255}, // GoldenRod
	{0xD2, 0x69, 0x1E, 255}, // Chocolate
	{0x5F, 0x9E, 0xA0, 255}, // CadetBlue
	{0x1E, 0x90, 0xFF, 255}, // DodgerBlue
	{0xFF, 0x69, 0xB4, 255}, // HotPink
	{0x8A, 0x2B, 0xE2, 255}, // BlueViolet
	{0x00, 0xFF, 0x7F, 255}, // SpringGreen
}

default_name_color :: proc(login: string) -> Color {
	return DEFAULT_NAME_COLORS[hash.fnv32a(transmute([]byte)login) % len(DEFAULT_NAME_COLORS)]
}

// Lightens colours too dark to read on the chat's dark background, as Chatterino
// does, by mixing them with white until they reach a minimum brightness.
MIN_NAME_LUMA :: 120

readable_on_dark :: proc(color: Color) -> Color {
	luma := 0.299 * f32(color.r) + 0.587 * f32(color.g) + 0.114 * f32(color.b)
	if luma >= MIN_NAME_LUMA {
		return color
	}
	t := (MIN_NAME_LUMA - luma) / (255 - luma)
	mix :: proc(c: u8, t: f32) -> u8 {
		return u8(f32(c) + (255 - f32(c)) * t + 0.5)
	}
	return {mix(color.r, t), mix(color.g, t), mix(color.b, t), color.a}
}
