package files

import "lib:app"
import "lib:font"
import "lib:theme"

SIZE_WIDTH :: 12

list_height :: proc "contextless" () -> int {
	return max(int(app.g_grid.rows) - 2, 0)
}

// Characters, each of which takes a cell.
text_width :: proc "contextless" (text: string) -> (width: int) {
	for i in 0 ..< len(text) {
		width += 1 if text[i] & 0xC0 != 0x80 else 0
	}
	return
}

// Like app.put, but what does not fit loses its beginning: the end of a path or of typing matters.
put_tail :: proc "contextless" (cells: []font.Cell, column: int, text: string, color: u32) -> int {
	column, text := column, text
	over := text_width(text) - (len(cells) - column)
	if over > 0 {
		column = app.put(cells, column, "..", theme.MUTED)
		over += 2
		for over > 0 && len(text) > 0 {
			text = text[1:]
			for len(text) > 0 && text[0] & 0xC0 == 0x80 {
				text = text[1:]
			}
			over -= 1
		}
	}
	return app.put(cells, column, text, color)
}

draw :: proc "contextless" () {
	if !app.begin() {
		return
	}
	defer app.end()
	height := list_height()
	g_top = clamp(g_top, max(g_picked - height + 1, 0), g_picked)
	g_top = min(g_top, max(g_shown_count - height, 0))

	title := app.row(0, theme.BG)
	if g_at != TOP {
		put_tail(title, 0, path_full(g_at, path_now()), theme.ACCENT)
	}
	for line in 0 ..< min(height, g_shown_count - g_top) {
		index := g_top + line
		entry := &g_entries[g_shown[index]]
		cells := app.row(line + 1, theme.SELECTED if index == g_picked else theme.BG)
		room := max(len(cells) - SIZE_WIDTH - 1, 0)
		if entry.is_folder {
			// The list of given folders shows them as paths, which have their own slash.
			limit := max(room - 1, 0)
			column := app.put(cells[:limit], 0, text_string(&entry.name), theme.ACCENT)
			if g_at != TOP {
				// put counts on behind a cut, so bring the slash back.
				app.put(cells, min(column, limit), "/", theme.ACCENT)
			}
		} else {
			app.put(cells[:room], 0, text_string(&entry.name), theme.FG)
			app.put_number(cells, max(len(cells) - SIZE_WIDTH, 0), entry.size, SIZE_WIDTH, theme.MUTED_HI)
		}
	}
	status_draw(app.row(int(app.g_grid.rows) - 1, theme.SURFACE))
}

status_draw :: proc "contextless" (cells: []font.Cell) {
	if len(cells) == 0 {
		return
	}
	column := 0
	typed := &g_input
	switch g_mode {
	case .Filter:
		column = app.put(cells, 0, "/", theme.FG)
		typed = &g_filter
	case .Make: column = app.put(cells, 0, "New folder: ", theme.FG)
	case .Rename: column = app.put(cells, 0, "New name: ", theme.FG)
	case .Remove:
		column = app.put(cells, 0, "Remove ", theme.WARN)
		// The name gives way to the question, also where the row is too short for both.
		column = min(column, len(cells))
		end := max(len(cells) - len("? y/n"), column)
		column = app.put(cells[:end], column, text_string(&picked_entry().name), theme.FG_HI)
		app.put(cells, min(column, end), "? y/n", theme.WARN)
		return
	case .List:
		if g_message_count > 0 {
			app.put(cells, 0, string(g_message[:g_message_count]), theme.ERR if g_message_bad else theme.FG)
			return
		}
		place := g_picked + 1 if g_shown_count > 0 else 0
		column = app.put_number(cells, 0, u64(place), 1, theme.FG)
		column = app.put(cells, column, "/", theme.MUTED_HI)
		column = app.put_number(cells, column, u64(g_shown_count), 1, theme.FG)
		column = app.put(cells, column, " entries", theme.MUTED_HI)
		if g_more {
			column = app.put(cells, column, ", and more that are not shown", theme.WARN)
		}
		if g_filter.count > 0 {
			column = app.put(cells, column, ", filter: ", theme.MUTED_HI)
			put_tail(cells, column, text_string(&g_filter), theme.FG)
		}
		return
	}
	// One cell stays free for the cursor.
	column = put_tail(cells[:len(cells) - 1], column, text_string(typed), theme.FG_HI)
	cells[min(column, len(cells) - 1)].cursor = .Bar
}
