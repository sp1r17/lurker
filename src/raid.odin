package app

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:strings"

// Turns following raids on or off, and remembers it.
watch_toggle_raids :: proc(app: ^App) {
	app.watch.quality_menu = false
	app.layout.raids_off = !app.layout.raids_off
	layout_save(&app.layout)
	watch_listen(app)
}

// Follows a raid from the watched channel to the channel raided, if following
// raids is on. Returns true if it did: the watch started over, so events after
// it were for the channel left.
raid_follow :: proc(app: ^App, e: Eventsub_Event) -> bool {
	w := &app.watch
	// Not while a past broadcast plays: that's what's being watched.
	if app.layout.raids_off || e.to_login == "" || e.to_login == w.channel || w.playing_vod {
		return false
	}
	from := e.from_name if e.from_name != "" else w.channel
	from = strings.clone(from, context.temp_allocator)
	to := e.to_name if e.to_name != "" else e.to_login
	log.infof("following the raid from %s to %s", log_private(from), log_private(to))
	// Still in the mini player, if that's where it was.
	watch_start_over(app, e.to_login)
	pane_notice(app, app.watch.panes[0], fmt.tprintf("Followed the raid from %s.", from))
	return true
}

// The body that subscribes `session` to raids from the channel `user_id`.
raid_subscription :: proc(user_id, session: string) -> string {
	Subscription :: struct {
		type:      string,
		version:   string,
		condition: struct {
			from_broadcaster_user_id: string,
		},
		transport: struct {
			method:     string,
			session_id: string,
		},
	}
	s := Subscription {
		type    = "channel.raid",
		version = "1",
	}
	s.condition.from_broadcaster_user_id = user_id
	s.transport = {"websocket", session}
	data, _ := json.marshal(s, allocator = context.temp_allocator)
	return string(data)
}

// The user ID in a Helix /users response. Allocated with the temp allocator.
parse_user_id :: proc(body: []byte) -> (id: string, err: Twitch_Error) {
	Users :: struct {
		data: []struct {
			id: string,
		},
	}
	r: Users
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil || len(r.data) == 0 || r.data[0].id == "" {
		return "", .Bad_Json
	}
	return r.data[0].id, .None
}
