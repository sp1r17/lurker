package app

import "core:encoding/json"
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

@(test)
automod_events_parse :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	hold := `{"metadata":{"message_type":"notification","subscription_type":"automod.message.hold","subscription_version":"2"},` +
		`"payload":{"subscription":{"type":"automod.message.hold","version":"2"},"event":{"broadcaster_user_id":"121059319",` +
		`"broadcaster_user_login":"moonmoon","broadcaster_user_name":"MOONMOON","user_id":"9001","user_login":"someone",` +
		`"user_name":"SomeOne","message_id":"bad-1","message":{"text":"rude words","fragments":[{"type":"text","text":"rude words"}]},` +
		`"reason":"automod","automod":{"category":"swearing","level":4,"boundaries":[{"start_pos":0,"end_pos":3}]},` +
		`"blocked_term":null,"held_at":"2026-11-29T20:00:00Z"}}}`
	e, kind := parse_eventsub(hold)
	defer destroy_eventsub_event(e)
	testing.expect_value(t, kind, Eventsub_Kind.Event)
	testing.expect_value(t, e.type, Eventsub_Type.Held)
	testing.expect_value(t, e.channel_id, "121059319")
	testing.expect_value(t, e.message_id, "bad-1")
	testing.expect_value(t, e.login, "someone")
	testing.expect_value(t, e.name, "SomeOne")
	testing.expect_value(t, e.text, "rude words")
	testing.expect_value(t, e.reason, "swearing")

	update := `{"metadata":{"message_type":"notification"},"payload":{"subscription":{"type":"automod.message.update","version":"2"},` +
		`"event":{"broadcaster_user_id":"121059319","user_id":"9001","user_login":"someone","user_name":"SomeOne",` +
		`"moderator_user_id":"5","moderator_user_login":"amod","moderator_user_name":"AMod","message_id":"bad-1",` +
		`"message":{"text":"rude words"},"reason":"blocked_term","automod":null,"blocked_term":{"terms_found":[]},"status":"Denied"}}}`
	u, ukind := parse_eventsub(update)
	defer destroy_eventsub_event(u)
	testing.expect_value(t, ukind, Eventsub_Kind.Event)
	testing.expect_value(t, u.type, Eventsub_Type.Held_Update)
	testing.expect_value(t, u.status, "Denied")
	testing.expect_value(t, u.moderator, "AMod")
	testing.expect_value(t, u.reason, "blocked term")
}

@(test)
automod_subscription_body :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := automod_subscription("automod.message.hold", "121059319", "42", "AQoQ")
	parsed, err := json.parse_string(body, allocator = context.temp_allocator)
	testing.expect_value(t, err, json.Error.None)
	root := parsed.(json.Object)
	testing.expect_value(t, root["type"].(json.String), "automod.message.hold")
	testing.expect_value(t, root["version"].(json.String), "2")
	condition := root["condition"].(json.Object)
	testing.expect_value(t, condition["broadcaster_user_id"].(json.String), "121059319")
	testing.expect_value(t, condition["moderator_user_id"].(json.String), "42")
	testing.expect_value(t, root["transport"].(json.Object)["session_id"].(json.String), "AQoQ")
}

// A held message gets allow and deny buttons until it's settled; the
// moderator's name from Twitch isn't lost to the user's own click coming back.
@(test)
held_messages_are_settled :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	p: Chat_Pane
	defer chat_view_destroy(&p.view)
	append(&p.view.messages, held_message({message_id = "bad-1", login = "someone", name = "SomeOne", text = "rude words", reason = "swearing"}))
	m := &p.view.messages[0]
	testing.expect_value(t, m.held, Held_State.Held)
	testing.expect_value(t, m.label, "AutoMod held this (swearing)")
	testing.expect_value(t, m.name, "SomeOne")
	p.view.mod_buttons = true
	testing.expect(t, shows_mod_buttons(&p.view, m))

	automod_resolved(&p, "bad-1", .Denied, "AMod")
	testing.expect_value(t, m.held, Held_State.Denied)
	testing.expect_value(t, m.label, "AutoMod held this; denied by AMod")
	automod_resolved(&p, "bad-1", .Denied, "")
	testing.expect_value(t, m.label, "AutoMod held this; denied by AMod")

	append(&p.view.messages, held_message({message_id = "bad-2", login = "other", name = "Other", text = "hm"}))
	automod_resolved(&p, "bad-2", .Allowed, "")
	testing.expect_value(t, p.view.messages[1].label, "AutoMod held this; allowed")
	automod_resolved(&p, "bad-2", .Allowed, "Me")
	testing.expect_value(t, p.view.messages[1].label, "AutoMod held this; allowed by Me")
	automod_resolved(&p, "nope", .Expired, "")
}
