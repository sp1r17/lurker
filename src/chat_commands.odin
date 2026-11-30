package app

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

CHAT_COMMANDS_HELP :: "Commands: /me, /w, /mentions, /color, /marker, /highlight, /unhighlight, /highlights, /ignore, /unignore, /ignores; for moderators /ban, /unban, /timeout, /untimeout, /clear, /vip, /unvip, /shoutout, /announce, /slow, /followers, /subscribers, /emoteonly, /uniquechat (and their \"off\"s); for the streamer /mod, /unmod, /raid, /unraid, /poll, /endpoll; and your own, from Settings"

// Runs a command typed in the chat box, other than /me (which is sent). Returns
// false if `text` isn't one.
pane_command :: proc(app: ^App, p: ^Chat_Pane, text: string) -> bool {
	name, _, arg := strings.partition(text, " ")
	name = strings.to_lower(name, context.temp_allocator)
	arg = strings.trim_space(arg)
	rules := &app.layout.chat
	switch name {
	case "/highlight":
		phrase := normalize_phrase(arg)
		if phrase == "" {
			pane_notice(app, p, "Highlight messages with a word or phrase: /highlight phrase")
			return true
		}
		rule_add(&rules.highlights, phrase)
		layout_save(&app.layout)
		pane_notice(app, p, fmt.tprintf("Messages with \"%s\" are highlighted now.", phrase))
	case "/unhighlight":
		phrase := normalize_phrase(arg)
		if !rule_remove(&rules.highlights, phrase) {
			pane_notice(app, p, fmt.tprintf("\"%s\" isn't highlighted. /highlights lists what is.", phrase))
			return true
		}
		layout_save(&app.layout)
		pane_notice(app, p, fmt.tprintf("\"%s\" isn't highlighted any more.", phrase))
	case "/highlights":
		if len(rules.highlights) == 0 {
			pane_notice(app, p, "Nothing is highlighted but mentions of you. Add a phrase with /highlight phrase")
		} else {
			pane_notice(app, p, fmt.tprintf("Highlighted: %s", strings.join(rules.highlights[:], ", ", context.temp_allocator)))
		}
	case "/ignore":
		login := strings.to_lower(strings.trim_left(arg, "@"), context.temp_allocator)
		if !valid_login(login) {
			pane_notice(app, p, "Hide someone's messages: /ignore name")
			return true
		}
		chat_ignore(app, login)
		pane_notice(app, p, fmt.tprintf("Hiding messages from %s. /unignore %s shows them again.", login, login))
	case "/unignore":
		login := strings.to_lower(strings.trim_left(arg, "@"), context.temp_allocator)
		if !chat_unignore(app, login) {
			pane_notice(app, p, fmt.tprintf("%s isn't ignored. /ignores lists who is.", login))
			return true
		}
		pane_notice(app, p, fmt.tprintf("Showing messages from %s again.", login))
	case "/ignores":
		if len(rules.ignored) == 0 {
			pane_notice(app, p, "No one is ignored. Hide someone's messages with /ignore name")
		} else {
			pane_notice(app, p, fmt.tprintf("Ignored: %s", strings.join(rules.ignored[:], ", ", context.temp_allocator)))
		}
	case "/ban", "/unban", "/untimeout", "/timeout":
		target, _, rest := strings.partition(arg, " ")
		login := strings.to_lower(strings.trim_left(target, "@"), context.temp_allocator)
		if !valid_login(login) {
			pane_notice(app, p, fmt.tprintf("Usage: %s name%s", name, " [10m] [reason]" if name == "/timeout" else " [reason]" if name == "/ban" else ""))
			return true
		}
		rest = strings.trim_space(rest)
		switch name {
		case "/ban":
			mod_request(app, p, .Ban, login = login, reason = rest)
		case "/unban", "/untimeout":
			mod_request(app, p, .Unban, login = login)
		case "/timeout":
			seconds := DEFAULT_TIMEOUT_SECONDS
			first, _, reason := strings.partition(rest, " ")
			if n, is_duration := parse_timeout(first); is_duration {
				seconds = n
				rest = strings.trim_space(reason)
			}
			mod_request(app, p, .Timeout, login = login, seconds = seconds, reason = rest)
		}
	case "/clear":
		mod_request(app, p, .Clear)
	case "/vip", "/unvip", "/mod", "/unmod", "/raid", "/shoutout", "/so":
		login := strings.to_lower(strings.trim_left(arg, "@"), context.temp_allocator)
		if !valid_login(login) {
			pane_notice(app, p, fmt.tprintf("Usage: %s name", name))
			return true
		}
		action := Mod_Action.Shoutout
		switch name {
		case "/vip":
			action = .Vip
		case "/unvip":
			action = .Unvip
		case "/mod":
			action = .Mod
		case "/unmod":
			action = .Unmod
		case "/raid":
			action = .Raid
		}
		mod_request(app, p, action, login = login)
	case "/unraid":
		mod_request(app, p, .Unraid)
	case "/announce", "/announceblue", "/announcegreen", "/announceorange", "/announcepurple":
		if arg == "" {
			pane_notice(app, p, fmt.tprintf("Usage: %s message", name))
			return true
		}
		// The colour goes where a ban's reason would.
		color := strings.trim_prefix(name, "/announce")
		mod_request(app, p, .Announce, reason = color, details = {text = arg})
	case "/poll":
		poll, ok := parse_poll(arg)
		if !ok {
			pane_notice(app, p, "Usage: /poll [2m] question | choice | choice... (2 to 5 choices, 15s to 30m)")
			return true
		}
		mod_request(app, p, .Poll, seconds = poll.seconds, details = {text = poll.title, choices = poll.choices})
	case "/endpoll":
		mod_request(app, p, .End_Poll)
	case "/marker":
		mod_request(app, p, .Marker, details = {text = arg if len(arg) <= 140 else arg[:140]})
	case "/color", "/colour":
		color, ok := chat_color(arg)
		if !ok {
			pane_notice(app, p, fmt.tprintf("Usage: /color name, or #rrggbb with Prime or Turbo. Names: %s", strings.join(CHAT_COLOR_NAMES[:], ", ", context.temp_allocator)))
			return true
		}
		mod_request(app, p, .Color, details = {text = color})
	case "/slow", "/slowoff", "/followers", "/followersoff", "/subscribers", "/subscribersoff", "/emoteonly", "/emoteonlyoff", "/uniquechat", "/uniquechatoff":
		settings, ok := chat_settings_change(name, arg)
		if !ok {
			pane_notice(app, p, "Usage: /slow [3 to 120 seconds], /followers [10m, up to 3 months]" if strings.has_prefix(name, "/slow") || strings.has_prefix(name, "/followers") else fmt.tprintf("Usage: %s", name))
			return true
		}
		mod_request(app, p, .Chat_Settings, details = {settings = settings})
	case "/mentions":
		mentions_toggle(app)
	case "/w", "/whisper":
		target, _, message := strings.partition(arg, " ")
		login := strings.to_lower(strings.trim_left(target, "@"), context.temp_allocator)
		message = strings.trim_space(message)
		if !valid_login(login) || message == "" {
			pane_notice(app, p, "Whisper someone: /w name message")
			return true
		}
		whisper_send(app, p, login, message)
	case:
		return false
	}
	return true
}

// Hides `login`'s messages in every chat, from now on and those showing.
chat_ignore :: proc(app: ^App, login: string) {
	rule_add(&app.layout.chat.ignored, login)
	layout_save(&app.layout)
	for p in app.watch.panes {
		chat_view_remove_user(&p.view, login)
	}
}

// Shows `login`'s new messages again. False if they weren't ignored.
chat_unignore :: proc(app: ^App, login: string) -> bool {
	if !rule_remove(&app.layout.chat.ignored, login) {
		return false
	}
	layout_save(&app.layout)
	return true
}

// Hides messages with `phrase` in every chat, from now on and those showing, or
// puts other words in its place in new ones (chat_ignores.odin). `phrase` is
// normalized (normalize_ignore).
chat_ignore_phrase :: proc(app: ^App, phrase: string) {
	rule_add(&app.layout.chat.ignored_phrases, phrase)
	layout_save(&app.layout)
	for p in app.watch.panes {
		chat_view_remove_phrases(&p.view)
	}
}

chat_ignored :: proc(app: ^App, login: string) -> bool {
	return slice.contains(app.layout.chat.ignored[:], login)
}

// Adds a copy of `s` to `list`, unless it's empty or there already.
rule_add :: proc(list: ^[dynamic]string, s: string) {
	if s != "" && !slice.contains(list[:], s) {
		append(list, strings.clone(s))
	}
}

// Removes `s` from `list`. False if it wasn't there.
rule_remove :: proc(list: ^[dynamic]string, s: string) -> bool {
	i, found := slice.linear_search(list[:], s)
	if !found {
		return false
	}
	delete(list[i])
	ordered_remove(list, i)
	return true
}

// A poll typed after /poll: "[duration] question | choice | choice...".
Typed_Poll :: struct {
	title:   string,
	choices: []string,
	seconds: int,
}

// Twitch's limits on polls.
POLL_MIN_SECONDS :: 15
POLL_MAX_SECONDS :: 1800
POLL_DEFAULT_SECONDS :: 120
POLL_TITLE_MAX :: 60
POLL_CHOICE_MAX :: 25

// Parses "/poll"'s argument. A length only counts with its unit ("2m"), so a
// question can start with a number. Allocated with the temp allocator.
parse_poll :: proc(arg: string) -> (poll: Typed_Poll, ok: bool) {
	rest := strings.trim_space(arg)
	poll.seconds = POLL_DEFAULT_SECONDS
	first, _, after := strings.partition(rest, " ")
	if first != "" && first[len(first) - 1] >= 'a' && first[len(first) - 1] <= 'z' {
		if n, is_duration := parse_timeout(first); is_duration {
			poll.seconds, rest = n, strings.trim_space(after)
		}
	}
	if poll.seconds < POLL_MIN_SECONDS || poll.seconds > POLL_MAX_SECONDS {
		return {}, false
	}
	parts := strings.split(rest, "|", context.temp_allocator)
	if len(parts) < 3 || len(parts) > 6 {
		return {}, false
	}
	for &part in parts {
		part = strings.trim_space(part)
		if part == "" {
			return {}, false
		}
	}
	poll.title = parts[0]
	poll.choices = parts[1:]
	if len(poll.title) > POLL_TITLE_MAX {
		return {}, false
	}
	for c in poll.choices {
		if len(c) > POLL_CHOICE_MAX {
			return {}, false
		}
	}
	return poll, true
}

// The colours anyone's name can be; others need Prime or Turbo, as "#rrggbb".
@(rodata)
CHAT_COLOR_NAMES := [?]string {
	"blue", "blue_violet", "cadet_blue", "chocolate", "coral", "dodger_blue", "firebrick", "golden_rod",
	"green", "hot_pink", "orange_red", "red", "sea_green", "spring_green", "yellow_green",
}

// The colour to ask Twitch for: one of CHAT_COLOR_NAMES however it's written
// ("BlueViolet", "blue violet"), or "#rrggbb". Allocated with the temp allocator.
chat_color :: proc(typed: string) -> (color: string, ok: bool) {
	s := strings.to_lower(strings.trim_space(typed), context.temp_allocator)
	if len(s) == 7 && s[0] == '#' {
		for c in s[1:] {
			if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
				return "", false
			}
		}
		return s, true
	}
	squashed, _ := strings.remove_all(s, " ", context.temp_allocator)
	squashed, _ = strings.remove_all(squashed, "_", context.temp_allocator)
	for name in CHAT_COLOR_NAMES {
		plain, _ := strings.remove_all(name, "_", context.temp_allocator)
		if squashed == plain {
			return name, true
		}
	}
	return "", false
}

// Twitch's limits on slow and followers-only mode.
SLOW_MIN_SECONDS :: 3
SLOW_MAX_SECONDS :: 120
SLOW_DEFAULT_SECONDS :: 30
FOLLOWERS_MAX_MINUTES :: 129_600

// The chat settings a mode command changes, as JSON for Twitch: "/slow 10",
// "/followers 10m" (a bare number is minutes there), "/emoteonlyoff".
// Allocated with the temp allocator.
chat_settings_change :: proc(name, arg: string) -> (settings: string, ok: bool) {
	switch name {
	case "/slow":
		seconds := SLOW_DEFAULT_SECONDS
		if arg != "" {
			seconds = parse_timeout(arg) or_return
		}
		if seconds < SLOW_MIN_SECONDS || seconds > SLOW_MAX_SECONDS {
			return "", false
		}
		return fmt.tprintf(`{{"slow_mode":true,"slow_mode_wait_time":%d}}`, seconds), true
	case "/followers":
		minutes := 0
		if arg != "" {
			all_digits := true
			for c in arg {
				all_digits &&= c >= '0' && c <= '9'
			}
			if all_digits {
				minutes = strconv.parse_int(arg, 10) or_return
			} else {
				minutes = (parse_timeout(arg) or_return) / 60
			}
		}
		if minutes < 0 || minutes > FOLLOWERS_MAX_MINUTES {
			return "", false
		}
		return fmt.tprintf(`{{"follower_mode":true,"follower_mode_duration":%d}}`, minutes), true
	}
	if arg != "" {
		return "", false
	}
	switch name {
	case "/slowoff":
		return `{"slow_mode":false}`, true
	case "/followersoff":
		return `{"follower_mode":false}`, true
	case "/subscribers":
		return `{"subscriber_mode":true}`, true
	case "/subscribersoff":
		return `{"subscriber_mode":false}`, true
	case "/emoteonly":
		return `{"emote_mode":true}`, true
	case "/emoteonlyoff":
		return `{"emote_mode":false}`, true
	case "/uniquechat":
		return `{"unique_chat_mode":true}`, true
	case "/uniquechatoff":
		return `{"unique_chat_mode":false}`, true
	}
	return "", false
}
