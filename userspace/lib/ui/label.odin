#+vet !unused-procedures
package ui

import "lib:draw"
import "lib:font"
import "lib:proto"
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

// Returns the pixel after the text.
label :: proc "contextless" (c: ^Context, r: draw.Rect, text: string, color := theme.FG, align := Align.Left) -> int {
	text := text
	to := draw.clipped(c.surface, r)
	width := columns(c, text_columns(text))
	x, y := r.x, r.y + (r.h - c.text.height) / 2
	switch align {
	case .Left:
	case .Center: x += max(r.w - width, 0) / 2
	case .Right:  x += max(r.w - width, 0)
	case .Tail:
		if width > r.w {
			x = put(c, to, x, y, "..", theme.MUTED)
			over := text_columns(text) - max(r.w / c.text.width - 2, 0)
			for ; over > 0; over -= 1 {
				text = text[1:]
				for len(text) > 0 && text[0] & 0xC0 == 0x80 {
					text = text[1:]
				}
			}
		}
	}
	return put(c, to, x, y, text, color)
}

// Takes the place of the text off the left of `r`, so that more can follow.
label_next :: proc "contextless" (c: ^Context, r: ^draw.Rect, text: string, color := theme.FG) {
	label(c, r^, text, color)
	draw.split_left(r, columns(c, text_columns(text)))
}

number :: proc "contextless" (c: ^Context, r: draw.Rect, value: u64, color := theme.FG, align := Align.Right) -> int {
	digits: [20]u8
	return label(c, r, proto.format_u64(&digits, value), color, align)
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
		p.count += copy(p.bytes[p.count:], part)
	}
}

// With zeroes in front if it has fewer digits than `least`.
phrase_number :: proc "contextless" (p: ^Phrase, value: u64, least := 1) {
	buffer: [20]u8
	digits := proto.format_u64(&buffer, value)
	for _ in len(digits) ..< least {
		phrase_add(p, "0")
	}
	phrase_add(p, digits)
}

phrase_text :: proc "contextless" (p: ^Phrase) -> string {
	return string(p.bytes[:p.count])
}
