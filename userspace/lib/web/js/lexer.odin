package js

import "lib:encoding/hex"
import "lib:text/utf8"

// The lexical grammar. The parser says where a slash begins a regular expression, and where a brace goes on with a template.
// https://262.ecma-international.org/11.0/#sec-ecmascript-language-lexical-grammar

Token :: enum u8 {
	End,
	Name,
	Private_Name, // # and a name
	Number,
	String,
	Template, // a part of one, up to ${ or its end
	Regexp,
	// Punctuators
	// https://262.ecma-international.org/11.0/#sec-punctuators
	Open_Brace, Close_Brace, Open_Paren, Close_Paren, Open_Bracket, Close_Bracket,
	Dot, Dots, Semicolon, Comma, Question, Optional_Dot, Colon, Arrow,
	Not, Bit_Not, Plus_Plus, Minus_Minus,
	// Binary operators, in the order of the instructions that do them
	Add, Subtract, Multiply, Divide, Remainder, Power, Shift_Left, Shift_Right, Shift_Right_Zero, Bit_And, Bit_Or, Bit_Xor,
	Less, Greater, Less_Equal, Greater_Equal, Equal, Not_Equal, Strict_Equal, Strict_Not_Equal,
	In, Instance_Of,
	And, Or, Nullish,
	// Assignments, the compound ones in the order of their operators
	Assign,
	Add_Assign, Subtract_Assign, Multiply_Assign, Divide_Assign, Remainder_Assign, Power_Assign,
	Shift_Left_Assign, Shift_Right_Assign, Shift_Right_Zero_Assign, Bit_And_Assign, Bit_Or_Assign, Bit_Xor_Assign,
	And_Assign, Or_Assign, Nullish_Assign,
	// Reserved words. `in` and `instanceof` are above.
	// https://262.ecma-international.org/11.0/#sec-keywords-and-reserved-words
	Break, Case, Catch, Class, Const, Continue, Debugger, Default, Delete, Do, Else, Enum, Export, Extends, False, Finally,
	For, Function, If, Import, New, Null, Return, Super, Switch, This, Throw, True, Try, Typeof, Var, Void, While, With,
	Await, Yield, Let, // these three only sometimes are
	Escaped, // one of the others that is written with an escape, which can only be a key
}

@(private, rodata)
RESERVED := [?]struct {
	text:  string,
	token: Token,
}{
	{"in", .In}, {"instanceof", .Instance_Of}, {"break", .Break}, {"case", .Case}, {"catch", .Catch}, {"class", .Class},
	{"const", .Const}, {"continue", .Continue}, {"debugger", .Debugger}, {"default", .Default}, {"delete", .Delete},
	{"do", .Do}, {"else", .Else}, {"enum", .Enum}, {"export", .Export}, {"extends", .Extends}, {"false", .False},
	{"finally", .Finally}, {"for", .For}, {"function", .Function}, {"if", .If}, {"import", .Import}, {"new", .New},
	{"null", .Null}, {"return", .Return}, {"super", .Super}, {"switch", .Switch}, {"this", .This}, {"throw", .Throw},
	{"true", .True}, {"try", .Try}, {"typeof", .Typeof}, {"var", .Var}, {"void", .Void}, {"while", .While},
	{"with", .With}, {"await", .Await}, {"yield", .Yield}, {"let", .Let},
	// Only in strict code, which `is_strict_word` asks for
	{"implements", .Name}, {"interface", .Name}, {"package", .Name}, {"private", .Name}, {"protected", .Name}, {"public", .Name}, {"static", .Name},
}

// https://262.ecma-international.org/11.0/#sec-identifiers-static-semantics-early-errors
@(private)
is_strict_word :: proc "contextless" (name: Value) -> bool {
	token := Token(as_string(name).extra) if is_string(name) else .End
	return token == .Name || token == .Yield || token == .Let
}

@(private)
Lexer :: struct {
	vm:      ^VM,
	source:  string,
	at:      int, // behind the token
	start:   int, // of the token
	ended:   int, // where the one before did
	token:   Token,
	newline: bool, // there was one in front of the token
	begun:   bool, // this is not the first token
	is_module: bool,
	escaped: bool, // the name was written with an escape, or the string with an old octal one
	last:    bool, // the part of a template is its last
	value:   Value, // of a Name the atom, of a Private_Name too, with the #, of a String or Template the text, of a Number the number
	raw:     string, // of a Template: how it is written. Its value is undefined if it has an escape that is none.
	flags:   string, // of a Regexp. Its value is the pattern.
	failed:  bool,
	why:     string,
	why_name: Value, // goes behind it
	why_at:  int,
}

// The first mistake counts. After it there are only End tokens, so whatever reads them comes to an end.
@(private)
lexer_fail :: proc "contextless" (l: ^Lexer, why: string, name := UNDEFINED) {
	if !l.failed {
		l.failed = true
		l.why, l.why_name, l.why_at = why, name, l.start
	}
	l.token = .End
	l.at = len(l.source)
}

@(private="file")
peek :: #force_inline proc "contextless" (l: ^Lexer, ahead := 0) -> u8 {
	return l.source[l.at + ahead] if l.at + ahead < len(l.source) else 0
}

// White space, comments and ends of lines. Old pages hide their scripts from browsers without any: <!-- begins a comment,
// and so does --> if nothing but space and comments is in front of it on its line. Modules came later and have neither.
// https://262.ecma-international.org/11.0/#sec-white-space
// https://262.ecma-international.org/11.0/#sec-line-terminators
// https://262.ecma-international.org/11.0/#sec-comments
// https://262.ecma-international.org/11.0/#sec-html-like-comments
@(private="file")
space_skip :: proc "contextless" (l: ^Lexer) {
	for l.at < len(l.source) {
		switch c := l.source[l.at]; c {
		case ' ', '\t', '\v', '\f', '\r':
			l.newline |= c == '\r'
			l.at += 1
		case '\n':
			l.newline = true
			l.at += 1
		case '<':
			if l.is_module || !text_ahead(l, "<!--") {
				return
			}
			line_skip(l)
		case '-':
			if l.is_module || !l.newline && l.begun || !text_ahead(l, "-->") {
				return
			}
			line_skip(l)
		case '/':
			if peek(l, 1) == '/' {
				line_skip(l)
			} else if peek(l, 1) == '*' {
				l.at += 2
				for {
					if l.at >= len(l.source) {
						lexer_fail(l, "Unterminated comment")
						return
					}
					if l.source[l.at] == '*' && peek(l, 1) == '/' {
						l.at += 2
						break
					}
					if l.source[l.at] == '\n' {
						l.newline = true
					}
					l.newline |= l.source[l.at] == '\r' || is_separator(l)
					l.at += 1
					if l.at & 0xFFFF == 0 {
						burn(l.vm, 1 << 12) // Whoever needs memory next ends if there is none left.
					}
				}
			} else {
				return
			}
		case 0x80 ..= 0xFF:
			r, size := utf8.decode_rune(transmute([]u8)l.source[l.at:])
			if size == 0 || r > 0xFFFF || !is_space(u16(r)) {
				return
			}
			l.newline |= r == 0x2028 || r == 0x2029
			l.at += size
		case:
			return
		}
	}
}

@(private="file")
text_ahead :: proc "contextless" (l: ^Lexer, text: string) -> bool {
	return len(l.source) - l.at >= len(text) && l.source[l.at:][:len(text)] == text
}

// To the end of the line, which is not part of a comment
@(private)
line_skip :: proc "contextless" (l: ^Lexer) {
	for l.at < len(l.source) && l.source[l.at] != '\n' && l.source[l.at] != '\r' && !is_separator(l) {
		l.at += 1
	}
}

// U+2028 or U+2029, which end a line too
// https://262.ecma-international.org/11.0/#sec-line-terminators
@(private)
is_separator :: proc "contextless" (l: ^Lexer) -> bool {
	return peek(l) == 0xE2 && peek(l, 1) == 0x80 && peek(l, 2) | 1 == 0xA9
}

/*
Whether a character cannot be in a name, though it is not ASCII: space, and the blocks of punctuation, symbols and pictures.
What is left has some that cannot either. Tables of all would be some KiB, and nobody writes those by mistake, as they do with the
quotation marks of word processors.
https://262.ecma-international.org/11.0/#prod-UnicodeIDStart
*/
@(private="file")
is_no_name :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 0x80 ..= 0xA9, 0xAB ..= 0xB4, 0xB6, 0xB8, 0xB9, 0xBB ..= 0xBF, 0xD7, 0xF7: return true
	case 0x180E, 0x2000 ..= 0x200B, 0x200E ..= 0x203E, 0x2041 ..= 0x2053, 0x2055 ..= 0x2070: return true
	case 0x2190 ..= 0x2BFF, 0x2E00 ..= 0x3004, 0x3008 ..= 0x3020, 0x3030, 0xD800 ..= 0xF8FF: return true
	case 0xFE10 ..= 0xFE1F, 0xFE50 ..= 0xFE6F, 0xFF01 ..= 0xFF0F, 0xFF1A ..= 0xFF20, 0xFFE0 ..= 0xFFFC, 0x1F000 ..= 0x1FBEF: return true
	}
	return r <= 0xFFFF && is_space(u16(r))
}

// Goes on to the end of a name that begins at `start`, or to a backslash in it
@(private="file")
name_skip :: proc "contextless" (l: ^Lexer, start := -1) {
	for l.at < len(l.source) && is_name_byte(l.source[l.at]) {
		if l.source[l.at] < 0x80 {
			l.at += 1
			continue
		}
		rest := l.source[l.at:]
		if r := rune_next(&rest, true); is_no_name(r) || l.at == start && (r == 0x200C || r == 0x200D) {
			return
		}
		l.at = len(l.source) - len(rest)
	}
}

@(private="file")
is_name_byte :: proc "contextless" (c: u8) -> bool {
	switch c {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', '$', 0x80 ..= 0xFF: return true
	}
	return false
}

@(private)
next :: proc "contextless" (l: ^Lexer) {
	if l.failed {
		return
	}
	l.newline, l.escaped = false, false
	l.ended = l.at
	space_skip(l)
	l.begun = true
	l.start = l.at
	if l.failed || l.at >= len(l.source) {
		l.token = .End
		return
	}
	c := l.source[l.at]
	switch c {
	case '0' ..= '9':
		number_read(l)
		return
	case '"', '\'':
		string_read(l, c)
		return
	case '`':
		l.at += 1
		template_read(l)
		return
	case '.':
		if peek(l, 1) >= '0' && peek(l, 1) <= '9' {
			number_read(l)
			return
		}
	case '#':
		if first := peek(l, 1); first == '\\' || is_name_byte(first) && (first < '0' || first > '9') {
			l.at += 1
			name_read(l)
			l.token = .Private_Name if !l.failed else .End
			return
		}
	}
	if is_name_byte(c) || c == '\\' {
		name_read(l)
		return
	}
	punctuator_read(l)
}

@(private="file")
name_read :: proc "contextless" (l: ^Lexer) {
	start, first := l.start, l.at // with the # of a private name, and without
	name_skip(l, first)
	if l.at == first && peek(l) != '\\' {
		lexer_fail(l, "Invalid or unexpected token")
		return
	}
	atom: ^String
	if peek(l) != '\\' {
		atom = atom_new(l.vm, l.source[start:l.at])
	} else {
		b := builder(l.vm)
		put_text(&b, l.source[start:l.at])
		l.escaped = true
		for l.at < len(l.source) && (is_name_byte(l.source[l.at]) || l.source[l.at] == '\\') {
			if l.source[l.at] != '\\' {
				from := l.at
				name_skip(l)
				put_text(&b, l.source[from:l.at], true)
				if l.at == from {
					break
				}
				continue
			}
			l.at += 2
			r: rune
			ok := false
			if l.at <= len(l.source) && l.source[l.at - 1] == 'u' {
				r, ok = unicode_read(l)
			}
			is_first := b.count == first - start
			if !ok || r < 0x80 && !is_name_byte(u8(r)) || is_no_name(r) || is_first && (r >= '0' && r <= '9' || r == 0x200C || r == 0x200D) {
				lexer_fail(l, "Invalid Unicode escape sequence")
				return
			}
			put_rune(&b, r)
		}
		if v, ok := builder_done(&b); ok {
			atom = string_atom(l.vm, as_string(v))
		}
	}
	if atom == nil {
		lexer_fail(l, "")
		return
	}
	l.value = string_value(atom)
	l.token = Token(atom.extra) if atom.extra != 0 else .Name
	if l.escaped && l.token != .Name && (l.token < .Await || l.token > .Let) {
		l.token = .Escaped
	}
}

// Behind \u: four digits, or some in braces
@(private="file")
unicode_read :: proc "contextless" (l: ^Lexer) -> (r: rune, ok: bool) {
	if peek(l) == '{' {
		l.at += 1
		digits := 0
		for ; hex.digit_value(peek(l)) < 16; digits += 1 {
			r = min(r * 16 + rune(hex.digit_value(peek(l))), 0x110000)
			l.at += 1
		}
		ok = peek(l) == '}' && digits > 0 && r <= 0x10FFFF
		l.at += 1
		return
	}
	return hex_read(l, 4)
}

@(private="file")
hex_read :: proc "contextless" (l: ^Lexer, digits: int) -> (r: rune, ok: bool) {
	for _ in 0 ..< digits {
		digit := hex.digit_value(peek(l))
		if digit > 15 {
			return
		}
		r = r << 4 | rune(digit)
		l.at += 1
	}
	return r, true
}

// https://262.ecma-international.org/11.0/#sec-literals-numeric-literals
@(private="file")
number_read :: proc "contextless" (l: ^Lexer) {
	l.token = .Number
	if big_literal(l) {
		if end := l.at; !l.failed {
			name_skip(l)
			if l.at != end || peek(l) == '\\' {
				lexer_fail(l, "Invalid or unexpected token")
			}
		}
		return
	}
	text := l.source[l.at:]
	number: f64
	size: int
	// 1_000 is of a later edition, but common. It is read from a copy.
	buffer: [64]u8
	underscores := 0
	end := 0
	for end < len(text) && (is_name_byte(text[end]) || text[end] == '.' || (text[end] == '-' || text[end] == '+') && end > 0 && text[end - 1] | 32 == 'e' && radix_prefix(text) == 0) {
		underscores += int(text[end] == '_')
		end += 1
	}
	if underscores > 0 {
		count := 0
		radix := radix_prefix(text)
		is_old := text[0] == '0' && end > 1 && (text[1] >= '0' && text[1] <= '9' || text[1] == '_')
		for i in 0 ..< end {
			if text[i] != '_' {
				if count == len(buffer) {
					break
				}
				buffer[count] = text[i]
				count += 1
			} else if most := u32(15 if radix != 0 else 9); is_old || i + 1 == end || u32(hex.digit_value(text[i - 1])) > most || u32(hex.digit_value(text[i + 1])) > most || radix != 0 && i == 2 {
				lexer_fail(l, "Numeric separators are not allowed here")
				return
			}
		}
		text = string(buffer[:count])
	}
	if radix := radix_prefix(text); radix != 0 {
		number, size = radix_parse(text[2:], radix)
		if size == 0 {
			lexer_fail(l, "Invalid or unexpected token")
			return
		}
		size += 2
	} else {
		number, size = decimal_parse(text)
		// https://262.ecma-international.org/11.0/#sec-additional-syntax-numeric-literals
		if len(text) > 1 && text[0] == '0' && text[1] >= '0' && text[1] <= '9' {
			l.escaped = true
			if octal, digits := radix_parse(text, 8); digits == len(text) || digit_of(text[digits]) > 9 {
				number, size = octal, digits
			}
		}
	}
	l.at += size
	for left := size; underscores > 0 && left > 0; { // as many more as there were in between
		if l.source[l.at - left] == '_' {
			l.at += 1
		} else {
			left -= 1
		}
	}
	end = l.at
	name_skip(l)
	if l.at != end || peek(l) == '\\' {
		lexer_fail(l, "Invalid or unexpected token")
		return
	}
	l.value = number_value(number)
}

// https://262.ecma-international.org/11.0/#sec-literals-string-literals
@(private="file")
string_read :: proc "contextless" (l: ^Lexer, quote: u8) {
	l.at += 1
	l.token = .String
	from := l.at
	for l.at < len(l.source) && l.source[l.at] != quote && l.source[l.at] != '\\' && l.source[l.at] != '\n' && l.source[l.at] != '\r' {
		l.at += 1
	}
	if peek(l) == quote {
		s := atom_new(l.vm, l.source[from:l.at], true) // most are used as keys, or more than once
		if s == nil {
			lexer_fail(l, "")
			return
		}
		l.at += 1
		l.value = string_value(s)
		return
	}
	b := builder(l.vm)
	put_text(&b, l.source[from:l.at], true)
	for {
		if l.at >= len(l.source) || l.source[l.at] == '\n' || l.source[l.at] == '\r' {
			lexer_fail(l, "Invalid or unexpected token")
			return
		}
		c := l.source[l.at]
		if c == quote {
			l.at += 1
			break
		}
		if c == '\\' {
			if !escape_read(l, &b, false) {
				lexer_fail(l, "Invalid escape sequence")
				return
			}
			continue
		}
		rest := l.source[l.at:]
		put_rune(&b, rune_next(&rest, true))
		l.at = len(l.source) - len(rest)
	}
	s, ok := builder_done(&b)
	if !ok {
		lexer_fail(l, "")
	}
	l.value = s
}

@(private="file")
escape_read :: proc "contextless" (l: ^Lexer, b: ^Builder, in_template: bool) -> bool {
	l.at += 1
	c := peek(l)
	l.at += 1
	switch c {
	case 'n': put_unit(b, '\n')
	case 't': put_unit(b, '\t')
	case 'r': put_unit(b, '\r')
	case 'b': put_unit(b, 8)
	case 'v': put_unit(b, 11)
	case 'f': put_unit(b, 12)
	case 'x':
		r := hex_read(l, 2) or_return
		put_rune(b, r)
	case 'u':
		r := unicode_read(l) or_return
		put_rune(b, r)
	case '\r':
		if peek(l) == '\n' {
			l.at += 1
		}
	case '\n':
	case '0' ..= '7':
		if c == '0' && digit_of(peek(l)) > 9 {
			put_unit(b, 0)
			break
		}
		if in_template {
			return false
		}
		l.escaped = true // https://262.ecma-international.org/11.0/#sec-additional-syntax-string-literals
		number := u16(c - '0')
		for _ in 0 ..< (2 if c < '4' else 1) {
			if digit_of(peek(l)) > 7 {
				break
			}
			number = number * 8 + u16(digit_of(peek(l)))
			l.at += 1
		}
		put_unit(b, number)
	case '8', '9':
		if in_template {
			return false
		}
		l.escaped = true
		put_unit(b, u16(c))
	case:
		l.at -= 1
		if l.at >= len(l.source) {
			return false
		}
		rest := l.source[l.at:]
		if r := rune_next(&rest, true); r != 0x2028 && r != 0x2029 {
			put_rune(b, r)
		}
		l.at = len(l.source) - len(rest)
	}
	return true
}

// From behind the ` or the brace that ends an expression in it
// https://262.ecma-international.org/11.0/#sec-template-literal-lexical-components
@(private)
template_read :: proc "contextless" (l: ^Lexer) {
	if l.failed {
		return
	}
	l.token = .Template
	start, has_mistake := l.at, false
	b := builder(l.vm)
	for {
		if l.at >= len(l.source) {
			lexer_fail(l, "Unterminated template literal")
			return
		}
		switch c := l.source[l.at]; c {
		case '`':
			l.last = true
		case '$':
			if peek(l, 1) != '{' {
				put_unit(&b, '$')
				l.at += 1
				continue
			}
			l.last = false
			l.at += 1
		case '\\':
			// What is wrong with it matters only if there is no function to read it.
			if escape := l.at; !escape_read(l, &b, true) {
				has_mistake = true
				l.at = escape + 2
			}
			continue
		case '\r': // the end of a line is always one \n
			l.at += 1
			if peek(l) != '\n' {
				put_unit(&b, '\n')
			}
			continue
		case:
			rest := l.source[l.at:]
			put_rune(&b, rune_next(&rest, true))
			l.at = len(l.source) - len(rest)
			continue
		}
		l.raw = l.source[start:l.at - (0 if l.last else 1)]
		l.at += 1
		break
	}
	s, ok := builder_done(&b)
	if !ok {
		lexer_fail(l, "")
	}
	l.value = UNDEFINED if has_mistake else s
}

// How a part of a template is written, but with one \n for the end of each line
// https://262.ecma-international.org/11.0/#sec-static-semantics-tv-and-trv
@(private)
template_raw :: proc "contextless" (l: ^Lexer) -> Value {
	b := builder(l.vm)
	for rest := l.raw; len(rest) > 0; {
		r := rune_next(&rest, true)
		if r == '\r' {
			if len(rest) > 0 && rest[0] == '\n' {
				continue
			}
			r = '\n'
		}
		put_rune(&b, r)
	}
	s, ok := builder_done(&b)
	if !ok {
		lexer_fail(l, "")
	}
	return s
}

// The token was / or /=, and is a regular expression
// https://262.ecma-international.org/11.0/#sec-literals-regular-expression-literals
@(private)
regexp_read :: proc "contextless" (l: ^Lexer) {
	if l.failed {
		return
	}
	l.at = l.start + 1
	in_class := false
	for {
		c := peek(l)
		if l.at >= len(l.source) || c == '\n' || c == '\r' || is_separator(l) {
			lexer_fail(l, "Invalid regular expression: missing /")
			return
		}
		if c == '/' && !in_class {
			break
		}
		switch c {
		case '[': in_class = true
		case ']': in_class = false
		case '\\':
			l.at += 1
			if peek(l) == '\n' || peek(l) == '\r' || is_separator(l) {
				continue // for the check above
			}
		}
		l.at += 1
	}
	s := string_new(l.vm, l.source[l.start + 1:l.at], true)
	if s == nil {
		lexer_fail(l, "")
		return
	}
	l.at += 1
	from := l.at
	name_skip(l)
	l.token, l.value, l.flags = .Regexp, string_value(s), l.source[from:l.at]
}

@(private="file")
punctuator_read :: proc "contextless" (l: ^Lexer) {
	@(static, rodata) PUNCTUATORS := [?]struct { // longer ones first
		text:  string,
		token: Token,
	}{
		{">>>=", .Shift_Right_Zero_Assign},
		{"...", .Dots}, {"===", .Strict_Equal}, {"!==", .Strict_Not_Equal}, {"**=", .Power_Assign}, {"<<=", .Shift_Left_Assign},
		{">>=", .Shift_Right_Assign}, {">>>", .Shift_Right_Zero}, {"&&=", .And_Assign}, {"||=", .Or_Assign}, {"??=", .Nullish_Assign},
		{"=>", .Arrow}, {"==", .Equal}, {"!=", .Not_Equal}, {"<=", .Less_Equal}, {">=", .Greater_Equal}, {"&&", .And}, {"||", .Or},
		{"??", .Nullish}, {"?.", .Optional_Dot}, {"++", .Plus_Plus}, {"--", .Minus_Minus}, {"+=", .Add_Assign},
		{"-=", .Subtract_Assign}, {"*=", .Multiply_Assign}, {"/=", .Divide_Assign}, {"%=", .Remainder_Assign},
		{"&=", .Bit_And_Assign}, {"|=", .Bit_Or_Assign}, {"^=", .Bit_Xor_Assign}, {"<<", .Shift_Left}, {">>", .Shift_Right},
		{"**", .Power},
	}
	rest := l.source[l.at:]
	single: Token
	switch rest[0] {
	case '{': single = .Open_Brace
	case '}': single = .Close_Brace
	case '(': single = .Open_Paren
	case ')': single = .Close_Paren
	case '[': single = .Open_Bracket
	case ']': single = .Close_Bracket
	case ';': single = .Semicolon
	case ',': single = .Comma
	case ':': single = .Colon
	case '~': single = .Bit_Not
	case '.': single = .Dot
	case '?': single = .Question
	case '!': single = .Not
	case '+': single = .Add
	case '-': single = .Subtract
	case '*': single = .Multiply
	case '/': single = .Divide
	case '%': single = .Remainder
	case '&': single = .Bit_And
	case '|': single = .Bit_Or
	case '^': single = .Bit_Xor
	case '<': single = .Less
	case '>': single = .Greater
	case '=': single = .Assign
	case:
		lexer_fail(l, "Invalid or unexpected token")
		return
	}
	if len(rest) > 1 && single >= .Dot {
		second := rest[1]
		if second == rest[0] || second == '=' || second == '>' || second == '.' {
			for p in PUNCTUATORS {
				if len(rest) >= len(p.text) && rest[:len(p.text)] == p.text {
					// a?.5:1 is a condition
					// https://262.ecma-international.org/11.0/#sec-punctuators
					if p.token == .Optional_Dot && len(rest) > 2 && rest[2] >= '0' && rest[2] <= '9' {
						break
					}
					l.token = p.token
					l.at += len(p.text)
					return
				}
			}
		}
	}
	l.token = single
	l.at += 1
}