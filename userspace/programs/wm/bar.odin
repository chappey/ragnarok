package wm

import "base:intrinsics"
import "lib:draw"
import "lib:proto"
import "lib:sys"
import "lib:theme"

// The bar at the bottom: workspaces and the load of the machine, the name of the window, the services
// and the clock.

BAR_ROWS_MOST :: 96

g_bar: Rect // no width while a window fills the screen
g_bar_buffer: proto.Buffer
g_pills: [Pill]Rect // in the bar
g_bar_shown: Bar // to see if there is something new. Zeroes, which have no time, differ from all
g_telemetry: ^proto.Telemetry
g_notice: Notice
g_load: struct {
	version:         u64,
	now_us, idle_us: u64,
	percent:         int,
}

Pill :: enum {
	Tabs,
	Load,
	Title,
	Net,
	Volume,
	Clock,
}

Bar :: struct {
	workspace:   int,
	used:        [WORKSPACES]bool,
	percent:     int,
	mebibytes:   u64,
	title:       [64]u8,
	title_count: int,
	color:       u32, // of the title
	net, audio:  proto.Name,
	second:      i64,
}

// What a program that we started said at its end. It is in the place of the title for a while.
Notice :: struct {
	text:     [64]u8,
	count:    int,
	failed:   bool,
	until_us: u64,
}

NOTICE_US :: u64(5_000_000) // our choice

notice_show :: proc "contextless" (text: string, failed: bool) {
	g_notice = {failed = failed, until_us = proto.now_us() + NOTICE_US}
	g_notice.count = copy(g_notice.text[:], text)
}

// Gives it the place that suits the screen.
bar_fit :: proc "contextless" () {
	g_bar = {theme.GAP_OUT, 0, g_screen.w - 2 * theme.GAP_OUT, min(g_text.height + 2 * theme.GAP_OUT, BAR_ROWS_MOST)}
	g_bar.y = g_screen.h - theme.GAP_OUT - g_bar.h
	proto.buffer_fit(&g_bar_buffer, g_bar.w * g_bar.h)
}

// Draws it if it has something new to say.
bar_draw :: proc "contextless" () -> bool {
	if g_bar.w == 0 {
		return false
	}
	b := bar_read()
	if b == g_bar_shown {
		return false
	}
	if b.audio != g_bar_shown.audio {
		volume_told(proto.name_text(&b.audio))
	}
	g_bar_shown = b

	to := draw.surface(g_bar_buffer.pixels, g_bar.w, g_bar.w, g_bar.h)
	draw.fill(to, to.clip, theme.SURFACE)
	y := (to.height - g_text.height) / 2
	pad := g_text.width
	g_pills[.Tabs] = pill(0, tabs_draw(to, theme.GAP_IN, y, &b) + theme.GAP_IN)
	left := pill_end(g_pills[.Tabs]) + theme.GAP_OUT
	g_pills[.Load] = pill(left, load_draw(to, left + pad, y, &b) + pad)
	left = pill_end(g_pills[.Load]) + theme.GAP_OUT

	d := proto.date(b.second)
	clock := [8]u8{two(d[3], 10), two(d[3], 1), ':', two(d[4], 10), two(d[4], 1), ':', two(d[5], 10), two(d[5], 1)}
	right := to.width - pad - text_width(string(clock[:]))
	text_draw(to, right, y, string(clock[:]), theme.FG_HI, theme.SURFACE)
	g_pills[.Clock] = pill(right - pad, to.width)
	volume := proto.name_text(&b.audio)
	g_pills[.Volume] = service_draw(to, g_pills[.Clock].x - theme.GAP_OUT, y, "VOL ", "muted" if volume == "0%" else volume, len("muted"))
	g_pills[.Net] = service_draw(to, g_pills[.Volume].x - theme.GAP_OUT, y, "NET ", proto.name_text(&b.net), len("off"))
	right = g_pills[.Net].x - theme.GAP_OUT

	// In the middle, or else in what is left.
	title := string(b.title[:b.title_count])
	title = title[:clamp((right - left - 2 * pad) / g_text.width, 0, len(title))]
	width := text_width(title) + 2 * pad
	at := clamp((to.width - width) / 2, left, max(right - width, left))
	g_pills[.Title] = {}
	if len(title) > 0 {
		g_pills[.Title] = pill(at, at + width)
		text_draw(to, at + pad, y, title, b.color, theme.SURFACE)
	}
	return true
}

pill :: proc "contextless" (from, end: int) -> Rect {
	return {from, 0, end - from, g_bar.h}
}

pill_end :: proc "contextless" (p: Rect) -> int {
	return p.x + p.w
}

// What is behind shows between the parts of the bar and at their corners.
bar_show :: proc "contextless" (to: draw.Surface) {
	if g_bar.w == 0 {
		return
	}
	for p in g_pills {
		draw.blit(to, g_bar.x + p.x, g_bar.y, draw.surface(g_bar_buffer.pixels, g_bar.w, g_bar.w, g_bar.h), p, theme.RADIUS)
	}
}

// What it has to say now.
bar_read :: proc "contextless" () -> Bar {
	b := Bar{
		workspace = g_workspace_under,
		net       = proto.g_start.net_status,
		audio     = proto.g_start.audio_status,
		second    = proto.now_unix(),
	}
	for &used, i in b.used {
		used = g_root[i] != 0
	}
	if g_telemetry != nil {
		if b.second != g_bar_shown.second {
			load_read()
		}
		b.percent = g_load.percent
		b.mebibytes = (g_telemetry.pages_all - g_telemetry.pages_free) / 256
	}
	b.color = theme.FG
	if proto.now_us() < g_notice.until_us {
		b.title, b.title_count = g_notice.text, g_notice.count
		b.color = theme.ERR if g_notice.failed else theme.OK
	} else if w := key_window(); w >= 0 {
		b.title = g_windows[w].shared.title
		b.title_count = int(min(g_windows[w].shared.title_count, len(b.title)))
	}
	return b
}

// The numbers of the workspaces. Returns the pixel after them.
tabs_draw :: proc "contextless" (to: draw.Surface, x, y: int, b: ^Bar) -> int {
	x := x
	for i in 0 ..< WORKSPACES {
		digit := [1]u8{u8('0' + (i + 1) % 10)}
		color, ground := theme.FG_HI if b.used[i] else theme.MUTED, theme.SURFACE
		if i == b.workspace {
			color, ground = theme.WHITE, theme.ACCENT
			draw.rounded_rect(to, {x, theme.GAP_IN, tab_width(), to.height - 2 * theme.GAP_IN}, theme.RADIUS, ground)
		}
		text_draw(to, x + (tab_width() - g_text.width) / 2, y, string(digit[:]), color, ground)
		x += tab_width()
	}
	return x
}

// The load of the cores and the memory in use. Returns the pixel after them.
load_draw :: proc "contextless" (to: draw.Surface, x, y: int, b: ^Bar) -> int {
	number: [20]u8
	color := theme.FG if b.percent < 60 else theme.WARN if b.percent < 90 else theme.ERR
	x := x
	x = text_draw(to, x, y, "CPU ", theme.MUTED_HI, theme.SURFACE)
	x = text_draw(to, x, y, proto.format_u64(&number, u64(b.percent)), color, theme.SURFACE)
	x = text_draw(to, x, y, "%", color, theme.SURFACE)
	x = text_draw(to, x + g_text.width, y, "RAM ", theme.MUTED_HI, theme.SURFACE)
	x = text_draw(to, x, y, proto.format_u64(&number, b.mebibytes), theme.FG, theme.SURFACE)
	return text_draw(to, x, y, " MiB", theme.FG, theme.SURFACE)
}

tab_width :: proc "contextless" () -> int {
	return 3 * g_text.width
}

two :: proc "contextless" (value: u32, unit: u32) -> u8 {
	return u8('0' + value / unit % 10)
}

// Ends before `x`, and has room for `least` characters after the name.
service_draw :: proc "contextless" (to: draw.Surface, x, y: int, name, status: string, least: int) -> Rect {
	start := x - g_text.width - text_width(name) - max(text_width(status), least * g_text.width)
	after := text_draw(to, start, y, name, theme.MUTED_HI, theme.SURFACE)
	text_draw(to, after, y, status if status != "" else "off", theme.FG if status != "" else theme.MUTED, theme.SURFACE)
	return pill(start - g_text.width, x)
}

// Works out how busy the cores were since the last time, and has the numbers made new for the next.
load_read :: proc "contextless" () {
	t := g_telemetry
	if version := intrinsics.atomic_load(&t.version); version & 1 == 0 && version != g_load.version {
		passed := (t.now_us - g_load.now_us) * u64(max(t.cores, 1))
		idle := t.idle_us - g_load.idle_us
		if g_load.version != 0 && passed > 0 {
			g_load.percent = 100 - int(min(idle * 100 / passed, 100))
		}
		g_load.version, g_load.now_us, g_load.idle_us = version, t.now_us, t.idle_us
	}
	proto.telemetry_request()
}

bar_click :: proc "contextless" (p: [2]int) {
	x := p.x - g_bar.x - theme.GAP_IN
	if draw.contains(volume_place(), p) {
		if g_volume > 0 {
			g_volume_loud = g_volume
			volume_wish(0)
		} else {
			volume_wish(g_volume_loud)
		}
	} else if g_bar.w > 0 && p.y >= g_bar.y && p.y < g_bar.y + g_bar.h && x >= 0 && x < WORKSPACES * tab_width() {
		workspace_switch(x / tab_width())
	}
}

// -- The volume: the sound service has it, and tells what it is in its status --

g_sound: ^proto.Audio_Stream // nil: there is none. We play nothing in it
g_sound_peer: sys.Handle
g_volume: int // percent, as wished or as last told
g_volume_loud := 100 // before it was muted

// Where it is on the screen. Empty if there is none.
volume_place :: proc "contextless" () -> Rect {
	p := g_pills[.Volume]
	if g_bar.w == 0 || g_sound == nil || g_menu != .None {
		return {}
	}
	return {g_bar.x + p.x, g_bar.y, p.w, p.h}
}

volume_wish :: proc "contextless" (percent: int) {
	g_volume = clamp(percent, 0, 100)
	intrinsics.atomic_store(&g_sound.volume, u32(g_volume) + 1)
	sys.event_raise(g_sound_peer)
}

// From a status such as "80%". Somebody else may have set it.
volume_told :: proc "contextless" (status: string) {
	percent := 0
	for c in transmute([]u8)status {
		if c >= '0' && c <= '9' {
			percent = min(percent * 10 + int(c - '0'), 100)
		}
	}
	g_volume = percent
}
