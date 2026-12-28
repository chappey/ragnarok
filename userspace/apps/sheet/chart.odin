package sheet

import "lib:document/formulas"
import "lib:document/sheet"
import "lib:draw"
import "lib:math"
import "lib:ui"
import "lib:ui/theme"

g_chart: sheet.Chart_Data
g_plot: draw.Rect // where the pointer is over one of so many places
g_plot_count: int
g_plot_over: int

// True if the pointer is over another place than in the last picture.
plot_motion :: proc "contextless" (p: [2]int) -> bool {
	over := -1
	if g_sheet.chart != .None && draw.contains(g_plot, p) && g_plot.w > 0 {
		over = clamp(int(f64(p.x - g_plot.x) / (f64(g_plot.w) / f64(g_plot_count))), 0, g_plot_count - 1)
	}
	return over != g_plot_over
}

// Colors can change while this runs, so they are not in a table. In this order any two beside each other differ for eyes that
// see no red or green too.
series_color :: proc "contextless" (index: int) -> u32 {
	switch index {
	case 0: return theme.ACCENT
	case 1: return theme.WARN
	case 2: return theme.CODE_CONSTANT
	}
	return theme.OK
}

chart_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	g := &g_chart
	sheet.chart_make(&g_sheet, g)
	area := ui.panel(c, r)
	whole := c.surface
	c.surface = draw.clipped(whole, area)
	defer c.surface = whole
	head := ui.line_take(c, &area)
	for text in ([2]string{"Close", "Bars" if g_sheet.chart == .Lines else "Lines"}) {
		place := draw.split_right(&head, ui.columns(c, len(text) + 2))
		if ui.button(c, place, text, color = theme.MUTED_HI) {
			settings := g_sheet.settings
			if text == "Close" {
				settings.chart, settings.chart_range = .None, {}
			} else {
				settings.chart = .Bars if settings.chart == .Lines else .Lines
			}
			step_begin()
			sheet.settings_set(&g_sheet, settings)
			step_end()
		}
	}
	g_plot, g_plot_over = {}, -1
	if g.is_waiting {
		ui.label(c, area, "The results for this are still to come", theme.MUTED_HI, .Center)
		return
	}
	if g.shown == 0 {
		ui.label(c, area, "There are no numbers in this range", theme.MUTED_HI, .Center)
		return
	}
	line := ui.line_height(c)
	bars := g_sheet.chart == .Bars

	// The axis takes what its longest number needs.
	draw.split_top(&area, theme.GAP_IN)
	bottom := draw.split_bottom(&area, line)
	if area.h < 2 * line || area.w < ui.columns(c, 16) {
		return
	}
	area.y += c.text.height / 2 // half of the number at the top
	area.h -= c.text.height / 2
	LINES :: 7 // our choice: about as many beside the axis
	axis := sheet.chart_axis(&g_sheet, g, f64(max(2 * line, area.h / LINES)) / f64(area.h))
	step, first, last, low, high := axis.step, axis.first, axis.last, axis.low, axis.high
	widest := 0
	for i in first ..= last {
		buffer: [sheet.SHOW_BYTES]u8
		widest = max(widest, ui.text_columns(sheet.chart_axis_text(&g_sheet, g, &buffer, step, i)))
	}
	side := draw.split_left(&area, min(ui.columns(c, widest) + theme.GAP_OUT, area.w / 2))
	row_of :: proc "contextless" (value, low, high: f64, area: draw.Rect) -> f64 {
		return f64(area.y) + (high - value) / (high - low) * f64(area.h - 1)
	}
	for i in first ..= last {
		buffer: [sheet.SHOW_BYTES]u8
		y := int(math.round(row_of(f64(i) * step.size, low, high, area)))
		draw.fill(c.surface, {area.x, y, area.w, 1}, theme.BORDER_HI if i == 0 else theme.BORDER)
		ui.label(c, {side.x, y - c.text.height / 2, side.w - theme.GAP_OUT, c.text.height}, sheet.chart_axis_text(&g_sheet, g, &buffer, step, i), theme.MUTED_HI, .Right)
	}

	// Places along the axis, each with the same width
	count := (g.count + g.each - 1) / g.each
	slot := f64(area.w) / f64(count)
	over := -1
	if draw.contains({area.x, area.y, area.w, area.h + line}, c.pointer) {
		over = clamp(int(f64(c.pointer.x - area.x) / slot), 0, count - 1)
	}
	g_plot, g_plot_count, g_plot_over = {area.x, area.y, area.w, area.h + line}, count, over
	if over >= 0 {
		draw.fill(c.surface, {area.x + int(f64(over) * slot), area.y, max(int(slot), 1), area.h}, theme.HOVER)
		for i in first ..= last {
			y := int(math.round(row_of(f64(i) * step.size, low, high, area)))
			draw.fill(c.surface, {area.x + int(f64(over) * slot), y, max(int(slot), 1), 1}, theme.BORDER_HI)
		}
	}
	bottom.x, bottom.w = area.x, area.w
	places_draw(c, bottom, count, slot, over)
	zero := row_of(clamp(0, low, high), low, high, area)
	if bars {
		inner := slot * 0.8 if slot >= 5 else slot
		each := inner / f64(g.shown)
		gap := 2.0 if each >= 6 else 1.0 if each >= 3 else 0.0
		for s in 0 ..< g.shown {
			for p, i in g.points[s][:count] {
				if !p.is_there {
					continue
				}
				x0 := f64(area.x) + f64(i) * slot + (slot - inner) / 2 + f64(s) * each
				x, w := int(math.round(x0)), max(int(math.round(x0 + each - gap)) - int(math.round(x0)), 1)
				top, end := row_of(max(p.high, 0), low, high, area), row_of(min(p.low, 0), low, high, area)
				y, h := int(math.round(top)), max(int(math.round(end)) - int(math.round(top)), 1)
				bar := draw.Rect{x, y, w, h}
				seen := draw.clipped(c.surface, bar)
				if radius := min(4, w / 3); radius > 0 { // round where the value is, and straight at 0
					bar.y -= radius if p.high <= 0 else 0
					bar.h += radius if p.low >= 0 || p.high <= 0 else 0
					draw.rounded_rect(seen, bar, radius, series_color(s))
				} else {
					draw.fill(seen, bar, series_color(s))
				}
			}
		}
		draw.fill(c.surface, {area.x, int(math.round(zero)), area.w, 1}, theme.BORDER_HI)
	} else {
		for s in 0 ..< g.shown {
			color := series_color(s)
			before: [2]f32
			has_before := false
			for p, i in g.points[s][:count] {
				if !p.is_there {
					has_before = false
					continue
				}
				x := f32(f64(area.x) + (f64(i) + 0.5) * slot)
				at := [2]f32{x, f32(row_of(p.high, low, high, area))}
				if has_before {
					draw.line_smooth(c.surface, before, at, 2, color)
				}
				if p.low < p.high { // of several values: all that they cover
					down := [2]f32{x, f32(row_of(p.low, low, high, area))}
					draw.line_smooth(c.surface, at, down, 2, color)
				}
				alone := !has_before && (i + 1 == count || !g.points[s][i + 1].is_there)
				if alone || i == over {
					draw.circle_smooth(c.surface, at, 5.5, theme.BG)
					draw.circle_smooth(c.surface, at, 4, color)
				}
				before, has_before = at, true
			}
		}
	}
	legend_draw(c, head, over)
}

// As many names as there is room for, always with as many places between them. Texts are rather cut than left out, as
// nobody could guess those that are missing.
@(private="file")
places_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, count: int, slot: f64, over: int) {
	widest := 1
	for i in 0 ..< count {
		buffer: [sheet.SHOW_BYTES]u8
		widest = max(widest, ui.text_columns(sheet.chart_place_text(&g_sheet, &g_chart, i, &buffer)))
	}
	width := min(ui.columns(c, widest + 1), max(r.w / 4, ui.columns(c, 4)))
	first: ^sheet.Record
	if g_chart.places {
		first = sheet.cell_find(&g_sheet, {g_chart.range.first.column, sheet.chart_cell(&g_chart, 0, 0).row} if !g_chart.across else {g_chart.data.first.column, g_chart.data.first.row - 1})
	}
	if first != nil && first.kind == .Text && int(slot) >= ui.columns(c, 6) {
		width = min(width, int(slot))
	}
	every := max(int(math.ceil(f64(width) / slot)), 1)
	if every > 1 { // the first and last are moved inward, and must not touch the next
		width = min(width, int((f64(every) + 0.5) * slot / 1.5))
	}
	for i := 0; i < count; i += every {
		buffer: [sheet.SHOW_BYTES]u8
		middle := r.x + int((f64(i) + 0.5) * slot)
		w := max(width, int(slot)) if every == 1 else width
		w = max((w - c.text.width / 2) / c.text.width, 1) * c.text.width // whole characters, with some space after them
		place := draw.Rect{clamp(middle - w / 2, r.x, max(r.x + r.w - w, r.x)), r.y, w, r.h}
		ui.label(c, place, sheet.chart_place_text(&g_sheet, &g_chart, i, &buffer), theme.FG_HI if i == over else theme.MUTED_HI, .Center)
	}
}

// The names of the series, and with the pointer on a place their values there
@(private="file")
legend_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, over: int) {
	g := &g_chart
	r := r
	if over >= 0 {
		buffer: [sheet.SHOW_BYTES]u8
		ui.label_next(c, &r, sheet.chart_place_text(&g_sheet, &g_chart, over, &buffer), theme.FG_HI)
		ui.label_next(c, &r, "  ")
	}
	for s in 0 ..< g.shown {
		if r.w < ui.columns(c, 4) {
			return
		}
		if g.shown > 1 {
			mark := draw.split_left(&r, 2 * c.text.width)
			size := c.text.width
			draw.rounded_rect(c.surface, {mark.x, mark.y + (mark.h - size) / 2, size, size}, 2, series_color(s))
		}
		buffer: [sheet.SHOW_BYTES]u8
		name := sheet.chart_series_name(&g_sheet, g, s, &buffer)
		if over < 0 {
			ui.label_next(c, &r, name)
		} else if g.shown <= 2 && r.w > ui.columns(c, 40) {
			ui.label_next(c, &r, name, theme.MUTED_HI)
			ui.label_next(c, &r, " ")
		}
		if over >= 0 {
			value: [sheet.SHOW_BYTES]u8
			text := "none"
			if g.each > 1 {
				if p := g.points[s][over]; p.is_there {
					text = formulas.number_fit((^[formulas.FORMAT_BYTES]u8)(&value), p.high, 12)
				}
			} else if cell := sheet.cell_find(&g_sheet, sheet.chart_cell(&g_chart, s, over)); cell != nil && cell.kind == .Number {
				text = sheet.cell_show(&g_sheet, cell, 16, true, &value)
			}
			ui.label_next(c, &r, text, theme.FG_HI)
		}
		ui.label_next(c, &r, "  ")
	}
	if g.left_out > 0 {
		text: ui.Phrase
		ui.phrase_add(&text, "and ")
		ui.phrase_number(&text, u64(g.left_out))
		ui.phrase_add(&text, " more")
		ui.label(c, r, ui.phrase_text(&text), theme.MUTED_HI)
	}
}
