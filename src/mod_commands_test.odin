package app

import "core:testing"

@(test)
polls_are_parsed_with_their_length :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	poll, ok := parse_poll("Best map? | Dust | Mirage | Inferno")
	testing.expect(t, ok)
	testing.expect_value(t, poll.title, "Best map?")
	testing.expect_value(t, len(poll.choices), 3)
	testing.expect_value(t, poll.choices[2], "Inferno")
	testing.expect_value(t, poll.seconds, POLL_DEFAULT_SECONDS)

	poll, ok = parse_poll("5m Pizza or tacos | pizza | tacos")
	testing.expect(t, ok)
	testing.expect_value(t, poll.seconds, 300)
	testing.expect_value(t, poll.title, "Pizza or tacos")

	// A bare number starts the question.
	poll, ok = parse_poll("1 or 2? | 1 | 2")
	testing.expect(t, ok)
	testing.expect_value(t, poll.title, "1 or 2?")
	testing.expect_value(t, poll.seconds, POLL_DEFAULT_SECONDS)

	_, ok = parse_poll("Only one | yes")
	testing.expect(t, !ok)
	_, ok = parse_poll("Too many | a | b | c | d | e | f")
	testing.expect(t, !ok)
	_, ok = parse_poll("1h Too long | a | b")
	testing.expect(t, !ok)
	_, ok = parse_poll("Empty choice | a | ")
	testing.expect(t, !ok)
	_, ok = parse_poll("")
	testing.expect(t, !ok)
}

@(test)
chat_colors_are_named_as_twitch_names_them :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	color, ok := chat_color("BlueViolet")
	testing.expect(t, ok)
	testing.expect_value(t, color, "blue_violet")
	color, ok = chat_color("hot pink")
	testing.expect_value(t, color, "hot_pink")
	color, ok = chat_color("#FF00aa")
	testing.expect(t, ok)
	testing.expect_value(t, color, "#ff00aa")
	_, ok = chat_color("#ff00a")
	testing.expect(t, !ok)
	_, ok = chat_color("purple")
	testing.expect(t, !ok)
}

@(test)
mode_commands_change_chat_settings :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	settings, ok := chat_settings_change("/slow", "")
	testing.expect(t, ok)
	testing.expect_value(t, settings, `{"slow_mode":true,"slow_mode_wait_time":30}`)
	settings, _ = chat_settings_change("/slow", "10")
	testing.expect_value(t, settings, `{"slow_mode":true,"slow_mode_wait_time":10}`)
	_, ok = chat_settings_change("/slow", "5m")
	testing.expect(t, !ok)
	settings, _ = chat_settings_change("/followers", "10")
	testing.expect_value(t, settings, `{"follower_mode":true,"follower_mode_duration":10}`)
	settings, _ = chat_settings_change("/followers", "1h")
	testing.expect_value(t, settings, `{"follower_mode":true,"follower_mode_duration":60}`)
	settings, _ = chat_settings_change("/followers", "")
	testing.expect_value(t, settings, `{"follower_mode":true,"follower_mode_duration":0}`)
	settings, _ = chat_settings_change("/emoteonlyoff", "")
	testing.expect_value(t, settings, `{"emote_mode":false}`)
	_, ok = chat_settings_change("/subscribers", "now")
	testing.expect(t, !ok)
}

@(test)
twitch_answers_are_read :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	id, found := parse_active_poll(transmute([]byte)string(`{"data":[{"id":"ed961efd","status":"ACTIVE"}]}`))
	testing.expect(t, found)
	testing.expect_value(t, id, "ed961efd")
	_, found = parse_active_poll(transmute([]byte)string(`{"data":[{"id":"ed961efd","status":"COMPLETED"}]}`))
	testing.expect(t, !found)
	_, found = parse_active_poll(transmute([]byte)string(`{"data":[]}`))
	testing.expect(t, !found)
	testing.expect_value(t, marker_position(transmute([]byte)string(`{"data":[{"id":"1","position_seconds":244}]}`)), 244)
	testing.expect_value(t, marker_position(transmute([]byte)string(`nope`)), 0)
}
