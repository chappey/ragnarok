package sheet

import "lib:document/formulas"
import "lib:document/pdf_export"
import "lib:document/sheet"
import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"

// What the mouse does in the grid. Buttons are in view.odin.

Drag :: enum u8 {
	None,
	Cells,
	Columns,
	Rows,
	Width, // of a column, by the line at its right
	Fill, // by the corner of what is selected
	Point, // at cells for the formula that is typed
	Bar,
	Tab, // of a sheet, to another place
}

Spot :: enum u8 {
	Outside,
	Cells,
	Columns, // their names
	Rows,
	Corner,
}

TWICE_US  :: u64(400_000) // our choice: two clicks on one cell
SCROLL_US :: u64(60_000) // between two steps while something is dragged out of the grid
GRIP      :: 4 // pixels to each side of a line that can be dragged

g_drag: Drag
g_pointer: [2]int
g_width_column: int
g_width_new: int
g_fill_range: formulas.Range // that will be filled, with what it comes from
g_fill_axis: sheet.Axis
g_drag_next_us: u64 // 0: never
g_click_us: u64 // the last press on a cell
g_click_at: formulas.Cell

// Takes what is no key. True if there is something new to see.
event_take :: proc "contextless" (e: ipc.Event) -> bool {
	#partial switch e.kind {
	case .Paste:
		if pdf_export.is_open() { // it needs the sheet as it is
			break
		}
		g_note.count = 0
		paste_take()
		return true
	case .Drop:
		if g_question != .None && g_question != .Take {
			app.dropped_forget()
			break
		}
		if g_question == .Take { // what comes last is what the user wants
			app.dropped_forget(g_offered)
			app.chosen_forget()
		}
		g_offered = app.g_dropped_count
		ask(.Take)
		return true
	case .Chosen:
		app.messages_read()
		is_paper := pdf_export.takes_chosen()
		if g_question != .None && g_question != .Take {
			app.chosen_forget()
		} else if app.g_chosen_count == 0 {
			// The user has chosen nothing
		} else if app.g_choosing == .Save {
			if g_question != .None || is_listing() || g_mode == .Type && !type_end() {
				app.chosen_forget()
			} else if is_paper {
				paper_save()
			} else if file, ok := app.chosen_take(); ok {
				pdf_export.stop()
				save_chosen(file)
			}
		} else {
			app.dropped_forget()
			ask(.Take)
		}
		return true
	case .Blur:
		g_drag, g_drag_next_us = .None, 0
		return true
	case .Button:
		g_pointer = {int(e.x), int(e.y)}
		if e.code != 1 || g_question != .None || is_listing() || g_mode == .Format || pdf_export.is_open() || g_mode == .Report {
			if (g_mode == .Format || pdf_export.is_open()) && e.code == 1 && e.down && g_question == .None {
				return true // for the list
			}
			g_drag, g_drag_next_us = .None, 0
			return false
		}
		if e.down {
			g_note.count = 0
			press(g_pointer)
		} else {
			release()
		}
		return true
	case .Motion:
		g_pointer = {int(e.x), int(e.y)}
		if g_drag != .None {
			drag(g_pointer)
			return true
		}
		return !is_listing() && g_mode != .Report && g_question == .None && plot_motion(g_pointer)
	}
	return false
}

// The cell at a place in the window. Outside of the grid it is the nearest one.
cell_at :: proc "contextless" (p: [2]int) -> (at: formulas.Cell, spot: Spot) {
	if g_column_count == 0 || g_row_count == 0 {
		return
	}
	at = {g_columns[g_column_count - 1].number, g_rows[g_row_count - 1].number}
	for line in g_columns[:g_column_count] {
		if p.x < line.at + line.size {
			at.column = line.number
			break
		}
	}
	for line in g_rows[:g_row_count] {
		if p.y < line.at + line.size {
			at.row = line.number
			break
		}
	}
	switch {
	case !draw.contains(g_cells, p) || draw.contains(g_bar, p): spot = .Outside
	case draw.contains(g_body, p):                              spot = .Cells
	case p.x < g_body.x && p.y < g_body.y:                      spot = .Corner
	case p.y < g_body.y:                                        spot = .Columns
	case:                                                       spot = .Rows
	}
	return
}

// The column whose right line is there, or -1
@(private="file")
edge_at :: proc "contextless" (x: int) -> int {
	#reverse for line in g_columns[:g_column_count] {
		if abs(x - (line.at + line.size - 1)) <= GRIP {
			return int(line.number)
		}
	}
	return -1
}

@(private="file")
press :: proc "contextless" (p: [2]int) {
	if tabs_press(p) || draw.is_empty(g_cells) {
		return
	}
	if draw.contains(g_bar, p) {
		g_drag = .Bar
		drag(p)
		return
	}
	at, spot := cell_at(p)
	if spot == .Outside {
		return
	}
	extends := app.shift_held()
	if g_mode == .Type {
		if spot == .Cells && draw.contains(g_type_place, p) && !is_away() {
			type_click(p.x)
			return
		}
		if spot == .Cells && (can_point() || g_type.points) {
			point_at(at, extends && g_type.points)
			g_follows = false
			g_drag = .Point
			return
		}
		if !type_end() {
			return
		}
	} else {
		g_mode = .Grid
	}
	now := ipc.now_us()
	twice := now - g_click_us < TWICE_US && g_click_at == at
	g_click_us, g_click_at = now, at
	switch spot {
	case .Outside:
	case .Corner: g_whole = .All
	case .Columns:
		if column := edge_at(p.x); column >= 0 {
			if twice {
				step_begin()
				sheet.width_set(&g_sheet, column, width_wanted(column, formulas.ROWS_MOST, 3))
				step_end()
				return
			}
			g_drag, g_width_column, g_width_new = .Width, column, sheet.width_of(&g_sheet, column)
			return
		}
		g_drag = .Columns
		cursor_set({at.column, g_held.row if g_cursor.row < g_held.row else g_cursor.row}, extends)
		g_whole = .Columns
	case .Rows:
		g_drag = .Rows
		cursor_set({g_held.column if g_cursor.column < g_held.column else g_cursor.column, at.row}, extends)
		g_whole = .Rows
	case .Cells:
		if draw.contains(draw.inset(g_handle, -2), p) && !draw.is_empty(g_handle) {
			g_drag, g_fill_range = .Fill, selection()
			return
		}
		if twice && !extends && at == g_cursor {
			type_begin(sheet.source_of(&g_sheet, at), again = true)
			g_follows = false
			return
		}
		g_drag = .Cells
		cursor_set(at, extends)
	}
	g_follows = false // it is where the user has clicked
}

// Puts the cursor of the text there.
@(private="file")
type_click :: proc "contextless" (x: int) {
	column := (x - g_type_place.x - ui.columns(&g_ui, 1) / 2) / max(g_ui.text.width, 1)
	text := type_text()
	if ui.columns(&g_ui, ui.text_columns(text) + 1) > g_type_place.w {
		return // it does not begin at the left
	}
	at := 0
	for ; at < len(text) && column > 0; column -= 1 {
		at = place_after(at)
	}
	g_type.at, g_type.again, g_type.points = at, true, false
}

@(private="file")
drag :: proc "contextless" (p: [2]int) {
	at, _ := cell_at(p)
	switch g_drag {
	case .None:
	case .Tab:   tabs_drag(p)
	case .Cells: cursor_set(at, extends = true)
	case .Columns:
		cursor_set({at.column, g_cursor.row}, extends = true)
		g_whole = .Columns
	case .Rows:
		cursor_set({g_cursor.column, at.row}, extends = true)
		g_whole = .Rows
	case .Point: point_at(at, extends = true)
	case .Width:
		for line in g_columns[:g_column_count] {
			if int(line.number) == g_width_column {
				g_width_new = clamp((p.x - line.at) / max(g_ui.text.width, 1), 1, sheet.WIDTH_MOST)
			}
		}
	case .Fill:
		from := selection()
		g_fill_range = from
		down, right := at.row - from.last.row, at.column - from.last.column
		if down > 0 && down >= right {
			g_fill_range.last.row, g_fill_axis = at.row, .Rows
		} else if right > 0 {
			g_fill_range.last.column, g_fill_axis = at.column, .Columns
		}
	case .Bar:
		all := rows_all()
		if all > g_rows_fit && g_bar.h > 0 {
			middle := int(clamp(p.y - g_bar.y, 0, g_bar.h)) * all / g_bar.h
			g_first.row = g_held.row + i32(clamp(middle - g_rows_fit / 2, 0, all - g_rows_fit))
		}
	}
	g_follows = false
	is_out := !draw.contains(g_body, p)
	#partial switch g_drag {
	case .Cells, .Point, .Fill, .Columns, .Rows:
		if is_out && g_drag_next_us == 0 {
			g_drag_next_us = ipc.now_us() + SCROLL_US
		} else if !is_out {
			g_drag_next_us = 0
		}
	case: g_drag_next_us = 0
	}
}

// The grid moves on while the pointer is held outside of it.
drag_scroll :: proc "contextless" () {
	if g_drag == .None {
		g_drag_next_us = 0
		return
	}
	g_drag_next_us = ipc.now_us() + SCROLL_US
	if g_drag != .Columns {
		if g_pointer.y < g_body.y {
			g_first.row -= 1 + i32((g_body.y - g_pointer.y) / 16)
		} else if g_pointer.y >= g_body.y + g_body.h {
			g_first.row += 1 + i32((g_pointer.y - g_body.y - g_body.h) / 16)
		}
	}
	if g_drag != .Rows {
		if g_pointer.x < g_body.x {
			g_first.column -= 1
		} else if g_pointer.x >= g_body.x + g_body.w {
			g_first.column += 1
		}
	}
	g_first = {clamp(g_first.column, g_held.column, formulas.COLUMNS_MOST - 1), clamp(g_first.row, g_held.row, formulas.ROWS_MOST - 1)}
	drag(g_pointer)
}

@(private="file")
release :: proc "contextless" () {
	was := g_drag
	g_drag, g_drag_next_us = .None, 0
	#partial switch was {
	case .Tab: tabs_release()
	case .Width:
		if g_width_new == sheet.width_of(&g_sheet, g_width_column) {
			return
		}
		r := selection()
		step_begin()
		if g_whole == .Columns && i32(g_width_column) >= r.first.column && i32(g_width_column) <= r.last.column {
			for column in r.first.column ..= r.last.column {
				sheet.width_set(&g_sheet, int(column), g_width_new)
			}
		} else {
			sheet.width_set(&g_sheet, g_width_column, g_width_new)
		}
		step_end()
	case .Fill:
		from := selection()
		if g_fill_range == from {
			return
		}
		columns, rows := formulas.range_size(from)
		step_begin()
		sheet.range_fill(&g_sheet, g_fill_range, g_fill_axis, rows if g_fill_axis == .Rows else columns, series = !app.control_held())
		if step_end() {
			select(g_fill_range)
			g_follows = false
		}
	}
}
