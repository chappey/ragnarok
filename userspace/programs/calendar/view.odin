package calendar

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:theme"
import "lib:time"
import "lib:ui"

WIDE_COLUMNS   :: 64 // our choice, as are all of these: from here on the day is beside the month, else below it
WEEK_WIDE_COLUMNS :: 100
SIDE_COLUMNS   :: [2]int{30, 44}
SIDE_LINES     :: 4 // of the day, or it is left out
BUTTONS_FROM   :: 6 // lines that the day needs to have its buttons too
DETAIL_LINES   :: 5 // of the picked event
DETAIL_FROM    :: 12 // lines that the day needs for that
NAMED_COLUMNS  :: 8 // of a day in the month, to name its events instead of only marking them
DOT            :: 6 // pixels
DOTS_MOST      :: 3

@(rodata)
month_names := [12]string{"January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"}
@(rodata)
weekday_names := [7]string{"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"}
@(rodata)
look_hints := [View][]string {
	.Month = {"w week", "a agenda", "n new", "e change", "d delete", "t today", "c category", "[ ] month", "Tab next event", "{ } year", "q quit"},
	.Week = {"m month", "a agenda", "n new", "e change", "d delete", "t today", "c category", "J K hours", "Tab next event", "q quit"},
	.Agenda = {"m month", "w week", "j k next", "n new", "e change", "d delete", "t today", "c category", "q quit"},
}
@(rodata)
type_hints := [?]string{"Enter save", "Tab repeat", "Esc cancel", "h:mm minutes title #category"}
@(rodata)
view_texts := [View]string{.Month = "Month", .Week = "Week", .Agenda = "Agenda"}
@(rodata)
examples := [?][2]string{{"14:30 45 Dentist", "45 min"}, {"14:30 Dentist", ""}, {"Rent #home", "category"}, {"* Birthday of Ann", "yearly"}, {"/week 9:15 15 Call", "Tab"}, {"/2week/2027-06-30 Bins", "until"}}

// A click on something in the picture changes what it should show.
window_draw :: proc "contextless" () {
	for view_draw() {
	}
}

// True if something was clicked.
view_draw :: proc "contextless" () -> (changed: bool) {
	c := &g_ui
	if !app.frame_begin(c) {
		return
	}
	defer app.frame_end(c)
	if g_mode == .Ask {
		ui.dialog_begin(c)
	}
	area := draw.inset(c.surface.clip, theme.PADDING)
	bar := ui.status_bar(c, &area)
	line := ui.line_height(c)

	side: draw.Rect
	if area.w >= ui.columns(c, WEEK_WIDE_COLUMNS if g_view == .Week else WIDE_COLUMNS) {
		least, most := SIDE_COLUMNS[0], SIDE_COLUMNS[1]
		side = draw.split_right(&area, clamp(area.w / 3, ui.columns(c, least), ui.columns(c, most)))
		draw.split_right(&area, theme.GAP_OUT)
	} else if rest := area.h - 8 * line - 2 * theme.GAP_OUT; rest >= SIDE_LINES * line { // two lines and six weeks
		side = draw.split_bottom(&area, clamp(area.h * 2 / 5, SIDE_LINES * line, rest))
		draw.split_bottom(&area, theme.GAP_OUT)
	}
	has_side := !draw.is_empty(side)

	now := today()
	changed |= head_draw(c, draw.split_top(&area, line + theme.GAP_IN), now)
	draw.split_top(&area, theme.GAP_IN)
	switch g_view {
	case .Month:  changed |= month_draw(c, area, now)
	case .Week:   changed |= week_draw(c, area, now)
	case .Agenda: changed |= agenda_draw(c, area, now)
	}
	if has_side {
		changed |= day_draw(c, ui.panel(c, side), now)
	}
	bar_draw(c, bar, has_side)

	if g_mode == .Ask {
		e := g_day_events[g_list.picked]
		question := "Delete this event?" if e.unit == .None else "Delete this event on all of its days?"
		answer := ui.dialog(c, question, title_text(text_now(), e), "Delete (y)")
		answer_take(answer)
		changed |= answer != .None
	}
	return
}

bar_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, has_side: bool) {
	r := r
	typing := g_mode == .Type
	hints := type_hints[:] if typing else look_hints[g_view]
	switch {
	case g_message != "" && !(typing && has_side): // else it is below what was typed
		ui.label(c, r, g_message, theme.OK if g_message_good else theme.ERR)
		return
	case typing && !has_side:
		ui.text_input(c, r, "Change: " if g_change.on else "New: ", &g_typed)
		return
	case g_store != .None && !has_side:
		ui.label(c, r, store_error_text(g_store), theme.ERR)
		return
	}
	for hint in hints {
		if ui.columns(c, len(hint)) > r.w {
			break
		}
		ui.label_next(c, &r, hint, theme.MUTED_HI)
		draw.split_left(&r, ui.columns(c, 2))
	}
}

// Back or on by as much as is in sight.
page_turn :: proc "contextless" (by: int) {
	if g_view == .Week {
		by_days(7 * by)
	} else {
		by_months(by)
	}
}

// The name of the month, and buttons to others and to the views.
head_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, now: Date) -> (changed: bool) {
	r := r
	if button_draw(c, draw.split_left(&r, ui.columns(c, 3)), "<") {
		page_turn(-1)
		changed = true
	}
	draw.split_left(&r, theme.GAP_IN)
	if button_draw(c, draw.split_left(&r, ui.columns(c, 3)), ">") {
		page_turn(1)
		changed = true
	}
	draw.split_left(&r, theme.GAP_OUT)
	text := "Today (t)" if r.w >= ui.columns(c, len("September 2026") + 12) else "t"
	if r.w >= ui.columns(c, len("September 2026") + 39) {
		for i in 0 ..< len(View) {
			other := View(len(View) - 1 - i) // from the right
			if ui.button(c, draw.split_right(&r, ui.columns(c, len(view_texts[other]) + 2)), view_texts[other], other == g_view) && other != g_view {
				view_set(other)
				changed = true
			}
		}
		draw.split_right(&r, theme.GAP_OUT)
	}
	if button_draw(c, draw.split_right(&r, ui.columns(c, len(text) + 2)), text, theme.MUTED if g_day == now else theme.FG) {
		day_set(now)
		changed = true
	}
	name: ui.Phrase
	ui.phrase_add(&name, month_names[g_day.month - 1], " ")
	ui.phrase_number(&name, u64(g_day.year))
	ui.label_next(c, &r, ui.phrase_text(&name), theme.FG_HI)
	if g_only_number > 0 { // a click shows all again
		only: ui.Phrase
		ui.phrase_add(&only, "#", category_name(g_only_number))
		draw.split_left(&r, theme.GAP_OUT)
		place := draw.split_left(&r, ui.columns(c, len(ui.phrase_text(&only)) + 2))
		if button_draw(c, place, ui.phrase_text(&only), category_color(g_only_number)) {
			only_set(0)
			changed = true
		}
	}
	return
}

button_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, text: string, color := theme.FG) -> bool {
	draw.rounded_rect(c.surface, r, theme.RADIUS, theme.SURFACE)
	return ui.button(c, r, text, color = color)
}

month_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect, now: Date) -> (changed: bool) {
	area := area
	names := ui.line_take(c, &area)
	short := 3 if area.w / 7 >= ui.columns(c, 4) else 1
	for name, i in weekday_names {
		x := area.w * i / 7
		ui.label(c, {names.x + x, names.y, area.w * (i + 1) / 7 - x, names.h}, name[:short], theme.MUTED_HI, .Center)
	}
	if c.wheel != 0 && draw.contains(area, c.pointer) {
		by_months(-c.wheel)
		return true
	}
	GAP :: 2
	weeks := (weekday_of({g_day.year, g_day.month, 1}) + days_in(g_day) + 6) / 7
	// All of its weeks, or in a low window those around the day.
	rows := clamp(area.h / (c.text.height + 2 * theme.GAP_IN + GAP), 1, weeks)
	chosen := 0
	for cell, i in g_cells[:weeks * 7] {
		chosen = i / 7 if cell.date == g_day else chosen
	}
	first := clamp(chosen - rows / 2, 0, weeks - rows)
	for &cell, i in g_cells[first * 7:][:rows * 7] {
		x, y := area.w * (i % 7) / 7, area.h * (i / 7) / rows
		r := draw.Rect{area.x + x, area.y + y, area.w * (i % 7 + 1) / 7 - x - GAP, area.h * (i / 7 + 1) / rows - y - GAP}
		if cell.is_day && cell_draw(c, r, &cell, now) {
			day_set(cell.date)
			return true // the other cells are of another month now
		}
	}
	return
}

cell_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, cell: ^Cell, now: Date) -> bool {
	inside, chosen := cell.date.month == g_day.month, cell.date == g_day
	if inside {
		draw.rounded_rect(c.surface, r, theme.GAP_IN, theme.SURFACE)
	}
	clicked := ui.button(c, r, "")
	if chosen {
		draw.rounded_rect(c.surface, r, theme.GAP_IN, theme.ACCENT)
		draw.rounded_rect(c.surface, draw.inset(r, theme.BORDER_SIZE), theme.GAP_IN - 1, theme.SELECTED)
	}
	area := draw.inset(r, theme.GAP_IN)
	head := draw.split_top(&area, min(c.text.height, area.h))
	number := draw.split_left(&head, ui.columns(c, 2) + theme.GAP_OUT)
	color := theme.FG_HI if inside else theme.MUTED
	if cell.date == now {
		draw.rounded_rect(c.surface, number, theme.GAP_IN, theme.ACCENT)
		color = theme.ON_ACCENT
	}
	ui.number(c, number, u64(cell.date.day), color, .Center)

	lines := area.h / c.text.height
	if lines < 1 || area.w < ui.columns(c, NAMED_COLUMNS) {
		place := head // beside the number, or below it if there is room
		draw.split_left(&place, 2)
		if area.h >= 2 * DOT {
			place = {area.x + theme.GAP_IN, area.y, area.w - theme.GAP_IN, 2 * DOT}
		}
		for e in cell.events[:min(cell.count, DOTS_MOST, (place.w + 2) / (DOT + 2))] {
			dot := draw.split_left(&place, DOT + 2)
			draw.rounded_rect(c.surface, {dot.x, dot.y + (dot.h - DOT) / 2, DOT, DOT}, DOT / 2, event_color(e))
		}
		return clicked
	}
	named := min(cell.count, lines, CELL_EVENTS)
	if named < cell.count { // the last line says how many more
		named -= 1
	}
	for e in cell.events[:named] {
		row := draw.split_top(&area, c.text.height)
		draw.fill(c.surface, {row.x, row.y + 2, 3, row.h - 4}, event_color(e))
		draw.split_left(&row, theme.GAP_OUT)
		ui.label(c, row, title_short(title_text(text_now(), e)), theme.FG if inside else theme.MUTED)
	}
	if named < cell.count {
		more: ui.Phrase
		ui.phrase_add(&more, "+")
		ui.phrase_number(&more, u64(cell.count - named))
		draw.split_left(&area, theme.GAP_OUT)
		ui.label(c, draw.split_top(&area, c.text.height), ui.phrase_text(&more), theme.MUTED_HI)
	}
	return clicked
}

event_color :: proc "contextless" (e: Event) -> u32 {
	if e.category > 0 {
		return category_color(e.category)
	}
	return theme.CODE_CONSTANT if e.year == 0 else theme.ACCENT
}

category_color :: proc "contextless" (number: u8) -> u32 {
	switch g_categories[number - 1].color {
	case 0: return theme.OK
	case 1: return theme.WARN
	case 2: return theme.ERR
	case 3: return theme.CODE_NUMBER
	case 4: return theme.CODE_KEYWORD
	}
	return theme.CODE_DIRECTIVE
}

// The chosen day: its events and all about the picked one, or a line to type a new one.
day_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect, now: Date) -> (changed: bool) {
	area := area
	line := ui.line_height(c)
	title: ui.Phrase
	ui.phrase_add(&title, weekday_names[weekday_of(g_day)], " ")
	ui.phrase_number(&title, u64(g_day.day))
	ui.phrase_add(&title, " ", month_names[g_day.month - 1])
	head := ui.line_take(c, &area)
	ui.label_next(c, &head, ui.phrase_text(&title), theme.FG_HI)
	if g_day == now {
		ui.label(c, head, " today", theme.ACCENT)
	}

	buttons: draw.Rect
	if area.h >= (BUTTONS_FROM - 1) * line {
		buttons = draw.split_bottom(&area, line)
		draw.split_bottom(&area, theme.GAP_IN)
	}
	left := draw.split_left(&buttons, (buttons.w - theme.GAP_OUT) / 2)
	draw.split_left(&buttons, theme.GAP_OUT)
	if g_mode == .Type {
		if button_draw(c, left, "Save (Enter)") {
			typing_save()
			changed = true
		} else if button_draw(c, buttons, "Cancel (Esc)") {
			g_mode, g_message = .Look, ""
			changed = true
		}
		typing_draw(c, &area)
		return
	}
	if button_draw(c, left, "New (n)") {
		g_message = ""
		typing_begin()
		changed = true
	}
	if button_draw(c, buttons, "Delete (d)", theme.FG if g_list.count > 0 else theme.MUTED) && g_list.count > 0 {
		g_message = ""
		remove_ask()
		changed = true
	}

	if g_list.count == 0 {
		failed := g_store != .None
		text_wrapped(c, &area, store_error_text(g_store) if failed else "Nothing on this day", theme.ERR if failed else theme.MUTED_HI, 3)
		return
	}
	detail: draw.Rect
	if area.h >= DETAIL_FROM * line {
		detail = draw.split_bottom(&area, DETAIL_LINES * line)
		draw.hline(c.surface, detail.x, detail.y, detail.w, theme.BORDER)
		draw.split_top(&detail, theme.GAP_IN)
		draw.split_bottom(&area, theme.GAP_IN)
	}
	rows, _ := ui.list(c, area, &g_list)
	for place, i in ui.list_row(&rows) {
		row, e := place, g_day_events[i]
		at: ui.Phrase
		time_add(&at, int(e.begin))
		draw.fill(c.surface, {row.x - theme.GAP_IN, row.y + 4, 3, row.h - 8}, event_color(e))
		draw.split_left(&row, theme.GAP_IN)
		ui.label(c, draw.split_left(&row, time_width(c)), ui.phrase_text(&at) if e.begin != ALL_DAY else "all day", theme.MUTED_HI)
		draw.split_left(&row, theme.GAP_IN)
		ui.label(c, row, title_text(text_now(), e), theme.FG_HI if i == g_list.picked else theme.FG)
	}
	e := g_day_events[g_list.picked]
	repeat := Repeat{unit = e.unit, every = int(e.every)}
	if e.last != max(i32) {
		d := time.date(i64(e.last) * time.DAY)
		repeat.last = {int(d[0]), int(d[1]), int(d[2])}
	}
	what_draw(c, &detail, {repeat, int(e.begin), int(e.minutes), title_text(text_now(), e)}, int(e.day))
	return
}

typing_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	field := draw.split_top(area, ui.line_height(c) + theme.GAP_IN)
	draw.rounded_rect(c.surface, field, theme.GAP_IN, theme.ACCENT)
	draw.rounded_rect(c.surface, draw.inset(field, 1), theme.GAP_IN - 1, theme.SURFACE)
	ui.text_input(c, {field.x + theme.GAP_OUT, field.y, max(field.w - 2 * theme.GAP_OUT, 0), field.h}, "", &g_typed)
	draw.split_top(area, theme.GAP_IN)
	if g_message != "" {
		text_wrapped(c, area, g_message, theme.ERR, 3)
		return
	}
	if what, error := input_parse(ui.field_text(&g_typed)); error == .None {
		what_draw(c, area, what, g_day.day) // what it would be
		return
	}
	for example in examples {
		row := ui.line_take(c, area)
		if row.h < ui.line_height(c) {
			break
		}
		if ui.columns(c, len(example[0]) + len(example[1]) + 1) <= row.w {
			ui.label(c, row, example[1], theme.MUTED, .Right)
		}
		ui.label(c, row, example[0], theme.MUTED_HI)
	}
}

// When, how long and how often, and the whole title.
what_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, what: What, day: int) {
	at: ui.Phrase
	time_add(&at, what.begin)
	if what.minutes > 0 {
		ui.phrase_add(&at, " to ")
		time_add(&at, (what.begin + what.minutes) % MINUTES_MOST)
	}
	text_wrapped(c, area, ui.phrase_text(&at), theme.FG_HI, 1)
	about: ui.Phrase
	if hours := what.minutes / 60; hours > 0 {
		ui.phrase_number(&about, u64(hours))
		ui.phrase_add(&about, " h ")
	}
	if minutes := what.minutes % 60; minutes > 0 {
		ui.phrase_number(&about, u64(minutes))
		ui.phrase_add(&about, " min ")
	}
	repeat_add(&about, what.repeat, day)
	if about.count > 0 {
		text_wrapped(c, area, ui.phrase_text(&about), theme.MUTED_HI, 2)
	}
	text_wrapped(c, area, what.title, theme.FG, 3)
}

// In words. `day` is the first one, of its month.
@(private = "file")
repeat_add :: proc "contextless" (p: ^ui.Phrase, repeat: Repeat, day: int) {
	unit := "year"
	#partial switch repeat.unit {
	case .None:  return
	case .Day:   unit = "day"
	case .Week:  unit = "week"
	case .Month: unit = "month"
	}
	ui.phrase_add(p, "every ")
	if repeat.every > 1 {
		ui.phrase_number(p, u64(repeat.every))
		ui.phrase_add(p, " ", unit, "s")
	} else {
		ui.phrase_add(p, unit)
	}
	if repeat.unit == .Month && day > 28 {
		ui.phrase_add(p, " on ")
		ui.phrase_number(p, u64(day))
		ui.phrase_add(p, " or its last day")
	}
	if last := repeat.last; last.year > 0 {
		ui.phrase_add(p, " until ")
		ui.phrase_number(p, u64(last.year), 4)
		ui.phrase_add(p, "-")
		ui.phrase_number(p, u64(last.month), 2)
		ui.phrase_add(p, "-")
		ui.phrase_number(p, u64(last.day), 2)
	}
}

// Breaks at spaces, in as many lines as there is room for. The last one is cut.
text_wrapped :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect, text: string, color: u32, lines: int) {
	text, most := text, area.w / c.text.width
	for left := lines; left > 0 && text != "" && area.h >= ui.line_height(c); left -= 1 {
		end, wide, space := 0, 0, 0
		for ; end < len(text); end += 1 {
			if text[end] & 0xC0 == 0x80 {
				continue
			}
			if wide == most {
				break
			}
			if text[end] == ' ' {
				space = end
			}
			wide += 1
		}
		if end < len(text) && text[end] != ' ' && space > 0 {
			end = space
		}
		if left == 1 || area.h < 2 * ui.line_height(c) {
			end = len(text)
		}
		ui.label(c, ui.line_take(c, area), text[:end], color)
		text = trim(text[end:])
	}
}

time_width :: proc "contextless" (c: ^ui.Context) -> int {
	return ui.columns(c, 8 if ipc.window_preferences().hour_24 else 9)
}

// As the user wants clocks, from minutes after midnight.
time_add :: proc "contextless" (p: ^ui.Phrase, minutes: int) {
	if minutes < 0 {
		ui.phrase_add(p, "All day")
		return
	}
	hour, whole := u64(minutes / 60), bool(ipc.window_preferences().hour_24)
	ui.phrase_number(p, hour if whole else (hour + 11) % 12 + 1, 2 if whole else 1)
	ui.phrase_add(p, ":")
	ui.phrase_number(p, u64(minutes % 60), 2)
	if !whole {
		ui.phrase_add(p, " AM" if hour < 12 else " PM")
	}
}
