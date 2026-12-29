package css

import "lib:encoding/hex"
import "lib:strings"
import "lib:web/html"

// Takes a style sheet apart. https://www.w3.org/TR/css-syntax-3/#tokenization

@(private)
Token_Kind :: enum u8 {
	End,
	Space,
	Ident,
	Function, // the name of one, with its ( taken
	At,
	Hash,
	String,
	Url,
	Number,
	Percent,
	Dimension,
	Colon,
	Semicolon,
	Comma,
	Open, // ( [ or {
	Close,
	Delim, // any other character
	Bad,
}

@(private)
Token :: struct {
	kind:   Token_Kind,
	char:   u8, // of an Open, a Close and a Delim
	whole:  bool, // a number without a point
	number: f32,
	text:   Span, // a name, a string without its quotes, or a unit
	at:     u32, // where it begins
}

// Reads tokens from a part of c.bytes
@(private)
Reader :: struct {
	c:       ^Sheets,
	at, end: int,
}

@(private)
peek :: #force_inline proc "contextless" (r: ^Reader, ahead := 0) -> u8 {
	return r.c.bytes[r.at + ahead] if r.at + ahead < r.end else 0
}

@(private)
is_name_start :: proc "contextless" (c: u8) -> bool {
	return html.is_letter(c) || c == '_' || c >= 0x80
}

@(private)
is_name :: proc "contextless" (c: u8) -> bool {
	return is_name_start(c) || strings.is_digit(c) || c == '-'
}

// https://www.w3.org/TR/css-syntax-3/#would-start-an-identifier
@(private)
is_ident_next :: proc "contextless" (r: ^Reader, ahead := 0) -> bool {
	a, b := peek(r, ahead), peek(r, ahead + 1)
	if a == '-' {
		return is_name_start(b) || b == '-' || (b == '\\' && peek(r, ahead + 2) != '\n')
	}
	return is_name_start(a) || (a == '\\' && b != '\n' && r.at + ahead + 1 < r.end)
}

// https://www.w3.org/TR/css-syntax-3/#starts-with-a-number
@(private)
is_number_next :: proc "contextless" (r: ^Reader) -> bool {
	a, b := peek(r), peek(r, 1)
	if a == '+' || a == '-' {
		return strings.is_digit(b) || (b == '.' && strings.is_digit(peek(r, 2)))
	}
	return strings.is_digit(a) || (a == '.' && strings.is_digit(b))
}

// https://www.w3.org/TR/css-syntax-3/#consume-token
@(private)
next :: proc "contextless" (r: ^Reader) -> (t: Token) {
	b := r.c.bytes
	for peek(r) == '/' && peek(r, 1) == '*' { // #consume-comment
		r.at += 2
		for r.at < r.end && !(b[r.at] == '*' && peek(r, 1) == '/') {
			r.at += 1
		}
		r.at = min(r.at + 2, r.end)
	}
	t.at = u32(r.at)
	if r.at >= r.end {
		return
	}
	c := b[r.at]
	switch {
	case html.is_space(c):
		t.kind = .Space
		for r.at < r.end && html.is_space(b[r.at]) {
			r.at += 1
		}
		return
	case c == '"' || c == '\'':
		r.at += 1
		t.kind = .String
		t.text = string_take(r, c)
		return
	case c == '#' && (is_name(peek(r, 1)) || peek(r, 1) == '\\'):
		r.at += 1
		t.kind, t.text = .Hash, name_take(r)
		return
	case is_number_next(r):
		t.number, t.whole = number_take(r)
		t.kind = .Number
		if peek(r) == '%' {
			r.at += 1
			t.kind = .Percent
		} else if is_ident_next(r) {
			t.kind, t.text = .Dimension, name_take(r)
		}
		return
	case c == '@' && is_ident_next(r, 1):
		r.at += 1
		t.kind, t.text = .At, name_take(r)
		return
	case c == '<' && peek(r, 1) == '!' && peek(r, 2) == '-' && peek(r, 3) == '-':
		r.at += 4
		t.kind = .Space
		return
	case c == '-' && peek(r, 1) == '-' && peek(r, 2) == '>':
		r.at += 3
		t.kind = .Space
		return
	case is_ident_next(r):
		t.text = name_take(r)
		t.kind = .Ident
		if peek(r) == '(' {
			r.at += 1
			t.kind = .Function
			if html.same(text_of(r.c, t.text), "url") {
				url_take(r, &t)
			}
		}
		return
	}
	r.at += 1
	t.char = c
	switch c {
	case ':': t.kind = .Colon
	case ';': t.kind = .Semicolon
	case ',': t.kind = .Comma
	case '(', '[', '{': t.kind = .Open
	case ')', ']', '}': t.kind = .Close
	case: t.kind = .Delim
	}
	return
}

// The next one that is no white space
@(private)
next_solid :: proc "contextless" (r: ^Reader) -> Token {
	for {
		if t := next(r); t.kind != .Space {
			return t
		}
	}
}

// https://www.w3.org/TR/css-syntax-3/#consume-name. With an escape in it, the name is a copy.
@(private)
name_take :: proc "contextless" (r: ^Reader) -> Span {
	from := r.at
	escaped := false
	for r.at < r.end {
		c := r.c.bytes[r.at]
		if c == '\\' && peek(r, 1) != '\n' {
			escaped = true
			digits := r.at + 1
			for r.at += 1; r.at < r.end && r.at < digits + 6 && hex.digit_value(r.c.bytes[r.at]) < 16; r.at += 1 {}
			if r.at == digits {
				r.at = min(r.at + 1, r.end)
			} else {
				r.at += space_wide(r.c, r.at, r.end)
			}
		} else if is_name(c) {
			r.at += 1
		} else {
			break
		}
	}
	return unescaped(r.c, from, r.at) if escaped else span(from, r.at)
}

@(private)
string_take :: proc "contextless" (r: ^Reader, quote: u8) -> Span {
	from := r.at
	escaped := false
	for r.at < r.end && r.c.bytes[r.at] != quote && r.c.bytes[r.at] != '\n' {
		if r.c.bytes[r.at] == '\\' {
			escaped = true
			r.at += 1
		}
		r.at += 1
	}
	r.at = min(r.at, r.end)
	to := r.at
	if peek(r) == quote {
		r.at += 1
	}
	return unescaped(r.c, from, to) if escaped else span(from, to)
}

// https://www.w3.org/TR/css-syntax-3/#consume-url-token
@(private)
url_take :: proc "contextless" (r: ^Reader, t: ^Token) {
	b := r.c.bytes
	t.kind = .Url
	for html.is_space(peek(r)) {
		r.at += 1
	}
	if q := peek(r); q == '"' || q == '\'' {
		r.at += 1
		t.text = string_take(r, q)
	} else {
		from := r.at
		for r.at < r.end && b[r.at] != ')' && !html.is_space(b[r.at]) {
			r.at += 2 if b[r.at] == '\\' else 1
		}
		r.at = min(r.at, r.end)
		t.text = unescaped(r.c, from, r.at)
		for html.is_space(peek(r)) {
			r.at += 1
		}
		if r.at < r.end && b[r.at] != ')' { // https://www.w3.org/TR/css-syntax-3/#consume-remnants-of-bad-url
			t.kind = .Bad
		}
	}
	for r.at < r.end && b[r.at] != ')' {
		r.at += 2 if b[r.at] == '\\' && t.kind == .Bad else 1
	}
	r.at = min(r.at + 1, r.end)
}

// https://www.w3.org/TR/css-syntax-3/#consume-escaped-code-point
@(private)
unescaped :: proc "contextless" (c: ^Sheets, from, to: int) -> Span {
	first := from
	for first < to && c.bytes[first] != '\\' {
		first += 1
	}
	if first == to {
		return span(from, to)
	}
	start := c.used
	for at := from; at < to; {
		ch := c.bytes[at]
		at += 1
		if ch != '\\' || at == to {
			if c.used == len(c.bytes) {
				c.cut = true
				return {}
			}
			c.bytes[c.used] = ch
			c.used += 1
			continue
		}
		value, digits := rune(0), 0
		for at < to && digits < 6 {
			digit := hex.digit_value(c.bytes[at])
			if digit > 15 {
				break
			}
			value = value << 4 | rune(digit)
			digits += 1
			at += 1
		}
		if digits == 0 {
			if c.bytes[at] == '\n' {
				at += 1
				continue
			}
			keep(c, string(c.bytes[at:][:1]))
			at += 1
			continue
		}
		at += space_wide(c, at, to)
		if value == 0 || value > 0x10FFFF || (value >= 0xD800 && value < 0xE000) {
			value = 0xFFFD
		}
		bytes: [4]u8
		keep(c, string(bytes[:rune_write(bytes[:], value)]))
	}
	return span(start, c.used)
}

// Of the one space that ends the digits of an escape, which can be a line end of two characters
@(private)
space_wide :: proc "contextless" (c: ^Sheets, at, end: int) -> int {
	if at >= end || !html.is_space(c.bytes[at]) {
		return 0
	}
	return 2 if c.bytes[at] == '\r' && at + 1 < end && c.bytes[at + 1] == '\n' else 1
}

@(private)
rune_write :: proc "contextless" (into: []u8, c: rune) -> int {
	switch {
	case c < 0x80:
		into[0] = u8(c)
		return 1
	case c < 0x800:
		into[0], into[1] = u8(0xC0 | c >> 6), u8(0x80 | c & 0x3F)
		return 2
	case c < 0x10000:
		into[0], into[1], into[2] = u8(0xE0 | c >> 12), u8(0x80 | c >> 6 & 0x3F), u8(0x80 | c & 0x3F)
		return 3
	}
	into[0], into[1], into[2], into[3] = u8(0xF0 | c >> 18), u8(0x80 | c >> 12 & 0x3F), u8(0x80 | c >> 6 & 0x3F), u8(0x80 | c & 0x3F)
	return 4
}

// https://www.w3.org/TR/css-syntax-3/#consume-number
@(private)
number_take :: proc "contextless" (r: ^Reader) -> (value: f32, whole: bool) {
	b := r.c.bytes
	sign, sum := f64(1), f64(0)
	whole = true
	if c := peek(r); c == '-' || c == '+' {
		sign = -1 if c == '-' else 1
		r.at += 1
	}
	for r.at < r.end && strings.is_digit(b[r.at]) {
		sum = min(sum * 10 + f64(b[r.at] - '0'), 1e12)
		r.at += 1
	}
	if peek(r) == '.' && strings.is_digit(peek(r, 1)) {
		whole = false
		r.at += 1
		part := f64(0.1)
		for r.at < r.end && strings.is_digit(b[r.at]) {
			sum += part * f64(b[r.at] - '0')
			part /= 10
			r.at += 1
		}
	}
	if c := peek(r); (c == 'e' || c == 'E') && (strings.is_digit(peek(r, 1)) || ((peek(r, 1) == '-' || peek(r, 1) == '+') && strings.is_digit(peek(r, 2)))) {
		whole = false
		less := peek(r, 1) == '-'
		r.at += 1 if strings.is_digit(peek(r, 1)) else 2
		power := 0
		for r.at < r.end && strings.is_digit(b[r.at]) {
			power = min(power * 10 + int(b[r.at] - '0'), 30)
			r.at += 1
		}
		for _ in 0 ..< power {
			sum = sum / 10 if less else sum * 10
		}
	}
	return f32(clamp(sign * sum, -1e9, 1e9)), whole
}

// Passes over what a bracket opened, up to its end. https://www.w3.org/TR/css-syntax-3/#consume-simple-block
@(private)
block_skip :: proc "contextless" (r: ^Reader) {
	for depth := 1; depth > 0; {
		#partial switch next(r).kind {
		case .Open, .Function: depth += 1
		case .Close: depth -= 1
		case .End: return
		}
	}
}
