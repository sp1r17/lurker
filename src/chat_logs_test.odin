package app

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(private = "file")
chat :: proc(line: string) -> Chat_Message {
	msg, _ := parse_irc(line)
	return privmsg_to_chat(msg)
}

// Messages that arrive live are written to the channel's file for their day,
// a line each; history from joining isn't, nor anything with logging off.
@(test)
chats_are_saved_to_log_files :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	dir, err := os.make_directory_temp("", "lurker-logs-test-*", context.allocator)
	testing.expect_value(t, err, nil)
	chat_logs_dir_override = dir
	defer {
		chat_logs_dir_override = ""
		// Without it, a test has nowhere to write: never the real folder.
		_, real := chat_logs_dir()
		testing.expect(t, !real)
		_ = os.remove_all(dir)
		delete(dir)
	}

	app: App
	defer emotes_destroy(&app.assets.emotes)
	p := Chat_Pane {
		channel = "moonmoon",
	}
	defer chat_view_destroy(&p.view)

	// Off: nothing.
	chat_view_add(&p.view, &app.assets, 1, 300, []Chat_Message{chat("@id=0;tmi-sent-ts=1795986968946 :a!a@x PRIVMSG #moonmoon :not saved")}, "me")
	chat_logs_collect(&app, &p, -1)
	testing.expect_value(t, len(app.chat_logs.waiting), 0)

	app.layout.chat_logs = true
	last := p.view.messages[len(p.view.messages) - 1].line
	old := chat("@id=1;tmi-sent-ts=1795986968946 :b!b@x PRIVMSG #moonmoon :from history")
	old.historical = true
	action := chat("@id=3;display-name=Cee;tmi-sent-ts=1795986970000 :cee!cee@x PRIVMSG #moonmoon :\x01ACTION waves\x01")
	chat_view_add(&p.view, &app.assets, 1, 300, []Chat_Message{old, chat("@id=2;display-name=Bee;tmi-sent-ts=1795986969000 :bee!bee@x PRIVMSG #moonmoon :hello  chat"), action}, "me")
	chat_logs_collect(&app, &p, last)
	chat_logs_destroy(&app.chat_logs)

	folder, _ := filepath.join({dir, "moonmoon"}, context.temp_allocator)
	files, read_err := os.read_all_directory_by_path(folder, context.temp_allocator)
	testing.expect_value(t, read_err, nil)
	testing.expect_value(t, len(files), 1)
	if len(files) != 1 {
		return
	}
	testing.expect(t, strings.has_prefix(files[0].name, "moonmoon-2026-11-") && strings.has_suffix(files[0].name, ".log"))
	data, _ := os.read_entire_file(files[0].fullpath, context.temp_allocator)
	lines := strings.split_lines(strings.trim_right(string(data), "\n"), context.temp_allocator)
	testing.expect_value(t, len(lines), 2)
	if len(lines) == 2 {
		testing.expect(t, len(lines[0]) > 11 && lines[0][0] == '[' && lines[0][9] == ']')
		testing.expect(t, strings.has_suffix(lines[0], " Bee: hello  chat") || strings.has_suffix(lines[0], " Bee: hello chat"))
		testing.expect(t, strings.has_suffix(lines[1], " Cee waves"))
	}
}

// A message can't add lines of its own to the file.
@(test)
log_lines_stay_one_line :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	m := chat("@id=9;tmi-sent-ts=1795986968946 :a!a@x PRIVMSG #c :one")
	defer destroy_chat_message(m)
	delete(m.fragments[0].text)
	m.fragments[0].text = strings.clone("one\r\n[00:00:00] fake: two")
	line, date := chat_log_line(&m)
	testing.expect(t, !strings.contains(line, "\n") && !strings.contains(line, "\r"))
	testing.expect_value(t, len(date), 10)
	// One of Lurker's own, with no time: logged at the time it's logged.
	joined := system_message("Joined #c")
	defer destroy_chat_message(joined)
	joined_line, joined_date := chat_log_line(&joined)
	testing.expect(t, strings.has_suffix(joined_line, "] Joined #c"))
	testing.expect_value(t, len(joined_date), 10)
}
