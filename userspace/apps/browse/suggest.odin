package browse

import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

/*
The list below the address while one is typed: bookmarks and pages from before that fit it. It is only an offer: what was
typed stays as it is, and Enter goes there unless a line was chosen. Nothing of it leaves this program.
[doc:services/65-browse#65] (65.21)
*/

SUGGESTIONS_MOST :: 8 // our choice

@(private = "file")
Suggestion :: struct {
	address:     Address,
	title:       [TITLE_BYTES]u8,
	title_count: int,
	is_kept:     bool, // it is a bookmark
}

@(private = "file")
g_suggestions: [SUGGESTIONS_MOST]Suggestion
@(private = "file")
g_suggest: struct {
	is_on:  bool,
	count:  int,
	picked: int, // from 1 on. 0: what was typed
	shown:  int, // as many as there was room for
	area:   draw.Rect, // of the last picture
	line:   int,
}

is_suggesting :: proc "contextless" () -> bool {
	return g_keys == .Bar && g_suggest.is_on && g_suggest.count > 0
}

suggest_end :: proc "contextless" () {
	g_suggest = {}
}

// Whether the list lies over that place, and what is below it gets nothing.
suggest_covers :: proc "contextless" (at: [2]int) -> bool {
	return is_suggesting() && draw.contains(g_suggest.area, at)
}

// Two addresses that people take for one
@(private = "file")
is_same :: proc "contextless" (a, b: string) -> bool {
	bare :: proc "contextless" (address: string) -> string {
		text := without_fragment(address)
		return text[:len(text) - 1] if text != "" && text[len(text) - 1] == '/' else text
	}
	return bare(a) == bare(b)
}

// Finds what fits. Without any words, what was used most.
suggest_make :: proc "contextless" () {
	Choice :: struct {
		rank, bookmark, visit: int, // the numbers of these, or -1
	}
	best: [SUGGESTIONS_MOST]Choice
	count := 0
	address_of :: proc "contextless" (c: Choice) -> string {
		return address_text(&g_bookmarks[c.bookmark].address) if c.bookmark >= 0 else visit_address(&g_visits[c.visit])
	}
	offer :: proc "contextless" (best: []Choice, count: ^int, c: Choice) {
		for i in 0 ..< count^ {
			if is_same(address_of(best[i]), address_of(c)) {
				if best[i].rank >= c.rank {
					return
				}
				copy(best[i:], best[i + 1:count^])
				count^ -= 1
				break
			}
		}
		at := count^
		for at > 0 && best[at - 1].rank < c.rank {
			at -= 1
		}
		if at < len(best) {
			count^ = min(count^ + 1, len(best))
			copy(best[at + 1:count^], best[at:])
			best[at] = c
		}
	}

	g_suggest = {}
	typed := typing_text(&g_bar) if !g_bar.all else ""
	if typed != "" && typed[0] == '?' { // words for the search
		return
	}
	words := words_of(typed)
	if typed != "" && words.count == 0 {
		return
	}
	now := ipc.now_unix()
	quality_of :: proc "contextless" (words: ^Words, address, title: string) -> int {
		return match_quality(words, address, title) if words.count > 0 else 1
	}
	for i in 0 ..< g_visit_count {
		v := &g_visits[i]
		if quality := quality_of(&words, visit_address(v), visit_title(v)); quality > 0 {
			offer(best[:], &count, {match_rank(quality, v.count, max(now - v.last, 0), false), -1, i})
		}
	}
	for i in 0 ..< g_bookmark_count {
		b := &g_bookmarks[i]
		address := address_text(&b.address)
		if address == LOCAL && g_local == nil {
			continue
		}
		quality := quality_of(&words, address if address != LOCAL else "", string(b.title[:b.title_count]))
		if quality == 0 {
			continue
		}
		visits, age := 0, i64(0)
		if number, ok := visit_find(without_fragment(address)); ok {
			visits, age = g_visits[number].count, max(now - g_visits[number].last, 0)
		}
		offer(best[:], &count, {match_rank(quality, visits, age, true), i, -1})
	}
	// Copies, as the numbers can mean others before one is chosen.
	for c, i in best[:count] {
		s := &g_suggestions[i]
		address_set(&s.address, address_of(c))
		s.is_kept = c.bookmark >= 0
		title := string(g_bookmarks[c.bookmark].title[:g_bookmarks[c.bookmark].title_count]) if s.is_kept else visit_title(&g_visits[c.visit])
		s.title_count = copy(s.title[:], title)
	}
	g_suggest.is_on, g_suggest.count = true, count
	g_suggest.shown = count // until the next picture knows better
}

// The keys that choose. False if it is for the text.
suggest_key :: proc "contextless" (key: keys.Key) -> bool {
	g := &g_suggest
	switch key {
	case keys.DOWN, keys.UP, keys.TAB, keys.SHIFT | keys.TAB:
		if !is_suggesting() {
			suggest_make()
		}
		if g.count > 0 {
			all := max(g.shown, 1) + 1 // with what was typed
			g.picked = (g.picked + (1 if key == keys.DOWN || key == keys.TAB else all - 1)) % all
		}
		return true
	case keys.ESCAPE:
		if is_suggesting() {
			g.is_on = false
			return true
		}
	case keys.ENTER, keys.ALT | keys.ENTER, keys.CONTROL | keys.ENTER:
		if is_suggesting() && g.picked > 0 {
			if key == keys.ALT | keys.ENTER {
				if _, ok := tab_new(); !ok {
					return true
				}
			}
			suggest_go(g.picked - 1, new_tab = false)
			return true
		}
	}
	return false
}

// The line at a place, or -1.
suggest_at :: proc "contextless" (at: [2]int) -> int {
	if !suggest_covers(at) || g_suggest.line == 0 {
		return -1
	}
	number := (at.y - g_suggest.area.y - theme.PADDING) / g_suggest.line
	return number if at.y >= g_suggest.area.y + theme.PADDING && number < g_suggest.shown else -1
}

suggest_go :: proc "contextless" (number: int, new_tab: bool) {
	if number < 0 || number >= g_suggest.count {
		return
	}
	s := &g_suggestions[number]
	g_keys = .Page
	suggest_end()
	address_go(address_text(&s.address), string(s.title[:s.title_count]), new_tab)
}

suggest_draw :: proc "contextless" (c: ^ui.Context, wish: ^Wish) {
	g := &g_suggest
	if !is_suggesting() {
		return
	}
	whole := c.surface.clip
	g.line = ui.line_height(c) + theme.GAP_IN
	top := g_field.y + g_field.h + theme.GAP_IN / 2
	width := min(max(g_field.w, ui.columns(c, 40)), whole.w)
	g.shown = clamp((whole.y + whole.h - top - 2 * theme.PADDING) / g.line, 0, g.count)
	g.area = {}
	if g.shown == 0 {
		return
	}
	g.picked = min(g.picked, g.shown)
	g.area = {clamp(g_field.x, whole.x, whole.x + whole.w - width), top, width, g.shown * g.line + 2 * theme.PADDING}
	area := ui.panel(c, g.area, theme.BG, theme.BORDER_HI)
	for &s, i in g_suggestions[:g.shown] {
		r := draw.split_top(&area, g.line)
		if ui.button(c, r, "") {
			wish^ = {.Suggestion, i}
		}
		if i + 1 == g.picked {
			draw.rounded_rect(c.surface, r, theme.GAP_IN, theme.SELECTED)
		}
		inside := draw.Rect{r.x + theme.GAP_IN, r.y, max(r.w - 2 * theme.GAP_IN, 0), r.h}
		address, title := address_text(&s.address), string(s.title[:s.title_count])
		site_draw(c, &inside, address, title)
		if s.is_kept {
			ui.label(c, draw.split_right(&inside, ui.columns(c, 9)), "bookmark", theme.MUTED_HI, .Right)
			draw.split_right(&inside, theme.PADDING)
		}
		if title != "" {
			name := draw.split_left(&inside, min(ui.columns(c, ui.text_columns(title)), inside.w * 3 / 5))
			ui.label(c, name, title, theme.FG_HI)
			draw.split_left(&inside, theme.PADDING)
			if inside.w < ui.columns(c, 8) { // that says nothing
				continue
			}
		}
		ui.label(c, inside, address if address != LOCAL else "from the disk", theme.MUTED_HI if title != "" else theme.FG_HI)
	}
}
