package clock

import "lib:draw"
import "lib:ipc"
import "lib:math"
import "lib:time"
import "lib:ui"
import "lib:ui/theme"

CARD_COLUMNS :: 25 // our choice: the least that a city needs, with its border
CARDS_MOST   :: 4 // our choice: in a row
DAY_FROM     :: 6 // our choice: the hours of the day, which have the color of embers, and those of the night ice
DAY_UNTIL    :: 18
MARK         :: 8 // pixels

// The cities on show, in the order of the table
shown_find :: proc "contextless" (into: ^[len(time.CITIES)]int) -> (count: int) {
	for shows, i in g_shown {
		if shows {
			into[count] = i
			count += 1
		}
	}
	return
}

world_draw :: proc "contextless" (c: ^ui.Context, area, head, foot: draw.Rect) -> (action: Action) {
	area, head, line := area, head, ui.line_height(c)
	unix, here := ipc.now_unix(), int(ipc.window_preferences().utc_offset_min)
	d := time.date_with_offset(unix, here)
	if text := "Done (c)" if g_choosing else "Cities (c)"; head.w >= ui.columns(c, len(text) + 2) {
		place := draw.split_right(&head, ui.columns(c, len(text) + 2))
		draw.rounded_rect(c.surface, place, theme.RADIUS, theme.SURFACE)
		if ui.button(c, place, text, g_choosing) {
			action = .Cities
		}
	}
	if g_choosing {
		return choice_draw(c, area, foot, unix) if action == .None else action
	}
	order: [len(time.CITIES)]int
	shown := order[:shown_find(&order)]
	alone := area.h < 7 * line || len(shown) == 0 // no room for others
	r := ui.panel(c, draw.split_top(&area, area.h if alone else max(area.h * 4 / 10, 3 * line)))
	if side := min(r.h, r.w * 2 / 5); side >= FACE_LEAST {
		face_draw(c, draw.split_left(&r, side), d)
		draw.split_left(&r, theme.GAP_OUT)
	}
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
		hints_draw(c, foot, "Tab next view", "c cities", "q quit")
		return
	}

	// All of them, or a list to scroll if they do not fit.
	columns := clamp(area.w / (ui.columns(c, CARD_COLUMNS) + theme.GAP_OUT), 1, CARDS_MOST)
	rows := (len(shown) + columns - 1) / columns
	size := [2]int{(area.w + theme.GAP_OUT) / columns, (area.h + theme.GAP_OUT) / rows} // with the gap
	if size.y < 2 * line + 2 * theme.PADDING + theme.GAP_OUT || columns == 1 {
		list_draw(c, area, unix, here, shown)
		hints_draw(c, foot, "Tab next view", "c cities", "j k scroll", "q quit")
		return
	}
	for city, i in shown {
		at := [2]int{i % columns, i / columns} * size
		card_draw(c, {area.x + at.x, area.y + at.y, size.x - theme.GAP_OUT, size.y - theme.GAP_OUT}, time.CITIES[city], unix, here)
	}
	hints_draw(c, foot, "Tab next view", "c cities", "q quit")
	return
}

// A box that is full or empty, at the left of a row
box_draw :: proc "contextless" (c: ^ui.Context, place: draw.Rect, on: bool) {
	box := draw.Rect{place.x, place.y + (place.h - place.w) / 2 + 2, place.w - 4, place.w - 4}
	draw.rounded_rect(c.surface, box, 3, theme.ACCENT if on else theme.MUTED)
	if on {
		draw.rounded_rect(c.surface, draw.inset(box, 4), 2, theme.ON_ACCENT)
	} else {
		draw.rounded_rect(c.surface, draw.inset(box, 1), 2, theme.BG)
	}
}

// All cities, to choose from
choice_draw :: proc "contextless" (c: ^ui.Context, area, foot: draw.Rect, unix: i64) -> (action: Action) {
	hints_draw(c, foot, "Space show or hide", "j k move", "c done")
	rows, click := ui.list(c, ui.panel(c, area), &g_choice)
	if click != .None {
		return .City
	}
	for place, i in ui.list_row(&rows) {
		r, offset := place, time.city_offset(time.CITIES[i], unix)
		box_draw(c, draw.split_left(&r, c.text.height), g_shown[i])
		draw.split_left(&r, theme.GAP_IN)
		zone: ui.Phrase
		offset_add(&zone, offset)
		if r.w >= ui.columns(c, len("Buenos Aires") + 8) {
			ui.label(c, draw.split_right(&r, ui.columns(c, 8)), ui.phrase_text(&zone), theme.MUTED_HI, .Right)
		}
		ui.label(c, r, time.CITIES[i].name, theme.FG_HI if g_shown[i] else theme.FG)
	}
	return
}

// Whether it is day there
mark_draw :: proc "contextless" (c: ^ui.Context, r: ^draw.Rect, hour: u32) {
	place := draw.split_left(r, MARK + theme.GAP_IN)
	color := theme.WARN if hour >= DAY_FROM && hour < DAY_UNTIL else theme.CODE_NUMBER
	draw.rounded_rect(c.surface, {place.x, place.y + (place.h - MARK) / 2, MARK, MARK}, MARK / 2, color)
}

// The digits stand below the name if there is room for that, and otherwise beside it.
card_draw :: proc "contextless" (c: ^ui.Context, place: draw.Rect, city: time.City, unix: i64, here: int) {
	line, offset := ui.line_height(c), time.city_offset(city, unix)
	d := time.date_with_offset(unix, offset)
	date, clock, zone: ui.Phrase
	date_add(&date, d, short = true)
	clock_add(&clock, d)
	ui.phrase_add(&zone, "UTC")
	offset_add(&zone, offset)
	later := day_text(unix, offset, here)

	r := ui.panel(c, place, theme.SURFACE)
	stacked := r.h >= 4 * line
	side := draw.split_left(&r, ui.columns(c, len("Buenos Aires") + 1) + MARK) if !stacked else {}
	top := draw.split_top(&r, line) if stacked else draw.split_top(&side, side.h / 2)
	bottom := draw.split_bottom(&r, line) if stacked else side
	if stacked && city.name != "UTC" {
		ui.label(c, top, ui.phrase_text(&zone), theme.MUTED_HI, .Right)
	}
	mark_draw(c, &top, d[3])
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

list_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect, unix: i64, here: int, shown: []int) {
	g_cities.count = len(shown)
	rows, _ := ui.list(c, ui.panel(c, area), &g_cities)
	for place, i in ui.list_row(&rows) {
		r, city := place, time.CITIES[shown[i]]
		offset := time.city_offset(city, unix)
		d := time.date_with_offset(unix, offset)
		clock, zone: ui.Phrase
		clock_add(&clock, d)
		ui.phrase_add(&clock, half_of_day(d))
		offset_add(&zone, offset)
		wide := ui.columns(c, len("11:10") + len(half_of_day(d)) + 2)
		ui.label(c, draw.split_right(&r, wide), ui.phrase_text(&clock), theme.FG_HI, .Right)
		ui.label(c, draw.split_right(&r, ui.columns(c, 5)), day_text(unix, offset, here), theme.ACCENT, .Right)
		if r.w >= ui.columns(c, len("Buenos Aires") + 9) {
			ui.label(c, draw.split_right(&r, ui.columns(c, 8)), ui.phrase_text(&zone), theme.MUTED_HI, .Right)
		}
		mark_draw(c, &r, d[3])
		ui.label(c, r, city.name)
	}
}

// "14:05", or "2:05" for clocks of 12 hours, which half_of_day belongs to
clock_add :: proc "contextless" (p: ^ui.Phrase, d: [6]u32, seconds := false) {
	text: [time.TEXT_BYTES]u8
	ui.phrase_add(p, time.digits_text(text[:], d, bool(ipc.window_preferences().hour_24), seconds))
}

half_of_day :: proc "contextless" (d: [6]u32) -> string {
	return time.half_of_day(d[3], bool(ipc.window_preferences().hour_24))
}

date_add :: proc "contextless" (p: ^ui.Phrase, d: [6]u32, short: bool) {
	text: [time.TEXT_BYTES]u8
	ui.phrase_add(p, time.day_text(text[:], d, short))
}

offset_add :: proc "contextless" (p: ^ui.Phrase, offset_min: int) {
	text: [time.TEXT_BYTES]u8
	ui.phrase_add(p, time.offset_text(text[:], offset_min))
}

day_text :: proc "contextless" (unix: i64, there, here: int) -> string {
	switch day_difference(unix, there, here) {
	case 1:  return "+1 d"
	case -1: return "-1 d"
	}
	return ""
}

// How many days later the date is at one offset than at another: -1, 0 or 1.
day_difference :: proc "contextless" (unix: i64, there_min, here_min: int) -> int {
	there := math.floor_div(unix + i64(there_min) * 60, time.DAY)
	return int(there - math.floor_div(unix + i64(here_min) * 60, time.DAY))
}
