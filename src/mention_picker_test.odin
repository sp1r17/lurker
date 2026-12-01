package app

import "core:fmt"
import "core:testing"
import sdl "vendor:sdl3"

@(private = "file")
add :: proc(app: ^App, p: ^Chat_Pane, line: string) {
	msg, _ := parse_irc(line)
	chat_view_add(&p.view, &app.assets, 1, 300, []Chat_Message{privmsg_to_chat(msg)}, "me")
}

@(private = "file")
pane_free :: proc(p: ^Chat_Pane) {
	mention_picker_destroy(p)
	chat_view_destroy(&p.view)
	for &ti in p.boxes {
		input_destroy(&ti)
	}
}

@(test)
mentions_list_latest_to_talk_first :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App
	defer emotes_destroy(&app.assets.emotes)
	p: Chat_Pane
	defer pane_free(&p)
	add(&app, &p, "@id=1;display-name=Bob :bob!bob@x PRIVMSG #moonmoon :hi")
	add(&app, &p, "@id=2;display-name=Bobby :bobby!bobby@x PRIVMSG #moonmoon :hi")
	add(&app, &p, "@id=3;display-name=이름 :korean!korean@x PRIVMSG #moonmoon :hi")
	add(&app, &p, "@id=4;display-name=Me :me!me@x PRIVMSG #moonmoon :hi")
	add(&app, &p, "@id=5;display-name=Bobby :bobby!bobby@x PRIVMSG #moonmoon :again")

	// Each once, without us, and the streamer, who hasn't talked.
	all := mention_matches(p.view.messages[:], "moonmoon", "me", "")
	testing.expect_value(t, len(all), 4)
	if len(all) == 4 {
		testing.expect_value(t, all[0].name, "Bobby")
		testing.expect_value(t, all[1].name, "korean")
		testing.expect_value(t, all[2].name, "Bob")
		testing.expect_value(t, all[3].name, "moonmoon")
	}
	// The whole name leads, though Bobby talked later.
	bobs := mention_matches(p.view.messages[:], "moonmoon", "me", "bob")
	testing.expect_value(t, len(bobs), 2)
	testing.expect_value(t, bobs[0].name, "Bob")
	// Only from the start of the name.
	testing.expect_value(t, len(mention_matches(p.view.messages[:], "moonmoon", "me", "obb")), 0)

	// Even when more people than fit have talked since.
	for name in ([]string{"a", "b", "c", "d", "e", "f", "g"}) {
		add(&app, &p, fmt.tprintf("@id=%s :bob%s!bob%s@x PRIVMSG #moonmoon :hi", name, name, name))
	}
	bobs = mention_matches(p.view.messages[:], "moonmoon", "me", "BOB")
	testing.expect_value(t, len(bobs), PICKER_ROWS)
	testing.expect_value(t, bobs[0].name, "Bob")
}

@(test)
mention_picker_keys :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	app: App
	defer emotes_destroy(&app.assets.emotes)
	p := Chat_Pane {
		channel = "moonmoon",
	}
	defer pane_free(&p)
	ti := &p.boxes[.Chat]
	ti.focused = true
	add(&app, &p, "@id=1;display-name=Bob :bob!bob@x PRIVMSG #moonmoon :hi")
	add(&app, &p, "@id=2;display-name=Bobby :bobby!bobby@x PRIVMSG #moonmoon :hi")

	// Someone talking while a row is chosen doesn't move it.
	input_insert(ti, "hey @b")
	testing.expect(t, emote_picker_key(&app, &p, {key = sdl.K_DOWN}))
	add(&app, &p, "@id=3;display-name=Bill :bill!bill@x PRIVMSG #moonmoon :hi")
	testing.expect(t, emote_picker_key(&app, &p, {key = sdl.K_RETURN}))
	testing.expect_value(t, input_text(ti), "hey @Bob ")
	// The name's done, so Enter sends.
	testing.expect(t, !emote_picker_key(&app, &p, {key = sdl.K_RETURN}))

	// Enter sends with a whole name typed, too; Tab still puts it in.
	input_clear(ti)
	input_insert(ti, "@bob")
	testing.expect(t, !emote_picker_key(&app, &p, {key = sdl.K_RETURN}))
	testing.expect(t, emote_picker_key(&app, &p, {key = sdl.K_TAB}))
	testing.expect_value(t, input_text(ti), "@Bob ")

	// Esc closes it, and drawing doesn't open it again for the same word.
	input_clear(ti)
	input_insert(ti, "@bo")
	testing.expect(t, emote_picker_key(&app, &p, {key = sdl.K_ESCAPE}))
	draw_emote_picker(&app, &p)
	testing.expect_value(t, len(p.picker_rows), 0)
	testing.expect(t, !emote_picker_key(&app, &p, {key = sdl.K_RETURN}))
	testing.expect_value(t, input_text(ti), "@bo")
	// The next word opens it again.
	input_insert(ti, " ")
	draw_emote_picker(&app, &p)
	input_insert(ti, "@bo")
	testing.expect(t, emote_picker_key(&app, &p, {key = sdl.K_TAB}))
	testing.expect_value(t, input_text(ti), "@bo @Bobby ")
}
