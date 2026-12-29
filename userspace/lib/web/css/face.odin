#+vet !unused-procedures
package css

import "lib:checksum"
import "lib:encoding/hex"
import "lib:strings"
import "lib:web/html"

/*
@font-face: names that a page gives to fonts, and how large they are to count. https://www.w3.org/TR/css-fonts-4/#font-face-rule

A local() that comes near one of our fonts is that one. A font from the network is not known here: what comes near its name stands
for it, with the measures that the page gives it, so that a text keeps its place once the font is there. If there is only a local()
that we do not have, the name is passed over.

Limits: a rule only knows the names that came before it, and there is one font for all letters of a text. So one that has no small
letters of Latin, or that leans, does not count.
*/

@(private)
FONT_FACES_MOST :: 128 // our choice. Those beyond do not count
#assert(FONT_FACES_MOST <= int(max(u8)))

@(private)
Font_Face :: struct {
	name:        u64, // by name_hash_add
	family:      Family,
	is_usable:   bool, // there is a font for it
	least, most: u16, // how strong it is
	own:         Own_Font,
}

// What a page says of the font of an element, if that is one of its own
Own_Font :: struct {
	rule: u8, // the first Font_Face with its name that is usable, from 1 on, or 0 if it is none of the page
	look: Own_Look,
	has:  bit_set[Own_Measure; u8], // which of these it says
	size, ascent, descent, gap: f32, // size-adjust, and the others for a font that is 1 large
}

Own_Measure :: enum u8 {
	Size, Ascent, Descent, Gap,
}

// A page can name a single font of a family.
Own_Look :: enum u8 {
	Any, // all of them are there
	Regular,
	As_It_Is, // the regular one, which the page calls a bold one
	Bold,
}

// How large the letters of an element are
letters_size :: #force_inline proc "contextless" (s: ^Style) -> f32 {
	return s.size * s.own.size if .Size in s.own.has else s.size
}

// The room over and under a line that the font asks for, with letters of that size. What a page asks for is shared by both sides.
line_gaps :: proc "contextless" (family: Family, own: ^Own_Font, size: f32) -> (over, under: f32) {
	if .Gap in own.has {
		return size * own.gap / 2, size * own.gap / 2
	}
	return 0, 0 if family == .Mono else size * 0.033 // that of Liberation
}

// Between the { } of one
@(private)
font_face_read :: proc "contextless" (c: ^Sheets, from, to: int) {
	if c.local != 0 || c.font_face_count == len(c.font_faces) {
		return
	}
	one := Font_Face{least = 400, most = 400}
	name := ""
	source: Font_Source
	has_source, has_weight := false, false
	r := Reader{c, from, to}
	for {
		d := descriptor_next(&r) or_break
		is_normal := d.first.kind == .Ident && html.same(text_of(c, d.first.text), "normal")
		switch {
		case html.same(d.name, "font-family"): name = font_name(c, d.value)
		case html.same(d.name, "src"):         source, has_source = font_source(c, d.value), true
		case html.same(d.name, "font-weight"): one.least, one.most, has_weight = weights_read(c, d.value)
		case html.same(d.name, "font-style"):
			if !is_normal && !html.same(text_of(c, d.first.text), "auto") {
				return
			}
		case html.same(d.name, "unicode-range"):
			if !range_has(text_of(c, d.value), 'a') {
				return
			}
		case html.same(d.name, "size-adjust"):       measure_read(&one.own, .Size, &one.own.size, &d, false)
		case html.same(d.name, "ascent-override"):   measure_read(&one.own, .Ascent, &one.own.ascent, &d, is_normal)
		case html.same(d.name, "descent-override"):  measure_read(&one.own, .Descent, &one.own.descent, &d, is_normal)
		case html.same(d.name, "line-gap-override"): measure_read(&one.own, .Gap, &one.own.gap, &d, is_normal)
		}
	}
	if name == "" || !has_source {
		return
	}
	one.name = name_hash_add(checksum.FNV64, name)
	if source.is_here {
		one.family, one.own.look, one.is_usable = source.family, source.look, true
		if source.look == .Bold && !has_weight {
			one.least, one.most = 700, 700
		} else if source.look == .Regular && one.most >= 600 {
			one.own.look = .As_It_Is
		}
	} else if source.is_far {
		one.family, one.is_usable = family_named(name)
	}
	c.font_faces[c.font_face_count] = one
	c.font_face_count += 1
}

@(private = "file")
measure_read :: proc "contextless" (own: ^Own_Font, which: Own_Measure, into: ^f32, d: ^Descriptor, is_normal: bool) {
	if is_normal {
		own.has -= {which}
	} else if d.count == 1 && d.first.kind == .Percent && d.first.number >= 0 {
		into^ = d.first.number / 100
		own.has += {which}
	}
}

@(private = "file")
Font_Source :: struct {
	family:  Family,
	look:    Own_Look,
	is_here: bool, // one of ours comes near it
	is_far:  bool, // it can come from the network
}

// https://www.w3.org/TR/css-fonts-4/#src-desc
@(private = "file")
font_source :: proc "contextless" (c: ^Sheets, value: Span) -> (s: Font_Source) {
	r := Reader{c, int(value.at), int(value.at + value.count)}
	for {
		t := next_solid(&r)
		#partial switch t.kind {
		case .End: return
		case .Url: s.is_far = true
		case .Function:
			inside := r.at
			block_skip(&r)
			s.is_far ||= html.same(text_of(c, t.text), "url")
			if s.is_here || !html.same(text_of(c, t.text), "local") {
				continue
			}
			name := font_name(c, span(inside, max(r.at - 1, inside)))
			s.family, s.is_here = family_named(name)
			switch {
			case is_font_keyword(name): s.look = .Any // that is how some systems name theirs
			case has_fold(name, "bold"), has_fold(name, "black"), has_fold(name, "heavy"): s.look = .Bold
			case: s.look = .Regular
			}
		}
	}
}

// A name in quotes, or some words
@(private = "file")
font_name :: proc "contextless" (c: ^Sheets, value: Span) -> string {
	r := Reader{c, int(value.at), int(value.at + value.count)}
	if t := next_solid(&r); t.kind == .String {
		return text_of(c, t.text)
	}
	return strings.trim_controls(text_of(c, value))
}

// normal | bold | auto | <number>{1,2}: https://www.w3.org/TR/css-fonts-4/#font-prop-desc
@(private = "file")
weights_read :: proc "contextless" (c: ^Sheets, value: Span) -> (least, most: u16, is_said: bool) {
	numbers := [2]u16{400, 400}
	count := 0
	r := Reader{c, int(value.at), int(value.at + value.count)}
	for t := next_solid(&r); t.kind != .End && count < len(numbers); t = next_solid(&r) {
		number := t.number
		if t.kind == .Ident {
			if html.same(text_of(c, t.text), "auto") {
				return 400, 400, false
			}
			number = 700 if html.same(text_of(c, t.text), "bold") else 400
		}
		numbers[count] = u16(clamp(number, 1, 1000))
		count += 1
	}
	if count == 1 {
		numbers[1] = numbers[0]
	}
	return min(numbers[0], numbers[1]), max(numbers[0], numbers[1]), count > 0
}

// Whether a list of ranges has a letter. https://www.w3.org/TR/css-fonts-4/#unicode-range-desc
range_has :: proc "contextless" (value: string, letter: u32) -> bool {
	for at := 0; at < len(value); {
		end := at
		for end < len(value) && value[end] != ',' {
			end += 1
		}
		part := strings.trim_controls(value[at:end])
		at = end + 1
		if len(part) < 3 || part[0] != 'U' && part[0] != 'u' || part[1] != '+' {
			continue
		}
		ends: [2]u32
		which := 0
		for c in transmute([]u8)part[2:] {
			switch {
			case c == '-' && which == 0: which, ends[1] = 1, 0
			case c == '?': ends = {ends[0] << 4, ends[1] << 4 | 15}
			case hex.digit_value(c) < 16:
				digit := u32(hex.digit_value(c))
				ends[which] = ends[which] << 4 | digit
				if which == 0 {
					ends[1] = ends[0]
				}
			}
		}
		if letter >= ends[0] && letter <= ends[1] {
			return true
		}
	}
	return false
}

// -- Names in font-family --

// Adds the words of a part of a name. How much space is between them, and which letters are capitals, says nothing.
@(private)
name_hash_add :: proc "contextless" (before: u64, text: string) -> (hash: u64) {
	hash = before
	for at := 0; at < len(text); {
		end := at
		for end < len(text) && !html.is_space(text[end]) {
			end += 1
		}
		if end > at {
			hash = checksum.fnv64a_fold(text[at:end], checksum.fnv64a(" ", hash))
		}
		at = end + 1
	}
	return
}

// The first usable font with one name in font-family, from 1 on, or 0. `is_known`: the page has some rule for that name.
@(private)
font_face_find :: proc "contextless" (c: ^Sheets, name: []Piece) -> (rule: u8, is_known: bool) {
	if c.font_face_count == 0 {
		return
	}
	hash := u64(checksum.FNV64)
	for piece in name {
		hash = name_hash_add(hash, text_of(c, piece.d.span if piece.d.kind == .Text else piece.name))
	}
	for &one, i in c.font_faces[:c.font_face_count] {
		if one.name == hash {
			if one.is_usable {
				return u8(i + 1), true
			}
			is_known = true
		}
	}
	return
}

// Those that no page can give to a font of its own, unless they are in quotes. https://www.w3.org/TR/css-fonts-4/#generic-font-families
@(private)
is_font_keyword :: proc "contextless" (name: string) -> bool {
	for word in ([4]string{"serif", "sans-serif", "monospace", "system-ui"}) {
		if html.same(name, word) {
			return true
		}
	}
	return strings.starts_fold(name, "ui-")
}

// Of all fonts with the name that an element asks for, takes the one that is as strong as its text. Call it once both are known.
@(private)
own_font_put :: proc "contextless" (c: ^Sheets, s: ^Style) {
	first := int(s.own.rule)
	if first == 0 || first > c.font_face_count {
		return
	}
	best := &c.font_faces[first - 1]
	for &one in c.font_faces[first:c.font_face_count] {
		if one.is_usable && one.name == best.name && weight_away(&one, s.weight) <= weight_away(best, s.weight) { // the last one of equals
			best = &one
		}
	}
	s.family, s.own = best.family, best.own
	s.own.rule = u8(first)
}

// How far a font is from what is asked for, with those last that are only taken if there is no other.
// https://www.w3.org/TR/css-fonts-4/#font-style-matching
@(private = "file")
weight_away :: proc "contextless" (one: ^Font_Face, weight: u16) -> int {
	LATER :: 1000
	under, over := int(weight) - int(one.most), int(one.least) - int(weight)
	switch {
	case under <= 0 && over <= 0: return 0
	case weight < 400: return under if under > 0 else LATER + over
	case weight > 500: return over if over > 0 else LATER + under
	case under > 0: return LATER + under
	}
	return over if one.least <= 500 else 2 * LATER + over
}
