package app

import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:slice"
import "core:strconv"
import "core:strings"

// Moderating, and running the chat's other commands, through Twitch's API. Each
// action needs a permission that sign-ins from before Lurker asked for it
// don't have.
MOD_SCOPE_BANS :: "moderator:manage:banned_users"
MOD_SCOPE_CHAT :: "moderator:manage:chat_messages"
MOD_SCOPE_AUTOMOD :: "moderator:manage:automod"
// Twitch's longest timeout: two weeks.
MAX_TIMEOUT_SECONDS :: 1_209_600
DEFAULT_TIMEOUT_SECONDS :: 600

Mod_Action :: enum {
	Ban,
	Timeout,
	Unban,
	Delete,
	Clear,
	Vip,
	Unvip,
	Mod,
	Unmod,
	Raid,
	Unraid,
	Shoutout,
	Announce,
	Poll,
	End_Poll,
	Marker,
	Chat_Settings,
	Color,
	// Letting a message AutoMod held through, or not (automod.odin).
	Automod_Allow,
	Automod_Deny,
}

// Who can ask for an action: Twitch has the last word, but these are told why
// not without asking it.
Mod_Who :: enum {
	Moderator,
	Streamer,
	Anyone,
}

// What each action needs: the permission, who may, and whether it's for
// someone (`login`, whose ID is looked up). `verb` is what failed ("{}" is
// replaced by the login).
@(rodata)
MOD_ACTIONS := [Mod_Action]struct {
	scope:  string,
	who:    Mod_Who,
	target: bool,
	verb:   string,
} {
	.Ban           = {MOD_SCOPE_BANS, .Moderator, true, "ban {}"},
	.Timeout       = {MOD_SCOPE_BANS, .Moderator, true, "time out {}"},
	.Unban         = {MOD_SCOPE_BANS, .Moderator, true, "unban {}"},
	.Delete        = {MOD_SCOPE_CHAT, .Moderator, false, "delete the message"},
	.Clear         = {MOD_SCOPE_CHAT, .Moderator, false, "clear the chat"},
	.Vip           = {"channel:manage:vips", .Moderator, true, "make {} a VIP"},
	.Unvip         = {"channel:manage:vips", .Moderator, true, "remove {} as a VIP"},
	.Mod           = {"channel:manage:moderators", .Streamer, true, "make {} a moderator"},
	.Unmod         = {"channel:manage:moderators", .Streamer, true, "remove {} as a moderator"},
	.Raid          = {"channel:manage:raids", .Streamer, true, "raid {}"},
	.Unraid        = {"channel:manage:raids", .Streamer, false, "cancel the raid"},
	.Shoutout      = {"moderator:manage:shoutouts", .Moderator, true, "shout out {}"},
	.Announce      = {"moderator:manage:announcements", .Moderator, false, "send the announcement"},
	.Poll          = {"channel:manage:polls", .Streamer, false, "start the poll"},
	.End_Poll      = {"channel:manage:polls", .Streamer, false, "end the poll"},
	.Marker        = {"channel:manage:broadcast", .Anyone, false, "add a stream marker"},
	.Chat_Settings = {"moderator:manage:chat_settings", .Moderator, false, "change the chat's settings"},
	.Color         = {"user:manage:chat_color", .Anyone, false, "change your name's colour"},
	.Automod_Allow = {MOD_SCOPE_AUTOMOD, .Moderator, false, "allow the message"},
	.Automod_Deny  = {MOD_SCOPE_AUTOMOD, .Moderator, false, "deny the message"},
}

Mod_Result :: enum {
	Failed,
	Done,
	// The sign-in lacks the permission: the user must sign in again.
	Needs_Sign_In,
}

// What's asked for besides whom: the announcement, poll title, marker
// description or colour (`text`); the poll's choices; the chat settings to
// change, as JSON.
Mod_Details :: struct {
	text:     string,
	choices:  []string,
	settings: string,
}

Mod_Job :: struct {
	client_id:  string,
	// A copy; the job may refresh it.
	auth:       Auth,
	pane:       int,
	action:     Mod_Action,
	channel_id: string,
	// Whom it's for (MOD_ACTIONS' target): their ID, looked up from the login if "".
	login:      string,
	user_id:    string,
	// The message to delete.
	message_id: string,
	// A ban's or timeout's reason, or an announcement's colour.
	reason:     string,
	// A timeout's or poll's length.
	seconds:    int,
	details:    Mod_Details,
	check:      Auth_Check,
	result:     Mod_Result,
	// Why it failed, in Twitch's words when it gave some.
	error:      string,
	// Where in the stream a marker went, in seconds.
	position:   int,
}

destroy_mod_job :: proc(p: ^Mod_Job) {
	delete(p.client_id)
	destroy_auth(p.auth)
	delete(p.channel_id)
	delete(p.login)
	delete(p.user_id)
	delete(p.message_id)
	delete(p.reason)
	delete(p.error)
	delete(p.details.text)
	for c in p.details.choices {
		delete(c)
	}
	delete(p.details.choices)
	delete(p.details.settings)
}

// Whether the user moderates `p`'s chat, or it's their own channel.
pane_moderating :: proc(p: ^Chat_Pane) -> bool {
	if p.chat == nil {
		return false
	}
	_, self := chat_room(p.chat)
	return self.moderator || self.broadcaster
}

// Whether `p`'s chat is the user's own channel's.
@(private = "file")
pane_streaming :: proc(p: ^Chat_Pane) -> bool {
	if p.chat == nil {
		return false
	}
	_, self := chat_room(p.chat)
	return self.broadcaster
}

// Moderates `p`'s chat, or runs another of its commands: bans, times out or
// unbans `login` (or `user_id`, when known), deletes message `message_id`, and
// so on (Mod_Action). `details` are copied.
mod_request :: proc(app: ^App, p: ^Chat_Pane, action: Mod_Action, login := "", user_id := "", message_id := "", seconds := 0, reason := "", details := Mod_Details{}) {
	switch MOD_ACTIONS[action].who {
	case .Moderator:
		if !app.signed_in || !pane_moderating(p) {
			pane_notice(app, p, "You're not a moderator in this chat.")
			return
		}
	case .Streamer:
		if !app.signed_in || !pane_streaming(p) {
			pane_notice(app, p, "Only the streamer can do that, in their own chat.")
			return
		}
	case .Anyone:
		if !app.signed_in {
			pane_notice(app, p, "Sign in to do that.")
			return
		}
	}
	// A colour is the user's own, wherever it's changed from.
	if p.room_id == "" && action != .Color {
		pane_notice(app, p, "Still joining the chat; try again in a moment.")
		return
	}
	choices := make([]string, len(details.choices))
	for c, i in details.choices {
		choices[i] = strings.clone(c)
	}
	jobs_add(
		&app.assets.jobs,
		run_mod_job,
		Mod_Job {
			client_id = strings.clone(app.client_id),
			auth = clone_auth(app.auth),
			pane = p.id,
			action = action,
			channel_id = strings.clone(p.room_id),
			login = strings.clone(login),
			user_id = strings.clone(user_id),
			message_id = strings.clone(message_id),
			reason = strings.clone(reason),
			seconds = seconds,
			details = {text = strings.clone(details.text), choices = choices, settings = strings.clone(details.settings)},
		},
	)
}

@(private = "file")
run_mod_job :: proc(job: ^Job) {
	p := &job.payload.(Mod_Job)
	p.check = .Valid
	scopes, err := token_scopes(p.auth.access_token)
	if err == .Unauthorized {
		p.check = refresh_auth(p.client_id, &p.auth)
		if p.check != .Refreshed {
			return
		}
		scopes, err = token_scopes(p.auth.access_token)
	}
	if err != .None {
		p.error = strings.clone("Twitch couldn't be reached")
		return
	}
	if !slice.contains(scopes, MOD_ACTIONS[p.action].scope) {
		p.result = .Needs_Sign_In
		return
	}
	if p.user_id == "" && MOD_ACTIONS[p.action].target {
		body, lookup_err := helix_get(p.client_id, p.auth.access_token, fmt.tprintf("/users?login=%s", p.login))
		user: User_Info
		found := false
		if lookup_err == .None {
			user, found = parse_user(body)
		}
		if !found {
			p.error = strings.clone("no such user")
			return
		}
		p.user_id, user.id = user.id, ""
		destroy_user_info(user)
	}

	channel, me, them := p.channel_id, p.auth.user_id, p.user_id
	query := fmt.tprintf("broadcaster_id=%s&moderator_id=%s", channel, me)
	method, path, body: string
	switch p.action {
	case .Ban, .Timeout:
		Ban :: struct {
			user_id: string,
			reason:  string,
		}
		Timeout :: struct {
			user_id:  string,
			duration: int,
			reason:   string,
		}
		data: []byte
		if p.action == .Ban {
			data, _ = json.marshal(struct {
					data: Ban,
				}{{them, p.reason}}, allocator = context.temp_allocator)
		} else {
			data, _ = json.marshal(struct {
					data: Timeout,
				}{{them, p.seconds, p.reason}}, allocator = context.temp_allocator)
		}
		method, path, body = "POST", fmt.tprintf("/moderation/bans?%s", query), string(data)
	case .Unban:
		method, path = "DELETE", fmt.tprintf("/moderation/bans?%s&user_id=%s", query, them)
	case .Delete:
		method, path = "DELETE", fmt.tprintf("/moderation/chat?%s&message_id=%s", query, p.message_id)
	case .Clear:
		method, path = "DELETE", fmt.tprintf("/moderation/chat?%s", query)
	case .Vip, .Unvip:
		method = "POST" if p.action == .Vip else "DELETE"
		path = fmt.tprintf("/channels/vips?broadcaster_id=%s&user_id=%s", channel, them)
	case .Mod, .Unmod:
		method = "POST" if p.action == .Mod else "DELETE"
		path = fmt.tprintf("/moderation/moderators?broadcaster_id=%s&user_id=%s", channel, them)
	case .Raid:
		method, path = "POST", fmt.tprintf("/raids?from_broadcaster_id=%s&to_broadcaster_id=%s", channel, them)
	case .Unraid:
		method, path = "DELETE", fmt.tprintf("/raids?broadcaster_id=%s", channel)
	case .Shoutout:
		method, path = "POST", fmt.tprintf("/chat/shoutouts?from_broadcaster_id=%s&to_broadcaster_id=%s&moderator_id=%s", channel, them, me)
	case .Announce:
		data, _ := json.marshal(struct {
				message: string,
				color:   string,
			}{p.details.text, p.reason if p.reason != "" else "primary"}, allocator = context.temp_allocator)
		method, path, body = "POST", fmt.tprintf("/chat/announcements?%s", query), string(data)
	case .Poll:
		Choice :: struct {
			title: string,
		}
		choices := make([]Choice, len(p.details.choices), context.temp_allocator)
		for c, i in p.details.choices {
			choices[i].title = c
		}
		data, _ := json.marshal(struct {
				broadcaster_id: string,
				title:          string,
				choices:        []Choice,
				duration:       int,
			}{channel, p.details.text, choices, p.seconds}, allocator = context.temp_allocator)
		method, path, body = "POST", "/polls", string(data)
	case .End_Poll:
		id, found := active_poll(p, channel)
		if !found {
			return
		}
		data, _ := json.marshal(struct {
				broadcaster_id: string,
				id:             string,
				status:         string,
			}{channel, id, "TERMINATED"}, allocator = context.temp_allocator)
		method, path, body = "PATCH", "/polls", string(data)
	case .Marker:
		data, _ := json.marshal(struct {
				user_id:     string,
				description: string,
			}{channel, p.details.text}, allocator = context.temp_allocator)
		method, path, body = "POST", "/streams/markers", string(data)
	case .Chat_Settings:
		method, path, body = "PATCH", fmt.tprintf("/chat/settings?%s", query), p.details.settings
	case .Automod_Allow, .Automod_Deny:
		data, _ := json.marshal(struct {
				user_id: string,
				msg_id:  string,
				action:  string,
			}{me, p.message_id, "ALLOW" if p.action == .Automod_Allow else "DENY"}, allocator = context.temp_allocator)
		method, path, body = "POST", "/moderation/automod/message", string(data)
	case .Color:
		method, path = "PUT", fmt.tprintf("/chat/color?user_id=%s&color=%s", me, net.percent_encode(p.details.text, context.temp_allocator))
	}
	res, ok := helix_send(p, method, path, body)
	switch {
	case !ok:
		p.error = strings.clone("Twitch couldn't be reached")
	case res.status == 200 || res.status == 204:
		p.result = .Done
		if p.action == .Marker {
			p.position = marker_position(res.body)
		}
	case:
		p.error = strings.clone(helix_error_message(res.body, res.status))
	}
}

@(private = "file")
helix_send :: proc(p: ^Mod_Job, method, path, body: string) -> (res: Http_Response, ok: bool) {
	headers := []string {
		strings.concatenate({"Client-Id: ", p.client_id}, context.temp_allocator),
		strings.concatenate({"Authorization: Bearer ", p.auth.access_token}, context.temp_allocator),
		"Content-Type: application/json",
	}
	return http_request(strings.concatenate({HELIX_URL, path}, context.temp_allocator), headers, post_body = body, allocator = context.temp_allocator, method = method)
}

// The ID of the channel's running poll; sets `p.error` if there's none. Allocated
// with the temp allocator.
@(private = "file")
active_poll :: proc(p: ^Mod_Job, channel: string) -> (id: string, found: bool) {
	body, err := helix_get(p.client_id, p.auth.access_token, fmt.tprintf("/polls?broadcaster_id=%s&first=1", channel))
	if err != .None {
		p.error = strings.clone("Twitch couldn't be reached")
		return "", false
	}
	id, found = parse_active_poll(body)
	if !found {
		p.error = strings.clone("there's no poll running")
	}
	return
}

// The latest poll in a Get Polls response, if it's still running.
parse_active_poll :: proc(body: []byte) -> (id: string, found: bool) {
	Polls :: struct {
		data: []struct {
			id:     string,
			status: string,
		},
	}
	polls: Polls
	if json.unmarshal(body, &polls, allocator = context.temp_allocator) != nil || len(polls.data) == 0 || polls.data[0].status != "ACTIVE" {
		return "", false
	}
	return polls.data[0].id, true
}

// Where a new marker is, from Twitch's answer, in seconds into the stream.
marker_position :: proc(body: []byte) -> int {
	Markers :: struct {
		data: []struct {
			position_seconds: int,
		},
	}
	markers: Markers
	if json.unmarshal(body, &markers, allocator = context.temp_allocator) != nil || len(markers.data) == 0 {
		return 0
	}
	return markers.data[0].position_seconds
}

// The scopes the token was granted, from Twitch's validation endpoint. Allocated
// with the temp allocator.
token_scopes :: proc(token: string) -> (scopes: []string, err: Twitch_Error) {
	res, ok := http_request(
		VALIDATE_URL,
		{strings.concatenate({"Authorization: OAuth ", token}, context.temp_allocator)},
		allocator = context.temp_allocator,
	)
	if !ok {
		return nil, .Request_Failed
	}
	if res.status == 401 {
		return nil, .Unauthorized
	}
	if res.status != 200 {
		return nil, .Bad_Status
	}
	Validation :: struct {
		scopes: []string,
	}
	v: Validation
	if json.unmarshal(res.body, &v, allocator = context.temp_allocator) != nil {
		return nil, .Bad_Json
	}
	return v.scopes, .None
}

// Twitch's reason for refusing a request ("The user specified in the user_id field
// is already banned."), or the status. Allocated with the temp allocator.
helix_error_message :: proc(body: []byte, status: int) -> string {
	Error :: struct {
		message: string,
	}
	e: Error
	if json.unmarshal(body, &e, allocator = context.temp_allocator) == nil && e.message != "" {
		return e.message
	}
	return fmt.tprintf("Twitch said %d", status)
}

finish_mod_job :: proc(app: ^App, p: ^Mod_Job) {
	apply_auth_check(app, p.check, p.auth)
	pane := find_pane(app, p.pane)
	if pane == nil || app.screen != .Watch {
		return
	}
	who := p.login if p.login != "" else "They"
	// Bans, timeouts, deletions, clears, announcements and the chat's modes come
	// back through the chat itself; polls in the banner above it.
	switch p.result {
	case .Done:
		#partial switch p.action {
		case .Unban:
			pane_notice(app, pane, fmt.tprintf("%s can chat again.", who))
		case .Vip:
			pane_notice(app, pane, fmt.tprintf("%s is a VIP now.", who))
		case .Unvip:
			pane_notice(app, pane, fmt.tprintf("%s isn't a VIP any more.", who))
		case .Mod:
			pane_notice(app, pane, fmt.tprintf("%s is a moderator now.", who))
		case .Unmod:
			pane_notice(app, pane, fmt.tprintf("%s isn't a moderator any more.", who))
		case .Raid:
			pane_notice(app, pane, fmt.tprintf("Raiding %s once Twitch's countdown ends; /unraid cancels it.", who))
		case .Unraid:
			pane_notice(app, pane, "The raid is cancelled.")
		case .Shoutout:
			pane_notice(app, pane, fmt.tprintf("Shouted out %s.", who))
		case .End_Poll:
			pane_notice(app, pane, "The poll is ended.")
		case .Marker:
			pane_notice(app, pane, fmt.tprintf("Added a stream marker at %s.", format_clock(p.position)))
		case .Color:
			pane_notice(app, pane, "Your name's colour is changed, from your next message.")
		case .Automod_Allow, .Automod_Deny:
			automod_resolved(pane, p.message_id, .Allowed if p.action == .Automod_Allow else .Denied, "")
		}
	case .Needs_Sign_In:
		pane_notice(app, pane, "Sign out and in again to do that from Lurker: your sign-in is from before it asked Twitch for that.")
	case .Failed:
		if p.check == .Signed_Out {
			return
		}
		verb, _ := strings.replace(MOD_ACTIONS[p.action].verb, "{}", p.login, 1, context.temp_allocator)
		pane_notice(app, pane, fmt.tprintf("Couldn't %s: %s", verb, p.error))
	}
}

// Seconds from "600", "30s", "10m", "1h", "1d" or "2w". False for anything else.
parse_timeout :: proc(s: string) -> (seconds: int, ok: bool) {
	if s == "" {
		return 0, false
	}
	unit := 1
	digits := s
	switch s[len(s) - 1] {
	case 's':
		digits = s[:len(s) - 1]
	case 'm':
		unit, digits = 60, s[:len(s) - 1]
	case 'h':
		unit, digits = 3600, s[:len(s) - 1]
	case 'd':
		unit, digits = 86400, s[:len(s) - 1]
	case 'w':
		unit, digits = 7 * 86400, s[:len(s) - 1]
	}
	n, parsed := strconv.parse_int(digits, 10)
	if !parsed || n <= 0 || n > MAX_TIMEOUT_SECONDS / unit {
		return 0, false
	}
	return n * unit, true
}
