package app

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:net"
import "core:slice"
import "core:strings"
import "core:time"

TOKEN_URL :: "https://id.twitch.tv/oauth2/token"
HELIX_URL :: "https://api.twitch.tv/helix"
// Twitch's own GraphQL API: the only way to get the categories a user follows.
// Like the Android TV app it signs in as, it takes the same token as Helix.
GQL_URL :: "https://gql.twitch.tv/gql"
// Categories on the browse screen: box art is fetched at this size.
BOX_ART_SIZE :: [2]int{188, 250}
SEARCH_RESULTS :: 40
// Helix accepts at most 100 user_login parameters per request.
MAX_LOGINS_PER_REQUEST :: 100

// A live stream, as Helix describes it.
Stream :: struct {
	// The broadcast's ID (Helix's stream id).
	id:            string,
	user_id:       string,
	user_login:    string,
	user_name:     string,
	game_name:     string,
	title:         string,
	// ISO 639-1 ("en"), or "other".
	language:      string,
	viewer_count:  int,
	started_at:    string,
	// With "{width}" and "{height}" placeholders.
	thumbnail_url: string,
	// A rebroadcast, by its tags (rerun_tagged): Twitch shows reruns as live.
	rerun:         bool,
}

clone_stream :: proc(s: Stream) -> Stream {
	return {
		id = strings.clone(s.id),
		user_id = strings.clone(s.user_id),
		user_login = strings.clone(s.user_login),
		user_name = strings.clone(s.user_name),
		game_name = strings.clone(s.game_name),
		title = strings.clone(s.title),
		language = strings.clone(s.language),
		viewer_count = s.viewer_count,
		started_at = strings.clone(s.started_at),
		thumbnail_url = strings.clone(s.thumbnail_url),
		rerun = s.rerun,
	}
}

destroy_stream :: proc(s: Stream) {
	delete(s.id)
	delete(s.user_id)
	delete(s.user_login)
	delete(s.user_name)
	delete(s.game_name)
	delete(s.title)
	delete(s.language)
	delete(s.started_at)
	delete(s.thumbnail_url)
}

Twitch_Error :: enum {
	None,
	Request_Failed,
	Unauthorized,
	Bad_Status,
	Bad_Json,
	// GraphQL said the query asks for something it doesn't have: Twitch changed
	// its API (see graphql_error).
	Api_Changed,
}

// Why something didn't load, to finish "Couldn't load X: ...".
failure_reason :: proc(err: Twitch_Error) -> string {
	switch err {
	case .None, .Request_Failed:
		return "Twitch couldn't be reached"
	case .Unauthorized:
		return "Twitch didn't accept the sign-in"
	case .Bad_Status:
		return "Twitch had a problem"
	case .Bad_Json, .Api_Changed:
		return "Twitch changed something Lurker uses"
	}
	return ""
}

// "Couldn't load `what`: why. Press R to try again.", with the temp allocator.
// Trying again won't help once Twitch has changed its API: a newer Lurker might.
failed_message :: proc(err: Twitch_Error, what: string) -> string {
	next := "A newer Lurker may fix it." if err == .Api_Changed || err == .Bad_Json else "Press R to try again."
	return fmt.tprintf("Couldn't load %s: %s. %s", what, failure_reason(err), next)
}

// The error for a GraphQL error message: a query Twitch's schema no longer
// accepts, or a problem on Twitch's side (a timeout, say) that may pass.
graphql_error :: proc(message: string) -> Twitch_Error {
	log.warnf("GraphQL error: %s", message)
	changed := []string{"Cannot query field", "Unknown argument", "Unknown type", "is not defined", "of required type", "Expected type", "PersistedQueryNotFound"}
	for c in changed {
		if strings.contains(message, c) {
			return .Api_Changed
		}
	}
	return .Bad_Status
}

parse_token_response :: proc(body: []byte) -> (token: string, err: Twitch_Error) {
	Token_Response :: struct {
		access_token: string,
	}
	r: Token_Response
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil || r.access_token == "" {
		return "", .Bad_Json
	}
	return strings.clone(r.access_token), .None
}

// A POST of JSON to the Helix API, which answers 2xx when it's done.
helix_post :: proc(client_id, token, path, body: string) -> Twitch_Error {
	headers := []string {
		strings.concatenate({"Client-Id: ", client_id}, context.temp_allocator),
		strings.concatenate({"Authorization: Bearer ", token}, context.temp_allocator),
		"Content-Type: application/json",
	}
	url := strings.concatenate({HELIX_URL, path}, context.temp_allocator)
	res, ok := http_request(url, headers, post_body = body, allocator = context.temp_allocator)
	if !ok {
		return .Request_Failed
	}
	switch res.status {
	case 200 ..= 299:
		return .None
	case 401:
		return .Unauthorized
	case:
		log.warnf("POST %s returned %d: %s", path, res.status, strings.trim_space(string(res.body)))
		return .Bad_Status
	}
}

// A GET from the Helix API. The body is allocated with the temp allocator.
helix_get :: proc(client_id, token, path: string) -> (body: []byte, err: Twitch_Error) {
	headers := []string {
		strings.concatenate({"Client-Id: ", client_id}, context.temp_allocator),
		strings.concatenate({"Authorization: Bearer ", token}, context.temp_allocator),
	}
	url := strings.concatenate({HELIX_URL, path}, context.temp_allocator)
	res, ok := http_request(url, headers, allocator = context.temp_allocator)
	if !ok {
		return nil, .Request_Failed
	}
	switch res.status {
	case 200:
		return res.body, .None
	case 401:
		return nil, .Unauthorized
	case:
		log.warnf("GET %s returned %d: %s", path, res.status, strings.trim_space(string(res.body)))
		return nil, .Bad_Status
	}
}

// Returns the channels in `logins` that are live. Everything is allocated with the
// temp allocator.
get_live_streams :: proc(client_id, token: string, logins: []string) -> (streams: []Stream, err: Twitch_Error) {
	all := make([dynamic]Stream, context.temp_allocator)
	for start := 0; start < len(logins); start += MAX_LOGINS_PER_REQUEST {
		batch := logins[start:min(start + MAX_LOGINS_PER_REQUEST, len(logins))]
		body := helix_get(client_id, token, streams_path(batch)) or_return
		append(&all, ..parse_streams_response(body) or_return)
	}
	return all[:], .None
}

streams_path :: proc(logins: []string) -> string {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, "/streams?first=100")
	for login in logins {
		strings.write_string(&sb, "&user_login=")
		strings.write_string(&sb, login)
	}
	return strings.to_string(sb)
}

parse_streams_response :: proc(body: []byte) -> (streams: []Stream, err: Twitch_Error) {
	streams, _, err = parse_streams_page(body)
	return
}

// A page of streams and the cursor for the next page ("" on the last). Allocated
// with the temp allocator.
parse_streams_page :: proc(body: []byte) -> (streams: []Stream, cursor: string, err: Twitch_Error) {
	Streams_Response :: struct {
		data:       []Stream,
		pagination: struct {
			cursor: string,
		},
	}
	r: Streams_Response
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return nil, "", .Bad_Json
	}
	// The tags only say whether it's a rerun, so they aren't kept with it.
	Tags_Response :: struct {
		data: []struct {
			tags: []string,
		},
	}
	tags: Tags_Response
	if json.unmarshal(body, &tags, allocator = context.temp_allocator) == nil && len(tags.data) == len(r.data) {
		for &s, i in r.data {
			s.rerun = rerun_tagged(tags.data[i].tags)
		}
	}
	return r.data, r.pagination.cursor, .None
}

// Whether a stream's tags mark it as a rebroadcast. Twitch has no rerun type any
// more (every stream's is "live"), but rerun channels tag themselves: "Rerun",
// "ReRun", "Reruns" and "Replay" are the ones in use.
rerun_tagged :: proc(tags: []string) -> bool {
	for tag in tags {
		switch strings.to_lower(tag, context.temp_allocator) {
		case "rerun", "reruns", "re-run", "replay":
			return true
		}
	}
	return false
}

// The live channels a user follows, most viewers first, allocated with the temp
// allocator. Needs the user:read:follows scope.
get_followed_streams :: proc(client_id, token, user_id: string) -> (streams: []Stream, err: Twitch_Error) {
	all := make([dynamic]Stream, context.temp_allocator)
	cursor := ""
	for {
		path := fmt.tprintf("/streams/followed?user_id=%s&first=100", user_id)
		if cursor != "" {
			path = fmt.tprintf("%s&after=%s", path, cursor)
		}
		body := helix_get(client_id, token, path) or_return
		page: []Stream
		page, cursor = parse_streams_page(body) or_return
		append(&all, ..page)
		if cursor == "" || len(page) == 0 {
			return all[:], .None
		}
	}
}

// The most watched live streams on Twitch, or in one category if `game_id` isn't
// "", and only in one language if `language` isn't "": the first 100, most
// viewers first. Allocated with the temp allocator.
get_top_streams :: proc(client_id, token: string, game_id := "", language := "") -> (streams: []Stream, err: Twitch_Error) {
	path := "/streams?first=100"
	if game_id != "" {
		path = fmt.tprintf("%s&game_id=%s", path, net.percent_encode(game_id, context.temp_allocator))
	}
	if language != "" {
		path = fmt.tprintf("%s&language=%s", path, net.percent_encode(language, context.temp_allocator))
	}
	body := helix_get(client_id, token, path) or_return
	return parse_streams_response(body)
}

// A category (game), with how many are watching it.
Category :: struct {
	id:          string,
	name:        string,
	viewers:     int,
	box_art_url: string,
}

clone_category :: proc(c: Category) -> Category {
	return {
		id = strings.clone(c.id),
		name = strings.clone(c.name),
		viewers = c.viewers,
		box_art_url = strings.clone(c.box_art_url),
	}
}

destroy_category :: proc(c: Category) {
	delete(c.id)
	delete(c.name)
	delete(c.box_art_url)
}

// A POST to the GraphQL API, with `variables` for the query's $parameters (so
// nothing typed is ever spliced into the query). The body is allocated with the
// temp allocator.
gql_post :: proc(client_id, token, query: string, variables: map[string]string = nil) -> (body: []byte, err: Twitch_Error) {
	request, marshal_err := json.marshal(
		struct {
			query:     string,
			variables: map[string]string,
		}{query, variables},
		allocator = context.temp_allocator,
	)
	if marshal_err != nil {
		return nil, .Bad_Json
	}
	headers := []string {
		strings.concatenate({"Client-Id: ", client_id}, context.temp_allocator),
		"Content-Type: application/json",
		strings.concatenate({"Authorization: OAuth ", token}, context.temp_allocator),
	}
	// Signed out, some lookups still work without it.
	if token == "" {
		headers = headers[:2]
	}
	res, ok := http_request(GQL_URL, headers, post_body = string(request), allocator = context.temp_allocator)
	if !ok {
		return nil, .Request_Failed
	}
	switch res.status {
	case 200:
		return res.body, .None
	case 401:
		return nil, .Unauthorized
	case:
		log.warnf("GraphQL returned %d: %s", res.status, strings.trim_space(string(res.body)))
		return nil, .Bad_Status
	}
}

// What every category query asks for. Concatenated into queries, not formatted:
// fmt reads GraphQL's braces as its own.
@(private = "file")
category_fields :: proc() -> string {
	return fmt.tprintf("id displayName viewersCount boxArtURL(width: %d, height: %d)", BOX_ART_SIZE.x, BOX_ART_SIZE.y)
}

// A page of the most watched categories, after `after` ("" for the first page,
// which also brings the user's followed categories).
categories_query :: proc(after: string, followed := true) -> string {
	fields := category_fields()
	games := strings.concatenate(
		{" games(first: 100, after: $after) { edges { cursor node { ", fields, " } } pageInfo { hasNextPage } }"},
		context.temp_allocator,
	)
	if after != "" || !followed {
		return strings.concatenate({"query($after: Cursor) {", games, " }"}, context.temp_allocator)
	}
	return strings.concatenate(
		{"query($after: Cursor) { currentUser { followedGames(first: 100, type: ALL) { nodes { ", fields, " } } }", games, " }"},
		context.temp_allocator,
	)
}

// Categories, most viewers first: the user's followed ones (first page only) and a
// page of the most watched, with the cursor for the next page ("" if it's the
// last). If Twitch changed how followed categories are asked for, the top ones
// still come, with `followed_err` saying why the followed ones didn't. Allocated
// with the temp allocator.
get_categories :: proc(
	client_id, token: string,
	after := "",
) -> (
	followed, top: []Category,
	next: string,
	err: Twitch_Error,
	followed_err: Twitch_Error,
) {
	variables := make(map[string]string, context.temp_allocator)
	if after != "" {
		variables["after"] = after
	}
	body: []byte
	body, err = gql_post(client_id, token, categories_query(after), variables)
	if err != .None {
		return
	}
	followed, top, next, err = parse_categories_response(body)
	if after != "" || (err != .Api_Changed && err != .Bad_Json) {
		return
	}
	followed_err = err
	body, err = gql_post(client_id, token, categories_query(after, followed = false), variables)
	if err != .None {
		return
	}
	followed, top, next, err = parse_categories_response(body)
	return
}

parse_categories_response :: proc(body: []byte) -> (followed, top: []Category, next: string, err: Twitch_Error) {
	Response :: struct {
		data:   struct {
			currentUser: struct {
				followedGames: struct {
					nodes: []Category_Node,
				},
			},
			games:       struct {
				edges:    []struct {
					cursor: string,
					node:   Category_Node,
				},
				pageInfo: struct {
					hasNextPage: bool,
				},
			},
		},
		errors: []struct {
			message: string,
		},
	}
	r: Response
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return nil, nil, "", .Bad_Json
	}
	if len(r.errors) > 0 {
		return nil, nil, "", graphql_error(r.errors[0].message)
	}
	f := make([dynamic]Category, context.temp_allocator)
	for n in r.data.currentUser.followedGames.nodes {
		append(&f, category_from_node(n))
	}
	sort_by_viewers(f[:])
	t := make([dynamic]Category, context.temp_allocator)
	for e in r.data.games.edges {
		append(&t, category_from_node(e.node))
	}
	// Twitch's order is only roughly by viewers.
	sort_by_viewers(t[:])
	edges := r.data.games.edges
	if r.data.games.pageInfo.hasNextPage && len(edges) > 0 {
		next = edges[len(edges) - 1].cursor
	}
	return f[:], t[:], next, .None
}

// Categories whose names match `query`, best match first. Allocated with the temp
// allocator.
search_categories :: proc(client_id, token, query: string) -> (categories: []Category, err: Twitch_Error) {
	q := strings.concatenate(
		{"query($q: String!) { searchCategories(query: $q, first: ", fmt.tprint(SEARCH_RESULTS), ") { edges { node { ", category_fields(), " } } } }"},
		context.temp_allocator,
	)
	variables := make(map[string]string, context.temp_allocator)
	variables["q"] = query
	body := gql_post(client_id, token, q, variables) or_return
	return parse_category_search_response(body)
}

parse_category_search_response :: proc(body: []byte) -> (categories: []Category, err: Twitch_Error) {
	r: struct {
		data:   struct {
			searchCategories: struct {
				edges: []struct {
					node: Category_Node,
				},
			},
		},
		errors: []struct {
			message: string,
		},
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return nil, .Bad_Json
	}
	if len(r.errors) > 0 {
		return nil, graphql_error(r.errors[0].message)
	}
	found := make([dynamic]Category, context.temp_allocator)
	for e in r.data.searchCategories.edges {
		append(&found, category_from_node(e.node))
	}
	return found[:], .None
}

// A category as GraphQL describes it. A category nobody is watching has a null
// viewersCount, read as 0.
@(private = "file")
Category_Node :: struct {
	id:           string,
	displayName:  string,
	viewersCount: int,
	boxArtURL:    string,
}

@(private = "file")
category_from_node :: proc(n: Category_Node) -> Category {
	return {id = n.id, name = n.displayName, viewers = n.viewersCount, box_art_url = n.boxArtURL}
}

sort_by_viewers :: proc(categories: []Category) {
	slice.stable_sort_by(categories, proc(a, b: Category) -> bool {return a.viewers > b.viewers})
}

// A channel found by searching: live or not.
Channel :: struct {
	id:                string,
	broadcaster_login: string,
	display_name:      string,
	game_name:         string,
	title:             string,
	is_live:           bool,
	// The channel's profile picture.
	thumbnail_url:     string,
	// Not from Helix: whether the user follows it (looked up with get_follows),
	// and whether following or unfollowing it is under way.
	follow:            Follow_State,
	follow_pending:    bool,
}

clone_channel :: proc(c: Channel) -> Channel {
	return {
		id = strings.clone(c.id),
		broadcaster_login = strings.clone(c.broadcaster_login),
		display_name = strings.clone(c.display_name),
		game_name = strings.clone(c.game_name),
		title = strings.clone(c.title),
		is_live = c.is_live,
		thumbnail_url = strings.clone(c.thumbnail_url),
		follow = c.follow,
		follow_pending = c.follow_pending,
	}
}

destroy_channel :: proc(c: Channel) {
	delete(c.id)
	delete(c.broadcaster_login)
	delete(c.display_name)
	delete(c.game_name)
	delete(c.title)
	delete(c.thumbnail_url)
}

// Channels whose names match `query`, as Twitch ranks them (live ones tend to come
// first). Allocated with the temp allocator.
search_channels :: proc(client_id, token, query: string) -> (channels: []Channel, err: Twitch_Error) {
	path := fmt.tprintf("/search/channels?first=%d&query=%s", SEARCH_RESULTS, net.percent_encode(query, context.temp_allocator))
	body := helix_get(client_id, token, path) or_return
	return parse_channels_response(body)
}

parse_channels_response :: proc(body: []byte) -> (channels: []Channel, err: Twitch_Error) {
	r: struct {
		data: []Channel,
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return nil, .Bad_Json
	}
	return r.data, .None
}

// Whether the signed-in user follows `login`, and the channel's user ID, which
// set_follow needs. Helix can't follow or unfollow, so this and set_follow use
// GraphQL.
get_follow :: proc(client_id, token, login: string) -> (user_id: string, following: bool, err: Twitch_Error) {
	variables := make(map[string]string, context.temp_allocator)
	variables["login"] = login
	body := gql_post(client_id, token, "query($login: String!) { user(login: $login) { id self { follower { followedAt } } } }", variables) or_return
	return parse_follow_response(body)
}

parse_follow_response :: proc(body: []byte) -> (user_id: string, following: bool, err: Twitch_Error) {
	r: struct {
		data:   struct {
			user: Maybe(struct {
				id:   string,
				self: struct {
					follower: Maybe(struct {
						followedAt: string,
					}),
				},
			}),
		},
		errors: []struct {
			message: string,
		},
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return "", false, .Bad_Json
	}
	if len(r.errors) > 0 {
		return "", false, graphql_error(r.errors[0].message)
	}
	user, found := r.data.user.?
	if !found {
		return "", false, .Bad_Status
	}
	_, following = user.self.follower.?
	return user.id, following, .None
}

// Which of the channels with user IDs `ids` the signed-in user follows, in one
// request. Allocated with the temp allocator.
get_follows :: proc(client_id, token: string, ids: []string) -> (followed: map[string]bool, err: Twitch_Error) {
	// The IDs go into the query itself (variables here are strings only), so only
	// numeric ones are sent.
	list := make([dynamic]string, context.temp_allocator)
	for id in ids {
		if id != "" && strings.trim_left(id, "0123456789") == "" {
			append(&list, fmt.tprintf("\"%s\"", id))
		}
	}
	if len(list) == 0 {
		return make(map[string]bool, context.temp_allocator), .None
	}
	query := strings.concatenate(
		{"query { users(ids: [", strings.join(list[:], ",", context.temp_allocator), "]) { id self { follower { followedAt } } } }"},
		context.temp_allocator,
	)
	body := gql_post(client_id, token, query) or_return
	return parse_follows_response(body)
}

parse_follows_response :: proc(body: []byte) -> (followed: map[string]bool, err: Twitch_Error) {
	r: struct {
		data:   struct {
			users: []Maybe(struct {
				id:   string,
				self: struct {
					follower: Maybe(struct {
						followedAt: string,
					}),
				},
			}),
		},
		errors: []struct {
			message: string,
		},
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return nil, .Bad_Json
	}
	if len(r.errors) > 0 {
		return nil, graphql_error(r.errors[0].message)
	}
	followed = make(map[string]bool, context.temp_allocator)
	for maybe_user in r.data.users {
		// A banned or deleted channel is null.
		user := maybe_user.? or_continue
		_, followed[user.id] = user.self.follower.?
	}
	return followed, .None
}

// Follows or unfollows the channel with user ID `user_id`.
set_follow :: proc(client_id, token, user_id: string, follow: bool) -> Twitch_Error {
	variables := make(map[string]string, context.temp_allocator)
	variables["id"] = user_id
	query :=
		"mutation($id: ID!) { followUser(input: {targetID: $id, disableNotifications: false}) { error { code } } }" if follow else "mutation($id: ID!) { unfollowUser(input: {targetID: $id}) { follow { followedAt } } }"
	body := gql_post(client_id, token, query, variables) or_return
	return parse_set_follow_response(body)
}

parse_set_follow_response :: proc(body: []byte) -> Twitch_Error {
	r: struct {
		data:   struct {
			followUser: struct {
				error: Maybe(struct {
					code: string,
				}),
			},
		},
		errors: []struct {
			message: string,
		},
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return .Bad_Json
	}
	if len(r.errors) > 0 {
		return graphql_error(r.errors[0].message)
	}
	if e, failed := r.data.followUser.error.?; failed {
		log.warnf("following failed: %s", e.code)
		return .Bad_Status
	}
	return .None
}

// Whether the signed-in user follows a channel and a category, with their IDs,
// which following or unfollowing them needs. Unknown for one not asked about.
Card_Follows :: struct {
	user_id:  string,
	channel:  Follow_State,
	game_id:  string,
	category: Follow_State,
}

// Whether the signed-in user follows channel `login` and category `game` (either
// may be ""), in one request, for the browse screen's right-click menu. Allocated
// with the temp allocator.
get_card_follows :: proc(client_id, token, login, game: string) -> (f: Card_Follows, err: Twitch_Error) {
	variables := make(map[string]string, context.temp_allocator)
	params := make([dynamic]string, context.temp_allocator)
	fields := make([dynamic]string, context.temp_allocator)
	if login != "" {
		variables["login"] = login
		append(&params, "$login: String!")
		append(&fields, "user(login: $login) { id self { follower { followedAt } } }")
	}
	if game != "" {
		variables["game"] = game
		append(&params, "$game: String!")
		append(&fields, "game(name: $game) { id self { follow { followedAt } } }")
	}
	if len(fields) == 0 {
		return {}, .None
	}
	query := strings.concatenate(
		{
			"query(",
			strings.join(params[:], ", ", context.temp_allocator),
			") { ",
			strings.join(fields[:], " ", context.temp_allocator),
			" }",
		},
		context.temp_allocator,
	)
	body := gql_post(client_id, token, query, variables) or_return
	return parse_card_follows_response(body)
}

parse_card_follows_response :: proc(body: []byte) -> (f: Card_Follows, err: Twitch_Error) {
	Followed :: struct {
		followedAt: string,
	}
	r: struct {
		data:   struct {
			user: Maybe(struct {
				id:   string,
				self: Maybe(struct {
					follower: Maybe(Followed),
				}),
			}),
			game: Maybe(struct {
				id:   string,
				self: Maybe(struct {
					follow: Maybe(Followed),
				}),
			}),
		},
		errors: Graphql_Errors,
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return {}, .Bad_Json
	}
	check_errors(r.errors) or_return
	if user, ok := r.data.user.?; ok {
		if self, has_self := user.self.?; has_self {
			f.user_id = user.id
			_, following := self.follower.?
			f.channel = .Following if following else .Not_Following
		}
	}
	if game, ok := r.data.game.?; ok {
		if self, has_self := game.self.?; has_self {
			f.game_id = game.id
			_, following := self.follow.?
			f.category = .Following if following else .Not_Following
		}
	}
	return f, .None
}

// Follows or unfollows the category with ID `game_id`.
set_category_follow :: proc(client_id, token, game_id: string, follow: bool) -> Twitch_Error {
	variables := make(map[string]string, context.temp_allocator)
	variables["id"] = game_id
	query :=
		"mutation($id: ID!) { followGame(input: {gameID: $id}) { game { id } error { code } } }" if follow else "mutation($id: ID!) { unfollowGame(input: {gameID: $id}) { __typename } }"
	body := gql_post(client_id, token, query, variables) or_return
	r: struct {
		data:   struct {
			followGame: Maybe(struct {
				error: Maybe(struct {
					code: string,
				}),
			}),
		},
		errors: Graphql_Errors,
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return .Bad_Json
	}
	check_errors(r.errors) or_return
	if payload, ok := r.data.followGame.?; ok {
		if e, failed := payload.error.?; failed {
			log.warnf("following the category failed: %s", e.code)
			return .Bad_Status
		}
	}
	return .None
}

// An emote the signed-in user can use in chat, as GraphQL describes it: its
// name, ID, type ("SUBSCRIPTIONS", "FOLLOWER", "GLOBALS", ...) and channel. An
// alias is another way of typing a smiley (":-)" for ":)"), left out of lists.
Twitch_User_Emote :: struct {
	token: string,
	id:    string,
	type:  string,
	owner: string,
	alias: bool,
}

// The emotes the signed-in user can use: global ones, and those from their
// subscriptions, follows and the like. Helix needs a scope the sign-in doesn't
// ask for, so this uses GraphQL. Allocated with the temp allocator.
get_user_emotes :: proc(client_id, token: string) -> (emotes: []Twitch_User_Emote, err: Twitch_Error) {
	body := gql_post(
		client_id,
		token,
		`query { currentUser { emoteSets { owner { login } emotes { id token type } } } smilies: emoteSet(id: "0") { emotes { id token } } }`,
	) or_return
	return parse_user_emotes_response(body)
}

parse_user_emotes_response :: proc(body: []byte) -> (emotes: []Twitch_User_Emote, err: Twitch_Error) {
	r: struct {
		data:   struct {
			smilies:     Maybe(struct {
				emotes: []struct {
					id:    string,
					token: string,
				},
			}),
			currentUser: Maybe(struct {
				emoteSets: []struct {
					owner:  Maybe(struct {
						login: string,
					}),
					emotes: []struct {
						id:    string,
						token: string,
						type:  string,
					},
				},
			}),
		},
		errors: []struct {
			message: string,
		},
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return nil, .Bad_Json
	}
	if len(r.errors) > 0 {
		return nil, graphql_error(r.errors[0].message)
	}
	user, found := r.data.currentUser.?
	if !found {
		return nil, .Unauthorized
	}
	list := make([dynamic]Twitch_User_Emote, context.temp_allocator)
	// The old smilies, like ":)", are named by patterns ("\:-?\)") here: typing
	// the pattern wouldn't send them. The global set names each way of typing one.
	smiley_ids := make(map[string]bool, context.temp_allocator)
	for set in user.emoteSets {
		owner := ""
		if o, has_owner := set.owner.?; has_owner {
			owner = o.login
		}
		for e in set.emotes {
			if strings.contains_rune(e.token, '\\') {
				smiley_ids[e.id] = true
				continue
			}
			if e.token != "" {
				append(&list, Twitch_User_Emote{e.token, e.id, e.type, owner, false})
			}
		}
	}
	if smilies, has_smilies := r.data.smilies.?; has_smilies {
		for e in smilies.emotes {
			if e.token != "" && !is_word_token(e.token) {
				append(&list, Twitch_User_Emote{e.token, e.id, "SMILIES", "", !smiley_ids[e.id]})
			}
		}
	}
	return list[:], .None
}

// Whether an emote's name is a word, as all but the smilies are.
@(private = "file")
is_word_token :: proc(token: string) -> bool {
	for c in token {
		if !(c == '_' || c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			return false
		}
	}
	return true
}

// The logins of every channel the user follows, from Helix (GraphQL's list of
// follows is refused). Allocated with the temp allocator.
get_followed_logins :: proc(client_id, token, user_id: string) -> (logins: []string, err: Twitch_Error) {
	all := make([dynamic]string, context.temp_allocator)
	cursor := ""
	for {
		path := fmt.tprintf("/channels/followed?user_id=%s&first=100", user_id)
		if cursor != "" {
			path = fmt.tprintf("%s&after=%s", path, cursor)
		}
		body := helix_get(client_id, token, path) or_return
		page: []string
		page, cursor = parse_followed_logins_page(body) or_return
		append(&all, ..page)
		if cursor == "" || len(page) == 0 {
			return all[:], .None
		}
	}
}

parse_followed_logins_page :: proc(body: []byte) -> (logins: []string, cursor: string, err: Twitch_Error) {
	r: struct {
		data:       []struct {
			broadcaster_login: string,
		},
		pagination: struct {
			cursor: string,
		},
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return nil, "", .Bad_Json
	}
	list := make([]string, len(r.data), context.temp_allocator)
	for d, i in r.data {
		list[i] = d.broadcaster_login
	}
	return list, r.pagination.cursor, .None
}

// A channel the user follows, live or not, and when it last streamed.
Followed_Channel :: struct {
	login:        string,
	display_name: string,
	avatar_url:   string,
	live:         bool,
	// RFC 3339 ("" if it never has), and what it streamed.
	last_live:    string,
	last_game:    string,
}

clone_followed_channel :: proc(c: Followed_Channel) -> Followed_Channel {
	return {
		login = strings.clone(c.login),
		display_name = strings.clone(c.display_name),
		avatar_url = strings.clone(c.avatar_url),
		live = c.live,
		last_live = strings.clone(c.last_live),
		last_game = strings.clone(c.last_game),
	}
}

destroy_followed_channel :: proc(c: Followed_Channel) {
	delete(c.login)
	delete(c.display_name)
	delete(c.avatar_url)
	delete(c.last_live)
	delete(c.last_game)
}

// How many channels one GraphQL lookup asks about.
CHANNEL_STATUS_BATCH :: 100

// Whether each of `logins` is live, and when it last was, from GraphQL in
// batches. Unknown or banned channels are left out. Allocated with the temp
// allocator.
get_channel_status :: proc(client_id, token: string, logins: []string) -> (channels: []Followed_Channel, err: Twitch_Error) {
	all := make([dynamic]Followed_Channel, context.temp_allocator)
	for start := 0; start < len(logins); start += CHANNEL_STATUS_BATCH {
		batch := logins[start:min(start + CHANNEL_STATUS_BATCH, len(logins))]
		// Logins go into the query itself (variables here are strings only), so
		// only valid ones are sent.
		quoted := make([dynamic]string, context.temp_allocator)
		for login in batch {
			if valid_login(login) {
				append(&quoted, fmt.tprintf("\"%s\"", login))
			}
		}
		if len(quoted) == 0 {
			continue
		}
		query := strings.concatenate(
			{
				"query { users(logins: [",
				strings.join(quoted[:], ",", context.temp_allocator),
				"]) { login displayName profileImageURL(width: 70) stream { id } lastBroadcast { startedAt game { displayName } } } }",
			},
			context.temp_allocator,
		)
		body := gql_post(client_id, token, query) or_return
		page := parse_channel_status_response(body) or_return
		append(&all, ..page)
	}
	return all[:], .None
}

parse_channel_status_response :: proc(body: []byte) -> (channels: []Followed_Channel, err: Twitch_Error) {
	r: struct {
		data:   struct {
			users: []Maybe(struct {
				login:           string,
				displayName:     string,
				profileImageURL: string,
				stream:          Maybe(struct {
					id: string,
				}),
				lastBroadcast:   Maybe(struct {
					startedAt: string,
					game:      Maybe(struct {
						displayName: string,
					}),
				}),
			}),
		},
		errors: []struct {
			message: string,
		},
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return nil, .Bad_Json
	}
	if len(r.errors) > 0 {
		return nil, graphql_error(r.errors[0].message)
	}
	list := make([dynamic]Followed_Channel, context.temp_allocator)
	for maybe_user in r.data.users {
		u := maybe_user.? or_continue
		c := Followed_Channel {
			login        = u.login,
			display_name = u.displayName,
			avatar_url   = u.profileImageURL,
		}
		_, c.live = u.stream.?
		if last, has_last := u.lastBroadcast.?; has_last {
			c.last_live = last.startedAt
			if game, has_game := last.game.?; has_game {
				c.last_game = game.displayName
			}
		}
		append(&list, c)
	}
	return list[:], .None
}

// The kinds of video a channel has: past broadcasts, highlights and uploads
// (all videos to Twitch), and clips.
Video_Kind :: enum {
	Broadcast,
	Highlight,
	Upload,
	Clip,
}

// GraphQL's name for each kind of video (clips are asked for separately).
@(rodata)
VIDEO_TYPES := [Video_Kind]string {
	.Broadcast = "ARCHIVE",
	.Highlight = "HIGHLIGHT",
	.Upload    = "UPLOAD",
	.Clip      = "",
}

// A video or clip.
Vod :: struct {
	kind:              Video_Kind,
	// The video's ID, or the clip's slug.
	id:                string,
	title:             string,
	game:              string,
	// RFC 3339.
	created_at:        string,
	length:            int,
	views:             int,
	thumbnail_url:     string,
	// The storyboard of preview frames (broadcasts), for the seek bar.
	seek_previews_url: string,
	// A broadcast that's still live.
	recording:         bool,
	// The channel it's from.
	login:             string,
	channel_name:      string,
	// For a clip: the broadcast it was cut from ("" if that's gone), and where in
	// it the clip starts, in seconds.
	source_id:         string,
	source_offset:     int,
}

clone_vod :: proc(v: Vod) -> Vod {
	c := v
	c.id = strings.clone(v.id)
	c.title = strings.clone(v.title)
	c.game = strings.clone(v.game)
	c.created_at = strings.clone(v.created_at)
	c.thumbnail_url = strings.clone(v.thumbnail_url)
	c.seek_previews_url = strings.clone(v.seek_previews_url)
	c.login = strings.clone(v.login)
	c.channel_name = strings.clone(v.channel_name)
	c.source_id = strings.clone(v.source_id)
	return c
}

destroy_vod :: proc(v: Vod) {
	delete(v.id)
	delete(v.title)
	delete(v.game)
	delete(v.created_at)
	delete(v.thumbnail_url)
	delete(v.seek_previews_url)
	delete(v.login)
	delete(v.channel_name)
	delete(v.source_id)
}

// How many videos one request lists.
VIDEOS_PAGE :: 30
// The size of the thumbnails asked for: cards show them at about this size.
VIDEO_THUMBNAIL_SIZE :: [2]int{440, 248}

@(private = "file")
video_fields :: proc() -> string {
	return fmt.tprintf(
		"id title lengthSeconds createdAt viewCount status broadcastType previewThumbnailURL(width: %d, height: %d) seekPreviewsURL game {{ displayName }} owner {{ login displayName }}",
		VIDEO_THUMBNAIL_SIZE.x,
		VIDEO_THUMBNAIL_SIZE.y,
	)
}

CLIP_FIELDS :: "slug title durationSeconds viewCount createdAt thumbnailURL game { displayName } broadcaster { login displayName } video { id } videoOffsetSeconds"

// GraphQL's video, as asked for by video_fields.
@(private = "file")
Video_Node :: struct {
	id:                  string,
	title:               string,
	lengthSeconds:       int,
	createdAt:           string,
	viewCount:           int,
	status:              string,
	broadcastType:       string,
	previewThumbnailURL: string,
	seekPreviewsURL:     string,
	game:                Maybe(struct {
		displayName: string,
	}),
	owner:               Maybe(struct {
		login:       string,
		displayName: string,
	}),
}

@(private = "file")
Clip_Node :: struct {
	slug:            string,
	title:           string,
	durationSeconds: int,
	viewCount:       int,
	createdAt:       string,
	thumbnailURL:    string,
	game:            Maybe(struct {
		displayName: string,
	}),
	broadcaster:     Maybe(struct {
		login:       string,
		displayName: string,
	}),
	// The broadcast it was cut from, if that still exists, and where in it.
	video:              Maybe(struct {
		id: string,
	}),
	videoOffsetSeconds: int,
}

// Points into `n`, apart from a live broadcast's thumbnail address (temp allocator).
@(private = "file")
vod_from_node :: proc(n: Video_Node) -> Vod {
	v := Vod {
		id                = n.id,
		title             = n.title,
		created_at        = n.createdAt,
		length            = n.lengthSeconds,
		views             = n.viewCount,
		thumbnail_url     = n.previewThumbnailURL,
		seek_previews_url = n.seekPreviewsURL,
		recording         = n.status == "RECORDING",
	}
	switch n.broadcastType {
	case "HIGHLIGHT":
		v.kind = .Highlight
	case "UPLOAD":
		v.kind = .Upload
	}
	if game, ok := n.game.?; ok {
		v.game = game.displayName
	}
	if owner, ok := n.owner.?; ok {
		v.login, v.channel_name = owner.login, owner.displayName
	}
	// Twitch has no thumbnail for a broadcast until it's over, just a blank
	// "processing" one: show the stream as it is now, like its live card. A new
	// query string gets the current frame, not one cached earlier.
	if v.recording && v.login != "" {
		v.thumbnail_url = fmt.tprintf(
			"https://static-cdn.jtvnw.net/previews-ttv/live_user_%s-%dx%d.jpg?r=%d",
			v.login,
			VIDEO_THUMBNAIL_SIZE.x,
			VIDEO_THUMBNAIL_SIZE.y,
			time.to_unix_seconds(time.now()),
		)
	}
	return v
}

// Points into `n`, apart from the thumbnail address (temp allocator).
@(private = "file")
vod_from_clip :: proc(n: Clip_Node) -> Vod {
	v := Vod {
		kind       = .Clip,
		id         = n.slug,
		title      = n.title,
		created_at = n.createdAt,
		length     = n.durationSeconds,
		views      = n.viewCount,
		// Twitch gives the full size; a smaller one is there by name.
		thumbnail_url = clip_thumbnail(n.thumbnailURL),
	}
	if game, ok := n.game.?; ok {
		v.game = game.displayName
	}
	if b, ok := n.broadcaster.?; ok {
		v.login, v.channel_name = b.login, b.displayName
	}
	if source, ok := n.video.?; ok {
		v.source_id, v.source_offset = source.id, n.videoOffsetSeconds
	}
	return v
}

// A clip thumbnail's address at 480x272 rather than 1920x1080. Allocated with the
// temp allocator.
clip_thumbnail :: proc(url: string) -> string {
	small, _ := strings.replace(url, "-1920x1080.", "-480x272.", 1, context.temp_allocator)
	return small
}

@(private = "file")
Graphql_Errors :: []struct {
	message: string,
}

@(private = "file")
check_errors :: proc(errors: Graphql_Errors) -> Twitch_Error {
	if len(errors) > 0 {
		return graphql_error(errors[0].message)
	}
	return .None
}

// How far back clips are listed from (most viewed first; Twitch refuses to list
// them newest first), as GraphQL names it, and as the Videos page shows it.
Clip_Period :: enum {
	All_Time,
	Last_Month,
	Last_Week,
	Last_Day,
}

@(rodata)
CLIP_PERIOD_NAMES := [Clip_Period]string {
	.All_Time   = "ALL_TIME",
	.Last_Month = "LAST_MONTH",
	.Last_Week  = "LAST_WEEK",
	.Last_Day   = "LAST_DAY",
}

@(rodata)
CLIP_PERIOD_LABELS := [Clip_Period]string {
	.All_Time   = "All time",
	.Last_Month = "Last 30 days",
	.Last_Week  = "Last 7 days",
	.Last_Day   = "Last 24 hours",
}

// A page of `login`'s videos of one kind, newest first (clips: the most viewed in
// `period`), after `cursor` ("" for the first). `next` is the cursor for the page
// after, or "" at the end. Allocated with the temp allocator.
get_channel_videos :: proc(
	client_id, token, login: string,
	kind: Video_Kind,
	cursor := "",
	period := Clip_Period.All_Time,
) -> (
	videos: []Vod,
	next: string,
	err: Twitch_Error,
) {
	variables := make(map[string]string, context.temp_allocator)
	variables["login"] = login
	if cursor != "" {
		variables["cursor"] = cursor
	}
	list: string
	if kind == .Clip {
		list = fmt.tprintf(
			"clips(first: %d, after: $cursor, criteria: {{ period: %s, sort: VIEWS_DESC }}) {{ edges {{ cursor node {{ %s }} }} pageInfo {{ hasNextPage }} }}",
			VIDEOS_PAGE,
			CLIP_PERIOD_NAMES[period],
			CLIP_FIELDS,
		)
	} else {
		list = fmt.tprintf(
			"videos(first: %d, after: $cursor, type: %s, sort: TIME) {{ edges {{ cursor node {{ %s }} }} pageInfo {{ hasNextPage }} }}",
			VIDEOS_PAGE,
			VIDEO_TYPES[kind],
			video_fields(),
		)
	}
	query := strings.concatenate({"query($login: String!, $cursor: Cursor) { user(login: $login) { ", list, " } }"}, context.temp_allocator)
	body := gql_post(client_id, token, query, variables) or_return
	return parse_channel_videos_response(body, kind)
}

parse_channel_videos_response :: proc(body: []byte, kind: Video_Kind) -> (videos: []Vod, next: string, err: Twitch_Error) {
	Page :: struct($T: typeid) {
		edges:    []struct {
			cursor: string,
			node:   T,
		},
		pageInfo: struct {
			hasNextPage: bool,
		},
	}
	r: struct {
		data:   struct {
			user: Maybe(struct {
				videos: Maybe(Page(Video_Node)),
				clips:  Maybe(Page(Clip_Node)),
			}),
		},
		errors: Graphql_Errors,
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return nil, "", .Bad_Json
	}
	check_errors(r.errors) or_return
	user, has_user := r.data.user.?
	if !has_user {
		return nil, "", .None
	}
	list := make([dynamic]Vod, context.temp_allocator)
	if kind == .Clip {
		page := user.clips.? or_else {}
		for e in page.edges {
			append(&list, vod_from_clip(e.node))
		}
		if page.pageInfo.hasNextPage && len(page.edges) > 0 {
			next = page.edges[len(page.edges) - 1].cursor
		}
	} else {
		page := user.videos.? or_else {}
		for e in page.edges {
			append(&list, vod_from_node(e.node))
		}
		if page.pageInfo.hasNextPage && len(page.edges) > 0 {
			next = page.edges[len(page.edges) - 1].cursor
		}
	}
	return list[:], next, .None
}

// `login`'s most recent past broadcast, if it has one: the one still recording
// if they're live. Allocated with the temp allocator.
get_latest_vod :: proc(client_id, token, login: string) -> (vod: Vod, found: bool, err: Twitch_Error) {
	videos, _ := get_channel_videos(client_id, token, login, .Broadcast) or_return
	if len(videos) == 0 {
		return {}, false, .None
	}
	return videos[0], true, .None
}

// The video with ID `id`, for twitch.tv/videos links. Allocated with the temp
// allocator.
get_video :: proc(client_id, token, id: string) -> (vod: Vod, found: bool, err: Twitch_Error) {
	variables := make(map[string]string, context.temp_allocator)
	variables["id"] = id
	query := strings.concatenate({"query($id: ID!) { video(id: $id) { ", video_fields(), " } }"}, context.temp_allocator)
	body := gql_post(client_id, token, query, variables) or_return
	r: struct {
		data:   struct {
			video: Maybe(Video_Node),
		},
		errors: Graphql_Errors,
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return {}, false, .Bad_Json
	}
	check_errors(r.errors) or_return
	node, has_node := r.data.video.?
	if !has_node {
		return {}, false, .None
	}
	return vod_from_node(node), true, .None
}

// The clip with slug `slug`, for clip links. Allocated with the temp allocator.
get_clip :: proc(client_id, token, slug: string) -> (vod: Vod, found: bool, err: Twitch_Error) {
	variables := make(map[string]string, context.temp_allocator)
	variables["slug"] = slug
	query := strings.concatenate({"query($slug: ID!) { clip(slug: $slug) { ", CLIP_FIELDS, " } }"}, context.temp_allocator)
	body := gql_post(client_id, token, query, variables) or_return
	r: struct {
		data:   struct {
			clip: Maybe(Clip_Node),
		},
		errors: Graphql_Errors,
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return {}, false, .Bad_Json
	}
	check_errors(r.errors) or_return
	node, has_node := r.data.clip.?
	if !has_node {
		return {}, false, .None
	}
	return vod_from_clip(node), true, .None
}

// A part of a past broadcast, in milliseconds from its start: one game, usually.
Chapter :: struct {
	start:  int,
	length: int,
	title:  string,
}

// The chapters of video `id`, in order; none if Twitch has none for it.
// Allocated with the temp allocator.
get_chapters :: proc(client_id, token, id: string) -> (chapters: []Chapter, err: Twitch_Error) {
	variables := make(map[string]string, context.temp_allocator)
	variables["id"] = id
	body := gql_post(
		client_id,
		token,
		"query($id: ID!) { video(id: $id) { moments(first: 100, momentRequestType: VIDEO_CHAPTER_MARKERS) { edges { node { positionMilliseconds durationMilliseconds description } } } } }",
		variables,
	) or_return
	return parse_chapters_response(body)
}

parse_chapters_response :: proc(body: []byte) -> (chapters: []Chapter, err: Twitch_Error) {
	r: struct {
		data:   struct {
			video: Maybe(struct {
				moments: Maybe(struct {
					edges: []struct {
						node: struct {
							positionMilliseconds: int,
							durationMilliseconds: int,
							description:          string,
						},
					},
				}),
			}),
		},
		errors: Graphql_Errors,
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return nil, .Bad_Json
	}
	check_errors(r.errors) or_return
	video, has_video := r.data.video.?
	if !has_video {
		return nil, .None
	}
	moments := video.moments.? or_else {}
	list := make([]Chapter, len(moments.edges), context.temp_allocator)
	for e, i in moments.edges {
		list[i] = {e.node.positionMilliseconds, e.node.durationMilliseconds, e.node.description}
	}
	return list, .None
}

// The signed-in user's channel points on channel `login`: the channel's ID, the
// balance, and the ID of a bonus waiting to be claimed ("" for none). Twitch's
// site internals, not a documented API. Allocated with the temp allocator.
get_channel_points :: proc(client_id, token, login: string) -> (channel_id: string, balance: int, claim_id: string, err: Twitch_Error) {
	variables := make(map[string]string, context.temp_allocator)
	variables["login"] = login
	body := gql_post(client_id, token, "query($login: String!) { channel(name: $login) { id self { communityPoints { balance availableClaim { id } } } } }", variables) or_return
	return parse_channel_points_response(body)
}

parse_channel_points_response :: proc(body: []byte) -> (channel_id: string, balance: int, claim_id: string, err: Twitch_Error) {
	r: struct {
		data:   struct {
			channel: Maybe(struct {
				id:   string,
				self: Maybe(struct {
					communityPoints: Maybe(struct {
						balance:        int,
						availableClaim: Maybe(struct {
							id: string,
						}),
					}),
				}),
			}),
		},
		errors: Graphql_Errors,
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return "", 0, "", .Bad_Json
	}
	check_errors(r.errors) or_return
	channel, has_channel := r.data.channel.?
	if !has_channel {
		return "", 0, "", .None
	}
	self := channel.self.? or_else {}
	points, has_points := self.communityPoints.?
	if !has_points {
		// Signed out, or the channel has no channel points.
		return channel.id, 0, "", .None
	}
	claim := points.availableClaim.? or_else {}
	return channel.id, points.balance, claim.id, .None
}

// Claims bonus `claim_id` on channel `channel_id` for the signed-in user;
// returns the balance after.
claim_channel_points :: proc(client_id, token, channel_id, claim_id: string) -> (balance: int, err: Twitch_Error) {
	variables := make(map[string]string, context.temp_allocator)
	variables["channel"] = channel_id
	variables["claim"] = claim_id
	query := "mutation($channel: ID!, $claim: ID!) { claimCommunityPoints(input: {channelID: $channel, claimID: $claim}) { currentPoints error { code } } }"
	body := gql_post(client_id, token, query, variables) or_return
	r: struct {
		data:   struct {
			claimCommunityPoints: Maybe(struct {
				currentPoints: int,
				error:         Maybe(struct {
					code: string,
				}),
			}),
		},
		errors: Graphql_Errors,
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return 0, .Bad_Json
	}
	check_errors(r.errors) or_return
	result, ok := r.data.claimCommunityPoints.?
	if !ok {
		return 0, .Bad_Json
	}
	if e, failed := result.error.?; failed {
		log.warnf("claiming channel points failed: %s", e.code)
		return 0, .Bad_Status
	}
	return result.currentPoints, .None
}

// A drop finished but not yet claimed: its instance (what claiming takes) and
// name, and its game's. Allocated with the temp allocator.
Finished_Drop :: struct {
	instance_id, name, game: string,
}

// The signed-in user's drops that are finished and waiting to be claimed, from
// their campaigns in progress, leaving out campaigns that need a game account
// linked first: claiming those fails. Twitch's site internals, not a documented
// API.
get_finished_drops :: proc(client_id, token: string) -> (drops: []Finished_Drop, err: Twitch_Error) {
	body := gql_post(client_id, token, "query { currentUser { inventory { dropCampaignsInProgress { self { isAccountConnected } game { name } timeBasedDrops { name self { dropInstanceID isClaimed } } } } } }") or_return
	return parse_finished_drops_response(body)
}

parse_finished_drops_response :: proc(body: []byte) -> (drops: []Finished_Drop, err: Twitch_Error) {
	r: struct {
		data:   struct {
			smilies:     Maybe(struct {
				emotes: []struct {
					id:    string,
					token: string,
				},
			}),
			currentUser: Maybe(struct {
				inventory: Maybe(struct {
					dropCampaignsInProgress: []struct {
						self:           Maybe(struct {
							isAccountConnected: bool,
						}),
						game:           Maybe(struct {
							name: string,
						}),
						timeBasedDrops: []struct {
							name: string,
							self: Maybe(struct {
								dropInstanceID: Maybe(string),
								isClaimed:      bool,
							}),
						},
					},
				}),
			}),
		},
		errors: Graphql_Errors,
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return nil, .Bad_Json
	}
	check_errors(r.errors) or_return
	user, has_user := r.data.currentUser.?
	if !has_user {
		return nil, .None
	}
	inventory := user.inventory.? or_else {}
	list := make([dynamic]Finished_Drop, context.temp_allocator)
	for c in inventory.dropCampaignsInProgress {
		if campaign, ok := c.self.?; ok && !campaign.isAccountConnected {
			continue
		}
		game := c.game.? or_else {}
		for d in c.timeBasedDrops {
			self := d.self.? or_else {}
			if id, finished := self.dropInstanceID.?; finished && id != "" && !self.isClaimed {
				append(&list, Finished_Drop{id, d.name, game.name})
			}
		}
	}
	return list[:], .None
}

// Claims finished drop `instance_id` for the signed-in user. Twitch can answer
// without an error yet not claim it (an account not linked, say): only status
// ELIGIBLE_FOR_ALL is a claim.
claim_drop :: proc(client_id, token, instance_id: string) -> Twitch_Error {
	variables := make(map[string]string, context.temp_allocator)
	variables["id"] = instance_id
	query := "mutation($id: ID!) { claimDropRewards(input: {dropInstanceID: $id}) { status } }"
	body := gql_post(client_id, token, query, variables) or_return
	r: struct {
		data:   struct {
			claimDropRewards: Maybe(struct {
				status: string,
			}),
		},
		errors: Graphql_Errors,
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return .Bad_Json
	}
	if len(r.errors) > 0 {
		log.warnf("claiming a drop failed: %s", r.errors[0].message)
	}
	check_errors(r.errors) or_return
	result, ok := r.data.claimDropRewards.?
	if !ok {
		return .Bad_Json
	}
	if result.status != "ELIGIBLE_FOR_ALL" {
		log.warnf("claiming a drop failed: %s", result.status)
		return .Bad_Status
	}
	return .None
}

// A stretch of a past broadcast with its sound muted (for copyrighted music), in
// seconds.
Muted_Segment :: struct {
	start, length: int,
}

// The muted stretches of past broadcast `id`, in order, those that touch joined
// into one. Allocated with the temp allocator.
get_muted_segments :: proc(client_id, token, id: string) -> (segments: []Muted_Segment, err: Twitch_Error) {
	variables := make(map[string]string, context.temp_allocator)
	variables["id"] = id
	body := gql_post(
		client_id,
		token,
		"query($id: ID!) { video(id: $id) { muteInfo { mutedSegmentConnection { nodes { offset duration } } } } }",
		variables,
	) or_return
	return parse_muted_segments_response(body)
}

parse_muted_segments_response :: proc(body: []byte) -> (segments: []Muted_Segment, err: Twitch_Error) {
	r: struct {
		data:   struct {
			video: Maybe(struct {
				muteInfo: Maybe(struct {
					mutedSegmentConnection: Maybe(struct {
						nodes: []struct {
							offset:   int,
							duration: int,
						},
					}),
				}),
			}),
		},
		errors: Graphql_Errors,
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return nil, .Bad_Json
	}
	check_errors(r.errors) or_return
	video, has_video := r.data.video.?
	if !has_video {
		return nil, .None
	}
	info := video.muteInfo.? or_else {}
	connection := info.mutedSegmentConnection.? or_else {}
	list := make([dynamic]Muted_Segment, context.temp_allocator)
	for n in connection.nodes {
		if n.duration <= 0 {
			continue
		}
		append(&list, Muted_Segment{n.offset, n.duration})
	}
	slice.sort_by(list[:], proc(a, b: Muted_Segment) -> bool {return a.start < b.start})
	joined := make([dynamic]Muted_Segment, context.temp_allocator)
	for s in list {
		if len(joined) > 0 {
			last := &joined[len(joined) - 1]
			if s.start <= last.start + last.length {
				last.length = max(last.length, s.start + s.length - last.start)
				continue
			}
		}
		append(&joined, s)
	}
	return joined[:], .None
}

// A message from a past broadcast's chat, as a chat message, and when in the
// broadcast it was sent.
Replay_Message :: struct {
	offset:  int,
	message: Chat_Message,
}

// A batch of past broadcast `vod_id`'s chat (about 30 seconds of it): from
// `offset` seconds in, or after `cursor` if it isn't "". `next` is the cursor for
// the batch after ("" at the end). The messages are owned; the rest is
// allocated with the temp allocator.
get_vod_comments :: proc(
	client_id, token, vod_id: string,
	offset: int,
	cursor := "",
) -> (
	messages: [dynamic]Replay_Message,
	next: string,
	err: Twitch_Error,
) {
	FIELDS :: "edges { cursor node { id contentOffsetSeconds commenter { login displayName } message { userColor userBadges { setID version } fragments { text emote { emoteID } } } } } pageInfo { hasNextPage }"
	variables := make(map[string]string, context.temp_allocator)
	variables["id"] = vod_id
	query: string
	if cursor != "" {
		variables["cursor"] = cursor
		query = "query($id: ID!, $cursor: Cursor) { video(id: $id) { comments(after: $cursor) { " + FIELDS + " } } }"
	} else {
		// A number, so it can go into the query itself.
		query = strings.concatenate(
			{"query($id: ID!) { video(id: $id) { comments(contentOffsetSeconds: ", fmt.tprint(max(offset, 0)), ") { ", FIELDS, " } } }"},
			context.temp_allocator,
		)
	}
	body := gql_post(client_id, token, query, variables) or_return
	return parse_vod_comments_response(body)
}

parse_vod_comments_response :: proc(body: []byte) -> (messages: [dynamic]Replay_Message, next: string, err: Twitch_Error) {
	r: struct {
		data:   struct {
			video: Maybe(struct {
				comments: Maybe(struct {
					edges:    []struct {
						cursor: string,
						node:   struct {
							id:                   string,
							contentOffsetSeconds: int,
							commenter:            Maybe(struct {
								login:       string,
								displayName: string,
							}),
							message:              struct {
								userColor:  string,
								userBadges: []struct {
									setID:   string,
									version: string,
								},
								fragments:  []struct {
									text:  string,
									emote: Maybe(struct {
										emoteID: string,
									}),
								},
							},
						},
					},
					pageInfo: struct {
						hasNextPage: bool,
					},
				}),
			}),
		},
		errors: []struct {
			message: string,
		},
	}
	if json.unmarshal(body, &r, allocator = context.temp_allocator) != nil {
		return nil, "", .Bad_Json
	}
	if len(r.errors) > 0 {
		return nil, "", graphql_error(r.errors[0].message)
	}
	video, has_video := r.data.video.?
	if !has_video {
		return nil, "", .Bad_Status
	}
	comments, has_comments := video.comments.?
	if !has_comments {
		return nil, "", .Bad_Status
	}
	for e in comments.edges {
		n := e.node
		// A deleted account's messages have no sender.
		commenter := n.commenter.? or_continue
		name := commenter.displayName if commenter.displayName != "" else commenter.login
		if strings.to_lower(name, context.temp_allocator) != commenter.login {
			name = strings.concatenate({name, " (", commenter.login, ")"}, context.temp_allocator)
		}
		color, color_ok := parse_hex_color(n.message.userColor)
		if !color_ok {
			color = default_name_color(commenter.login)
		}
		m := Chat_Message {
			kind  = .Chat,
			name  = strings.clone(name),
			color = readable_on_dark(color),
			id    = strings.clone(n.id),
			login = strings.clone(commenter.login),
		}
		for b in n.message.userBadges {
			if b.setID != "" {
				append(&m.badges, fmt.aprintf("%s/%s", b.setID, b.version))
			}
		}
		for f in n.message.fragments {
			if emote, is_emote := f.emote.?; is_emote && emote.emoteID != "" {
				append(
					&m.fragments,
					Fragment {
						kind = .Emote,
						text = strings.clone(strings.trim_space(f.text)),
						url_1x = fmt.aprintf(TWITCH_EMOTE_URL, emote.emoteID, "1.0"),
						url_2x = fmt.aprintf(TWITCH_EMOTE_URL, emote.emoteID, "2.0"),
					},
				)
			} else if f.text != "" {
				append(&m.fragments, Fragment{kind = .Text, text = strings.clone(f.text)})
			}
		}
		append(&messages, Replay_Message{n.contentOffsetSeconds, m})
	}
	if comments.pageInfo.hasNextPage && len(comments.edges) > 0 {
		next = comments.edges[len(comments.edges) - 1].cursor
	}
	return messages, next, .None
}
