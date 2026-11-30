package app

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:net"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"

// Signing in uses Twitch's device code flow with SmartTwitchTV's client ID (see
// DEFAULT_CLIENT_ID): the app shows a code, the user enters it at
// twitch.tv/activate, and the app polls until they approve. No client secret is
// involved, so nothing secret ships in the binary.
DEVICE_URL :: "https://id.twitch.tv/oauth2/device"
VALIDATE_URL :: "https://id.twitch.tv/oauth2/validate"
// What Lurker asks Twitch to let it do. Moderating and the chat's other commands
// need most of these (MOD_ACTIONS); AutoMod's held messages the last.
AUTH_SCOPES :: "chat:read chat:edit user:read:follows user:read:subscriptions moderator:manage:banned_users moderator:manage:chat_messages channel:manage:vips channel:manage:moderators channel:manage:raids moderator:manage:shoutouts moderator:manage:announcements channel:manage:polls channel:manage:broadcast moderator:manage:chat_settings user:manage:chat_color moderator:manage:automod"
DEVICE_GRANT_TYPE :: "urn:ietf:params:oauth:grant-type:device_code"

// A signed-in user. Strings are owned; free with destroy_auth.
Auth :: struct {
	access_token:  string,
	refresh_token: string,
	// Unix seconds; 0 if Twitch gave no expiry. Informational: check_auth asks Twitch.
	expires_at:    i64,
	login:         string,
	user_id:       string,
}

destroy_auth :: proc(a: Auth) {
	delete(a.access_token)
	delete(a.refresh_token)
	delete(a.login)
	delete(a.user_id)
}

clone_auth :: proc(a: Auth) -> Auth {
	return {
		access_token = strings.clone(a.access_token),
		refresh_token = strings.clone(a.refresh_token),
		expires_at = a.expires_at,
		login = strings.clone(a.login),
		user_id = strings.clone(a.user_id),
	}
}

// The format auth.json is saved in (see saved.odin). 1 added the version, 2 the
// other accounts ("others"), which a Lurker before it ignores.
AUTH_VERSION :: 2
// The most accounts kept, the one signed in included.
MAX_ACCOUNTS :: 8

// For tests: the folder auth.json is in instead, so they never touch the real
// sign-in.
auth_dir_override: string

// ~/.config/lurker/auth.json, allocated with the temp allocator.
auth_path :: proc() -> (path: string, ok: bool) {
	if auth_dir_override != "" {
		joined, join_err := filepath.join({auth_dir_override, "auth.json"}, context.temp_allocator)
		return joined, join_err == nil
	}
	// Tests run side by side: one without its own folder never reaches the real
	// sign-in, even while another's override comes and goes.
	when ODIN_TEST {
		return "", false
	}
	dir, err := os.user_config_dir(context.temp_allocator)
	if err != nil {
		return "", false
	}
	joined, join_err := filepath.join({dir, APP_ID, "auth.json"}, context.temp_allocator)
	return joined, join_err == nil
}

// auth.json as saved: the account signed in, and the others to switch to.
@(private = "file")
Saved_Auth :: struct {
	version:       int,
	access_token:  string,
	refresh_token: string,
	expires_at:    i64,
	login:         string,
	user_id:       string,
	others:        []Auth,
}

// The account signed in. load_other_accounts has the rest.
load_auth :: proc() -> (a: Auth, ok: bool) {
	stored := read_saved_auth() or_return
	if stored.access_token == "" {
		return {}, false
	}
	return clone_auth({stored.access_token, stored.refresh_token, stored.expires_at, stored.login, stored.user_id}), true
}

// The other accounts saved, to switch to (owned).
load_other_accounts :: proc() -> (others: [dynamic]Auth) {
	stored, ok := read_saved_auth()
	if !ok {
		return
	}
	for o in stored.others {
		if o.access_token != "" && o.user_id != "" && len(others) < MAX_ACCOUNTS - 1 {
			append(&others, clone_auth(o))
		}
	}
	return
}

// Allocated with the temp allocator.
@(private = "file")
read_saved_auth :: proc() -> (stored: Saved_Auth, ok: bool) {
	path := auth_path() or_return
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		return {}, false
	}
	// Every version has these fields; 2 added "others".
	if json.unmarshal(data, &stored, allocator = context.temp_allocator) != nil || stored.access_token == "" {
		log.warnf("%s is unreadable; sign in again with --login", path)
		return {}, false
	}
	return stored, true
}

// Saves `a` as the account signed in, with `others` to switch to. Without
// `others` (a refresh, or --login), keeps those saved already, and the one signed
// in before when it's someone else, but not `a` itself among them. The tokens are
// as good as a password, so only the user can read the file.
save_auth :: proc(a: Auth, others: Maybe([]Auth) = nil) -> bool {
	path, path_ok := auth_path()
	if !path_ok {
		return false
	}
	kept := make([dynamic]Auth, context.temp_allocator)
	if list, given := others.?; given {
		append(&kept, ..list)
	} else if stored, ok := read_saved_auth(); ok {
		if stored.user_id != "" && stored.user_id != a.user_id {
			append(&kept, Auth{stored.access_token, stored.refresh_token, stored.expires_at, stored.login, stored.user_id})
		}
		for o in stored.others {
			if o.user_id != a.user_id && len(kept) < MAX_ACCOUNTS - 1 {
				append(&kept, o)
			}
		}
	}
	saved := Saved_Auth{AUTH_VERSION, a.access_token, a.refresh_token, a.expires_at, a.login, a.user_id, kept[:]}
	data, marshal_err := json.marshal(saved, {pretty = true}, context.temp_allocator)
	if marshal_err != nil {
		return false
	}
	return save_file(path, data, private = true)
}

@(private = "file")
Token_Response :: struct {
	access_token:  string,
	refresh_token: string,
	expires_in:    i64,
	message:       string,
}

@(private = "file")
form :: proc(pairs: ..string) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for i := 0; i + 1 < len(pairs); i += 2 {
		if i > 0 {
			strings.write_byte(&sb, '&')
		}
		strings.write_string(&sb, pairs[i])
		strings.write_byte(&sb, '=')
		strings.write_string(&sb, net.percent_encode(pairs[i + 1], context.temp_allocator))
	}
	return strings.to_string(sb)
}

// A sign-in code to show the user. Strings are owned; free with destroy_device_code.
Device_Code :: struct {
	device_code:      string,
	user_code:        string,
	verification_uri: string,
	// Seconds.
	expires_in:       i64,
	interval:         i64,
}

destroy_device_code :: proc(d: Device_Code) {
	delete(d.device_code)
	delete(d.user_code)
	delete(d.verification_uri)
}

// Asks Twitch for a sign-in code. Blocks: call from a worker thread or the terminal.
device_code_start :: proc(client_id: string) -> (d: Device_Code, ok: bool) {
	res, req_ok := http_request(
		DEVICE_URL,
		post_body = form("client_id", client_id, "scopes", AUTH_SCOPES),
		allocator = context.temp_allocator,
	)
	if !req_ok {
		return {}, false
	}
	parsed: Device_Code
	if res.status != 200 || json.unmarshal(res.body, &parsed, allocator = context.temp_allocator) != nil {
		log.errorf("Twitch refused the sign-in request (%d): %s", res.status, strings.trim_space(string(res.body)))
		return {}, false
	}
	return {
			device_code = strings.clone(parsed.device_code),
			user_code = strings.clone(parsed.user_code),
			verification_uri = strings.clone(parsed.verification_uri),
			expires_in = parsed.expires_in,
			interval = max(parsed.interval, 5),
		},
		true
}

Device_Poll :: enum {
	// Not approved yet: poll again after the interval.
	Pending,
	// Polling too often: add 5 seconds to the interval.
	Slow_Down,
	Approved,
	// Denied, expired, or broken: start over.
	Failed,
}

// Checks once whether the user has approved the code. On Approved, `a` is the new
// sign-in. Blocks: call from a worker thread or the terminal.
device_code_poll :: proc(client_id, device_code: string) -> (result: Device_Poll, a: Auth) {
	res, ok := http_request(
		TOKEN_URL,
		post_body = form(
			"client_id",
			client_id,
			"scopes",
			AUTH_SCOPES,
			"device_code",
			device_code,
			"grant_type",
			DEVICE_GRANT_TYPE,
		),
		allocator = context.temp_allocator,
	)
	if !ok {
		// Network trouble: worth another try.
		return .Pending, {}
	}
	token: Token_Response
	_ = json.unmarshal(res.body, &token, allocator = context.temp_allocator)
	switch {
	case res.status == 200 && token.access_token != "":
		if a, ok = finish_login(client_id, token); ok {
			return .Approved, a
		}
		return .Failed, {}
	case token.message == "authorization_pending":
		return .Pending, {}
	case token.message == "slow_down":
		return .Slow_Down, {}
	case:
		log.warnf("sign-in failed (%d): %s", res.status, strings.trim_space(string(res.body)))
		return .Failed, {}
	}
}

// Interactive sign-in for the terminal: prints the code and waits for approval.
// Blocks for up to the code's lifetime (about 30 minutes).
login_with_device_code :: proc(client_id: string) -> (a: Auth, ok: bool) {
	device := device_code_start(client_id) or_return
	defer destroy_device_code(device)

	fmt.printfln("To sign in, open %s and enter the code %s", device.verification_uri, device.user_code)
	interval := device.interval
	deadline := time.time_to_unix(time.now()) + device.expires_in
	for time.time_to_unix(time.now()) < deadline {
		time.sleep(time.Duration(interval) * time.Second)
		result: Device_Poll
		result, a = device_code_poll(client_id, device.device_code)
		switch result {
		case .Pending:
		case .Slow_Down:
			interval += 5
		case .Approved:
			return a, true
		case .Failed:
			return {}, false
		}
	}
	log.error("the sign-in code expired")
	return {}, false
}

// Forgets the saved sign-in.
delete_saved_auth :: proc() {
	if path, ok := auth_path(); ok {
		os.remove(path)
	}
}

// Looks up who the token belongs to.
@(private = "file")
finish_login :: proc(client_id: string, token: Token_Response) -> (a: Auth, ok: bool) {
	Users_Response :: struct {
		data: []struct {
			id:    string,
			login: string,
		},
	}
	body, err := helix_get(client_id, token.access_token, "/users")
	users: Users_Response
	if err != .None || json.unmarshal(body, &users, allocator = context.temp_allocator) != nil || len(users.data) == 0 {
		log.error("signed in, but can't look up the account")
		return {}, false
	}
	return clone_auth(
		{
			access_token = token.access_token,
			refresh_token = token.refresh_token,
			expires_at = time.time_to_unix(time.now()) + token.expires_in if token.expires_in > 0 else 0,
			login = users.data[0].login,
			user_id = users.data[0].id,
		},
	), true
}

Auth_Check :: enum {
	// Still valid; nothing changed.
	Valid,
	// Refreshed: the new tokens are in the Auth and should be saved.
	Refreshed,
	// Rejected and can't be refreshed: the user must sign in again.
	Signed_Out,
	// Twitch couldn't be reached; the tokens may still be good.
	Unreachable,
}

// Validates the token at startup (Twitch asks apps to), refreshing it only if
// Twitch rejects it. The expiry isn't trusted: Twitch reports none for some client
// IDs, whose tokens last until revoked. Blocks: call from a worker thread.
check_auth :: proc(client_id: string, a: ^Auth) -> Auth_Check {
	res, ok := http_request(
		VALIDATE_URL,
		{strings.concatenate({"Authorization: OAuth ", a.access_token}, context.temp_allocator)},
		allocator = context.temp_allocator,
	)
	if !ok {
		return .Unreachable
	}
	switch res.status {
	case 200:
		return .Valid
	case 401:
		return refresh_auth(client_id, a)
	case:
		log.warnf("validating the sign-in returned %d", res.status)
		return .Unreachable
	}
}

refresh_auth :: proc(client_id: string, a: ^Auth) -> Auth_Check {
	if a.refresh_token == "" {
		return .Signed_Out
	}
	res, ok := http_request(
		TOKEN_URL,
		post_body = form("client_id", client_id, "grant_type", "refresh_token", "refresh_token", a.refresh_token),
		allocator = context.temp_allocator,
	)
	if !ok {
		return .Unreachable
	}
	token: Token_Response
	if res.status != 200 || json.unmarshal(res.body, &token, allocator = context.temp_allocator) != nil || token.access_token == "" {
		log.warnf("Twitch rejected the saved sign-in (%d); sign in again with --login", res.status)
		return .Signed_Out
	}
	delete(a.access_token)
	delete(a.refresh_token)
	a.access_token = strings.clone(token.access_token)
	a.refresh_token = strings.clone(token.refresh_token)
	a.expires_at = time.time_to_unix(time.now()) + token.expires_in if token.expires_in > 0 else 0
	return .Refreshed
}
