package app

import "core:strconv"
import "core:strings"

// The user's own chat commands, set in Settings as "/name -> text": typing
// "/name" sends the text instead, with what's typed after the name put in it.
// {1} is the first word, {2+} the second on; {channel} the chat's channel and
// {me} the user's login. The text may itself be a command ("/timeout {1} 1m").

// Every command Lurker itself has (chat_commands.odin): a custom command can't
// take one's name, so these always do what they say.
@(rodata)
CHAT_COMMAND_NAMES := [?]string {
	"/me", "/w", "/whisper", "/mentions", "/color", "/colour", "/marker", "/highlight", "/unhighlight", "/highlights",
	"/ignore", "/unignore", "/ignores", "/ban", "/unban", "/timeout", "/untimeout", "/clear", "/vip", "/unvip", "/mod",
	"/unmod", "/raid", "/unraid", "/shoutout", "/so", "/announce", "/announceblue", "/announcegreen", "/announceorange",
	"/announcepurple", "/poll", "/endpoll", "/slow", "/slowoff", "/followers", "/followersoff", "/subscribers",
	"/subscribersoff", "/emoteonly", "/emoteonlyoff", "/uniquechat", "/uniquechatoff",
}

// "/name -> text" as typed ("name -> text" and "/Name text" too), with the name
// in lowercase; "" if there's no name and text, or the name is Lurker's own.
// Allocated with the temp allocator.
normalize_custom_command :: proc(typed: string) -> string {
	trigger, text, ok := split_custom_command(typed)
	if !ok {
		return ""
	}
	return strings.concatenate({trigger, " -> ", text}, context.temp_allocator)
}

// The name ("/hi", lowercase) and text of a custom command as typed or saved.
// Allocated with the temp allocator.
split_custom_command :: proc(typed: string) -> (trigger, text: string, ok: bool) {
	s := strings.trim_space(typed)
	name, rest: string
	if i := strings.index(s, "->"); i >= 0 {
		name, rest = s[:i], s[i + 2:]
	} else if space := strings.index_any(s, " \t"); space >= 0 {
		name, rest = s[:space], s[space:]
	} else {
		return "", "", false
	}
	name = strings.to_lower(strings.trim_left(strings.trim_space(name), "/"), context.temp_allocator)
	text = strings.trim_space(rest)
	if name == "" || text == "" {
		return "", "", false
	}
	for c in name {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '-') {
			return "", "", false
		}
	}
	trigger = strings.concatenate({"/", name}, context.temp_allocator)
	for builtin in CHAT_COMMAND_NAMES {
		if trigger == builtin {
			return "", "", false
		}
	}
	return trigger, text, true
}

// What `typed` sends, if it starts with one of `commands`' names: their text with
// the words typed after it, the channel and the user's login put in. Once only:
// a custom command's text doesn't run another custom command. Allocated with the
// temp allocator.
expand_custom_command :: proc(commands: []string, typed, channel, me: string) -> (expanded: string, ok: bool) {
	first, _, rest := strings.partition(strings.trim_space(typed), " ")
	first = strings.to_lower(first, context.temp_allocator)
	for entry in commands {
		trigger, text, valid := split_custom_command(entry)
		if !valid || trigger != first {
			continue
		}
		words := strings.fields(rest, context.temp_allocator)
		return fill_custom_command(text, words, channel, me), true
	}
	return "", false
}

// `text` with its {placeholders} filled in; unknown ones are left as they are,
// and a word that wasn't typed is empty. Allocated with the temp allocator.
@(private = "file")
fill_custom_command :: proc(text: string, words: []string, channel, me: string) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(text); {
		open := strings.index_byte(text[i:], '{')
		if open < 0 {
			strings.write_string(&sb, text[i:])
			break
		}
		strings.write_string(&sb, text[i:i + open])
		start := i + open
		close := strings.index_byte(text[start:], '}')
		if close < 0 {
			strings.write_string(&sb, text[start:])
			break
		}
		name := text[start + 1:start + close]
		i = start + close + 1
		switch {
		case name == "channel":
			strings.write_string(&sb, channel)
		case name == "me":
			strings.write_string(&sb, me)
		case strings.has_suffix(name, "+"):
			if n, is_number := strconv.parse_int(name[:len(name) - 1], 10); is_number && n >= 1 {
				if n <= len(words) {
					strings.write_string(&sb, strings.join(words[n - 1:], " ", context.temp_allocator))
				}
			} else {
				strings.write_string(&sb, text[start:i])
			}
		case:
			if n, is_number := strconv.parse_int(name, 10); is_number && n >= 1 {
				if n <= len(words) {
					strings.write_string(&sb, words[n - 1])
				}
			} else {
				strings.write_string(&sb, text[start:i])
			}
		}
	}
	// Words left out leave runs of spaces.
	return strings.join(strings.fields(strings.to_string(sb), context.temp_allocator), " ", context.temp_allocator)
}
