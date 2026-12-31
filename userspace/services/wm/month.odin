package wm

import "lib:draw"
import "lib:ipc"
import "lib:time"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

// The month, below the clock in the bar, with a dot for each day that has events and those that are left today: `remind`
// tells us, as we never read the calendar. A click on a day opens it there. [doc:services/05-wm#5] (5.6),
// [doc:services/91-reminders#91]

DOT         :: 4 // our choice, pixels
MONTH_WEEKS :: 6 // always, so that it does not change its height

g_month: struct {
	year, month: u32, // on show
	today:       [3]u32,
	lines:       int, // that there was room for
}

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
	month_place()
}

// The days that we want to know of, also before anybody looks: then they are there at once.
month_wanted :: proc "contextless" () -> (year, month: u32) {
	if g_menu == .Month {
		return g_month.year, g_month.month
	}
	today := today_read()
	return today[0], today[1]
}

// Lines for the events of today, one of which can say how many more there are
@(private = "file")
month_lines :: proc "contextless" () -> int {
	s := &g_agenda.now
	return int(s.line_count) + (1 if s.count > s.line_count else 0)
}

// Another day has events, or today has others.
month_news :: proc "contextless" () {
	if g_menu != .Month {
		return
	}
	if month_lines() != g_month.lines {
		month_place()
	}
	menu_draw()
}

@(private = "file")
month_place :: proc "contextless" () {
	g_month.lines = month_lines()
	cell := cell_size()
	lines := (3 + g_month.lines) * (g_text.height + theme.GAP_IN) + 4 * theme.GAP_OUT + 1
	if g_month.lines > 0 {
		lines += 2 * theme.GAP_OUT + 1
	}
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
	buffer: [time.TEXT_BYTES]u8
	ui.phrase_add(text, time.day_text(buffer[:], {date[0], date[1], date[2], 0, 0, 0}))
}

// To the calendar or the clock that is open, or a new one.
@(private = "file")
month_leave :: proc "contextless" (to: ipc.App, date: [3]u32 = {}) {
	menu_close()
	if to == .Calendar && date != {} {
		calendar_show(date)
	} else if w := window_named(ipc.app_names[to]); w >= 0 {
		window_go(g_windows[w].id)
	} else {
		app_open(to)
	}
}

@(private = "file")
window_named :: proc "contextless" (name: string) -> int {
	for &w, i in g_windows {
		if w.shared != nil && ipc.name_text(&w.name) == name {
			return i
		}
	}
	return -1
}

// The calendar at some day.
calendar_show :: proc "contextless" (date: [3]u32) {
	if w := window_named("calendar"); w >= 0 {
		window_go(g_windows[w].id)
		send(w, {kind = .Day, x = i16(date[0]), y = i16(date[1] * 100 + date[2])})
		return
	}
	@(static) text: [time.TEXT_BYTES]u8 // the request goes out later
	waits := request_has(raw_data(text[:]))
	about := time.date_text(text[:], {date[0], date[1], date[2], 0, 0, 0})
	if !waits { // or else it opens at the day that was chosen last
		request_add({op = .App, id = u32(ipc.App.Calendar), about = about})
	}
}

// Another month is drawn at once.
month_draw :: proc "contextless" () {
	for {
		changed, opens, to, date := month_paint()
		if opens {
			month_leave(to, date)
			return
		}
		if !changed {
			return
		}
	}
}
@(private = "file")
month_paint :: proc "contextless" () -> (changed, opens: bool, to: ipc.App, date: [3]u32) {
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
	ui.phrase_add(&name, time.MONTHS[m.month - 1], " ")
	ui.phrase_number(&name, u64(m.year))
	ui.label(c, head, ui.phrase_text(&name), theme.FG_HI)
	draw.split_top(&area, theme.GAP_OUT)

	cell := cell_size()
	names := draw.split_top(&area, cell.y)
	for day in time.WEEKDAYS {
		ui.label(c, draw.split_left(&names, cell.x), day[:2], theme.MUTED_HI, .Center)
	}
	days := draw.split_top(&area, MONTH_WEEKS * cell.y)
	first := int(time.weekday(m.year, m.month, 1))
	count := int(time.days_in_month(m.year, m.month))
	before := int(time.days_in_month(m.year, (m.month + 10) % 12 + 1)) // December has 31 days in any year
	known := g_agenda.now.year == m.year && g_agenda.now.month == m.month // or it is on its way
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
		if ui.button(c, draw.inset(r, 1), "") {
			opens, to, date = true, .Calendar, {m.year, m.month, u32(day)}
		}
		ui.number(c, r, u64(day), color, .Center)
		if known && g_agenda.now.days >> u32(day - 1) & 1 != 0 {
			draw.rounded_rect(c.surface, {r.x + (r.w - DOT) / 2, r.y + r.h - DOT - 1, DOT, DOT}, DOT / 2, color if is_today && day == int(m.today[2]) else theme.ACCENT)
		}
	}
	if m.lines > 0 {
		draw.split_top(&area, theme.GAP_OUT)
		draw.fill(c.surface, {area.x, area.y, area.w, 1}, theme.LINE)
		draw.split_top(&area, theme.GAP_OUT + 1)
		s := &g_agenda.now
		for i in 0 ..< m.lines {
			r := draw.split_top(&area, line)
			if ui.button(c, r, "") {
				opens, to, date = true, .Calendar, m.today
			}
			at: ui.Phrase
			if i == int(s.line_count) {
				ui.phrase_add(&at, "and ")
				ui.phrase_number(&at, u64(s.count - s.line_count))
				ui.phrase_add(&at, " more")
				ui.label(c, r, ui.phrase_text(&at), theme.MUTED_HI)
				break
			}
			event := &s.lines[i]
			clock: [time.TEXT_BYTES]u8
			begin := u32(max(event.begin, 0))
			when_ := time.clock_text(clock[:], {3 = begin / 60, 4 = begin % 60}, g_settings.hour_24) if event.begin >= 0 else "all day"
			ui.label(c, draw.split_left(&r, ui.columns(c, 9)), when_, theme.MUTED_HI)
			ui.label(c, r, string(event.text[:event.count]), theme.FG)
		}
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
