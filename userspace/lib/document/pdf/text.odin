#+vet !unused-procedures
package lib_pdf

import "base:intrinsics"

/*
The text of a page as somebody would read it. A PDF only has glyphs and places, so the blanks between words and
the ends of lines come from how far those are from each other. The order is the one they are drawn in, which is
the right one for nearly all programs that write such files, and which columns cannot confuse.
*/

Char :: struct {
	letter: rune, // or \n, or 0xFFFD if nobody knows
	box:    Box, // the glyph's, or the gap where a blank was made up; several letters share that of a ligature
}

SPACE_GAP :: 0.15 // our choice, of the size: less is only the way letters are set
LINE_GAP  :: 0.6 // the same, across the line: more than any raised letter

@(private)
Collector :: struct {
	chars:       []Char,
	count:       int,
	is_full:     bool,
	size:        [2]f32, // of the page
	is_begun:    bool,
	pen:         [2]f64, // where the last glyph ended
	along:       [2]f64, // the way it went, of length 1
	letter_size: f64,
	last:        Box,
	stop:        proc "contextless" (user_ptr: rawptr) -> bool,
	user_ptr:    rawptr,
	is_stopped:  bool,
}

// Fills `chars`, and says how many there are. With .Full, .Too_Complex and .Stopped they are the first ones. `stop` is
// as for page_render.
page_text :: proc "contextless" (d: ^Document, page: int, chars: []Char, stop: proc "contextless" (user_ptr: rawptr) -> bool = nil, user_ptr: rawptr = nil) -> (count: int, error: Error) {
	c := Collector{chars = chars, size = page_size(d, page), stop = stop, user_ptr = user_ptr}
	device := Device{user_ptr = rawptr(&c), glyph = glyph_collect}
	if stop != nil {
		device.stop = proc "contextless" (user_ptr: rawptr) -> bool {
			c := (^Collector)(user_ptr)
			c.is_stopped ||= c.stop(c.user_ptr)
			return c.is_stopped
		}
	}
	error = page_walk(d, page, device)
	right_to_left(chars[:c.count])
	if c.is_stopped {
		return c.count, .Stopped
	}
	if error == .None && c.is_full {
		error = .Full
	}
	return c.count, error
}

// Hebrew and Arabic, with their marks and other shapes
@(private)
is_right_to_left :: proc "contextless" (c: rune) -> bool {
	return (c >= 0x590 && c < 0x900) || (c >= 0xFB1D && c < 0xFE00) || (c >= 0xFE70 && c < 0xFEFF)
}

/*
Letters of such scripts mostly stand in the file the way they are painted, from the left on. Where they do, words of
them are turned around, as whoever looks for one types its first letter first.
*/
@(private)
right_to_left :: proc "contextless" (chars: []Char) {
	for i := 0; i < len(chars); i += 1 {
		if !is_right_to_left(chars[i].letter) {
			continue
		}
		end := i + 1 // behind the last of them, with blanks in between
		for k := end; k < len(chars) && (is_right_to_left(chars[k].letter) || chars[k].letter == ' '); k += 1 {
			if chars[k].letter != ' ' {
				end = k + 1
			}
		}
		if chars[end - 1].box.x0 > chars[i].box.x0 {
			for a, b := i, end - 1; a < b; a, b = a + 1, b - 1 {
				chars[a], chars[b] = chars[b], chars[a]
			}
		}
		i = end - 1
	}
}

@(private)
char_put :: proc "contextless" (c: ^Collector, letter: rune, box: Box) {
	if c.count == len(c.chars) {
		c.is_full = true
		return
	}
	c.chars[c.count] = {letter, box}
	c.count += 1
}

@(private)
length :: proc "contextless" (v: [2]f64) -> f64 {
	return intrinsics.sqrt(v.x * v.x + v.y * v.y)
}

@(private)
glyph_collect :: proc "contextless" (user_ptr: rawptr, g: ^Glyph) {
	c := (^Collector)(user_ptr)
	m := g.matrix_
	f := g.font
	size := length({m.c, m.d})
	if !(size > 1e-3 && size < 1e5) { // also not a number
		return
	}
	box := box_around(m, 0, f.descent, g.width, f.ascent)
	if box.x1 < 0 || box.y1 < 0 || box.x0 > c.size.x || box.y0 > c.size.y {
		return // nobody sees it
	}
	from, to := [2]f64{m.e, m.f}, matrix_point(m, g.width, 0)
	along := [2]f64{m.a, m.b}
	if f.is_vertical {
		from, to = matrix_point(m, g.width / 2, f.hang), matrix_point(m, g.width / 2, f.hang + f.drop)
		along = {-m.c, -m.d}
	}
	if n := length(along); n > 0 {
		along /= n
	}
	is_blank := g.letters.count == 0 && g.code == ' ' && !f.is_composite
	for letter in g.letters.letters[:g.letters.count] {
		is_blank ||= letter == ' '
	}
	if c.is_begun && c.count > 0 {
		gap := from - c.pen
		ahead := gap.x * c.along.x + gap.y * c.along.y
		across := abs(gap.x * c.along.y - gap.y * c.along.x)
		larger := max(size, c.letter_size)
		is_turned := along.x * c.along.x + along.y * c.along.y < 0.9
		last := c.chars[c.count - 1].letter
		switch {
		case is_turned || across > LINE_GAP * larger || ahead < -larger:
			if last != '\n' {
				char_put(c, '\n', {c.last.x1, c.last.y0, c.last.x1, c.last.y1})
			}
		case ahead > SPACE_GAP * larger && !is_blank && last != ' ' && last != '\n':
			char_put(c, ' ', {min(c.last.x1, box.x0), min(c.last.y0, box.y0), max(c.last.x1, box.x0), max(c.last.y1, box.y1)})
		}
	}
	c.is_begun, c.pen, c.along, c.letter_size, c.last = true, to, along, size, box
	if g.letters.count == 0 && g.width != 0 {
		char_put(c, ' ' if is_blank else 0xFFFD, box)
	}
	for letter in g.letters.letters[:g.letters.count] {
		char_put(c, letter, box)
	}
}
