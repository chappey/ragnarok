package wm

import "base:intrinsics"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:sys"
import "lib:theme"
import "lib:time"
import "lib:ui"

// The bar: a few pills at one side of the screen, with the desktop between them and a little behind them. Services 5.6

BAR_ROWS_MOST :: 96
PLAYING_MOST  :: 32 // our choice: characters
PILL_ROWS     :: 10 // our choice: pixels above and below the text, together

g_bar: Rect // no width while a window fills the screen
g_bar_buffer: ipc.Buffer
g_bar_ui: ui.Context
g_pills: [Pill]Rect // in the bar
g_parts: [Part]Rect // on the screen
g_tabs: [WORKSPACES]Rect // also there; empty for one that is not shown
g_bar_shown: Bar // to see if there is something new. Zeroes, which have no time, differ from all
g_telemetry: ^ipc.Telemetry
g_load: struct {
	version:         u64,
	now_us, idle_us: u64,
	second:          i64, // when we looked last
	percent:         int,
}

Pill :: enum {
	Tabs,
	Load,
	Playing,
	Tray,
	Clock,
}

// What the pointer can be on
Part :: enum {
	None,
	Tabs,
	Load,
	Playing,
	Record,
	Net,
	Volume,
	Clock,
}

Bar :: struct {
	workspace:   int,
	used:        [WORKSPACES]bool,
	percent:     int,
	mebibytes:   u64,
	playing:     [PLAYING_MOST]u8, // what a window plays
	playing_count: int,
	player:      u32, // its number
	net, audio:  ipc.Name,
	time:        i64, // of the last full minute, or second if those are shown
	recording:   bool,
	replaying:   bool, // the last seconds are kept
	quiet:       bool, // no toasts
	unread:      bool, // there are notices that nobody has looked at
	over:        Part, // where the pointer is
	over_tab:    int,
}

// Gives it the place that suits the screen.
bar_fit :: proc "contextless" () {
	g_bar = {theme.GAP_OUT, theme.GAP_OUT, g_screen.w - 2 * theme.GAP_OUT, min(g_text.height + PILL_ROWS, BAR_ROWS_MOST)}
	if g_settings.bar_bottom {
		g_bar.y = g_screen.h - theme.GAP_OUT - g_bar.h
	}
	ipc.buffer_fit(&g_bar_buffer, g_bar.w * g_bar.h)
}

// Draws it if it has something new to say.
bar_draw :: proc "contextless" () -> bool {
	if g_bar.w == 0 {
		tip_show("", {})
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
	g_pills, g_parts, g_tabs = {}, {}, {}

	c := &g_bar_ui
	ui.begin(c, draw.surface(g_bar_buffer.pixels, g_bar.w, g_bar.w, g_bar.h), &g_text)
	area := c.surface.clip
	clock_draw(c, &area, &b)
	tray_draw(c, &area, &b)
	tabs_draw(c, &area, &b)
	load_draw(c, &area, &b)
	playing_draw(c, area, &b)
	for &part in g_parts {
		part.x, part.y = part.x + g_bar.x, part.y + g_bar.y
	}

	// All that is not the ground of a pill hides what is behind.
	for p in g_pills {
		for y in p.y ..< p.y + p.h {
			for &pixel in g_bar_buffer.pixels[y * g_bar.w + p.x:][:p.w] {
				pixel |= (theme.GLASS if pixel == theme.SURFACE else 255) << 24
			}
		}
	}

	text: string
	#partial switch b.over {
	case .Net:
		text = ipc.name_text(&g_bar_shown.net)
		text = text if text != "" else "offline"
	case .Volume: text = ipc.name_text(&g_bar_shown.audio) if g_volume > 0 else "muted"
	}
	tip_show(text, g_parts[b.over])
	return true
}

// What is behind shows between the pills, and through their ground.
bar_show :: proc "contextless" (to: draw.Surface) {
	if g_bar.w == 0 {
		return
	}
	for p in g_pills {
		draw.blit_glass(to, g_bar.x + p.x, g_bar.y + p.y, draw.surface(g_bar_buffer.pixels, g_bar.w, g_bar.w, g_bar.h), p, theme.RADIUS_HIGH)
	}
}

// What it has to say now.
bar_read :: proc "contextless" () -> Bar {
	second := ipc.now_unix()
	b := Bar{
		workspace = g_workspace_under,
		net       = ipc.g_start.net_status,
		audio     = ipc.g_start.audio_status,
		time      = second if g_settings.seconds else second - second % 60,
		quiet     = g_quiet,
		unread    = g_told_unread,
	}
	if c := g_capture.shared; c != nil {
		b.recording, b.replaying = bool(intrinsics.volatile_load(&c.status.recording)), bool(intrinsics.volatile_load(&c.status.replaying))
	}
	for &used, i in b.used {
		used = workspace_used(i)
	}
	if g_telemetry != nil {
		if second != g_load.second {
			g_load.second = second
			load_read()
		}
		b.percent = g_load.percent
		b.mebibytes = (g_telemetry.pages_all - g_telemetry.pages_free) / 256
	}
	for &w in g_windows {
		if w.shared != nil && bool(intrinsics.volatile_load(&w.shared.plays)) {
			title := w.shared.title
			b.playing_count = copy(b.playing[:], title[:min(w.shared.title_count, len(title))])
			ascii_keep(b.playing[:b.playing_count])
			b.player = w.id
			break
		}
	}
	if g_menu == .None && g_snip == .Off && g_held == 0 && g_carry.from == 0 && captor() < 0 {
		b.over, b.over_tab = part_at(g_pointer)
	}
	return b
}

// What of the bar is there. It goes on to the edge of the screen, which is easier to hit.
part_at :: proc "contextless" (p: [2]int) -> (part: Part, tab: int) {
	p := p
	if g_bar.w == 0 || window_at(p) >= 0 {
		return
	}
	p.y = min(p.y, g_bar.y + g_bar.h - 1) if g_settings.bar_bottom else max(p.y, g_bar.y)
	for r, i in g_tabs {
		if draw.contains(r, p) {
			return .Tabs, i
		}
	}
	for r, i in g_parts {
		if draw.contains(r, p) {
			return i, 0
		}
	}
	return
}

// -- The pills --

// The ground of one. What is on it is drawn afterwards.
pill_draw :: proc "contextless" (c: ^ui.Context, pill: Pill, r: Rect) {
	g_pills[pill] = r
	draw.fill(c.surface, r, theme.LINE) // what is outside of its corners is cut off later
	draw.rounded_rect(c.surface, draw.inset(r, 1), theme.RADIUS_HIGH - 1, theme.SURFACE)
}

// An icon at the left of `r`, whose place it takes.
icon_next :: proc "contextless" (c: ^ui.Context, r: ^Rect, icon: Icon, color: u32) -> [2]int {
	size := icon_size()
	at := [2]int{r.x, r.y + (r.h - size) / 2}
	icon_draw(c.surface, icon, at.x, at.y, size, color)
	draw.split_left(r, size)
	return at
}

// The workspaces that have windows, and the one on show.
tabs_draw :: proc "contextless" (c: ^ui.Context, area: ^Rect, b: ^Bar) {
	count := 0
	for used, i in b.used {
		count += 1 if used || i == b.workspace else 0
	}
	side := g_bar.h - 2 * theme.GAP_IN
	pill := draw.split_left(area, count * (side + theme.GAP_IN) + theme.GAP_IN)
	draw.split_left(area, theme.GAP_OUT)
	pill_draw(c, .Tabs, pill)
	rest := draw.inset(pill, theme.GAP_IN)
	for used, i in b.used {
		if !used && i != b.workspace {
			continue
		}
		r := draw.split_left(&rest, side)
		draw.split_left(&rest, theme.GAP_IN)
		g_tabs[i] = {g_bar.x + r.x - theme.GAP_IN / 2, g_bar.y, r.w + theme.GAP_IN, g_bar.h}
		color := theme.FG_HI if b.over == .Tabs && b.over_tab == i else theme.MUTED_HI
		if i == b.workspace {
			icon_draw(c.surface, .Disc, r.x, r.y, r.h, theme.ACCENT, filled = true)
			color = theme.ON_ACCENT
			ui.number(c, {r.x + 1, r.y, r.w, r.h}, u64((i + 1) % 10), color, .Center) // twice is bold
		}
		ui.number(c, r, u64((i + 1) % 10), color, .Center)
	}
}

// The load of the cores and the memory in use.
load_draw :: proc "contextless" (c: ^ui.Context, area: ^Rect, b: ^Bar) {
	percent, memory: ui.Phrase
	ui.phrase_number(&percent, u64(b.percent))
	ui.phrase_add(&percent, "%")
	if b.mebibytes < 1024 {
		ui.phrase_number(&memory, b.mebibytes)
		ui.phrase_add(&memory, "M")
	} else {
		tenths := (b.mebibytes * 10 + 512) / 1024
		ui.phrase_number(&memory, tenths / 10)
		ui.phrase_add(&memory, ".")
		ui.phrase_number(&memory, tenths % 10)
		ui.phrase_add(&memory, "G")
	}
	gap := g_text.width
	width := 2 * icon_size() + 5 * gap + ui.columns(c, max(percent.count, 3) + memory.count)
	if width > area.w {
		return
	}
	r := draw.split_left(area, width)
	draw.split_left(area, theme.GAP_OUT)
	pill_draw(c, .Load, r)
	g_parts[.Load] = r
	color := theme.FG_HI if b.over == .Load else theme.FG
	r = {r.x + gap, r.y, r.w - 2 * gap, r.h}
	icon_next(c, &r, .Chip, theme.MUTED_HI)
	draw.split_left(&r, gap)
	busy := color if b.percent < 60 else theme.WARN if b.percent < 90 else theme.ERR
	ui.label(c, draw.split_left(&r, ui.columns(c, max(percent.count, 3))), ui.phrase_text(&percent), busy)
	draw.split_left(&r, gap)
	icon_next(c, &r, .Memory, theme.MUTED_HI)
	draw.split_left(&r, gap)
	ui.label(c, r, ui.phrase_text(&memory), color)
}

// In the middle of the screen, or not at all if there is no room for a part of the title.
playing_draw :: proc "contextless" (c: ^ui.Context, area: Rect, b: ^Bar) {
	if b.playing_count == 0 {
		return
	}
	gap := g_text.width
	around := icon_size() + 3 * gap
	half := min(g_bar.w / 2 - area.x, area.x + area.w - g_bar.w / 2)
	count := min(b.playing_count, (2 * half - around) / g_text.width)
	if count < min(b.playing_count, 6) { // our choice
		return
	}
	width := around + ui.columns(c, count)
	r := Rect{(g_bar.w - width) / 2, 0, width, g_bar.h}
	pill_draw(c, .Playing, r)
	g_parts[.Playing] = r
	draw.split_left(&r, gap)
	at := icon_next(c, &r, .Note, theme.ACCENT)
	icon_draw(c.surface, .Note_Heads, at.x, at.y, icon_size(), theme.ACCENT, filled = true)
	draw.split_left(&r, gap)
	ui.label(c, r, string(b.playing[:count]), theme.FG_HI if b.over == .Playing else theme.FG)
}

// Only what there is: no sound card, no speaker.
tray_draw :: proc "contextless" (c: ^ui.Context, area: ^Rect, b: ^Bar) {
	size, gap := icon_size(), g_text.width
	records, sounds := b.recording || b.replaying, g_sound != nil
	count := 1 + (1 if records else 0) + (1 if sounds else 0)
	r := draw.split_right(area, count * (size + gap) + gap)
	draw.split_right(area, theme.GAP_OUT)
	pill_draw(c, .Tray, r)
	r.x, r.w = r.x + gap, r.w - gap
	place :: proc "contextless" (r: ^Rect, part: Part) -> Rect {
		full := draw.split_left(r, icon_size() + g_text.width)
		g_parts[part] = {full.x - g_text.width / 2, full.y, full.w, full.h}
		return full
	}
	if records {
		at := place(&r, .Record)
		dot := size * 5 / 8
		icon_draw(c.surface, .Disc, at.x + (size - dot) / 2, at.y + (at.h - dot) / 2, dot, theme.ERR if b.recording else theme.WARN, filled = true)
	}
	at := place(&r, .Net)
	is_online := ipc.name_text(&b.net) != ""
	icon := icon_next(c, &at, .Wired, theme.FG_HI if is_online else theme.MUTED)
	if !is_online {
		icon_strike(c.surface, icon.x, icon.y, size, theme.MUTED)
	}
	if sounds {
		at = place(&r, .Volume)
		color := theme.FG_HI if g_volume > 0 else theme.MUTED
		icon = icon_next(c, &at, .Speaker, color)
		if g_volume == 0 {
			icon_draw(c.surface, .Silent, icon.x, icon.y, size, color)
			return
		}
		icon_draw(c.surface, .Wave_Low, icon.x, icon.y, size, color)
		if g_volume > 50 { // our choice
			icon_draw(c.surface, .Wave_High, icon.x, icon.y, size, color)
		}
	}
}

// The time, and the bell for notices.
clock_draw :: proc "contextless" (c: ^ui.Context, area: ^Rect, b: ^Bar) {
	clock: ui.Phrase
	date := time.date_with_offset(b.time, g_settings.utc_offset_min)
	hour := u64(date[3])
	ui.phrase_number(&clock, hour if g_settings.hour_24 else (hour + 11) % 12 + 1, 2 if g_settings.hour_24 else 1)
	ui.phrase_add(&clock, ":")
	ui.phrase_number(&clock, u64(date[4]), 2)
	if g_settings.seconds {
		ui.phrase_add(&clock, ":")
		ui.phrase_number(&clock, u64(date[5]), 2)
	}
	if !g_settings.hour_24 {
		ui.phrase_add(&clock, " AM" if hour < 12 else " PM")
	}
	size, gap := icon_size(), g_text.width
	r := draw.split_right(area, ui.columns(c, clock.count) + size + 3 * gap)
	draw.split_right(area, theme.GAP_OUT)
	pill_draw(c, .Clock, r)
	g_parts[.Clock] = r
	draw.split_left(&r, gap)
	ui.label(c, draw.split_left(&r, ui.columns(c, clock.count + 1)), ui.phrase_text(&clock), theme.FG_HI)
	color := theme.WARN if b.quiet else theme.FG_HI
	bell := icon_next(c, &r, .Bell, color)
	icon_draw(c.surface, .Clapper, bell.x, bell.y, size, color)
	if b.quiet {
		icon_strike(c.surface, bell.x, bell.y, size, color)
	} else if b.unread {
		dot := max(size * 3 / 8, 6)
		at := [2]int{bell.x + size - dot, bell.y}
		icon_draw(c.surface, .Disc, at.x - 1, at.y - 1, dot + 2, theme.SURFACE, filled = true)
		icon_draw(c.surface, .Disc, at.x, at.y, dot, theme.ACCENT, filled = true)
	}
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
	part, tab := part_at(p)
	switch part {
	case .None:
	case .Tabs:    workspace_switch(tab)
	case .Load:    app_open(.Monitor)
	case .Playing: window_go(g_bar_shown.player)
	case .Net:     app_open(.Settings)
	case .Record:
		if g_capture.shared != nil {
			window_go(g_capture.shared.window)
		}
	case .Volume:
		if g_volume > 0 {
			g_volume_loud = g_volume
			volume_wish(0)
		} else {
			volume_wish(g_volume_loud)
		}
	case .Clock:
		if button == 1 {
			menu_show(.Notes)
		} else {
			quiet_toggle()
		}
	}
}

// -- A word about what the pointer is on --

@(private = "file")
g_tip: struct {
	rect:   Rect, // on the screen
	text:   ui.Phrase,
	buffer: ipc.Buffer,
}

// Beside the bar, below the part or above it. Nothing if there is no text.
@(private = "file")
tip_show :: proc "contextless" (text: string, part: Rect) {
	t := &g_tip
	r: Rect
	if text != "" {
		r.w, r.h = (ui.text_columns(text) + 2) * g_text.width, g_text.height + theme.GAP_OUT
		r.x = clamp(part.x + (part.w - r.w) / 2, theme.GAP_OUT, max(g_screen.w - theme.GAP_OUT - r.w, 0))
		r.y = g_bar.y - theme.GAP_IN - r.h if g_settings.bar_bottom else g_bar.y + g_bar.h + theme.GAP_IN
	}
	if r == t.rect && text == ui.phrase_text(&t.text) {
		return
	}
	dirty_add(t.rect)
	t.rect, t.text = r, {}
	if draw.is_empty(r) {
		return
	}
	ui.phrase_add(&t.text, text)
	ipc.buffer_fit(&t.buffer, r.w * r.h)
	@(static) c: ui.Context
	ui.begin(&c, draw.surface(t.buffer.pixels, r.w, r.w, r.h), &g_text)
	card_draw(c.surface, c.surface.clip)
	ui.label(&c, c.surface.clip, text, theme.FG_HI, .Center)
	ui.end(&c)
	dirty_add(r)
}

tip_covers :: proc "contextless" (r: Rect) -> bool {
	return !draw.is_empty(draw.intersect(g_tip.rect, r))
}

tip_draw :: proc "contextless" (to: draw.Surface) {
	t := &g_tip
	draw.blit(to, t.rect.x, t.rect.y, draw.surface(t.buffer.pixels, t.rect.w, t.rect.w, t.rect.h), {0, 0, t.rect.w, t.rect.h}, theme.RADIUS_HIGH)
}

// -- The volume: the sound service has it, and tells what it is in its status --

g_sound: ^ipc.Audio_Stream // nil: there is none. We play nothing in it
g_sound_peer: sys.Handle
g_volume: int // percent, as wished or as last told
g_volume_loud := 100 // before it was muted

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
