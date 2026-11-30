package app

import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:strconv"
import "core:strings"

// Link previews (Chat_Rules.link_previews, off by default): hovering a link in
// chat shows its page's title, description and picture. Lurker fetches the page
// itself, from public addresses only (http_request's public_only); Twitch clips
// and videos come from Twitch's API, YouTube's from its oEmbed.
//
// Pictures only come from PREVIEW_IMAGE_HOSTS: big sites that make their own
// images (thumbnails) or re-encode what's uploaded, so a file crafted to break an
// image decoder doesn't reach Lurker's as it was sent; and Wikimedia's and
// Imgur's, which serve uploads as they are but are too common in chat to leave
// out. Elsewhere, the preview is its text. They're kept in memory only, the last
// PREVIEW_IMAGES_KEPT of them.

// How much of a page is read for its head, and how long it's given.
LINK_PREVIEW_MAX_BYTES :: 512 * 1024
LINK_PREVIEW_TIMEOUT_SECONDS :: 8
// Previews kept, by link; past this they're all forgotten and fetched again.
LINK_PREVIEW_KEEP :: 200
LINK_PREVIEW_WIDTH :: 340
LINK_PREVIEW_IMAGE_HEIGHT :: 190
LINK_PREVIEW_TITLE_MAX :: 200
PREVIEW_IMAGES_KEPT :: 16

// Where preview pictures may come from, with their subdomains: Twitch's and
// YouTube's thumbnails, sites that re-encode uploads, then Wikimedia and Imgur.
@(rodata)
PREVIEW_IMAGE_HOSTS := [?]string {
	"static-cdn.jtvnw.net",
	"clips-media-assets2.twitch.tv",
	"ytimg.com",
	"pbs.twimg.com",
	"preview.redd.it",
	"external-preview.redd.it",
	"media.discordapp.net",
	"opengraph.githubassets.com",
	"steamstatic.com",
	"upload.wikimedia.org",
	"i.imgur.com",
}
LINK_PREVIEW_DESCRIPTION_MAX :: 300

Link_Preview_State :: enum {
	Loading,
	Ready,
	// Nothing to show: the page couldn't be had, or said nothing about itself.
	Failed,
}

// What's shown for a link. Strings are owned.
Link_Preview :: struct {
	state:       Link_Preview_State,
	title:       string,
	description: string,
	// The site ("youtube.com", "Twitch clip").
	site:        string,
	image_url:   string,
}

Link_Previews :: struct {
	// Keys are owned.
	by_url:  map[string]^Link_Preview,
	// The link the mouse is on, and since when (Assets.now_ms). Owned.
	hovered: string,
	since:   int,
	// The pictures shown lately, oldest first, kept loaded (owned).
	images:  [dynamic]string,
}

// At quitting, after the images themselves are gone: only frees what's its own.
link_previews_destroy :: proc(l: ^Link_Previews) {
	link_previews_forget(l)
	delete(l.by_url)
	delete(l.hovered)
	for url in l.images {
		delete(url)
	}
	delete(l.images)
	l^ = {}
}

// Whether a preview may show the picture at `url`: over https, from one of
// PREVIEW_IMAGE_HOSTS.
preview_image_allowed :: proc(url: string) -> bool {
	if !strings.has_prefix(url, "https://") {
		return false
	}
	_, _, rest := strings.partition(url, "://")
	host := rest
	if end := strings.index_any(rest, "/?#"); end >= 0 {
		host = rest[:end]
	}
	// No "user@" or ":port" games.
	if strings.contains_any(host, "@:") {
		return false
	}
	host = ascii_lower(host)
	for allowed in PREVIEW_IMAGE_HOSTS {
		if host == allowed || strings.has_suffix(host, allowed) && host[len(host) - len(allowed) - 1] == '.' {
			return true
		}
	}
	return false
}

// The picture for a preview, loaded into memory and kept among the last
// PREVIEW_IMAGES_KEPT shown; older ones are let go.
@(private = "file")
preview_image :: proc(app: ^App, url: string) -> ^Image {
	l := &app.previews
	a := &app.assets
	for kept, i in l.images {
		if kept == url {
			// The newest now.
			ordered_remove(&l.images, i)
			append(&l.images, kept)
			return image_get(&a.images, &a.jobs, url, 2, cache = false, public_only = true)
		}
	}
	append(&l.images, strings.clone(url))
	if len(l.images) > PREVIEW_IMAGES_KEPT {
		oldest := l.images[0]
		ordered_remove(&l.images, 0)
		image_release(&a.images, oldest)
		delete(oldest)
	}
	return image_get(&a.images, &a.jobs, url, 2, cache = false, public_only = true)
}

@(private = "file")
link_previews_forget :: proc(l: ^Link_Previews) {
	for url, p in l.by_url {
		delete(url)
		link_preview_destroy(p^)
		free(p)
	}
	clear(&l.by_url)
}

link_preview_destroy :: proc(p: Link_Preview) {
	delete(p.title)
	delete(p.description)
	delete(p.site)
	delete(p.image_url)
}

// The preview of `url` to show under the mouse, once it's rested on the link
// for TOOLTIP_DELAY_MS, fetching it the first time. nil until then, or when
// there's nothing to show.
link_preview_for :: proc(app: ^App, url: string) -> ^Link_Preview {
	l := &app.previews
	a := &app.assets
	if url != l.hovered {
		delete(l.hovered)
		l.hovered = strings.clone(url)
		l.since = a.now_ms
	}
	if left := l.since + TOOLTIP_DELAY_MS - a.now_ms; left > 0 {
		if a.next_frame_ms < 0 || left < a.next_frame_ms {
			a.next_frame_ms = left
		}
		return nil
	}
	if p, found := l.by_url[url]; found {
		return p
	}
	if len(l.by_url) >= LINK_PREVIEW_KEEP {
		link_previews_forget(l)
	}
	p := new(Link_Preview)
	l.by_url[strings.clone(url)] = p
	jobs_add(
		&a.jobs,
		run_link_preview_job,
		Link_Preview_Job {
			url = strings.clone(url),
			client_id = strings.clone(app.client_id),
			auth = clone_auth(app.auth) if app.signed_in else {},
		},
	)
	return p
}

// The mouse is off every link.
link_preview_unhover :: proc(app: ^App) {
	delete(app.previews.hovered)
	app.previews.hovered = ""
}

Link_Preview_Job :: struct {
	url:       string,
	client_id: string,
	// Empty when signed out: Twitch's links are then read as pages.
	auth:      Auth,
	preview:   Link_Preview,
}

destroy_link_preview_job :: proc(p: ^Link_Preview_Job) {
	delete(p.url)
	delete(p.client_id)
	destroy_auth(p.auth)
	link_preview_destroy(p.preview)
}

@(private = "file")
run_link_preview_job :: proc(job: ^Job) {
	p := &job.payload.(Link_Preview_Job)
	p.preview = fetch_link_preview(p.url, p.client_id, p.auth.access_token)
}

finish_link_preview_job :: proc(app: ^App, p: ^Link_Preview_Job) {
	shown, found := app.previews.by_url[p.url]
	if !found {
		return
	}
	shown^, p.preview = p.preview, {}
}

// Blocks: for a job. Owned strings; Failed when there's nothing to show.
@(private = "file")
fetch_link_preview :: proc(url, client_id, token: string) -> (p: Link_Preview) {
	p.state = .Failed
	if image_link(url) {
		if !preview_image_allowed(url) {
			return
		}
		return {state = .Ready, image_url = strings.clone(url), site = strings.clone(link_host(url))}
	}
	if token != "" {
		if slug, ok := twitch_clip_slug(url); ok {
			if body, err := helix_get(client_id, token, fmt.tprintf("/clips?id=%s", slug)); err == .None {
				if found, parsed := parse_clip_preview(body); parsed {
					return found
				}
			}
		} else if id, is_video := twitch_video_id(url); is_video {
			if body, err := helix_get(client_id, token, fmt.tprintf("/videos?id=%s", id)); err == .None {
				if found, parsed := parse_video_preview(body); parsed {
					return found
				}
			}
		}
	}
	if youtube_link(url) {
		oembed := fmt.tprintf("https://www.youtube.com/oembed?format=json&url=%s", net.percent_encode(url, context.temp_allocator))
		if res, ok := http_request(oembed, allocator = context.temp_allocator, max_bytes = 64 * 1024, timeout_seconds = LINK_PREVIEW_TIMEOUT_SECONDS, public_only = true); ok && res.status == 200 {
			if found, parsed := parse_oembed_preview(res.body, "YouTube"); parsed {
				return found
			}
		}
	}
	res, ok := http_request(
		url,
		headers = {"Accept: text/html,application/xhtml+xml"},
		allocator = context.temp_allocator,
		max_bytes = LINK_PREVIEW_MAX_BYTES,
		timeout_seconds = LINK_PREVIEW_TIMEOUT_SECONDS,
		public_only = true,
		keep_partial = true,
	)
	if !ok || res.status != 200 {
		return
	}
	return parse_page_preview(string(res.body), url)
}

// What a page says about itself in its head: Open Graph and Twitter's tags, or
// its <title> and description. Owned strings.
parse_page_preview :: proc(html: string, url: string) -> (p: Link_Preview) {
	p.state = .Failed
	head := html
	lower := ascii_lower(html)
	if end := strings.index(lower, "</head"); end >= 0 {
		head, lower = html[:end], lower[:end]
	}
	og_title, og_description, og_site, og_image, plain_title, plain_description: string
	at := 0
	for {
		i := strings.index(lower[at:], "<meta")
		if i < 0 {
			break
		}
		start := at + i
		close := strings.index_byte(head[start:], '>')
		if close < 0 {
			break
		}
		tag := head[start:start + close]
		at = start + close
		key := html_attribute(tag, "property")
		if key == "" {
			key = html_attribute(tag, "name")
		}
		content := html_attribute(tag, "content")
		switch ascii_lower(key) {
		case "og:title", "twitter:title":
			og_title = og_title if og_title != "" else content
		case "og:description", "twitter:description":
			og_description = og_description if og_description != "" else content
		case "og:site_name":
			og_site = content
		case "og:image", "og:image:url", "og:image:secure_url", "twitter:image", "twitter:image:src":
			og_image = og_image if og_image != "" else content
		case "description":
			plain_description = content
		}
	}
	if i := strings.index(lower, "<title"); i >= 0 {
		if open := strings.index_byte(head[i:], '>'); open >= 0 {
			from := i + open + 1
			if close := strings.index(lower[from:], "</title"); close >= 0 {
				plain_title = head[from:from + close]
			}
		}
	}
	title := html_text(og_title if og_title != "" else plain_title, LINK_PREVIEW_TITLE_MAX)
	description := html_text(og_description if og_description != "" else plain_description, LINK_PREVIEW_DESCRIPTION_MAX)
	image := resolve_link(html_text(og_image, 2048), url)
	if !preview_image_allowed(image) {
		image = ""
	}
	if title == "" && description == "" && image == "" {
		return
	}
	site := html_text(og_site, 80)
	if site == "" {
		site = link_host(url)
	}
	return {state = .Ready, title = strings.clone(title), description = strings.clone(description), site = strings.clone(site), image_url = strings.clone(image)}
}

// The value of attribute `name` in an HTML tag ("<meta property=og:title ..."),
// quoted or not; "" if it's not there. Points into `tag`.
html_attribute :: proc(tag, name: string) -> string {
	lower := ascii_lower(tag)
	at := 0
	for {
		i := strings.index(lower[at:], name)
		if i < 0 {
			return ""
		}
		start := at + i
		at = start + len(name)
		// A whole attribute name, not the end of another ("data-name").
		if start > 0 && !is_html_space(tag[start - 1]) {
			continue
		}
		rest := strings.trim_left(tag[at:], " \t\r\n")
		if !strings.has_prefix(rest, "=") {
			continue
		}
		rest = strings.trim_left(rest[1:], " \t\r\n")
		if rest == "" {
			return ""
		}
		if quote := rest[0]; quote == '"' || quote == '\'' {
			end := strings.index_byte(rest[1:], quote)
			return rest[1:] if end < 0 else rest[1:1 + end]
		}
		end := strings.index_any(rest, " \t\r\n/")
		return rest if end < 0 else rest[:end]
	}
}

@(private = "file")
is_html_space :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

// Text from HTML with its entities decoded and runs of whitespace made one space,
// cut to about `max` bytes on a character's edge. Allocated with the temp
// allocator.
html_text :: proc(s: string, max: int) -> string {
	sb := strings.builder_make(context.temp_allocator)
	space := false
	for i := 0; i < len(s) && strings.builder_len(sb) < max; {
		c := s[i]
		if is_html_space(c) {
			space = strings.builder_len(sb) > 0
			i += 1
			continue
		}
		if space {
			strings.write_byte(&sb, ' ')
			space = false
		}
		if c == '&' {
			if end := strings.index_byte(s[i:min(len(s), i + 12)], ';'); end > 0 {
				if decoded, ok := html_entity(s[i + 1:i + end]); ok {
					strings.write_string(&sb, decoded)
					i += end + 1
					continue
				}
			}
		}
		strings.write_byte(&sb, c)
		i += 1
	}
	text := strings.to_string(sb)
	// Not ending part-way through a character.
	for len(text) > 0 && text[len(text) - 1] & 0xc0 == 0x80 {
		text = text[:len(text) - 1]
	}
	if len(text) > 0 && text[len(text) - 1] >= 0xc0 {
		text = text[:len(text) - 1]
	}
	return text
}

// The text an entity ("amp", "#39", "#x27") stands for. Temp allocator.
@(private = "file")
html_entity :: proc(name: string) -> (text: string, ok: bool) {
	switch name {
	case "amp":
		return "&", true
	case "lt":
		return "<", true
	case "gt":
		return ">", true
	case "quot":
		return "\"", true
	case "apos":
		return "'", true
	case "nbsp":
		return " ", true
	}
	if len(name) < 2 || name[0] != '#' {
		return "", false
	}
	n: int
	parsed: bool
	if name[1] == 'x' || name[1] == 'X' {
		n, parsed = strconv.parse_int(name[2:], 16)
	} else {
		n, parsed = strconv.parse_int(name[1:], 10)
	}
	if !parsed || n <= 0 || n > 0x10ffff || n >= 0xd800 && n <= 0xdfff {
		return "", false
	}
	return fmt.tprintf("%r", rune(n)), true
}

// An absolute http(s) address for `link` as written on page `page`, or "".
// Allocated with the temp allocator.
resolve_link :: proc(link, page: string) -> string {
	switch {
	case link == "":
		return ""
	case strings.has_prefix(link, "https://"), strings.has_prefix(link, "http://"):
		return link
	case strings.has_prefix(link, "//"):
		return strings.concatenate({"https:", link}, context.temp_allocator)
	case strings.has_prefix(link, "/"):
		scheme, _, rest := strings.partition(page, "://")
		host := rest
		if end := strings.index_any(rest, "/?#"); end >= 0 {
			host = rest[:end]
		}
		return strings.concatenate({scheme, "://", host, link}, context.temp_allocator)
	}
	return ""
}

// "example.com" from "https://www.example.com/x". Points into `url`.
link_host :: proc(url: string) -> string {
	_, _, rest := strings.partition(url, "://")
	if end := strings.index_any(rest, "/?#:"); end >= 0 {
		rest = rest[:end]
	}
	return strings.trim_prefix(rest, "www.")
}

// The path of `url` ("/videos/1"), without its query or fragment. Points into it.
@(private = "file")
link_path :: proc(url: string) -> string {
	_, _, rest := strings.partition(url, "://")
	start := strings.index_byte(rest, '/')
	if start < 0 {
		return "/"
	}
	path := rest[start:]
	if end := strings.index_any(path, "?#"); end >= 0 {
		path = path[:end]
	}
	return path
}

// Whether `url` is straight to a picture.
@(private = "file")
image_link :: proc(url: string) -> bool {
	path := ascii_lower(link_path(url))
	for ext in ([]string{".png", ".jpg", ".jpeg", ".gif", ".webp"}) {
		if strings.has_suffix(path, ext) {
			return true
		}
	}
	return false
}

@(private = "file")
youtube_link :: proc(url: string) -> bool {
	host := ascii_lower(link_host(url))
	return host == "youtu.be" || host == "youtube.com" || host == "m.youtube.com" || host == "music.youtube.com"
}

@(private = "file")
is_twitch_host :: proc(host: string) -> bool {
	return host == "twitch.tv" || host == "m.twitch.tv" || host == "go.twitch.tv"
}

// A clip's slug from "clips.twitch.tv/Slug" or "twitch.tv/channel/clip/Slug".
twitch_clip_slug :: proc(url: string) -> (slug: string, ok: bool) {
	host := ascii_lower(link_host(url))
	parts := strings.split(strings.trim(link_path(url), "/"), "/", context.temp_allocator)
	switch {
	case host == "clips.twitch.tv" && len(parts) == 1:
		slug = parts[0]
	case is_twitch_host(host) && len(parts) == 3 && parts[1] == "clip":
		slug = parts[2]
	case:
		return "", false
	}
	if slug == "" {
		return "", false
	}
	for c in slug {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
			return "", false
		}
	}
	return slug, true
}

// A past broadcast's ID from "twitch.tv/videos/123".
twitch_video_id :: proc(url: string) -> (id: string, ok: bool) {
	if !is_twitch_host(ascii_lower(link_host(url))) {
		return "", false
	}
	parts := strings.split(strings.trim(link_path(url), "/"), "/", context.temp_allocator)
	if len(parts) != 2 || parts[0] != "videos" || parts[1] == "" {
		return "", false
	}
	for c in parts[1] {
		if c < '0' || c > '9' {
			return "", false
		}
	}
	return parts[1], true
}

// A clip from Helix's Get Clips. Owned strings.
parse_clip_preview :: proc(body: []byte) -> (p: Link_Preview, ok: bool) {
	Clips :: struct {
		data: []struct {
			title:            string,
			broadcaster_name: string,
			creator_name:     string,
			view_count:       int,
			duration:         f64,
			thumbnail_url:    string,
		},
	}
	clips: Clips
	if json.unmarshal(body, &clips, allocator = context.temp_allocator) != nil || len(clips.data) == 0 {
		return {}, false
	}
	c := clips.data[0]
	p = {
		state       = .Ready,
		title       = strings.clone(c.title),
		description = fmt.aprintf("%s · clipped by %s · %s · %s views", c.broadcaster_name, c.creator_name, format_clock(int(c.duration)), format_viewers(c.view_count)),
		site        = strings.clone("Twitch clip"),
		image_url   = strings.clone(c.thumbnail_url),
	}
	return p, true
}

// A past broadcast or upload from Helix's Get Videos. Owned strings.
parse_video_preview :: proc(body: []byte) -> (p: Link_Preview, ok: bool) {
	Videos :: struct {
		data: []struct {
			title:         string,
			user_name:     string,
			view_count:    int,
			duration:      string,
			thumbnail_url: string,
		},
	}
	videos: Videos
	if json.unmarshal(body, &videos, allocator = context.temp_allocator) != nil || len(videos.data) == 0 {
		return {}, false
	}
	v := videos.data[0]
	thumbnail, _ := strings.replace_all(v.thumbnail_url, "%{width}", "640", context.temp_allocator)
	thumbnail, _ = strings.replace_all(thumbnail, "%{height}", "360", context.temp_allocator)
	p = {
		state       = .Ready,
		title       = strings.clone(v.title),
		description = fmt.aprintf("%s · %s · %s views", v.user_name, v.duration, format_viewers(v.view_count)),
		site        = strings.clone("Twitch video"),
		image_url   = strings.clone(thumbnail),
	}
	return p, true
}

// A video from an oEmbed response. Owned strings.
parse_oembed_preview :: proc(body: []byte, site: string) -> (p: Link_Preview, ok: bool) {
	Oembed :: struct {
		title:         string,
		author_name:   string,
		thumbnail_url: string,
	}
	o: Oembed
	if json.unmarshal(body, &o, allocator = context.temp_allocator) != nil || o.title == "" {
		return {}, false
	}
	p = {
		state       = .Ready,
		title       = strings.clone(o.title),
		description = strings.clone(o.author_name),
		site        = strings.clone(site),
		image_url   = strings.clone(o.thumbnail_url),
	}
	return p, true
}

// `s` with A-Z made lowercase and nothing else changed, so offsets into it are
// offsets into `s`. Allocated with the temp allocator.
ascii_lower :: proc(s: string) -> string {
	b := make([]u8, len(s), context.temp_allocator)
	for i in 0 ..< len(s) {
		c := s[i]
		b[i] = c + 32 if c >= 'A' && c <= 'Z' else c
	}
	return string(b)
}

// The preview over (or under) the link at `link`, kept within `bounds`.
draw_link_preview :: proc(app: ^App, p: ^Link_Preview, link, bounds: Rect) {
	if p.state == .Failed {
		return
	}
	a := &app.assets
	r := &a.renderer
	scale := app.scale
	pad := 8 * scale
	size := CHAT_FONT_SIZE * scale
	small := BROWSE_CARD_TEXT_SIZE * scale
	width := min(LINK_PREVIEW_WIDTH * scale, bounds.w)
	inner := width - 2 * pad
	lh := line_height(r, .Regular, size)
	lh_small := line_height(r, .Regular, small)

	if p.state == .Loading {
		label := "Loading preview…"
		w := text_width(r, .Regular, small, label) + 2 * pad
		box := place_preview(link, bounds, w, lh_small + 2 * pad, scale)
		draw_preview_box(r, box, scale)
		draw_text(r, .Regular, small, box.x + pad, box.y + pad, label, CHAT_SYSTEM_TEXT)
		return
	}

	// The picture keeps its shape, as wide as the box and no taller than
	// LINK_PREVIEW_IMAGE_HEIGHT; a 16:9 space is kept while it loads.
	image: ^Image
	image_h: f32
	if p.image_url != "" && preview_image_allowed(p.image_url) {
		image = preview_image(app, p.image_url)
		switch image.state {
		case .Ready, .Evicted, .Loading:
			if image.state == .Ready && image.size.x > 0 {
				image_h = min(inner * image.size.y / image.size.x, LINK_PREVIEW_IMAGE_HEIGHT * scale)
			} else {
				image_h = inner * 9 / 16
			}
		case .Failed:
		}
	}
	title := wrap_words(a, .Bold, size, p.title, inner) if p.title != "" else nil
	if len(title) > 2 {
		title[1] = fit_text(r, .Bold, size, strings.concatenate({title[1], " ", title[2]}, context.temp_allocator), inner)
		title = title[:2]
	}
	description := wrap_words(a, .Regular, small, p.description, inner) if p.description != "" else nil
	if len(description) > 3 {
		description[2] = fit_text(r, .Regular, small, strings.concatenate({description[2], " ", description[3]}, context.temp_allocator), inner)
		description = description[:3]
	}
	height := pad + (image_h + pad if image_h > 0 else 0) + f32(len(title)) * lh + f32(len(description)) * lh_small + lh_small + pad
	box := place_preview(link, bounds, width, height, scale)
	draw_preview_box(r, box, scale)
	y := box.y + pad
	if image_h > 0 {
		if image.state == .Ready && len(image.frames) > 0 {
			image_w := min(inner, image_h * image.size.x / max(image.size.y, 1))
			texture, next := image_frame(image, a.now_ms)
			draw_image(r, texture, {box.x + pad + (inner - image_w) / 2, y, image_w, image_h})
			if next >= 0 && (a.next_frame_ms < 0 || next < a.next_frame_ms) {
				a.next_frame_ms = next
			}
		} else {
			draw_rect(r, {box.x + pad, y, inner, image_h}, CHAT_BACKGROUND)
		}
		y += image_h + pad
	}
	for line in title {
		draw_text_line(a, .Bold, size, box.x + pad, y, line, CHAT_TEXT, inner)
		y += lh
	}
	for line in description {
		draw_text_line(a, .Regular, small, box.x + pad, y, line, CHAT_TEXT, inner)
		y += lh_small
	}
	draw_text(r, .Regular, small, box.x + pad, y, fit_text(r, .Regular, small, p.site, inner), CHAT_SYSTEM_TEXT)
}

// Opaque, as the user card is: a big box over chat mustn't show it through.
@(private = "file")
draw_preview_box :: proc(r: ^Renderer, box: Rect, scale: f32) {
	draw_rect(r, box, USER_CARD_BORDER)
	draw_rect(r, {box.x + scale, box.y + scale, box.w - 2 * scale, box.h - 2 * scale}, USER_CARD_BACKGROUND)
}

// Above the link if there's room, else below it, within `bounds`.
@(private = "file")
place_preview :: proc(link, bounds: Rect, w, h, scale: f32) -> Rect {
	box := Rect{link.x, link.y - h - 4 * scale, w, h}
	if box.y < bounds.y {
		box.y = link.y + link.h + 4 * scale
	}
	box.x = clamp(box.x, bounds.x, bounds.x + bounds.w - w)
	box.y = clamp(box.y, bounds.y, max(bounds.y, bounds.y + bounds.h - h))
	return box
}
