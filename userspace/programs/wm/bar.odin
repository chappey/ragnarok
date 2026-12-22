package wm

import "base:intrinsics"
import "lib:font"
import "lib:proto"
import "lib:theme"

// The bar at the bottom: workspaces and the load of the machine, the name of the window, the services
// and the clock.

BAR_ROWS_MOST :: 96

g_bar: Rect // no width while a window fills the screen
g_bar_buffer: Buffer
g_bar_shown: Bar // to see if there is something new. Zeroes, which have no time, differ from all
g_telemetry: ^proto.Telemetry
g_notice: Notice
g_load: struct {
	version:         u64,
	now_us, idle_us: u64,
	percent:         int,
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
	buffer_fit(&g_bar_buffer, g_bar.w * g_bar.h)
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
	g_bar_shown = b

	to := font.Target{g_bar_buffer.pixels, g_bar.w, g_bar.w, g_bar.h}
	font.fill(to, 0, 0, to.width, to.height, theme.BG)
	round_fill(to, {0, 0, to.width, to.height}, to.height / 2, theme.SURFACE)
	y := (to.height - g_text.height) / 2
	left := tabs_draw(to, theme.GAP_OUT, y, &b)
	left = load_draw(to, left + g_text.width, y, &b)

	d := proto.date(b.second)
	clock := [8]u8{two(d[3], 10), two(d[3], 1), ':', two(d[4], 10), two(d[4], 1), ':', two(d[5], 10), two(d[5], 1)}
	right := to.width - 2 * theme.GAP_OUT - text_width(string(clock[:]))
	text_draw(to, right, y, string(clock[:]), theme.FG_HI, theme.SURFACE)
	right = service_draw(to, right - 2 * g_text.width, y, "VOL ", &b.audio)
	right = service_draw(to, right - 2 * g_text.width, y, "NET ", &b.net)

	// In the middle, or else in what is left.
	title := string(b.title[:b.title_count])
	at := (to.width - text_width(title)) / 2
	if at < left + g_text.width || at + text_width(title) > right - g_text.width {
		at = left + 2 * g_text.width
		title = title[:clamp((right - g_text.width - at) / g_text.width, 0, len(title))]
	}
	text_draw(to, at, y, title, b.color, theme.SURFACE)
	return true
}

// What it has to say now.
bar_read :: proc "contextless" () -> Bar {
	b := Bar{
		workspace = g_workspace,
		net       = proto.g_start.net_status,
		audio     = proto.g_start.audio_status,
		second    = proto.now_unix(),
	}
	for root, i in g_root {
		b.used[i] = root != 0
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
tabs_draw :: proc "contextless" (to: font.Target, x, y: int, b: ^Bar) -> int {
	x := x
	for i in 0 ..< WORKSPACES {
		digit := [1]u8{u8('0' + (i + 1) % 10)}
		color, ground := theme.FG_HI if b.used[i] else theme.MUTED, theme.SURFACE
		if i == b.workspace {
			color, ground = theme.WHITE, theme.ACCENT
			round_fill(to, {x, theme.GAP_IN, tab_width(), to.height - 2 * theme.GAP_IN}, to.height / 2 - theme.GAP_IN, ground)
		}
		text_draw(to, x + (tab_width() - g_text.width) / 2, y, string(digit[:]), color, ground)
		x += tab_width()
	}
	return x
}

// The load of the cores and the memory in use. Returns the pixel after them.
load_draw :: proc "contextless" (to: font.Target, x, y: int, b: ^Bar) -> int {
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

// Ends before `x`, and returns where it starts.
service_draw :: proc "contextless" (to: font.Target, x, y: int, name: string, status: ^proto.Name) -> int {
	text := proto.name_text(status)
	start := x - text_width(name) - max(text_width(text), text_width("off"))
	after := text_draw(to, start, y, name, theme.MUTED_HI, theme.SURFACE)
	text_draw(to, after, y, text if text != "" else "off", theme.FG if text != "" else theme.MUTED, theme.SURFACE)
	return start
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
	x := p.x - g_bar.x - theme.GAP_OUT
	if g_bar.w > 0 && p.y >= g_bar.y && x >= 0 && x < WORKSPACES * tab_width() {
		workspace_switch(x / tab_width())
	}
}

// A rectangle with round corners, whose edges are blended with what is there.
round_fill :: proc "contextless" (to: font.Target, r: Rect, corner: int, color: u32) {
	FINE :: 4 // samples of a pixel, each way
	radius := min(corner, r.w / 2, r.h / 2)
	for y in 0 ..< r.h {
		for x in 0 ..< r.w {
			// Into the corner's own square, with its center at (radius, radius)
			cx, cy := min(x, r.w - 1 - x), min(y, r.h - 1 - y)
			part := u32(255)
			if cx < radius && cy < radius {
				inside := u32(0)
				for i in 0 ..< FINE * FINE {
					dx := (radius - cx) * 2 * FINE - 2 * (i % FINE) - 1
					dy := (radius - cy) * 2 * FINE - 2 * (i / FINE) - 1
					limit := radius * 2 * FINE
					inside += 1 if dx * dx + dy * dy <= limit * limit else 0
				}
				part = inside * 255 / (FINE * FINE)
			}
			pixel := &to.pixels[(r.y + y) * to.pitch + r.x + x]
			pixel^ = font.blend(pixel^, color, part)
		}
	}
}
