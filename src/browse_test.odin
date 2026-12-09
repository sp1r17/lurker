package app

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"

@(test)
viewer_counts_read_like_twitch :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	testing.expect_value(t, format_viewers(999), "999")
	testing.expect_value(t, format_viewers(1000), "1K")
	testing.expect_value(t, format_viewers(1234), "1.2K")
	testing.expect_value(t, format_viewers(25_100), "25.1K")
	testing.expect_value(t, format_viewers(2_000_000), "2M")
}

@(test)
streams_page_has_cursor :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `{"data":[{"user_id":"1","user_login":"lirik","user_name":"LIRIK","game_name":"G","title":"T",` +
		`"viewer_count":11300,"thumbnail_url":"https://x/live_user_lirik-{width}x{height}.jpg"}],` +
		`"pagination":{"cursor":"abc"}}`
	streams, cursor, err := parse_streams_page(transmute([]byte)body)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, cursor, "abc")
	testing.expect_value(t, len(streams), 1)
	testing.expect_value(t, streams[0].thumbnail_url, "https://x/live_user_lirik-{width}x{height}.jpg")

	_, last_cursor, _ := parse_streams_page(transmute([]byte)string(`{"data":[],"pagination":{}}`))
	testing.expect_value(t, last_cursor, "")
}

@(test)
reruns_are_known_by_their_tags :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `{"data":[` +
		`{"user_login":"a","type":"live","tags":["English","ReRun"]},` +
		`{"user_login":"b","type":"live","tags":["English","Speedrun"]},` +
		`{"user_login":"c","type":"live","tags":null},` +
		`{"user_login":"d","type":"live","tags":["replay"]}],"pagination":{}}`
	streams, _, err := parse_streams_page(transmute([]byte)body)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, len(streams), 4)
	testing.expect(t, streams[0].rerun)
	// "Speedrun" ends in "run", but isn't a rerun.
	testing.expect(t, !streams[1].rerun)
	testing.expect(t, !streams[2].rerun)
	testing.expect(t, streams[3].rerun)
	for tag in ([]string{"Rerun", "RERUN", "Reruns", "re-run"}) {
		testing.expectf(t, rerun_tagged({"x", tag}), "%s marks a rerun", tag)
	}
	testing.expect(t, !rerun_tagged({"VOD", "24/7", "Rerunning"}))
}

@(test)
uptime_reads_as_hours_minutes_seconds :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	now, _ := time.rfc3339_to_time_utc("2026-10-20T15:05:09Z")
	text, ok := format_uptime("2026-10-20T13:00:00Z", now)
	testing.expect(t, ok)
	testing.expect_value(t, text, "2:05:09")
	_, bad := format_uptime("yesterday", now)
	testing.expect(t, !bad)
}

@(test)
categories_query_pages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	FIELDS :: "id displayName viewersCount boxArtURL(width: 188, height: 250)"
	GAMES :: " games(first: 100, after: $after) { edges { cursor node { " + FIELDS + " } } pageInfo { hasNextPage } }"
	// The first page brings the followed categories too; later ones don't.
	testing.expect_value(
		t,
		categories_query(""),
		"query($after: Cursor) { currentUser { followedGames(first: 100, type: ALL) { nodes { " + FIELDS + " } } }" + GAMES + " }",
	)
	testing.expect_value(t, categories_query("abc"), "query($after: Cursor) {" + GAMES + " }")
}

@(test)
categories_read_followed_and_top :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `{"data":{"currentUser":{"followedGames":{"nodes":[` +
		`{"id":"1","displayName":"Retro","viewersCount":50,"boxArtURL":"https://x/1-188x250.jpg"},` +
		`{"id":"2","displayName":"Deadlock","viewersCount":4000,"boxArtURL":"https://x/2-188x250.jpg"}]}},` +
		`"games":{"edges":[{"cursor":"c1","node":{"id":"7","displayName":"Pokémon","viewersCount":2417}},` +
		`{"cursor":"c2","node":{"id":"509658","displayName":"Just Chatting","viewersCount":363815,"boxArtURL":"https://x/3.jpg"}}],` +
		`"pageInfo":{"hasNextPage":true}}}}`
	followed, top, next, err := parse_categories_response(transmute([]byte)body)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, len(followed), 2)
	// Most viewers first, whatever order Twitch gave.
	testing.expect_value(t, followed[0].name, "Deadlock")
	testing.expect_value(t, followed[1].viewers, 50)
	testing.expect_value(t, len(top), 2)
	testing.expect_value(t, top[0].id, "509658")
	// The next page starts after the last edge as Twitch sent them.
	testing.expect_value(t, next, "c2")

	last := `{"data":{"games":{"edges":[{"cursor":"c9","node":{"id":"9","displayName":"Q","viewersCount":null}}],"pageInfo":{"hasNextPage":false}}}}`
	_, last_top, last_next, last_err := parse_categories_response(transmute([]byte)last)
	testing.expect_value(t, last_err, Twitch_Error.None)
	testing.expect_value(t, last_next, "")
	testing.expect_value(t, last_top[0].viewers, 0)

	_, _, _, gql_err := parse_categories_response(transmute([]byte)string(`{"errors":[{"message":"bad"}]}`))
	testing.expect_value(t, gql_err, Twitch_Error.Bad_Status)
}

// A query the schema no longer has is Twitch changing its API; anything else
// may pass.
@(test)
graphql_errors_tell_changes_apart :: proc(t: ^testing.T) {
	changed := `{"errors":[{"message":"Cannot query field \"followedGames\" on type \"User\".","locations":[{"line":1,"column":20}]}]}`
	_, _, _, err := parse_categories_response(transmute([]byte)changed)
	testing.expect_value(t, err, Twitch_Error.Api_Changed)
	testing.expect_value(t, graphql_error(`Unknown argument "sort" on field "videos" of type "User".`), Twitch_Error.Api_Changed)
	testing.expect_value(t, graphql_error("service timeout"), Twitch_Error.Bad_Status)
	for e in Twitch_Error {
		testing.expect(t, failure_reason(e) != "")
	}
}

@(test)
category_search_keeps_twitch_order :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `{"data":{"searchCategories":{"edges":[` +
		`{"node":{"id":"512953","displayName":"ELDEN RING","viewersCount":34063,"boxArtURL":"https://x/a.jpg"}},` +
		`{"node":{"id":"511078","displayName":"Elden: Path of the Forgotten","viewersCount":null,"boxArtURL":"https://x/b.jpg"}},` +
		`{"node":{"id":"982348888","displayName":"ELDEN RING NIGHTREIGN","viewersCount":1005}}]}}}`
	found, err := parse_category_search_response(transmute([]byte)body)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, len(found), 3)
	// Best match first, not most viewers.
	testing.expect_value(t, found[1].name, "Elden: Path of the Forgotten")
	testing.expect_value(t, found[1].viewers, 0)
}

@(test)
channel_search_reads_live_and_offline :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `{"data":[{"broadcaster_login":"moonmoon","display_name":"MOONMOON","game_name":"Games + Demos",` +
		`"is_live":false,"thumbnail_url":"https://x/p.png","title":"T","started_at":""},` +
		`{"broadcaster_login":"lirik","display_name":"LIRIK","is_live":true,"title":"U"}]}`
	channels, err := parse_channels_response(transmute([]byte)body)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, len(channels), 2)
	testing.expect_value(t, channels[0].display_name, "MOONMOON")
	testing.expect(t, !channels[0].is_live)
	testing.expect(t, channels[1].is_live)
}

@(test)
channel_label_adds_login_when_name_differs :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	testing.expect_value(t, channel_label({broadcaster_login = "moonmoon", display_name = "MOONMOON"}), "MOONMOON")
	testing.expect_value(t, channel_label({broadcaster_login = "moondogs_celestial", display_name = "幻月_"}), "幻月_ (moondogs_celestial)")
	testing.expect_value(t, channel_label({broadcaster_login = "lirik"}), "lirik")
}

@(test)
follow_reads_following_and_not :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	yes := `{"data":{"user":{"id":"121059319","self":{"follower":{"followedAt":"2017-10-16T23:04:35Z"}}}}}`
	id, following, err := parse_follow_response(transmute([]byte)yes)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, id, "121059319")
	testing.expect(t, following)
	no := `{"data":{"user":{"id":"5","self":{"follower":null}}}}`
	_, following, err = parse_follow_response(transmute([]byte)no)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect(t, !following)
	_, _, err = parse_follow_response(transmute([]byte)string(`{"data":{"user":null}}`))
	testing.expect_value(t, err, Twitch_Error.Bad_Status)
}

@(test)
set_follow_reports_errors :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ok := `{"data":{"followUser":{"error":null}}}`
	testing.expect_value(t, parse_set_follow_response(transmute([]byte)ok), Twitch_Error.None)
	unfollowed := `{"data":{"unfollowUser":{"follow":null}}}`
	testing.expect_value(t, parse_set_follow_response(transmute([]byte)unfollowed), Twitch_Error.None)
	failed := `{"data":{"followUser":{"error":{"code":"TOO_MANY_FOLLOWS"}}}}`
	testing.expect_value(t, parse_set_follow_response(transmute([]byte)failed), Twitch_Error.Bad_Status)
}

@(test)
follows_read_several_channels :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `{"data":{"users":[{"id":"121059319","self":{"follower":{"followedAt":"2017-10-16T23:04:35Z"}}},` +
		`null,{"id":"12826","self":{"follower":null}}]}}`
	followed, err := parse_follows_response(transmute([]byte)body)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, len(followed), 2)
	testing.expect(t, followed["121059319"])
	testing.expect(t, !followed["12826"])
}

@(test)
followed_channels_read_status :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	logins, cursor, err := parse_followed_logins_page(
		transmute([]byte)string(`{"total":2,"data":[{"broadcaster_login":"moonmoon"},{"broadcaster_login":"lirik"}],"pagination":{"cursor":"abc"}}`),
	)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, len(logins), 2)
	testing.expect_value(t, cursor, "abc")

	body := `{"data":{"users":[` +
		`{"login":"moonmoon","displayName":"MOONMOON","profileImageURL":"https://x/m.png","stream":null,` +
		`"lastBroadcast":{"startedAt":"2026-10-23T05:13:48Z","game":{"displayName":"Games + Demos"}}},` +
		`null,{"login":"lirik","displayName":"LIRIK","profileImageURL":"","stream":{"id":"1"},"lastBroadcast":null}]}}`
	channels, status_err := parse_channel_status_response(transmute([]byte)body)
	testing.expect_value(t, status_err, Twitch_Error.None)
	testing.expect_value(t, len(channels), 2)
	testing.expect(t, !channels[0].live)
	testing.expect_value(t, channels[0].last_game, "Games + Demos")
	testing.expect(t, channels[1].live)
	testing.expect_value(t, channels[1].last_live, "")
}

@(test)
last_live_reads_naturally :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	now, _ := time.rfc3339_to_time_utc("2026-10-23T12:00:00Z")
	testing.expect_value(t, format_last_live("2026-10-23T11:59:30Z", now), "Live just now")
	testing.expect_value(t, format_last_live("2026-10-23T07:00:00.696673Z", now), "Live 5 hours ago")
	testing.expect_value(t, format_last_live("2026-10-22T11:00:00Z", now), "Live 1 day ago")
	testing.expect_value(t, format_last_live("2026-06-01T00:00:00Z", now), "Live 4 months ago")
	testing.expect_value(t, format_last_live("", now), "Not live recently")

	channels := []Followed_Channel{{login = "a"}, {login = "b", last_live = "2026-10-01T00:00:00Z"}, {login = "c", last_live = "2026-10-20T00:00:00.123Z"}}
	sort_by_last_live(channels)
	testing.expect_value(t, channels[0].login, "c")
	testing.expect_value(t, channels[2].login, "a")
}

@(test)
channel_videos_read :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `{"data":{"user":{"videos":{"edges":[{"cursor":"c1","node":{"id":"2909463658","title":"WORLDS","lengthSeconds":24912,` +
		`"createdAt":"2026-10-24T13:48:38Z","viewCount":5,"status":"RECORDING","broadcastType":"ARCHIVE","previewThumbnailURL":"https://x/t.jpg",` +
		`"seekPreviewsURL":"https://x/info.json","game":{"displayName":"League of Legends"},"owner":{"login":"caedrel","displayName":"Caedrel"}}},` +
		`{"cursor":"c2","node":{"id":"2","title":"Best of","lengthSeconds":60,"createdAt":"","viewCount":9,"status":"RECORDED",` +
		`"broadcastType":"HIGHLIGHT","game":null,"owner":null}}],"pageInfo":{"hasNextPage":true}}}}}`
	videos, next, err := parse_channel_videos_response(transmute([]byte)body, .Broadcast)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, len(videos), 2)
	testing.expect_value(t, next, "c2")
	testing.expect(t, videos[0].recording)
	testing.expect_value(t, videos[0].login, "caedrel")
	testing.expect_value(t, videos[0].game, "League of Legends")
	// Still live: the stream as it is now, not Twitch's blank one.
	testing.expect(t, strings.has_prefix(videos[0].thumbnail_url, "https://static-cdn.jtvnw.net/previews-ttv/live_user_caedrel-440x248.jpg?r="))
	testing.expect_value(t, videos[1].kind, Video_Kind.Highlight)

	clips := `{"data":{"user":{"clips":{"edges":[{"cursor":"MQ==","node":{"slug":"Funny-Clip","title":"MAAAAN","durationSeconds":16,` +
		`"viewCount":813,"createdAt":"","thumbnailURL":"https://x/thumb-0000000000-1920x1080.jpg","game":null,"broadcaster":{"login":"moonmoon","displayName":"MOONMOON"},` +
		`"video":{"id":"2906292713"},"videoOffsetSeconds":20159}}],` +
		`"pageInfo":{"hasNextPage":false}}}}}`
	videos, next, err = parse_channel_videos_response(transmute([]byte)clips, .Clip)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, next, "")
	testing.expect_value(t, videos[0].kind, Video_Kind.Clip)
	testing.expect_value(t, videos[0].id, "Funny-Clip")
	// The small thumbnail, by name.
	testing.expect_value(t, videos[0].thumbnail_url, "https://x/thumb-0000000000-480x272.jpg")
	// The broadcast it was cut from, for its chat.
	testing.expect_value(t, videos[0].source_id, "2906292713")
	testing.expect_value(t, videos[0].source_offset, 20159)
}

@(test)
chapters_read :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `{"data":{"video":{"moments":{"edges":[{"node":{"positionMilliseconds":0,"durationMilliseconds":8126000,"description":"Endacopia"}},` +
		`{"node":{"positionMilliseconds":8126000,"durationMilliseconds":1000,"description":"Just Chatting"}}]}}}}`
	chapters, err := parse_chapters_response(transmute([]byte)body)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, len(chapters), 2)
	testing.expect_value(t, chapters[1].start, 8126000)
	testing.expect_value(t, chapters[1].title, "Just Chatting")
	none, none_err := parse_chapters_response(transmute([]byte)string(`{"data":{"video":{"moments":{"edges":[]}}}}`))
	testing.expect_value(t, none_err, Twitch_Error.None)
	testing.expect_value(t, len(none), 0)
}
@(test)
vod_comments_become_chat_messages :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `{"data":{"video":{"comments":{"edges":[` +
		`{"cursor":"c1","node":{"id":"a","contentOffsetSeconds":3594,"commenter":{"login":"rocketpenguin","displayName":"rocketpenguin"},` +
		`"message":{"userColor":"#00FF7F","userBadges":[{"setID":"subscriber","version":"12"},{"setID":"","version":""}],` +
		`"fragments":[{"text":"hi ","emote":null},{"text":"Kappa","emote":{"emoteID":"25"}}]}}},` +
		`{"cursor":"c2","node":{"id":"b","contentOffsetSeconds":3600,"commenter":null,"message":{"userColor":null,"userBadges":[],"fragments":[]}}}` +
		`],"pageInfo":{"hasNextPage":true}}}}}`
	messages, next, err := parse_vod_comments_response(transmute([]byte)body)
	defer {
		for m in messages {
			destroy_chat_message(m.message)
		}
		delete(messages)
	}
	testing.expect_value(t, err, Twitch_Error.None)
	// The deleted account's message is left out.
	testing.expect_value(t, len(messages), 1)
	testing.expect_value(t, next, "c2")
	m := messages[0]
	testing.expect_value(t, m.offset, 3594)
	testing.expect_value(t, m.message.badges[0], "subscriber/12")
	testing.expect_value(t, len(m.message.badges), 1)
	testing.expect_value(t, m.message.fragments[1].kind, Fragment_Kind.Emote)
	testing.expect_value(t, m.message.fragments[1].url_1x, "https://static-cdn.jtvnw.net/emoticons/v2/25/default/dark/1.0")
}

@(test)
watched_positions_resume_sensibly :: proc(t: ^testing.T) {
	w: Watched
	defer watched_destroy(&w)
	watched_set(&w, "a", 3600, 7200)
	watched_set(&w, "near-start", 10, 7200)
	watched_set(&w, "near-end", 7170, 7200)
	testing.expect_value(t, watched_resume_at(&w, "a", 7200), 3600)
	testing.expect_value(t, watched_resume_at(&w, "near-start", 7200), 0)
	testing.expect_value(t, watched_resume_at(&w, "near-end", 7200), 0)
	testing.expect_value(t, watched_resume_at(&w, "unseen", 7200), 0)
	testing.expect_value(t, watched_progress(&w, "a", 7200), 0.5)
	testing.expect_value(t, watched_progress(&w, "near-end", 7200), 1)
}

@(test)
watched_keeps_the_most_recent :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	w: Watched
	defer watched_destroy(&w)
	for i in 0 ..< WATCHED_MAX + 5 {
		id := fmt.tprintf("%d", i)
		watched_set(&w, id, 100, 1000)
		// Spread out in time, oldest first.
		e := w.entries[id]
		e.at = i64(i)
		w.entries[id] = e
	}
	watched_set(&w, "newest", 100, 1000)
	testing.expect_value(t, len(w.entries), WATCHED_MAX)
	_, oldest_kept := w.entries["0"]
	testing.expect(t, !oldest_kept)
	_, newest_kept := w.entries["newest"]
	testing.expect(t, newest_kept)
}

@(test)
recording_playlist_is_finished :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	playlist := "#EXTM3U\n#EXT-X-PLAYLIST-TYPE:EVENT\n#EXTINF:10.000,\n0.ts\n#EXTINF:10.000,\r\n1.ts\n"
	out, ok := finished_playlist(playlist, "https://cdn.example/abc/480p30/index-dvr.m3u8")
	testing.expect(t, ok)
	testing.expect_value(
		t,
		out,
		"#EXTM3U\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:10.000,\nhttps://cdn.example/abc/480p30/0.ts\n#EXTINF:10.000,\nhttps://cdn.example/abc/480p30/1.ts\n#EXT-X-ENDLIST\n",
	)
	_, ok = finished_playlist("<html>", "https://x/y")
	testing.expect(t, !ok)
	// Fragmented MP4: the init segment's address too.
	fmp4, fmp4_ok := finished_playlist("#EXTM3U\n#EXT-X-MAP:URI=\"init-0.mp4\"\n#EXTINF:10.000,\n0.mp4\n", "https://cdn.example/abc/1080p60/index-dvr.m3u8")
	testing.expect(t, fmp4_ok)
	testing.expect_value(t, fmp4, "#EXTM3U\n#EXT-X-MAP:URI=\"https://cdn.example/abc/1080p60/init-0.mp4\"\n#EXTINF:10.000,\nhttps://cdn.example/abc/1080p60/0.mp4\n#EXT-X-ENDLIST\n")
}

@(test)
links_are_read :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	cases := []struct {
		arg:  string,
		kind: Link_Kind,
		id:   string,
		start: int,
	} {
		{"MoonMoon", .Channel, "moonmoon", 0},
		{"https://www.twitch.tv/moonmoon", .Channel, "moonmoon", 0},
		{"https://www.twitch.tv/videos/2908932737", .Video, "2908932737", 0},
		{"twitch.tv/videos/2908932737?t=1h2m3s", .Video, "2908932737", 3723},
		{"https://m.twitch.tv/videos/5?filter=all&t=90s", .Video, "5", 90},
		{"https://clips.twitch.tv/FunnyClip-AbC_123", .Clip, "FunnyClip-AbC_123", 0},
		{"https://www.twitch.tv/moonmoon/clip/FunnyClip-AbC_123?featured=false", .Clip, "FunnyClip-AbC_123", 0},
	}
	for c in cases {
		link, ok := parse_twitch_link(c.arg)
		testing.expectf(t, ok, "%s wasn't read", c.arg)
		testing.expect_value(t, link.kind, c.kind)
		testing.expect_value(t, link.id, c.id)
		testing.expect_value(t, link.start, c.start)
	}
	for bad in ([]string{"https://example.com/videos/1", "https://www.twitch.tv/videos/abc", "a&b", "https://www.twitch.tv/directory/game/x"}) {
		_, ok := parse_twitch_link(bad)
		testing.expectf(t, !ok, "%s was read", bad)
	}
}

@(test)
storyboard_frames_are_found :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `[{"count":200,"width":160,"rows":40,"images":["v-low-0.jpg"],"interval":126,"quality":"low","cols":5,"height":90},` +
		`{"count":200,"width":220,"rows":10,"images":["v-high-0.jpg","v-high-1.jpg"],"interval":126,"quality":"high","cols":5,"height":124}]`
	s, ok := parse_storyboard(transmute([]byte)string(body), "https://cdn.example/abc/storyboards/v-info.json")
	defer storyboard_destroy(&s)
	testing.expect(t, ok)
	// The larger frames, with full addresses.
	testing.expect_value(t, s.width, 220)
	testing.expect_value(t, s.sheets[1], "https://cdn.example/abc/storyboards/v-high-1.jpg")
	// Frame 0 is the first sheet's top left; frame 52 (6552 s) is the second
	// sheet's row 0, column 2.
	sheet, uv, found := storyboard_frame(&s, 10)
	testing.expect(t, found)
	testing.expect_value(t, sheet, 0)
	testing.expect_value(t, uv, [4]f32{0, 0, 0.2, 0.1})
	sheet, uv, _ = storyboard_frame(&s, 126 * 52 + 1)
	testing.expect_value(t, sheet, 1)
	testing.expect_value(t, uv, [4]f32{0.4, 0, 0.6, 0.1})
	// Past the end, the last sheet.
	sheet, _, _ = storyboard_frame(&s, 1_000_000)
	testing.expect_value(t, sheet, 1)
}

@(test)
chapters_are_found_by_time :: proc(t: ^testing.T) {
	chapters := []Chapter{{0, 1000, "A"}, {1000, 1000, "B"}, {2000, 1000, "C"}}
	testing.expect_value(t, chapter_at(chapters, 0), 0)
	testing.expect_value(t, chapter_at(chapters, 1500), 1)
	testing.expect_value(t, chapter_at(chapters, 99_999), 2)
	testing.expect_value(t, chapter_at(chapters[1:], 500), -1)
}

@(test)
card_follows_read :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	both := `{"data":{"user":{"id":"121059319","self":{"follower":{"followedAt":"2024-01-01T00:00:00Z"}}},"game":{"id":"509658","self":{"follow":null}}}}`
	f, err := parse_card_follows_response(transmute([]byte)string(both))
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, f.user_id, "121059319")
	testing.expect_value(t, f.channel, Follow_State.Following)
	testing.expect_value(t, f.game_id, "509658")
	testing.expect_value(t, f.category, Follow_State.Not_Following)
	// A category only, as from the Categories tab.
	game := `{"data":{"game":{"id":"509658","self":{"follow":{"followedAt":"2024-01-01T00:00:00Z"}}}}}`
	f, err = parse_card_follows_response(transmute([]byte)string(game))
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, f.channel, Follow_State.Unknown)
	testing.expect_value(t, f.category, Follow_State.Following)
	// No such category: nothing to follow.
	gone := `{"data":{"game":null}}`
	f, err = parse_card_follows_response(transmute([]byte)string(gone))
	testing.expect_value(t, f.category, Follow_State.Unknown)
}

@(test)
muted_segments_are_joined :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `{"data":{"video":{"muteInfo":{"mutedSegmentConnection":{"nodes":[` +
		`{"offset":4320,"duration":180},{"offset":2700,"duration":180},{"offset":4140,"duration":180},{"offset":9000,"duration":0}]}}}}}`
	segments, err := parse_muted_segments_response(transmute([]byte)body)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, len(segments), 2)
	testing.expect_value(t, segments[0], Muted_Segment{2700, 180})
	// 4140 and 4320 touch: one stretch.
	testing.expect_value(t, segments[1], Muted_Segment{4140, 360})
	none, none_err := parse_muted_segments_response(transmute([]byte)string(`{"data":{"video":{"muteInfo":{"mutedSegmentConnection":null}}}}`))
	testing.expect_value(t, none_err, Twitch_Error.None)
	testing.expect_value(t, len(none), 0)
	gone, gone_err := parse_muted_segments_response(transmute([]byte)string(`{"data":{"video":null}}`))
	testing.expect_value(t, gone_err, Twitch_Error.None)
	testing.expect_value(t, len(gone), 0)
}

@(test)
channel_points_are_read :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `{"data":{"channel":{"id":"23161357","self":{"communityPoints":{"balance":272669,"availableClaim":{"id":"b929-c26f"}}}}}}`
	id, balance, claim, err := parse_channel_points_response(transmute([]byte)body)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, id, "23161357")
	testing.expect_value(t, balance, 272669)
	testing.expect_value(t, claim, "b929-c26f")
	// No bonus waiting; and signed out (no points at all).
	_, _, claim, _ = parse_channel_points_response(transmute([]byte)string(`{"data":{"channel":{"id":"1","self":{"communityPoints":{"balance":5,"availableClaim":null}}}}}`))
	testing.expect_value(t, claim, "")
	_, balance, claim, err = parse_channel_points_response(transmute([]byte)string(`{"data":{"channel":{"id":"1","self":null}}}`))
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, balance, 0)
}

@(test)
finished_drops_are_found :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `{"data":{"currentUser":{"inventory":{"dropCampaignsInProgress":[` +
		`{"game":{"name":"Cyberpunk 2077"},"timeBasedDrops":[` +
		`{"name":"Quadra Paintjobs","self":{"dropInstanceID":null,"isClaimed":false}},` +
		`{"name":"Jacket","self":{"dropInstanceID":"1#2#3","isClaimed":false}},` +
		`{"name":"Hat","self":{"dropInstanceID":"1#2#4","isClaimed":true}}]},` +
		`{"self":{"isAccountConnected":false},"game":{"name":"Warzone"},"timeBasedDrops":[` +
		`{"name":"Emblem","self":{"dropInstanceID":"4#5#6","isClaimed":false}}]}]}}}}`
	drops, err := parse_finished_drops_response(transmute([]byte)body)
	testing.expect_value(t, err, Twitch_Error.None)
	testing.expect_value(t, len(drops), 1)
	testing.expect_value(t, drops[0], Finished_Drop{"1#2#3", "Jacket", "Cyberpunk 2077"})
	none, _ := parse_finished_drops_response(transmute([]byte)string(`{"data":{"currentUser":null}}`))
	testing.expect_value(t, len(none), 0)
}

@(test)
chat_banner_lines_are_made :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	body := `{"data":{"channel":{"pinnedChatMessages":{"edges":[{"node":{"pinnedMessage":{"content":{"text":"Giveaway at 9 Kappa",` +
		`"fragments":[{"text":"Giveaway at 9 ","content":null},{"text":"Kappa","content":{"__typename":"Emote","id":"25"}}]},` +
		`"sender":{"login":"mod","displayName":"Mod","chatColor":"#00FF7F","displayBadges":[{"setID":"moderator","version":"1"}]}}}}]},` +
		`"activePredictionEvents":[{"title":"Win?","status":"LOCKED","outcomes":[{"title":"Yes","totalPoints":300,"color":"BLUE"},{"title":"No","totalPoints":100,"color":"PINK"}]}]}}}`
	pinned, prediction, _, ok := parse_chat_banner_response(transmute([]byte)body)
	defer destroy_chat_message(pinned)
	defer prediction_destroy(&prediction)
	testing.expect(t, ok)
	// The pinned message, as the chat has one: the sender's colour and badges,
	// and its emotes.
	testing.expect_value(t, pinned.kind, Chat_Message_Kind.Chat)
	testing.expect_value(t, pinned.label, "Pinned")
	testing.expect_value(t, pinned.name, "Mod")
	testing.expect_value(t, pinned.login, "mod")
	testing.expect_value(t, pinned.color, Color{0x00, 0xFF, 0x7F, 255})
	testing.expect_value(t, len(pinned.badges), 1)
	testing.expect_value(t, pinned.badges[0], "moderator/1")
	testing.expect_value(t, len(pinned.fragments), 2)
	testing.expect_value(t, pinned.fragments[0].text, "Giveaway at 9 ")
	testing.expect_value(t, pinned.fragments[1].kind, Fragment_Kind.Emote)
	testing.expect_value(t, pinned.fragments[1].url_1x, "https://static-cdn.jtvnw.net/emoticons/v2/25/default/dark/1.0")
	// The line reads as before, its outcomes in Twitch's blue and pink.
	line := strings.builder_make(context.temp_allocator)
	runs := prediction_runs(&prediction)
	for run in runs {
		strings.write_string(&line, run.text)
	}
	testing.expect_value(t, strings.to_string(line), "Prediction (locked) · Win?: Yes 75% · No 25%")
	testing.expect_value(t, runs[1].color, PREDICTION_BLUE_TEXT)
	testing.expect_value(t, runs[3].color, PREDICTION_PINK_TEXT)
	// Nothing going on; a resolved prediction no longer shows.
	chatters: int
	destroy_chat_message(pinned)
	prediction_destroy(&prediction)
	pinned, prediction, chatters, ok = parse_chat_banner_response(transmute([]byte)string(`{"data":{"channel":{"chatters":{"count":11955},"pinnedChatMessages":{"edges":[]},"activePredictionEvents":[{"title":"Done","status":"RESOLVED","outcomes":[]}]}}}`))
	testing.expect(t, ok)
	testing.expect_value(t, len(pinned.fragments), 0)
	testing.expect_value(t, len(prediction.outcomes), 0)
	testing.expect_value(t, chatters, 11955)
}

@(test)
polls_are_read :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// As Twitch answered for a real poll, while it ran and in the minute after.
	active := `{"data":{"user":{"viewablePoll":{"title":"QUE LE DAMOS","status":"ACTIVE","remainingDurationMilliseconds":55404,"choices":[{"title":"GTA","votes":{"total":9}},{"title":"WARZONE","votes":{"total":21}}]}}}}`
	poll, ok := parse_poll_response(transmute([]byte)string(active))
	testing.expect(t, ok)
	testing.expect_value(t, poll.title, "QUE LE DAMOS")
	testing.expect(t, !poll.ended)
	testing.expect_value(t, poll.remaining_ms, 55404)
	testing.expect_value(t, len(poll.choices), 2)
	testing.expect_value(t, poll.choices[1].title, "WARZONE")
	testing.expect_value(t, poll.choices[1].votes, 21)
	testing.expect_value(t, poll_status(&poll, 55404), "0:56 left · 30 votes")
	poll_destroy(&poll)

	completed := `{"data":{"user":{"viewablePoll":{"title":"QUE LE DAMOS","status":"COMPLETED","remainingDurationMilliseconds":0,"choices":[{"title":"GTA","votes":{"total":9}},{"title":"WARZONE","votes":{"total":21}}]}}}}`
	poll, ok = parse_poll_response(transmute([]byte)string(completed))
	testing.expect(t, ok && poll.ended)
	testing.expect_value(t, poll_status(&poll, 0), "Ended · 30 votes")
	poll_destroy(&poll)

	// Then gone, which is no choices; and a changed answer isn't taken for that.
	poll, ok = parse_poll_response(transmute([]byte)string(`{"data":{"user":{"viewablePoll":null}}}`))
	testing.expect(t, ok && len(poll.choices) == 0)
	_, ok = parse_poll_response(transmute([]byte)string(`not json`))
	testing.expect(t, !ok)

	one := Poll{choices = make([dynamic]Poll_Choice, context.temp_allocator)}
	append(&one.choices, Poll_Choice{title = "A", votes = 1})
	testing.expect_value(t, poll_status(&one, 125_000), "2:05 left · 1 vote")
	testing.expect_value(t, poll_status(&one, -300), "Ending · 1 vote")
}
