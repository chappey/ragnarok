package terminal

import "lib:fmt"
import "lib:strconv"
import "lib:strings"
import "lib:system/launch"
import "lib:system/registry"
import "lib:ui/keys"
import "lib:ui/theme"

// Looking through all that was printed, and opening addresses and paths in it with a click.
// [doc:services/09-terminal#9] (9.17, 9.18)

g_find: struct {
	on:      bool,
	typing:  bool, // what to look for, and else n and N go to others
	text:    [64]rune,
	count:   int,
	at:      u64, // the one that is on show, if there are any
	number:  int, // of how many, from the oldest
	matches: int,
}

g_link_from, g_link_to: u64 // what a click would open, under the pointer

find_open :: proc "contextless" () {
	if !g_lent.on {
		g_recall.on = false
		g_find.on, g_find.typing, g_changed = true, true, true
		find_go(older = true, stays = true, from = g_end)
	}
}

// Takes every key while it is open, but for those that scroll.
find_key :: proc "contextless" (key: keys.Key) {
	f := &g_find
	g_changed = true
	switch key {
	case keys.ESCAPE, keys.CONTROL | 'c', keys.CONTROL | 'g':
		f.on = false
		if g_mark.on {
			mark_go(g_mark.at)
		}
		return
	case keys.ENTER:
		f.typing = false
		if g_mark.on {
			mark_go(f.at if f.matches > 0 else g_mark.at)
		}
		return
	case keys.UP, keys.SHIFT | keys.ENTER:
		find_go(older = true)
		return
	case keys.DOWN:
		find_go(older = false)
		return
	}
	if !f.typing {
		switch key {
		case 'n': find_go(older = true)
		case 'N': find_go(older = false)
		case '/': f.typing = true
		case 'v': mark_open()
		case 'q': f.on = false
		}
		return
	}
	if key == keys.BACKSPACE {
		f.count = max(f.count - 1, 0)
	} else if key == keys.CONTROL | 'u' {
		f.count = 0
	} else if key >= ' ' && key <= '~' && f.count < len(f.text) {
		f.text[f.count] = rune(strings.lower(u8(key)))
		f.count += 1
	} else {
		return
	}
	find_go(older = true, stays = true, from = g_end)
}

find_fits :: proc "contextless" (at: u64) -> bool {
	f := &g_find
	if !f.on || f.count == 0 || at + u64(f.count) > g_end {
		return false
	}
	for want, i in f.text[:f.count] {
		c := glyph_at(at + u64(i)).character
		if c < 0x80 {
			c = rune(strings.lower(u8(c)))
		}
		if c != want {
			return false
		}
	}
	return true
}

// Goes to the next one, and counts all of them. The first one is the newest from `from` on back.
find_go :: proc "contextless" (older: bool, stays := false, from: u64 = 0) {
	f := &g_find
	now := from if stays else f.at
	older_at, newer_at, first, last: u64
	older_number, newer_number := 0, 0
	f.matches, f.number = 0, 0
	for at := g_lines[line_first() % LINES]; at < g_end; at += 1 {
		if !find_fits(at) {
			continue
		}
		f.matches += 1
		first = at if f.matches == 1 else first
		last = at
		if at < now {
			older_at, older_number = at, f.matches
		} else if at > now && newer_number == 0 {
			newer_at, newer_number = at, f.matches
		}
	}
	if f.matches == 0 {
		return
	}
	// Behind the last one comes the first again
	if older {
		f.at, f.number = (older_at if older_number > 0 else last), (older_number if older_number > 0 else f.matches)
	} else {
		f.at, f.number = (newer_at if newer_number > 0 else first), max(newer_number, 1)
	}
	// Up to the middle of the window
	g_above = max(rows_below(f.at) + 1 - g_grid.rows / 2, 0)
	g_changed = true
}

// The last row says what is looked for.
find_draw :: proc "contextless" () {
	f := &g_find
	y := g_grid.rows - 1
	bar_begin(y, theme.SURFACE)
	at := 1
	bar_put(y, &at, "Find ", theme.ACCENT)
	for c in f.text[:f.count] {
		if at < g_grid.columns {
			cell := &g_grid.wanted[y * g_grid.columns + at]
			cell.character, cell.color = c, theme.FG_HI
			at += 1
		}
	}
	if f.typing {
		bar_cursor(y, at)
	}
	at += 2
	text: [64]u8
	if f.matches > 0 {
		bar_put(y, &at, fmt.bprintf(text[:], "%i of %i", f.number, f.matches), theme.FG)
	} else if f.count > 0 {
		bar_put(y, &at, "nothing", theme.WARN)
	}
	at += 2
	bar_put(y, &at, "Enter, then n older, N newer  Esc" if f.typing else "n older  N newer  v select  / other  Esc", theme.MUTED_HI)
}

// -- Rows that stand over what was printed --

bar_begin :: proc "contextless" (y: int, ground: u32) {
	for &cell, i in g_grid.wanted[y * g_grid.columns:][:g_grid.columns] {
		cell = {character = ' ', color = theme.FG, ground = ground}
		g_places[y * g_grid.columns + i] = g_end
	}
}

// Writes ASCII from a column on, which moves along, and cuts it off at the edge.
bar_put :: proc "contextless" (y: int, at: ^int, text: string, color: u32) {
	for i in 0 ..< len(text) {
		if at^ >= g_grid.columns {
			return
		}
		cell := &g_grid.wanted[y * g_grid.columns + at^]
		cell.character, cell.color = rune(text[i]), color
		at^ += 1
	}
}

bar_cursor :: proc "contextless" (y, at: int) {
	if at < g_grid.columns {
		cell := &g_grid.wanted[y * g_grid.columns + at]
		cell.cursor, cell.color = .Block, theme.FG_HI
	}
}
// -- Links --

// The address or path around a character. One with a space in it cannot be told from two words.
link_at :: proc "contextless" (at: u64, bytes: []u8) -> (from, to: u64, text: string) {
	part :: proc "contextless" (at: u64) -> bool {
		switch glyph_at(at).character {
		case 0 ..= ' ', '"', '\'', '<', '>', '|', '(', ')', '[', ']', '{', '}', '`', 0xA0: return false
		}
		return true
	}
	if at >= g_end || at + u64(len(g_glyphs)) <= g_end || !part(at) {
		return
	}
	from, to = at, at + 1
	for from > 0 && at - from < u64(len(bytes)) && from + u64(len(g_glyphs)) > g_end + 1 && part(from - 1) {
		from -= 1
	}
	for to < g_end && to - at < u64(len(bytes)) && part(to) {
		to += 1
	}
	count := 0
	for i in from ..< to {
		c := glyph_at(i).character
		if c >= 0x80 || count == len(bytes) { // the keys here only make ASCII as well
			return 0, 0, ""
		}
		bytes[count] = u8(c)
		count += 1
	}
	text = string(bytes[:count])
	if !strings.starts_fold(text, "http://") && !strings.starts_fold(text, "https://") {
		_, digits := strconv.read_u64(text)
		if digits == 0 || digits + 1 >= len(text) || text[digits:digits + 2] != ":/" {
			return 0, 0, ""
		}
		for i in digits + 2 ..< len(text) { // as `grep` puts the number of the line there
			if text[i] == ':' {
				text = text[:i]
				break
			}
		}
	}
	for len(text) > 0 {
		switch text[len(text) - 1] {
		case '.', ',', ';', ':', '!', '?':
			text = text[:len(text) - 1]
			continue
		}
		break
	}
	to = from + u64(len(text))
	if at >= to {
		return 0, 0, ""
	}
	return
}

// Follows the pointer, so that a link shows where it is.
link_look :: proc "contextless" (at: u64) {
	bytes: [512]u8
	from, to, _ := link_at(at, bytes[:])
	if g_dragging || g_lent.on {
		from, to = 0, 0
	}
	if from != g_link_from || to != g_link_to {
		g_link_from, g_link_to, g_changed = from, to, true
	}
}

// Opens a link as if its app had been typed, or does nothing. A line that runs is not disturbed: it has the request.
link_open :: proc "contextless" (at: u64) {
	bytes: [512]u8
	_, _, text := link_at(at, bytes[:])
	if text == "" || g_busy || g_lent.on || g_waiting {
		return
	}
	name := "browse"
	if !registry.is_address(text) {
		look := host_look(nil, text)
		if look == .None {
			return
		}
		if volume := past_file(); volume != nil && history_yield(volume) {
			launch.choices_read(volume)
		}
		name = "files" if look == .Folder else launch.app_for(text)
	}
	args := [1]string{text}
	app_start(registry.app_find(name), args[:])
}
