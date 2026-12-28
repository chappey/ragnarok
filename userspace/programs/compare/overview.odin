package compare

import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

// The window with two folders: what the left one has at the left, and the right one at the right.

SIDES_LEAST :: 56 // our choice: columns. With less, each name stands there once
SIZES_LEAST :: 34 // our choice: of one side, for the sizes of files
MARK_WIDTH  :: 4

g_list: ui.List
g_picked: u32 // an entry, or 0
g_hides: bool // what is the same
@(private="file")
g_shown: [ENTRIES_MOST]u32 // the entries on show, from the top
@(private="file")
g_shown_version: int // that they were made for

overview_begin :: proc "contextless" () {
	g_list, g_picked = {}, 0
}

// The next entry in the order of the window, also in closed folders. 0 at the end.
@(private="file")
entry_next :: proc "contextless" (index: u32, inside: bool) -> u32 {
	if inside && g_entries[index].first != 0 {
		return g_entries[index].first
	}
	at := index
	for at != 0 && g_entries[at].next == 0 {
		at = g_entries[at].parent
	}
	return g_entries[at].next // the first one has none
}

@(private="file")
shown_make :: proc "contextless" () {
	if g_shown_version == g_version {
		return
	}
	g_shown_version = g_version
	count, row := 0, -1
	for at := entry_next(0, inside = true); at != 0; {
		e := &g_entries[at]
		if g_hides && entry_state(e) == .Same {
			at = entry_next(at, inside = false)
			continue
		}
		if at == g_picked {
			row = count
		}
		g_shown[count] = at
		count += 1
		at = entry_next(at, inside = e.is_open)
	}
	g_list.count = count
	if row >= 0 {
		g_list.picked = row
	}
	pick_note()
}

@(private="file")
pick_note :: proc "contextless" () {
	g_list.picked = clamp(g_list.picked, 0, max(g_list.count - 1, 0))
	g_picked = g_shown[g_list.picked] if g_list.count > 0 else 0
}

@(private="file")
entry_show :: proc "contextless" (index: u32) {
	g_picked = index
	for at := g_entries[index].parent; at != 0; at = g_entries[at].parent {
		g_entries[at].is_open = true
	}
	g_version += 1
	shown_make()
}

// Goes to a file that is not the same, or a folder that only one side has.
@(private="file")
difference_go :: proc "contextless" (forward: bool) {
	last := u32(0)
	is_behind := g_picked == 0
	for at := entry_next(0, inside = true); at != 0; {
		e := &g_entries[at]
		if at == g_picked {
			if !forward {
				break
			}
			is_behind = true
		} else if state := entry_state(e); e.has != {true, true} || (!e.is_folder && state != .Same && state != .Waiting) {
			last = at
			if forward && is_behind {
				break
			}
		}
		at = entry_next(at, inside = e.has == {true, true})
	}
	if last == 0 || (forward && !is_after(last)) {
		message_set("There is no other difference that way" if g_entries[0].pending == 0 else "Nothing more is known yet")
		return
	}
	entry_show(last)
}

// Whether an entry comes behind the picked one.
@(private="file")
is_after :: proc "contextless" (index: u32) -> bool {
	if g_picked == 0 {
		return true
	}
	for at := entry_next(g_picked, inside = true); at != 0; at = entry_next(at, inside = true) {
		if at == index {
			return true
		}
	}
	return false
}

folders_key :: proc "contextless" (key: keys.Key) {
	shown_make()
	e := &g_entries[g_picked]
	switch key {
	case 'q', 'Q', keys.ESCAPE: quit(discard = true)
	case 'r':                   folders_begin()
	case 'z':
		g_hides = !g_hides
		g_version += 1
	case 'n': difference_go(forward = true)
	case 'p': difference_go(forward = false)
	case '\n', 'l', keys.RIGHT:
		switch {
		case g_picked == 0:
		case e.is_folder:
			e.is_open = !e.is_open if key == '\n' else true
			g_version += 1
		case key == '\n' || key == 'l': entry_open(g_picked)
		}
	case 'h', keys.LEFT:
		if g_picked != 0 && e.is_folder && e.is_open {
			e.is_open = false
			g_version += 1
		} else if g_picked != 0 && e.parent != 0 {
			entry_show(e.parent)
		}
	case:
		ui.list_key(&g_list, key)
		pick_note()
	}
}

@(private="file")
state_look :: proc "contextless" (state: State) -> (mark: string, color: u32) {
	switch state {
	case .Waiting:    return "..", theme.MUTED
	case .Same:       return "=", theme.MUTED_HI
	case .Differs:    return "!=", theme.WARN
	case .Left_Only:  return "-", side_color(0)
	case .Right_Only: return "+", side_color(1)
	case .Unreadable: return "??", theme.ERR
	}
	return
}

// Returns the key of what was clicked, or 0.
overview_draw :: proc "contextless" (area: draw.Rect) -> (key: keys.Key) {
	c, area := &g_ui, area
	head := ui.line_take(c, &area)
	draw.split_top(&area, theme.GAP_IN)
	status := ui.status_bar(c, &area)
	names := [2]draw.Rect{draw.split_left(&head, (head.w - theme.GAP_OUT) / 2), {}}
	draw.split_left(&head, theme.GAP_OUT)
	names[1] = head
	for part, side in names {
		part := part
		f := &app.g_folders[side]
		volume: [8]u8
		text: ui.Phrase
		root := string(f.root[:f.root_count])
		ui.phrase_add(&text, fmt.bprintf(volume[:], "%i:/", int(f.volume)), root[max(len(root) - 100, 0):])
		ui.label_next(c, &part, "- " if side == 0 else "+ ", side_color(side))
		ui.label(c, part, ui.phrase_text(&text), theme.FG, .Tail)
	}
	key = overview_status(status)

	if !c.pressed { // a press is for the rows that were there
		shown_make()
	}
	if g_list.count == 0 {
		done := g_entries[0].pending == 0
		text := "Comparing..." if !done else "Both folders are empty" if g_entry_count == 1 else "The folders are the same"
		if done && entry_state(&g_entries[0]) == .Unreadable {
			text = "A folder cannot be read"
		}
		draw.split_top(&area, max(area.h - ui.line_height(c), 0) / 2)
		ui.label(c, ui.line_take(c, &area), text, theme.FG_HI, .Center)
		return
	}
	rows, click := ui.list(c, area, &g_list)
	pick_note()
	if click == .Again && key == 0 {
		key = '\n'
	}
	for row, i in ui.list_row(&rows) {
		entry_draw(row, &g_entries[g_shown[i]], i == g_list.picked)
	}
	return
}

@(private="file")
entry_draw :: proc "contextless" (r: draw.Rect, e: ^Entry, picked: bool) {
	c, r := &g_ui, r
	mark, color := state_look(entry_state(e))
	panes := [2]draw.Rect{r, {}}
	width := ui.columns(c, MARK_WIDTH)
	sides := 1
	if r.w >= ui.columns(c, SIDES_LEAST) {
		sides = 2
		panes[0] = draw.split_left(&r, (r.w - width) / 2)
		ui.label(c, draw.split_left(&r, width), mark, color, .Center)
		panes[1] = r
	} else {
		ui.label(c, draw.split_left(&panes[0], ui.columns(c, MARK_WIDTH - 1)), mark, color)
	}
	text := theme.FG_HI if picked else theme.FG if e.is_folder else theme.MUTED_HI if color == theme.MUTED_HI else theme.FG
	for side in 0 ..< sides {
		pane := panes[side]
		if sides == 2 && !e.has[side] {
			continue
		}
		draw.split_left(&pane, ui.columns(c, 2 * min(int(e.depth) - 1, 8)))
		sign := draw.split_left(&pane, ui.columns(c, 2))
		if e.is_folder {
			ui.label(c, sign, "-" if e.is_open else "+", theme.ACCENT)
		} else if sides == 2 && pane.w >= ui.columns(c, SIZES_LEAST) {
			ui.number(c, draw.split_right(&pane, ui.columns(c, 12)), e.sizes[side], theme.MUTED_HI)
		}
		if e.is_folder {
			name: [ipc.NAME_BYTES_MOST + 1]u8
			ui.label(c, pane, fmt.bprintf(name[:], "%s/", entry_name(e)), text)
		} else {
			ui.label(c, pane, entry_name(e), text)
		}
	}
}

@(private="file")
overview_status :: proc "contextless" (r: draw.Rect) -> keys.Key {
	c, r := &g_ui, r
	if g_message != "" {
		ui.label(c, r, g_message, theme.OK if g_message_good else theme.WARN)
		return 0
	}
	root := &g_entries[0]
	text: ui.Phrase
	if root.pending > 0 {
		ui.phrase_number(&text, u64(root.pending))
		ui.phrase_add(&text, " to compare")
	} else {
		ui.phrase_number(&text, u64(root.different))
		ui.phrase_add(&text, " of ")
		ui.phrase_number(&text, u64(g_entry_count - 1))
		ui.phrase_add(&text, " differ")
	}
	ui.label_next(c, &r, ui.phrase_text(&text), theme.FG)
	if g_is_cut {
		ui.label_next(c, &r, ", and there is more than can be listed", theme.WARN)
	}
	buttons := [?]Button {
		{"Open (Enter)", '\n'}, {"Next (n)", 'n'}, {"Previous (p)", 'p'},
		{"Show all (z)" if g_hides else "Hide the same (z)", 'z'}, {"Quit (q)", 'q'},
	}
	return buttons_draw(&r, buttons[:])
}
