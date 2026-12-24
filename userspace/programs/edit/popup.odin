package edit

import "lib:app"
import "lib:fmt"
import "lib:font"
import "lib:theme"

// What lies over the text for a while: the keys that can come next, commands, and lists to pick from.

popups_draw :: proc "contextless" () {
	#partial switch g_mode {
	case .Pick:            picker_draw()
	case .Command:         commands_draw()
	case .Normal, .Select: hints_draw()
	}
}

// A box with a border and a title, if there is room for that. Returns what is in it.
@(private="file")
box_draw :: proc "contextless" (r: Rect, title: string) -> Rect {
	for y in r.y ..< r.y + r.rows {
		line := cells_of(y, r.x, r.columns)
		for &cell, x in line {
			top, bottom, left, right := y == r.y, y == r.y + r.rows - 1, x == 0, x == len(line) - 1
			sign := ' '
			switch {
			case top && left:     sign = 0x250C
			case top && right:    sign = 0x2510
			case bottom && left:  sign = 0x2514
			case bottom && right: sign = 0x2518
			case top || bottom:   sign = 0x2500
			case left || right:   sign = 0x2502
			}
			cell = {sign, theme.BORDER_HI, theme.SURFACE, .None}
		}
		if y == r.y && len(title) + 4 <= len(line) {
			app.put(line, app.put(line, app.put(line, 1, " ", theme.FG), title, theme.ACCENT), " ", theme.FG)
		}
	}
	return {r.x + 1, r.y + 1, max(r.columns - 2, 0), max(r.rows - 2, 0)}
}

// -- The keys that can come next --

@(private="file")
Hint :: struct {
	key, about: string,
}

pending_text :: proc "contextless" (pending: Pending) -> string {
	switch pending {
	case .None, .To_Character: return ""
	case .Goto:     return "g"
	case .Match:    return "m"
	case .View:     return "z"
	case .Previous: return "["
	case .Next:     return "]"
	case .Space:    return "Space"
	case .Window:   return "Space w"
	case .Close:    return "Z"
	case .Replace:  return "r"
	case .Inside:   return "mi"
	case .Around:   return "ma"
	case .Surround: return "ms"
	case .Surround_Delete: return "md"
	case .Surround_Replace, .Surround_With: return "mr"
	}
	return ""
}

@(private="file")
hints_of :: proc "contextless" (pending: Pending) -> (title: string, hints: []Hint) {
	@(static, rodata) GOTO := [?]Hint {
		{"g", "first line, or line number"}, {"e", "last line"}, {"h", "start of the line"}, {"l", "end of the line"}, {"s", "first character"},
		{"t", "top of the view"}, {"c", "middle of the view"}, {"b", "bottom of the view"}, {".", "last change"}, {"a", "last file"},
		{"n", "next file"}, {"p", "file before"},
	}
	@(static, rodata) MATCH := [?]Hint {
		{"m", "matching bracket"}, {"s", "surround with"}, {"d", "delete surrounding"}, {"r", "replace surrounding"},
		{"i", "select inside"}, {"a", "select around"},
	}
	@(static, rodata) VIEW := [?]Hint {
		{"z", "cursor to the middle"}, {"t", "cursor to the top"}, {"b", "cursor to the bottom"}, {"j", "scroll down"}, {"k", "scroll up"},
	}
	@(static, rodata) PREVIOUS := [?]Hint{{"p", "paragraph before"}, {"f", "function before"}, {"g", "change before"}, {"Space", "empty line above"}}
	@(static, rodata) NEXT := [?]Hint{{"p", "next paragraph"}, {"f", "next function"}, {"g", "next change"}, {"Space", "empty line below"}}
	@(static, rodata) SPACE := [?]Hint {
		{"f", "find a file"}, {"b", "open files"}, {"/", "search in all files"}, {"s", "symbols of this file"}, {"w", "window"},
		{"c", "comment"}, {"y", "copy to the clipboard"}, {"p", "paste after"}, {"P", "paste before"}, {"R", "replace by the clipboard"},
	}
	@(static, rodata) WINDOW := [?]Hint {
		{"v", "split, side by side"}, {"s", "split, one above the other"}, {"h", "view on the left"}, {"j", "view below"}, {"k", "view above"},
		{"l", "view on the right"}, {"w", "next view"}, {"q", "close this view"}, {"o", "close all others"},
	}
	@(static, rodata) OBJECT := [?]Hint {
		{"w", "word"}, {"W", "word up to spaces"}, {"p", "paragraph"}, {"f", "function"}, {"g", "change"}, {"m", "nearest brackets"},
		{"( [ { <", "these brackets"}, {"\" ' `", "these quotes"},
	}
	@(static, rodata) PAIR := [?]Hint{{"( [ { <", "brackets"}, {"\" ' `", "quotes"}, {"m", "nearest brackets"}}
	@(static, rodata) CLOSE := [?]Hint{{"Z", "save and close"}, {"Q", "close without saving"}}
	switch pending {
	case .None, .To_Character, .Replace: return "", nil
	case .Goto:     return "Go to", GOTO[:]
	case .Match:    return "Match", MATCH[:]
	case .View:     return "View", VIEW[:]
	case .Previous: return "Previous", PREVIOUS[:]
	case .Next:     return "Next", NEXT[:]
	case .Space:    return "Space", SPACE[:]
	case .Window:   return "Window", WINDOW[:]
	case .Close:    return "Close", CLOSE[:]
	case .Inside:   return "Select inside", OBJECT[:]
	case .Around:   return "Select around", OBJECT[:]
	case .Surround, .Surround_With: return "Surround with", PAIR[:2]
	case .Surround_Delete:  return "Delete surrounding", PAIR[:]
	case .Surround_Replace: return "Replace surrounding", PAIR[:]
	}
	return "", nil
}

@(private="file")
hints_draw :: proc "contextless" () {
	title, hints := hints_of(g_pending)
	if len(hints) == 0 {
		return
	}
	key_columns, about_columns := 0, len(title) + 2
	for h in hints {
		key_columns = max(key_columns, len(h.key))
		about_columns = max(about_columns, len(h.about))
	}
	all := &app.g_grid
	room := all.rows - 3 // without the status and the border
	if room < 1 || all.columns < 10 {
		return
	}
	// In a low window they stand side by side, as a key that is not there would seem to do nothing.
	least := key_columns + 6
	across := 1
	for across * room < len(hints) && (across + 1) * least <= all.columns - 2 {
		across += 1
	}
	each := min(key_columns + about_columns + 4, (all.columns - 2) / across)
	rows := min((len(hints) + across - 1) / across, room)
	inside := box_draw({all.columns - each * across - 2, all.rows - 3 - rows, each * across + 2, rows + 2}, title)
	for h, i in hints[:min(len(hints), rows * across)] {
		line := cells_of(inside.y + i % rows, inside.x + i / rows * each, each)
		app.put(line, 1, h.key, theme.WARN)
		app.put(line[:max(len(line) - 1, 0)], key_columns + 3, h.about, theme.FG)
	}
}

// The commands that begin with what was typed, above it
@(private="file")
commands_draw :: proc "contextless" () {
	count, at, wide := 0, 0, 0
	for c in command_next(&at) {
		count += 1
		wide = max(wide, len(c.about))
	}
	all := &app.g_grid
	rows := min(count + 2, (all.rows - 1) * 2 / 3)
	if count == 0 || rows < 3 {
		return
	}
	inside := box_draw({0, all.rows - 1 - rows, min(wide + 12, all.columns), rows}, "Commands")
	chosen := command_completed()
	first := max(chosen - inside.rows + 1, 0)
	at = 0
	for i := 0; ; i += 1 {
		c := command_next(&at) or_break
		if i < first || i >= first + inside.rows {
			continue
		}
		line := cells_of(inside.y + i - first, inside.x, inside.columns)
		if i == chosen {
			row_mark(line)
		}
		app.put(line, 1, c.name, theme.ACCENT)
		app.put(line, 9, c.about, theme.FG)
	}
}

@(private="file")
row_mark :: proc "contextless" (line: []font.Cell) {
	for &cell in line {
		cell.ground = theme.SELECTED
	}
}

// -- Lists --

Picker_Place :: struct {
	box, list, preview: Rect,
}

picker_place :: proc "contextless" () -> (p: Picker_Place) {
	all := &app.g_grid
	margin := 2 if all.columns >= 60 && all.rows >= 16 else 0
	p.box = {margin * 2, margin / 2, max(all.columns - margin * 4, 1), max(all.rows - 1 - margin, 1)}
	inside := Rect{p.box.x + 1, p.box.y + 1, max(p.box.columns - 2, 0), max(p.box.rows - 2, 0)}
	p.list = {inside.x, inside.y + 2, inside.columns, max(inside.rows - 2, 0)} // what is typed, and a line below it
	if inside.columns >= 80 {
		p.list.columns = inside.columns / 2
		p.preview = {inside.x + p.list.columns + 1, inside.y, inside.columns - p.list.columns - 1, inside.rows}
	}
	return
}

@(private="file")
picker_draw :: proc "contextless" () {
	@(static, rodata) TITLES := [Pick_Kind]string{.Files = "Files", .Buffers = "Open files", .Contents = "Search in all files", .Symbols = "Symbols"}
	p := &g_pick
	place := picker_place()
	inside := box_draw(place.box, TITLES[p.kind])
	list := place.list
	line := cells_of(inside.y, inside.x, list.columns)
	buffer: [64]u8
	about := p.trouble
	if about == "" {
		more := "+" if p.is_cut else "..." if p.is_walking || p.is_looking else ""
		all := p.file_count if p.kind == .Files else p.hit_count
		about = fmt.bprintf(buffer[:], "%i%s", p.shown_count, more) if p.kind == .Contents else fmt.bprintf(buffer[:], "%i/%i%s", p.shown_count, all, more)
	}
	typed := string(g_prompt[:g_prompt_count])
	room := len(line) - len(about) - 4
	for len(typed) > 0 && len(typed) > max(room, 4) {
		typed = typed[1:]
	}
	x := app.put(line, 1, typed, theme.FG_HI)
	if x < len(line) {
		line[x].cursor, line[x].color = .Bar, theme.FG_HI
	}
	if room > len(typed) {
		app.put(line, len(line) - len(about) - 1, about, theme.WARN if p.trouble != "" else theme.MUTED_HI)
	}
	if inside.rows > 1 {
		for &cell in cells_of(inside.y + 1, inside.x, list.columns) {
			cell.character = 0x2500
		}
	}
	p.top = clamp(p.top, p.picked - list.rows + 1, p.picked)
	p.top = max(min(p.top, p.shown_count - list.rows), 0)
	for row := 0; row < list.rows; {
		cells := cells_of(list.y + row, list.x, list.columns)
		text, is_picked := picker_row(&row) or_break
		if is_picked {
			row_mark(cells)
		}
		name_draw(cells, text, p.kind)
	}
	if place.preview.columns > 0 {
		for y in 0 ..< place.preview.rows {
			for &cell in cells_of(place.preview.y + y, place.preview.x - 1, 1) {
				cell.character = 0x2502
			}
		}
		preview_draw(place.preview)
	}
}

// The folders of a path are less bright than the name. If there is no room, its end is what is on show.
@(private="file")
name_draw :: proc "contextless" (cells: []font.Cell, text: string, kind: Pick_Kind) {
	name, rest := text, ""
	if kind == .Contents {
		for i in 0 ..< len(text) - 1 {
			if text[i] == ' ' && text[i + 1] == ' ' {
				name, rest = text[:i], text[i + 2:]
				break
			}
		}
	}
	if kind == .Symbols {
		app.put(cells, 1, name, theme.FG)
		return
	}
	room := max(len(cells) - 2, 1)
	if kind == .Contents {
		room = max(room / 2, 1)
	}
	if len(name) > room {
		name = name[len(name) - room:]
		for len(name) > 0 && name[0] & 0xC0 == 0x80 {
			name = name[1:]
		}
	}
	slash := 0
	for i in 0 ..< len(name) {
		slash = i + 1 if name[i] == '/' else slash
	}
	x := app.put(cells, 1, name[:slash], theme.MUTED_HI)
	x = app.put(cells, x, name[slash:], theme.FG)
	x += 2
	for c in rest {
		if x < len(cells) {
			cells[x].character, cells[x].color = c if c >= ' ' else ' ', theme.MUTED_HI
		}
		x += 1
	}
}

@(private="file")
preview_draw :: proc "contextless" (r: Rect) {
	preview, ok := picker_preview()
	if !ok || r.rows < 1 {
		return
	}
	text := preview.text
	if len(text) == 0 {
		app.put(cells_of(r.y, r.x, r.columns), 1, "Nothing to show", theme.MUTED)
		return
	}
	// The line that it is about is a third of the way down.
	start := preview.at
	for start > 0 && text[start - 1] != '\n' {
		start -= 1
	}
	here := start
	for _ in 0 ..< r.rows / 3 {
		if start == 0 {
			break
		}
		start -= 1
		for start > 0 && text[start - 1] != '\n' {
			start -= 1
		}
	}
	lexer := Lexer{text = text, language = preview.language}
	at, row := 0, 0
	for at < len(text) && row < r.rows {
		lexer_line(&lexer, at)
		end := at
		for end < len(text) && text[end] != '\n' {
			end += 1
		}
		if at >= start {
			cells := cells_of(r.y + row, r.x, r.columns)
			if at == here && g_pick.kind != .Files {
				row_mark(cells)
			}
			column := 1
			for i := at; i < end && column < len(cells); {
				c, bytes := fmt.utf8_read(text[i:end])
				if bytes == 0 {
					c, bytes = 0xFFFD, 1
				}
				if c != '\t' {
					cells[column].character = c if c >= ' ' && c != 0x7F else 0xB7
					cells[column].color = lexer_color(&lexer, i)
				}
				column = column_after(column - 1, c) + 1
				i += bytes
			}
			row += 1
		}
		lexer_finish(&lexer)
		at = end + 1
	}
}