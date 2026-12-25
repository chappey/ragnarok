/*
A text editor that works as Helix does: select first, then act, with as many cursors as wanted. It edits the files
that it was given, each in a tab, and can reach nothing else. Services 8
*/
package edit

import "base:intrinsics"
import "lib:app"
import "lib:ipc"
import "lib:keys"
import "lib:settings"

Mode :: enum u8 {
	Normal,
	Insert,
	Select, // moving extends the selection
	Command, // typing after ':'
	Search, // typing after '/'
	Line, // typing the number of a line
	Open, // typing a path
	Find, // typing what to replace
	With, // typing what to put in its place
	Narrow, // typing what to select in the selections
	Split, // typing what they are split at
	Keep, // typing what those have in them that stay
	Drop, // typing what those have in them that do not
	Ask, // whether to replace the match that is selected
	Pick, // one of a list
}

g_mode: Mode
g_classic: bool // no modes: typing always types, and Shift with an arrow selects
g_typing: keys.State

g_typed: bool // something, since insert mode began or the cursor moved in it
g_pending: Pending // what the next key completes
g_pending_key: keys.Key // the key before it, if that makes a difference
g_times: int // the number that was typed before a key, or 0

g_message: string // on the last line until the next key
g_dirty := true
g_last_width, g_last_height, g_last_text: u32

g_mouse: struct {
	is_down: bool,
	clicks:  int, // one behind the other at one place
	last_us: u64,
	x, y:    i16,
}

// The keys of the last insertion, for '.', and those since the last key that began something
g_repeat: struct {
	keys, new:             [512]keys.Key,
	count, new_count:      int, // -1: there were too many
	times, new_times:      int,
	is_open, is_repeating: bool,
}

g_paste: Paste // where what was asked for comes from the clipboard

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "edit")
	ipc.drop_accept(.Writes)
	views_open()
	tabs_open()
	for {
		ipc.wake_wait(editor_step())
	}
}

// Does all that there is to do, and returns when it has to go on at the latest; 0 if something has to happen first.
editor_step :: proc "contextless" () -> (deadline_us: u64) {
	g_dirty |= settings.follow(&g_typing)
	for event in ipc.event_pop(&ipc.g_window.events) {
		handle(event)
	}
	disk_follow()
	if pressed := keys.take_repeat(&g_typing, ipc.now_us()); pressed != 0 {
		key(pressed)
	}
	deadline_us = g_typing.repeat_us
	sooner :: proc "contextless" (a, b: u64) -> u64 {
		return b if a == 0 else a if b == 0 else min(a, b)
	}
	deadline_us = sooner(deadline_us, picker_step())
	w := ipc.g_window.width
	h := ipc.g_window.height
	ts := ipc.g_window.text_size
	msg := ipc.g_start.messages.popped != intrinsics.atomic_load(&ipc.g_start.messages.pushed)
	now := ipc.now_us()
	if g_dirty || msg || ipc.shown_is_asked() || w != g_last_width || h != g_last_height || ts != g_last_text || g_marks_due_us != 0 && now >= g_marks_due_us {
		g_dirty, g_last_width, g_last_height, g_last_text, g_marks_due_us = false, w, h, ts, 0
		view_draw()
	}
	return sooner(deadline_us, g_marks_due_us)
}

status_set :: proc "contextless" (message: string) {
	g_message = message
}

handle :: proc "contextless" (event: ipc.Event) {
	#partial switch event.kind {
	case .Key:
		if pressed := keys.take(&g_typing, event.code, event.down, ipc.now_us()); pressed != 0 {
			key(pressed)
		}
	case .Focus: keys.locks_set(&g_typing, event.code)
	case .Blur:
		keys.release(&g_typing)
		g_mouse.is_down = false
	case .Close: tabs_close()
	case .Button:
		if g_mode == .Pick {
			picker_click(event)
		} else if tab := bar_place(int(event.x), int(event.y)); tab >= 0 && event.down && event.code <= 3 {
			tab_show(tab)
			if event.code != 1 { // the wheel or the right one
				tab_close(discard = false)
			}
		} else if event.code == 1 {
			g_mouse.is_down = event.down
			if event.down {
				click(event)
			}
		}
	case .Motion:
		if g_mouse.is_down && (event.x != g_mouse.x || event.y != g_mouse.y) {
			drag(event)
		}
	case .Wheel:
		if g_mode == .Pick {
			picker_move(-3 * int(event.y))
		} else {
			view_scroll(event, -3 * int(event.y))
		}
		g_dirty = true
	case .Drop:   files_drop()
	case .Chosen: chosen_take()
	case .Paste:
		text := string(ipc.clip_pasted())
		if g_mode in PROMPTS || g_mode == .Pick {
			for i in 0 ..< len(text) {
				if text[i] >= ' ' && text[i] != 0x7F {
					prompt_put(text[i])
				}
			}
			prompt_changed()
		} else if are_gaps() {
			g.group += 1
			insert_text(text)
			g.group += 1
			g_typed = false
		} else if g_mode != .Ask {
			paste({text = text}, g_paste, 1)
		}
		g_paste = .After
		g_dirty = true
	}
}

// -- The mouse --

CLICKS_US :: 400_000 // our choice: between two that belong together

@(private="file")
click :: proc "contextless" (event: ipc.Event) {
	column, row := app.cell_at(event)
	if view := view_at(column, row); view != nil && view != v {
		view_focus(view)
	}
	if !are_gaps() && g_mode != .Select || g_mode in PROMPTS || g_mode == .Ask {
		prompt_leave()
		mode_rest()
	}
	now, m := ipc.now_us(), &g_mouse
	again := now - m.last_us < CLICKS_US && event.x == m.x && event.y == m.y
	m.clicks = m.clicks % 3 + 1 if again else 1
	m.last_us, m.x, m.y = now, event.x, event.y
	g_typed, g_dirty, v.loose = false, true, true
	g_message = ""
	g_pending, g_times = .None, 0
	at := view_place(column, row)
	adds := g_typing.modifiers & (keys.CONTROL_BITS | ALT_BITS) != 0
	switch {
	case adds:
		s := selections()
		for r, i in ranges() { // one that is there already goes
			if s.count > 1 && at >= min(r.anchor, r.head) && at <= max(r.anchor, r.head) && (r.head == at || !are_gaps()) {
				s.primary = i
				range_primary_remove()
				return
			}
		}
		if s.count == len(s.ranges) {
			status_set("There are 4096 cursors, and that is the most")
			return
		}
		s.ranges[s.count], s.primary = {at, at, -1}, s.count
		s.count += 1
		selections_fix(s)
	case g_typing.modifiers & keys.SHIFT_BITS != 0:
		primary().head, primary().column = at, -1
		selections_fix(selections())
	case m.clicks == 2:
		if from, to, ok := object_word(at, long = false); ok {
			r := range_of(from, to)
			selection_set(r.anchor, r.head)
		}
	case m.clicks == 3:
		r := range_of(line_start(at), min(line_end(at) + 1, g.count))
		selection_set(r.anchor, r.head)
	case: selection_set(at, at)
	}
}

ALT_BITS :: 0x44 // both of them in keys.State.modifiers. HID Usage Tables 1.7, 10

@(private="file")
drag :: proc "contextless" (event: ipc.Event) {
	column, row := app.cell_at(event)
	if row < v.rect.y || int(event.y) < app.g_grid.padding {
		v.top = row_move(row_start(v.top), -1)
	} else if row >= v.rect.y + v.rect.rows {
		v.top = row_move(row_start(v.top), 1)
	}
	r := primary()
	r.head, r.column = view_place(column, row), -1
	v.loose, g_dirty = true, true
	selections_fix(selections())
}

// -- Modes --

// Goes to another mode. The ranges of insert mode become those of the others.
mode_set :: proc "contextless" (mode: Mode) {
	closes := are_gaps()
	g_mode = mode
	if closes && !are_gaps() {
		for &r in ranges() {
			r = range_closed(r)
		}
		selections_fix(selections())
	}
}

// The mode when nothing special goes on
mode_rest :: proc "contextless" () {
	mode_set(.Insert if g_classic else .Normal)
}

// Without modes a text that comes on show is typed into.
insert_when_classic :: proc "contextless" () {
	if g_classic {
		for &r in ranges() {
			r.anchor = r.head
		}
		selections_fix(selections())
		g_mode, g_typed = .Insert, false
	}
}

key :: proc "contextless" (pressed: keys.Key) {
	g_dirty = true
	g_message = ""
	v.loose = false
	if g_mode == .Pick {
		picker_key(pressed)
		return
	}
	if control_key(pressed) {
		g_pending, g_times = .None, 0
		return
	}
	repeat_note(pressed)
	#partial switch g_mode {
	case .Insert: insert_key(pressed)
	case .Ask:    ask_key(pressed)
	case .Normal, .Select:
		pending := g_pending
		g_pending = .None
		if pending == .None && (pressed >= '1' && pressed <= '9' || pressed == '0' && g_times > 0) {
			g_times = min(g_times * 10 + int(pressed - '0'), TEXT_MOST)
			return
		}
		if pending == .None {
			normal_key(pressed, max(g_times, 1))
		} else {
			pending_key(pending, pressed, max(g_times, 1))
		}
		if g_pending == .None {
			g_times = 0
		}
	case: prompt_key(pressed)
	}
	repeat_end()
}

// The keys that do the same in every mode.
control_key :: proc "contextless" (pressed: keys.Key) -> bool {
	shift := g_typing.modifiers & keys.SHIFT_BITS != 0
	if pressed & keys.CONTROL != 0 && pressed != keys.CONTROL | 'v' && pressed != keys.CONTROL | 'u' && (g_mode in PROMPTS || g_mode == .Ask) {
		prompt_leave()
		mode_rest()
	}
	switch pressed {
	case keys.CONTROL | keys.TAB: tab_show((g_tab + (g_tab_count - 1 if shift else 1)) % g_tab_count)
	case keys.CONTROL | 't':
		if has_folder() {
			prompt_begin(.Open)
		} else {
			choose_open()
		}
	case keys.CONTROL | 'o':
		if !shift {
			return false
		}
		choose_open()
	case keys.CONTROL | 'w': tab_close(discard = false)
	case keys.CONTROL | 's':
		if shift {
			choose_save()
		} else {
			save()
		}
	case keys.CONTROL | 'q': tabs_close()
	case keys.CONTROL | 'g': prompt_begin(.Line)
	case keys.CONTROL | 'h': prompt_begin(.Find)
	case keys.CONTROL | 'z': undo_key(again = shift)
	case keys.CONTROL | 'y': undo_key(again = true)
	case keys.CONTROL | 'v':
		if g_mode not_in PROMPTS && !are_gaps() {
			g_paste = .After
		}
		ipc.clip_request()
	case keys.CONTROL | '/': comment_change()
	case keys.CONTROL | 'e':
		if !g_classic {
			return false
		}
		prompt_begin(.Command)
	case keys.CONTROL | 'd':
		if !shift {
			return false
		}
		lines_repeat()
	case: return false
	}
	return true
}

// Undo in insert mode stays there.
undo_key :: proc "contextless" (again: bool) {
	g_typed = false
	if !(redo() if again else undo()) {
		status_set("There is nothing newer" if again else "There is nothing older")
	}
}

// -- Doing the last insertion again --

@(private="file")
repeat_note :: proc "contextless" (pressed: keys.Key) {
	r := &g_repeat
	if r.is_repeating || g_classic {
		return
	}
	if g_mode != .Insert && g_pending == .None {
		if (g_mode == .Normal || g_mode == .Select) && !(pressed >= '0' && pressed <= '9') {
			r.new_count, r.new_times = 0, g_times
		} else {
			return
		}
	}
	if r.new_count == len(r.new) {
		r.new_count = -1
	}
	if r.new_count >= 0 {
		r.new[r.new_count] = pressed
		r.new_count += 1
	}
}

@(private="file")
repeat_end :: proc "contextless" () {
	r := &g_repeat
	if r.is_repeating {
		return
	}
	if r.is_open && g_mode != .Insert && r.new_count > 0 {
		r.count, r.times = copy(r.keys[:], r.new[:r.new_count]), r.new_times
	}
	r.is_open = g_mode == .Insert
}

insertion_repeat :: proc "contextless" () {
	r := &g_repeat
	if r.is_repeating {
		return
	}
	if r.count == 0 {
		status_set("Nothing was inserted yet")
		return
	}
	r.is_repeating = true
	g_times, g_pending = r.times, .None
	g_mode = .Normal
	for pressed in r.keys[:r.count] {
		key(pressed)
		if g_mode != .Insert && g_pending == .None { // the rest would be commands
			break
		}
	}
	if g_mode == .Insert { // it was not a key that ended it
		mode_set(.Normal)
	}
	r.is_repeating, r.new_count = false, 0
}

// -- Places to go back to --

Jump :: struct {
	b:  ^Buffer,
	at: int,
}

g_jumps: [32]Jump
g_jump_count, g_jump: int // `g_jump`: which one was gone to last, or as many as there are

// Remembers where the cursor is, before it goes far.
jump_note :: proc "contextless" () {
	at := primary().head
	g_jump_count = min(g_jump, g_jump_count)
	if g_jump_count > 0 && g_jumps[g_jump_count - 1] == {g, at} {
		g_jump_count -= 1
	}
	if g_jump_count == len(g_jumps) {
		copy(g_jumps[:], g_jumps[1:])
		g_jump_count -= 1
	}
	g_jumps[g_jump_count] = {g, at}
	g_jump_count += 1
	g_jump = g_jump_count
}

jump_go :: proc "contextless" (by: int) {
	if by < 0 && g_jump == g_jump_count { // so that there is a way back
		jump_note()
		g_jump -= 1
	}
	to := g_jump + by
	if to < 0 || to >= g_jump_count {
		status_set("There is no other place to go to")
		return
	}
	g_jump = to
	j := g_jumps[to]
	buffer_show(j.b)
	cursor_go(j.at)
}

jumps_forget :: proc "contextless" (b: ^Buffer) {
	count := 0
	for j in g_jumps[:g_jump_count] {
		if j.b != b {
			g_jumps[count] = j
			count += 1
		}
	}
	g_jump_count, g_jump = count, count
}