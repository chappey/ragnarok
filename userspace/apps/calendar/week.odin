package calendar

import "lib:draw"
import "lib:ipc"
import "lib:strings"
import "lib:system/calendar"
import "lib:time"
import "lib:ui"
import "lib:ui/theme"

// A week with the hours down its side: events are as high as they last, and those at the same time stand side by side.

WEEK_EVENTS     :: 64 // our choice: more of a day are counted only
WEEK_LANES      :: 6 // side by side
ALL_DAY_ROWS    :: 3 // at most, above the hours
SHOWN_LEAST     :: 30 // minutes, so that a short event can be seen and clicked
WEEK_HOURS_FROM :: 4 // lines that the hours need, or the row above them is left out
TITLE_COLUMNS   :: 4 // that a title needs to mean something

Week_Look :: enum {
	Stay,
	Day, // now, or where the events of the week begin
	Event, // the picked one
}

Week_Day :: struct {
	date:   calendar.Date,
	is_day: bool,
	count:  int, // that are in `events`
	more:   int, // that are not
	events: [WEEK_EVENTS]calendar.Event,
	lanes:  [WEEK_EVENTS][2]u8, // which of how many
}

g_week: [7]Week_Day // around the chosen day
g_week_look: Week_Look // what to show with the next picture
g_week_top: int // minutes from midnight
g_week_seen: int // how many there was room for

week_make :: proc "contextless" () {
	for &day, i in g_week {
		day.date, day.is_day = calendar.day_move(g_day, i - calendar.weekday_of(g_day))
		day.count, day.more = 0, 0
		if !day.is_day {
			continue
		}
		count := calendar.day_find(events_now(), day.date, g_found[:], g_only_number)
		day.count = copy(day.events[:], g_found[:count])
		day.more = count - day.count
		lanes_make(&day)
	}
}

shown_end :: proc "contextless" (e: calendar.Event) -> int {
	return min(int(e.begin) + max(int(e.minutes), SHOWN_LEAST), calendar.MINUTES_MOST)
}

// Each event gets the first lane that is free by then. All that touch each other, also through others, are as narrow.
lanes_make :: proc "contextless" (day: ^Week_Day) {
	ends: [WEEK_LANES]int
	first, used, end := 0, 0, 0
	for e, i in day.events[:day.count] {
		if e.begin == calendar.ALL_DAY {
			first = i + 1
			continue
		}
		if int(e.begin) >= end {
			lanes_close(day.lanes[first:i], used)
			first, used, ends = i, 0, {}
		}
		lane := WEEK_LANES - 1 // the last one takes what is left, one on top of the other
		for until, l in ends {
			if until <= int(e.begin) {
				lane = l
				break
			}
		}
		ends[lane] = max(ends[lane], shown_end(e))
		used = max(used, lane + 1)
		end = max(end, shown_end(e))
		day.lanes[i] = {u8(lane), 1}
	}
	lanes_close(day.lanes[first:day.count], used)
}

@(private = "file")
lanes_close :: proc "contextless" (lanes: [][2]u8, used: int) {
	for &lane in lanes {
		lane[1] = u8(max(used, 1))
	}
}

week_scroll :: proc "contextless" (hours: int) {
	g_week_top += hours * 60 // the picture sees to its limits
	g_week_look = .Stay
}

@(private = "file")
week_look :: proc "contextless" (seen: int, now: calendar.Date) {
	if seen != g_week_seen && g_week_look == .Stay {
		g_week_look = .Day
	}
	g_week_seen = seen
	switch g_week_look {
	case .Stay:
	case .Event:
		if g_list.count > 0 && g_day_events[g_list.picked].begin != calendar.ALL_DAY {
			e := g_day_events[g_list.picked]
			g_week_top = clamp(g_week_top, min(shown_end(e) - seen, int(e.begin)), int(e.begin))
		}
	case .Day:
		g_week_top = 8 * 60 // our choice, if nothing is earlier
		for &day in g_week {
			for e in day.events[:day.count] {
				if e.begin != calendar.ALL_DAY {
					g_week_top = min(g_week_top, int(e.begin) / 60 * 60)
				}
			}
			if day.is_day && day.date == now {
				g_week_top = int(local_now() % time.DAY / 60) - seen / 3
				break
			}
		}
	}
	g_week_look = .Stay
	g_week_top = clamp(g_week_top, 0, max(calendar.MINUTES_MOST - seen, 0))
}

week_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect, now: calendar.Date) -> (changed: bool) {
	area := area
	whole, line := bool(ipc.window_preferences().hour_24), ui.line_height(c)
	wide := area.w >= ui.columns(c, 40)
	hours_width := ui.columns(c, 6 if wide else 3)

	head := draw.split_top(&area, line)
	draw.split_left(&head, hours_width)
	rows := 0
	for &day, i in g_week {
		count := 0
		for e in day.events[:day.count] {
			count += 1 if e.begin == calendar.ALL_DAY else 0
		}
		rows = max(rows, count)
		if !day.is_day {
			continue
		}
		r := week_column(head, i)
		if day.date == g_day {
			draw.rounded_rect(c.surface, r, theme.GAP_IN, theme.SELECTED)
		}
		name: ui.Phrase
		short := 3 if r.w >= ui.columns(c, 6) else 1
		if r.w >= ui.columns(c, 4) {
			ui.phrase_add(&name, time.WEEKDAYS[i][:short], " ")
		}
		ui.phrase_number(&name, u64(day.date.day))
		if ui.button(c, r, ui.phrase_text(&name), color = theme.ACCENT if day.date == now else theme.FG if day.date == g_day else theme.MUTED_HI) {
			day_set(day.date)
			return true
		}
	}
	draw.split_top(&area, 2)

	if rows = min(rows, ALL_DAY_ROWS, area.h / line - WEEK_HOURS_FROM); rows > 0 {
		strip := draw.split_top(&area, rows * line)
		draw.split_top(&area, 2)
		label := draw.split_left(&strip, hours_width)
		if wide {
			ui.label(c, {label.x, label.y, label.w, line}, "all", theme.MUTED)
		}
		for &day, i in g_week {
			place := week_column(strip, i)
			count := 0
			for e in day.events[:day.count] {
				count += 1 if e.begin == calendar.ALL_DAY else 0
			}
			for n in 0 ..< min(count, rows) {
				r := ui.line_take(c, &place)
				r.h -= 2
				if n == rows - 1 && count > rows {
					more: ui.Phrase
					ui.phrase_add(&more, "+")
					ui.phrase_number(&more, u64(count - n))
					ui.label(c, r, ui.phrase_text(&more), theme.MUTED_HI)
				} else {
					changed |= week_event_draw(c, r, &day, day.events[n])
				}
				if changed {
					return
				}
			}
		}
	}

	if area.h < line {
		return
	}
	hour_height := max(area.h / 24, line * 3 / 2)
	seen := area.h * 60 / hour_height
	if c.wheel != 0 && draw.contains(area, c.pointer) {
		week_scroll(-c.wheel)
	}
	week_look(seen, now)

	surface := c.surface
	c.surface = draw.clipped(c.surface, area)
	defer c.surface = surface
	for hour in g_week_top / 60 ..< 24 {
		y := area.y + (hour * 60 - g_week_top) * hour_height / 60
		if y >= area.y + area.h {
			break
		}
		draw.hline(c.surface, area.x + hours_width, y, area.w - hours_width, theme.BORDER_LO)
		text: ui.Phrase
		if whole || !wide {
			ui.phrase_number(&text, u64(hour), 2)
			ui.phrase_add(&text, ":00" if wide else "")
		} else {
			ui.phrase_number(&text, u64((hour + 11) % 12 + 1))
			ui.phrase_add(&text, time.half_of_day(u32(hour), whole))
		}
		ui.label(c, {area.x, y, hours_width, c.text.height}, ui.phrase_text(&text), theme.MUTED)
	}
	grid := area
	draw.split_left(&grid, hours_width)
	for &day, i in g_week {
		column := week_column(grid, i)
		draw.fill(c.surface, {column.x - 2, area.y, 1, area.h}, theme.BORDER_LO)
		if !day.is_day {
			continue
		}
		for pass in 0 ..< 2 { // the picked one on top, as it can lie below another
			for e, n in day.events[:day.count] {
				if e.begin == calendar.ALL_DAY || is_picked(day.date, e) != (pass == 1) {
					continue
				}
				lane, lanes := int(day.lanes[n][0]), int(day.lanes[n][1])
				top := (int(e.begin) - g_week_top) * hour_height / 60
				bottom := (shown_end(e) - g_week_top) * hour_height / 60
				r := draw.Rect{column.x + column.w * lane / lanes, area.y + top, column.w / lanes - 1, bottom - top - 1}
				if week_event_draw(c, r, &day, e) {
					return true
				}
			}
		}
		if day.more > 0 {
			more: ui.Phrase
			ui.phrase_add(&more, "+")
			ui.phrase_number(&more, u64(day.more))
			ui.label(c, {column.x, area.y + area.h - line, column.w, line}, ui.phrase_text(&more), theme.WARN, .Right)
		}
		if ui.clicked(c, draw.intersect(column, c.surface.clip)) {
			if day.date != g_day {
				day_set(day.date)
			} else if g_mode == .Look { // a second click begins an event there
				minute := clamp(g_week_top + (c.pointer.y - area.y) * 60 / hour_height, 0, calendar.MINUTES_MOST - 1) / SHOWN_LEAST * SHOWN_LEAST
				text: ui.Phrase
				ui.phrase_number(&text, u64(minute / 60), 2)
				ui.phrase_add(&text, ":")
				ui.phrase_number(&text, u64(minute % 60), 2)
				ui.phrase_add(&text, " ")
				typing_begin(ui.phrase_text(&text))
			}
			return true
		}
		if day.date == now {
			y := area.y + (int(local_now() % time.DAY / 60) - g_week_top) * hour_height / 60
			draw.fill(c.surface, {column.x, y - 1, column.w, 2}, theme.WARN)
			draw.rounded_rect(c.surface, {column.x - 4, y - 4, 8, 8}, 4, theme.WARN)
		}
	}
	return
}

@(private = "file")
week_column :: proc "contextless" (r: draw.Rect, i: int) -> draw.Rect {
	x := r.w * i / 7
	return {r.x + x + 2, r.y, r.w * (i + 1) / 7 - x - 4, r.h}
}

is_picked :: proc "contextless" (date: calendar.Date, e: calendar.Event) -> bool {
	return date == g_day && g_list.count > 0 && g_day_events[g_list.picked].line == e.line
}

// True if it was clicked, and is picked now.
@(private = "file")
week_event_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, day: ^Week_Day, e: calendar.Event) -> bool {
	if draw.is_empty(draw.intersect(r, c.surface.clip)) {
		return false
	}
	color, picked := event_color(e), is_picked(day.date, e)
	draw.rounded_rect(c.surface, r, theme.GAP_IN, color if picked else theme.SURFACE)
	if picked {
		draw.rounded_rect(c.surface, draw.inset(r, 1), theme.GAP_IN - 1, theme.SELECTED)
	}
	draw.fill(c.surface, {r.x, r.y + 2, 3, r.h - 4}, color)
	area := draw.Rect{r.x + 5, r.y + 1, r.w - 6, r.h - 2}
	title := calendar.title_short(calendar.title_text(text_now(), e))
	if area.w >= ui.columns(c, TITLE_COLUMNS) {
		if area.h < 2 * c.text.height {
			ui.label(c, {area.x, area.y, area.w, max(area.h, c.text.height)}, title, theme.FG_HI if picked else theme.FG)
		} else {
			for title != "" && area.h >= c.text.height { // breaks anywhere: a column has few letters
				columns, end := area.w / c.text.width, 0
				for end < len(title) && (columns > 0 || title[end] & 0xC0 == 0x80) {
					columns -= 1 if title[end] & 0xC0 != 0x80 else 0
					end += 1
				}
				ui.label(c, draw.split_top(&area, c.text.height), title[:end], theme.FG_HI if picked else theme.FG)
				title = strings.trim(title[end:])
			}
		}
	}
	if !ui.clicked(c, draw.intersect(r, c.surface.clip)) {
		return false
	}
	event_pick(day.date, e)
	return true
}

// Goes to an event of any day in sight.
event_pick :: proc "contextless" (date: calendar.Date, e: calendar.Event) {
	line := e.line // the lists are made again
	if date != g_day {
		day_go(date)
	}
	for other, i in g_day_events[:g_list.count] {
		if other.line == line {
			g_list.picked = i
		}
	}
}
