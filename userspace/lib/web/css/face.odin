#+vet !unused-procedures
package css

import "lib:checksum"
import "lib:encoding/hex"
import "lib:math"
import "lib:strings"
import "lib:web/html"

/*
@font-face: names that a page gives to fonts, and how large they are to count. https://www.w3.org/TR/css-fonts-4/#font-face-rule

A local() that comes near one of our fonts is that one. A font from the network is not known here: what comes near its name, or else
near the names behind it, stands for it, with the measures that the page gives it, so that a text keeps its place once the font is
there. If there is only a local() that we do not have, the name is passed over.

Limits: a rule only knows the names that came before it. One that has neither a space nor small letters of Latin does not count, and
all letters that the one for a text is not for are from what the names behind it come near.
*/

@(private)
FONT_FACES_MOST :: 128 // our choice. Those beyond do not count
#assert(FONT_FACES_MOST <= int(max(u8)))

@(private = "file")
STRONG_FROM :: 600 // a font is bold from here on

@(private)
Font_Face :: struct {
	name:        u64, // by name_hash_add
	family:      Family,
	is_usable:   bool, // there is a font for it
	has_family:  bool, // else its name comes near none of ours, and another one in font-family says which
	least, most: u16, // how strong it is
	slant:       Slant,
	has_slant:   bool, // the page says that, and does not leave it to the font
	has_leans:   bool, // and it also says an angle
	leans:       [2]f32, // then how far it can lean, in degrees, from and to
	ranges:      [RANGES_MOST][2]u32, // the letters that it is for, from and to
	range_count: int, // 0: all
	own:         Own_Font,
}

@(private = "file")
RANGES_MOST :: 32 // our choice. A font with more of them is taken as if it was for all letters

@(private = "file")
Slant :: enum u8 {
	Normal, Italic, Oblique,
}

// What a page says of the font of an element, if that is one of its own, or if it wants its letters in another size
Own_Font :: struct {
	rule: u8, // the first Font_Face with its name that is usable, from 1 on, or 0 if it is none of the page
	look: Own_Look,
	is_far: bool, // from the network
	is_same: bool, // ours is what there is under its name
	has:  bit_set[Own_Measure; u8], // which of these it says
	size, ascent, descent, gap: f32, // size-adjust or what font-size-adjust makes of it, and the others for a font that is 1 large
	part:  u8, // the Font_Face, from 1 on, if it is only for some letters, or 0. See font_has
	rest:  f32, // `size` for all other letters
	behind: Family, // and the font that those are from
	has_lean: bool, // it has a say in how far its letters lean
	lean:  f32, // then that is it, in place of Style.lean
	weight: u16, // that which it is set to, in place of Style.weight, or 0
}

Own_Measure :: enum u8 {
	Size, Ascent, Descent, Gap,
}

// A page can name a single font of a family.
Own_Look :: enum u8 {
	Any, // all of them are there
	Alone, // one from the network that is not bold. Ours that is stands for what is made of it
	Regular,
	As_It_Is, // the regular one, which the page calls a bold one
	Bold,
}

// How large the letters of an element are
letters_size :: #force_inline proc "contextless" (s: ^Style) -> f32 {
	return s.size * s.own.size if .Size in s.own.has else s.size
}

// How strong they are
letters_weight :: #force_inline proc "contextless" (s: ^Style) -> u16 {
	return s.own.weight if s.own.weight != 0 else s.weight
}

// Whether a font of the page is not for all letters, and the others look different
has_rest :: #force_inline proc "contextless" (s: ^Style) -> bool {
	return s.own.part != 0 && (.Size in s.own.has || s.own.behind != s.family)
}

// The looks of those others
rest_style :: proc "contextless" (s: ^Style) -> (rest: Style) {
	rest = s^
	rest.family, rest.size, rest.own = s.own.behind, s.size * s.own.rest, {}
	return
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
			word := text_of(c, d.first.text)
			one.slant = .Italic if html.same(word, "italic") else .Oblique if html.same(word, "oblique") else .Normal
			one.has_slant = !html.same(word, "auto")
			one.leans, one.has_leans = leans_read(c, d.value)
		case html.same(d.name, "unicode-range"):
			if text := text_of(c, d.value); !range_has(text, 'a') && !range_has(text, ' ') { // https://www.w3.org/TR/css-fonts-4/#first-available-font
				return
			}
			one.range_count = 0
			at := 0
			for ends in range_next(text_of(c, d.value), &at) {
				if one.range_count == len(one.ranges) {
					one.range_count = 0
					break
				}
				one.ranges[one.range_count] = ends
				one.range_count += 1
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
		one.family, one.own.look, one.is_usable, one.has_family = source.family, source.look, true, true
		if source.look == .Bold && !has_weight {
			one.least, one.most = 700, 700
		} else if source.look == .Regular && one.most >= 600 {
			one.own.look = .As_It_Is
		}
	} else if source.is_far {
		one.family, one.has_family = family_named(name)
		one.is_usable, one.own.is_far, one.own.is_same = true, true, is_common(name)
	}
	c.font_face_count += 1
	one.own.part = u8(c.font_face_count) if one.range_count > 0 else 0
	c.font_faces[c.font_face_count - 1] = one
}

// Whether a name is just that of a font that all systems have, and that ours are there for
@(private = "file")
is_common :: proc "contextless" (name: string) -> bool {
	for one in ([?]string{"arial", "helvetica", "times", "times new roman", "courier", "courier new"}) {
		if html.same(name, one) {
			return true
		}
	}
	return false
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

// The angles behind `oblique`, in degrees: one, or from where to where. https://www.w3.org/TR/css-fonts-4/#font-prop-desc
@(private = "file")
leans_read :: proc "contextless" (c: ^Sheets, value: Span) -> (leans: [2]f32, ok: bool) {
	count := 0
	r := Reader{c, int(value.at), int(value.at + value.count)}
	for t := next_solid(&r); t.kind != .End && count < len(leans); t = next_solid(&r) {
		if turn := angle_unit(text_of(c, t.text)) if t.kind == .Dimension else 0; turn != 0 {
			leans[count] = clamp(t.number * turn * 180 / math.PI, -90, 90)
			count += 1
		}
	}
	if count == 1 {
		leans[1] = leans[0]
	}
	return {min(leans[0], leans[1]), max(leans[0], leans[1])}, count > 0
}

// Whether a font of the page that is only for some letters, Own_Font.part, is for this one
font_has :: proc "contextless" (c: ^Sheets, part: u8, letter: rune) -> bool {
	face := &c.font_faces[part - 1]
	for ends in face.ranges[:face.range_count] {
		if u32(letter) >= ends[0] && u32(letter) <= ends[1] {
			return true
		}
	}
	return false
}

// Whether a list of ranges has a letter. https://www.w3.org/TR/css-fonts-4/#unicode-range-desc
range_has :: proc "contextless" (value: string, letter: u32) -> bool {
	at := 0
	for ends in range_next(value, &at) {
		if letter >= ends[0] && letter <= ends[1] {
			return true
		}
	}
	return false
}

@(private = "file")
range_next :: proc "contextless" (value: string, place: ^int) -> (ends: [2]u32, ok: bool) {
	for place^ < len(value) {
		at := place^
		end := at
		for end < len(value) && value[end] != ',' {
			end += 1
		}
		part := strings.trim_controls(value[at:end])
		place^ = end + 1
		if len(part) < 3 || part[0] != 'U' && part[0] != 'u' || part[1] != '+' {
			continue
		}
		ends = {}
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
		return ends, true
	}
	return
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

// Of all fonts with the name that an element asks for, takes the one that leans and is as strong as its text, and finds how large its
// letters are. Call it once all of that is known.
@(private)
own_font_put :: proc "contextless" (c: ^Sheets, s: ^Style) {
	first, behind := int(s.own.rule), s.own.behind
	s.own = {}
	if first > 0 && first <= c.font_face_count {
		best := &c.font_faces[first - 1]
		has_lighter := best.most < STRONG_FROM
		for &one in c.font_faces[first:c.font_face_count] {
			if !one.is_usable || one.name != best.name {
				continue
			}
			has_lighter ||= one.most < STRONG_FROM
			if face_away(&one, s) <= face_away(best, s) { // the last one of equals
				best = &one
			}
		}
		s.family, s.own = best.family if best.has_family else s.family, best.own
		s.own.rule = u8(first)
		if best.own.is_far && best.most < STRONG_FROM {
			s.own.look = .Alone
		} else if best.own.is_far && best.least >= STRONG_FROM && has_lighter {
			s.own.look = .Bold
		}
		s.own.rest, s.own.behind = 1, behind
		if best.own.is_far {
			axes_put(s, best)
		}
	}
	if s.adjust.is_on {
		adjust_put(c, s)
	}
}

// How far a font is from what is asked for. How it leans counts more than how strong it is, and one that is oblique is no italic one.
// https://www.w3.org/TR/css-fonts-4/#font-style-matching https://github.com/w3c/csswg-drafts/issues/9389
@(private = "file")
face_away :: proc "contextless" (one: ^Font_Face, s: ^Style) -> int {
	FAR :: 10_000 // more than any weight_away
	order: [Slant]int
	#partial switch s.word[.Font_Style] {
	case .Italic:
		order = {.Italic = 0, .Oblique = 1, .Normal = 2}
		if s.word[.Synthesis_Style] == .Oblique_Only {
			order = {.Italic = 0, .Normal = 1, .Oblique = 2}
		}
	case .Oblique: order = {.Oblique = 0, .Normal = 1, .Italic = 2}
	case:          order = {.Normal = 0, .Oblique = 1, .Italic = 2}
	}
	return order[one.slant] * FAR + weight_away(one, s.weight)
}

// The same for how strong it is alone, with those last that are only taken if there is no other.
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

// -- font-size-adjust: https://www.w3.org/TR/css-fonts-4/#font-size-adjust-prop --

// How large a part of a letter is to be for the size of its font, whichever font that is
Size_Adjust :: struct {
	is_on:     bool, // else it is `none`
	from_font: bool, // as the font of the element has it. Only until that is known
	by:        Adjust_By,
	number:    f32,
}

Adjust_By :: enum u8 {
	Ex_Height, Cap_Height, Ch_Width, Ic_Width, Ic_Height,
}

@(private, rodata)
adjust_names := [Adjust_By]string {
	.Ex_Height = "ex-height", .Cap_Height = "cap-height", .Ch_Width = "ch-width", .Ic_Width = "ic-width", .Ic_Height = "ic-height",
}

@(private = "file")
ADJUST_FROM_FONT :: 0x100 // in Decl.color, beside the Adjust_By

// none | <name>? [ from-font | <number> ]
@(private)
adjust_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> (d: Decl, ok: bool) {
	if len(pieces) == 0 || len(pieces) > 2 {
		return
	}
	for piece in pieces {
		if piece.comma || piece.slash {
			return
		}
	}
	d = pieces[len(pieces) - 1].d
	if len(pieces) == 1 && d.kind == .Word && d.word == .None {
		return d, true
	}
	by := Adjust_By.Ex_Height
	if len(pieces) == 2 {
		is_known := false
		for name, one in adjust_names {
			if html.same(text_of(c, pieces[0].name), name) {
				by, is_known = one, true
			}
		}
		if !is_known {
			return
		}
	}
	if html.same(text_of(c, pieces[len(pieces) - 1].name), "from-font") {
		return {kind = .Number, color = u32(by) | ADJUST_FROM_FONT}, true
	}
	d.color = u32(by)
	return d, d.kind == .Number && (d.number >= 0 || d.computed)
}

@(private)
adjust_of :: proc "contextless" (d: ^Decl) -> (a: Size_Adjust) {
	if d.kind != .Number {
		return
	}
	return {true, d.color & ADJUST_FROM_FONT != 0, Adjust_By(d.color & 0xFF), max(d.number, 0)}
}

// It counts in place of size-adjust.
@(private = "file")
adjust_put :: proc "contextless" (c: ^Sheets, s: ^Style) {
	SIZE :: 200 // our choice: large enough that the whole pixels of a letter say how wide it is
	s.own.has -= {.Size}
	m := letter_sizes_assumed(SIZE)
	if c.letters != nil {
		// Nobody knows a font that is still to come, and the letters of ours say nothing about it
		if known := c.letters(c.user_ptr, s.family, s.own, SIZE); !s.own.is_far || s.own.is_same || known.is_come {
			m = known
		}
	}
	part := adjust_part(m, s.adjust.by) / SIZE
	if s.adjust.from_font {
		s.adjust.from_font, s.adjust.number = false, part
	}
	s.own.size = s.adjust.number / part if part > 0 else 1
	s.own.has += {.Size}
	if s.own.part != 0 { // these letters are from ours
		part = adjust_part(c.letters(c.user_ptr, s.own.behind, {}, SIZE) if c.letters != nil else letter_sizes_assumed(SIZE), s.adjust.by) / SIZE
		s.own.rest = s.adjust.number / part if part > 0 else 1
	}
}

// The part of a letter that font-size-adjust goes by
@(private = "file")
adjust_part :: proc "contextless" (m: Letter_Sizes, by: Adjust_By) -> f32 {
	switch by {
	case .Ex_Height:  return m.high
	case .Cap_Height: return m.capital
	case .Ch_Width:   return m.wide
	case .Ic_Width, .Ic_Height: return m.full // no font here has a height of its own for those
	}
	return 0
}

// -- font-variation-settings: https://www.w3.org/TR/css-fonts-4/#font-variation-settings-def --

// How an element sets the axes of a variable font. None of ours is one, so only those count that say what stands for it.
Axes :: struct {
	text:   Span, // all of them, or nothing for `normal`
	has:    bit_set[Axis; u8],
	values: [Axis]f32,
}

Axis :: enum u8 {
	Weight, // as font-weight
	Slant, // in degrees to the left
}

// normal | [ <string> <number> ]#
@(private)
axes_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> (d: Decl, ok: bool) {
	if len(pieces) == 1 && pieces[0].d.kind == .Word && pieces[0].d.word == .Normal {
		return pieces[0].d, true
	}
	if len(pieces) == 0 || len(pieces) % 2 != 0 {
		return
	}
	for &piece, i in pieces {
		if piece.slash || piece.comma != (i > 0 && i % 2 == 0) {
			return
		}
		if i % 2 != 0 {
			if piece.d.kind != .Number {
				return
			}
			continue
		}
		tag := text_of(c, piece.d.span)
		if piece.d.kind != .Text || piece.d.unit != .Q || len(tag) != 4 { // .Q: a string, see pieces_read
			return
		}
		for char in transmute([]u8)tag {
			if char < ' ' || char > '~' {
				return
			}
		}
	}
	last := pieces[len(pieces) - 1].text
	return {kind = .Text, span = span(int(pieces[0].text.at), int(last.at + last.count))}, true
}

@(private)
axes_of :: proc "contextless" (c: ^Sheets, d: ^Decl, sizes: ^Sizes) -> (a: Axes) {
	if d.kind != .Text {
		return
	}
	a.text = d.span
	pieces: [PIECES_MOST]Piece
	count, ok := pieces_read(c, int(d.span.at), int(d.span.at + d.span.count), sizes, &pieces)
	for i := 0; ok && i + 1 < count; i += 2 { // the last one of a name counts
		switch text_of(c, pieces[i].d.span) {
		case "wght": a.values[.Weight], a.has = pieces[i + 1].d.number, a.has + {.Weight}
		case "slnt": a.values[.Slant], a.has = pieces[i + 1].d.number, a.has + {.Slant}
		}
	}
	return
}

/*
What a font from the network does by itself, for the one that stands for it. An axis counts if the page says from where to where it
goes, as a font without one ignores what it is set to. One that only leans to the left is not taken for that: such a range has the sign
that OpenType has, which is the other way around. If the page does not say how the font leans, it can have an axis for that, whose end
nobody knows before the font is there.
*/
@(private = "file")
axes_put :: proc "contextless" (s: ^Style, face: ^Font_Face) {
	LEAN_UNKNOWN_MOST :: 10 // our choice: the axis of many fonts ends there
	if .Weight in s.axes.has && face.least < face.most {
		s.own.weight = u16(clamp(s.axes.values[.Weight], f32(face.least), f32(face.most)))
	}
	style := s.word[.Font_Style]
	if style == .Italic && s.word[.Synthesis_Style] == .Oblique_Only { // it wants nothing that only leans
		return
	}
	if face.has_leans {
		lean := s.lean if style == .Oblique else LEAN_USUAL if style == .Italic else 0
		if .Slant in s.axes.has && face.leans[0] < face.leans[1] && face.leans[1] > 0 {
			lean = -s.axes.values[.Slant]
		}
		s.own.lean, s.own.has_lean = clamp(lean, face.leans[0], face.leans[1]), true
	} else if !face.has_slant && style == .Oblique && s.lean != LEAN_USUAL && s.word[.Synthesis_Style] != .None {
		s.own.lean, s.own.has_lean = clamp(s.lean, -LEAN_UNKNOWN_MOST, LEAN_UNKNOWN_MOST), true
	}
}
