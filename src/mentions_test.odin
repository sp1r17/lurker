package app

import "core:testing"

@(private = "file")
chat :: proc(line: string) -> Chat_Message {
	msg, _ := parse_irc(line)
	return privmsg_to_chat(msg)
}

// Live mentions from others are copied, labelled with their channel; the copies
// own their strings.
@(test)
mentions_are_collected_from_chats :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App
	app.scale = 1
	defer emotes_destroy(&app.assets.emotes)
	defer mentions_destroy(&app.mentions)
	p := Chat_Pane {
		channel = "moonmoon",
	}
	defer chat_view_destroy(&p.view)

	chat_view_add(&p.view, &app.assets, 1, 300, []Chat_Message{chat("@id=0 :a!a@x PRIVMSG #moonmoon :before")}, "me")
	last := p.view.messages[0].line
	old := chat("@id=1 :b!b@x PRIVMSG #moonmoon :@me from history")
	old.historical = true
	first := chat("@id=3 :c!c@x PRIVMSG #moonmoon :hi @me")
	chat_view_add(&p.view, &app.assets, 1, 300, []Chat_Message{old, chat("@id=2 :me!me@x PRIVMSG #moonmoon :@me talking to myself"), chat("@id=4 :d!d@x PRIVMSG #moonmoon :not you"), first}, "me")
	mentions_collect(&app, &p, last)

	testing.expect_value(t, len(app.mentions.view.messages), 1)
	if len(app.mentions.view.messages) == 1 {
		m := &app.mentions.view.messages[0]
		testing.expect_value(t, m.login, "c")
		testing.expect_value(t, m.label, "#moonmoon")
		testing.expect(t, !m.mention)
	}
	// Nothing new: nothing copied again.
	mentions_collect(&app, &p, p.view.messages[len(p.view.messages) - 1].line)
	testing.expect_value(t, len(app.mentions.view.messages), 1)
}
