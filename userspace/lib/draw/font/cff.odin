#+vet !unused-procedures
package font

import "lib:draw"

/*
The Compact Font Format: outlines, names, and codes. Services 15.9
Sections are those of Adobe Technical Note #5176, "The Compact Font Format Specification", 4 December 2003.
*/
// [doc:services/15#15]

@(private)
STANDARD_STRINGS :: 391 // appendix A
@(private)
OPERANDS_MOST :: 48 // section 4

// Section 5
@(private)
Cff_Index :: struct {
	offsets: []u8, // count + 1 of them
	objects: []u8, // and all that follows them in the file
	count:   int,
	size:    int, // of one offset
}

@(private)
Cff_Private :: struct { // section 15
	default_width: f64,
	nominal_width: f64,
	subrs:         Cff_Index,
}

Cff :: struct {
	file:         []u8,
	strings:      Cff_Index,
	global_subrs: Cff_Index,
	charstrings:  Cff_Index,
	fonts:        Cff_Index, // the Font DICTs of a CID font
	glyphs:       u32,
	matrix_top:   draw.Mat2D,
	has_matrix:   bool,
	is_cid:       bool,
	charset:      int, // offsets in the file, or the small numbers of predefined ones
	encoding:     int,
	font_select:  int,
	private:      Cff_Private, // that of the font below, for a CID font
	font:         int, // -1 if none was read
	font_matrix:  draw.Mat2D,
	font_has:     bool,
}

// `next`: where the file goes on.
@(private)
cff_index_open :: proc "contextless" (file: []u8, at: int) -> (index: Cff_Index, next: int, ok: bool) {
	if at < 0 || at > len(file) - 2 {
		return
	}
	index.count = int(get_u16(file, at))
	if index.count == 0 {
		return index, at + 2, true
	}
	index.size = int(get_u8(file, at + 2))
	start := at + 3
	bytes := (index.count + 1) * index.size
	if index.size < 1 || index.size > 4 || bytes > len(file) - start {
		return
	}
	index.offsets = file[start:][:bytes]
	index.objects = file[start + bytes:]
	end := cff_offset(&index, index.count)
	return index, start + bytes + end, end >= 0 && end <= len(index.objects)
}

// They count from the byte before the objects.
@(private)
cff_offset :: proc "contextless" (index: ^Cff_Index, i: int) -> int {
	value := 0
	for b in index.offsets[i * index.size:][:index.size] {
		value = value << 8 | int(b)
	}
	return value - 1
}

@(private)
cff_object :: proc "contextless" (index: ^Cff_Index, i: int) -> (object: []u8, ok: bool) {
	if i < 0 || i >= index.count {
		return
	}
	from, until := cff_offset(index, i), cff_offset(index, i + 1)
	if from < 0 || until < from || until > len(index.objects) {
		return
	}
	return index.objects[from:until], true
}

// -- DICTs, section 4 --

@(private)
Cff_Dict :: struct {
	data:     []u8,
	at:       int,
	operands: [OPERANDS_MOST]f64,
	count:    int,
}

// The next operator, with 256 added to those of two bytes. Its operands are in the dict.
@(private)
cff_dict_next :: proc "contextless" (d: ^Cff_Dict) -> (operator: int, ok: bool) {
	d.count = 0
	for d.at < len(d.data) {
		b := int(d.data[d.at])
		d.at += 1
		value: f64
		switch b {
		case 12:
			b = 256 + int(get_u8(d.data, d.at))
			d.at += 1
			return b, true
		case 0 ..= 21:
			return b, true
		case 28:
			value = f64(get_i16(d.data, d.at))
			d.at += 2
		case 29:
			value = f64(i32(get_u32(d.data, d.at)))
			d.at += 4
		case 30:
			value = cff_real(d)
		case 32 ..= 246:
			value = f64(b - 139)
		case 247 ..= 250:
			value = f64((b - 247) * 256 + int(get_u8(d.data, d.at)) + 108)
			d.at += 1
		case 251 ..= 254:
			value = f64(-(b - 251) * 256 - int(get_u8(d.data, d.at)) - 108)
			d.at += 1
		case:
			continue // reserved
		}
		if d.count < OPERANDS_MOST {
			d.operands[d.count] = value
			d.count += 1
		}
	}
	return
}

// Decimal digits, two in a byte. Table 5
@(private)
cff_real :: proc "contextless" (d: ^Cff_Dict) -> f64 {
	value, sign := f64(0), f64(1)
	power, exponent, exponent_sign := 0, 0, 1
	after_point, in_exponent := false, false
	loop: for d.at < len(d.data) {
		b := d.data[d.at]
		d.at += 1
		for nibble in ([2]u8{b >> 4, b & 15}) {
			switch nibble {
			case 0 ..= 9:
				if in_exponent {
					exponent = min(exponent * 10 + int(nibble), 1000)
				} else if value < 1e17 {
					value = value * 10 + f64(nibble)
					power -= 1 if after_point else 0
				} else {
					power += 0 if after_point else 1 // past what the number can hold
				}
			case 10: after_point = true
			case 11: in_exponent = true
			case 12: in_exponent, exponent_sign = true, -1
			case 14: sign = -1
			case 15: break loop
			}
		}
	}
	power = clamp(power + exponent * exponent_sign, -400, 400)
	scale := f64(1)
	for _ in 0 ..< abs(power) {
		scale *= 10
	}
	return sign * (value * scale if power > 0 else value / scale)
}

@(private)
cff_int :: proc "contextless" (value: f64) -> int {
	return int(value) if value >= 0 && value < 1 << 31 else -1
}

// -- Opening --

@(private)
cff_open :: proc "contextless" (file: []u8) -> (c: Cff, error: Outline_Error) {
	if len(file) < 4 || file[0] != 1 { // section 6
		return c, .Not_A_Font
	}
	names, tops: Cff_Index
	at: int
	ok: bool
	c.file = file
	if names, at, ok = cff_index_open(file, int(file[2])); !ok || names.count == 0 {
		return c, .Not_A_Font
	}
	if tops, at, ok = cff_index_open(file, at); !ok {
		return c, .Damaged
	}
	if c.strings, at, ok = cff_index_open(file, at); !ok {
		return c, .Damaged
	}
	if c.global_subrs, at, ok = cff_index_open(file, at); !ok {
		return c, .Damaged
	}
	d: Cff_Dict
	if d.data, ok = cff_object(&tops, 0); !ok {
		return c, .Damaged
	}

	charstrings, fonts := -1, -1
	c.font, c.font_select = -1, -1
	c.matrix_top = CFF_MATRIX
	private: [2]int
	for {
		operator, more := cff_dict_next(&d)
		if !more {
			break
		}
		if d.count == 0 {
			continue
		}
		offset := cff_int(d.operands[0])
		switch operator { // table 9
		case 15:       c.charset = offset
		case 16:       c.encoding = offset
		case 17:       charstrings = offset
		case 18:       private = {offset, cff_int(d.operands[1])}
		case 256 + 6:
			if offset != 2 {
				return c, .No_Outlines // Type 1 charstrings
			}
		case 256 + 7:  c.matrix_top, c.has_matrix = cff_matrix(&d)
		case 256 + 30: c.is_cid = true
		case 256 + 36: fonts = offset
		case 256 + 37: c.font_select = offset
		}
	}
	if c.charstrings, _, ok = cff_index_open(file, charstrings); !ok {
		return c, .Damaged
	}
	if c.charstrings.count == 0 {
		return c, .No_Outlines
	}
	c.glyphs = u32(c.charstrings.count)
	if c.is_cid {
		if c.fonts, _, ok = cff_index_open(file, fonts); !ok {
			return c, .Damaged
		}
	} else if c.private, ok = cff_private_open(file, private); !ok {
		return c, .Damaged
	}
	return c, .None
}

@(private)
CFF_MATRIX :: draw.Mat2D{0.001, 0, 0, 0.001, 0, 0}

@(private)
cff_matrix :: proc "contextless" (d: ^Cff_Dict) -> (m: draw.Mat2D, ok: bool) {
	v := &d.operands
	m = {v[0], v[1], v[2], v[3], v[4], v[5]}
	if size := abs(m.a * m.d - m.b * m.c); d.count < 6 || !(size > 0 && size < 1e12) {
		return CFF_MATRIX, false
	}
	return m, true
}

// `place`: size and offset. A font may have none.
@(private)
cff_private_open :: proc "contextless" (file: []u8, place: [2]int) -> (p: Cff_Private, ok: bool) {
	size, offset := place[0], place[1]
	if size == 0 {
		return p, true
	}
	if size < 0 || offset < 0 || offset > len(file) || size > len(file) - offset {
		return
	}
	d := Cff_Dict{data = file[offset:][:size]}
	for {
		operator := cff_dict_next(&d) or_break
		if d.count == 0 {
			continue
		}
		switch operator { // table 23
		case 19:
			p.subrs, _, ok = cff_index_open(file, offset + cff_int(d.operands[0]))
			if !ok {
				return
			}
		case 20: p.default_width = d.operands[0]
		case 21: p.nominal_width = d.operands[0]
		}
	}
	return p, true
}

// Reads the font that a glyph of a CID font belongs to, if it is not the last one. Sections 18 and 19
@(private)
cff_font_choose :: proc "contextless" (c: ^Cff, glyph: u32) -> bool {
	if !c.is_cid {
		return true
	}
	font := cff_glyph_font(c, glyph)
	if font == c.font {
		return true
	}
	c.font = -1
	d := Cff_Dict{data = cff_object(&c.fonts, font) or_return}
	c.font_matrix, c.font_has = CFF_MATRIX, false
	private: [2]int
	for {
		operator := cff_dict_next(&d) or_break
		switch {
		case operator == 18 && d.count >= 2:
			private = {cff_int(d.operands[0]), cff_int(d.operands[1])}
		case operator == 256 + 7:
			c.font_matrix, c.font_has = cff_matrix(&d)
		}
	}
	c.private = cff_private_open(c.file, private) or_return
	c.font = font
	return true
}

@(private)
cff_glyph_font :: proc "contextless" (c: ^Cff, glyph: u32) -> int {
	at := c.font_select
	if at < 0 {
		return 0
	}
	switch get_u8(c.file, at) {
	case 0:
		return int(get_u8(c.file, at + 1 + int(glyph)))
	case 3:
		low, high := 0, int(get_u16(c.file, at + 1)) // the last range that begins at the glyph or before
		for high - low > 1 {
			middle := (low + high) / 2
			if get_u16(c.file, at + 3 + 3 * middle) <= glyph {
				low = middle
			} else {
				high = middle
			}
		}
		return int(get_u8(c.file, at + 3 + 3 * low + 2))
	}
	return 0
}

@(private)
cff_glyph_matrix :: proc "contextless" (c: ^Cff, glyph: u32) -> draw.Mat2D {
	if !c.is_cid || !cff_font_choose(c, glyph) || !c.font_has {
		return c.matrix_top
	}
	return draw.mat2d_concat(c.font_matrix, c.matrix_top) if c.has_matrix else c.font_matrix
}

// -- Names and codes --

// Goes through the glyphs in runs whose names, or CIDs, count up. Section 13
@(private)
Cff_Charset :: struct {
	file:       []u8,
	runs:       [][2]u16, // if it is predefined
	predefined: bool,
	at:         int,
	format:     u32,
	glyph:      int,
	glyphs:     int,
}

@(private)
cff_charset_open :: proc "contextless" (c: ^Cff) -> Cff_Charset {
	s := Cff_Charset{file = c.file, at = c.charset + 1, glyphs = int(c.glyphs)}
	if c.is_cid && c.charset <= 2 {
		s.format = 3 // it must have one. Without it the numbers are the glyphs themselves
		return s
	}
	s.predefined = c.charset >= 0 && c.charset <= 2
	switch c.charset {
	case 0: s.runs = g_charset_adobe[:]
	case 1: s.runs = g_charset_expert[:]
	case 2: s.runs = g_charset_subset[:]
	case:   s.format = get_u8(c.file, c.charset)
	}
	return s
}

// `count` glyphs from `glyph` on have the names from `first` on.
@(private)
cff_charset_next :: proc "contextless" (s: ^Cff_Charset) -> (glyph, first, count: int, ok: bool) {
	if s.glyph >= s.glyphs {
		return
	}
	if s.glyph == 0 { // .notdef is not in the table
		s.glyph = 1
		return 0, 0, 1, true
	}
	glyph = s.glyph
	if s.predefined {
		if len(s.runs) == 0 {
			return
		}
		first, count = int(s.runs[0][0]), int(s.runs[0][1])
		s.runs = s.runs[1:]
	} else {
		if s.format > 3 || s.format != 3 && uint(s.at) >= uint(len(s.file)) {
			return
		}
		first = int(get_u16(s.file, s.at))
		switch s.format {
		case 0: count, s.at = 1, s.at + 2
		case 1: count, s.at = int(get_u8(s.file, s.at + 2)) + 1, s.at + 3
		case 2: count, s.at = int(get_u16(s.file, s.at + 2)) + 1, s.at + 4
		case 3: first, count = glyph, s.glyphs
		}
	}
	count = min(count, s.glyphs - glyph)
	s.glyph += count
	return glyph, first, count, true
}

// The number of the glyph's name, or its CID.
@(private)
cff_glyph_sid :: proc "contextless" (c: ^Cff, glyph: u32) -> int {
	s := cff_charset_open(c)
	for {
		from, first, count := cff_charset_next(&s) or_break
		if int(glyph) >= from && int(glyph) < from + count {
			return first + int(glyph) - from
		}
	}
	return 0
}

@(private)
cff_sid_glyph :: proc "contextless" (c: ^Cff, sid: int) -> (glyph: u32, ok: bool) {
	s := cff_charset_open(c)
	for {
		from, first, count := cff_charset_next(&s) or_break
		if sid >= first && sid < first + count {
			return u32(from + sid - first), true
		}
	}
	return
}

// Section 10
@(private)
cff_string :: proc "contextless" (c: ^Cff, sid: int) -> string {
	if sid < STANDARD_STRINGS {
		return g_cff_strings[max(sid, 0)]
	}
	object, _ := cff_object(&c.strings, sid - STANDARD_STRINGS)
	return string(object)
}

// Nothing for a CID font, which has no names.
cff_glyph_name :: proc "contextless" (c: ^Cff, glyph: u32) -> string {
	return "" if c.is_cid || glyph >= c.glyphs else cff_string(c, cff_glyph_sid(c, glyph))
}

// This looks through all names, so whoever needs many should keep a table.
cff_name_glyph :: proc "contextless" (c: ^Cff, name: string) -> (glyph: u32, ok: bool) {
	if c.is_cid {
		return
	}
	tries := 8 // a sound font has each name once
	for sid in 0 ..< STANDARD_STRINGS + c.strings.count {
		if tries > 0 && cff_string(c, sid) == name {
			tries -= 1
			if glyph, ok = cff_sid_glyph(c, sid); ok {
				return
			}
		}
	}
	return
}

// The glyph with a number in the character collection. In a font that is not a CID font, that is the glyph itself.
cff_cid_glyph :: proc "contextless" (c: ^Cff, cid: u32) -> (glyph: u32, ok: bool) {
	if !c.is_cid {
		return cid, cid < c.glyphs
	}
	return cff_sid_glyph(c, int(cid))
}

// By the font's own encoding. 0, the missing glyph, if there is none. Section 12
cff_code_glyph :: proc "contextless" (c: ^Cff, code: u8) -> u32 {
	if c.is_cid || c.encoding < 0 {
		return 0
	}
	if c.encoding <= 1 {
		sid := cff_encoding_sid(g_encoding_standard[:] if c.encoding == 0 else g_encoding_expert[:], code)
		glyph, _ := cff_sid_glyph(c, sid)
		return glyph
	}
	format, count := get_u8(c.file, c.encoding), int(get_u8(c.file, c.encoding + 1))
	at := c.encoding + 2
	found := u32(0)
	switch format & 0x7F {
	case 0:
		for i in 0 ..< count {
			if get_u8(c.file, at + i) == u32(code) {
				found = u32(i + 1)
			}
		}
		at += count
	case 1:
		glyph := u32(1)
		for i in 0 ..< count {
			first, left := get_u8(c.file, at + 2 * i), get_u8(c.file, at + 2 * i + 1)
			if u32(code) >= first && u32(code) <= first + left {
				found = glyph + u32(code) - first
			}
			glyph += left + 1
		}
		at += 2 * count
	}
	if format & 0x80 != 0 { // glyphs that have more than one code
		for i in 0 ..< int(get_u8(c.file, at)) {
			if get_u8(c.file, at + 1 + 3 * i) == u32(code) {
				if glyph, ok := cff_sid_glyph(c, int(get_u16(c.file, at + 2 + 3 * i))); ok {
					found = glyph
				}
			}
		}
	}
	return found if found < c.glyphs else 0
}

// What Adobe's StandardEncoding calls a code.
cff_standard_name :: proc "contextless" (code: u8) -> string {
	return g_cff_strings[cff_encoding_sid(g_encoding_standard[:], code)]
}

@(private)
cff_encoding_sid :: proc "contextless" (runs: [][3]u16, code: u8) -> int {
	for run in runs {
		if u16(code) >= run[0] && u16(code) < run[0] + run[2] {
			return int(run[1] + u16(code) - run[0])
		}
	}
	return 0
}