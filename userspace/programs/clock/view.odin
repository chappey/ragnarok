package clock

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:theme"
import "lib:time"
import "lib:ui"

@(rodata)
tab_names := [Tab]string{.World = "World", .Stopwatch = "Stopwatch", .Timer = "Timer"}
@(rodata)
weekdays := [7]string{"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"}
@(rodata)
months := [12]string{
	"January", "February", "March", "April", "May", "June",
	"July", "August", "September", "October", "November", "December",
}
SHORT :: 3 // letters of these

CARD_COLUMNS  :: 25 // our choice: the least that a city needs, with its border
CARDS_MOST    :: 4 // our choice: in a row
TABLE_COLUMNS :: 64 // our choice: laps are hard to read if they are wider

g_large, g_small: Digits

// Returns what a click has asked for.
view_draw :: proc "contextless" () -> (action: Action) {
	g_now_us = ipc.now_us()
	c := &g_ui
	if !app.frame_begin(c) {
		return
	}
	defer app.frame_end(c)
	area := draw.inset(c.surface.clip, theme.PADDING)
	head := draw.split_top(&area, ui.line_height(c) + theme.GAP_IN)
	draw.split_top(&area, theme.GAP_OUT)
	foot := ui.status_bar(c, &area)
	for name, tab in tab_names {
		r := draw.split_left(&head, ui.columns(c, len(name) + 4))
		if ui.button(c, r, name, on = tab == g_tab) {
			action = Action(int(Action.World) + int(tab))
		}
		if tab == .Stopwatch && g_stopwatch.runs || tab == .Timer && g_timer.state == .Running { // a dot: it goes on
			side := theme.GAP_OUT - 2
			place := draw.Rect{r.x + r.w - c.text.width - side / 2, r.y + (r.h - side) / 2, side, side}
			draw.rounded_rect(c.surface, place, side / 2, theme.ON_ACCENT if tab == g_tab else theme.ACCENT)
		}
	}
	chosen: Action
	switch g_tab {
	case .World:     world_draw(c, area, foot)
	case .Stopwatch: chosen = stopwatch_draw(c, area, foot)
	case .Timer:     chosen = timer_draw(c, area, foot)
	}
	return chosen if chosen != .None else action
}

// -- World clocks --

world_draw :: proc "contextless" (c: ^ui.Context, area, foot: draw.Rect) {
	area, line := area, ui.line_height(c)
	unix, here := ipc.now_unix(), int(ipc.window_preferences().utc_offset_min)
	d := time.date_with_offset(unix, here)
	alone := area.h < 7 * line // no room for others
	r := ui.panel(c, draw.split_top(&area, area.h if alone else area.h * 3 / 10))
	draw.split_top(&area, theme.GAP_OUT)
	about: ui.Phrase
	short := r.w < ui.columns(c, 46)
	date_add(&about, d, short)
	if !short {
		ui.phrase_add(&about, " ")
		ui.phrase_number(&about, u64(d[0]))
	}
	ui.phrase_add(&about, "   UTC")
	offset_add(&about, here)
	ui.label(c, draw.split_bottom(&r, line), ui.phrase_text(&about), theme.MUTED_HI, .Center)
	draw.split_bottom(&r, theme.GAP_IN)
	clock: ui.Phrase
	clock_add(&clock, d, seconds = true)
	time_draw(c, &g_large, r, ui.phrase_text(&clock), half_of_day(d), theme.FG_HI)
	if alone {
		hints_draw(c, foot, "Tab next view", "q quit")
		return
	}

	// All of them, or a list to scroll if they do not fit.
	columns := clamp(area.w / (ui.columns(c, CARD_COLUMNS) + theme.GAP_OUT), 1, CARDS_MOST)
	rows := (len(cities) + columns - 1) / columns
	size := [2]int{(area.w + theme.GAP_OUT) / columns, (area.h + theme.GAP_OUT) / rows} // with the gap
	if size.y < 2 * line + 2 * theme.PADDING + theme.GAP_OUT || columns == 1 {
		list_draw(c, area, unix, here)
		hints_draw(c, foot, "Tab next view", "j k scroll", "q quit")
		return
	}
	for city, i in cities {
		at := [2]int{i % columns, i / columns} * size
		card_draw(c, {area.x + at.x, area.y + at.y, size.x - theme.GAP_OUT, size.y - theme.GAP_OUT}, city, unix, here)
	}
	hints_draw(c, foot, "Tab next view", "q quit")
}

// The digits stand below the name if there is room for that, and otherwise beside it.
card_draw :: proc "contextless" (c: ^ui.Context, place: draw.Rect, city: City, unix: i64, here: int) {
	line, offset := ui.line_height(c), city_offset(city, unix)
	d := time.date_with_offset(unix, offset)
	date, clock, zone: ui.Phrase
	date_add(&date, d, short = true)
	clock_add(&clock, d)
	ui.phrase_add(&zone, "UTC")
	offset_add(&zone, offset)
	later := day_text(unix, offset, here)

	r := ui.panel(c, place, theme.SURFACE)
	stacked := r.h >= 4 * line
	side := draw.split_left(&r, ui.columns(c, len("Los Angeles") + 1)) if !stacked else {}
	top := draw.split_top(&r, line) if stacked else draw.split_top(&side, side.h / 2)
	bottom := draw.split_bottom(&r, line) if stacked else side
	if stacked && city.name != "UTC" {
		ui.label(c, top, ui.phrase_text(&zone), theme.MUTED_HI, .Right)
	}
	ui.label(c, top, city.name, theme.FG_HI)
	if stacked {
		ui.label(c, bottom, later, theme.ACCENT, .Right)
		ui.label(c, bottom, ui.phrase_text(&date), theme.MUTED_HI)
		r = {r.x, r.y + theme.GAP_IN, r.w, r.h - 2 * theme.GAP_IN}
	} else {
		ui.label_next(c, &bottom, ui.phrase_text(&zone)[len("UTC"):], theme.MUTED_HI)
		draw.split_left(&bottom, c.text.width)
		ui.label(c, bottom, later, theme.ACCENT)
	}
	time_draw(c, &g_small, r, ui.phrase_text(&clock), half_of_day(d), theme.FG_HI)
}

list_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect, unix: i64, here: int) {
	rows, _ := ui.list(c, ui.panel(c, area), &g_cities)
	for place, i in ui.list_row(&rows) {
		r, offset := place, city_offset(cities[i], unix)
		d := time.date_with_offset(unix, offset)
		clock, zone: ui.Phrase
		clock_add(&clock, d)
		ui.phrase_add(&clock, half_of_day(d))
		offset_add(&zone, offset)
		wide := ui.columns(c, len("11:10") + len(half_of_day(d)) + 2)
		ui.label(c, draw.split_right(&r, wide), ui.phrase_text(&clock), theme.FG_HI, .Right)
		ui.label(c, draw.split_right(&r, ui.columns(c, 5)), day_text(unix, offset, here), theme.ACCENT, .Right)
		if r.w >= ui.columns(c, len("Los Angeles") + 8) {
			ui.label(c, draw.split_right(&r, ui.columns(c, 8)), ui.phrase_text(&zone), theme.MUTED_HI, .Right)
		}
		ui.label(c, r, cities[i].name)
	}
}

// "14:05", or "2:05" for clocks of 12 hours, which half_of_day belongs to
clock_add :: proc "contextless" (p: ^ui.Phrase, d: [6]u32, seconds := false) {
	if ipc.window_preferences().hour_24 {
		ui.phrase_number(p, u64(d[3]), 2)
	} else {
		ui.phrase_number(p, u64((d[3] + 11) % 12 + 1))
	}
	ui.phrase_add(p, ":")
	ui.phrase_number(p, u64(d[4]), 2)
	if seconds {
		ui.phrase_add(p, ":")
		ui.phrase_number(p, u64(d[5]), 2)
	}
}

half_of_day :: proc "contextless" (d: [6]u32) -> string {
	if ipc.window_preferences().hour_24 {
		return ""
	}
	return " AM" if d[3] < 12 else " PM"
}

date_add :: proc "contextless" (p: ^ui.Phrase, d: [6]u32, short: bool) {
	day, month := weekdays[time.weekday(d[0], d[1], d[2])], months[d[1] - 1]
	ui.phrase_add(p, day[:SHORT] if short else day, " ")
	ui.phrase_number(p, u64(d[2]))
	ui.phrase_add(p, " ", month[:SHORT] if short else month)
}

offset_add :: proc "contextless" (p: ^ui.Phrase, offset_min: int) {
	ui.phrase_add(p, "-" if offset_min < 0 else "+")
	ui.phrase_number(p, u64(abs(offset_min) / 60), 2)
	ui.phrase_add(p, ":")
	ui.phrase_number(p, u64(abs(offset_min) % 60), 2)
}

day_text :: proc "contextless" (unix: i64, there, here: int) -> string {
	switch day_difference(unix, there, here) {
	case 1:  return "+1 d"
	case -1: return "-1 d"
	}
	return ""
}

// -- Stopwatch --

stopwatch_draw :: proc "contextless" (c: ^ui.Context, area, foot: draw.Rect) -> Action {
	area, s := area, &g_stopwatch
	top := draw.split_top(&area, area.h * 9 / 20)
	draw.split_top(&area, theme.GAP_OUT)
	action := buttons_draw(c, &top, {
		{"Pause" if s.runs else "Start", "Space", .Toggle, s.runs},
		{"Lap", "l", .Lap, false},
		{"Reset", "r", .Reset, false},
	})
	shown: ui.Phrase
	duration_add(&shown, stopwatch_time(s, g_now_us))
	text := ui.phrase_text(&shown)
	part := len(text) - 3 // the hundredths
	time_draw(c, &g_large, ui.panel(c, top), text[:part], text[part:], theme.FG_HI, &g_small)

	area = ui.panel(c, area)
	g_laps.count = s.lap_count
	if s.lap_count == 0 {
		ui.label(c, area, "No laps yet", theme.MUTED, .Center)
		hints_draw(c, foot, "Tab next view", "q quit")
		return action
	}
	hints_draw(c, foot, "No room for more laps" if s.lap_count == LAPS_MOST else "", "Tab next view", "j k scroll", "q quit")
	fast, slow := max(u64), u64(0)
	for i in 0 ..< s.lap_count {
		fast, slow = min(fast, lap_time(s, i)), max(slow, lap_time(s, i))
	}
	NUMBER, TIME :: 4, 12
	draw.split_left(&area, (area.w - ui.columns(c, TABLE_COLUMNS)) / 2) // in the middle
	area.w = min(area.w, ui.columns(c, TABLE_COLUMNS))
	title := ui.line_take(c, &area)
	title = {title.x + theme.PADDING, title.y, title.w - 2 * theme.PADDING - theme.GAP_OUT, title.h} // as the rows
	columns := 3 if title.w >= ui.columns(c, NUMBER + 3 * TIME) else 2 if title.w >= ui.columns(c, NUMBER + 2 * TIME) else 1
	wide := (title.w - ui.columns(c, NUMBER)) / columns
	ui.label(c, draw.split_left(&title, ui.columns(c, NUMBER)), "#", theme.MUTED_HI)
	titles := [3]string{"Lap", "Change", "Total"}
	for name in titles[:columns] {
		ui.label(c, draw.split_left(&title, wide), name, theme.MUTED_HI, .Right)
	}
	rows, _ := ui.list(c, area, &g_laps)
	for place, row in ui.list_row(&rows) {
		r, i := place, s.lap_count - 1 - row // the last one is at the top
		ui.number(c, draw.split_left(&r, ui.columns(c, NUMBER)), u64(i) + 1, theme.MUTED_HI, .Left)
		lap, change, total: ui.Phrase
		this, color := lap_time(s, i), theme.FG_HI
		if s.lap_count > 1 && fast != slow {
			color = theme.OK if this == fast else theme.ERR if this == slow else color
		}
		duration_add(&lap, this)
		ui.label(c, draw.split_left(&r, wide), ui.phrase_text(&lap), color, .Right)
		if columns > 1 {
			if i > 0 {
				before := lap_time(s, i - 1)
				ui.phrase_add(&change, "+" if this >= before else "-")
				duration_add(&change, max(this, before) - min(this, before))
			}
			ui.label(c, draw.split_left(&r, wide), ui.phrase_text(&change), theme.FG, .Right)
		}
		if columns > 2 {
			duration_add(&total, s.laps[i])
			ui.label(c, draw.split_left(&r, wide), ui.phrase_text(&total), theme.FG, .Right)
		}
	}
	return action
}

// "04:05.67", with hours only if there are any
duration_add :: proc "contextless" (p: ^ui.Phrase, us: u64) {
	seconds_add(p, us / SECOND)
	ui.phrase_add(p, ".")
	ui.phrase_number(p, us % SECOND / HUNDREDTH, 2)
}

seconds_add :: proc "contextless" (p: ^ui.Phrase, seconds: u64) {
	if seconds >= 3600 {
		ui.phrase_number(p, seconds / 3600)
		ui.phrase_add(p, ":")
	}
	ui.phrase_number(p, seconds / 60 % 60, 2)
	ui.phrase_add(p, ":")
	ui.phrase_number(p, seconds % 60, 2)
}

// -- Timer --

timer_draw :: proc "contextless" (c: ^ui.Context, area, foot: draw.Rect) -> (action: Action) {
	area, t := area, &g_timer
	runs := t.state == .Running
	rows := [3][]Button {
		{{"Pause" if runs else "Start", "Space", .Toggle, runs}, {"Reset", "r", .Reset, false}},
		{
			{"-1 min", "j", .Minute_Less, false},
			{"-10 s", "h", .Seconds_Less, false},
			{"+10 s", "l", .Seconds_More, false},
			{"+1 min", "k", .Minute_More, false},
		},
		{
			{"5 min", "1", .Preset_1, t.total_us == presets_us[0]},
			{"15 min", "2", .Preset_2, t.total_us == presets_us[1]},
			{"25 min", "3", .Preset_3, t.total_us == presets_us[2]},
		},
	}
	for row in rows {
		if chosen := buttons_draw(c, &area, row); chosen != .None {
			action = chosen
		}
	}
	hints_draw(c, foot, "Tab next view", "q quit")

	rings := t.state == .Ringing
	lit := rings && (g_now_us - min(t.end_us, g_now_us)) / BLINK_US % 2 == 0
	color := theme.ON_ACCENT if lit else theme.ACCENT if rings else theme.FG_HI
	r := ui.panel(c, area, theme.ACCENT if lit else theme.BG, theme.ACCENT if rings else theme.BORDER)
	rest := timer_rest(t, g_now_us)
	bar := draw.split_bottom(&r, theme.GAP_OUT)
	draw.split_bottom(&r, theme.GAP_OUT)
	ui.meter(c, bar, t.total_us - min(rest, t.total_us), t.total_us, theme.ON_ACCENT if lit else theme.ACCENT)

	about: ui.Phrase
	switch t.state {
	case .Ready:   ui.phrase_add(&about, "Ready" if app.g_sound != nil else "Ready, but no sound card")
	case .Running: moment_add(&about, "Rings at ", ipc.now_unix() + i64(seconds_left(rest)))
	case .Paused:  ui.phrase_add(&about, "Paused")
	case .Ringing: ui.phrase_add(&about, "Time is up. Any key stops it")
	case .Over:    moment_add(&about, "Time was up at ", g_rung_unix)
	}
	about_color := color if rings else theme.WARN if t.state == .Over else theme.MUTED_HI
	ui.label(c, draw.split_bottom(&r, ui.line_height(c)), ui.phrase_text(&about), about_color, .Center)
	draw.split_bottom(&r, theme.GAP_IN)
	left: ui.Phrase
	seconds_add(&left, seconds_left(rest))
	time_draw(c, &g_large, r, ui.phrase_text(&left), "", color)
	return
}

moment_add :: proc "contextless" (p: ^ui.Phrase, before: string, unix: i64) {
	d := time.date_with_offset(unix, int(ipc.window_preferences().utc_offset_min))
	ui.phrase_add(p, before)
	clock_add(p, d)
	ui.phrase_add(p, half_of_day(d))
}

// -- Parts --

Button :: struct {
	text, key: string,
	action:    Action,
	on:        bool,
}

// A row at the bottom of the area, in the middle. Without the keys if there is no room for them.
buttons_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, buttons: []Button) -> (action: Action) {
	r := draw.split_bottom(area, ui.line_height(c) + theme.GAP_IN)
	draw.split_bottom(area, theme.GAP_OUT)
	long, short := -theme.GAP_OUT, -theme.GAP_OUT
	for b in buttons {
		short += ui.columns(c, len(b.text) + 2) + theme.GAP_OUT
		long += ui.columns(c, len(b.text) + len(b.key) + 5) + theme.GAP_OUT
	}
	with_keys := long <= r.w
	draw.split_left(&r, (r.w - (long if with_keys else short)) / 2)
	for b in buttons {
		text: ui.Phrase
		ui.phrase_add(&text, b.text)
		if with_keys {
			ui.phrase_add(&text, " (", b.key, ")")
		}
		place := draw.split_left(&r, ui.columns(c, text.count + 2))
		draw.split_left(&r, theme.GAP_OUT)
		draw.rounded_rect(c.surface, place, theme.RADIUS, theme.SURFACE)
		if ui.button(c, place, ui.phrase_text(&text), b.on) {
			action = b.action
		}
	}
	return
}

// As many of them as fit
hints_draw :: proc "contextless" (c: ^ui.Context, foot: draw.Rect, hints: ..string) {
	r := foot
	for hint in hints {
		if hint != "" && ui.columns(c, len(hint)) <= r.w {
			ui.label_next(c, &r, hint, theme.MUTED_HI)
			draw.split_left(&r, ui.columns(c, 2))
		}
	}
}
