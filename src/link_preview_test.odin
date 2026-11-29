package app

import "core:testing"

@(test)
only_public_addresses_are_public :: proc(t: ^testing.T) {
	for ip in ([]string{"8.8.8.8", "151.101.1.69", "172.32.0.1", "100.128.0.1", "2606:4700:4700::1111", "::ffff:8.8.8.8"}) {
		testing.expectf(t, ip_is_public(ip), "%s should be public", ip)
	}
	for ip in ([]string {
		"127.0.0.1", "10.1.2.3", "192.168.1.1", "172.16.0.1", "172.31.255.255", "169.254.169.254", "100.64.0.1", "0.0.0.0",
		"224.0.0.1", "255.255.255.255", "::1", "::", "fe80::1", "fd00::1", "fc12::1", "ff02::1", "::ffff:192.168.1.1",
		"::ffff:127.0.0.1", "", "not an address",
	}) {
		testing.expectf(t, !ip_is_public(ip), "%s shouldn't be public", ip)
	}
}

@(test)
pages_describe_themselves :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	page := `<!doctype html><html><HEAD><title>Plain title</title>
<meta name="description" content="plain description">
<meta property='og:title' content='Rock &amp; Roll &#8212; &quot;live&quot;'>
<META PROPERTY="og:description" CONTENT="Line one
   line two &#x27;quoted&#x27;">
<meta data-name="x" name=og:site_name content=Example>
<meta property="og:image" content="/img/cover.png">
</head><body><meta property="og:title" content="not in the head"></body></html>`
	p := parse_page_preview(page, "https://www.example.com/a/b?c=d")
	defer link_preview_destroy(p)
	testing.expect_value(t, p.state, Link_Preview_State.Ready)
	testing.expect_value(t, p.title, `Rock & Roll — "live"`)
	testing.expect_value(t, p.description, "Line one line two 'quoted'")
	testing.expect_value(t, p.site, "Example")
	testing.expect_value(t, p.image_url, "https://www.example.com/img/cover.png")

	plain := parse_page_preview(`<html><head><title> Just a  title </title></head></html>`, "https://blog.example.org/post")
	defer link_preview_destroy(plain)
	testing.expect_value(t, plain.title, "Just a title")
	testing.expect_value(t, plain.site, "blog.example.org")
	testing.expect_value(t, plain.image_url, "")

	nothing := parse_page_preview(`<html><body>hi</body></html>`, "https://example.com")
	defer link_preview_destroy(nothing)
	testing.expect_value(t, nothing.state, Link_Preview_State.Failed)
}

@(test)
page_text_is_cleaned :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	testing.expect_value(t, html_text("a &lt;b&gt; &unknown; & c", 100), "a <b> &unknown; & c")
	testing.expect_value(t, html_text("&#0; &#xD800; &#65;", 100), "&#0; &#xD800; A")
	// Cut on a character's edge.
	testing.expect_value(t, html_text("abcé", 4), "abc")
	testing.expect_value(t, resolve_link("//cdn.example.com/x.png", "https://example.com/p"), "https://cdn.example.com/x.png")
	testing.expect_value(t, resolve_link("javascript:alert(1)", "https://example.com/p"), "")
	testing.expect_value(t, resolve_link("relative.png", "https://example.com/p"), "")
	testing.expect_value(t, html_attribute(`<meta content="x" name="description"`, "name"), "description")
	testing.expect_value(t, html_attribute(`<meta itemname="no"`, "name"), "")
}

@(test)
twitch_links_are_recognised :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	slug, ok := twitch_clip_slug("https://clips.twitch.tv/FunnySlug-abc_123")
	testing.expect(t, ok)
	testing.expect_value(t, slug, "FunnySlug-abc_123")
	slug, ok = twitch_clip_slug("https://www.twitch.tv/moonmoon/clip/OtherSlug?filter=clips")
	testing.expect(t, ok)
	testing.expect_value(t, slug, "OtherSlug")
	_, ok = twitch_clip_slug("https://www.twitch.tv/moonmoon")
	testing.expect(t, !ok)
	_, ok = twitch_clip_slug("https://clips.twitch.tv/bad&slug")
	testing.expect(t, !ok)
	id, is_video := twitch_video_id("https://www.twitch.tv/videos/2283112233?t=1h")
	testing.expect(t, is_video)
	testing.expect_value(t, id, "2283112233")
	_, is_video = twitch_video_id("https://www.twitch.tv/videos/12a")
	testing.expect(t, !is_video)
	_, is_video = twitch_video_id("https://evil.example/videos/123")
	testing.expect(t, !is_video)
}

@(test)
api_previews_parse :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	clip, ok := parse_clip_preview(transmute([]byte)string(`{"data":[{"title":"He did it","broadcaster_name":"MOONMOON","creator_name":"someone","view_count":12345,"duration":29.9,"thumbnail_url":"https://clips-media/x.jpg"}]}`))
	defer link_preview_destroy(clip)
	testing.expect(t, ok)
	testing.expect_value(t, clip.title, "He did it")
	testing.expect_value(t, clip.description, "MOONMOON · clipped by someone · 0:29 · 12.3K views")
	video, video_ok := parse_video_preview(transmute([]byte)string(`{"data":[{"title":"Stream","user_name":"LIRIK","view_count":900,"duration":"3h2m1s","thumbnail_url":"https://x/%{width}x%{height}.jpg"}]}`))
	defer link_preview_destroy(video)
	testing.expect(t, video_ok)
	testing.expect_value(t, video.image_url, "https://x/640x360.jpg")
	testing.expect_value(t, video.description, "LIRIK · 3h2m1s · 900 views")
	yt, yt_ok := parse_oembed_preview(transmute([]byte)string(`{"title":"A video","author_name":"Channel","thumbnail_url":"https://i.ytimg.com/vi/x/hqdefault.jpg"}`), "YouTube")
	defer link_preview_destroy(yt)
	testing.expect(t, yt_ok)
	testing.expect_value(t, yt.description, "Channel")
	_, empty := parse_clip_preview(transmute([]byte)string(`{"data":[]}`))
	testing.expect(t, !empty)
}
