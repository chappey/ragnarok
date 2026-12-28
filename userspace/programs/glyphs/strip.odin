package glyphs

import "lib:draw"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

// The row above the characters: which font they are from, those that the user keeps, and those that were copied last.
// Only what the font on show has is there.

TAB_COLUMNS       :: 7 // our choice
STRIP_CELLS_LEAST :: 4 // our choice: beside the names of the fonts, or else those go

g_strip: struct {
	characters: [KEPT_MOST + RECENT_MOST]rune,
	kept:       int, // how many of them the user keeps: they are the first
	count:      int,
	top:        int, // the first in sight
	at:         int, // where the keys are
	has_keys:   bool,
	on_show:    bool, // there is room for it
}

@(private = "file")
strip_make :: proc "contextless" () {
	s := &g_strip
	s.count = 0
	for list, i in ([2]^List{&g_state.kept, &g_state.recent}) {
		for c in list.characters[:list.count] {
			if set_find(&g_all, c) >= 0 {
				s.characters[s.count] = c
				s.count += 1
			}
		}
		if i == 0 {
			s.kept = s.count
		}
	}
	s.at = clamp(s.at, 0, max(s.count - 1, 0))
	s.has_keys &&= s.count > 0
}

strip_enter :: proc "contextless" () {
	strip_make()
	if !g_strip.on_show {
		g_message = "The window is too low for that"
	} else if g_strip.count == 0 {
		g_message = "Nothing is kept yet: f does that"
	} else {
		g_strip.has_keys = true
		strip_go(0)
	}
}

@(private = "file")
strip_go :: proc "contextless" (by: int) {
	g_strip.at = clamp(g_strip.at + by, 0, max(g_strip.count - 1, 0))
	character_show(g_strip.characters[g_strip.at])
}

// After the row has changed: the keys stay at the picked character, or if that is gone go to the next one.
@(private = "file")
strip_follow :: proc "contextless" () {
	strip_make()
	for c, i in g_strip.characters[:g_strip.count] {
		if c == picked() {
			g_strip.at = i
			return
		}
	}
	if g_strip.count > 0 {
		strip_go(0)
	}
}

// False for keys that mean the same as elsewhere.
strip_key :: proc "contextless" (key: keys.Key) -> bool {
	switch key {
	case 'h', keys.LEFT:             strip_go(-1)
	case 'l', keys.RIGHT:            strip_go(1)
	case 'g', keys.HOME:             strip_go(-g_strip.count)
	case 'G', keys.END:              strip_go(g_strip.count)
	case keys.TAB, keys.ESCAPE:      g_strip.has_keys = false
	case 'y', keys.ENTER:
		copy_picked()
		strip_follow()
	case 'f':
		keep_toggle()
		strip_follow()
	case 'q', 't': return false
	case:
		g_strip.has_keys = false // all others are for the characters below
		return false
	}
	return true
}

keep_toggle :: proc "contextless" () {
	if g_set.count == 0 {
		return
	}
	character := picked()
	if list_find(&g_state.kept, character) >= 0 {
		state_change({kind = .Forget, character = character})
	} else if g_state.kept.count == KEPT_MOST {
		g_message = "32 are kept, and there is room for no more"
		#assert(KEPT_MOST == 32)
	} else {
		state_change({kind = .Keep, character = character})
	}
}

// True if the picture has to be drawn again.
strip_draw :: proc "contextless" (r: draw.Rect, cell: int) -> (again: bool) {
	c, area := &g_ui, r
	tab := ui.columns(c, TAB_COLUMNS)
	if area.w >= len(Face) * tab + theme.GAP_OUT + STRIP_CELLS_LEAST * cell {
		height := min(ui.line_height(c) + theme.GAP_IN, r.h)
		names := [Face]string{.Mono = "Mono", .Sans = "Sans", .Serif = "Serif"}
		for name, face in names {
			place := draw.split_left(&area, tab)
			if ui.button(c, {place.x, place.y + (place.h - height) / 2, place.w, height}, name, on = face == g_face) {
				face_choose(face)
				again = true
			}
		}
		draw.split_left(&area, theme.GAP_OUT)
	}
	strip_make()
	s := &g_strip
	if s.count == 0 {
		HINT :: "f keeps a character here, beside those that you copy"
		ui.label(c, area, HINT if ui.columns(c, len(HINT)) <= area.w else "f keeps one here", theme.MUTED)
		return
	}
	room := max((area.w - theme.GAP_OUT) / max(cell, 1), 1)
	s.top = clamp(s.top, 0, max(s.count - room, 0))
	if s.has_keys {
		s.top = clamp(s.top, max(s.at - room + 1, 0), s.at)
	}
	chosen, copies := -1, false
	for i in s.top ..< min(s.top + room, s.count) {
		if i == s.kept && i > s.top { // what was copied follows behind a line
			gap := draw.split_left(&area, theme.GAP_OUT)
			draw.fill(c.surface, {gap.x + gap.w / 2, gap.y + theme.GAP_IN, 1, max(gap.h - 2 * theme.GAP_IN, 0)}, theme.BORDER)
		}
		place := draw.split_left(&area, cell)
		if ui.button(c, draw.inset(place, 1), "") {
			chosen, copies = i, s.characters[i] == picked()
		}
		if s.has_keys && i == s.at {
			draw.rounded_rect(c.surface, draw.inset(place, 1), theme.GAP_IN, theme.SELECTED)
		}
		color := theme.ACCENT if i < s.kept else theme.FG
		glyph_put(c.surface, place, s.characters[i], color, theme.MUTED, theme.SELECTED if s.has_keys && i == s.at else theme.BG)
	}
	if chosen >= 0 { // as with the others: the first click picks, and a second one copies
		s.has_keys = false
		if character_show(s.characters[chosen]); copies {
			copy_picked()
		}
		again = true
	}
	return
}