package app

import "core:fmt"
import "core:log"
import "core:os"
import "core:path/filepath"
import "core:strings"
import sdl "vendor:sdl3"

// Saving chats to log files (Layout.chat_logs, off by default), as Chatterino
// does: a file per channel per day, in the user's data folder,
// chat-logs/<channel>/<channel>-YYYY-MM-DD.log, a line per message:
// "[HH:MM:SS] name: text". Only what arrives live is saved, not the history
// shown on joining (it'd be saved again on every join) or a replay. Lines wait
// in memory and are written every CHAT_LOG_FLUSH_MS by a job, one at a time so
// they stay in order, and at quitting.

CHAT_LOG_FLUSH_MS :: 2_000

Chat_Logs :: struct {
	// What's waiting to be written, by file path (owned keys).
	waiting: map[string]strings.Builder,
	writing: bool,
	next_at: int,
}

// For tests: the folder logs go in instead. Without it, tests don't write any.
chat_logs_dir_override: string

// <data folder>/lurker/chat-logs. Allocated with the temp allocator.
chat_logs_dir :: proc() -> (dir: string, ok: bool) {
	if chat_logs_dir_override != "" {
		return chat_logs_dir_override, true
	}
	when ODIN_TEST {
		return "", false
	}
	base, err := os.user_data_dir(context.temp_allocator)
	if err != nil {
		return "", false
	}
	joined, join_err := filepath.join({base, APP_ID, "chat-logs"}, context.temp_allocator)
	return joined, join_err == nil
}

// Notes `p`'s messages numbered past `last_line` for its log, when logging is on.
chat_logs_collect :: proc(app: ^App, p: ^Chat_Pane, last_line: i64) {
	if !app.layout.chat_logs || p.channel == "" || pane_replaying(app, p) {
		return
	}
	dir, ok := chat_logs_dir()
	if !ok {
		return
	}
	v := &p.view
	start := len(v.messages)
	for start > 0 && v.messages[start - 1].line > last_line {
		start -= 1
	}
	for &m in v.messages[start:] {
		if m.historical || m.clear != .None && len(m.fragments) == 0 {
			continue
		}
		line, date := chat_log_line(&m)
		if line == "" {
			continue
		}
		path, join_err := filepath.join({dir, p.channel, fmt.tprintf("%s-%s.log", p.channel, date)}, context.temp_allocator)
		if join_err != nil {
			continue
		}
		b, found := &app.chat_logs.waiting[path]
		if !found {
			app.chat_logs.waiting[strings.clone(path)] = strings.builder_make()
			b = &app.chat_logs.waiting[path]
		}
		strings.write_string(b, line)
		strings.write_byte(b, '\n')
	}
}

// A message's line, and its day ("2026-11-29") for the file, in local time.
// Allocated with the temp allocator.
chat_log_line :: proc(m: ^Chat_Message) -> (line, date: string) {
	// Lurker's own lines ("Joined #channel") have no time of their own: now.
	at := sdl.Time(m.sent_ms * 1_000_000)
	if m.sent_ms <= 0 && !sdl.GetCurrentTime(&at) {
		return "", ""
	}
	dt: sdl.DateTime
	if !sdl.TimeToDateTime(at, &dt, true) {
		return "", ""
	}
	stamp := fmt.tprintf("[%02d:%02d:%02d]", dt.hour, dt.minute, dt.second)
	date = fmt.tprintf("%04d-%02d-%02d", dt.year, dt.month, dt.day)
	// One line each: a message can't add lines of its own to the file.
	text, _ := strings.replace_all(message_plain_text(m), "\n", " ", context.temp_allocator)
	text, _ = strings.replace_all(text, "\r", " ", context.temp_allocator)
	switch m.kind {
	case .System:
		line = fmt.tprintf("%s %s", stamp, text)
	case .Action:
		line = fmt.tprintf("%s %s %s", stamp, m.name, text)
	case .Chat:
		line = fmt.tprintf("%s %s: %s", stamp, m.name, text)
	}
	return
}

// Writes what's waiting when it's time. Returns ms until it's next due, for the
// main loop's wait.
chat_logs_tick :: proc(app: ^App) -> (wait_ms: int) {
	l := &app.chat_logs
	if len(l.waiting) == 0 || l.writing {
		return -1
	}
	now := app.assets.now_ms
	if now < l.next_at {
		return l.next_at - now
	}
	l.next_at = now + CHAT_LOG_FLUSH_MS
	l.writing = true
	jobs_add(&app.assets.jobs, run_chat_log_job, Chat_Log_Job{files = chat_logs_take(l)})
	return CHAT_LOG_FLUSH_MS
}

// A file and the lines to add to it. Both owned.
Chat_Log_File :: struct {
	path, text: string,
}

Chat_Log_Job :: struct {
	files: [dynamic]Chat_Log_File,
}

destroy_chat_log_job :: proc(p: ^Chat_Log_Job) {
	for f in p.files {
		delete(f.path)
		delete(f.text)
	}
	delete(p.files)
}

@(private = "file")
run_chat_log_job :: proc(job: ^Job) {
	p := &job.payload.(Chat_Log_Job)
	chat_logs_write(p.files[:])
}

finish_chat_log_job :: proc(app: ^App, _: ^Chat_Log_Job) {
	app.chat_logs.writing = false
}

// Moves everything waiting out, leaving it empty.
@(private = "file")
chat_logs_take :: proc(l: ^Chat_Logs) -> (files: [dynamic]Chat_Log_File) {
	for path, &b in l.waiting {
		append(&files, Chat_Log_File{path, strings.to_string(b)})
	}
	clear(&l.waiting)
	return
}

// Appends each file's lines, making its folder first. Blocks.
chat_logs_write :: proc(files: []Chat_Log_File) {
	for f in files {
		if err := os.make_directory_all(filepath.dir(f.path)); err != nil && err != .Exist {
			log.warnf("chat logs: can't make the folder for %s", f.path)
			continue
		}
		file, err := os.open(f.path, {.Write, .Create, .Append})
		if err != nil {
			log.warnf("chat logs: can't open %s", f.path)
			continue
		}
		_, _ = os.write_string(file, f.text)
		os.close(file)
	}
}

// At quitting: writes what's still waiting, then frees it all.
chat_logs_destroy :: proc(l: ^Chat_Logs) {
	files := chat_logs_take(l)
	chat_logs_write(files[:])
	for f in files {
		delete(f.path)
		delete(f.text)
	}
	delete(files)
	delete(l.waiting)
}

// Opens the folder the logs are in, making it if there are none yet.
chat_logs_open_folder :: proc() {
	dir, ok := chat_logs_dir()
	if !ok {
		return
	}
	_ = os.make_directory_all(dir)
	slashed, _ := strings.replace_all(dir, "\\", "/", context.temp_allocator)
	open_url(fmt.tprintf("file://%s%s", "" if strings.has_prefix(slashed, "/") else "/", slashed))
}
