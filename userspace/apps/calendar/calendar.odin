/*
A calendar: a month, a week, or what comes next, the events of a day beside it, and a text file for them.
[doc:services/41-calendar#41]

  calendar.odin    what is chosen, and the keys
  store.odin       the file. lib:system/calendar reads its lines
  view.odin        the window, the month, and the day
  week.odin        seven days with their hours
  agenda.odin      a list of what comes next
*/
package calendar

import "lib:ipc"
import "lib:strings"
import "lib:system/calendar"
import "lib:time"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

CELLS       :: 6 * 7 // enough for every month
CELL_EVENTS :: 5 // our choice: as many at most are named in the month
SECOND_US   :: u64(1_000_000)
SETTLE_US   :: 200_000 // our choice: the file has to be quiet for so long before it is read again

// A day in the month on show, or beside it.
Cell :: struct {
	date:   calendar.Date,
	is_day: bool, // not before year 1 or after 9999
	count:  int, // of its events
	events: [CELL_EVENTS]calendar.Event,
}

View :: enum {
	Month,
	Week,
	Agenda,
}

// What was typed is to take the place of this event.
Change :: struct {
	on:    bool,
	event: calendar.Event,
	day:   calendar.Date, // on which it was picked: another one by now moves it there
	line:  [calendar.LINE_BYTES_MOST]u8,
}

Mode :: enum {
	Look,
	Type, // a new event, or another text for one
	Ask, // if the picked one shall go
}

g_ui: ui.Context
g_mode: Mode
g_view: View
g_day: calendar.Date // the chosen one
g_only: calendar.Category // all others are hidden, unless it has no name
g_only_number: u8 // of it
g_change: Change
g_seen: u64 // of what happens to the file
g_cells: [CELLS]Cell // around it
g_day_events: [calendar.EVENTS_MOST]calendar.Event // of it
g_found: [calendar.EVENTS_MOST]calendar.Event // of any day, until the next look
g_list: ui.List // of these
g_typed: ui.Field
g_message: string // until the next key
g_message_good: bool
g_store: Store_Error // why there are no events
g_strange_text: ui.Phrase

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.g_closes = .Later
	app.open(start, "calendar")
	day_set(date_asked())
	if app.g_folder_count > 0 {
		g_seen = ipc.fs_watch(&app.g_folders[0].files)
	}
	events_reload()
	look_us: u64 // when to read the file again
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
			case .Day: // below the clock in the bar
				date := calendar.Date{int(event.x), int(event.y) / 100, int(event.y) % 100}
				if g_mode != .Ask && calendar.is_date(date) {
					day_set(date)
					stale = true
				}
			case .Focus: // it may have been changed in `edit`
				look_us = ipc.now_us()
			case .Paste:
				if g_mode == .Type {
					ui.field_paste(&g_typed, ipc.clip_pasted())
					stale = true
				}
			}
		}
		if app.g_closes == .Wished { // what is being typed is saved, or the window stays and says why not
			app.g_closes = .Later
			if g_mode == .Type && strings.trim(ui.field_text(&g_typed)) != "" {
				typing_save()
			} else {
				g_mode = .Look
			}
			if g_mode != .Type {
				ipc.exit()
			}
			stale = true
		}
		if app.g_folder_count > 0 && ipc.fs_changed(&app.g_folders[0].files, &g_seen) {
			look_us = ipc.now_us() + SETTLE_US
		}
		if look_us != 0 && ipc.now_us() >= look_us && g_mode != .Ask { // the question is about what is on show
			look_us = 0
			events_reload()
			stale = true
		}
		if stale || idle { // waking for nothing may mean another day or a new size
			window_draw()
		}
		seconds := time.DAY - local_now() % time.DAY
		if g_view == .Week { // the line for now moves
			seconds = min(seconds, 60 - local_now() % 60)
		}
		wake_us := ipc.now_us() + u64(seconds) * SECOND_US
		app.wait(min(wake_us, look_us) if look_us != 0 && g_mode != .Ask else wake_us)
	}
}

// The day in our arguments, as YYYY-MM-DD, or this one
date_asked :: proc "contextless" () -> calendar.Date {
	at := 0
	if arg, ok := ipc.arg_next(&at); ok {
		if date, is_date := calendar.date_parse(arg); is_date {
			return date
		}
	}
	return today()
}

// Seconds since 1970 by the clock of the user.
local_now :: proc "contextless" () -> i64 {
	return max(ipc.now_unix() + i64(ipc.window_preferences().utc_offset_min) * 60, 0)
}

today :: proc "contextless" () -> calendar.Date {
	d := time.date(local_now())
	return {int(d[0]), int(d[1]), int(d[2])}
}

// The agenda begins there then.
day_set :: proc "contextless" (date: calendar.Date) {
	g_agenda_from = date
	day_go(date)
}

day_go :: proc "contextless" (date: calendar.Date) {
	if date != g_day {
		if date.year != g_day.year || calendar.day_number(date) - i32(calendar.weekday_of(date)) != calendar.day_number(g_day) - i32(calendar.weekday_of(g_day)) {
			g_week_look = .Day // another week
		}
		g_day = date
		g_list = {}
	}
	days_refresh()
}

view_set :: proc "contextless" (view: View) {
	g_view = view
	g_week_look = .Event if g_list.count > 0 && g_list.picked > 0 else .Day
	day_set(g_day)
}

// Finds the events again of all days in sight.
days_refresh :: proc "contextless" () {
	only_find()
	month := calendar.Date{g_day.year, g_day.month, 1}
	before := calendar.weekday_of(month)
	for &cell, i in g_cells {
		cell = {}
		if cell.date, cell.is_day = calendar.day_move(month, i - before); cell.is_day {
			cell.count = calendar.day_find(events_now(), cell.date, g_found[:], g_only_number)
			copy(cell.events[:], g_found[:cell.count])
		}
	}
	#partial switch g_view {
	case .Week:   week_make()
	case .Agenda: agenda_make()
	}
	g_list.count = calendar.day_find(events_now(), g_day, g_day_events[:], g_only_number)
	g_list.picked = clamp(g_list.picked, 0, max(g_list.count - 1, 0))
}

// The categories have other numbers after the file was read, or the one on show is gone.
only_find :: proc "contextless" () {
	g_only_number = 0
	for &c, i in g_categories.items[:g_categories.count] {
		if g_only.count > 0 && c.count == g_only.count && c.bytes == g_only.bytes {
			g_only_number = u8(i + 1)
		}
	}
	if g_only_number == 0 {
		g_only = {}
	}
}

only_set :: proc "contextless" (number: u8) {
	g_only = g_categories.items[number - 1] if number > 0 else {}
	days_refresh()
}

// The next category alone, and after the last one all events again.
only_next :: proc "contextless" () {
	if g_categories.count == 0 {
		g_message, g_message_good = "A word like #work in a title is its category", true
		return
	}
	only_set(u8((int(g_only_number) + 1) % (g_categories.count + 1)))
}

events_reload :: proc "contextless" () {
	g_store = store_load()
	days_refresh()
	if g_strange > 0 && g_message == "" {
		g_strange_text = {}
		ui.phrase_add(&g_strange_text, calendar.FILE + ": line ")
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
		case keys.ENTER:  typing_save()
		case keys.ESCAPE: g_mode = .Look
		case keys.TAB:    repeat_next()
		case:             ui.field_key(&g_typed, key)
		}
	}
}

look_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case 'm':                 view_set(.Month)
	case 'w':                 view_set(.Week)
	case 'a':                 view_set(.Agenda)
	case 'h', keys.LEFT:      by_days(-1)
	case 'l', keys.RIGHT:     by_days(1)
	case 'k', keys.UP:        by_weeks(-1)
	case 'j', keys.DOWN:      by_weeks(1)
	case 'K', keys.UP | keys.SHIFT:   week_scroll(-1)
	case 'J', keys.DOWN | keys.SHIFT: week_scroll(1)
	case '[', keys.PAGE_UP:   by_months(-1)
	case ']', keys.PAGE_DOWN: by_months(1)
	case '{':                 by_months(-12)
	case '}':                 by_months(12)
	case 'g', keys.HOME:      day_set({g_day.year, g_day.month, 1})
	case 'G', keys.END:       day_set({g_day.year, g_day.month, calendar.days_in(g_day)})
	case 't':                 day_set(today())
	case keys.TAB:              pick_move(-1 if app.shift_held() else 1)
	case 'c':                 only_next()
	case 'n', keys.ENTER:     typing_begin()
	case 'e':                 change_begin()
	case 'd', keys.DELETE:    remove_ask()
	case 'q', keys.ESCAPE:    ipc.exit()
	}
}

by_days :: proc "contextless" (by: int) {
	if date, ok := calendar.day_move(g_day, by); ok {
		day_set(date)
	}
}

// In the agenda up and down go through its events.
by_weeks :: proc "contextless" (by: int) {
	if g_view == .Agenda {
		agenda_move(by)
	} else {
		by_days(7 * by)
	}
}

by_months :: proc "contextless" (by: int) {
	if date, ok := calendar.month_move(g_day, by); ok {
		day_set(date)
	}
}

// Around at both ends.
pick_move :: proc "contextless" (by: int) {
	if g_view == .Agenda {
		agenda_move(by)
	} else if g_list.count > 0 {
		g_list.picked = (g_list.picked + by + g_list.count) % g_list.count
		g_week_look = .Event
	}
}

typing_begin :: proc "contextless" (text := "") {
	ui.field_set(&g_typed, text)
	g_mode, g_change.on = .Type, false
}

// The picked event as it would be typed, with every word as it is in the file.
change_begin :: proc "contextless" () {
	if g_list.count == 0 {
		return
	}
	e := g_day_events[g_list.picked]
	line := calendar.line_text(text_now(), e)
	date := line[:len(line) - len(calendar.line_rest(line))]
	field: ui.Field
	ok := true
	if e.unit == .Always {
		ok = ui.field_put(&field, "* ")
	} else if e.unit != .None {
		ok = ui.field_put(&field, date[len("YYYY-MM-DD"):]) && ui.field_put(&field, " ")
	}
	if !ok || !ui.field_put(&field, strings.trim(calendar.line_rest(line))) {
		g_message, g_message_good = "Too long to change here: use edit", false
		return
	}
	g_typed, g_mode = field, .Type
	g_change.on, g_change.event, g_change.day = true, e, g_day
	copy(g_change.line[:], line)
}

// Goes through once, every day, week, month and year, whatever else is typed.
repeat_next :: proc "contextless" () {
	NEXT :: [?]string{"/day", "/week", "/month", "/year"}
	text := ui.field_text(&g_typed)
	for text != "" && text[0] == ' ' {
		text = text[1:]
	}
	next := 0
	if text != "" && text[0] == '*' {
		text, next = text[1:], len(NEXT)
	} else if rest := calendar.line_rest(text); calendar.is_repeat(text[:len(text) - len(rest)]) {
		what, _ := calendar.input_parse(text)
		text, next = rest, int(what.repeat.unit)
	}
	for text != "" && text[0] == ' ' {
		text = text[1:]
	}
	field: ui.Field
	for name, i in NEXT {
		if i == next {
			field.count = copy(field.bytes[:], name)
			field.count += copy(field.bytes[field.count:], " ")
		}
	}
	if field.count + len(text) <= len(field.bytes) {
		field.count += copy(field.bytes[field.count:], text)
		g_typed = field
	}
}

typing_save :: proc "contextless" () {
	what, error := calendar.input_parse(ui.field_text(&g_typed))
	date := g_day
	if g_change.on && date == g_change.day && what.repeat.unit != .None && g_change.event.unit != .None {
		e := g_change.event // it stays where it began, and is not to begin on the day where it was picked
		date = {int(e.year), int(e.month), int(e.day)}
		if e.unit == .Always && what.repeat.unit != .Always {
			date.year = g_day.year
			date.day = min(date.day, calendar.days_in(date))
		}
	}
	if last := what.repeat.last; error == .None && last.year > 0 && calendar.day_number(last) < calendar.day_number(date) {
		error = .Last
	}
	if error != .None {
		g_message, g_message_good = error_text(error), false
		return
	}
	buffer: [calendar.LINE_BYTES_MOST]u8
	line := calendar.line_write(&buffer, date, what)
	failed: Store_Error
	if g_change.on {
		failed = store_change(string(g_change.line[:g_change.event.line_count]), int(g_change.event.line), line)
	} else {
		failed = store_add(line)
	}
	if failed != .None { // what was typed stays
		store_failed(failed)
		return
	}
	file_quiet()
	g_store, g_mode = .None, .Look
	g_message, g_message_good = "Changed" if g_change.on else "Added", true
	if category := calendar.category_of(&g_categories, calendar.category_find(what.title)); g_only.count > 0 && calendar.category_name(&g_categories, category) != string(g_only.bytes[:g_only.count]) {
		g_only = {} // else it could not be seen
	}
	days_refresh()
	placed_pick()
}

// What is new in the file is from us.
file_quiet :: proc "contextless" () {
	ipc.fs_changed(&app.g_folders[0].files, &g_seen)
}

placed_pick :: proc "contextless" () {
	for e, i in g_day_events[:g_list.count] {
		if int(e.line) == g_placed {
			g_list.picked = i
			g_week_look = .Event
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
		buffer: [calendar.LINE_BYTES_MOST]u8 // the text is read again meanwhile
		line := string(buffer[:copy(buffer[:], calendar.line_text(text_now(), e))])
		if failed := store_remove(line, int(e.line)); failed != .None {
			store_failed(failed)
		} else {
			file_quiet()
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

error_text :: proc "contextless" (error: calendar.Error) -> string {
	switch error {
	case .None, .Date:
	case .Time:       return "Not a time: write it as 14:30"
	case .Minutes:    return "An event takes 1440 minutes at most"
	case .Title:      return "The title is missing"
	case .Characters: return "A title cannot have such characters"
	case .Repeat:     return "How often? /day, /2week, /month/2027-12-31"
	case .Last:       return "The last day is before the first one"
	}
	return ""
}
