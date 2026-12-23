package wm

import "base:intrinsics"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:sys"
import "lib:theme"
import "lib:time"
import "lib:ui"

// The bar at the bottom: workspaces and the load of the machine, the name of the window, the services
// and the clock.

BAR_ROWS_MOST :: 96
PLAYING_MOST  :: 24 // our choice: characters

g_bar: Rect // no width while a window fills the screen
g_bar_buffer: ipc.Buffer
g_bar_ui: ui.Context
g_pills: [Pill]Rect // in the bar
g_bar_shown: Bar // to see if there is something new. Zeroes, which have no time, differ from all
g_telemetry: ^ipc.Telemetry
g_load: struct {
	version:         u64,
	now_us, idle_us: u64,
	percent:         int,
}

Pill :: enum {
	Tabs,
	Load,
	Title,
	Playing,
	Net,
	Volume,
	Quiet,
	Record,
	Clock,
}

Bar :: struct {
	workspace:   int,
	used:        [WORKSPACES]bool,
	percent:     int,
	mebibytes:   u64,
	title:       [64]u8,
	title_count: int,
	playing:     [PLAYING_MOST]u8, // what another window plays
	playing_count: int,
	player:      u32, // its number
	net, audio:  ipc.Name,
	second:      i64,
	recording:   bool,
	replaying:   bool, // the last seconds are kept
	quiet:       bool, // no toasts
}

// Gives it the place that suits the screen.
bar_fit :: proc "contextless" () {
	g_bar = {theme.GAP_OUT, 0, g_screen.w - 2 * theme.GAP_OUT, min(g_text.height + 2 * theme.GAP_OUT, BAR_ROWS_MOST)}
	g_bar.y = g_screen.h - theme.GAP_OUT - g_bar.h
	ipc.buffer_fit(&g_bar_buffer, g_bar.w * g_bar.h)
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
		volume_told(ipc.name_text(&b.audio))
	}
	g_bar_shown = b

	c := &g_bar_ui
	ui.begin(c, draw.surface(g_bar_buffer.pixels, g_bar.w, g_bar.w, g_bar.h), &g_text)
	area := c.surface.clip
	draw.fill(c.surface, area, theme.SURFACE)

	g_pills[.Tabs] = draw.split_left(&area, WORKSPACES * tab_width() + 2 * theme.GAP_IN)
	tabs_draw(c, draw.inset(g_pills[.Tabs], theme.GAP_IN), &b)
	draw.split_left(&area, theme.GAP_OUT)
	g_pills[.Load] = load_draw(c, &area, &b)

	clock: ui.Phrase
	date := time.date_with_offset(b.second, g_settings.utc_offset_min)
	hour := date[3]
	if !g_settings.hour_24 {
		date[3] = (hour + 11) % 12 + 1
	}
	for part, i in date[3:] {
		ui.phrase_add(&clock, ":" if i > 0 else "")
		ui.phrase_number(&clock, u64(part), 2)
	}
	if !g_settings.hour_24 {
		ui.phrase_add(&clock, " AM" if hour < 12 else " PM")
	}
	g_pills[.Clock] = draw.split_right(&area, ui.columns(c, clock.count + 2))
	ui.label(c, g_pills[.Clock], ui.phrase_text(&clock), theme.FG_HI, .Center)
	draw.split_right(&area, theme.GAP_OUT)
	g_pills[.Record] = {}
	if b.recording || b.replaying {
		p := draw.split_right(&area, ui.columns(c, 3))
		g_pills[.Record] = p
		draw.split_right(&area, theme.GAP_OUT)
		radius := g_text.height / 4
		draw.circle(c.surface, {p.x + p.w / 2, p.y + p.h / 2}, radius, theme.ERR if b.recording else theme.WARN)
	}
	g_pills[.Quiet] = draw.split_right(&area, ui.columns(c, 5))
	draw.split_right(&area, theme.GAP_OUT)
	ui.label(c, g_pills[.Quiet], "DND", theme.WARN if b.quiet else theme.MUTED, .Center)
	volume := ipc.name_text(&b.audio)
	g_pills[.Volume] = service_draw(c, &area, "VOL ", "muted" if volume == "0%" else volume, len("muted"))
	g_pills[.Net] = service_draw(c, &area, "NET ", ipc.name_text(&b.net), len("off"))

	g_pills[.Playing] = {}
	if width := ui.columns(c, b.playing_count + 4); b.playing_count > 0 && area.w >= 2 * width {
		p := draw.split_left(&area, width)
		g_pills[.Playing] = p
		draw.split_left(&area, theme.GAP_OUT)
		draw.split_left(&p, g_text.width)
		ui.label_next(c, &p, "> ", theme.OK)
		ui.label(c, p, string(b.playing[:b.playing_count]), theme.FG)
	}

	// In the middle, or else in what is left.
	title := string(b.title[:b.title_count])
	title = title[:clamp(area.w / g_text.width - 2, 0, len(title))]
	g_pills[.Title] = {}
	if len(title) > 0 {
		width := ui.columns(c, len(title) + 2)
		g_pills[.Title] = {clamp((g_bar.w - width) / 2, area.x, area.x + area.w - width), 0, width, g_bar.h}
		ui.label(c, g_pills[.Title], title, theme.FG, .Center)
	}
	return true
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
		net       = ipc.g_start.net_status,
		audio     = ipc.g_start.audio_status,
		second    = ipc.now_unix(),
		quiet     = g_quiet,
	}
	if c := g_capture.shared; c != nil {
		b.recording, b.replaying = bool(intrinsics.volatile_load(&c.status.recording)), bool(intrinsics.volatile_load(&c.status.replaying))
	}
	for &used, i in b.used {
		used = workspace_used(i)
	}
	if g_telemetry != nil {
		if b.second != g_bar_shown.second {
			load_read()
		}
		b.percent = g_load.percent
		b.mebibytes = (g_telemetry.pages_all - g_telemetry.pages_free) / 256
	}
	for &w, i in g_windows {
		if w.shared != nil && i != key_window() && bool(intrinsics.volatile_load(&w.shared.plays)) {
			title := w.shared.title
			b.playing_count = copy(b.playing[:], title[:min(w.shared.title_count, len(title))])
			ascii_keep(b.playing[:])
			b.player = w.id
			break
		}
	}
	if w := key_window(); w >= 0 {
		b.title = g_windows[w].shared.title
		b.title_count = int(min(g_windows[w].shared.title_count, len(b.title)))
		ascii_keep(b.title[:])
	}
	return b
}

tabs_draw :: proc "contextless" (c: ^ui.Context, r: Rect, b: ^Bar) {
	rest := r
	for i in 0 ..< WORKSPACES {
		tab := draw.split_left(&rest, tab_width())
		color := theme.FG_HI if b.used[i] else theme.MUTED
		if i == b.workspace {
			color = theme.WHITE
			draw.rounded_rect(c.surface, tab, theme.RADIUS, theme.ACCENT)
		}
		ui.number(c, tab, u64((i + 1) % 10), color, .Center)
	}
}

// The load of the cores and the memory in use. Takes its place off the left of `area`.
load_draw :: proc "contextless" (c: ^ui.Context, area: ^Rect, b: ^Bar) -> Rect {
	percent, memory: ui.Phrase
	ui.phrase_number(&percent, u64(b.percent))
	ui.phrase_add(&percent, "%")
	ui.phrase_number(&memory, b.mebibytes)
	ui.phrase_add(&memory, " MiB")
	rest := area^
	draw.split_left(&rest, g_text.width)
	ui.label_next(c, &rest, "CPU ", theme.MUTED_HI)
	ui.label_next(c, &rest, ui.phrase_text(&percent), theme.FG if b.percent < 60 else theme.WARN if b.percent < 90 else theme.ERR)
	ui.label_next(c, &rest, " RAM ", theme.MUTED_HI)
	ui.label_next(c, &rest, ui.phrase_text(&memory))
	draw.split_left(&rest, g_text.width)
	pill := draw.split_left(area, rest.x - area.x)
	draw.split_left(area, theme.GAP_OUT)
	return pill
}

tab_width :: proc "contextless" () -> int {
	return 3 * g_text.width
}

// Takes its place off the right of `area`, with room for `least` characters after the name. Nothing if it does not fit.
service_draw :: proc "contextless" (c: ^ui.Context, area: ^Rect, name, status: string, least: int) -> Rect {
	width := ui.columns(c, len(name) + max(len(status), least) + 2)
	if width > area.w {
		return {}
	}
	pill := draw.split_right(area, width)
	draw.split_right(area, theme.GAP_OUT)
	rest := pill
	draw.split_left(&rest, g_text.width)
	ui.label_next(c, &rest, name, theme.MUTED_HI)
	ui.label(c, rest, status if status != "" else "off", theme.FG if status != "" else theme.MUTED)
	return pill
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
	ipc.telemetry_request()
}

bar_click :: proc "contextless" (p: [2]int, button: u8) {
	tabs := draw.inset(g_pills[.Tabs], theme.GAP_IN)
	tabs.x += g_bar.x
	tabs.y, tabs.h = g_bar.y, g_bar.h
	if draw.contains(volume_place(), p) {
		if g_volume > 0 {
			g_volume_loud = g_volume
			volume_wish(0)
		} else {
			volume_wish(g_volume_loud)
		}
	} else if q := g_pills[.Quiet]; g_bar.w > 0 && draw.contains({g_bar.x + q.x, g_bar.y, q.w, q.h}, p) {
		if button == 1 {
			quiet_toggle()
		} else {
			menu_show(.Notes)
		}
	} else if at := g_pills[.Playing]; g_bar.w > 0 && draw.contains({g_bar.x + at.x, g_bar.y, at.w, at.h}, p) {
		window_go(g_bar_shown.player)
	} else if g_bar.w > 0 && draw.contains(tabs, p) {
		workspace_switch((p.x - tabs.x) / tab_width())
	}
}

// -- The volume: the sound service has it, and tells what it is in its status --

g_sound: ^ipc.Audio_Stream // nil: there is none. We play nothing in it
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
	percent, _ := fmt.read_u64(status)
	g_volume = int(min(percent, 100))
}
