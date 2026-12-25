package wm

import "base:intrinsics"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:sys"
import "lib:theme"
import "lib:time"
import "lib:ui"

// The bar: a few pills at one side of each monitor, with the desktop between them and a little behind them. Services 5.6

BAR_ROWS_MOST :: 96
PLAYING_MOST  :: 32 // our choice: characters
PILL_ROWS     :: 10 // our choice: pixels above and below the text, together

// The bar of one monitor
Strip :: struct {
	rect:   Rect, // no width while a window fills the monitor
	buffer: ipc.Buffer,
	ui:     ui.Context,
	pills:  [Pill]Rect, // in the bar
	parts:  [Part]Rect, // on the screen
	tabs:   [WORKSPACES]Rect, // also there; empty for one that is not shown
	shown:  Bar, // to see if there is something new. Zeroes, which have no time, differ from all
}

g_strips: [MONITORS]Strip
g_telemetry: ^ipc.Telemetry
g_load: struct {
	version:         u64,
	now_us, idle_us: u64,
	second:          i64, // when we looked last
	percent:         int,
	degrees:         u32,
	battery:         ipc.Battery_State,
	charge:          int,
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
	Battery,
	Volume,
	Clock,
	Bell,
}

Bar :: struct {
	workspace:   int,
	has_keys:    bool, // its monitor
	used:        [WORKSPACES]bool,
	percent:     int,
	mebibytes:   u64,
	degrees:     u32, // of the processor; 0: it does not say
	battery:     ipc.Battery_State, // of all of them; None: there is none, and nothing of it in the bar
	charge:      int, // percent of all of them; -1: not known
	playing:     [PLAYING_MOST]u8, // what a window plays
	playing_count: int,
	player:      u32, // its number
	hold:        Hold_Sign, // at the monitor with the keys
	opening:     string, // the app, one of ipc.app_names
	net, audio:  ipc.Name,
	arcs:        int, // of the icon for the network; -1: it has a cable
	time:        i64, // of the last full minute, or second if those are shown
	recording:   bool,
	replaying:   bool, // the last seconds are kept
	quiet:       bool, // no toasts
	unread:      bool, // there are notices that nobody has looked at
	over:        Part, // where the pointer is
	over_tab:    int,
}

bar_rows :: proc "contextless" () -> int {
	return min(g_text.height + PILL_ROWS, BAR_ROWS_MOST)
}

// Gives each its place at a monitor.
bar_fit :: proc "contextless" () {
	for m, i in g_monitors[:g_monitor_count] {
		s := &g_strips[i]
		s.rect = {m.rect.x + theme.GAP_OUT, m.rect.y + theme.GAP_OUT, m.rect.w - 2 * theme.GAP_OUT, bar_rows()}
		if g_settings.bar_bottom {
			s.rect.y = m.rect.y + m.rect.h - theme.GAP_OUT - s.rect.h
		}
		ipc.buffer_fit(&s.buffer, s.rect.w * s.rect.h)
	}
}

// Draws those that have something new to say.
bars_look :: proc "contextless" () {
	is_new := false
	for m, i in g_monitors[:g_monitor_count] {
		if g_strips[i].rect.w > 0 && bar_draw(&g_strips[i], m.workspace, i) {
			dirty_add(g_strips[i].rect)
			is_new = true
		}
	}
	s := &g_strips[monitor_at(g_pointer)]
	if s.rect.w == 0 {
		tip_show("", {}, s)
	} else if is_new {
		text: string
		phrase: ui.Phrase
		percent := -1
		#partial switch s.shown.over {
		case .Net:
			text = ipc.name_text(&s.shown.net)
			text = text if text != "" else "offline"
		case .Volume: text, percent = ipc.name_text(&s.shown.audio) if g_volume > 0 else "muted", g_volume
		case .Load:
			if s.shown.degrees > 0 {
				ui.phrase_add(&phrase, "Processor ")
				ui.phrase_number(&phrase, u64(s.shown.degrees))
				ui.phrase_add(&phrase, " °C")
				text = ui.phrase_text(&phrase)
			}
		case .Battery:
			@(static, rodata) states := [ipc.Battery_State]string{.None = "", .Idle = "plugged in", .Charging = "charging", .Discharging = "on battery"}
			text = states[s.shown.battery]
		}
		tip_show(text, s.parts[s.shown.over], s, percent)
	}
}

bar_draw :: proc "contextless" (s: ^Strip, workspace, monitor: int) -> bool {
	b := bar_read(workspace, monitor)
	if b == s.shown {
		return false
	}
	if b.audio != s.shown.audio {
		volume_told(ipc.name_text(&b.audio))
	}
	s.shown = b
	s.pills, s.parts, s.tabs = {}, {}, {}

	c := &s.ui
	ui.begin(c, draw.surface(s.buffer.pixels, s.rect.w, s.rect.w, s.rect.h), &g_text)
	area := c.surface.clip
	clock_draw(s, &area, &b)
	tray_draw(s, &area, &b)
	tabs_draw(s, &area, &b)
	load_draw(s, &area, &b)
	if b.hold != .None {
		hold_draw(s, area, &b)
	} else {
		playing_draw(s, area, &b)
	}
	for &part in s.parts {
		part.x, part.y = part.x + s.rect.x, part.y + s.rect.y
	}

	// All that is not the ground of a pill hides what is behind.
	for p in s.pills {
		for y in p.y ..< p.y + p.h {
			for &pixel in s.buffer.pixels[y * s.rect.w + p.x:][:p.w] {
				pixel |= (theme.GLASS if pixel == theme.SURFACE else 255) << 24
			}
		}
	}
	return true
}

// What is behind shows between the pills, and through their ground.
bar_show :: proc "contextless" (to: draw.Surface) {
	for &s in g_strips[:g_monitor_count] {
		if s.rect.w == 0 {
			continue
		}
		for p in s.pills {
			draw.blit_glass(to, s.rect.x + p.x, s.rect.y + p.y, draw.surface(s.buffer.pixels, s.rect.w, s.rect.w, s.rect.h), p, theme.RADIUS_HIGH)
		}
	}
}
// What it has to say now.
bar_read :: proc "contextless" (workspace, monitor: int) -> Bar {
	second := ipc.now_unix()
	b := Bar{
		workspace = workspace,
		has_keys  = monitor == g_monitor,
		net       = ipc.g_start.net_status,
		audio     = ipc.g_start.audio_status,
		time      = second if g_settings.seconds else second - second % 60,
		arcs      = wifi_arcs(),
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
		b.degrees, b.battery, b.charge = g_load.degrees, g_load.battery, g_load.charge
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
	if b.has_keys {
		b.hold, b.opening = hold_sign()
	}
	if g_menu == .None && g_snip == .Off && g_held == 0 && g_carry.from == 0 && captor() < 0 && monitor == monitor_at(g_pointer) {
		b.over, b.over_tab = part_at(g_pointer)
	}
	return b
}

// What of the bar is there. It goes on to the edge of the screen, which is easier to hit.
part_at :: proc "contextless" (p: [2]int) -> (part: Part, tab: int) {
	p, s := p, &g_strips[monitor_at(p)]
	if s.rect.w == 0 || window_at(p) >= 0 {
		return
	}
	p.y = min(p.y, s.rect.y + s.rect.h - 1) if g_settings.bar_bottom else max(p.y, s.rect.y)
	for r, i in s.tabs {
		if draw.contains(r, p) {
			return .Tabs, i
		}
	}
	for r, i in s.parts {
		if draw.contains(r, p) {
			return i, 0
		}
	}
	return
}

// -- The pills --

// The ground of one. What is on it is drawn afterwards.
pill_draw :: proc "contextless" (s: ^Strip, pill: Pill, r: Rect) {
	c := &s.ui
	s.pills[pill] = r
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
tabs_draw :: proc "contextless" (s: ^Strip, area: ^Rect, b: ^Bar) {
	c := &s.ui
	count := 0
	for used, i in b.used {
		count += 1 if used || i == b.workspace else 0
	}
	side := s.rect.h - 2 * theme.GAP_IN
	pill := draw.split_left(area, count * (side + theme.GAP_IN) + theme.GAP_IN)
	draw.split_left(area, theme.GAP_OUT)
	pill_draw(s, .Tabs, pill)
	rest := draw.inset(pill, theme.GAP_IN)
	for used, i in b.used {
		if !used && i != b.workspace {
			continue
		}
		r := draw.split_left(&rest, side)
		draw.split_left(&rest, theme.GAP_IN)
		s.tabs[i] = {s.rect.x + r.x - theme.GAP_IN / 2, s.rect.y, r.w + theme.GAP_IN, s.rect.h}
		color := theme.FG_HI if b.over == .Tabs && b.over_tab == i else theme.MUTED_HI
		if i == b.workspace {
			icon_draw(c.surface, .Disc, r.x, r.y, r.h, theme.ACCENT if b.has_keys else theme.LINE, filled = true)
			color = theme.ON_ACCENT if b.has_keys else theme.FG_HI
			ui.number(c, {r.x + 1, r.y, r.w, r.h}, u64((i + 1) % 10), color, .Center) // twice is bold
		}
		ui.number(c, r, u64((i + 1) % 10), color, .Center)
	}
}

// The load of the cores and the memory in use.
load_draw :: proc "contextless" (s: ^Strip, area: ^Rect, b: ^Bar) {
	c := &s.ui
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
	pill_draw(s, .Load, r)
	s.parts[.Load] = r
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
playing_draw :: proc "contextless" (s: ^Strip, area: Rect, b: ^Bar) {
	c := &s.ui
	if b.playing_count == 0 {
		return
	}
	gap := g_text.width
	around := icon_size() + 3 * gap
	half := min(s.rect.w / 2 - area.x, area.x + area.w - s.rect.w / 2)
	count := min(b.playing_count, (2 * half - around) / g_text.width)
	if count < min(b.playing_count, 6) { // our choice
		return
	}
	width := around + ui.columns(c, count)
	r := Rect{(s.rect.w - width) / 2, 0, width, s.rect.h}
	pill_draw(s, .Playing, r)
	s.parts[.Playing] = r
	draw.split_left(&r, gap)
	at := icon_next(c, &r, .Note, theme.ACCENT)
	icon_draw(c.surface, .Note_Heads, at.x, at.y, icon_size(), theme.ACCENT, filled = true)
	draw.split_left(&r, gap)
	ui.label(c, r, string(b.playing[:count]), theme.FG_HI if b.over == .Playing else theme.FG)
}

// Only what there is: no sound card, no speaker.
tray_draw :: proc "contextless" (s: ^Strip, area: ^Rect, b: ^Bar) {
	c := &s.ui
	size, gap := icon_size(), g_text.width
	records, sounds := b.recording || b.replaying, g_sound != nil
	count := 1 + (1 if records else 0) + (1 if sounds else 0)
	charge: ui.Phrase
	if b.charge >= 0 {
		ui.phrase_number(&charge, u64(b.charge))
		ui.phrase_add(&charge, "%")
	}
	width := size + gap + (ui.columns(c, charge.count) + gap if charge.count > 0 else 0) if b.battery != .None else 0
	r := draw.split_right(area, count * (size + gap) + gap + width)
	draw.split_right(area, theme.GAP_OUT)
	pill_draw(s, .Tray, r)
	r.x, r.w = r.x + gap, r.w - gap
	place :: proc "contextless" (s: ^Strip, r: ^Rect, part: Part) -> Rect {
		full := draw.split_left(r, icon_size() + g_text.width)
		s.parts[part] = {full.x - g_text.width / 2, full.y, full.w, full.h}
		return full
	}
	if records {
		at := place(s, &r, .Record)
		dot := size * 5 / 8
		icon_draw(c.surface, .Disc, at.x + (size - dot) / 2, at.y + (at.h - dot) / 2, dot, theme.ERR if b.recording else theme.WARN, filled = true)
	}
	at := place(s, &r, .Net)
	is_online := ipc.name_text(&b.net) != ""
	icon := [2]int{at.x, at.y + (at.h - size) / 2}
	if b.arcs < 0 {
		icon_draw(c.surface, .Wired, icon.x, icon.y, size, theme.FG_HI if is_online else theme.MUTED)
	} else {
		wifi_icon_draw(c.surface, icon.x, icon.y, size, b.arcs, theme.FG_HI if is_online else theme.MUTED, theme.MUTED)
	}
	if !is_online {
		icon_strike(c.surface, icon.x, icon.y, size, theme.MUTED)
	}
	if b.battery != .None {
		at = draw.split_left(&r, width)
		s.parts[.Battery] = {at.x - gap / 2, at.y, at.w, at.h}
		battery_draw(c.surface, at.x, at.y + (at.h - size) / 2, size, b)
		draw.split_left(&at, size + gap / 2)
		ui.label(c, at, ui.phrase_text(&charge), theme.FG_HI if b.over == .Battery else theme.FG)
	}
	if sounds {
		at = place(s, &r, .Volume)
		speaker_draw(c.surface, at.x, at.y + (at.h - size) / 2, size, g_volume)
	}
}

// As full as it is, yellow and red when there is little left, or with a bolt while it charges.
@(private = "file")
battery_draw :: proc "contextless" (to: draw.Surface, x, y, size: int, b: ^Bar) {
	icon_draw(to, .Battery, x, y, size, theme.FG_HI)
	if b.battery == .Charging { // both in there cannot be told apart
		icon_draw(to, .Bolt, x, y, size, theme.OK, filled = true)
		return
	}
	color := theme.ERR if b.charge <= 10 else theme.WARN if b.charge <= 20 else theme.FG_HI // our choice
	unit := f64(size) / 16
	left, right := x + int(3.2 * unit + 0.5), x + int(11.3 * unit + 0.5)
	top, bottom := y + int(6.2 * unit + 0.5), y + int(9.8 * unit + 0.5)
	if b.charge > 0 {
		draw.fill(to, {left, top, max((right - left) * b.charge / 100, 1), bottom - top}, color)
	}
}

// The time, and the bell for notices.
clock_draw :: proc "contextless" (s: ^Strip, area: ^Rect, b: ^Bar) {
	c := &s.ui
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
	pill_draw(s, .Clock, r)
	s.parts[.Clock] = r
	s.parts[.Bell] = draw.split_right(&s.parts[.Clock], size + gap * 3 / 2)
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
		g_load.degrees = t.degrees
		batteries_read()
		disks_look()
	}
	ipc.telemetry_request()
}

// Takes all batteries for one. It charges if one of them does, or else gives if one of them does.
@(private = "file")
batteries_read :: proc "contextless" () {
	l := &g_load
	left, full := u64(0), u64(0)
	l.battery, l.charge = .None, -1
	all_known := true
	for b in g_telemetry.batteries {
		if b.state != .None {
			l.battery = b.state if l.battery != .Charging && b.state != .Idle || l.battery == .None else l.battery
			left, full = left + u64(b.left), full + u64(b.full)
			all_known &&= b.full > 0
		}
	}
	if all_known && full > 0 {
		l.charge = int(min(left * 100 / full, 100))
	}
}

bar_click :: proc "contextless" (p: [2]int, button: u8) {
	part, tab := part_at(p)
	if part != .None {
		deed_know(.Bar)
	}
	switch part {
	case .None, .Battery:
	case .Tabs:    workspace_switch(tab)
	case .Load:    app_open(.Monitor)
	case .Playing: window_go(g_strips[g_monitor].shown.player)
	case .Net:
		network_show()
	case .Record:
		if g_capture.shared != nil {
			window_go(g_capture.shared.window)
		}
	case .Volume:
		if button == 1 {
			menu_show(.Sound)
		} else {
			volume_mute()
		}
	case .Clock, .Bell:
		if button == 1 {
			menu_show(.Month if part == .Clock else .Notes)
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

// Beside the bar, below the part or above it. Nothing if there is no text. With `percent` also a meter in front of it.
@(private = "file")
tip_show :: proc "contextless" (text: string, part: Rect, s: ^Strip, percent := -1) {
	METER_COLUMNS :: 14 // our choice
	t := &g_tip
	r: Rect
	if text != "" {
		r.w, r.h = (ui.text_columns(text) + 2) * g_text.width, g_text.height + theme.GAP_OUT
		if percent >= 0 {
			r.w = (METER_COLUMNS + 8) * g_text.width // as wide for any number
		}
		r.x = clamp(part.x + (part.w - r.w) / 2, s.rect.x, max(s.rect.x + s.rect.w - r.w, s.rect.x))
		r.y = s.rect.y - theme.GAP_IN - r.h if g_settings.bar_bottom else s.rect.y + s.rect.h + theme.GAP_IN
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
	if percent < 0 {
		ui.label(&c, c.surface.clip, text, theme.FG_HI, .Center)
	} else {
		rest := c.surface.clip
		draw.split_left(&rest, g_text.width)
		draw.split_right(&rest, g_text.width)
		bar := draw.split_left(&rest, METER_COLUMNS * g_text.width)
		ui.meter(&c, {bar.x, bar.y + (bar.h - theme.GAP_IN) / 2, bar.w, theme.GAP_IN}, u64(percent), 100, theme.ACCENT)
		ui.label(&c, rest, text, theme.FG_HI, .Right)
	}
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

volume_mute :: proc "contextless" () {
	if g_volume > 0 {
		g_volume_loud = g_volume
		volume_wish(0)
	} else {
		volume_wish(g_volume_loud)
	}
}

// From a status such as "80%". Somebody else may have set it.
volume_told :: proc "contextless" (status: string) {
	percent, _ := fmt.read_u64(status)
	g_volume = int(min(percent, 100))
}
