package app

import "core:strings"
import sdl "vendor:sdl3"

// Changing keyboard shortcuts (Settings → Shortcuts). The key handlers keep the
// default keys: a key the user chose for an action is turned into that action's
// default before they see it (shortcut_translate), and a default key whose
// action has moved elsewhere does nothing. Esc, Enter, Ctrl+C, the text size
// keys and ? aren't changed.

Shortcut_Action :: enum {
	Pause,
	Mute,
	Volume_Up,
	Volume_Down,
	Seek_Back,
	Seek_Forward,
	Slower,
	Faster,
	Frame_Back,
	Frame_Forward,
	Previous_Chapter,
	Next_Chapter,
	Start_Over,
	Go_Live,
	Fullscreen,
	Chat,
	Chat_Overlay,
	Stats,
	Captions,
	Sharp,
	Screenshot,
	Save_Clip,
	Multi_View,
	Refresh,
	Search_Channels,
	New_Split,
	Close_Split,
	Open_Settings,
	Search_Chat,
	Mentions,
	Quit,
}

// A key and what's held with it; `ctrl` is Cmd on macOS (SHORTCUT_MOD). A zero
// key is no binding.
Key_Binding :: struct {
	key:               sdl.Keycode,
	ctrl, shift, alt:  bool,
}

@(rodata)
SHORTCUT_DEFAULTS := [Shortcut_Action]struct {
	label:   string,
	binding: Key_Binding,
} {
	.Pause            = {"Pause", {key = sdl.K_SPACE}},
	.Mute             = {"Mute", {key = sdl.K_M}},
	.Volume_Up        = {"Volume up", {key = sdl.K_UP}},
	.Volume_Down      = {"Volume down", {key = sdl.K_DOWN}},
	.Seek_Back        = {"Seek back 10 seconds", {key = sdl.K_LEFT}},
	.Seek_Forward     = {"Seek on 10 seconds", {key = sdl.K_RIGHT}},
	.Slower           = {"Slower (videos)", {key = sdl.K_LEFTBRACKET}},
	.Faster           = {"Faster (videos)", {key = sdl.K_RIGHTBRACKET}},
	.Frame_Back       = {"A frame back, paused (videos)", {key = sdl.K_COMMA}},
	.Frame_Forward    = {"A frame on, paused (videos)", {key = sdl.K_PERIOD}},
	.Previous_Chapter = {"Previous chapter", {key = sdl.K_PAGEUP}},
	.Next_Chapter     = {"Next chapter", {key = sdl.K_PAGEDOWN}},
	.Start_Over       = {"Start a resumed video over", {key = sdl.K_HOME}},
	.Go_Live          = {"Back to live, after rewinding a stream", {key = sdl.K_END}},
	.Fullscreen       = {"Fullscreen", {key = sdl.K_F}},
	.Chat             = {"Show or hide chat", {key = sdl.K_C}},
	.Chat_Overlay     = {"Chat over the video, or beside it", {key = sdl.K_O}},
	.Stats            = {"Show or hide the stream stats", {key = sdl.K_I}},
	.Captions         = {"Closed captions on or off", {key = sdl.K_J}},
	.Sharp            = {"Sharp on or off, to compare", {key = sdl.K_U}},
	.Screenshot       = {"Screenshot of the video", {key = sdl.K_S}},
	.Save_Clip        = {"Save the last minute of a live stream", {key = sdl.K_V}},
	.Multi_View       = {"Change the layout of several streams", {key = sdl.K_G}},
	.Refresh          = {"Refresh", {key = sdl.K_R}},
	.Search_Channels  = {"Search channels", {key = sdl.K_SLASH}},
	.New_Split        = {"Open a chat split", {key = sdl.K_T, ctrl = true}},
	.Close_Split      = {"Close a chat split", {key = sdl.K_W, ctrl = true}},
	.Open_Settings    = {"Settings", {key = sdl.K_COMMA, ctrl = true}},
	.Search_Chat      = {"Search the chat", {key = sdl.K_F, ctrl = true}},
	.Mentions         = {"Mentions", {key = sdl.K_M, ctrl = true}},
	.Quit             = {"Quit", {key = sdl.K_Q}},
}

// The key an action is on now: the user's, or its default.
shortcut_binding :: proc(app: ^App, a: Shortcut_Action) -> Key_Binding {
	if b := app.layout.shortcuts[a]; b.key != 0 {
		return b
	}
	return SHORTCUT_DEFAULTS[a].binding
}

// What a key press is, as a binding.
key_binding_of :: proc(ev: sdl.KeyboardEvent) -> Key_Binding {
	return {key = ev.key, ctrl = ev.mod & SHORTCUT_MOD != {}, shift = ev.mod & sdl.KMOD_SHIFT != {}, alt = ev.mod & sdl.KMOD_ALT != {}}
}

// The key press the handlers should see for `ev`: the default key of the action
// the user put on it, or `ev` itself. False when it's a default key whose
// action the user moved elsewhere: it does nothing now.
shortcut_translate :: proc(bindings: [Shortcut_Action]Key_Binding, ev: sdl.KeyboardEvent) -> (out: sdl.KeyboardEvent, ok: bool) {
	pressed := key_binding_of(ev)
	for b, a in bindings {
		if b.key != 0 && b == pressed {
			out = ev
			d := SHORTCUT_DEFAULTS[a].binding
			out.key = d.key
			out.mod = SHORTCUT_MOD if d.ctrl else {}
			return out, true
		}
	}
	for b, a in bindings {
		d := SHORTCUT_DEFAULTS[a].binding
		// Shift or Alt with it did the same before, so they're let go too.
		if b.key != 0 && d.key == pressed.key && d.ctrl == pressed.ctrl {
			return {}, false
		}
	}
	return ev, true
}

// Whether a key can't be given to an action: it does something of its own
// (Esc, Enter, Tab, ?, Ctrl+C, the text size keys), or it's only a modifier.
shortcut_reserved :: proc(b: Key_Binding) -> bool {
	switch b.key {
	case sdl.K_ESCAPE, sdl.K_RETURN, sdl.K_KP_ENTER, sdl.K_TAB, sdl.K_BACKSPACE, sdl.K_DELETE:
		return true
	case sdl.K_LCTRL, sdl.K_RCTRL, sdl.K_LSHIFT, sdl.K_RSHIFT, sdl.K_LALT, sdl.K_RALT, sdl.K_LGUI, sdl.K_RGUI, sdl.K_CAPSLOCK:
		return true
	case sdl.K_QUESTION:
		return true
	case sdl.K_SLASH:
		return b.shift
	case sdl.K_C, sdl.K_EQUALS, sdl.K_PLUS, sdl.K_MINUS, sdl.K_0, sdl.K_KP_PLUS, sdl.K_KP_MINUS:
		return b.ctrl
	}
	return false
}

// Puts `a` on `b`, taking `b` from any other action the user put on it. Putting
// it back on its default forgets the change.
shortcut_bind :: proc(app: ^App, a: Shortcut_Action, b: Key_Binding) {
	for &other, o in app.layout.shortcuts {
		if o != a && other == b {
			other = {}
		}
	}
	app.layout.shortcuts[a] = {} if b == SHORTCUT_DEFAULTS[a].binding else b
	layout_save(&app.layout)
}

// The other action that loses its key to `a`'s: one still on its default
// key, which `a` now has. False if none does.
shortcut_taken_from :: proc(app: ^App, a: Shortcut_Action) -> (other: Shortcut_Action, taken: bool) {
	b := app.layout.shortcuts[a]
	if b.key == 0 {
		return {}, false
	}
	for o in Shortcut_Action {
		if o != a && app.layout.shortcuts[o].key == 0 && SHORTCUT_DEFAULTS[o].binding == b {
			return o, true
		}
	}
	return {}, false
}

// "Ctrl+Shift+K", "Space", "/" ("Cmd" for Ctrl on macOS). Allocated with the
// temp allocator.
key_binding_label :: proc(b: Key_Binding) -> string {
	if b.key == 0 {
		return ""
	}
	sb := strings.builder_make(context.temp_allocator)
	if b.ctrl {
		strings.write_string(&sb, "Cmd+" when ODIN_OS == .Darwin else "Ctrl+")
	}
	if b.alt {
		strings.write_string(&sb, "Option+" when ODIN_OS == .Darwin else "Alt+")
	}
	if b.shift {
		strings.write_string(&sb, "Shift+")
	}
	strings.write_string(&sb, key_name(b.key))
	return strings.to_string(sb)
}

// How a binding is saved: "Ctrl+Shift+K", with SDL's key name; the same on
// every system. Allocated with the temp allocator.
key_binding_saved :: proc(b: Key_Binding) -> string {
	if b.key == 0 {
		return ""
	}
	sb := strings.builder_make(context.temp_allocator)
	if b.ctrl {
		strings.write_string(&sb, "Ctrl+")
	}
	if b.alt {
		strings.write_string(&sb, "Alt+")
	}
	if b.shift {
		strings.write_string(&sb, "Shift+")
	}
	strings.write_string(&sb, key_name(b.key))
	return strings.to_string(sb)
}

// The binding saved as `s`; zero if it doesn't name a key.
parse_key_binding :: proc(s: string) -> (b: Key_Binding) {
	rest := s
	for {
		switch {
		case strings.has_prefix(rest, "Ctrl+"):
			b.ctrl, rest = true, rest[len("Ctrl+"):]
			continue
		case strings.has_prefix(rest, "Alt+"):
			b.alt, rest = true, rest[len("Alt+"):]
			continue
		case strings.has_prefix(rest, "Shift+"):
			b.shift, rest = true, rest[len("Shift+"):]
			continue
		}
		break
	}
	if rest == "" {
		return {}
	}
	b.key = sdl.GetKeyFromName(strings.clone_to_cstring(rest, context.temp_allocator))
	if b.key == sdl.K_UNKNOWN || shortcut_reserved(b) {
		return {}
	}
	return
}

// SDL's name for a key ("Space", "PageUp", "A").
@(private = "file")
key_name :: proc(key: sdl.Keycode) -> string {
	return string(sdl.GetKeyName(key))
}

// A key pressed while Settings → Shortcuts waits for one: Esc gives up,
// Backspace or Delete puts the action back on its default, and any other key
// that isn't reserved becomes the action's. Modifiers alone are waited past.
shortcut_capture :: proc(app: ^App, ev: sdl.KeyboardEvent) {
	a, waiting := app.rebinding.?
	if !waiting {
		return
	}
	switch ev.key {
	case sdl.K_ESCAPE:
		app.rebinding = nil
		return
	case sdl.K_BACKSPACE, sdl.K_DELETE:
		app.layout.shortcuts[a] = {}
		layout_save(&app.layout)
		app.rebinding = nil
		return
	}
	b := key_binding_of(ev)
	if shortcut_reserved(b) {
		return
	}
	shortcut_bind(app, a, b)
	app.rebinding = nil
}

// Whether the Settings page is on screen: the browse screen's, or the window
// over the stream.
settings_shown :: proc(app: ^App) -> bool {
	switch showing(app) {
	case .Browse:
		return app.browse.view == .Settings
	case .Watch:
		return app.watch.settings_window.open
	}
	return false
}
