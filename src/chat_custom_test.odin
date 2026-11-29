package app

import "core:slice"
import "core:strings"
import "core:testing"

@(test)
custom_commands_are_typed_as_name_and_text :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	testing.expect_value(t, normalize_custom_command("/Hi -> Hello {1}!"), "/hi -> Hello {1}!")
	testing.expect_value(t, normalize_custom_command("tm /timeout {1} 10m"), "/tm -> /timeout {1} 10m")
	testing.expect_value(t, normalize_custom_command("/lurk ->  Back later "), "/lurk -> Back later")
	for bad in ([]string{"/hi", "/hi ->", "-> text", "/two words -> x", "/ban -> nope", "/ME -> no", "/w -> no", "/so -> no"}) {
		testing.expectf(t, normalize_custom_command(bad) == "", "%q should be refused", bad)
	}
}

@(test)
custom_commands_fill_in_what_is_typed :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	commands := []string{"/hi -> Hello {1}, welcome to {channel}!", "/tm -> /timeout {1} 10m {2+}", "/me2 -> {me} says {1+}", "/odd -> {x} {0} {1"}
	expect :: proc(t: ^testing.T, commands: []string, typed, want: string, loc := #caller_location) {
		got, ok := expand_custom_command(commands, typed, "moonmoon", "spirit")
		testing.expect(t, ok, loc = loc)
		testing.expect_value(t, got, want, loc = loc)
	}
	expect(t, commands, "/hi lirik", "Hello lirik, welcome to moonmoon!")
	expect(t, commands, "/HI lirik extra", "Hello lirik, welcome to moonmoon!")
	expect(t, commands, "/tm spammer being rude", "/timeout spammer 10m being rude")
	// A word that wasn't typed is left out.
	expect(t, commands, "/tm spammer", "/timeout spammer 10m")
	expect(t, commands, "/hi", "Hello , welcome to moonmoon!")
	expect(t, commands, "/me2 likes   this", "spirit says likes this")
	// Unknown or broken placeholders stay as written.
	expect(t, commands, "/odd a", "{x} {0} {1")
	_, ok := expand_custom_command(commands, "/ban someone", "moonmoon", "spirit")
	testing.expect(t, !ok)
	_, ok = expand_custom_command(commands, "/hiya", "moonmoon", "spirit")
	testing.expect(t, !ok)
}

// Every command chat_commands.odin handles is one a custom command can't take.
@(test)
builtin_commands_are_reserved :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	source := #load("chat_commands.odin", string)
	for line in strings.split_lines_iterator(&source) {
		trimmed := strings.trim_space(line)
		if !strings.has_prefix(trimmed, "case \"/") {
			continue
		}
		rest := trimmed[len("case "):]
		for {
			start := strings.index_byte(rest, '"')
			if start < 0 {
				break
			}
			end := strings.index_byte(rest[start + 1:], '"')
			if end < 0 {
				break
			}
			name := rest[start + 1:start + 1 + end]
			testing.expectf(t, slice.contains(CHAT_COMMAND_NAMES[:], name), "%s isn't in CHAT_COMMAND_NAMES", name)
			rest = rest[start + end + 2:]
		}
	}
}

@(test)
custom_commands_are_saved :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	l: Layout
	defer layout_destroy(&l)
	parse_layout(transmute([]byte)string(`{"chat_commands":["/hi -> Hello {1}","/ban -> refused","junk"]}`), &l)
	testing.expect_value(t, len(l.chat.commands), 1)
	if len(l.chat.commands) == 1 {
		testing.expect_value(t, l.chat.commands[0], "/hi -> Hello {1}")
	}
}
