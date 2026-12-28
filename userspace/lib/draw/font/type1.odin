#+vet !unused-procedures
package font

import "lib:draw"

/*
Type 1 fonts, as older documents embed them: a PostScript program, of which half is encrypted. Nothing here runs
PostScript. It looks for the few words that matter, which are always written the same way, as "Adobe Type 1 Font
Format" asks of a font in chapter 10. Hints are not used. Services 15.8
*/

// Where a charstring lies in the file
Type1_Entry :: struct {
	at, count:   u32,
	name:        u32, // and the name of the glyph
	name_count:  u32,
}

Type1 :: struct {
	file:       []u8,
	private_at: int, // from here on the file was encrypted
	encoding:   int, // where the lines "dup 65 /A put" begin, or -1 for the standard one
	skip:       int, // random bytes in front of each charstring
	matrix_:    draw.Mat2D,
	subrs:      []Type1_Entry,
	chars:      []Type1_Entry, // a glyph is a number in here
}

@(private)
TYPE1_CALLS_MOST :: 10 // chapter 6 says so of callsubr
@(private)
TYPE1_STEPS_MOST :: 100_000 // our choice: commands in one glyph

// 7.1
@(private)
type1_decrypt :: #force_inline proc "contextless" (key: ^u16, cipher: u8) -> u8 {
	plain := cipher ~ u8(key^ >> 8)
	key^ = (u16(cipher) + key^) * 52845 + 22719
	return plain
}

/*
`file` is decrypted where it lies, so it must not be opened twice, and has to stay. So does `index`, which gets an
entry for each glyph and subroutine; those that find no room are missing. `used` is how many it got.
*/
type1_open :: proc "contextless" (file: []u8, index: []Type1_Entry) -> (f: Type1, used: int, error: Outline_Error) {
	f = {file = file, encoding = -1, skip = 4, matrix_ = {0.001, 0, 0, 0.001, 0, 0}}
	start := type1_find(file, 0, "eexec")
	if start < 0 {
		return f, 0, .Not_A_Font
	}
	start += len("eexec")
	for start < len(file) && (file[start] == ' ' || file[start] == '\t' || file[start] == '\r' || file[start] == '\n') { // 7.2
		start += 1
	}
	if len(file) - start < 8 {
		return f, 0, .Damaged
	}
	// 7.2: it is hexadecimal if the first four bytes are digits of that
	is_hex := true
	for c in file[start:][:4] {
		is_hex &&= type1_hex(c) < 16
	}
	key := u16(55665)
	end := start
	if is_hex {
		have := false
		high: u8
		for c in file[start:] {
			digit := type1_hex(c)
			if digit > 15 {
				if type1_is_blank(c) {
					continue
				}
				break
			}
			if have {
				file[end] = type1_decrypt(&key, high << 4 | digit)
				end += 1
			}
			high, have = digit, !have
		}
	} else {
		for &c in file[start:] {
			c = type1_decrypt(&key, c)
		}
		end = len(file)
	}
	f.private_at = min(start + 4, end)
	f.file = file[:end]

	clear := f.file[:start]
	if at := type1_find(clear, 0, "/FontMatrix"); at >= 0 {
		at += len("/FontMatrix")
		m: [6]f64
		count := 0
		for count < 6 {
			word := type1_word(clear, &at)
			if len(word) == 0 {
				break
			}
			if value, ok := type1_number(word); ok {
				m[count] = value
				count += 1
			}
		}
		if count == 6 && m[0] * m[3] != m[1] * m[2] {
			f.matrix_ = {m[0], m[1], m[2], m[3], m[4], m[5]}
		}
	}
	if at := type1_find(clear, 0, "/Encoding"); at >= 0 {
		at += len("/Encoding")
		if ahead := at; string(type1_word(clear, &ahead)) != "StandardEncoding" {
			f.encoding = at
		}
	}

	at := f.private_at
	if i := type1_find(f.file, at, "/lenIV"); i >= 0 {
		i += len("/lenIV")
		if value, ok := type1_number(type1_word(f.file, &i)); ok && value >= -1 && value < 64 {
			f.skip = int(value) // -1, which some write, is no encryption
		}
	}
	chars_at := type1_find(f.file, at, "/CharStrings")
	if chars_at < 0 {
		return f, 0, .No_Outlines
	}
	// "dup 5 12 RD ~12 bytes~ NP", by their numbers
	if i := type1_find(f.file[:chars_at], at, "/Subrs"); i >= 0 {
		i += len("/Subrs")
		value, ok := type1_number(type1_word(f.file, &i))
		count := clamp(int(value), 0, min(len(index), 1 << 16)) if ok else 0
		f.subrs = index[:count]
		used = count
		for &s in f.subrs {
			s = {}
		}
		for {
			word := type1_word(f.file, &i)
			if len(word) == 0 || word[0] == '/' {
				break
			}
			if string(word) != "dup" {
				continue
			}
			number, good := type1_number(type1_word(f.file, &i))
			entry := type1_entry(&f, &i) or_break
			if good && number >= 0 && number < f64(count) {
				f.subrs[int(number)] = entry
			}
		}
	}
	// "/A 34 RD ~34 bytes~ ND"
	i := chars_at + len("/CharStrings")
	first := used
	if used == len(index) {
		return f, used, .Too_Complex
	}
	index[used] = {} // the missing glyph is 0 like in other fonts, wherever it is and even if there is none
	used += 1
	for used < len(index) {
		word := type1_word(f.file, &i)
		if len(word) == 0 || (string(word) == "end" && used > first + 1) {
			break
		}
		if word[0] != '/' {
			continue
		}
		name := i - len(word) + 1
		entry := type1_entry(&f, &i) or_continue
		entry.name, entry.name_count = u32(name), u32(len(word) - 1)
		if string(word) == "/.notdef" {
			index[first] = entry
			continue
		}
		index[used] = entry
		used += 1
	}
	f.chars = index[first:used]
	return f, used, .None if len(f.chars) > 1 else .No_Outlines
}

// The length, the word that reads as many bytes, one blank, and those bytes
@(private)
type1_entry :: proc "contextless" (f: ^Type1, at: ^int) -> (entry: Type1_Entry, ok: bool) {
	count := type1_number(type1_word(f.file, at)) or_return
	type1_word(f.file, at)
	from := at^ + 1
	if !(count >= 0 && count <= 65535) || from + int(count) > len(f.file) { // it can also be no number
		return
	}
	at^ = from + int(count)
	return {at = u32(from), count = u32(count)}, true
}

@(private)
type1_is_blank :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\n' || c == '\r' || c == '\t' || c == '\f' || c == 0
}

@(private)
type1_hex :: proc "contextless" (c: u8) -> u8 {
	switch c {
	case '0' ..= '9': return c - '0'
	case 'a' ..= 'f': return c - 'a' + 10
	case 'A' ..= 'F': return c - 'A' + 10
	}
	return 16
}

@(private)
type1_find :: proc "contextless" (bytes: []u8, from: int, what: string) -> int {
	for i := from; i + len(what) <= len(bytes); i += 1 {
		if bytes[i] == what[0] && string(bytes[i:][:len(what)]) == what {
			return i
		}
	}
	return -1
}

// The next word, up to a blank or to where another one begins. Brackets are passed over. Empty at the end.
@(private)
type1_word :: proc "contextless" (bytes: []u8, at: ^int) -> []u8 {
	is_bracket :: proc "contextless" (c: u8) -> bool {
		return c == '[' || c == ']' || c == '{' || c == '}'
	}
	for at^ < len(bytes) && (type1_is_blank(bytes[at^]) || is_bracket(bytes[at^])) {
		at^ += 1
	}
	from := at^
	for at^ < len(bytes) && !type1_is_blank(bytes[at^]) && !is_bracket(bytes[at^]) && (at^ == from || bytes[at^] != '/') {
		at^ += 1
	}
	return bytes[from:at^]
}

@(private)
type1_number :: proc "contextless" (word: []u8) -> (value: f64, ok: bool) {
	sign, scale, power := 1.0, 1.0, 0
	is_behind := false
	for i := 0; i < len(word); i += 1 {
		switch c := word[i]; {
		case c == '-' && i == 0: sign = -1
		case c == '+' && i == 0:
		case c == '.' && !is_behind: is_behind = true
		case c >= '0' && c <= '9':
			value = value * 10 + f64(c - '0')
			scale *= 10 if is_behind else 1
			ok = true
		case (c == 'e' || c == 'E') && ok:
			below := i + 1 < len(word) && word[i + 1] == '-'
			for d in word[i + (2 if below else 1):] {
				if d < '0' || d > '9' {
					return 0, false
				}
				power = min(power * 10 + int(d - '0'), 30)
			}
			for _ in 0 ..< power {
				value *= 0.1 if below else 10
			}
			return sign * value / scale, true
		case: return 0, false
		}
	}
	return sign * value / scale, ok
}

type1_glyph_name :: proc "contextless" (f: ^Type1, glyph: u32) -> string {
	if int(glyph) >= len(f.chars) {
		return ""
	}
	c := f.chars[glyph]
	return string(f.file[c.name:][:c.name_count])
}

// This looks through all names, so whoever needs many should keep a table.
type1_name_glyph :: proc "contextless" (f: ^Type1, name: string) -> (glyph: u32, ok: bool) {
	for c, i in f.chars {
		if string(f.file[c.name:][:c.name_count]) == name {
			return u32(i), true
		}
	}
	return
}

// The next entry of the encoding of the font itself, which begins with `at` 0. For the standard one, all of it. 10.3
type1_code_next :: proc "contextless" (f: ^Type1, at: ^int) -> (code: u8, name: string, ok: bool) {
	if f.encoding < 0 {
		for at^ < 256 {
			at^ += 1
			if name = cff_standard_name(u8(at^ - 1)); name != "" && name != ".notdef" {
				return u8(at^ - 1), name, true
			}
		}
		return
	}
	i := max(at^, f.encoding)
	defer at^ = i
	for {
		word := type1_word(f.file[:f.private_at], &i)
		if len(word) == 0 || string(word) == "def" || string(word) == "readonly" {
			return
		}
		if string(word) != "dup" {
			continue
		}
		number, good := type1_number(type1_word(f.file[:f.private_at], &i))
		glyph := type1_word(f.file[:f.private_at], &i)
		if good && number >= 0 && number < 256 && len(glyph) > 1 && glyph[0] == '/' {
			return u8(number), string(glyph[1:]), true
		}
	}
}

@(private)
Type1_Walk :: struct {
	f:            ^Type1,
	path:         ^draw.Path,
	origin:       [2]f64, // of an accent
	at, side:     [2]f64,
	width:        f64,
	is_open:      bool, // there is a subpath to go on with
	is_over:      bool,
	steps:        int,
	count:        int,
	stack:        [48]f64,
	given_count:  int,
	given:        [48]f64, // what PostScript would have on its stack
	is_flex:      bool,
	flex_count:   int,
	flex:         [7][2]f64,
}

// Adds the outline of a glyph to a path, in font units with y upward.
type1_path :: proc "contextless" (f: ^Type1, glyph: u32, path: ^draw.Path) -> (width: f64, error: Outline_Error) {
	if int(glyph) >= len(f.chars) {
		return 0, .No_Glyph
	}
	w := Type1_Walk{f = f, path = path}
	error = type1_run(&w, f.chars[glyph], 0)
	if error == .None && path.error != .None {
		error = .Too_Complex
	}
	return w.width, error
}

// Chapter 6
@(private)
type1_run :: proc "contextless" (w: ^Type1_Walk, entry: Type1_Entry, depth: int) -> Outline_Error {
	if depth > TYPE1_CALLS_MOST {
		return .Too_Complex
	}
	code := w.f.file[entry.at:][:entry.count]
	key := u16(4330) // 7.3
	at := 0
	next :: proc "contextless" (w: ^Type1_Walk, code: []u8, at: ^int, key: ^u16) -> (c: u8, ok: bool) {
		if at^ >= len(code) {
			return
		}
		c = code[at^]
		at^ += 1
		return c if w.f.skip < 0 else type1_decrypt(key, c), true
	}
	for _ in 0 ..< w.f.skip {
		next(w, code, &at, &key)
	}
	for !w.is_over {
		c, ok := next(w, code, &at, &key)
		if !ok {
			return .None
		}
		if w.steps += 1; w.steps > TYPE1_STEPS_MOST {
			return .Too_Complex
		}
		if c >= 32 { // 6.2
			value := int(c) - 139
			switch {
			case c == 255:
				whole := u32(0)
				for _ in 0 ..< 4 {
					b, _ := next(w, code, &at, &key)
					whole = whole << 8 | u32(b)
				}
				value = int(i32(whole))
			case c >= 251:
				b, _ := next(w, code, &at, &key)
				value = -(int(c) - 251) * 256 - int(b) - 108
			case c >= 247:
				b, _ := next(w, code, &at, &key)
				value = (int(c) - 247) * 256 + int(b) + 108
			}
			if w.count == len(w.stack) {
				return .Damaged
			}
			w.stack[w.count] = f64(value)
			w.count += 1
			continue
		}
		s := &w.stack
		for i in w.count ..< 6 { // what is missing is 0
			s[i] = 0
		}
		keeps := false
		switch c {
		case 4:  type1_move(w, 0, s[0])
		case 5:  type1_line(w, s[0], s[1])
		case 6:  type1_line(w, s[0], 0)
		case 7:  type1_line(w, 0, s[0])
		case 8:  type1_curve(w, {s[0], s[1]}, {s[2], s[3]}, {s[4], s[5]})
		case 9:
			if w.is_open {
				draw.path_close(w.path)
				w.is_open = false
			}
		case 10:
			keeps = true
			if w.count < 1 {
				return .Damaged
			}
			w.count -= 1
			number := int(s[w.count])
			if number < 0 || number >= len(w.f.subrs) {
				return .Damaged
			}
			type1_run(w, w.f.subrs[number], depth + 1) or_return
		case 11: return .None
		case 13:
			w.side, w.width = {s[0], 0}, s[1]
			w.at = w.side
		case 14: w.is_over = true
		case 21: type1_move(w, s[0], s[1])
		case 22: type1_move(w, s[0], 0)
		case 30: type1_curve(w, {0, s[0]}, {s[1], s[2]}, {s[3], 0})
		case 31: type1_curve(w, {s[0], 0}, {s[1], s[2]}, {0, s[3]})
		case 12:
			b, _ := next(w, code, &at, &key)
			switch b {
			case 6: return type1_accent(w, s[0], {s[1], s[2]}, s[3], s[4], depth)
			case 7:
				w.side, w.width = {s[0], s[1]}, s[2]
				w.at = w.side
			case 12:
				keeps = true
				if w.count < 2 || s[w.count - 1] == 0 {
					return .Damaged
				}
				w.count -= 1
				s[w.count - 1] /= s[w.count]
			case 16:
				keeps = true
				type1_other(w) or_return
			case 17:
				keeps = true
				if w.count < len(s) {
					w.given_count = max(w.given_count - 1, 0)
					s[w.count] = w.given[w.given_count]
					w.count += 1
				}
			case 33: w.at = {s[0], s[1]}
			}
		}
		if !keeps {
			w.count = 0
		}
	}
	return .None
}

@(private)
type1_move :: proc "contextless" (w: ^Type1_Walk, x, y: f64) {
	w.at += {x, y}
	if !w.is_flex {
		w.is_open = false
	}
}

@(private)
type1_begin :: proc "contextless" (w: ^Type1_Walk) {
	if !w.is_open {
		draw.move_to(w.path, w.origin.x + w.at.x, w.origin.y + w.at.y)
		w.is_open = true
	}
}

@(private)
type1_line :: proc "contextless" (w: ^Type1_Walk, x, y: f64) {
	type1_begin(w)
	w.at += {x, y}
	draw.line_to(w.path, w.origin.x + w.at.x, w.origin.y + w.at.y)
}

@(private)
type1_curve :: proc "contextless" (w: ^Type1_Walk, a, b, c: [2]f64) {
	type1_begin(w)
	p := w.origin + w.at + a
	q := p + b
	r := q + c
	draw.cubic_to(w.path, p.x, p.y, q.x, q.y, r.x, r.y)
	w.at = r - w.origin
}

// The PostScript procedures that every font has: three for flat curves, 8.3 and 8.4, and one for hints.
@(private)
type1_other :: proc "contextless" (w: ^Type1_Walk) -> Outline_Error {
	if w.count < 2 {
		return .Damaged
	}
	number, count := int(w.stack[w.count - 1]), int(w.stack[w.count - 2])
	w.count -= 2
	if count < 0 || count > w.count {
		return .Damaged
	}
	w.count -= count
	arguments := w.stack[w.count:][:count]
	w.given_count = count
	for value, i in arguments {
		w.given[count - 1 - i] = value
	}
	switch number {
	case 1:
		type1_begin(w) // the curves go on from here
		w.is_flex, w.flex_count = true, 0
	case 2:
		if w.is_flex && w.flex_count < len(w.flex) {
			w.flex[w.flex_count] = w.at
			w.flex_count += 1
		}
	case 0:
		if w.is_flex && w.flex_count == len(w.flex) {
			// The first point is only what the second one was measured from.
			p := w.flex
			for i := 1; i < 7; i += 3 {
				a, b, c := w.origin + p[i], w.origin + p[i + 1], w.origin + p[i + 2]
				draw.cubic_to(w.path, a.x, a.y, b.x, b.y, c.x, c.y)
			}
		}
		w.is_flex = false
		if count == 3 {
			w.given[0], w.given[1] = arguments[2], arguments[1]
			w.given_count = 2
		}
	}
	return .None
}

// A letter and an accent, by their codes in the standard encoding.
@(private)
type1_accent :: proc "contextless" (w: ^Type1_Walk, side: f64, at: [2]f64, base, accent: f64, depth: int) -> Outline_Error {
	if w.origin != 0 || depth > 1 {
		return .Damaged
	}
	width, own := w.width, w.side
	for code, i in ([2]f64{base, accent}) {
		glyph, ok := type1_name_glyph(w.f, cff_standard_name(u8(clamp(code, 0, 255))))
		if !ok {
			return .Damaged
		}
		inner := Type1_Walk{f = w.f, path = w.path, steps = w.steps}
		if i == 1 {
			inner.origin = {own.x - side, own.y} + at
		}
		type1_run(&inner, w.f.chars[glyph], depth + 2) or_return
		w.steps = inner.steps
	}
	w.width, w.is_over = width, true
	return .None
}
