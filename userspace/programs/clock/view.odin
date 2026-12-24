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

TABLE_COLUMNS :: 64 // our choice: laps are hard to read if they are wider
TIMERS_WIDE   :: 76 // our choice: columns from which on the timers stand beside the one on show
TIMERS_COLUMNS :: 28
TIMERS_LINES  :: 24 // lines from which on they stand below it in a narrower window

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
	narrow := head.w < ui.columns(c, 33) // that all three take
	for name, tab in tab_names {
		name := "Watch" if narrow && tab == .Stopwatch else name
		r := draw.split_left(&head, ui.columns(c, len(name) + (2 if narrow else 4)))
		if ui.button(c, r, name, on = tab == g_tab) {
			action = Action(int(Action.World) + int(tab))
		}
		runs := tab == .Stopwatch && g_stopwatch.runs
		if tab == .Timer {
			for t in timers_now() {
				runs |= t.state == .Running
			}
		}
		if runs { // a dot: it goes on
			side := theme.GAP_OUT - 2
			place := draw.Rect{r.x + r.w - (side + 2 if narrow else c.text.width + side / 2), r.y + (r.h - side) / 2, side, side}
			draw.rounded_rect(c.surface, place, side / 2, theme.ON_ACCENT if tab == g_tab else theme.ACCENT)
		}
	}
	chosen: Action
	switch g_tab {
	case .World:     chosen = world_draw(c, area, head, foot)
	case .Stopwatch: chosen = stopwatch_draw(c, area, foot)
	case .Timer:     chosen = timer_draw(c, area, foot)
	}
	return chosen if chosen != .None else action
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
	area, t, line := area, timer_now(), ui.line_height(c)
	if g_typing != .None {
		r := foot
		ui.text_input(c, r, "New timer: " if g_typing == .New else "Name and time: ", &g_typed)
	}
	if g_timer_list.count > 1 {
		side: draw.Rect
		if area.w >= ui.columns(c, TIMERS_WIDE) {
			side = draw.split_right(&area, ui.columns(c, TIMERS_COLUMNS))
			draw.split_right(&area, theme.GAP_OUT)
		} else if area.h >= TIMERS_LINES * line {
			side = draw.split_bottom(&area, min(g_timer_list.count, 5) * line + 2 * theme.PADDING)
			draw.split_bottom(&area, theme.GAP_OUT)
		}
		if side.h > 0 {
			picked := g_timer_list.picked
			timers_draw(c, ui.panel(c, side))
			if g_timer_list.picked != picked { // the rest of the picture is about that one
				t = timer_now()
				g_typing = .None if g_typing == .Change else g_typing
			}
		}
	}
	runs := t.state == .Running
	rows := [4][]Button {
		{{"Pause" if runs else "Start", "Space", .Toggle, runs}, {"Reset", "r", .Reset, false}},
		{{"New", "n", .New, false}, {"Change", "e", .Change, false}, {"Delete", "d", .Delete, false}},
		{
			{"-1 min", "j", .Minute_Less, false},
			{"-10 s", "h", .Seconds_Less, false},
			{"+10 s", "l", .Seconds_More, false},
			{"+1 min", "k", .Minute_More, false},
		},
		{
			{"5 min", "1", .Preset_1, !t.pomodoro && t.total_us == presets_us[0]},
			{"15 min", "2", .Preset_2, !t.pomodoro && t.total_us == presets_us[1]},
			{"25 min", "3", .Preset_3, !t.pomodoro && t.total_us == presets_us[2]},
			{"Pomodoro", "p", .Pomodoro, t.pomodoro},
		},
	}
	for row in rows {
		if area.h < 7 * line { // the time matters most, and every button has a key
			break
		}
		if chosen := buttons_draw(c, &area, row); chosen != .None {
			action = chosen
		}
	}
	if g_message != "" && g_typing == .None {
		ui.label(c, foot, g_message, theme.ERR)
	} else if g_typing == .None {
		hints_draw(c, foot, "Space start", "n new", "p Pomodoro", "[ ] others" if g_timer_list.count > 1 else "", "Tab next view", "q quit")
	}

	rings := t.state == .Ringing
	lit := rings && (g_now_us - min(t.end_us, g_now_us)) / BLINK_US % 2 == 0
	color := theme.ON_ACCENT if lit else theme.ACCENT if rings else theme.FG_HI
	r := ui.panel(c, area, theme.ACCENT if lit else theme.BG, theme.ACCENT if rings else theme.BORDER)
	rest := timer_rest(t, g_now_us)
	title: ui.Phrase
	title_add(&title, t)
	has_title := (t.name_count > 0 || g_timer_list.count > 1) && r.h >= 5 * line
	if has_title {
		ui.label(c, ui.line_take(c, &r), ui.phrase_text(&title), color if rings else theme.FG_HI, .Center)
	}
	if g_typing != .None && g_message != "" && r.h >= 3 * line {
		ui.label(c, draw.split_bottom(&r, line), g_message, theme.ERR, .Center)
	}
	if r.h >= 4 * line {
		bar := draw.split_bottom(&r, theme.GAP_OUT)
		draw.split_bottom(&r, theme.GAP_OUT)
		ui.meter(c, bar, t.total_us - min(rest, t.total_us), t.total_us, theme.ON_ACCENT if lit else timer_color(t))
	}

	about: ui.Phrase
	switch t.state {
	case .Ready:   ui.phrase_add(&about, "Ready" if app.g_sound != nil else "Ready, but no sound card")
	case .Running: moment_add(&about, "Rings at ", ipc.now_unix() + i64(seconds_left(rest)))
	case .Paused:  ui.phrase_add(&about, "Paused")
	case .Ringing:
		switch {
		case !t.pomodoro: ui.phrase_add(&about, "Time is up. Any key stops it")
		case t.is_break:  ui.phrase_add(&about, "Any key goes on with work")
		case:             ui.phrase_add(&about, "Any key begins the break")
		}
	case .Over:    moment_add(&about, "Time was up at ", g_rung_unix[g_timer_list.picked])
	}
	if !has_title && t.name_count > 0 && r.h < 5 * line && t.state != .Ringing { // no room for both
		about = title
	}
	about_color := color if rings else theme.WARN if t.state == .Over else theme.MUTED_HI
	ui.label(c, draw.split_bottom(&r, line), ui.phrase_text(&about), about_color, .Center)
	draw.split_bottom(&r, theme.GAP_IN)
	left: ui.Phrase
	seconds_add(&left, seconds_left(rest))
	time_draw(c, &g_large, r, ui.phrase_text(&left), "", color)
	return
}

// All of them, each with what is left.
timers_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	rows, _ := ui.list(c, area, &g_timer_list)
	for place, i in ui.list_row(&rows) {
		r, t := place, &g_timers[i]
		rest := timer_rest(t, g_now_us)
		ring := draw.split_left(&r, c.text.height)
		rest_draw(c, {ring.x, ring.y + (ring.h - ring.w) / 2, ring.w, ring.w}, f64(rest) / f64(max(t.total_us, 1)), timer_color(t))
		draw.split_left(&r, theme.GAP_IN)
		left, title: ui.Phrase
		seconds_add(&left, seconds_left(rest))
		text := ui.phrase_text(&left)
		ui.label(c, draw.split_right(&r, ui.columns(c, len(text) + 1)), text, timer_color(t) if t.state != .Ready else theme.MUTED_HI, .Right)
		title_add(&title, t)
		ui.label(c, r, ui.phrase_text(&title), theme.FG_HI if i == g_timer_list.picked else theme.FG)
	}
}

// Embers while it runs, ice while it stands still, and fire once it is over
timer_color :: proc "contextless" (t: ^Timer) -> u32 {
	switch t.state {
	case .Ready:           return theme.ACCENT
	case .Running:         return theme.OK if t.is_break else theme.WARN
	case .Paused:          return theme.CODE_NUMBER
	case .Ringing, .Over:
	}
	return theme.ERR
}

title_add :: proc "contextless" (p: ^ui.Phrase, t: ^Timer) {
	if t.name_count == 0 {
		ui.phrase_add(p, "Timer of ")
		seconds_add(p, t.total_us / SECOND)
		return
	}
	ui.phrase_add(p, timer_name(t))
	if t.pomodoro {
		ui.phrase_add(p, ": break " if t.is_break else ": work ")
		ui.phrase_number(p, u64(t.round))
	}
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
