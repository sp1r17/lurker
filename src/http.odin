package app

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:log"
import "core:net"
import "core:strings"
import "core:sync"
import "vendor:curl"

HTTP_TIMEOUT_SECONDS :: 20
// A request allowed longer than HTTP_TIMEOUT_SECONDS (a big download) still
// gives up once it's been slower than this many bytes a second for this long,
// rather than waiting out a dead connection.
HTTP_STALL_BYTES_PER_SECOND :: 1024
HTTP_STALL_SECONDS :: 30

// The most a response can hold, decompressed, unless a request allows more: the
// largest Lurker expects (emote sets, Twitch's pages and scripts) are a few MB.
// A server sending more, or a small compressed response that unpacks to
// gigabytes, has the request fail instead of using up memory.
HTTP_MAX_BYTES :: 32 * 1024 * 1024

// Set when the app is quitting: requests in flight abort instead of making the
// quit wait for them.
@(private = "file")
requests_cancelled: bool

cancel_requests :: proc() {
	sync.atomic_store(&requests_cancelled, true)
}

// libcurl calls this often during a transfer, connecting included; non-zero aborts.
@(private = "file")
check_cancelled :: proc "c" (_: rawptr, _, _, _, _: curl.off_t) -> c.int {
	return 1 if sync.atomic_load(&requests_cancelled) else 0
}

// A job worker's handle, kept between its requests so they reuse its connections:
// a new TLS connection per emote makes a big emote set slow to show.
@(private = "file", thread_local)
kept_handle: ^curl.CURL

// Keeps connections open between this thread's requests, until http_keep_end.
// For long-lived threads only (the job workers).
http_keep_begin :: proc() {
	kept_handle = curl.easy_init()
}

http_keep_end :: proc() {
	if kept_handle != nil {
		curl.easy_cleanup(kept_handle)
		kept_handle = nil
	}
}

Http_Response :: struct {
	status: int,
	// Allocated with the allocator passed to http_request.
	body:   []byte,
}

HTTP_PUBLIC_MAX_REDIRECTS :: 5

// Refuses a connection to anywhere but a public address (public_only requests).
@(private = "file")
check_public :: proc "c" (_: rawptr, primary_ip, _: cstring, _, _: c.int) -> c.int {
	context = runtime.default_context()
	return curl.PREREQFUNC_OK if ip_is_public(string(primary_ip)) else curl.PREREQFUNC_ABORT
}

// Whether `ip` (as curl writes it: "1.2.3.4" or "2001:db8::1") is a public
// address: not this computer, the local network, link-local, carrier-grade NAT,
// multicast, documentation or otherwise reserved. IPv4 carried in IPv6 (mapped,
// NAT64, 6to4) counts as the IPv4 address it carries; Teredo, whose address is
// hidden, isn't public. Anything that doesn't parse isn't.
ip_is_public :: proc(ip: string) -> bool {
	if v4, ok := net.parse_ip4_address(ip); ok {
		return ip4_is_public(v4)
	}
	v6, ok := net.parse_ip6_address(ip)
	if !ok {
		return false
	}
	words := v6
	switch {
	case words == {}:
		// ::
		return false
	case words == {0, 0, 0, 0, 0, 0, 0, 1}:
		return false
	case words[0] == 0 && words[1] == 0 && words[2] == 0 && words[3] == 0 && words[4] == 0 && (words[5] == 0xffff || words[5] == 0):
		// IPv4-mapped (::ffff:a.b.c.d) or -compatible (::a.b.c.d).
		b := transmute([16]u8)v6
		return ip4_is_public({b[12], b[13], b[14], b[15]})
	case words[0] == 0x64 && words[1] == 0xff9b && (words[2] == 0 || words[2] == 1):
		// NAT64 (64:ff9b::/96 and the local-use 64:ff9b:1::/48): an IPv6-only
		// network's way to IPv4 sites, so judged by the IPv4 address at its end.
		b := transmute([16]u8)v6
		return ip4_is_public({b[12], b[13], b[14], b[15]})
	case words[0] == 0x2002:
		// 6to4: the IPv4 address follows the prefix.
		b := transmute([16]u8)v6
		return ip4_is_public({b[2], b[3], b[4], b[5]})
	case words[0] == 0x2001 && words[1] == 0, words[0] == 0x2001 && words[1] == 0x0db8:
		// Teredo, and the documentation range.
		return false
	case words[0] & 0xfe00 == 0xfc00, words[0] & 0xffc0 == 0xfe80, words[0] & 0xff00 == 0xff00:
		// Unique local, link-local, multicast.
		return false
	}
	return true
}

@(private = "file")
ip4_is_public :: proc(a: net.IP4_Address) -> bool {
	switch {
	case a[0] == 0, a[0] == 10, a[0] == 127, a[0] >= 224:
		return false
	case a[0] == 169 && a[1] == 254, a[0] == 172 && a[1] & 0xf0 == 16, a[0] == 192 && a[1] == 168:
		return false
	case a[0] == 100 && a[1] & 0xc0 == 64:
		// Carrier-grade NAT.
		return false
	case a[0] == 198 && a[1] & 0xfe == 18:
		// Benchmarking (198.18.0.0/15).
		return false
	case a[0] == 192 && a[1] == 0 && (a[2] == 0 || a[2] == 2), a[0] == 192 && a[1] == 88 && a[2] == 99:
		// IETF protocol assignments, documentation, the old 6to4 relays.
		return false
	case a[0] == 198 && a[1] == 51 && a[2] == 100, a[0] == 203 && a[1] == 0 && a[2] == 113:
		// Documentation.
		return false
	}
	return true
}

// A blocking request, for worker threads. A non-empty `post_body` makes it a POST;
// `method` sets another ("DELETE"). A response over `max_bytes` fails it, as does
// taking longer than `timeout_seconds` in all. With `public_only`, for addresses
// anyone in chat can post, it only goes to public addresses over http(s), however
// it's redirected (see ip_is_public). With `keep_partial`, a longer response
// isn't a failure: its first `max_bytes` are kept (a page's head, for a link
// preview). curl.global_init must have been called.
http_request :: proc(
	url: string,
	headers: []string = nil,
	post_body := "",
	allocator := context.allocator,
	method := "",
	max_bytes := HTTP_MAX_BYTES,
	timeout_seconds := HTTP_TIMEOUT_SECONDS,
	public_only := false,
	keep_partial := false,
) -> (
	res: Http_Response,
	ok: bool,
) {
	h := kept_handle
	if h != nil {
		// Back to the defaults, keeping its connections.
		curl.easy_reset(h)
	} else {
		h = curl.easy_init()
		if h == nil {
			return {}, false
		}
	}
	defer if h != kept_handle {
		curl.easy_cleanup(h)
	}

	Sink :: struct {
		ctx:       runtime.Context,
		body:      [dynamic]byte,
		max_bytes: int,
		too_big:   bool,
		keep_partial: bool,
	}
	sink := Sink {
		ctx       = context,
		body      = make([dynamic]byte, allocator),
		max_bytes = max_bytes,
		keep_partial = keep_partial,
	}
	write :: proc "c" (buffer: [^]byte, size, count: c.size_t, userdata: rawptr) -> c.size_t {
		sink := (^Sink)(userdata)
		context = sink.ctx
		n := int(size * count)
		// Counted after decompression. Taking less than it was given stops curl.
		if len(sink.body) + n > sink.max_bytes {
			sink.too_big = true
			if sink.keep_partial {
				append(&sink.body, ..buffer[:sink.max_bytes - len(sink.body)])
			}
			return 0
		}
		append(&sink.body, ..buffer[:n])
		return c.size_t(n)
	}

	curl.easy_setopt(h, .URL, strings.clone_to_cstring(url, context.temp_allocator))
	curl.easy_setopt(h, .WRITEFUNCTION, write)
	curl.easy_setopt(h, .WRITEDATA, &sink)
	// Refused at once when the response says it's bigger; the write callback
	// catches one that doesn't say, or says less.
	if !keep_partial {
		curl.easy_setopt(h, .MAXFILESIZE_LARGE, curl.off_t(max_bytes))
	}
	curl.easy_setopt(h, .FOLLOWLOCATION, c.long(1))
	if public_only {
		curl.easy_setopt(h, .PROTOCOLS_STR, cstring("http,https"))
		curl.easy_setopt(h, .REDIR_PROTOCOLS_STR, cstring("http,https"))
		curl.easy_setopt(h, .MAXREDIRS, c.long(HTTP_PUBLIC_MAX_REDIRECTS))
		// Checked against where each connection actually goes, so a name that
		// resolves to the user's own network, or a redirect there, is refused.
		curl.easy_setopt(h, .PREREQFUNCTION, check_public)
	}
	curl.easy_setopt(h, .TIMEOUT, c.long(timeout_seconds))
	if timeout_seconds > HTTP_TIMEOUT_SECONDS {
		curl.easy_setopt(h, .LOW_SPEED_LIMIT, c.long(HTTP_STALL_BYTES_PER_SECOND))
		curl.easy_setopt(h, .LOW_SPEED_TIME, c.long(HTTP_STALL_SECONDS))
	}
	// Signals are process-wide; curl must not use them for timeouts on worker threads.
	curl.easy_setopt(h, .NOSIGNAL, c.long(1))
	curl.easy_setopt(h, .NOPROGRESS, c.long(0))
	curl.easy_setopt(h, .XFERINFOFUNCTION, check_cancelled)
	curl.easy_setopt(h, .USERAGENT, cstring(APP_ID))
	curl_tls_options(h)
	// Empty means every encoding curl supports (gzip, brotli...).
	curl.easy_setopt(h, .ACCEPT_ENCODING, cstring(""))

	list: ^curl.slist
	for header in headers {
		list = curl.slist_append(list, strings.clone_to_cstring(header, context.temp_allocator))
	}
	defer curl.slist_free_all(list)
	if list != nil {
		curl.easy_setopt(h, .HTTPHEADER, list)
	}
	if post_body != "" {
		curl.easy_setopt(h, .POSTFIELDS, strings.clone_to_cstring(post_body, context.temp_allocator))
	}
	if method != "" {
		curl.easy_setopt(h, .CUSTOMREQUEST, strings.clone_to_cstring(method, context.temp_allocator))
	}

	if rc := curl.easy_perform(h); rc != .E_OK && !(keep_partial && sink.too_big) {
		if rc == .E_ABORTED_BY_CALLBACK {
			delete(sink.body)
			return {}, false
		}
		if sink.too_big || rc == .E_FILESIZE_EXCEEDED {
			limit := fmt.tprintf("%d MB", max_bytes >> 20) if max_bytes >= 1 << 20 else fmt.tprintf("%d KB", max_bytes >> 10)
			log.warnf("%s is bigger than the %s allowed; not downloading it", url, limit)
			delete(sink.body)
			return {}, false
		}
		log.warnf("%s %s failed: %s", method if method != "" else "POST" if post_body != "" else "GET", url, curl.easy_strerror(rc))
		delete(sink.body)
		return {}, false
	}
	status: c.long
	curl.easy_getinfo(h, .RESPONSE_CODE, &status)
	return {status = int(status), body = sink.body[:]}, true
}

// One round trip to `host` over the network, in ms: how long a TCP connection
// to it (port 443) takes to open, less the name lookup. A fresh connection each
// time, so it's measured rather than reused. Blocking: for a job.
http_ping :: proc(host: string) -> (ms: f64, ok: bool) {
	h := curl.easy_init()
	if h == nil {
		return 0, false
	}
	defer curl.easy_cleanup(h)
	curl.easy_setopt(h, .URL, strings.clone_to_cstring(strings.concatenate({"https://", host, "/"}, context.temp_allocator), context.temp_allocator))
	curl.easy_setopt(h, .CONNECT_ONLY, c.long(1))
	curl.easy_setopt(h, .TIMEOUT, c.long(5))
	curl.easy_setopt(h, .NOSIGNAL, c.long(1))
	curl.easy_setopt(h, .NOPROGRESS, c.long(0))
	curl.easy_setopt(h, .XFERINFOFUNCTION, check_cancelled)
	curl_tls_options(h)
	if curl.easy_perform(h) != .E_OK {
		return 0, false
	}
	lookup, connect: curl.off_t
	curl.easy_getinfo(h, .NAMELOOKUP_TIME_T, &lookup)
	curl.easy_getinfo(h, .CONNECT_TIME_T, &connect)
	// In microseconds.
	return f64(connect - lookup) / 1000, connect > 0
}
