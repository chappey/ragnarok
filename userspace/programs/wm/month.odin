package wm

import "lib:draw"
import "lib:ipc"
import "lib:keys"
import "lib:theme"
import "lib:time"
import "lib:ui"

// The month, below the clock in the bar. It has no events: only `calendar` has their file. Services 5.6, Security 3.8

MONTH_WEEKS :: 6 // always, so that it does not change its height

@(private = "file", rodata)
g_month_names := [12]string{"January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"}
@(private = "file", rodata)
g_day_names := [7]string{"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"}

g_month: struct {
	year, month: u32, // on show
	today:       [3]u32,
}

@(private = "file")
today_read :: proc "contextless" () -> [3]u32 {
	d := time.date_with_offset(ipc.now_unix(), g_settings.utc_offset_min)
	return {d[0], d[1], d[2]}
}

// Of one day
@(private = "file")
cell_size :: proc "contextless" () -> [2]int {
	return {5 * g_text.width, g_text.height + 2 * theme.GAP_IN}
}

month_open :: proc "contextless" () {
	g_month.today = today_read()
	g_month.year, g_month.month = g_month.today[0], g_month.today[1]
	cell := cell_size()
	lines := 3 * (g_text.height + theme.GAP_IN) + 4 * theme.GAP_OUT + 1
	popover_place(.Clock, 7 * cell.x + 4 * theme.PADDING, (MONTH_WEEKS + 1) * cell.y + lines + 4 * theme.PADDING)
}

// Midnight may come while it is open.
month_look :: proc "contextless" () {
	if g_menu == .Month && today_read() != g_month.today {
		g_month.today = today_read()
		menu_draw()
	}
}

@(private = "file")
month_step :: proc "contextless" (by: int) {
	at := clamp(int(g_month.year) * 12 + int(g_month.month) - 1 + by, 12, 9999 * 12 + 11) // as lib:time has them
	g_month.year, g_month.month = u32(at / 12), u32(at % 12) + 1
}

@(private = "file")
month_today :: proc "contextless" () {
	g_month.year, g_month.month = g_month.today[0], g_month.today[1]
}

month_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case keys.ESCAPE, 'q':
		menu_close()
		return
	case '\n', 'c':
		month_leave(.Calendar if key == '\n' else .Clock)
		return
	case keys.LEFT, keys.PAGE_UP, 'h', '[':    month_step(-1)
	case keys.RIGHT, keys.PAGE_DOWN, 'l', ']': month_step(1)
	case keys.UP, 'k', '{':                    month_step(-12)
	case keys.DOWN, 'j', '}':                  month_step(12)
	case keys.HOME, 't':                       month_today()
	case:                                      return
	}
	menu_draw()
}

// Such as "Thursday, 24 December"
date_phrase :: proc "contextless" (text: ^ui.Phrase, date: [3]u32) {
	ui.phrase_add(text, g_day_names[time.weekday(date[0], date[1], date[2])], ", ")
	ui.phrase_number(text, u64(date[2]))
	ui.phrase_add(text, " ", g_month_names[date[1] - 1])
}

// To the calendar or the clock that is open, or a new one.
@(private = "file")
month_leave :: proc "contextless" (to: ipc.App) {
	menu_close()
	for &w in g_windows {
		if w.shared != nil && ipc.name_text(&w.name) == ("calendar" if to == .Calendar else "clock") {
			window_go(w.id)
			return
		}
	}
	app_open(to)
}

// Another month is drawn at once.
month_draw :: proc "contextless" () {
	for {
		changed, opens, to := month_paint()
		if opens {
			month_leave(to)
			return
		}
		if !changed {
			return
		}
	}
}

@(private = "file")
month_paint :: proc "contextless" () -> (changed, opens: bool, to: ipc.App) {
	c, m := &g_menu_ui, &g_month
	area := popover_begin(c)
	defer popover_end(c)
	if c.wheel != 0 {
		month_step(-c.wheel)
	}
	line := ui.line_height(c)

	text: ui.Phrase
	date_phrase(&text, m.today)
	ui.label(c, draw.split_top(&area, line), ui.phrase_text(&text), theme.ACCENT)
	draw.split_top(&area, theme.GAP_OUT)

	head := draw.split_top(&area, line)
	for icon, i in ([2]Icon{.Right, .Left}) {
		r := draw.split_right(&head, cell_size().x)
		if ui.button(c, r, "") {
			month_step(-1 if i == 1 else 1)
			changed = true
		}
		size := icon_size()
		icon_draw(c.surface, icon, r.x + (r.w - size) / 2, r.y + (r.h - size) / 2, size, theme.FG_HI)
	}
	if m.year != m.today[0] || m.month != m.today[1] {
		if ui.button(c, draw.split_right(&head, ui.columns(c, 7)), "Today") {
			month_today()
			changed = true
		}
	}
	name: ui.Phrase
	ui.phrase_add(&name, g_month_names[m.month - 1], " ")
	ui.phrase_number(&name, u64(m.year))
	ui.label(c, head, ui.phrase_text(&name), theme.FG_HI)
	draw.split_top(&area, theme.GAP_OUT)

	cell := cell_size()
	names := draw.split_top(&area, cell.y)
	for day in g_day_names {
		ui.label(c, draw.split_left(&names, cell.x), day[:2], theme.MUTED_HI, .Center)
	}
	days := draw.split_top(&area, MONTH_WEEKS * cell.y)
	first := int(time.weekday(m.year, m.month, 1))
	count := int(time.days_in_month(m.year, m.month))
	before := int(time.days_in_month(m.year, (m.month + 10) % 12 + 1)) // December has 31 days in any year
	is_today := [2]u32{m.year, m.month} == [2]u32{m.today[0], m.today[1]}
	for i in 0 ..< 7 * MONTH_WEEKS {
		day := i - first + 1
		r := Rect{days.x + i % 7 * cell.x, days.y + i / 7 * cell.y, cell.x, cell.y}
		if day < 1 || day > count {
			ui.number(c, r, u64(day + before if day < 1 else day - count), theme.MUTED, .Center)
			continue
		}
		color := theme.FG if i % 7 != 0 && i % 7 != 6 else theme.MUTED_HI
		if is_today && day == int(m.today[2]) {
			icon_draw(c.surface, .Disc, r.x + (r.w - r.h) / 2, r.y, r.h, theme.ACCENT, filled = true)
			color = theme.ON_ACCENT
		}
		ui.number(c, r, u64(day), color, .Center)
	}
	draw.split_top(&area, theme.GAP_OUT)
	draw.fill(c.surface, {area.x, area.y, area.w, 1}, theme.LINE)
	draw.split_top(&area, theme.GAP_OUT + 1)
	foot := draw.split_top(&area, line)
	if ui.button(c, draw.split_left(&foot, foot.w / 2), "Open Calendar", color = theme.FG_HI) {
		opens, to = true, .Calendar
	}
	if ui.button(c, foot, "Open Clock", color = theme.FG_HI) {
		opens, to = true, .Clock
	}
	return
}
