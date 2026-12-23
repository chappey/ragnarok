/*
A calendar: a month, the events of a day beside it, and a text file for them. Services 41

  calendar.odin  what is chosen, and the keys
  events.odin    the lines of the file, and which days they mean
  store.odin     the file
  view.odin      the window
*/
package calendar

import "lib:app"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:time"
import "lib:ui"

CELLS       :: 6 * 7 // enough for every month
CELL_EVENTS :: 5 // our choice: as many at most are named in the month
SECOND_US   :: u64(1_000_000)

// A day in the month on show, or beside it.
Cell :: struct {
	date:   Date,
	is_day: bool, // not before year 1 or after 9999
	count:  int, // of its events
	events: [CELL_EVENTS]Event,
}

Mode :: enum {
	Look,
	Type, // a new event
	Ask, // if the picked one shall go
}

g_ui: ui.Context
g_mode: Mode
g_day: Date // the chosen one
g_cells: [CELLS]Cell // around it
g_day_events: [EVENTS_MOST]Event // of it
g_list: ui.List // of these
g_typed: ui.Field
g_message: string // until the next key
g_message_good: bool
g_store: Store_Error // why there are no events
g_strange_text: ui.Phrase

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "calendar")
	g_day = today()
	events_reload()
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			stale |= ui.event(&g_ui, event)
			if key != 0 {
				g_message = ""
				key_take(key)
				stale = true
			}
			#partial switch event.kind {
			case .Button: window_draw()
			case .Focus: // it may have been changed in `edit`
				events_reload()
				stale = true
			case .Paste:
				if g_mode == .Type {
					paste_take(ipc.clip_pasted())
					stale = true
				}
			}
		}
		if stale || idle { // waking for nothing may mean another day or a new size
			window_draw()
		}
		app.wait(ipc.now_us() + u64(time.DAY - local_now() % time.DAY) * SECOND_US)
	}
}

// Seconds since 1970 by the clock of the user.
local_now :: proc "contextless" () -> i64 {
	return max(ipc.now_unix() + i64(ipc.window_preferences().utc_offset_min) * 60, 0)
}

today :: proc "contextless" () -> Date {
	d := time.date(local_now())
	return {int(d[0]), int(d[1]), int(d[2])}
}

day_set :: proc "contextless" (date: Date) {
	if date != g_day {
		g_day = date
		g_list = {}
		days_refresh()
	}
}

// Finds the events again of all days in sight.
days_refresh :: proc "contextless" () {
	month := Date{g_day.year, g_day.month, 1}
	before := weekday_of(month)
	for &cell, i in g_cells {
		cell = {}
		if cell.date, cell.is_day = day_move(month, i - before); cell.is_day {
			cell.count = day_find(events_now(), cell.date, g_day_events[:])
			copy(cell.events[:], g_day_events[:cell.count])
		}
	}
	g_list.count = day_find(events_now(), g_day, g_day_events[:])
	g_list.picked = clamp(g_list.picked, 0, max(g_list.count - 1, 0))
}

events_reload :: proc "contextless" () {
	g_store = store_load()
	days_refresh()
	if g_strange > 0 && g_message == "" {
		g_strange_text = {}
		ui.phrase_add(&g_strange_text, FILE + ": line ")
		ui.phrase_number(&g_strange_text, u64(g_strange_first))
		if g_strange > 1 {
			ui.phrase_add(&g_strange_text, " and ")
			ui.phrase_number(&g_strange_text, u64(g_strange - 1))
			ui.phrase_add(&g_strange_text, " more")
		}
		ui.phrase_add(&g_strange_text, " not understood" if g_strange > 1 else " is not understood")
		g_message, g_message_good = ui.phrase_text(&g_strange_text), false
	}
}

key_take :: proc "contextless" (key: keys.Key) {
	switch g_mode {
	case .Ask:  answer_take(ui.dialog_key(key))
	case .Look: look_key(key)
	case .Type:
		switch key {
		case keys.ENTER:  event_add()
		case keys.ESCAPE: g_mode = .Look
		case:             ui.field_key(&g_typed, key)
		}
	}
}

look_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case 'h', keys.LEFT:      by_days(-1)
	case 'l', keys.RIGHT:     by_days(1)
	case 'k', keys.UP:        by_days(-7)
	case 'j', keys.DOWN:      by_days(7)
	case '[', keys.PAGE_UP:   by_months(-1)
	case ']', keys.PAGE_DOWN: by_months(1)
	case '{':                 by_months(-12)
	case '}':                 by_months(12)
	case 'g', keys.HOME:      day_set({g_day.year, g_day.month, 1})
	case 'G', keys.END:       day_set({g_day.year, g_day.month, days_in(g_day)})
	case 't':                 day_set(today())
	case keys.TAB:            pick_move(1)
	case keys.TAB | keys.SHIFT: pick_move(-1)
	case 'a', keys.ENTER:     typing_begin()
	case 'd', keys.DELETE:    remove_ask()
	case 'q', keys.ESCAPE:    ipc.exit()
	}
}

by_days :: proc "contextless" (by: int) {
	if date, ok := day_move(g_day, by); ok {
		day_set(date)
	}
}

by_months :: proc "contextless" (by: int) {
	if date, ok := month_move(g_day, by); ok {
		day_set(date)
	}
}

// Around at both ends.
pick_move :: proc "contextless" (by: int) {
	if g_list.count > 0 {
		g_list.picked = (g_list.picked + by + g_list.count) % g_list.count
	}
}

typing_begin :: proc "contextless" () {
	g_typed = {}
	g_mode = .Type
}

// What does not fit is left out, but only whole characters.
paste_take :: proc "contextless" (text: []u8) {
	f := &g_typed
	for c in string(text) {
		if c < ' ' || c == 0x7F || c == 0xFFFD {
			continue
		}
		bytes, count := fmt.utf8_put(c)
		if f.count + count > len(f.bytes) {
			return
		}
		f.count += copy(f.bytes[f.count:], bytes[:count])
	}
}

event_add :: proc "contextless" () {
	what, yearly, error := input_parse(ui.field_text(&g_typed))
	if error != .None {
		g_message, g_message_good = error_text(error), false
		return
	}
	buffer: [LINE_BYTES_MOST]u8
	if failed := store_add(line_write(&buffer, g_day, yearly, what)); failed != .None { // what was typed stays
		store_failed(failed)
		return
	}
	g_store, g_mode = .None, .Look
	g_message, g_message_good = "Added", true
	days_refresh()
	for e, i in g_day_events[:g_list.count] {
		if int(e.line) == int(g_events[g_event_count - 1].line) {
			g_list.picked = i
		}
	}
}

remove_ask :: proc "contextless" () {
	if g_list.count > 0 {
		g_mode = .Ask
	}
}

answer_take :: proc "contextless" (answer: ui.Answer) {
	switch answer {
	case .None: return
	case .No:
	case .Yes:
		e := g_day_events[g_list.picked]
		buffer: [LINE_BYTES_MOST]u8 // the text is read again meanwhile
		line := string(buffer[:copy(buffer[:], line_text(text_now(), e))])
		if failed := store_remove(line, int(e.line)); failed != .None {
			store_failed(failed)
		} else {
			g_message, g_message_good = "Deleted", true
			days_refresh()
		}
	}
	g_mode = .Look
}

// The events are read again before each change, so there may be others now, or none.
store_failed :: proc "contextless" (error: Store_Error) {
	g_message, g_message_good = store_error_text(error), false
	if error != .Gone && error != .Full {
		g_store = error if g_event_count == 0 else .None
	}
	days_refresh()
}

error_text :: proc "contextless" (error: Error) -> string {
	switch error {
	case .None, .Date:
	case .Time:       return "Not a time: write it as 14:30"
	case .Minutes:    return "An event takes 1440 minutes at most"
	case .Title:      return "The title is missing"
	case .Characters: return "A title cannot have such characters"
	}
	return ""
}