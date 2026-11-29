package app

import "core:testing"
import sdl "vendor:sdl3"

@(private = "file")
press :: proc(key: sdl.Keycode, ctrl := false, shift := false) -> sdl.KeyboardEvent {
	mod: sdl.Keymod
	if ctrl {
		mod |= SHORTCUT_MOD
	}
	if shift {
		mod |= sdl.KMOD_LSHIFT
	}
	return {key = key, mod = mod}
}

@(test)
moved_shortcuts_are_translated :: proc(t: ^testing.T) {
	bindings: [Shortcut_Action]Key_Binding
	// Nothing moved: every key is itself.
	out, ok := shortcut_translate(bindings, press(sdl.K_F))
	testing.expect(t, ok)
	testing.expect_value(t, out.key, sdl.K_F)

	// Fullscreen moved to G: G is F now, and F does nothing (with Shift too).
	bindings[.Fullscreen] = {key = sdl.K_G}
	out, ok = shortcut_translate(bindings, press(sdl.K_G))
	testing.expect(t, ok)
	testing.expect_value(t, out.key, sdl.K_F)
	testing.expect(t, out.mod & SHORTCUT_MOD == {})
	_, ok = shortcut_translate(bindings, press(sdl.K_F))
	testing.expect(t, !ok)
	_, ok = shortcut_translate(bindings, press(sdl.K_F, shift = true))
	testing.expect(t, !ok)
	// Ctrl+F is another action's, still on its key.
	out, ok = shortcut_translate(bindings, press(sdl.K_F, ctrl = true))
	testing.expect(t, ok)
	testing.expect_value(t, out.key, sdl.K_F)
	testing.expect(t, out.mod & SHORTCUT_MOD != {})

	// Mentions moved to plain K: it arrives as Ctrl+M; plain M is still Mute.
	bindings[.Mentions] = {key = sdl.K_K}
	out, ok = shortcut_translate(bindings, press(sdl.K_K))
	testing.expect(t, ok)
	testing.expect_value(t, out.key, sdl.K_M)
	testing.expect(t, out.mod & SHORTCUT_MOD != {})
	out, ok = shortcut_translate(bindings, press(sdl.K_M))
	testing.expect(t, ok)
	testing.expect(t, out.mod & SHORTCUT_MOD == {})

	// Pause put on C, Chat's key: the move wins it.
	bindings[.Pause] = {key = sdl.K_C}
	out, ok = shortcut_translate(bindings, press(sdl.K_C))
	testing.expect(t, ok)
	testing.expect_value(t, out.key, sdl.K_SPACE)
}

@(test)
some_keys_cant_be_shortcuts :: proc(t: ^testing.T) {
	for b in ([]Key_Binding{{key = sdl.K_ESCAPE}, {key = sdl.K_RETURN}, {key = sdl.K_LCTRL}, {key = sdl.K_SLASH, shift = true}, {key = sdl.K_C, ctrl = true}, {key = sdl.K_EQUALS, ctrl = true}, {key = sdl.K_0, ctrl = true}}) {
		testing.expectf(t, shortcut_reserved(b), "%v should be reserved", b)
	}
	for b in ([]Key_Binding{{key = sdl.K_C}, {key = sdl.K_SLASH}, {key = sdl.K_F5}, {key = sdl.K_K, ctrl = true, shift = true}}) {
		testing.expectf(t, !shortcut_reserved(b), "%v shouldn't be reserved", b)
	}
}

@(test)
shortcuts_are_saved_by_name :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	b := Key_Binding{key = sdl.K_K, ctrl = true, shift = true}
	saved := key_binding_saved(b)
	testing.expect_value(t, saved, "Ctrl+Shift+K")
	testing.expect_value(t, parse_key_binding(saved), b)
	testing.expect_value(t, parse_key_binding("F5"), Key_Binding{key = sdl.K_F5})
	testing.expect_value(t, parse_key_binding("Space"), Key_Binding{key = sdl.K_SPACE})
	testing.expect_value(t, parse_key_binding("Ctrl+C"), Key_Binding{})
	testing.expect_value(t, parse_key_binding("Nonsense"), Key_Binding{})
	testing.expect_value(t, parse_key_binding(""), Key_Binding{})

	l: Layout
	defer layout_destroy(&l)
	parse_layout(transmute([]byte)string(`{"shortcuts":[{"action":"Fullscreen","key":"G"},{"action":"Mentions","key":"Ctrl+Shift+M"},{"action":"Gone","key":"X"},{"action":"Pause","key":"Escape"}]}`), &l)
	testing.expect_value(t, l.shortcuts[.Fullscreen], Key_Binding{key = sdl.K_G})
	testing.expect_value(t, l.shortcuts[.Mentions], Key_Binding{key = sdl.K_M, ctrl = true, shift = true})
	// Esc can't be one.
	testing.expect_value(t, l.shortcuts[.Pause], Key_Binding{})
}
