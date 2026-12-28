#+vet !unused-procedures
package lib_pdf

import "base:intrinsics"
import "lib:draw/font"
import "lib:dsa"
import "lib:strings"

/*
What a font says about its text, 9.5 to 9.10: which codes a string has, how wide each is, and which letters it
stands for. What the glyphs look like is not here.
*/

FONTS_MOST    :: 64 // our choice, at a time
CMAP_BYTES    :: 2 << 20 // our choice
PROGRAM_BYTES :: 64 << 10 // of a Type 1 font, to find its encoding

Font :: struct {
	key:          u64,
	is_composite: bool, // 9.7
	is_vertical:  bool,
	is_type3:     bool,
	is_unicode:   bool, // the codes are UTF-16, and what they are in the font is not known
	ascent:       f64, // of the size
	descent:      f64, // less than 0
	hang, drop:   f64, // of vertical writing: from the top to the origin, and to the next one
	width:        f64, // of all that have none of their own
	widths:       []f32, // simple: by the code
	letters:      []u16, // simple: by the code
	spaces:       []Code_Space, // the others are of composite ones, sorted
	cids:         []Cid_Range,
	cid_widths:   []Width_Range,
	unicode:      []Letter_Range, // of either kind
}

Letters :: struct {
	letters: [5]rune,
	count:   int, // 0 if nobody knows
}

@(private)
Code_Space :: struct {
	low, high: u32,
	bytes:     int,
}

@(private)
Cid_Range :: struct {
	low, high, cid: u32,
}

@(private)
Width_Range :: struct {
	low, high: u32,
	width:     f32,
}

@(private)
Letter_Range :: struct {
	low, high: u32,
	count:     u16,
	units:     [5]u16, // UTF-16. The last one counts up
}

@(private)
Font_Cache :: struct {
	arena:      dsa.Arena,
	generation: int, // everything goes at once, when there is no more room
	count:      int,
	fonts:      [FONTS_MOST]Font,
}

@(private)
Font_Handle :: struct {
	generation, index: int, // from 1 on
}

@(private)
Standard_Font :: enum u8 {
	Sans,
	Sans_Bold,
	Serif,
	Serif_Bold,
	Serif_Italic,
	Serif_Bold_Italic,
	Mono,
	Symbol,
	Dingbats,
}

// The current font, valid until the next call, or nil if there is none.
@(private)
font_of :: proc "contextless" (w: ^Walk, s: ^State) -> ^Font {
	d := w.d
	c := &d.fonts
	if s.font_at.index > 0 && s.font_at.generation == c.generation {
		return &c.fonts[s.font_at.index - 1]
	}
	if s.font.kind == .None {
		return nil
	}
	key := u64(s.font.number) if s.font.kind == .Reference else dsa_hash(s.font.data)
	index := 0
	for ; index < c.count; index += 1 {
		if c.fonts[index].key == key {
			break
		}
	}
	if index == c.count {
		dict := resolve(d, s.font)
		if dict.kind != .Dict {
			return nil
		}
		if c.count == FONTS_MOST || c.arena.used > len(c.arena.memory) / 4 * 3 {
			c.arena.used, c.count = 0, 0
			c.generation += 1
			index = 0
		}
		temp := dsa.arena_temp_begin(&d.arena)
		defer dsa.arena_temp_end(temp)
		f := &c.fonts[index]
		intrinsics.mem_zero(f, size_of(Font))
		f.key = key
		font_load(d, f, hold(d, dict))
		c.count += 1
	}
	s.font_at = {c.generation, index + 1}
	return &c.fonts[index]
}

// FNV-1a, with a bit that no number of an object has.
@(private)
dsa_hash :: proc "contextless" (bytes: []u8) -> u64 {
	hash := u64(0xCBF29CE484222325)
	for c in bytes {
		hash = (hash ~ u64(c)) * 0x100000001B3
	}
	return hash | 1 << 63
}

@(private)
font_load :: proc "contextless" (d: ^Document, f: ^Font, dict: Value) {
	subtype := get(d, dict, "Subtype")
	f.is_composite = name_is(subtype, "Type0")
	f.is_type3 = name_is(subtype, "Type3")
	f.ascent, f.descent = 0.75, -0.25
	below := dict
	if f.is_composite {
		at := 0
		first, _ := item_get(d, get(d, dict, "DescendantFonts"), &at)
		below = hold(d, first)
	}
	descriptor := hold(d, get(d, below, "FontDescriptor"))
	up, down := get(d, descriptor, "Ascent"), get(d, descriptor, "Descent")
	if is_number(up) && up.number > 300 && up.number < 1500 {
		f.ascent = up.number / 1000
	}
	if is_number(down) && down.number != 0 && abs(down.number) < 800 {
		f.descent = -abs(down.number) / 1000 // some have forgotten the sign
	}
	if f.is_composite {
		composite_load(d, f, dict, below)
	} else {
		simple_load(d, f, dict, descriptor)
	}
	to_unicode := get(d, dict, "ToUnicode")
	if to_unicode.kind == .Stream {
		f.unicode = cmap_load(d, to_unicode, Letter_Range, nil)
	} else if to_unicode.kind == .Name && f.is_composite && len(f.cids) == 0 {
		f.is_unicode = true // Identity, so it already is
	}
}

// -- Simple ones, 9.6 --

@(private)
simple_load :: proc "contextless" (d: ^Document, f: ^Font, dict, descriptor: Value) {
	arena := &d.fonts.arena
	f.letters = ([^]u16)(raw_data(dsa.arena_push(arena, 256 * size_of(u16), 16)))[:256]
	f.widths = ([^]f32)(raw_data(dsa.arena_push(arena, 256 * size_of(f32), 16)))[:256]
	buffer: [128]u8
	standard := font_standard(name_text(get(d, dict, "BaseFont"), buffer[:]), integer(get(d, descriptor, "Flags")))

	encoding := hold(d, get(d, dict, "Encoding"))
	base := encoding if encoding.kind == .Name else get(d, encoding, "BaseEncoding")
	switch {
	case name_is(base, "WinAnsiEncoding"):  copy(f.letters, WIN_LETTERS[:])
	case name_is(base, "MacRomanEncoding"): copy(f.letters, MAC_LETTERS[:])
	case standard == .Symbol:               copy(f.letters, SYMBOL_LETTERS[:])
	case standard == .Dingbats:             copy(f.letters, DINGBAT_LETTERS[:])
	case name_is(get(d, dict, "Subtype"), "TrueType"):
		copy(f.letters, WIN_LETTERS[:]) // it is in the font, and this is what most mean
	case:
		copy(f.letters, STANDARD_LETTERS[:])
		if program := get(d, descriptor, "FontFile3"); program.kind == .Stream {
			program_letters(d, f, program)
		} else {
			program_encoding(d, f, get(d, descriptor, "FontFile"))
		}
	}
	signs: [256]u8 // which sign of the last two a code is
	for &sign, i in signs {
		sign = u8(i)
	}
	at, code := 0, 0
	differences := get(d, encoding, "Differences") // 9.6.6.1
	for v in item_get(d, differences, &at) {
		if v.kind == .Name {
			if code >= 0 && code < 256 {
				name := name_text(v, buffer[:])
				f.letters[code] = glyph_letter(name, code)
				if standard >= .Symbol {
					if sign, ok := sign_find(standard, name, f.letters[code]); ok {
						signs[code] = sign
						f.letters[code] = DINGBAT_LETTERS[sign] if standard == .Dingbats else SYMBOL_LETTERS[sign]
					}
				}
			}
			code += 1
		} else {
			code = integer(v, 256)
		}
	}

	unit := 0.001
	if f.is_type3 {
		m: [6]f64
		if numbers_get(d, get(d, dict, "FontMatrix"), m[:]) == 6 {
			unit = m[0] if m[0] != 0 else m[1]
		}
		unit = clamp(abs(unit), 1e-6, 10)
	}
	widths := get(d, dict, "Widths")
	if widths.kind != .Array {
		for letter, i in f.letters {
			f.widths[i] = f32(SIGN_WIDTHS[int(standard) - int(Standard_Font.Symbol)][signs[i]]) / 1000 if standard >= .Symbol else standard_width(standard, letter)
		}
		return
	}
	missing := f32(get(d, descriptor, "MissingWidth").number * unit)
	for &width in f.widths {
		width = missing
	}
	first := integer(get(d, dict, "FirstChar"))
	at = 0
	for i := first; i < 256; i += 1 {
		v := item_get(d, widths, &at) or_break
		if i >= 0 {
			f.widths[i] = f32(clamp(v.number * unit, -100, 100))
		}
	}
}

@(private)
contains_any_case :: proc "contextless" (text, what: string) -> bool {
	outer: for i in 0 ..= len(text) - len(what) {
		for k in 0 ..< len(what) {
			if text[i + k] | 32 != what[k] {
				continue outer
			}
		}
		return true
	}
	return false
}

// The one of the standard 14, 9.6.2.2, that is most like a font.
@(private)
font_standard :: proc "contextless" (name: string, flags: int) -> Standard_Font {
	is_bold := contains_any_case(name, "bold")
	is_italic := contains_any_case(name, "italic") || contains_any_case(name, "oblique")
	switch {
	case contains_any_case(name, "dingbats"):                                                  return .Dingbats
	case name == "Symbol" || (len(name) > 7 && name[6:] == "+Symbol"):                         return .Symbol
	case contains_any_case(name, "courier") || flags & 1 != 0:                                 return .Mono // Table 123
	case contains_any_case(name, "helvetica") || contains_any_case(name, "arial"):
	case contains_any_case(name, "times") || flags & 2 != 0:
		return .Serif_Bold_Italic if is_bold && is_italic else .Serif_Bold if is_bold else .Serif_Italic if is_italic else .Serif
	}
	return .Sans_Bold if is_bold else .Sans
}

@(private)
standard_width :: proc "contextless" (font: Standard_Font, letter: u16) -> f32 {
	if font == .Mono {
		return 0.6
	}
	low, high := 0, len(WIDTH_LETTERS)
	for low < high {
		middle := (low + high) / 2
		if WIDTH_LETTERS[middle] < letter {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return f32(WIDTHS[font][low]) / 1000 if low < len(WIDTH_LETTERS) && WIDTH_LETTERS[low] == letter else 0
}

// The place that a glyph has in Symbol or ZapfDingbats.
@(private)
sign_find :: proc "contextless" (standard: Standard_Font, name: string, letter: u16) -> (sign: u8, ok: bool) {
	if standard == .Symbol {
		for other, i in SYMBOL_LETTERS {
			if letter != 0 && other == letter {
				return u8(i), true
			}
		}
		return
	}
	number := 0
	for i in 1 ..< len(name) {
		if !strings.is_digit(name[i]) || i > 3 {
			return
		}
		number = number * 10 + int(name[i] - '0')
	}
	if number > 0 && name[0] == 'a' {
		for other, i in DINGBAT_NAMES {
			if int(other) == number {
				return u8(i), true
			}
		}
	}
	return
}

// The letters of a font in the compact format, whose codes only it knows. 9.6.6.2
@(private)
program_letters :: proc "contextless" (d: ^Document, f: ^Font, program: Value) {
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	stream, ok := stream_open(d, program)
	if !ok || stream.codec != .None {
		return
	}
	bytes := dsa.arena_reserve(&d.arena, (len(d.arena.memory) - d.arena.used) / 2, 16)
	count, whole := stream_load(d, &stream, bytes)
	if !whole {
		return
	}
	face, error := font.face_open(bytes[:count])
	if error != .None || face.kind != .Cff || face.cff.is_cid {
		return
	}
	charge(d, 1 << 16)
	for &letter, code in f.letters {
		letter = 0
		if glyph := font.cff_code_glyph(&face.cff, u8(code)); glyph != 0 {
			letter = glyph_letter(font.cff_glyph_name(&face.cff, glyph), code)
		}
	}
}

// The encoding that a Type 1 font has itself, which it says in clear text: "dup 65 /A put", again and again. 9.6.6.2
@(private)
program_encoding :: proc "contextless" (d: ^Document, f: ^Font, program: Value) {
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	stream, ok := stream_open(d, program)
	if !ok {
		return
	}
	text := dsa.arena_reserve(&d.arena, PROGRAM_BYTES, 16)
	count, _ := stream_load(d, &stream, text)
	text = text[:count]
	if end := bytes_find(text, 0, "eexec"); end >= 0 {
		text = text[:end]
	}
	at := bytes_find(text, 0, "/Encoding")
	if at < 0 {
		return
	}
	at += len("/Encoding")
	buffer: [128]u8
	before: Value
	is_clear := false
	for {
		v: Value
		v, at, _ = value_read(text, at)
		if v.kind == .None || (v.kind == .Word && (string(v.data) == "def" || string(v.data) == "readonly" || string(v.data) == "StandardEncoding")) {
			break
		}
		if !is_clear { // what the font has takes the place of all of the standard one
			intrinsics.mem_zero(raw_data(f.letters), len(f.letters) * size_of(u16))
			is_clear = true
		}
		if v.kind == .Name && before.kind == .Integer && before.number >= 0 && before.number < 256 {
			f.letters[int(before.number)] = glyph_letter(name_text(v, buffer[:]), int(before.number))
		}
		before = v
	}
}

// -- Names of glyphs --

// The letter that a glyph is for by its name, or 0. The ways to write one are those of the Adobe Glyph List.
@(private)
glyph_letter :: proc "contextless" (name: string, code: int) -> u16 {
	name := name
	for i in 1 ..< len(name) {
		if name[i] == '.' { // such as in "a.sc"
			name = name[:i]
			break
		}
	}
	if letter := name_letter(name); letter != 0 {
		return letter
	}
	switch name {
	case "f_f":   return 0xFB00
	case "f_i":   return 0xFB01
	case "f_l":   return 0xFB02
	case "f_f_i": return 0xFB03
	case "f_f_l": return 0xFB04
	}
	if len(name) == 7 && name[:3] == "uni" {
		return u16(hex_value(name[3:]))
	}
	if len(name) == 5 && name[0] == 'u' {
		if value := hex_value(name[1:]); value != 0 {
			return u16(value)
		}
	}
	// "a65" and the like, where the number is the code, for fonts that somebody made out of pictures
	digits := len(name)
	value := 0
	scale := 1
	for digits > 0 && strings.is_digit(name[digits - 1]) && scale < 10000 {
		digits -= 1
		value += int(name[digits] - '0') * scale
		scale *= 10
	}
	if digits > 0 && digits <= 2 && scale > 1 && value == code && code > ' ' && code < 0x7F {
		return STANDARD_LETTERS[code]
	}
	return 0
}

@(private)
hex_value :: proc "contextless" (text: string) -> (value: int) {
	for i in 0 ..< len(text) {
		c := text[i]
		switch c {
		case '0' ..= '9': value = value * 16 + int(c - '0')
		case 'A' ..= 'F': value = value * 16 + int(c - 'A') + 10
		case 'a' ..= 'f': value = value * 16 + int(c - 'a') + 10
		case:             return 0
		}
	}
	return
}

@(private)
name_letter :: proc "contextless" (name: string) -> u16 {
	names := GLYPH_NAMES
	low, high := 0, len(names) // both at the beginning of an entry
	for low < high {
		from := (low + high) / 2
		for from > low && names[from - 1] > ' ' {
			from -= 1
		}
		colon := from
		for names[colon] != ':' {
			colon += 1
		}
		end := colon
		for names[end] > ' ' {
			end += 1
		}
		switch found := names[from:colon]; {
		case found == name: return u16(hex_value(names[colon + 1:end]))
		case found < name:  low = end + 1
		case:               high = from
		}
	}
	return 0
}

// -- Composite ones, 9.7 --

@(private)
composite_load :: proc "contextless" (d: ^Document, f: ^Font, dict, below: Value) {
	encoding := hold(d, get(d, dict, "Encoding"))
	if encoding.kind == .Stream {
		f.spaces = cmap_load(d, encoding, Code_Space, nil)
		f.cids = cmap_load(d, encoding, Cid_Range, &f.is_vertical)
	} else {
		buffer: [64]u8
		name := name_text(encoding, buffer[:])
		f.is_vertical = len(name) > 0 && name[len(name) - 1] == 'V'
		f.is_unicode = contains_any_case(name, "ucs2") || contains_any_case(name, "utf16")
	}
	f.width = clamp(f64(integer(get(d, below, "DW"), 1000)) / 1000, 0, 100)
	f.hang, f.drop = 0.88, -1
	two: [2]f64
	if numbers_get(d, get(d, below, "DW2"), two[:]) == 2 {
		f.hang, f.drop = clamp(two[0] / 1000, -10, 10), clamp(two[1] / 1000, -10, 10)
	}
	// 9.7.4.3
	list := list_begin(d, Width_Range)
	widths := get(d, below, "W")
	at := 0
	for {
		first := item_get(d, widths, &at) or_break
		second := item_get(d, widths, &at) or_break
		low := u32(clamp(integer(first), 0, 0xFFFF))
		if second.kind != .Array {
			width := item_get(d, widths, &at) or_break
			list_put(&list, Width_Range{low, u32(clamp(integer(second), 0, 0xFFFF)), f32(clamp(width.number / 1000, -100, 100))})
			continue
		}
		i := 0
		for width in item_get(d, second, &i) {
			list_put(&list, Width_Range{low, low, f32(clamp(width.number / 1000, -100, 100))})
			low += 1
		}
	}
	f.cid_widths = list_end(&list)
	dsa.sort(f.cid_widths, proc "contextless" (a, b: ^Width_Range) -> bool {return a.low < b.low})
}

// A list in the arena of the fonts, where nothing else may go until it ends.
@(private)
List :: struct($T: typeid) {
	arena: ^dsa.Arena,
	items: []T, // room for them
	count: int,
}

@(private)
list_begin :: proc "contextless" (d: ^Document, $T: typeid) -> (list: List(T)) {
	list.arena = &d.fonts.arena
	list.arena.used = min((list.arena.used + 15) &~ 15, len(list.arena.memory))
	room := list.arena.memory[list.arena.used:]
	list.items = ([^]T)(raw_data(room))[:len(room) / size_of(T)]
	return
}

@(private)
list_put :: proc "contextless" (list: ^List($T), item: T) {
	if list.count < len(list.items) {
		list.items[list.count] = item
		list.count += 1
	}
}

@(private)
list_end :: proc "contextless" (list: ^List($T)) -> []T {
	list.arena.used += list.count * size_of(T)
	return list.items[:list.count]
}

/*
What a CMap says, 9.7.5 and 9.10.3, of one of the three things that can be asked. It is a program, but the part
that matters are lists between two words.
*/
@(private)
cmap_load :: proc "contextless" (d: ^Document, v: Value, $T: typeid, is_vertical: ^bool) -> []T {
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	list := list_begin(d, T)
	stream, ok := stream_open(d, v)
	if !ok {
		return nil
	}
	room := min(CMAP_BYTES, (len(d.arena.memory) - d.arena.used) / 2)
	text := dsa.arena_reserve(&d.arena, room, 16)
	count, _ := stream_load(d, &stream, text)
	text = text[:count]
	if is_vertical != nil {
		is_vertical^ = integer(get(d, v, "WMode")) == 1
	}
	mode: enum {None, Space, Letter, Letters, Cid, Cids}
	values: [3]Value
	at, have := 0, 0
	for {
		value: Value
		before := at
		value, at, _ = value_read(text, at)
		if value.kind == .None || !charge(d, at - before) {
			break
		}
		if value.kind == .Word {
			switch string(value.data) {
			case "begincodespacerange": mode = .Space
			case "beginbfchar":         mode = .Letter
			case "beginbfrange":        mode = .Letters
			case "begincidchar":        mode = .Cid
			case "begincidrange":       mode = .Cids
			case:                       mode = .None
			}
			have = 0
			continue
		}
		if mode == .None {
			continue
		}
		values[have] = value
		have += 1
		if have < (3 if mode == .Letters || mode == .Cids else 2) {
			continue
		}
		have = 0
		low, _ := code_value(values[0])
		high := low
		if mode != .Letter && mode != .Cid {
			high, _ = code_value(values[1])
		}
		if high < low {
			continue
		}
		when T == Code_Space {
			_, bytes := code_value(values[0])
			if mode == .Space && bytes > 0 {
				list_put(&list, Code_Space{low, high, bytes})
			}
		} else when T == Cid_Range {
			if mode == .Cid || mode == .Cids {
				list_put(&list, Cid_Range{low, high, u32(clamp(integer(values[1 if mode == .Cid else 2]), 0, 0xFFFF))})
			}
		} else {
			if mode == .Letter {
				list_put(&list, letters_read(low, low, values[1]))
			} else if mode == .Letters {
				if values[2].kind == .Array { // one for each
					i := 0
					for item in item_next(d, values[2], &i) {
						list_put(&list, letters_read(low, low, item))
						if low == high {
							break
						}
						low += 1
					}
				} else {
					list_put(&list, letters_read(low, high, values[2]))
				}
			}
		}
	}
	all := list_end(&list)
	when T != Code_Space {
		dsa.sort(all, proc "contextless" (a, b: ^T) -> bool {return a.low < b.low})
	}
	return all
}

@(private)
code_value :: proc "contextless" (v: Value) -> (code: u32, bytes: int) {
	at := 0
	for bytes < 4 {
		c := string_byte(v, &at) or_break
		code = code << 8 | u32(c)
		bytes += 1
	}
	return
}

@(private)
letters_read :: proc "contextless" (low, high: u32, v: Value) -> (r: Letter_Range) {
	r.low, r.high = low, high
	if v.kind == .Name {
		buffer: [64]u8
		r.units[0], r.count = glyph_letter(name_text(v, buffer[:]), -1), 1
		return
	}
	at := 0
	for int(r.count) < len(r.units) {
		first := string_byte(v, &at) or_break
		second, more := string_byte(v, &at)
		r.units[r.count] = u16(first) << 8 | u16(second) if more else u16(first)
		r.count += 1
	}
	return
}

// The range that has a code, which is most often the last one that begins before it.
@(private)
range_find :: proc "contextless" (ranges: []$T, code: u32) -> ^T {
	low, high := 0, len(ranges)
	for low < high {
		middle := (low + high) / 2
		if ranges[middle].low <= code {
			low = middle + 1
		} else {
			high = middle
		}
	}
	for i := low - 1; i >= max(low - 4, 0); i -= 1 {
		if code <= ranges[i].high {
			return &ranges[i]
		}
	}
	return nil
}

// The next code of a string, and how many bytes it has, which is 0 at the end. 9.7.6.2
@(private)
code_next :: proc "contextless" (f: ^Font, text: Value, at: ^int) -> (code: u32, bytes: int) {
	c, ok := string_byte(text, at)
	if !ok {
		return
	}
	code, bytes = u32(c), 1
	if !f.is_composite {
		return
	}
	if len(f.spaces) == 0 {
		c, ok = string_byte(text, at)
		code = code << 8 | u32(c)
		bytes = 2
		if f.is_unicode && code >= 0xD800 && code < 0xDC00 {
			c, _ = string_byte(text, at)
			code = code << 8 | u32(c)
			c, _ = string_byte(text, at)
			code = code << 8 | u32(c)
			bytes = 4
		}
		return
	}
	shortest := 4
	for {
		for s in f.spaces {
			shortest = min(shortest, s.bytes)
			if s.bytes != bytes {
				continue
			}
			is_in := true
			for i in 0 ..< uint(bytes) { // each byte is in a range of its own
				one := code >> (8 * i) & 0xFF
				is_in &&= one >= s.low >> (8 * i) & 0xFF && one <= s.high >> (8 * i) & 0xFF
			}
			if is_in {
				return
			}
		}
		if bytes == 4 {
			break
		}
		// Go on only if there is a longer one that may still fit.
		is_open := false
		for s in f.spaces {
			if s.bytes > bytes {
				shift := uint(8 * (s.bytes - 1))
				first := code >> uint(8 * (bytes - 1)) & 0xFF
				is_open ||= first >= s.low >> shift & 0xFF && first <= s.high >> shift & 0xFF
			}
		}
		if !is_open && bytes >= shortest {
			break
		}
		if c, ok = string_byte(text, at); !ok {
			break
		}
		code = code << 8 | u32(c)
		bytes += 1
	}
	return
}

@(private)
cid_of :: proc "contextless" (f: ^Font, code: u32) -> u32 {
	if len(f.cids) == 0 {
		return code
	}
	r := range_find(f.cids, code)
	return r.cid + code - r.low if r != nil else 0
}

// Of the size of the font
@(private)
width_of :: proc "contextless" (f: ^Font, cid: u32) -> f64 {
	if !f.is_composite {
		return f64(f.widths[cid & 0xFF])
	}
	if f.is_unicode && len(f.cids) == 0 && len(f.unicode) == 0 {
		return f.width / 2 if cid < 0x250 else f.width // the widths are by numbers that nobody here knows
	}
	r := range_find(f.cid_widths, cid)
	return f64(r.width) if r != nil else f.width
}

// 9.10.2
@(private)
letters_of :: proc "contextless" (f: ^Font, code: u32) -> (l: Letters) {
	if r := range_find(f.unicode, code); r != nil && r.count > 0 {
		units := r.units
		units[r.count - 1] += u16(code - r.low)
		for i := 0; i < int(r.count); i += 1 {
			unit := rune(units[i])
			if unit >= 0xD800 && unit < 0xDC00 && i + 1 < int(r.count) {
				i += 1
				unit = 0x10000 + (unit - 0xD800) << 10 + (rune(units[i]) - 0xDC00) & 0x3FF
			}
			letter_put(&l, unit)
		}
		if l.count > 0 {
			return
		}
	}
	if f.is_composite {
		if f.is_unicode {
			letter_put(&l, 0x10000 + (rune(code >> 16) & 0x3FF) << 10 + rune(code) & 0x3FF if code > 0xFFFF else rune(code))
		}
	} else if letter := f.letters[code & 0xFF]; letter != 0 {
		letter_put(&l, rune(letter))
	}
	return
}

// Ligatures come apart, as whoever looks for a word does not think of them.
@(private)
letter_put :: proc "contextless" (l: ^Letters, letter: rune) {
	put :: proc "contextless" (l: ^Letters, text: string) {
		for i in 0 ..< len(text) {
			if l.count < len(l.letters) {
				l.letters[l.count] = rune(text[i])
				l.count += 1
			}
		}
	}
	switch letter {
	case 0xFB00: put(l, "ff")
	case 0xFB01: put(l, "fi")
	case 0xFB02: put(l, "fl")
	case 0xFB03: put(l, "ffi")
	case 0xFB04: put(l, "ffl")
	case 0xFB05, 0xFB06: put(l, "st")
	case 0x2F00 ..= 0x2FD5: letter_put(l, rune(RADICAL_LETTERS[letter - 0x2F00]))
	case 0xA0: put(l, " ")
	case 0xAD: put(l, "-")
	case 0xD800 ..= 0xDFFF:
	case:
		if !is_control(letter) && l.count < len(l.letters) {
			l.letters[l.count] = letter
			l.count += 1
		}
	}
}
