#+vet !unused-procedures
package lib_sheet

import "lib:document/formulas"
import "lib:math"

/*
The chart of a range: a series for each column with numbers, or for each row if there are more columns than rows. Texts and
dates before them name the places along the axis, and texts above them the series. All have one scale. Bars begin at 0.
*/

CHART_SERIES_MOST :: 4 // more colors than that cannot be told apart by everyone
CHART_POINTS_MOST :: 2048 // our choice: of more values than that, several are one point
CHART_VALUE_MOST  :: 1e300 // our choice: beyond that, the way from the lowest to the highest may be no number

Chart_Point :: struct {
	low, high: f64, // of the values that it stands for
	is_there:  bool,
}

Chart_Data :: struct {
	range:     formulas.Range, // that this is from, as of `revision`
	revision:  u64,
	tab:       u8, // its sheet
	across:    bool, // each row is a series
	data:      formulas.Range, // the values
	names:     bool, // of series, before them
	places:    bool, // the same for places along the axis
	count:     int, // values of each series
	each:      int, // values for one point
	points:    [CHART_SERIES_MOST][CHART_POINTS_MOST]Chart_Point,
	series:    [CHART_SERIES_MOST]i32, // the column or row
	shown:     int,
	is_waiting: bool, // some of it is still being computed
	left_out:  int, // series that are too many
	low, high: f64,
	format:    Format, // of the numbers beside the axis
}

// The cell with a value of a series, or with -1 the one that names it
chart_cell :: proc "contextless" (g: ^Chart_Data, series, i: int) -> formulas.Cell {
	line := g.series[series]
	if g.across {
		return {g.data.first.column + i32(i), line}
	}
	return {line, g.data.first.row + i32(i)}
}

// Looks at the cells again, if they have changed.
chart_make :: proc "contextless" (s: ^Sheet, g: ^Chart_Data) {
	if g.revision == s.revision && g.tab == s.tab.index && g.range == s.chart_range {
		return
	}
	range := s.chart_range
	g.is_waiting = range_waiting(s, range)
	if g.is_waiting {
		return
	}
	g.revision, g.tab, g.range = s.revision, s.tab.index, range
	end := extent(s).last
	range.last = {min(range.last.column, end.column), min(range.last.row, end.row)}
	g.shown, g.left_out, g.count = 0, 0, 0
	if range.last.row < range.first.row || range.last.column < range.first.column {
		return
	}
	columns, rows := formulas.range_size(range)
	g.data = range

	// Names above, and places at the left
	above := rows > 1 && has_names(s, range)
	left := false
	if columns > 1 {
		texts, numbers, dates := 0, 0, 0
		first, last, before := 0.0, 0.0, 0.0
		even := true
		top := range.first.row + (1 if above else 0)
		walk: formulas.Walk
		for c in cell_next(s, {{range.first.column, top}, {range.first.column, range.last.row}}, &walk) {
			#partial switch c.kind {
			case .Text: texts += 1
			case .Number:
				if c.look != .None || c.format.style in (bit_set[Style]{.Date, .Date_Long, .Time, .Moment}) {
					dates += 1
				}
				even &&= numbers == 0 || c.number == before + 1
				first = c.number if numbers == 0 else first
				before, last = c.number, c.number
				numbers += 1
			}
		}
		// Years in a row name places too
		left = texts + dates > numbers / 2 || even && numbers > 1 && first >= 1800 && last <= 2200
	}
	g.data.first.row += 1 if above else 0
	g.data.first.column += 1 if left else 0
	columns, rows = formulas.range_size(g.data)
	g.across = columns > rows
	g.names, g.places = (left if g.across else above), (above if g.across else left)
	g.count = columns if g.across else rows
	g.each = (g.count + CHART_POINTS_MOST - 1) / CHART_POINTS_MOST
	g.low, g.high = max(f64), min(f64)
	g.format = {}
	for i in 0 ..< (rows if g.across else columns) {
		if g.shown == CHART_SERIES_MOST {
			g.left_out += 1
			continue
		}
		g.series[g.shown] = (g.data.first.row if g.across else g.data.first.column) + i32(i)
		points := &g.points[g.shown]
		points^ = {}
		any := false
		for k in 0 ..< g.count {
			c := cell_find(s, chart_cell(g, g.shown, k))
			if c == nil || c.kind != .Number || abs(c.number) > CHART_VALUE_MOST {
				continue
			}
			p := &points[k / g.each]
			p.low = min(p.low, c.number) if p.is_there else c.number
			p.high = max(p.high, c.number) if p.is_there else c.number
			p.is_there = true
			g.low, g.high = min(g.low, c.number), max(g.high, c.number)
			if !any && g.shown == 0 && c.format.style in STYLES_WITH_PLACES {
				g.format = c.format
			}
			any = true
		}
		g.shown += 1 if any else 0
	}
}

// The lines beside the values, from `first` to `last` steps
Chart_Axis :: struct {
	step:        formulas.Step,
	first, last: int,
	low, high:   f64, // the values at those two
}

// `part` is how much of the height should be between two lines.
chart_axis :: proc "contextless" (s: ^Sheet, g: ^Chart_Data, part: f64) -> (a: Chart_Axis) {
	low, high := g.low, g.high
	if s.chart == .Bars || low > 0 && low < high / 2 || high < 0 && high > low / 2 {
		low, high = min(low, 0), max(high, 0)
	}
	if low == high {
		around := 1 if abs(low) < 1e15 else abs(low) / 10 // 1 is nothing beside a large one
		low, high = low - around, high + around
	}
	a.step = formulas.step_find((high - low) * part)
	a.first, a.last = int(math.floor(low / a.step.size + 1e-9)), int(math.ceil(high / a.step.size - 1e-9))
	a.last = max(a.last, a.first + 1) // the smallest numbers are closer than any step
	a.low, a.high = f64(a.first) * a.step.size, f64(a.last) * a.step.size
	return
}

// The text above a series, or its column or row
chart_series_name :: proc "contextless" (s: ^Sheet, g: ^Chart_Data, series: int, buffer: ^[SHOW_BYTES]u8) -> string {
	if g.names {
		at := chart_cell(g, series, 0)
		if g.across {
			at.column = g.data.first.column - 1
		} else {
			at.row = g.data.first.row - 1
		}
		if name := first_line(cell_show(s, cell_find(s, at), 24, true, buffer)); name != "" {
			return name
		}
	}
	if !g.across {
		return string(buffer[:formulas.cell_write(buffer[:], {g.series[series], 0}, has_row = false)])
	}
	inner: [formulas.FORMAT_BYTES]u8
	count := copy(buffer[:], "Row ")
	count += copy(buffer[count:], formulas.number_format(&inner, f64(g.series[series] + 1)))
	return string(buffer[:count])
}

// The number at a line of the axis
chart_axis_text :: proc "contextless" (s: ^Sheet, g: ^Chart_Data, buffer: ^[SHOW_BYTES]u8, step: formulas.Step, i: int) -> string {
	number := formulas.number_from_decimal(u64(abs(i) * step.digit), step.exponent)
	number = -number if i < 0 else number
	format := g.format
	if format.style == .Auto {
		format.style = .Grouped
	}
	if step.exponent > 11 || step.exponent < -9 {
		format.style = .Scientific
	}
	format.places = u8(clamp(-step.exponent - (2 if format.style == .Percent else 0), 0, formulas.PLACES_MOST))
	return number_show(s.comma, number, format, true, buffer)
}

// What the place is called: the cell before it, or its number
chart_place_text :: proc "contextless" (s: ^Sheet, g: ^Chart_Data, i: int, buffer: ^[SHOW_BYTES]u8) -> string {
	index := i * g.each
	if g.places {
		at := chart_cell(g, 0, index)
		if g.across {
			at.row = g.data.first.row - 1
		} else {
			at.column = g.data.first.column - 1
		}
		return first_line(cell_show(s, cell_find(s, at), 24, true, buffer))
	}
	inner: [formulas.FORMAT_BYTES]u8
	return string(buffer[:copy(buffer[:], formulas.number_format(&inner, f64(index + 1)))])
}
