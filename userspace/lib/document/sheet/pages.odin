#+vet !unused-procedures
package lib_sheet

import "lib:document/formulas"
import "lib:document/pdf"
import "lib:draw"
import "lib:math"
import "lib:ui/theme"

/*
Sheets on paper, each beginning a page. Columns that have no room go to further pages, after all rows of those before them,
and what stays in sight in the window is on each page. Pages with nothing on them are left out. The chart has a page of its
own at the end. It is always light, whatever the window looks like. All sizes are points, and our choice.
*/

PAGE_EDGE   :: 42.5 // 15 mm
PAGE_HEAD   :: 22 // for the name, and as much for the number below
PAGE_TEXT   :: 9
PAGE_SMALL  :: 8
PAGE_LINE   :: 14.5
PAGE_COLUMN :: 0.5562 * PAGE_TEXT // a digit of the font, as the width of a column is so many of them
PAGE_GAP    :: 3
PAGE_PLACES :: 1 << 20 // pages of one sheet, blank ones too, that are looked at

// The first fields are of one sheet, `tab`.
Page_Plan :: struct {
	size:       [2]f64,
	held:       formulas.Cell, // so many columns and rows are on each page
	held_width: f64,
	each:       int, // rows on a page, without those
	down:       int, // pages for all rows
	starts:     [formulas.COLUMNS_MOST + 1]i32, // the first column of each part, and the end of the last
	parts:      int,
	used:       [PAGE_PLACES / 64]u64, // which pages have something on them, by part and then downward
	cells:      int, // pages with cells
	has_chart:  bool, // which has one more
	next:       int, // the place that pages_step looks at first
	made_here:  int, // pages, so far
	tab:        int, // its place in the list
	pages:      int, // of all sheets
	is_too_long: bool, // and then there are none
	made:       int, // pages of all, so far
	cut:        int, // texts on those that are not there as a whole
}

// The fonts of a page: for text, and for the names above it
Page_Fonts :: struct {
	text, strong: int,
}

@(private="file")
look :: proc "contextless" () -> ^theme.Palette {
	return &theme.palettes[.Light]
}

@(private="file")
page_width :: proc "contextless" (s: ^Sheet, column: int, plan: ^Page_Plan) -> f64 {
	return min(f64(width_of(s, column)) * PAGE_COLUMN + 2 * PAGE_GAP, plan.size.x - 2 * PAGE_EDGE - plan.held_width)
}

@(private="file")
page_bit :: proc "contextless" (plan: ^Page_Plan, part, down: int) -> (word: ^u64, bit: u64) {
	index := part * plan.down + down
	return &plan.used[index / 64], 1 << uint(index % 64)
}

// Counts the pages of that size, of all sheets or of `only` one, and gets ready for the first one.
pages_plan :: proc "contextless" (s: ^Sheet, plan: ^Page_Plan, size: [2]f64, only: ^Tab = nil) {
	pages, first := 0, -1
	for place in 0 ..< s.list.count {
		if only != nil && tab_at(s, place) != only {
			continue
		}
		if !tab_plan(s, plan, size, place) || pages + pages_here(plan) > pdf.PAPER_PAGES_MOST {
			plan.is_too_long, plan.pages, plan.made, plan.cut = true, 0, 0, 0
			return
		}
		pages += pages_here(plan)
		first = place if first < 0 && pages > 0 else first
	}
	if first >= 0 && plan.tab != first {
		tab_plan(s, plan, size, first)
	}
	plan.is_too_long, plan.pages, plan.made, plan.cut = false, pages, 0, 0
}

@(private="file")
pages_here :: proc "contextless" (plan: ^Page_Plan) -> int {
	return plan.cells + (1 if plan.has_chart else 0)
}

// Finds out what of a sheet goes on which page. False if there are too many places for pages.
@(private="file")
tab_plan :: proc "contextless" (s: ^Sheet, plan: ^Page_Plan, size: [2]f64, place: int) -> bool {
	open := s.tab
	defer s.tab = open
	s.tab = tab_at(s, place)
	plan^ = {size = size, tab = place, pages = plan.pages, made = plan.made, cut = plan.cut}
	plan.has_chart = s.chart != .None
	if s.filled == 0 {
		return true
	}
	end := formulas.Cell{i32(s.column_end), i32(s.row_end)}
	room := size - 2 * PAGE_EDGE - {0, 2 * PAGE_HEAD}

	// If they take more than half of the page, they are where they are and not on each.
	rows := int(room.y / PAGE_LINE)
	if held := min(s.frozen.row, end.row); int(held) <= rows / 2 {
		plan.held.row = held
	}
	width := 0.0
	held := min(s.frozen.column, end.column)
	for column in 0 ..< held {
		width += page_width(s, int(column), plan)
	}
	if width <= room.x / 2 {
		plan.held.column, plan.held_width = held, width
	}
	plan.each = max(rows - int(plan.held.row), 1)
	plan.down = max((int(end.row - plan.held.row) + plan.each - 1) / plan.each, 1)

	x := plan.held_width
	plan.starts[0] = plan.held.column
	plan.parts = 1
	for column in plan.held.column ..< end.column {
		wide := page_width(s, int(column), plan)
		if x + wide > room.x + 0.01 && column > plan.starts[plan.parts - 1] {
			plan.starts[plan.parts] = column
			plan.parts += 1
			x = plan.held_width
		}
		x += wide
	}
	plan.starts[plan.parts] = max(end.column, plan.held.column)
	if plan.parts * plan.down > PAGE_PLACES {
		return false
	}

	part_of: [formulas.COLUMNS_MOST]u16
	for part in 0 ..< plan.parts {
		for column in plan.starts[part] ..< plan.starts[part + 1] {
			part_of[column] = u16(part)
		}
	}
	for &c in s.cells.items[:s.cells.count] {
		if c.row >= 0 && c.tab == s.tab.index && c.source.count > 0 {
			word, bit := page_bit(plan, int(part_of[c.column]), max(int(c.row - plan.held.row), 0) / plan.each)
			plan.cells += 0 if word^ & bit != 0 else 1
			word^ |= bit
		}
	}
	return true
}

// Puts the next page of a plan into a document. True if that was the last one. All has to be computed, and the sheet as it
// was for the plan.
pages_step :: proc "contextless" (s: ^Sheet, plan: ^Page_Plan, chart: ^Chart_Data, p: ^pdf.Paper, fonts: Page_Fonts, name: string, hour_24: bool) -> bool {
	if plan.made == plan.pages || p.error != .None {
		return true
	}
	for plan.made_here == pages_here(plan) {
		tab_plan(s, plan, plan.size, plan.tab + 1)
	}
	open := s.tab
	defer s.tab = open
	s.tab = tab_at(s, plan.tab)
	page_begin(p, plan, fonts, name, "" if is_only(s) else tab_name(s.tab))
	if plan.made_here < plan.cells {
		for { // to a place with something on it
			word, bit := page_bit(plan, plan.next / plan.down, plan.next % plan.down)
			if word^ & bit != 0 {
				break
			}
			plan.next += 1
		}
		plan.cut += page_cells(s, plan, p, fonts, plan.next / plan.down, plan.next % plan.down, hour_24)
		plan.next += 1
	} else {
		page_chart(s, plan, chart, p, fonts)
	}
	pdf.paper_page_end(p)
	plan.made_here += 1
	plan.made += 1
	return plan.made == plan.pages
}

@(private="file")
page_begin :: proc "contextless" (p: ^pdf.Paper, plan: ^Page_Plan, fonts: Page_Fonts, name, tab: string) {
	pdf.paper_page(p, plan.size.x, plan.size.y)
	buffer: [512]u8
	x, room := f64(PAGE_EDGE), plan.size.x - 2 * PAGE_EDGE
	if tab != "" {
		if plan.made_here == 0 {
			pdf.paper_entry(p, 0, tab, PAGE_EDGE)
		}
		title, _ := text_fit(p, fonts.strong, PAGE_SMALL, tab, room / 2, &buffer)
		pdf.paper_text(p, fonts.strong, PAGE_SMALL, x, PAGE_EDGE + PAGE_SMALL, look().fg, title)
		wide := pdf.paper_text_width(p, fonts.strong, PAGE_SMALL, title) + PAGE_SMALL
		x, room = x + wide, room - wide
	}
	title, _ := text_fit(p, fonts.text, PAGE_SMALL, name, room, &buffer)
	pdf.paper_text(p, fonts.text, PAGE_SMALL, x, PAGE_EDGE + PAGE_SMALL, look().muted_hi, title)
	inner: [formulas.FORMAT_BYTES]u8
	count := copy(buffer[:], formulas.number_format(&inner, f64(plan.made + 1)))
	count += copy(buffer[count:], " / ")
	count += copy(buffer[count:], formulas.number_format(&inner, f64(plan.pages)))
	text := string(buffer[:count])
	x = plan.size.x - PAGE_EDGE - pdf.paper_text_width(p, fonts.text, PAGE_SMALL, text)
	pdf.paper_text(p, fonts.text, PAGE_SMALL, x, plan.size.y - PAGE_EDGE, look().muted_hi, text)
}

// As much of a text as has room, with … behind it if that is not all
@(private="file")
text_fit :: proc "contextless" (p: ^pdf.Paper, font: int, size: f64, text: string, room: f64, buffer: ^[512]u8, more := false) -> (fits: string, is_cut: bool) {
	if !more && len(text) * 2 <= int(room / size) || pdf.paper_text_width(p, font, size, text) <= room && !more {
		return text, false
	}
	MORE :: "…"
	left := room - pdf.paper_text_width(p, font, size, MORE)
	count := 0
	for _, i in text {
		next := i + 1
		for next < len(text) && text[next] & 0xC0 == 0x80 {
			next += 1
		}
		left -= pdf.paper_text_width(p, font, size, text[i:next])
		if left < 0 || next + len(MORE) > len(buffer) {
			break
		}
		count = copy(buffer[:], text[:next])

	}
	count += copy(buffer[count:], MORE)
	return string(buffer[:count]), true
}

@(private="file")
Page_Lines :: struct {
	columns: [formulas.COLUMNS_MOST]struct {
		number: i32,
		x, w:   f64,
	},
	count:   int,
}

@(private="file")
page_cells :: proc "contextless" (s: ^Sheet, plan: ^Page_Plan, p: ^pdf.Paper, fonts: Page_Fonts, part, down: int, hour_24: bool) -> (cut: int) {
	lines: Page_Lines
	x := f64(PAGE_EDGE)
	add :: proc "contextless" (s: ^Sheet, plan: ^Page_Plan, lines: ^Page_Lines, x: ^f64, first, end: i32) {
		for column in first ..< end {
			w := page_width(s, int(column), plan)
			if x^ - PAGE_EDGE < plan.held_width { // those have all of the page
				w = f64(width_of(s, int(column))) * PAGE_COLUMN + 2 * PAGE_GAP
			}
			lines.columns[lines.count] = {column, x^, w}
			lines.count += 1
			x^ += w
		}
	}
	add(s, plan, &lines, &x, 0, plan.held.column)
	add(s, plan, &lines, &x, plan.starts[part], plan.starts[part + 1])
	columns := lines.columns[:lines.count]
	first := plan.held.row + i32(down * plan.each)
	last := min(first + i32(plan.each), i32(s.row_end))
	top := f64(PAGE_EDGE + PAGE_HEAD)
	held := f64(plan.held.row) * PAGE_LINE
	bottom := top + held + f64(max(last - first, 0)) * PAGE_LINE

	if plan.held.row > 0 {
		pdf.paper_rect(p, PAGE_EDGE, top, x - PAGE_EDGE, held, look().surface)
	}
	for y := top; y < bottom + 1; y += PAGE_LINE {
		pdf.paper_line(p, PAGE_EDGE, y, x, y, 0.5, look().border)
	}
	pdf.paper_line(p, PAGE_EDGE, top, PAGE_EDGE, bottom, 0.5, look().border)
	for column in columns {
		pdf.paper_line(p, column.x + column.w, top, column.x + column.w, bottom, 0.5, look().border)
	}
	y := top
	for row in 0 ..< plan.held.row {
		cut += page_row(s, p, fonts.strong, fonts.text, columns, row, y, look().surface, int(plan.held.column), hour_24)
		y += PAGE_LINE
	}
	for row in first ..< last {
		cut += page_row(s, p, fonts.text, fonts.text, columns, row, y, look().bg, int(plan.held.column), hour_24)
		y += PAGE_LINE
	}
	if plan.held.row > 0 {
		pdf.paper_line(p, PAGE_EDGE, top + held, x, top + held, 0.75, look().border_hi)
	}
	if plan.held.column > 0 {
		pdf.paper_line(p, PAGE_EDGE + plan.held_width, top, PAGE_EDGE + plan.held_width, bottom, 0.75, look().border_hi)
	}
	return
}

// `narrow` is the font for what has no room in the other.
@(private="file")
page_row :: proc "contextless" (s: ^Sheet, p: ^pdf.Paper, font, narrow: int, columns: $T, row: i32, y: f64, ground: u32, held: int, hour_24: bool) -> (cut: int) {
	if s.rows.items[row] == 0 {
		return
	}
	base := y + PAGE_LINE - 4.2
	for i := 0; i < len(columns); i += 1 {
		column := columns[i]
		c := cell_find(s, {column.number, row})
		if c == nil || c.source.count == 0 {
			continue
		}
		buffer: [SHOW_BYTES]u8
		text := cell_show(s, c, width_of(s, int(column.number)), hour_24, &buffer)
		x, room := column.x + PAGE_GAP, column.w - 2 * PAGE_GAP
		font := font
		if pdf.paper_text_width(p, font, PAGE_TEXT, text) > room {
			font = narrow
		}
		switch c.kind {
		case .Number:
			pdf.paper_text(p, font, PAGE_TEXT, x + room - pdf.paper_text_width(p, font, PAGE_TEXT, text), base, look().fg, text)
		case .Boolean, .Error:
			pdf.paper_text(p, font, PAGE_TEXT, x + (room - pdf.paper_text_width(p, font, PAGE_TEXT, text)) / 2, base, look().err if c.kind == .Error else look().fg, text)
		case .Text, .Blank, .Range:
			line := first_line(text)
			more := len(line) < len(text)
			// Over the cells beside it, as long as they are blank
			need := min(pdf.paper_text_width(p, font, PAGE_TEXT, line), 1e5) + (PAGE_TEXT if more else 0)
			last := i
			for last + 1 < len(columns) && room < need && !(last + 1 == held) {
				if beside := cell_find(s, {columns[last + 1].number, row}); beside != nil && beside.source.count > 0 {
					break
				}
				last += 1
				room += columns[last].w
			}
			beyond := last
			if last + 1 == len(columns) && room < need { // to the edge of the paper
				room = p.size.x - PAGE_EDGE - x
				beyond += 1
			}
			for k in i ..< beyond { // the lines between them
				if edge := columns[k].x + columns[k].w; edge < x + need {
					pdf.paper_rect(p, edge - 0.5, y + 0.4, 1, PAGE_LINE - 0.8, ground)
				}
			}
			fits: [512]u8
			seen, is_cut := text_fit(p, font, PAGE_TEXT, line, room, &fits, more)
			cut += 1 if is_cut else 0
			pdf.paper_text(p, font, PAGE_TEXT, x, base, look().fg, seen)
			i = last
		}
	}
	return
}

// -- The chart --

@(private="file")
page_color :: proc "contextless" (series: int) -> u32 {
	light := look()
	return ([CHART_SERIES_MOST]u32{light.accent, light.warn, light.code_constant, light.ok})[series]
}

@(private="file")
line_end :: proc "contextless" (p: ^pdf.Paper, path: ^draw.Path, color: u32) {
	if path.op_count > 1 {
		pdf.paper_stroke(p, path, 4 if path.op_count == 2 && path.points[0] == path.points[1] else 1.5, color)
	}
	draw.path_clear(path)
}

// As the window has it, but for what depends on the pointer
@(private="file")
page_chart :: proc "contextless" (s: ^Sheet, plan: ^Page_Plan, g: ^Chart_Data, p: ^pdf.Paper, fonts: Page_Fonts) {
	chart_make(s, g)
	font := fonts.text
	x, y := f64(PAGE_EDGE), f64(PAGE_EDGE + PAGE_HEAD)
	width := plan.size.x - 2 * PAGE_EDGE
	height := min(plan.size.y - 2 * PAGE_EDGE - 2 * PAGE_HEAD, width * 0.65)
	if g.shown == 0 {
		pdf.paper_text(p, font, PAGE_TEXT, x, y + PAGE_TEXT, look().muted_hi, "There are no numbers in this range")
		return
	}
	buffer: [SHOW_BYTES]u8
	short: [512]u8
	at := x
	for series in 0 ..< g.shown {
		if g.shown > 1 {
			pdf.paper_rect(p, at, y + 2, 7, 7, page_color(series))
			at += 11
		}
		name, _ := text_fit(p, fonts.strong, PAGE_TEXT, chart_series_name(s, g, series, &buffer), width / f64(g.shown) - 26, &short)
		pdf.paper_text(p, fonts.strong, PAGE_TEXT, at, y + PAGE_TEXT, look().fg, name)
		at += pdf.paper_text_width(p, fonts.strong, PAGE_TEXT, name) + 14
	}
	if g.left_out > 0 {
		count := copy(buffer[:], "and ")
		inner: [formulas.FORMAT_BYTES]u8
		count += copy(buffer[count:], formulas.number_format(&inner, f64(g.left_out)))
		count += copy(buffer[count:], " more")
		pdf.paper_text(p, font, PAGE_TEXT, at, y + PAGE_TEXT, look().muted_hi, string(buffer[:count]))
	}
	top := y + 28
	bottom := y + height - 18
	axis := chart_axis(s, g, 1.0 / 8)
	side := 0.0
	for i in axis.first ..= axis.last {
		side = max(side, pdf.paper_text_width(p, font, PAGE_SMALL, chart_axis_text(s, g, &buffer, axis.step, i)))
	}
	left := x + side + 6
	area := width - side - 6
	row_of :: proc "contextless" (value: f64, axis: ^Chart_Axis, top, bottom: f64) -> f64 {
		return bottom - (value - axis.low) / (axis.high - axis.low) * (bottom - top)
	}
	for i in axis.first ..= axis.last {
		text := chart_axis_text(s, g, &buffer, axis.step, i)
		line := row_of(f64(i) * axis.step.size, &axis, top, bottom)
		pdf.paper_text(p, font, PAGE_SMALL, left - 6 - pdf.paper_text_width(p, font, PAGE_SMALL, text), line + 2.8, look().muted_hi, text)
		pdf.paper_line(p, left, line, left + area, line, 0.75 if i == 0 else 0.5, look().border_hi if i == 0 else look().border)
	}

	// Places along the axis, each with the same width
	count := (g.count + g.each - 1) / g.each
	slot := area / f64(count)
	widest := 1.0
	for i in 0 ..< count {
		widest = max(widest, pdf.paper_text_width(p, font, PAGE_SMALL, chart_place_text(s, g, i, &buffer)))
	}
	widest = min(widest + 6, max(area / 4, 24))
	every := max(int(math.ceil(widest / slot)), 1)
	for i := 0; i < count; i += every {
		text, _ := text_fit(p, font, PAGE_SMALL, chart_place_text(s, g, i, &buffer), max(widest, slot) - 6, &short)
		w := pdf.paper_text_width(p, font, PAGE_SMALL, text)
		middle := left + (f64(i) + 0.5) * slot
		pdf.paper_text(p, font, PAGE_SMALL, clamp(middle - w / 2, left, max(left + area - w, left)), bottom + 12, look().muted_hi, text)
	}

	if s.chart == .Bars {
		zero := row_of(clamp(0, axis.low, axis.high), &axis, top, bottom)
		inner := slot * 0.8 if slot >= 2 else slot
		each := inner / f64(g.shown)
		for series in 0 ..< g.shown {
			for point, i in g.points[series][:count] {
				if point.is_there {
					high, low := row_of(max(point.high, 0), &axis, top, bottom), row_of(min(point.low, 0), &axis, top, bottom)
					pdf.paper_rect(p, left + f64(i) * slot + (slot - inner) / 2 + f64(series) * each, high, each * 0.92, max(low - high, 0.3), page_color(series))
				}
			}
		}
		pdf.paper_line(p, left, zero, left + area, zero, 0.75, look().border_hi)
		return
	}
	for series in 0 ..< g.shown {
		color := page_color(series)
		ops: [128]draw.Path_Op
		points: [128][2]f64
		path := draw.path_open(ops[:], points[:])
		for point, i in g.points[series][:count] {
			if !point.is_there {
				line_end(p, &path, color)
				continue
			}
			across, high := left + (f64(i) + 0.5) * slot, row_of(point.high, &axis, top, bottom)
			if path.op_count == 0 {
				draw.move_to(&path, across, high)
			}
			draw.line_to(&path, across, high) // one that is alone is a dot, by its round ends
			if point.low < point.high { // of several values: all that they cover
				draw.line_to(&path, across, row_of(point.low, &axis, top, bottom))
				draw.line_to(&path, across, high)
			}
			if path.op_count + 4 > len(ops) {
				line_end(p, &path, color)
				draw.move_to(&path, across, high)
			}
		}
		line_end(p, &path, color)
	}
}