#+vet !unused-procedures
package ui

import "lib:draw"
import "lib:fmt"
import "lib:font"
import "lib:theme"

// Text in one line, in the middle of the height that it is given, and never outside of that.

Align :: enum {
	Left,
	Center,
	Right,
	Tail, // left, but text that is too long loses its beginning: the end of a path or of typing matters
}

// Characters, each of which is as wide as any other.
text_columns :: proc "contextless" (text: string) -> (count: int) {
	for i in 0 ..< len(text) {
		count += 1 if text[i] & 0xC0 != 0x80 else 0
	}
	return
}

// Returns the pixel after the text. What has no room gives way to one character that says so.
label :: proc "contextless" (c: ^Context, r: draw.Rect, text: string, color := theme.FG, align := Align.Left) -> int {
	to := draw.clipped(c.surface, r)
	count, room := text_columns(text), max(r.w, 0) / c.text.width
	width := columns(c, count)
	x, y := r.x, r.y + (r.h - c.text.height) / 2
	if align == .Tail {
		if width <= r.w {
			return put(c, to, x, y, text, color)
		}
		x = put(c, to, x, y, "…", theme.MUTED)
		return put(c, to, x, y, text[column_at(text, count - max(room - 1, 0)):], color)
	}
	is_cut := false
	if width > r.w && room >= 2 {
		seen := count
		for i := len(text) - 1; i >= 0 && text[i] == ' '; i -= 1 { // these cannot be missed
			seen -= 1
		}
		// Letters do not fill their cells, so a few pixels less cut nothing off.
		is_cut = seen > 2 && columns(c, seen) - r.w > c.text.width / 4
	}
	text := text
	if is_cut {
		text = text[:column_at(text, room - 1)]
		width = columns(c, room)
	}
	switch align {
	case .Left, .Tail:
	case .Center: x += max(r.w - width, 0) / 2
	case .Right:  x += max(r.w - width, 0)
	}
	x = put(c, to, x, y, text, color)
	return put(c, to, x, y, "…", color) if is_cut else x
}

// The byte at which that character begins, or the end.
@(private)
column_at :: proc "contextless" (text: string, column: int) -> int {
	column := column
	for i in 0 ..< len(text) {
		if text[i] & 0xC0 != 0x80 {
			if column == 0 {
				return i
			}
			column -= 1
		}
	}
	return len(text)
}

// A label of which the characters from one to before another are selected, on a ground that says so.
label_selected :: proc "contextless" (c: ^Context, r: draw.Rect, text: string, from, until: int, color := theme.FG) -> int {
	x, end := r.x + columns(c, max(from, 0)), r.x + columns(c, min(until, text_columns(text)))
	place := draw.Rect{x, r.y + (r.h - c.text.height) / 2, max(end - x, 0), c.text.height}
	draw.rounded_rect(draw.clipped(c.surface, r), place, theme.GAP_IN / 2, theme.SELECTED)
	return label(c, r, text, color)
}
// Takes the place of the text off the left of `r`, so that more can follow.
label_next :: proc "contextless" (c: ^Context, r: ^draw.Rect, text: string, color := theme.FG) {
	label(c, r^, text, color)
	draw.split_left(r, columns(c, text_columns(text)))
}

number :: proc "contextless" (c: ^Context, r: draw.Rect, value: u64, color := theme.FG, align := Align.Right) -> int {
	digits: [20]u8
	return label(c, r, fmt.format_u64(&digits, value), color, align)
}

@(private)
put :: proc "contextless" (c: ^Context, to: draw.Surface, x, y: int, text: string, color: u32) -> int {
	x := x
	for character in text {
		at := draw.intersect(to.clip, {x, y, c.text.width, c.text.height})
		if !draw.is_empty(at) {
			// What is there at one corner is the ground. If not all of it is, it is mixed pixel by pixel.
			ground := to.pixels[at.y * to.pitch + at.x]
			font.ink_put(c.text, to, x, y, character if character >= ' ' else '?', color, ground)
		}
		x += c.text.width
	}
	return x
}

// Text that is put together from parts. What does not fit is left out.
Phrase :: struct {
	bytes: [128]u8,
	count: int,
}

phrase_add :: proc "contextless" (p: ^Phrase, parts: ..string) {
	for part in parts {
		end := min(len(part), len(p.bytes) - p.count)
		for end > 0 && end < len(part) && part[end] & 0xC0 == 0x80 { // up to a whole character
			end -= 1
		}
		p.count += copy(p.bytes[p.count:], part[:end])
	}
}

// With zeroes in front if it has fewer digits than `least`.
phrase_number :: proc "contextless" (p: ^Phrase, value: u64, least := 1) {
	buffer: [20]u8
	digits := fmt.format_u64(&buffer, value)
	for _ in len(digits) ..< least {
		phrase_add(p, "0")
	}
	phrase_add(p, digits)
}

phrase_text :: proc "contextless" (p: ^Phrase) -> string {
	return string(p.bytes[:p.count])
}
