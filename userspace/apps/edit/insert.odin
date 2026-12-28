package edit

import "lib:strings"
import "lib:ui/keys"

// Typing, at all cursors at once.

Insert_Place :: enum u8 {
	Before, // what is selected
	After,
	Line_Start,
	Line_End,
}

insert_begin :: proc "contextless" (place: Insert_Place) {
	for &r in ranges() {
		from, to := span(r)
		switch place {
		case .Before:     r = {to, from, -1}
		case .After:      r = {from, to, -1}
		case .Line_Start: r = gap(text_start(r.head))
		case .Line_End:   r = gap(line_end(r.head))
		}
	}
	g_mode, g_typed = .Insert, false
	g.group += 1
	selections_fix(selections())
}

// A cursor of insert mode without a selection
gap :: proc "contextless" (at: int) -> Range {
	return {at, at, -1}
}

/*
For an edit of insert mode: puts `with` in the place of what is from `from` to `to`, which touches the cursor of `r`,
and has the cursor behind it. What is selected on the other side of the cursor stays selected.
*/
@(private="file")
gap_edit :: proc "contextless" (index: int, r: Range, from, to: int, with: ..string) {
	from, to := from, to
	from = max(from, g_edit.last)
	to = max(to, from)
	before := g_edit.delta
	if to > from || len(with) > 0 {
		edit_open(from, to)
	}
	for part in with {
		edit_put(part)
	}
	head := to + g_edit.delta
	anchor := head
	if r.anchor != r.head && r.anchor <= from {
		anchor = r.anchor + before
	} else if r.anchor != r.head && r.anchor >= to {
		anchor = r.anchor + g_edit.delta
	}
	fresh_add({anchor, head, -1}, is_primary(index))
}

// What typing takes the place of: nothing, or what is selected if there are no modes.
@(private="file")
typed_over :: proc "contextless" (r: Range) -> (from, to: int) {
	if g_classic {
		return span(r)
	}
	return r.head, r.head
}

// Puts text at all cursors, in the place of what is selected if there are no modes.
insert_text :: proc "contextless" (text: string) -> bool {
	edit_begin()
	for r, i in ranges() {
		from, to := typed_over(r)
		gap_edit(i, r, from, to, text)
	}
	return edit_end()
}

insert_key :: proc "contextless" (pressed: keys.Key) {
	character := pressed
	if character == '\n' || character == '\t' || character >= ' ' && character <= '~' {
		character_insert(u8(character))
		return
	}
	shift := pressed & keys.SHIFT != 0
	to := pressed &~ keys.SHIFT
	switch to {
	case keys.LEFT, keys.RIGHT, keys.UP, keys.DOWN, keys.HOME, keys.END, keys.PAGE_UP, keys.PAGE_DOWN,
	     keys.CONTROL | keys.LEFT, keys.CONTROL | keys.RIGHT, keys.CONTROL | keys.HOME, keys.CONTROL | keys.END:
		cursors_step(to, shift)
		return
	}
	switch pressed {
	case keys.ESCAPE:
		if g_classic {
			range_primary_only()
			primary().anchor = primary().head
			g_marking = false
			return
		}
		mode_set(.Normal)
		g.group += 1
	case keys.BACKSPACE, keys.CONTROL | keys.BACKSPACE, keys.ALT | keys.BACKSPACE, keys.DELETE, keys.CONTROL | keys.DELETE:
		characters_delete(pressed)
	case keys.CONTROL | 'a':
		if g_classic {
			selection_set(0, g.count)
		}
	case keys.CONTROL | 'c', keys.CONTROL | 'x':
		if g_classic {
			clipboard_put()
			if pressed == keys.CONTROL | 'x' {
				g.group += 1
				insert_text("")
				g.group += 1
			}
		}
	}
}

// The keys that move, with text to type at: cursors are between characters.
@(private="file")
cursors_step :: proc "contextless" (pressed: keys.Key, extends: bool) {
	g.group += 1
	g_typed = false
	mode := g_mode
	g_mode = .Select // so that anchors stay
	switch pressed {
	case keys.CONTROL | keys.LEFT:
		for &r in ranges() {
			range_move(&r, word_start(previous(r.head), long = false))
		}
	case keys.CONTROL | keys.RIGHT:
		for &r in ranges() {
			at := r.head
			for kind := class(at); at < g.count && class(at) == kind; {
				at = next(at)
			}
			for at < g.count && class(at) == .Space {
				at = next(at)
			}
			range_move(&r, at)
		}
	case keys.CONTROL | keys.HOME, keys.CONTROL | keys.END:
		range_primary_only()
		range_move(primary(), 0 if pressed == keys.CONTROL | keys.HOME else g.count)
	case keys.PAGE_UP, keys.PAGE_DOWN: page_move(1 if pressed == keys.PAGE_DOWN else -1, half = false)
	case keys.LEFT, keys.RIGHT:
		for &r in ranges() {
			switch {
			case g_classic && !extends && r.anchor != r.head: // to that end of what was selected
				range_move(&r, min(r.anchor, r.head) if pressed == keys.LEFT else max(r.anchor, r.head))
			case: range_move(&r, previous(r.head) if pressed == keys.LEFT else next(r.head))
			}
		}
	case:
		for &r in ranges() { // without joining any before their anchors have moved
			switch pressed {
			case keys.UP:   range_rows(&r, -1)
			case keys.DOWN: range_rows(&r, 1)
			case keys.HOME: range_move(&r, line_start(r.head))
			case keys.END:  range_move(&r, line_end(r.head))
			}
		}
	}
	g_mode = mode
	if !extends {
		for &r in ranges() {
			r.anchor = r.head
		}
	}
	selections_fix(selections())
}

@(private="file")
characters_delete :: proc "contextless" (pressed: keys.Key) {
	g_typed = true
	edit_begin()
	for r, i in ranges() {
		from, to := r.head, r.head
		switch {
		case g_classic && r.anchor != r.head: from, to = span(r)
		case pressed == keys.BACKSPACE:
			from = previous(r.head)
			if start := line_start(from); g.indent > 0 && from >= start && text_start(from) >= r.head { // one step of indentation
				for from > start && (column_of(from)) % g.indent != 0 && g.text[from - 1] == ' ' && g.text[from] == ' ' {
					from -= 1
				}
			}
		case pressed == keys.DELETE:                    to = next(r.head)
		case pressed == keys.CONTROL | keys.DELETE:
			for kind := class(to); to < g.count && class(to) == kind; {
				to = next(to)
			}
		case: from = word_start(previous(r.head), long = false)
		}
		gap_edit(i, r, from, to)
	}
	edit_end()
}

@(private="file")
character_insert :: proc "contextless" (c: u8) {
	c := c
	if c == '\n' {
		g.group += 1 if g_typed else 0
		lines_break()
		return
	}
	if g_typed && class_of(rune(c)) == .Word && class(previous(primary().head)) != .Word {
		g.group += 1 // each word is undone by itself
	}
	g_typed = true
	if c == '\t' && g.indent > 0 {
		edit_begin()
		for r, i in ranges() {
			from, to := typed_over(r)
			step := g.indent - column_of(from) % g.indent
			gap_edit(i, r, from, to, g_spaces[:step])
		}
		edit_end()
		return
	}
	insert_text(string(([^]u8)(&c)[:1]))
	if c == ')' || c == ']' || c == '}' {
		brackets_place()
	}
}

INDENT_MOST :: 16 // our choice: spaces

@(rodata)
g_spaces := "                " // as many as that

// One step of indentation, as this text has it
indent_text :: proc "contextless" () -> string {
	return g_spaces[:g.indent] if g.indent > 0 else "\t"
}

// A line feed at each cursor, and the indentation of its line; one more behind an opening bracket.
@(private="file")
lines_break :: proc "contextless" () {
	edit_begin()
	for r, i in ranges() {
		from, to := typed_over(r)
		start := line_start(from)
		indent := string(g.text[start:min(text_start(from), from)])
		opened := is_opened(start, from)
		closed := opened && to < g.count && strings.contains_byte(")]}", g.text[to])
		switch {
		case closed: // a line of its own between the two, and the closing one below
			edit_open(from, to)
			edit_put("\n")
			edit_put(indent)
			edit_put(indent_text())
			head := to + g_edit.delta
			edit_put("\n")
			edit_put(indent)
			fresh_add(gap(head), is_primary(i))
		case opened: gap_edit(i, gap(r.head), from, to, "\n", indent, indent_text())
		case:        gap_edit(i, gap(r.head), from, to, "\n", indent)
		}
	}
	edit_end()
}

// Whether what is in the line up to a place ends with a bracket that opens.
@(private="file")
is_opened :: proc "contextless" (start, at: int) -> bool {
	last := at - 1
	for last > start && class(last) == .Space {
		last -= 1
	}
	return last >= start && strings.contains_byte("([{", g.text[last])
}

// Begins new lines above or below those with a cursor.
lines_open :: proc "contextless" (above: bool) {
	g.group += 1
	edit_begin()
	last := -1
	for r, i in ranges() {
		from, to := span(r)
		like := line_start(from) if above else line_start(max(previous(to), from))
		at := like if above else line_end(like)
		if at == last { // two in one line
			if is_primary(i) {
				g_edit.fresh.primary = max(g_edit.fresh.count - 1, 0)
			}
			continue
		}
		last = at
		indent := string(g.text[like:text_start(like)])
		edit_open(at, at)
		if above {
			edit_put(indent)
			fresh_add(gap(at + g_edit.delta), is_primary(i))
			edit_put("\n")
		} else {
			edit_put("\n")
			edit_put(indent)
			if is_opened(like, at) {
				edit_put(indent_text())
			}
			fresh_add(gap(at + g_edit.delta), is_primary(i))
		}
	}
	g_mode, g_typed = .Insert, false
	edit_end()
}

// Each closing bracket before a cursor, if it is the first in its line, goes below the start of the line with the
// opening one.
@(private="file")
brackets_place :: proc "contextless" () {
	edit_begin()
	p := patience()
	moved := false
	for r, i in ranges() {
		at, before := r.head - 1, g_edit.delta
		if at >= 0 && at >= g_edit.last && !is_late(&p, 1) {
			start := line_start(at)
			if other := bracket_find(at); other >= 0 && other < start && text_start(at) == at {
				like := line_start(other)
				indent := string(g.text[like:min(text_start(other), other)])
				if indent != string(g.text[start:at]) {
					edit_add(start, at, indent)
					moved = true
				}
			}
		}
		fresh_add({r.anchor + (g_edit.delta if r.anchor >= r.head else before), r.head + g_edit.delta, -1}, is_primary(i))
	}
	if moved {
		edit_end()
	}
}