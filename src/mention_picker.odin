package app

import "core:strings"

// Typing "@" in the chat box lists people to mention, in the emote picker's
// popup (emote_picker.odin).
Mention_Match :: struct {
	name:  string,
	color: Color,
}

// The name to mention someone by: names like "이름 (login)" are mentioned by the
// login.
mention_name :: proc(name: string) -> string {
	if open := strings.index(name, " ("); open >= 0 {
		return strings.trim_suffix(name[open + 2:], ")")
	}
	return name
}

// Who "@" and `query` could mean: people who've talked in `messages`, latest
// first, then the streamer, whose names start with `query`, ignoring case. Not
// anywhere in the name, as for emotes: Enter on "@dan" shouldn't mention Jordan.
// A name that's all of `query` leads, however long ago they talked. Allocated
// with the temp allocator; the names point into `messages` and `channel`.
mention_matches :: proc(messages: []Chat_Message, channel, self_login, query: string) -> []Mention_Match {
	found := make([dynamic]Mention_Match, context.temp_allocator)
	for i := len(messages) - 1; i >= 0; i -= 1 {
		m := &messages[i]
		if m.kind == .System || m.own || m.login == "" || m.login == self_login {
			continue
		}
		mention_match_add(&found, mention_name(m.name), m.color, query)
	}
	if channel != self_login {
		mention_match_add(&found, channel, readable_on_dark(default_name_color(channel)), query)
	}
	return found[:]
}

@(private = "file")
mention_match_add :: proc(found: ^[dynamic]Mention_Match, name: string, color: Color, query: string) {
	if name == "" || len(name) < len(query) || !strings.equal_fold(name[:len(query)], query) {
		return
	}
	exact := len(name) == len(query)
	if !exact && len(found) >= PICKER_ROWS {
		return
	}
	for f in found {
		if strings.equal_fold(f.name, name) {
			return
		}
	}
	if exact {
		inject_at(found, 0, Mention_Match{name, color})
		if len(found) > PICKER_ROWS {
			pop(found)
		}
	} else {
		append(found, Mention_Match{name, color})
	}
}

// Finds who `word` ("@" and the start of a name) could mean, keeping the list
// until the word changes: people talking meanwhile mustn't move its rows just as
// one is chosen. It's copied, as old messages are freed.
mention_picker_update :: proc(p: ^Chat_Pane, self_login, word: string) {
	if p.mention_word == word {
		return
	}
	mention_picker_clear(p)
	p.mention_word = strings.clone(word)
	p.picker_selected = 0
	for m in mention_matches(p.view.messages[:], p.channel, self_login, word[1:]) {
		append(&p.mention_list, Mention_Match{strings.clone(m.name), m.color})
	}
}

mention_picker_clear :: proc(p: ^Chat_Pane) {
	for m in p.mention_list {
		delete(m.name)
	}
	clear(&p.mention_list)
	delete(p.mention_word)
	p.mention_word = ""
}

mention_picker_destroy :: proc(p: ^Chat_Pane) {
	mention_picker_clear(p)
	delete(p.mention_list)
}
