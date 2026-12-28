package calendar

import "lib:draw"
import "lib:system/calendar"
import "lib:time"
import "lib:ui"
import "lib:ui/theme"

// What comes next, from a day on, as one list.

AGENDA_MOST :: 512 // our choice: events in the list. It goes on when its end is reached
AGENDA_DAYS :: 366 // our choice: so far it looks ahead, and back

Entry :: struct {
	date:  calendar.Date,
	event: calendar.Event,
}

g_agenda: [AGENDA_MOST]Entry
g_agenda_list: ui.List
g_agenda_from: calendar.Date
g_agenda_events: [calendar.EVENTS_MOST]calendar.Event // that can be in that time

// Leaves out all that end before some days or begin after them, for fewer to look at each day.
@(private = "file")
events_between :: proc "contextless" (from, until: i32) -> []calendar.Event {
	count := 0
	for e in events_now() {
		if e.last >= from && e.first <= until {
			g_agenda_events[count] = e
			count += 1
		}
	}
	return g_agenda_events[:count]
}

agenda_make :: proc "contextless" () {
	number := calendar.day_number(g_agenda_from)
	near := events_between(number, number + AGENDA_DAYS)
	date, ok := g_agenda_from, len(near) > 0
	count := 0
	for _ in 0 ..= AGENDA_DAYS {
		if !ok || count == len(g_agenda) {
			break
		}
		found := calendar.day_find(near, date, g_found[:], g_only_number)
		for e in g_found[:min(found, len(g_agenda) - count)] {
			g_agenda[count] = {date, e}
			count += 1
		}
		date, ok = calendar.day_move(date, 1)
	}
	g_agenda_list.count = count
}

// Where the chosen day is in the list, or would be.
@(private = "file")
agenda_at :: proc "contextless" () -> (at: int, picked: bool) {
	number := calendar.day_number(g_day)
	entries := g_agenda[:g_agenda_list.count]
	for e, i in entries {
		if is_picked(e.date, e.event) {
			return i, true
		}
	}
	for e, i in entries {
		if calendar.day_number(e.date) >= number {
			return i, false
		}
	}
	return len(entries), false
}

agenda_move :: proc "contextless" (by: int) {
	at, picked := agenda_at()
	at += by if picked || by < 0 else 0
	if at >= g_agenda_list.count { // it goes on from here
		g_agenda_from = g_day
		agenda_make()
		at, picked = agenda_at()
		at += 1 if picked else 0
	} else if at < 0 {
		number := calendar.day_number(g_agenda_from)
		near := events_between(number - AGENDA_DAYS, number - 1)
		date := g_agenda_from
		for _ in 0 ..< AGENDA_DAYS {
			ok: bool
			if date, ok = calendar.day_move(date, -1); !ok {
				return
			}
			if count := calendar.day_find(near, date, g_found[:], g_only_number); count > 0 {
				g_agenda_from = date
				agenda_make()
				at = count - 1
				break
			}
		}
	}
	if at >= 0 && at < g_agenda_list.count {
		event_pick(g_agenda[at].date, g_agenda[at].event)
	}
}

agenda_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect, now: calendar.Date) -> (changed: bool) {
	area := area
	if g_agenda_list.count == 0 {
		text_wrapped(c, &area, "Nothing in the year from here on", theme.MUTED_HI, 2)
		return
	}
	at, picked := agenda_at()
	at = min(at, g_agenda_list.count - 1)
	g_agenda_list.picked = at
	rows, click := ui.list(c, area, &g_agenda_list)
	if click != .None || g_agenda_list.picked != at {
		e := g_agenda[g_agenda_list.picked]
		event_pick(e.date, e.event)
		return true
	}
	g_agenda_list.plain = !picked // for the rows only: the chosen day has no event
	defer g_agenda_list.plain = false
	wide := area.w >= ui.columns(c, 44)
	number := calendar.day_number(now)
	last: calendar.Date
	for place, i in ui.list_row(&rows) {
		row, e := place, g_agenda[i]
		if e.date != last {
			last = e.date
			if i > 0 && g_agenda[i - 1].date != e.date && place.y > area.y {
				draw.hline(c.surface, place.x, place.y, place.w, theme.BORDER_LO)
			}
			day: ui.Phrase
			if wide {
				ui.phrase_add(&day, time.WEEKDAYS[calendar.weekday_of(e.date)][:time.SHORT], " ")
			}
			ui.phrase_number(&day, u64(e.date.day), 2)
			ui.phrase_add(&day, " ", time.MONTHS[e.date.month - 1][:time.SHORT])
			ui.label(c, row, ui.phrase_text(&day), theme.ACCENT if e.date == now else theme.FG_HI)
		}
		draw.split_left(&row, ui.columns(c, 11 if wide else 7))
		draw.fill(c.surface, {row.x, row.y + 4, 3, row.h - 8}, event_color(e.event))
		draw.split_left(&row, theme.GAP_OUT)
		if wide {
			when_: ui.Phrase
			far_add(&when_, int(calendar.day_number(e.date) - number))
			text := ui.phrase_text(&when_)
			ui.label(c, draw.split_right(&row, ui.columns(c, len(text) + 1)), text, theme.MUTED, .Right)
		}
		begin: ui.Phrase
		time_add(&begin, int(e.event.begin))
		ui.label(c, draw.split_left(&row, time_width(c)), ui.phrase_text(&begin) if e.event.begin != calendar.ALL_DAY else "all day", theme.MUTED_HI)
		draw.split_left(&row, theme.GAP_IN)
		ui.label(c, row, calendar.title_short(calendar.title_text(text_now(), e.event)), theme.FG)
	}
	return
}

@(private = "file")
far_add :: proc "contextless" (p: ^ui.Phrase, days: int) {
	switch days {
	case -1: ui.phrase_add(p, "yesterday")
	case 0:  ui.phrase_add(p, "today")
	case 1:  ui.phrase_add(p, "tomorrow")
	case:
		ui.phrase_add(p, "in " if days > 0 else "")
		ui.phrase_number(p, u64(abs(days)))
		ui.phrase_add(p, " days" if days > 0 else " days ago")
	}
}
