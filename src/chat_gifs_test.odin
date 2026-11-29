package app

import "core:strings"
import "core:testing"

@(private = "file")
chat :: proc(line: string) -> Chat_Message {
	msg, _ := parse_irc(line)
	return privmsg_to_chat(msg)
}

// As Twitch sent it in #rubius (2026-11-29): the whole message is the GIF.
@(test)
gifs_tag_makes_a_gif :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	m := chat("@badges=subscriber/3024;display-name=TokyoO_O1;emotes=;gifs=0-33|46JaG6IG3Y0BNjSK3R|https://media2.giphy.com/media/46JaG6IG3Y0BNjSK3R/giphy.gif?cid=095d7a5d0av7g4uex6gpct0yl76t24sk8lni71g4rld22kts&ep=v1_gifs_search&rid=giphy.gif&ct=g;id=472c507c;room-id=39276140;user-id=999439317 :tokyoo_o1!tokyoo_o1@tokyoo_o1.tmi.twitch.tv PRIVMSG #rubius :[Sexy Heart GIF by Bobina Council]")
	defer destroy_chat_message(m)
	testing.expect_value(t, len(m.fragments), 1)
	if len(m.fragments) == 1 {
		f := m.fragments[0]
		testing.expect(t, f.gif)
		testing.expect_value(t, f.kind, Fragment_Kind.Emote)
		testing.expect_value(t, f.text, "[Sexy Heart GIF by Bobina Council]")
		// Exactly as given.
		testing.expect_value(t, f.url_1x, "https://media2.giphy.com/media/46JaG6IG3Y0BNjSK3R/giphy.gif?cid=095d7a5d0av7g4uex6gpct0yl76t24sk8lni71g4rld22kts&ep=v1_gifs_search&rid=giphy.gif&ct=g")
	}
}

@(test)
gifs_and_emotes_share_a_message :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	fragments: [dynamic]Fragment
	defer {
		destroy_fragments(fragments[:])
		delete(fragments)
	}
	twitch_emote_fragments("Kappa [Cat GIF] hi", "25:0-4", &fragments, "6-14|abc|https://i.giphy.com/media/abc/giphy.gif")
	testing.expect_value(t, len(fragments), 4)
	if len(fragments) == 4 {
		testing.expect(t, !fragments[0].gif && fragments[0].kind == .Emote)
		testing.expect_value(t, fragments[1].text, " ")
		testing.expect(t, fragments[2].gif)
		testing.expect_value(t, fragments[2].text, "[Cat GIF]")
		testing.expect_value(t, fragments[3].text, " hi")
	}
}

// Anything but GIPHY over https stays text.
@(test)
gifs_only_come_from_giphy :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for url in ([]string {
		"http://media2.giphy.com/x.gif",
		"https://evil.example/x.gif",
		"https://giphy.com.evil.example/x.gif",
		"https://media.giphy.com@evil.example/x.gif",
		"https://media.giphy.com:8080/x.gif",
		"https://notgiphy.com/x.gif",
	}) {
		testing.expectf(t, !giphy_url_allowed(url), "%s shouldn't be allowed", url)
		fragments: [dynamic]Fragment
		twitch_emote_fragments("[A GIF]", "", &fragments, fmt_gif(url))
		testing.expect_value(t, len(fragments), 1)
		if len(fragments) == 1 {
			testing.expect(t, !fragments[0].gif)
		}
		destroy_fragments(fragments[:])
		delete(fragments)
	}
	testing.expect(t, giphy_url_allowed("https://media1.giphy.com/media/kl9aZH7ojT5hfuVvao/giphy.gif?cid=x&ct=g"))
	testing.expect(t, giphy_url_allowed("https://i.giphy.com/x.gif"))
	// Malformed tags are ignored.
	for tag in ([]string{"0-6|id", "x-6|id|https://i.giphy.com/a.gif", "5-2|id|https://i.giphy.com/a.gif", "0-99|id|https://i.giphy.com/a.gif"}) {
		fragments: [dynamic]Fragment
		twitch_emote_fragments("[A GIF]", "", &fragments, tag)
		testing.expectf(t, len(fragments) == 1 && !fragments[0].gif, "%s should be ignored", tag)
		destroy_fragments(fragments[:])
		delete(fragments)
	}
}

@(private = "file")
fmt_gif :: proc(url: string) -> string {
	return strings.concatenate({"0-6|id|", url}, context.temp_allocator)
}
