package app

import "core:fmt"
import "core:strings"

// AutoMod for moderators: messages it held back show in the chat, with buttons
// to allow or deny them (Mod_Button), until someone does or they expire. They
// arrive through EventSub (eventsub.odin).

// Shows a message AutoMod held in each chat of its channel the user moderates.
automod_held :: proc(app: ^App, e: Eventsub_Event) {
	for p in app.watch.panes {
		if p.room_id != e.channel_id || !pane_moderating(p) {
			continue
		}
		m := held_message(e)
		chat_view_add(&p.view, &app.assets, app.scale, pane_text_width(app, p), []Chat_Message{m}, app.auth.login if app.signed_in else "")
		if !pane_seen(app, p) {
			p.unread_mentions += 1
		}
	}
}

// The chat line for a held message. Its strings are owned.
held_message :: proc(e: Eventsub_Event) -> Chat_Message {
	name := e.name if e.name != "" else e.login
	if strings.to_lower(name, context.temp_allocator) != e.login {
		name = fmt.tprintf("%s (%s)", name, e.login)
	}
	m := Chat_Message {
		kind    = .Chat,
		name    = strings.clone(name),
		color   = readable_on_dark(default_name_color(e.login)),
		id      = strings.clone(e.message_id),
		login   = strings.clone(e.login),
		user_id = strings.clone(e.user_id),
		held    = .Held,
		label   = strings.clone(fmt.tprintf("AutoMod held this (%s)", e.reason) if e.reason != "" else "AutoMod held this"),
	}
	append(&m.fragments, Fragment{kind = .Text, text = strings.clone(e.text)})
	return m
}

// Marks what became of a held message, in each chat of its channel.
automod_updated :: proc(app: ^App, e: Eventsub_Event) {
	state: Held_State
	switch e.status {
	case "Approved":
		state = .Allowed
	case "Denied":
		state = .Denied
	case "Expired":
		state = .Expired
	case:
		return
	}
	for p in app.watch.panes {
		if p.room_id == e.channel_id {
			automod_resolved(p, e.message_id, state, e.moderator)
		}
	}
}

// Marks held message `id` in `p` allowed, denied or expired, and by which
// moderator if known. Without one (the user's own click coming back), it leaves
// a message Twitch already said more about.
automod_resolved :: proc(p: ^Chat_Pane, id: string, state: Held_State, moderator: string) {
	#reverse for &m in p.view.messages {
		if m.id != id || m.held == .None || m.own {
			continue
		}
		if moderator == "" && m.held != .Held {
			return
		}
		label: string
		switch {
		case state == .Expired:
			label = "AutoMod held this; no one allowed it in time"
		case moderator != "":
			label = fmt.tprintf("AutoMod held this; %s by %s", "allowed" if state == .Allowed else "denied", moderator)
		case:
			label = "AutoMod held this; allowed" if state == .Allowed else "AutoMod held this; denied"
		}
		held_relabel(&m, state, label)
		return
	}
}
