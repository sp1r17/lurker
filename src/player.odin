package app

import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "mpv"
import gl "vendor:OpenGL"
import sdl "vendor:sdl3"

// Embedded mpv, drawing into the window's OpenGL context through libmpv's render API.
// mpv calls back from its own threads; the callbacks only push SDL events, and the
// main thread does the work when they arrive.
//
// The main thread renders, so it must never wait on mpv's core (render.h,
// "Threading"): a stuck core would freeze the window. Commands are async, and
// what's playing comes from observed properties rather than mpv_get_property.
Player :: struct {
	handle:        ^mpv.Handle,
	render:        ^mpv.Render_Context,
	// SDL event types pushed when mpv has events waiting or a new frame to draw.
	events_event:  u32,
	redraw_event:  u32,
	// mpv draws into this texture, which the renderer then draws into the window.
	fbo:           u32,
	texture:       u32,
	target_size:   [2]i32,
	// What's playing, as mpv last reported it; nil while it has no value.
	position:      Maybe(f64),
	duration:      Maybe(f64),
	paused:        bool,
	// What it holds of the stream, for rewinding (live_rewind.odin).
	cache:         Player_Cache,
	// A frame step under way: mpv plays the frame, unpausing for it, and then
	// pauses again; it counts as paused throughout (player_frame_step).
	stepping:      bool,
	// The refresh rate the video is timed to; 0 for not (smooth_motion.odin).
	smooth_rate:   f64,
	// The sound's buffer is short, for that (player_set_short_buffer).
	short_buffer:  bool,
	// The upscaling shader is on for what's playing: from the Sharp setting,
	// or switched with U (player_set_upscaling).
	upscaling:     bool,
	// For the stream stats (stream_stats.odin).
	stats:         Player_Stats,
	// The audio outputs there are to choose from (audio-device-list), as mpv
	// last reported them. Owned.
	audio_devices: [dynamic]Audio_Device,
}

// An audio output: mpv's name for it, and the name people know it by. Owned.
Audio_Device :: struct {
	name:        string,
	description: string,
}

// The outputs in mpv's audio-device-list (JSON) that Lurker's audio output can
// use, replacing those in `list`: on Linux only PulseAudio's (ao=pulse), as
// mpv lists each device under PipeWire too. "auto", the system's own choice,
// isn't one: it's the setting's default.
parse_audio_devices :: proc(text: string, list: ^[dynamic]Audio_Device) {
	audio_devices_clear(list)
	devices: []struct {
		name, description: string,
	}
	if json.unmarshal_string(text, &devices, allocator = context.temp_allocator) != nil {
		return
	}
	for d in devices {
		if d.name == "auto" || (ODIN_OS == .Linux && !strings.has_prefix(d.name, "pulse/")) {
			continue
		}
		append(list, Audio_Device{strings.clone(d.name), strings.clone(d.description if d.description != "" else d.name)})
	}
}

audio_devices_clear :: proc(list: ^[dynamic]Audio_Device) {
	for d in list {
		delete(d.name)
		delete(d.description)
	}
	clear(list)
}

// Plays sound through `name` (an Audio_Device's), or the system's choice for
// "". A device that isn't there now leaves it to the system too.
player_set_audio_device :: proc(p: ^Player, name: string) {
	player_command(p, {"set", "audio-device", strings.clone_to_cstring(name if name != "" else "auto", context.temp_allocator)})
}

// Shows the video `ms` later than the sound would have it, for headphones that
// play it late (Bluetooth): mpv's audio-delay, negative for the video's.
player_set_audio_delay :: proc(p: ^Player, ms: int) {
	player_command(p, {"set", "audio-delay", fmt.ctprintf("%.3f", -f64(ms) / 1000)})
}

// How playback is going, as mpv last reported it, for the stream stats. Reset
// with each file played; nil while mpv has no value.
Player_Stats :: struct {
	width:           Maybe(i64),
	height:          Maybe(i64),
	fps:             Maybe(f64),
	// mpv's names ("h264"; "vaapi", "no"). Owned.
	codec:           string,
	hwdec:           string,
	// Bits per second, as the demuxer measures them.
	video_bitrate:   Maybe(f64),
	audio_bitrate:   Maybe(f64),
	// Bytes per second coming in, now; and in all, since the file was loaded
	// (time.tick_now), which gives the average.
	net_speed:       Maybe(f64),
	received:        f64,
	loaded_at:       time.Tick,
	speed_at:        time.Tick,
	// Seconds buffered ahead.
	buffer:          Maybe(f64),
	// Frames dropped to keep up: by the video output, and by the decoder.
	dropped:         i64,
	decoder_dropped: i64,
}

@(private = "file")
STATS_PROPERTIES := [?]struct {
	name:   cstring,
	format: mpv.Format,
} {
	{"video-params/w", .Int64},
	{"video-params/h", .Int64},
	{"estimated-vf-fps", .Double},
	{"video-format", .String},
	{"hwdec-current", .String},
	{"video-bitrate", .Double},
	{"audio-bitrate", .Double},
	{"cache-speed", .Double},
	{"demuxer-cache-duration", .Double},
	{"frame-drop-count", .Int64},
	{"decoder-frame-drop-count", .Int64},
}

@(private = "file")
stats_reset :: proc(s: ^Player_Stats) {
	delete(s.codec)
	delete(s.hwdec)
	s^ = {}
	s.loaded_at = time.tick_now()
	s.speed_at = s.loaded_at
}

Player_Error :: enum {
	None,
	Create_Failed,
	Init_Failed,
	Render_Init_Failed,
}

// Must be called with the window's OpenGL context current.
player_init :: proc(p: ^Player) -> Player_Error {
	first := sdl.RegisterEvents(2)
	p.events_event = first
	p.redraw_event = first + 1

	p.handle = mpv.create()
	if p.handle == nil {
		return .Create_Failed
	}
	mpv.set_option_string(p.handle, "vo", "libmpv")
	mpv.set_option_string(p.handle, "hwdec", "auto-safe")
	when ODIN_OS == .Linux {
		// Through pipewire-pulse rather than PipeWire directly: mpv 0.41's PipeWire
		// output can hang for good while closing when the audio graph changes,
		// taking mpv's core with it. The trailing comma falls back to the others.
		// The Flatpak's mpv is built without PipeWire too, as mpv also opens it
		// to list audio devices.
		mpv.set_option_string(p.handle, "ao", "pulse,")
	}
	// Twitch's closed captions come inside the video (EIA-608), which mpv
	// offers as a subtitle track once it has seen some: made up front instead,
	// for streams whose captions start later or that were probed too briefly
	// (low latency). Off until asked for (player_set_captions): left to mpv,
	// some versions turned them on by themselves.
	mpv.set_option_string(p.handle, "sub-create-cc-track", "yes")
	mpv.set_option_string(p.handle, "sid", "no")
	// On a dark box, as captions are on TV: outlined white text was lost over
	// bright pictures.
	mpv.set_option_string(p.handle, "sub-border-style", "background-box")
	// "warn" includes a harmless ffmpeg warning for every Twitch segment.
	mpv.request_log_messages(p.handle, "error")
	if err := mpv.initialize(p.handle); err < 0 {
		log.errorf("mpv init failed: %s", mpv.error_string(err))
		mpv.terminate_destroy(p.handle)
		return .Init_Failed
	}

	gl_init := mpv.Opengl_Init_Params {
		get_proc_address = proc "c" (_: rawptr, name: cstring) -> rawptr {
			return rawptr(sdl.GL_GetProcAddress(name))
		},
	}
	api_type: cstring = mpv.RENDER_API_TYPE_OPENGL
	params := [?]mpv.Render_Param {
		{.Api_Type, rawptr(api_type)},
		{.Opengl_Init_Params, &gl_init},
		{},
	}
	if err := mpv.render_context_create(&p.render, p.handle, raw_data(params[:])); err < 0 {
		log.errorf("mpv render init failed: %s", mpv.error_string(err))
		mpv.terminate_destroy(p.handle)
		return .Render_Init_Failed
	}

	mpv.observe_property(p.handle, 0, "time-pos", .Double)
	mpv.observe_property(p.handle, 0, "duration", .Double)
	mpv.observe_property(p.handle, 0, "pause", .Flag)
	mpv.observe_property(p.handle, 0, "audio-device-list", .String)
	mpv.observe_property(p.handle, 0, "demuxer-cache-state", .String)
	for prop in STATS_PROPERTIES {
		mpv.observe_property(p.handle, 0, prop.name, prop.format)
	}
	mpv.set_wakeup_callback(p.handle, push_event, rawptr(uintptr(p.events_event)))
	mpv.render_context_set_update_callback(p.render, push_event, rawptr(uintptr(p.redraw_event)))
	return .None
}

@(private = "file")
push_event :: proc "c" (event_type: rawptr) {
	e: sdl.Event
	e.type = sdl.EventType(u32(uintptr(event_type)))
	// Fails only when SDL's event queue is full; mpv calls again with its next event.
	_ = sdl.PushEvent(&e)
}

// Must be called with the window's OpenGL context current.
player_destroy :: proc(p: ^Player) {
	// The render context goes first: it holds GL objects and keeps the core alive.
	mpv.render_context_free(p.render)
	mpv.terminate_destroy(p.handle)
	stats_reset(&p.stats)
	audio_devices_clear(&p.audio_devices)
	delete(p.audio_devices)
	gl.DeleteFramebuffers(1, &p.fbo)
	gl.DeleteTextures(1, &p.texture)
}

// mpv's built-in low-latency profile, minus single-threaded decoding (which can
// drop frames at 1080p60) and skipping stream probing (which could miss the audio
// in what streamlink sends); and minus its video-sync and interpolation, which
// are mpv's defaults, so that only player_set_smooth sets them: mpv would undo
// a change made meanwhile when the file ends.
LOW_LATENCY_OPTIONS :: "audio-buffer=0,stream-buffer-size=4k,demuxer-lavf-o-add=fflags=+nobuffer,demuxer-lavf-analyzeduration=0.1,video-latency-hacks=yes"

// The buffers low latency offers (Layout.latency_buffer_ms), in ms: none, or
// that much video waited for before playing, which then stays in hand to ride
// out the stream arriving unevenly. Streamlink's first segments come in a burst
// of about a second, so a smaller one would change nothing; above that, each
// second more is about a second further behind (measured: 1.5 s behind with
// none, 2.5 s with 2 s, 3.5 s with 3 s).
LOW_LATENCY_BUFFERS :: [?]int{0, 2000, 3000, 4000}

// What mpv keeps of a live stream in memory: what's played, for rewinding (about
// 100 s at 8 Mbit/s), and up to LIVE_AHEAD_BYTES still to play. There's room for
// more ahead than back, as rewinding turns what's behind into what's ahead, and
// mpv stops reading the stream once that's full, which then falls behind live.
LIVE_BACK_BYTES :: 100 * 1024 * 1024
LIVE_AHEAD_BYTES :: 200 * 1024 * 1024

// As those, for each of the extra streams (multi.odin), which can't be rewound.
EXTRA_BACK_BYTES :: 16 * 1024 * 1024
EXTRA_AHEAD_BYTES :: 50 * 1024 * 1024

// What mpv does to the picture (Layout.video_enhancement).
Video_Enhancement :: enum {
	Off,
	// Debanding, against the banding Twitch's compression leaves in skies and
	// gradients, and sharper scaling than mpv's default.
	Balanced,
	// Balanced, and NVIDIA Image Scaling (NIS) for the picture's brightness (the
	// colour stays with Balanced's scaler): when the video is drawn bigger than
	// its size, such as 720p in a 1080p window or 1080p in fullscreen at 1440p,
	// its scaler, which follows edges and sharpens what it scales; otherwise its
	// sharpening alone. Each shader's own condition picks which one runs.
	// Compute shaders, so not on macOS, whose OpenGL stops at 4.1.
	Sharp,
}

VIDEO_ENHANCEMENT_LABELS :: [Video_Enhancement]string {
	.Off      = "Off",
	.Balanced = "Balanced",
	.Sharp    = "Sharp",
}

// Whether this system can upscale: mpv runs NIS as a compute shader, which
// needs OpenGL 4.3.
UPSCALE_SUPPORTED :: ODIN_OS != .Darwin

// NVScaler and NVSharpen, NVIDIA Image Scaling v1.0.3 (MIT), as ported to mpv
// by agyild: gist.github.com/agyild/7e8951915b2bf24526a9343d951db214.
@(private = "file")
UPSCALE_SCALER :: #load("../assets/shaders/NVScaler.glsl")
@(private = "file")
UPSCALE_SHARPEN :: #load("../assets/shaders/NVSharpen.glsl")
// The file mpv reads, in the cache: UPSCALE_COPY_PASS, then both shaders, the
// scaler last: a texture's data runs to the next //! line, so the comments
// at the top of the sharpener would end up in the scaler's tables. A copy
// already there is used as is, so the name changes with what's in it.
@(private = "file")
UPSCALE_SHADER_NAME :: "NIS-1.0.3-lurker.glsl"
// A pass that draws the luma into a texture of mpv's own, for NIS to read.
// Reading the hardware decoder's texture straight (NVDEC, measured with
// FSRCNNX) turns the picture into black and white blotches. Debanding happens
// to make this copy, so it only showed when U turned upscaling on with the
// setting Off. One of the two shaders always runs, so this does too.
@(private = "file")
UPSCALE_COPY_PASS :: `//!HOOK LUMA
//!BIND HOOKED
//!DESC copy the decoder's luma for NIS

vec4 hook() {
	return HOOKED_texOff(0);
}

`

// Debanding with mpv's default strength, and its sharpest scaler for both the
// picture and its colour, which Twitch sends at half the resolution.
@(private = "file")
BALANCED_OPTIONS :: "deband=yes,scale=ewa_lanczossharp,cscale=ewa_lanczossharp"

// How much bigger than its size the video must be drawn for NIS to scale it,
// not only sharpen it: the shaders' own condition (drawn in more pixels than it
// has), for the stats to tell which runs.
UPSCALE_MIN_FACTOR :: 1.0

// The options for `v`, for this file only ("" for none), and whether they
// include the upscaling shader. Allocated with the temp allocator.
video_options :: proc(v: Video_Enhancement) -> (options: string, upscaling: bool) {
	switch v {
	case .Off:
		return "", false
	case .Balanced:
		return BALANCED_OPTIONS, false
	case .Sharp:
		path, ok := upscale_shader_path()
		if !ok {
			return BALANCED_OPTIONS, false
		}
		// mpv's %length% quoting, should the path have a comma.
		return fmt.tprintf("%s,glsl-shaders=%%%d%%%s", BALANCED_OPTIONS, len(path), path), true
	}
	return "", false
}

// Turns the upscaling shader on or off for what's playing, for comparing the
// two on the same picture; the next file gets the setting's again. Returns
// false if the shader can't be had.
player_set_upscaling :: proc(p: ^Player, on: bool) -> bool {
	if !on {
		player_command(p, {"set", "glsl-shaders", ""})
		p.upscaling = false
		return true
	}
	path := upscale_shader_path() or_return
	player_command(p, {"set", "glsl-shaders", strings.clone_to_cstring(path, context.temp_allocator)})
	p.upscaling = true
	return true
}

// The bundled upscaling shader, as a file in the cache for mpv to read, written
// unless it's there already (cache pruning may have removed it). Allocated with
// the temp allocator.
@(private = "file")
upscale_shader_path :: proc() -> (path: string, ok: bool) {
	if !UPSCALE_SUPPORTED {
		return "", false
	}
	dir := cache_dir() or_return
	joined, err := filepath.join({dir, UPSCALE_SHADER_NAME}, context.temp_allocator)
	if err != nil {
		return "", false
	}
	if !os.exists(joined) {
		cache_store(joined, transmute([]byte)strings.concatenate({UPSCALE_COPY_PASS, string(UPSCALE_SHARPEN), "\n", string(UPSCALE_SCALER)}, context.temp_allocator))
	}
	if !os.exists(joined) {
		log.warn("can't write the upscaling shader: upscaling is off")
		return "", false
	}
	return joined, true
}

// Plays live stream `url`. With `low_latency`, mpv buffers as little as it can, or
// `buffer_ms` of video; `video` is what it does to the picture. The options
// apply to this file only, so they're gone with the next.
player_load :: proc(p: ^Player, url: string, low_latency := false, buffer_ms := 0, video := Video_Enhancement.Off) {
	stats_reset(&p.stats)
	options := make([dynamic]string, context.temp_allocator)
	append(&options, fmt.tprintf("demuxer-max-back-bytes=%d,demuxer-max-bytes=%d,demuxer-donate-buffer=no", LIVE_BACK_BYTES, LIVE_AHEAD_BYTES))
	if low_latency {
		// The cache is for rewinding, and adds no latency (measured) when nothing
		// waits for it. Without it, mpv would also stop reading while rewound.
		cache := "cache=yes,cache-pause=no"
		if buffer_ms > 0 {
			cache = fmt.tprintf("cache=yes,cache-pause=yes,cache-pause-initial=yes,cache-pause-wait=%.1f", f64(buffer_ms) / 1000)
		}
		append(&options, cache, LOW_LATENCY_OPTIONS)
	}
	v, upscaling := video_options(video)
	if v != "" {
		append(&options, v)
	}
	p.upscaling = upscaling
	load_with_options(p, url, options[:])
}

// Plays live stream `url` beside another (multi.odin), keeping less of it.
player_load_extra :: proc(p: ^Player, url: string) {
	stats_reset(&p.stats)
	limits := fmt.tprintf("demuxer-max-back-bytes=%d,demuxer-max-bytes=%d,demuxer-donate-buffer=no", EXTRA_BACK_BYTES, EXTRA_AHEAD_BYTES)
	load_with_options(p, url, {limits, "ytdl=no"})
}

// Plays `url` to be looked at only (a preview): no audio track decoded at all,
// and no yt-dlp trying the address when it doesn't load. streamlink hands a
// live stream over in bursts, so mpv waits for 2 s of it before starting (or
// going on after running dry): started on the first bytes, it ran dry within
// seconds and stopped for about 2 s at a time.
player_load_silent :: proc(p: ^Player, url: string) {
	stats_reset(&p.stats)
	load_with_options(p, url, {"aid=no", "ytdl=no", "cache-pause-initial=yes", "cache-pause-wait=2"})
}

// Plays `url` from `start` seconds in (for a past broadcast). With
// `online_segments`, `url` is a local playlist whose segments are on the web,
// which FFmpeg only fetches from a local playlist when told to.
player_load_at :: proc(p: ^Player, url: string, start: f64, online_segments := false, video := Video_Enhancement.Off) {
	stats_reset(&p.stats)
	options := make([dynamic]string, context.temp_allocator)
	append(&options, fmt.tprintf("start=%.1f", start))
	if online_segments {
		// mpv's %length% quoting, for the commas in the value.
		whitelist :: "protocol_whitelist=[file,http,https,tcp,tls,crypto]"
		append(&options, fmt.tprintf("demuxer-lavf-o-add=%%%d%%%s", len(whitelist), whitelist))
	}
	v, upscaling := video_options(video)
	if v != "" {
		append(&options, v)
	}
	p.upscaling = upscaling
	load_with_options(p, url, options[:])
}

// loadfile with per-file options, joined with commas.
@(private = "file")
load_with_options :: proc(p: ^Player, url: string, options: []string) {
	// A step through the last video doesn't carry over.
	p.stepping = false
	p.cache = {}
	curl := strings.clone_to_cstring(url, context.temp_allocator)
	if len(options) == 0 {
		player_command(p, {"loadfile", curl})
		return
	}
	joined := strings.join(options, ",", context.temp_allocator)
	player_command(p, {"loadfile", curl, "replace", "-1", strings.clone_to_cstring(joined, context.temp_allocator)})
}

// Where playback is, in seconds, if anything's playing.
player_position :: proc(p: ^Player) -> (seconds: f64, ok: bool) {
	return p.position.?
}

// How long what's playing is, in seconds, if mpv knows.
player_duration :: proc(p: ^Player) -> (seconds: f64, ok: bool) {
	return p.duration.?
}

// Whether mpv is paused, or stepping a frame and about to be again.
player_paused :: proc(p: ^Player) -> bool {
	return p.paused || p.stepping
}

// A frame on, or back with `back`, pausing first, as in mpv.
player_frame_step :: proc(p: ^Player, back: bool) {
	p.stepping = true
	player_command(p, {"frame-back-step" if back else "frame-step"})
}

// mpv keeps the speed from one file to the next.
player_set_speed :: proc(p: ^Player, speed: f64) {
	player_command(p, {"set", "speed", fmt.ctprintf("%.2f", speed)})
}

// Times the video to a screen refreshing at `rate` Hz, blending frames where they
// fall between refreshes; or, with 0, to the sound, as mpv does by default.
player_set_smooth :: proc(p: ^Player, rate: f64) {
	if rate == p.smooth_rate {
		return
	}
	p.smooth_rate = rate
	if rate > 0 {
		log.infof("smooth motion at %.3f Hz", rate)
		player_command(p, {"set", "display-fps-override", fmt.ctprintf("%.6f", rate)})
		player_command(p, {"set", "video-sync", "display-resample"})
		player_command(p, {"set", "interpolation", "yes"})
	} else {
		log.info("smooth motion off")
		player_command(p, {"set", "interpolation", "no"})
		player_command(p, {"set", "video-sync", "audio"})
		player_command(p, {"set", "display-fps-override", "0"})
	}
}

// mpv's own pulse-buffer, and a shorter one, in ms.
@(private = "file")
PULSE_BUFFER :: "100"
@(private = "file")
PULSE_BUFFER_SHORT :: "40"

// Shortens PulseAudio's buffer, for smooth motion, or sets it back. With mpv's
// own, PipeWire can play sound in blocks of 43 ms, and the sound's position is
// off by up to 30 ms either way. Timed to the screen, mpv corrects anything over
// 20 ms by dropping or repeating frames: about 8 dropped a second at 240 Hz.
// Opens the sound output again, so it's only for when the setting or what's
// playing changes, not the window.
player_set_short_buffer :: proc(p: ^Player, short: bool) {
	when ODIN_OS == .Linux {
		if short == p.short_buffer {
			return
		}
		p.short_buffer = short
		player_command(p, {"set", "pulse-buffer", PULSE_BUFFER_SHORT if short else PULSE_BUFFER})
		player_command(p, {"ao-reload"})
	}
}

// Shows the stream's closed captions, or hides them; for what's playing and
// what's next. A stream without any shows nothing either way.
player_set_captions :: proc(p: ^Player, on: bool) {
	player_command(p, {"set", "sid", "1" if on else "no"})
}

// Readies a player for a stream beside the one being watched (multi.odin):
// playing, at normal speed, unheard, without captions, and timed as mpv does
// by default.
player_set_behind :: proc(p: ^Player) {
	player_command(p, {"set", "mute", "yes"})
	p.stepping = false
	player_command(p, {"set", "pause", "no"})
	player_set_speed(p, 1)
	player_set_smooth(p, 0)
	player_set_short_buffer(p, false)
	player_set_captions(p, false)
}

// Pauses, or plays on.
player_toggle_pause :: proc(p: ^Player) {
	p.stepping = false
	player_command(p, {"cycle", "pause"})
}

@(private = "file")
property_changed :: proc(p: ^Player, prop: ^mpv.Event_Property) {
	number: Maybe(f64)
	integer: Maybe(i64)
	text: string
	#partial switch prop.format {
	case .Double:
		number = (^f64)(prop.data)^
	case .Int64:
		integer = (^i64)(prop.data)^
	case .String:
		text = string((^cstring)(prop.data)^)
	}
	s := &p.stats
	switch string(prop.name) {
	case "video-params/w":
		s.width = integer
	case "video-params/h":
		s.height = integer
	case "estimated-vf-fps":
		s.fps = number
	case "video-format":
		delete(s.codec)
		s.codec = strings.clone(text)
	case "hwdec-current":
		delete(s.hwdec)
		s.hwdec = strings.clone(text)
	case "video-bitrate":
		s.video_bitrate = number
	case "audio-bitrate":
		s.audio_bitrate = number
	case "cache-speed":
		// What came in since the last report, at the speed it reported.
		now := time.tick_now()
		if speed, ok := s.net_speed.?; ok {
			s.received += speed * time.duration_seconds(time.tick_diff(s.speed_at, now))
		}
		s.net_speed = number
		s.speed_at = now
	case "demuxer-cache-duration":
		s.buffer = number
	case "frame-drop-count":
		s.dropped = integer.? or_else 0
	case "decoder-frame-drop-count":
		s.decoder_dropped = integer.? or_else 0
	case "time-pos":
		p.position = number
	case "duration":
		p.duration = number
	case "demuxer-cache-state":
		p.cache = parse_player_cache(text)
	case "audio-device-list":
		parse_audio_devices(text, &p.audio_devices)
	case "pause":
		p.paused = prop.format == .Flag && (^i32)(prop.data)^ != 0
		if p.paused {
			p.stepping = false
		}
	}
}

// FFmpeg's dynaudnorm: raises quiet stretches and lowers loud ones, a frame
// (`f`, ms) at a time, smoothed over `g` frames; at most `m` times louder, so
// silence doesn't turn into hiss. mpv keeps it in sync with the video, but it
// holds back about f × g ms of sound, which adds that much latency (measured
// with low latency: +2.8 s at its f=250:g=11, +15.8 s at its defaults). Half a
// second is too little to measure against how latency varies between runs.
NORMALIZE_FILTER :: "lavfi=[dynaudnorm=f=100:g=5:m=5]"

// Turns loudness normalization on or off, for what's playing and what's next.
player_set_normalize :: proc(p: ^Player, on: bool) {
	player_command(p, {"set", "af", NORMALIZE_FILTER if on else ""})
}

// Writes what mpv keeps of the stream from `start` to `end` (seconds) to
// `path`, in the format of its extension, replacing what's there. .Dumped comes
// once mpv is done, whether or not it worked; not if this is false.
player_dump :: proc(p: ^Player, start, end: f64, path: string) -> bool {
	argv := [?]cstring{"dump-cache", fmt.ctprintf("%.3f", start), fmt.ctprintf("%.3f", end), strings.clone_to_cstring(path, context.temp_allocator), nil}
	if err := mpv.command_async(p.handle, DUMP_REPLY, raw_data(argv[:])); err < 0 {
		log.warnf("mpv can't save the stream: %s", mpv.error_string(err))
		return false
	}
	return true
}

// Tells player_dump's reply from other commands', which have 0.
@(private = "file")
DUMP_REPLY :: 1

player_command :: proc(p: ^Player, args: []cstring) {
	argv := make([]cstring, len(args) + 1, context.temp_allocator)
	copy(argv, args)
	if err := mpv.command_async(p.handle, 0, raw_data(argv)); err < 0 {
		log.warnf("mpv command %v failed: %s", args, mpv.error_string(err))
	}
}

Player_Event :: enum {
	Shutdown,
	// The stream's first frame is ready to show. ("file-loaded" comes before
	// that: the texture would still hold the last stream's frame.)
	Playing,
	// The stream reached its end, or failed (the reason is logged).
	Ended,
	// mpv is done with player_dump.
	Dumped,
}

// The video's current picture at its own size, without Lurker's UI: RGBA rows,
// top first, opaque. mpv draws it again into a texture that size, and it's read
// back; mpv's own screenshot command can't read a picture the hardware decoder
// still holds (NVDEC: "cuda not supported by libswscale"). Must be called with
// the window's OpenGL context current.
player_capture :: proc(p: ^Player, allocator := context.allocator) -> (pixels: []u8, size: [2]i32, ok: bool) {
	w := i32(p.stats.width.? or_else 0)
	h := i32(p.stats.height.? or_else 0)
	if w <= 0 || h <= 0 || p.render == nil {
		return nil, {}, false
	}
	fbo, texture: u32
	gl.GenFramebuffers(1, &fbo)
	gl.GenTextures(1, &texture)
	defer {
		gl.DeleteFramebuffers(1, &fbo)
		gl.DeleteTextures(1, &texture)
	}
	gl.BindTexture(gl.TEXTURE_2D, texture)
	gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
	gl.BindFramebuffer(gl.FRAMEBUFFER, fbo)
	gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0)
	target := mpv.Opengl_Fbo{fbo = i32(fbo), w = w, h = h}
	// As player_render: the first row read is the picture's top. And now,
	// rather than when the frame is due.
	flip_y: i32 = 0
	block: i32 = 0
	params := [?]mpv.Render_Param{{.Opengl_Fbo, &target}, {.Flip_Y, &flip_y}, {.Block_For_Target_Time, &block}, {}}
	mpv.render_context_render(p.render, raw_data(params[:]))
	pixels = make([]u8, int(w) * int(h) * 4, allocator)
	gl.BindFramebuffer(gl.FRAMEBUFFER, fbo)
	gl.PixelStorei(gl.PACK_ALIGNMENT, 1)
	gl.ReadPixels(0, 0, w, h, gl.RGBA, gl.UNSIGNED_BYTE, raw_data(pixels))
	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
	for i := 3; i < len(pixels); i += 4 {
		pixels[i] = 255
	}
	return pixels, {w, h}, true
}
Player_Events :: bit_set[Player_Event]

// Handles mpv's waiting events, returning the ones the app acts on.
player_handle_events :: proc(p: ^Player) -> (events: Player_Events) {
	for {
		e := mpv.wait_event(p.handle, 0)
		#partial switch e.event_id {
		case .None:
			return
		case .Shutdown:
			events += {.Shutdown}
			return
		case .Playback_Restart:
			events += {.Playing}
		case .Property_Change:
			property_changed(p, (^mpv.Event_Property)(e.data))
		case .Log_Message:
			m := (^mpv.Event_Log_Message)(e.data)
			// One for every packet once the disk is full, hundreds for a clip;
			// clip.odin says it once.
			if strings.has_prefix(string(m.text), "Failed writing packet") {
				continue
			}
			log.warnf("mpv %s: %s", m.prefix, strings.trim_right_space(string(m.text)))
		case .End_File:
			end := (^mpv.Event_End_File)(e.data)
			// .Stop is us stopping it; not an end to report.
			#partial switch end.reason {
			case .Error:
				log.warnf("playback stopped: %s", mpv.error_string(end.error))
				events += {.Ended}
			case .EOF:
				events += {.Ended}
			}
		case .Command_Reply:
			if e.error < 0 {
				log.warnf("mpv command failed: %s", mpv.error_string(e.error))
			}
			if e.reply_userdata == DUMP_REPLY {
				events += {.Dumped}
			}
		}
	}
}

// Whether mpv has a new frame since the last draw.
player_wants_redraw :: proc(p: ^Player) -> bool {
	return .Frame in mpv.render_context_update(p.render)
}

// Sizes the texture mpv draws into, and draws the current frame into it again.
player_resize :: proc(p: ^Player, size: [2]i32) {
	if size == p.target_size {
		return
	}
	if p.texture == 0 {
		gl.GenFramebuffers(1, &p.fbo)
		gl.GenTextures(1, &p.texture)
	}
	gl.BindTexture(gl.TEXTURE_2D, p.texture)
	gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, size.x, size.y, 0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
	gl.BindFramebuffer(gl.FRAMEBUFFER, p.fbo)
	gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, p.texture, 0)
	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
	p.target_size = size
	player_render(p)
}

// Clears the player's texture to black. Rendering can't do it when a stream stops:
// mpv takes "stop" asynchronously, so it would draw the stopped stream's last
// frame again.
player_clear :: proc(p: ^Player) {
	if p.texture == 0 {
		return
	}
	gl.BindFramebuffer(gl.FRAMEBUFFER, p.fbo)
	gl.ClearColor(0, 0, 0, 1)
	gl.Clear(gl.COLOR_BUFFER_BIT)
	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
}

// Draws mpv's current frame into the player's texture.
player_render :: proc(p: ^Player) {
	if p.texture == 0 {
		return
	}
	fbo := mpv.Opengl_Fbo {
		fbo = i32(p.fbo),
		w   = p.target_size.x,
		h   = p.target_size.y,
	}
	// Unflipped, the texture's first row is the image's top, which is how the
	// renderer maps textures.
	flip_y: i32 = 0
	// Not waiting for the frame's display time: the update callback already says
	// when one is due, and waiting held every redraw (a chat box being dragged,
	// say) to the video's frame rate on a faster screen.
	block: i32 = 0
	params := [?]mpv.Render_Param{{.Opengl_Fbo, &fbo}, {.Flip_Y, &flip_y}, {.Block_For_Target_Time, &block}, {}}
	mpv.render_context_render(p.render, raw_data(params[:]))
}

player_report_swap :: proc(p: ^Player) {
	mpv.render_context_report_swap(p.render)
}
