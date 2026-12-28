package edit

import "lib:ipc"
import "lib:ui/keys"

// What the keys do in normal and select mode.

// What was pressed first, of two keys that belong together
Pending :: enum u8 {
	None,
	Goto, // g
	Match, // m
	View, // z
	Previous, // [
	Next, // ]
	Space,
	Window, // Space w
	Close, // Z
	To_Character, // f, t, F and T, which is g_pending_key
	Replace, // r
	Inside, // m i
	Around, // m a
	Surround, // m s
	Surround_Delete, // m d
	Surround_Replace, // m r
	Surround_With, // m r and what is there, which is g_pending_key
}

normal_key :: proc "contextless" (pressed: keys.Key, times: int) {
	if cursors_move(pressed, times) {
		return
	}
	switch pressed {
	case keys.CONTROL | 'd', keys.PAGE_DOWN: page_move(times, half = pressed != keys.PAGE_DOWN)
	case keys.CONTROL | 'u', keys.PAGE_UP:   page_move(-times, half = pressed != keys.PAGE_UP)
	case keys.CONTROL | 'f':                 page_move(times, half = false)
	case keys.CONTROL | 'b':                 page_move(-times, half = false)
	case keys.CONTROL | 'o':                 jump_go(-1)
	case keys.CONTROL | 'i':                 jump_go(1)
	case '%':
		r := range_of(0, g.count)
		selection_set(r.anchor, r.head)
	case 'g':      g_pending = .Goto
	case 'm':      g_pending = .Match
	case 'z':      g_pending = .View
	case '[':      g_pending = .Previous
	case ']':      g_pending = .Next
	case ' ':      g_pending = .Space
	case 'Z':      g_pending = .Close
	case 'r':      g_pending = .Replace
	case 'f', 't', 'F', 'T':
		g_pending, g_pending_key = .To_Character, pressed
	case keys.ALT | '.': characters_find(g_last_find.how, g_last_find.key, times)
	case 'G':
		jump_note()
		cursor_go(line_move(0, g_times - 1) if g_times > 0 else line_start(g.count))
	case 'v': g_mode = .Normal if g_mode == .Select else .Select
	case keys.ESCAPE: g_mode, g_marking = .Normal, false
	case 'i':     insert_begin(.Before)
	case 'a':     insert_begin(.After)
	case 'I':     insert_begin(.Line_Start)
	case 'A':     insert_begin(.Line_End)
	case 'o':     lines_open(above = false)
	case 'O':     lines_open(above = true)
	case 'y':
		_ = yank()
		g_mode = .Normal
	case 'd':     selections_delete(yanks = true)
	case 'c':     selections_change(yanks = true)
	case keys.ALT | 'd': selections_delete(yanks = false)
	case keys.ALT | 'c': selections_change(yanks = false)
	case 'p':     paste(yanked(), .After, times)
	case 'P':     paste(yanked(), .Before, times)
	case 'R':     paste(yanked(), .Replace, times)
	case 'J':     lines_join()
	case '>':     lines_indent(times)
	case '<':     lines_indent(-times)
	case '`':     case_change(.Lower)
	case keys.ALT | '`': case_change(.Upper)
	case '~':     case_change(.Switch)
	case '&':     ranges_align()
	case keys.CONTROL | 'c': comment_change()
	case 'u', 'U':
		for i in 0 ..< min(times, 10_000) {
			if !(undo() if pressed == 'u' else redo()) {
				if i == 0 {
					status_set("There is nothing older" if pressed == 'u' else "There is nothing newer")
				}
				break
			}
		}
		g_mode = .Normal
	case '.':     insertion_repeat()
	case 'C':     ranges_repeat(up = false, times = times)
	case keys.ALT | 'C': ranges_repeat(up = true, times = times)
	case 's':     prompt_begin(.Narrow)
	case 'S':     prompt_begin(.Split)
	case 'K':     prompt_begin(.Keep)
	case keys.ALT | 'K': prompt_begin(.Drop)
	case keys.ALT | 's': ranges_split_lines()
	case ',':     range_primary_only()
	case keys.ALT | ',': range_primary_remove()
	case '(':     primary_rotate(-times)
	case ')':     primary_rotate(times)
	case keys.ALT | '(': contents_rotate(back = true)
	case keys.ALT | ')': contents_rotate(back = false)
	case 'n':     search_again(forward = true, times = times)
	case 'N':     search_again(forward = false, times = times)
	case '*':     search_selected()
	case '/', '?': prompt_begin(.Search)
	case ':':     prompt_begin(.Command)
	}
}

pending_key :: proc "contextless" (pending: Pending, pressed: keys.Key, times: int) {
	if pressed == keys.ESCAPE {
		return
	}
	switch pending {
	case .None:
	case .Goto:     goto_key(pressed)
	case .View:     view_key(pressed, times)
	case .Previous: go_beside(pressed, false, times)
	case .Next:     go_beside(pressed, true, times)
	case .Space:    space_key(pressed)
	case .Window:   window_key(pressed)
	case .Close:
		switch pressed {
		case 'Z':
			if save() {
				close(discard = false)
			}
		case 'Q': close(discard = true)
		}
	case .To_Character: characters_find(g_pending_key, pressed, times)
	case .Replace:      characters_replace(pressed)
	case .Match:
		switch pressed {
		case 'm': brackets_go()
		case 'i': g_pending = .Inside
		case 'a': g_pending = .Around
		case 's': g_pending = .Surround
		case 'd': g_pending = .Surround_Delete
		case 'r': g_pending = .Surround_Replace
		}
	case .Inside:   objects_select(pressed, around = false, times = times)
	case .Around:   objects_select(pressed, around = true, times = times)
	case .Surround: surround_add(pressed)
	case .Surround_Delete: surround_change(pressed, 0, times)
	case .Surround_Replace:
		g_pending, g_pending_key = .Surround_With, pressed
	case .Surround_With: surround_change(g_pending_key, pressed, times)
	}
}

page_move :: proc "contextless" (times: int, half: bool) {
	rows := max(v.rect.rows / 2 if half else v.rect.rows - 2, 1)
	v.top = row_move(row_start(v.top), times * rows)
	cursors_move('j' if times > 0 else 'k', abs(times) * rows)
}

goto_key :: proc "contextless" (pressed: keys.Key) {
	switch pressed {
	case 'g':
		jump_note()
		cursor_go(line_move(0, g_times - 1))
	case 'e':
		jump_note()
		cursor_go(line_start(max(g.count - 1, 0)))
	case 'h': cursors_to(line_start)
	case 'l': cursors_to(line_last)
	case 's': cursors_to(text_start)
	case 't', 'c', 'b': // of what is on show
		rows := v.rect.rows - 1
		cursor_go(text_start(row_move(row_start(v.top), 0 if pressed == 't' else rows / 2 if pressed == 'c' else rows)))
		v.loose = true
	case '.':
		jump_note()
		cursor_go(g.last_change)
	case 'n': tab_show((g_tab + 1) % g_tab_count)
	case 'p': tab_show((g_tab + g_tab_count - 1) % g_tab_count)
	case 'a':
		if g_last_shown != nil && g_last_shown.used {
			buffer_show(g_last_shown)
		} else {
			status_set("There was no other file")
		}
	}
}

view_key :: proc "contextless" (pressed: keys.Key, times: int) {
	row := row_start(primary().head)
	rows := v.rect.rows - 1
	v.loose = true
	switch pressed {
	case 'z', 'c':       v.top = row_move(row, -rows / 2)
	case 't':            v.top = row_move(row, -min(MARGIN, rows / 2))
	case 'b':            v.top = row_move(row, min(MARGIN, rows / 2) - rows)
	case 'j', keys.DOWN: rows_scroll(times)
	case 'k', keys.UP:   rows_scroll(-times)
	}
}

window_key :: proc "contextless" (pressed: keys.Key) {
	switch pressed {
	case 'v': view_split(beside = true)
	case 's': view_split(beside = false)
	case 'h', keys.LEFT:  view_go('h')
	case 'j', keys.DOWN:  view_go('j')
	case 'k', keys.UP:    view_go('k')
	case 'l', keys.RIGHT: view_go('l')
	case 'w': view_next()
	case 'q':
		if !view_close() {
			status_set("This is the only view: ':q' closes the file")
		}
	case 'o':
		for g_view_count > 1 {
			keep := v
			view_next()
			view_close()
			view_focus(keep)
		}
	}
}

space_key :: proc "contextless" (pressed: keys.Key) {
	switch pressed {
	case 'f': picker_open(.Files)
	case 'b': picker_open(.Buffers)
	case '/': picker_open(.Contents)
	case 's': picker_open(.Symbols)
	case 'w': g_pending = .Window
	case 'c': comment_change()
	case 'y': clipboard_put()
	case 'p', 'P', 'R':
		g_paste = .After if pressed == 'p' else .Before if pressed == 'P' else .Replace
		ipc.clip_request()
	}
}

// To the next of something, or the one before.
@(private="file")
go_beside :: proc "contextless" (pressed: keys.Key, forward: bool, times: int) {
	switch pressed {
	case ' ': // empty lines
		edit_begin()
		for r in ranges() {
			from, to := span(r)
			at := min(line_end(max(previous(to), from)) + 1, g.count) if forward else line_start(from)
			if at < g_edit.last || g_edit.count > 0 && at == g_edit.last {
				continue
			}
			edit_open(at, at)
			for _ in 0 ..< min(times, 1000) {
				edit_put("\n")
			}
		}
		g.group += 1
		edit_end()
	case 'p':
		p := patience()
		for &r in ranges() {
			from := r.head
			if forward && paragraph_go(from, true) == next(from) { // from its last character, on to the one below
				from = next(from)
			}
			at := from
			for _ in 0 ..< min(times, g.count + 1) {
				at = paragraph_go(at, forward)
			}
			range_reach(&r, from, previous(at) if forward && at > from else at)
			if is_late(&p, 1) {
				break
			}
		}
		selections_fix(selections())
	case 'f', 'g':
		at := primary().head
		from, to: int
		found: bool
		for _ in 0 ..< times {
			beside := function_beside if pressed == 'f' else hunk_beside
			a, b, ok := beside(at, forward)
			if !ok {
				break
			}
			at, from, to, found = a, a, b, true
		}
		if !found {
			status_set("There are no more functions" if pressed == 'f' else "There are no more changes")
			return
		}
		jump_note()
		r := range_of(from, to, back = true)
		selection_set(r.anchor if g_mode != .Select else primary().anchor, r.head)
	}
}