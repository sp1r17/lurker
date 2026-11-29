package app

import "core:testing"

@(private = "file")
chat :: proc(line: string) -> Chat_Message {
	msg, _ := parse_irc(line)
	return privmsg_to_chat(msg)
}

@(private = "file")
notice :: proc(line: string) -> Chat_Message {
	msg, _ := parse_irc(line)
	out: [dynamic]Chat_Message
	defer delete(out)
	irc_chat_messages(msg, &out)
	return out[0]
}

// AutoMod's notice marks the user's latest message rather than adding a line,
// unless there's none of theirs to mark.
@(test)
automod_marks_own_held_message :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	assets: Assets
	defer emotes_destroy(&assets.emotes)
	v: Chat_View
	defer chat_view_destroy(&v)
	chat_view_add(&v, &assets, 1, 300, []Chat_Message{notice("@msg-id=msg_rejected :tmi.twitch.tv NOTICE #chan :Hey! Your message is being checked by mods and has not been sent.")}, "me")
	testing.expect_value(t, len(v.messages), 1)
	testing.expect_value(t, v.messages[0].kind, Chat_Message_Kind.System)

	chat_view_add(&v, &assets, 1, 300, []Chat_Message{chat("@id=1 :me!me@x PRIVMSG #chan :first"), chat("@id=2 :a!a@x PRIVMSG #chan :other")}, "me")
	chat_view_add(&v, &assets, 1, 300, []Chat_Message{notice("@msg-id=msg_rejected :tmi.twitch.tv NOTICE #chan :Hey! Your message is being checked by mods and has not been sent.")}, "me")
	testing.expect_value(t, len(v.messages), 3)
	testing.expect_value(t, v.messages[1].held, Held_State.Held)
	testing.expect(t, v.messages[1].label != "")
	testing.expect_value(t, v.messages[2].held, Held_State.None)

	chat_view_add(&v, &assets, 1, 300, []Chat_Message{chat("@id=3 :me!me@x PRIVMSG #chan :second")}, "me")
	chat_view_add(&v, &assets, 1, 300, []Chat_Message{notice("@msg-id=msg_rejected_mandatory :tmi.twitch.tv NOTICE #chan :Your message wasn't posted due to conflicts with the channel's moderation settings.")}, "me")
	testing.expect_value(t, len(v.messages), 4)
	testing.expect_value(t, v.messages[3].held, Held_State.Blocked)
	testing.expect(t, v.messages[3].deleted)
	// Other notices still show.
	chat_view_add(&v, &assets, 1, 300, []Chat_Message{notice("@msg-id=msg_slowmode :tmi.twitch.tv NOTICE #chan :This room is in slow mode.")}, "me")
	testing.expect_value(t, len(v.messages), 5)
}
