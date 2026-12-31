package browse

import "lib:ui/keys"
import "lib:web/css"
import "lib:web/html"
import "lib:web/page"

// Moving through what a field holds by its rows as they are seen, and by clicks. [doc:services/65-browse#65] (65.5)

@(private = "file")
Row :: struct {
	from, end: int, // of its text
	next:      int, // where the one below begins, beyond the end of the text if there is none
}

@(private = "file")
EDGE :: 2 // pixels left of the text, as lib:web/page draws it
@(private = "file")
g_wish: f32 // how far from the left Up and Down want to stay, or -1

// How the field looks, and how much room its text has across. Not ok if it is not on the page now.
@(private = "file")
field_of :: proc "contextless" (node: html.Id) -> (s: ^css.Style, x, y: f32, w, h: int, ok: bool) {
	o := out_of(node)
	if o == nil {
		return
	}
	r := page.rect_of(g_page, o)
	return &g_page.styles[o.style], r.x, r.y, int(r.x + r.w + 0.5) - int(r.x + 0.5), int(r.y + r.h + 0.5) - int(r.y + 0.5), true
}

@(private = "file")
wide :: proc "contextless" (s: ^css.Style, text: string) -> f32 {
	return g_page.l.measure(g_page.l.user_ptr, s, text)
}

// The row that a place in the text is in, and its number
@(private = "file")
row_of :: proc "contextless" (s: ^css.Style, text: string, room, at: int) -> (row: Row, number: int) {
	for {
		row.end, row.next = page.row_end(g_page, s, text, row.from, room)
		if row.next > len(text) || at < row.next {
			return
		}
		row.from = row.next
		number += 1
	}
}

// The byte in a row that is nearest to a place across it
@(private = "file")
byte_in :: proc "contextless" (s: ^css.Style, text: string, row: Row, x: f32) -> int {
	pen := f32(0)
	for at := row.from; at < row.end; {
		next := at + 1
		for next < row.end && text[next] & 0xC0 == 0x80 {
			next += 1
		}
		step := wide(s, text[at:next])
		if pen + step / 2 > x {
			return at
		}
		pen += step
		at = next
	}
	// The end of a row that only had no more room is the start of the next one.
	last := row.end
	if row.next == row.end && last > row.from {
		last -= 1
		for last > row.from && text[last] & 0xC0 == 0x80 {
			last -= 1
		}
	}
	return last
}

// The keys that depend on rows. False: it is none of them.
area_key :: proc "contextless" (node: html.Id, key: keys.Key) -> bool {
	wish := g_wish
	g_wish = -1
	s, _, _, w, h, ok := field_of(node)
	if !ok {
		return false
	}
	t := &g_typed
	text, room := typing_text(t), w - 6
	row, number := row_of(s, text, room, t.caret)
	by := 0
	switch key {
	case keys.HOME: t.caret = row.from
	case keys.END:  t.caret = byte_in(s, text, row, 1e9)
	case keys.CONTROL | keys.HOME: t.caret = 0
	case keys.CONTROL | keys.END:  t.caret = t.count
	case keys.UP:   by = -1
	case keys.DOWN: by = 1
	case keys.PAGE_UP, keys.PAGE_DOWN:
		ascent, descent := g_page.l.metrics(g_page.l.user_ptr, s)
		by = max(h / max(int(ascent + descent), 1) - 1, 1) * (1 if key == keys.PAGE_DOWN else -1)
	case: return false
	}
	t.all = false
	if by == 0 {
		return true
	}
	x := wish if wish >= 0 else wide(s, text[row.from:min(t.caret, row.end)])
	switch {
	case number + by < 0: t.caret = 0
	case:
		for i := 0; i < by; i += 1 {
			if row.next > len(text) {
				t.caret = t.count
				return true
			}
			row.from = row.next
			row.end, row.next = page.row_end(g_page, s, text, row.from, room)
		}
		if by < 0 {
			row = {}
			for i := 0; ; i += 1 {
				row.end, row.next = page.row_end(g_page, s, text, row.from, room)
				if i == number + by {
					break
				}
				row.from = row.next
			}
		}
		t.caret = byte_in(s, text, row, x)
		g_wish = x
	}
	return true
}

// Puts the caret where the field was clicked, at a place on the page. `scrolled`: it had the keyboard before that, and so
// showed the part around the caret.
field_click :: proc "contextless" (node: html.Id, at_x, at_y: f32, scrolled: bool) {
	s, left, top, w, h, ok := field_of(node)
	if !ok {
		return
	}
	g_wish = -1
	t := &g_typed
	text, room := typing_text(t), w - 6
	ascent, descent := g_page.l.metrics(g_page.l.user_ptr, s)
	x := at_x - left - EDGE
	row := Row{0, len(text), len(text) + 1}
	#partial switch html.control_of(&g_page.d, node) {
	case .Area:
		line := max(int(ascent + descent), 1)
		skipped := 0
		if scrolled {
			_, number := row_of(s, text, room, t.caret)
			skipped = max((number + 1) * line - h, 0)
		}
		row = {}
		for want := max(int(at_y - top) + skipped, 0) / line; ; want -= 1 {
			row.end, row.next = page.row_end(g_page, s, text, row.from, room)
			if want == 0 || row.next > len(text) {
				break
			}
			row.from = row.next
		}
	case .Text:
		if scrolled {
			x += max(wide(s, text[:t.caret]) - f32(room), 0)
		}
	case .Password: // each byte is shown as a star
		x += max(wide(s, "*") * f32(min(t.caret, 64)) - f32(room), 0) if scrolled else 0
		t.caret = clamp(int(x / max(wide(s, "*"), 1) + 0.5), 0, t.count)
		for t.caret > 0 && t.caret < t.count && text[t.caret] & 0xC0 == 0x80 {
			t.caret -= 1
		}
		t.all, g_page.caret = false, t.caret
		return
	case: return
	}
	t.caret, t.all = byte_in(s, text, row, x), false
	g_page.caret = t.caret
}
