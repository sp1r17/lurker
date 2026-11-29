package app

import "core:c"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "vendor:curl"
import sdl "vendor:sdl3"

// Twitch's EventSub over a WebSocket. Twitch drops the session if nothing comes
// within the keepalive; it sends a keepalive message when there's nothing else.
EVENTSUB_URL :: "wss://eventsub.wss.twitch.tv/ws?keepalive_timeout_seconds=30"
EVENTSUB_KEEPALIVE :: 30 * time.Second
// How long past the keepalive a silent connection is given before reconnecting.
EVENTSUB_GRACE :: 10 * time.Second

Eventsub_Type :: enum {
	// A new session, to subscribe on.
	Session,
	// The watched channel raided another (raid.odin).
	Raid,
	// AutoMod held someone's message for moderators, or it was allowed, denied
	// or expired (automod.odin).
	Held,
	Held_Update,
}

// What the EventSub listener has to tell the main thread. Strings are owned;
// those its type doesn't use are "".
Eventsub_Event :: struct {
	type:      Eventsub_Type,
	session:   string,
	// A raid: the channel raided, and who by.
	to_login, to_name, from_name: string,
	// A held message: the channel's ID, the message's, and whose it is; its
	// text, why it was held, and (an update) Twitch's "Approved", "Denied" or
	// "Expired", and the moderator's name.
	channel_id, message_id:       string,
	user_id, login, name:         string,
	text, reason, status, moderator: string,
}

destroy_eventsub_event :: proc(e: Eventsub_Event) {
	delete(e.session)
	delete(e.to_login)
	delete(e.to_name)
	delete(e.from_name)
	delete(e.channel_id)
	delete(e.message_id)
	delete(e.user_id)
	delete(e.login)
	delete(e.name)
	delete(e.text)
	delete(e.reason)
	delete(e.status)
	delete(e.moderator)
}

// Keeps an EventSub session open on a thread, while watching, for raids
// (raid.odin) and AutoMod (automod.odin). The main thread subscribes each new
// session to what it wants (watch_eventsub_subscribe), since that needs the
// sign-in. One session for all: Twitch allows a user only a few.
Eventsub_Listener :: struct {
	wake_event: u32,
	stop:       bool,
	mutex:      sync.Mutex,
	// Guarded by mutex.
	events:     [dynamic]Eventsub_Event,
	thread:     ^thread.Thread,
}

eventsub_listener_start :: proc(wake_event: u32) -> ^Eventsub_Listener {
	l := new(Eventsub_Listener)
	l.wake_event = wake_event
	l.thread = thread.create_and_start_with_poly_data(l, eventsub_thread, context)
	return l
}

eventsub_listener_stop :: proc(l: ^Eventsub_Listener) {
	if l == nil {
		return
	}
	sync.atomic_store(&l.stop, true)
	thread.join(l.thread)
	thread.destroy(l.thread)
	for e in l.events {
		destroy_eventsub_event(e)
	}
	delete(l.events)
	free(l)
}

// Moves what arrived since the last call onto the end of `into`.
eventsub_listener_take :: proc(l: ^Eventsub_Listener, into: ^[dynamic]Eventsub_Event) {
	sync.guard(&l.mutex)
	append(into, ..l.events[:])
	clear(&l.events)
}

@(private = "file")
eventsub_post :: proc(l: ^Eventsub_Listener, e: Eventsub_Event) {
	{
		sync.guard(&l.mutex)
		append(&l.events, e)
	}
	ev: sdl.Event
	ev.type = sdl.EventType(l.wake_event)
	_ = sdl.PushEvent(&ev)
}

@(private = "file")
eventsub_stopping :: proc(l: ^Eventsub_Listener) -> bool {
	return sync.atomic_load(&l.stop)
}

@(private = "file")
eventsub_thread :: proc(l: ^Eventsub_Listener) {
	for !eventsub_stopping(l) {
		eventsub_session(l)
		for waited: time.Duration; waited < CHAT_RECONNECT_DELAY && !eventsub_stopping(l); waited += 100 * time.Millisecond {
			time.sleep(100 * time.Millisecond)
		}
	}
}

// Connects and reads until the connection drops or goes quiet, Twitch asks for a
// reconnect, or the listener is stopped. Each connection is a new session, which
// the main thread subscribes again.
@(private = "file")
eventsub_session :: proc(l: ^Eventsub_Listener) {
	defer free_all(context.temp_allocator)
	h, multi, connected := ws_open(EVENTSUB_URL, &l.stop, "eventsub")
	defer ws_close(h, multi)
	if !connected {
		return
	}
	sock: curl.socket_t
	curl.easy_getinfo(h, .ACTIVESOCKET, &sock)

	payload := make([dynamic]u8)
	defer delete(payload)
	buf: [16 * 1024]u8
	heard := time.tick_now()
	for !eventsub_stopping(l) {
		for {
			n: c.size_t
			meta: ^curl.ws_frame
			rc := curl.ws_recv(h, &buf, len(buf), &n, &meta)
			if rc == .E_AGAIN {
				break
			}
			if rc != .E_OK {
				log.warnf("eventsub: read failed: %s", curl.easy_strerror(rc))
				return
			}
			if .CLOSE in meta.flags {
				return
			}
			heard = time.tick_now()
			if .TEXT not_in meta.flags && .CONT not_in meta.flags {
				continue
			}
			append(&payload, ..buf[:n])
			if meta.bytesleft == 0 && .CONT not_in meta.flags {
				e, kind := parse_eventsub(string(payload[:]))
				clear(&payload)
				free_all(context.temp_allocator)
				switch kind {
				case .Other:
				case .Event:
					eventsub_post(l, e)
				case .Reconnect:
					return
				}
			}
		}
		if time.tick_since(heard) > EVENTSUB_KEEPALIVE + EVENTSUB_GRACE {
			log.warn("eventsub: no keepalive; reconnecting")
			return
		}
		wait_readable(sock, CHAT_STOP_CHECK_MS)
	}
}

Eventsub_Kind :: enum {
	// A keepalive, or something not listened for.
	Other,
	// A new session, a raid or AutoMod: in the Eventsub_Event.
	Event,
	// Twitch is moving the session, or revoked a subscription.
	Reconnect,
}

// One EventSub message. The event's strings are owned.
parse_eventsub :: proc(text: string) -> (e: Eventsub_Event, kind: Eventsub_Kind) {
	Message :: struct {
		metadata: struct {
			message_type: string,
		},
		payload:  struct {
			session:      struct {
				id: string,
			},
			subscription: struct {
				type: string,
			},
			event:        struct {
				from_broadcaster_user_name: string,
				to_broadcaster_user_login:  string,
				to_broadcaster_user_name:   string,
				broadcaster_user_id:        string,
				user_id:                    string,
				user_login:                 string,
				user_name:                  string,
				message_id:                 string,
				message:                    struct {
					text: string,
				},
				reason:                     string,
				automod:                    struct {
					category: string,
				},
				status:                     string,
				moderator_user_name:        string,
			},
		},
	}
	m: Message
	if json.unmarshal_string(text, &m, allocator = context.temp_allocator) != nil {
		return {}, .Other
	}
	p := m.payload
	ev := p.event
	switch m.metadata.message_type {
	case "session_welcome":
		if p.session.id != "" {
			return {type = .Session, session = strings.clone(p.session.id)}, .Event
		}
	case "notification":
		switch p.subscription.type {
		case "channel.raid":
			if valid_login(ev.to_broadcaster_user_login) {
				e = {
					type      = .Raid,
					to_login  = strings.clone(ev.to_broadcaster_user_login),
					to_name   = strings.clone(ev.to_broadcaster_user_name),
					from_name = strings.clone(ev.from_broadcaster_user_name),
				}
				return e, .Event
			}
		case "automod.message.hold", "automod.message.update":
			if ev.message_id == "" || ev.broadcaster_user_id == "" || !valid_login(ev.user_login) {
				break
			}
			// AutoMod's category ("swearing"), or that it's one of the channel's
			// blocked terms.
			reason := ev.automod.category if ev.reason == "automod" else "blocked term" if ev.reason == "blocked_term" else ev.reason
			e = {
				type       = .Held if p.subscription.type == "automod.message.hold" else .Held_Update,
				channel_id = strings.clone(ev.broadcaster_user_id),
				message_id = strings.clone(ev.message_id),
				user_id    = strings.clone(ev.user_id),
				login      = strings.clone(ev.user_login),
				name       = strings.clone(ev.user_name),
				text       = strings.clone(ev.message.text),
				reason     = strings.clone(reason),
				status     = strings.clone(ev.status),
				moderator  = strings.clone(ev.moderator_user_name),
			}
			return e, .Event
		}
	case "session_reconnect", "revocation":
		return {}, .Reconnect
	}
	return {}, .Other
}

// Listens while watching, signed in, if following raids or moderating one of the
// chats open (for AutoMod); stops otherwise. Subscribes for what's new.
watch_listen :: proc(app: ^App) {
	w := &app.watch
	want := app.signed_in && w.channel != "" && (!app.layout.raids_off || watch_moderating(app))
	if want && w.eventsub == nil {
		w.eventsub = eventsub_listener_start(app.eventsub_event)
	} else if !want && w.eventsub != nil {
		watch_eventsub_stop(app)
	}
	watch_eventsub_subscribe(app)
}

// Whether the user moderates one of the chats open (and it isn't a replay).
@(private = "file")
watch_moderating :: proc(app: ^App) -> bool {
	for p in app.watch.panes {
		if pane_moderating(p) && !pane_replaying(app, p) {
			return true
		}
	}
	return false
}

// Stops listening, forgetting the session and what it was subscribed to.
watch_eventsub_stop :: proc(app: ^App) {
	w := &app.watch
	eventsub_listener_stop(w.eventsub)
	w.eventsub = nil
	delete(w.eventsub_session)
	w.eventsub_session = ""
	w.raids_subscribed = false
	for id in w.automod_rooms {
		delete(id)
	}
	delete(w.automod_rooms)
	w.automod_rooms = nil
}

// Subscribes the session to the watched channel's raids, and AutoMod in each
// chat the user moderates, unless it already is.
@(private = "file")
watch_eventsub_subscribe :: proc(app: ^App) {
	w := &app.watch
	if w.eventsub == nil || w.eventsub_session == "" {
		return
	}
	if !app.layout.raids_off && !w.raids_subscribed {
		w.raids_subscribed = true
		eventsub_subscribe(app, .Raid, login = w.channel)
	}
	for p in w.panes {
		if !pane_moderating(p) || pane_replaying(app, p) || p.room_id == "" || slice.contains(w.automod_rooms[:], p.room_id) {
			continue
		}
		append(&w.automod_rooms, strings.clone(p.room_id))
		eventsub_subscribe(app, .Automod, channel_id = p.room_id)
	}
}

// On the main thread: takes what the listener heard.
eventsub_events_arrived :: proc(app: ^App) {
	w := &app.watch
	if app.screen != .Watch || w.eventsub == nil {
		return
	}
	events := make([dynamic]Eventsub_Event, context.temp_allocator)
	eventsub_listener_take(w.eventsub, &events)
	defer for e in events {
		destroy_eventsub_event(e)
	}
	for e in events {
		switch e.type {
		case .Session:
			// Subscriptions don't carry over to a new session.
			delete(w.eventsub_session)
			w.eventsub_session = strings.clone(e.session)
			w.raids_subscribed = false
			for id in w.automod_rooms {
				delete(id)
			}
			clear(&w.automod_rooms)
			watch_eventsub_subscribe(app)
		case .Raid:
			if raid_follow(app, e) {
				return
			}
		case .Held:
			automod_held(app, e)
		case .Held_Update:
			automod_updated(app, e)
		}
	}
}

Eventsub_Subscription :: enum {
	// The watched channel's raids (looked up by login).
	Raid,
	// AutoMod's held messages in a channel the user moderates, and what becomes
	// of them.
	Automod,
}

// Subscribes an EventSub session to a channel's raids, or its AutoMod.
Eventsub_Subscribe_Job :: struct {
	client_id:  string,
	auth:       Auth,
	check:      Auth_Check,
	what:       Eventsub_Subscription,
	session:    string,
	login:      string,
	channel_id: string,
	ok:         bool,
	// The sign-in is from before Lurker asked for what this needs.
	needs_sign_in: bool,
}

destroy_eventsub_subscribe_job :: proc(p: ^Eventsub_Subscribe_Job) {
	delete(p.client_id)
	destroy_auth(p.auth)
	delete(p.session)
	delete(p.login)
	delete(p.channel_id)
}

@(private = "file")
eventsub_subscribe :: proc(app: ^App, what: Eventsub_Subscription, login := "", channel_id := "") {
	jobs_add(
		&app.assets.jobs,
		run_eventsub_subscribe_job,
		Eventsub_Subscribe_Job {
			client_id = strings.clone(app.client_id),
			auth = clone_auth(app.auth),
			what = what,
			session = strings.clone(app.watch.eventsub_session),
			login = strings.clone(login),
			channel_id = strings.clone(channel_id),
		},
	)
}

@(private = "file")
run_eventsub_subscribe_job :: proc(job: ^Job) {
	p := &job.payload.(Eventsub_Subscribe_Job)
	subscribe :: proc(p: ^Eventsub_Subscribe_Job) -> Twitch_Error {
		switch p.what {
		case .Raid:
			body := helix_get(p.client_id, p.auth.access_token, fmt.tprintf("/users?login=%s", p.login)) or_return
			user_id := parse_user_id(body) or_return
			return helix_post(p.client_id, p.auth.access_token, "/eventsub/subscriptions", raid_subscription(user_id, p.session))
		case .Automod:
			scopes := token_scopes(p.auth.access_token) or_return
			if !slice.contains(scopes, MOD_SCOPE_AUTOMOD) {
				p.needs_sign_in = true
				return .None
			}
			for type in ([]string{"automod.message.hold", "automod.message.update"}) {
				helix_post(p.client_id, p.auth.access_token, "/eventsub/subscriptions", automod_subscription(type, p.channel_id, p.auth.user_id, p.session)) or_return
			}
		}
		return .None
	}
	p.check = .Valid
	err := subscribe(p)
	if err == .Unauthorized {
		p.check = refresh_auth(p.client_id, &p.auth)
		if p.check != .Refreshed {
			return
		}
		err = subscribe(p)
	}
	p.ok = err == .None && !p.needs_sign_in
}

finish_eventsub_subscribe_job :: proc(app: ^App, p: ^Eventsub_Subscribe_Job) {
	apply_auth_check(app, p.check, p.auth)
	switch {
	case p.needs_sign_in:
		w := &app.watch
		if app.screen != .Watch || w.automod_warned {
			return
		}
		w.automod_warned = true
		for pane in w.panes {
			if pane.room_id == p.channel_id {
				pane_notice(app, pane, "Sign out and in again to see messages AutoMod holds for moderators: your sign-in is from before Lurker asked Twitch for that.")
				break
			}
		}
	case !p.ok:
		log.warnf("can't listen for %s", "raids" if p.what == .Raid else "AutoMod")
	}
}

// The body that subscribes `session` to AutoMod's `type` of event in channel
// `channel_id`, as moderator `moderator_id`.
automod_subscription :: proc(type, channel_id, moderator_id, session: string) -> string {
	Subscription :: struct {
		type:      string,
		version:   string,
		condition: struct {
			broadcaster_user_id: string,
			moderator_user_id:   string,
		},
		transport: struct {
			method:     string,
			session_id: string,
		},
	}
	s := Subscription {
		type    = type,
		version = "2",
	}
	s.condition = {channel_id, moderator_id}
	s.transport = {"websocket", session}
	data, _ := json.marshal(s, allocator = context.temp_allocator)
	return string(data)
}
