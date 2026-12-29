package html

import "lib:encoding/charset"
import "lib:text/utf8"

// Takes the text of a page apart. https://html.spec.whatwg.org/multipage/parsing.html#tokenization
// The states there are places in the procedures here, and are named where they begin.

@(private)
Token_Kind :: enum u8 {
	Text,
	Start,
	End,
	Doctype,
	Comment,
	Instruction, // `name` is its target
	Finish,
}

@(private)
Token :: struct {
	kind:    Token_Kind,
	tag:     Tag,
	name:    Span, // of a tag or a doctype
	attrs:   u32,
	attr_count: u16,
	closes:  bool, // it ends in />
	text:    Span,
	public, system: Span,
	has_public, has_system, forced: bool,
}

// What the text up to an end tag is.
@(private)
Raw :: enum u8 {
	None,
	References, // RCDATA: text with character references
	Plain, // RAWTEXT
	Script,
	Rest, // PLAINTEXT: all of it, to the end
}

@(private)
Tokens :: struct {
	d:      ^Document,
	end:    int, // of the page in d.bytes
	at:     int,
	raw:    Raw,
	raw_name: string, // that ends it, or "" if nothing does
	cdata:  bool, // <![CDATA[ is text here
	nulls:  bool, // a byte that is 0 becomes U+FFFD here, and is left out elsewhere
	token:  Token,
	names:  [NAMES_COUNT]u16, // where each is in NAMES, or all 0 as long as nobody looked for one
}

@(private)
byte_at :: proc "contextless" (t: ^Tokens, at: int) -> u8 {
	return t.d.bytes[at] if at < t.end else 0
}

@(private)
span :: proc "contextless" (from, to: int) -> Span {
	return {u32(from), u32(to - from)}
}

@(private)
text_token :: proc "contextless" (t: ^Tokens, from, to: int, references: bool) -> bool {
	t.token = {kind = .Text, text = decoded(t, from, to, references, false)}
	t.at = to
	return to > from
}

@(private)
token_next :: proc "contextless" (t: ^Tokens) {
	for {
		from := t.at
		if from >= t.end {
			t.token = {kind = .Finish}
			return
		}
		if t.raw != .None {
			to := raw_end(t)
			references := t.raw == .References
			if to == from || t.raw == .Rest {
				t.raw = .None
			}
			if to > from {
				t.nulls = true
				text_token(t, from, to, references)
				return
			}
			continue
		}
		// #data-state
		to := from
		for to < t.end {
			if t.d.bytes[to] == '<' {
				// #tag-open-state
				c := byte_at(t, to + 1)
				if is_letter(c) || c == '!' || c == '?' || (c == '/' && to + 2 < t.end) {
					break
				}
			}
			to += 1
		}
		if to > from {
			text_token(t, from, to, true)
			return
		}
		t.at += 2
		switch byte_at(t, from + 1) {
		case '!':
			if markup_take(t) {
				return
			}
		case '?':
			if instruction_take(t) {
				return
			}
		case '/': // #end-tag-open-state
			c := byte_at(t, t.at)
			if is_letter(c) {
				if tag_take(t, .End) {
					return
				}
			} else if c == '>' {
				t.at += 1
			} else {
				bogus_take(t, t.at)
				return
			}
		case:
			t.at -= 1
			if tag_take(t, .Start) {
				return
			}
		}
	}
}

@(private)
tag_skip :: proc "contextless" (t: ^Tokens) -> (end: int) {
	for t.at < t.end && t.d.bytes[t.at] != '>' {
		t.at += 1
	}
	end = t.at
	t.at = min(t.at + 1, t.end)
	return
}

// #bogus-comment-state
@(private)
bogus_take :: proc "contextless" (t: ^Tokens, from: int) {
	comment_token(t, from, tag_skip(t))
}

@(private)
comment_token :: proc "contextless" (t: ^Tokens, from, to: int) {
	t.token = {kind = .Comment, text = decoded(t, from, to, false, true)}
}

// #processing-instruction-open-state. False if the page ends in it, and then there is none.
@(private)
instruction_take :: proc "contextless" (t: ^Tokens) -> bool {
	from := t.at
	for is_letter(byte_at(t, t.at)) || byte_at(t, t.at) == '_' || t.at > from && (byte_at(t, t.at) == '-' || is_digit(byte_at(t, t.at))) {
		t.at += 1
	}
	if t.at == t.end {
		return false
	}
	target := span(from, t.at)
	name := text_of(t.d, target)
	if c := byte_at(t, t.at); name == "" || same(name, "xml") || same(name, "xml-stylesheet") || (!is_space(c) && c != '?' && c != '>') {
		bogus_take(t, from - 1)
		return true
	}
	space_skip(t)
	from = t.at
	to := tag_skip(t)
	if to == t.end {
		return false
	}
	if to > from && t.d.bytes[to - 1] == '?' { // #processing-instruction-questionable-state
		to -= 1
	}
	t.token = {kind = .Instruction, name = target, text = decoded(t, from, to, false, true)}
	return true
}

@(private)
starts :: proc "contextless" (t: ^Tokens, at: int, with: string) -> bool {
	return at + len(with) <= t.end && string(t.d.bytes[at:][:len(with)]) == with
}

@(private)
starts_fold :: proc "contextless" (t: ^Tokens, at: int, with: string) -> bool {
	return at + len(with) <= t.end && same(string(t.d.bytes[at:][:len(with)]), with)
}

// #markup-declaration-open-state. True if there is a token.
@(private)
markup_take :: proc "contextless" (t: ^Tokens) -> bool {
	switch {
	case starts(t, t.at, "--"): // #comment-start-state
		t.at += 2
		from, to := t.at, t.end
		if starts(t, from, ">") || starts(t, from, "->") {
			to = from
			tag_skip(t)
		}
		for t.at < t.end && to == t.end {
			if starts(t, t.at, "-->") || starts(t, t.at, "--!>") { // #comment-end-bang-state
				to = t.at
				tag_skip(t)
			} else {
				t.at += 1
			}
		}
		if to == t.end { // What could have become its end does not count.
			for ending in ([3]string{"--!", "--", "-"}) {
				if to - from >= len(ending) && string(t.d.bytes[to - len(ending):to]) == ending {
					to -= len(ending)
					break
				}
			}
		}
		comment_token(t, from, to)
		return true
	case starts_fold(t, t.at, "doctype"):
		t.at += 7
		doctype_take(t)
		return true
	case t.cdata && starts(t, t.at, "[CDATA["): // #cdata-section-state
		from := t.at + 7
		to := from
		for to < t.end && !starts(t, to, "]]>") {
			to += 1
		}
		some := text_token(t, min(from, t.end), to, false)
		t.at = min(to + 3, t.end)
		return some
	}
	bogus_take(t, t.at)
	return true
}

// #doctype-state
@(private)
doctype_take :: proc "contextless" (t: ^Tokens) {
	t.token = {kind = .Doctype}
	token := &t.token
	space_skip(t)
	from := t.at
	for t.at < t.end && t.d.bytes[t.at] != '>' && !is_space(t.d.bytes[t.at]) {
		t.d.bytes[t.at] = lower(t.d.bytes[t.at])
		t.at += 1
	}
	token.name = span(from, t.at)
	space_skip(t)
	is_public := starts_fold(t, t.at, "public")
	if is_public || starts_fold(t, t.at, "system") {
		t.at += 6
		space_skip(t)
		if is_public {
			token.public, token.has_public = quoted_take(t)
			token.forced = !token.has_public
			space_skip(t)
		}
		if c := byte_at(t, t.at); c == '"' || c == '\'' {
			token.system, token.has_system = quoted_take(t)
		}
		token.forced |= !is_public && !token.has_system
	} else {
		token.forced = byte_at(t, t.at) != '>'
	}
	token.forced |= t.at >= t.end
	tag_skip(t)
}

@(private)
quoted_take :: proc "contextless" (t: ^Tokens) -> (s: Span, ok: bool) {
	quote := byte_at(t, t.at)
	if quote != '"' && quote != '\'' {
		return
	}
	t.at += 1
	from := t.at
	for t.at < t.end && t.d.bytes[t.at] != quote && t.d.bytes[t.at] != '>' {
		t.at += 1
	}
	s = span(from, t.at)
	ok = byte_at(t, t.at) == quote
	t.at += 1 if ok else 0
	return
}

@(private)
space_skip :: proc "contextless" (t: ^Tokens) {
	for t.at < t.end && is_space(t.d.bytes[t.at]) {
		t.at += 1
	}
}

// #tag-name-state. False if the page ends in it, and then there is no such tag.
@(private)
tag_take :: proc "contextless" (t: ^Tokens, kind: Token_Kind) -> bool {
	b := t.d.bytes
	from := t.at
	for t.at < t.end && !is_space(b[t.at]) && b[t.at] != '/' && b[t.at] != '>' {
		b[t.at] = lower(b[t.at])
		t.at += 1
	}
	t.token = {kind = kind, name = span(from, t.at), tag = tag_find(string(b[from:t.at])), attrs = u32(t.d.attr_count)}
	for {
		// #before-attribute-name-state
		space_skip(t)
		if t.at >= t.end {
			t.d.attr_count = int(t.token.attrs)
			return false
		}
		if b[t.at] == '>' {
			t.at += 1
			return true
		}
		if b[t.at] == '/' { // #self-closing-start-tag-state
			t.at += 1
			if byte_at(t, t.at) == '>' {
				t.at += 1
				t.token.closes = true
				return true
			}
			continue
		}
		// #attribute-name-state
		name_at := t.at
		for t.at < t.end && !is_space(b[t.at]) && b[t.at] != '/' && b[t.at] != '>' && (b[t.at] != '=' || t.at == name_at) {
			b[t.at] = lower(b[t.at])
			t.at += 1
		}
		a := Attr{name = span(name_at, t.at)}
		space_skip(t) // #after-attribute-name-state
		if byte_at(t, t.at) == '=' && t.at < t.end { // #before-attribute-value-state
			t.at += 1
			space_skip(t)
			quote := byte_at(t, t.at)
			value_at := t.at
			if quote == '"' || quote == '\'' {
				t.at += 1
				value_at = t.at
				for t.at < t.end && b[t.at] != quote {
					t.at += 1
				}
				a.value = decoded(t, value_at, t.at, true, true)
				t.at += 1
			} else {
				for t.at < t.end && !is_space(b[t.at]) && b[t.at] != '>' {
					t.at += 1
				}
				a.value = decoded(t, value_at, t.at, true, true)
			}
		}
		if t.at >= t.end {
			t.d.attr_count = int(t.token.attrs)
			return false
		}
		if kind == .Start {
			attr_add(t.d, &t.token, a)
		}
	}
}

// Unless there is one of that name already.
@(private)
attr_add :: proc "contextless" (d: ^Document, token: ^Token, a: Attr) {
	for other in d.attrs[token.attrs:][:token.attr_count] {
		if text_of(d, other.name) == text_of(d, a.name) {
			return
		}
	}
	if d.attr_count == len(d.attrs) {
		d.cut = true
		return
	}
	if token.attr_count < 256 { // our choice: nobody means more
		d.attrs[d.attr_count] = a
		d.attr_count += 1
		token.attr_count += 1
	}
}

// Where the end tag is that ends this kind of text, or the end of the page.
@(private)
raw_end :: proc "contextless" (t: ^Tokens) -> int {
	if t.raw == .Rest || t.raw_name == "" {
		return t.end
	}
	b := t.d.bytes
	escaped, double := false, false // only for scripts
	for at := t.at; at < t.end; at += 1 {
		if t.raw == .Script && escaped && starts(t, at, "-->") {
			escaped, double = false, false
		}
		if b[at] != '<' {
			continue
		}
		if t.raw == .Script {
			if starts(t, at, "<!--") && !escaped { // #script-data-escape-start-state
				escaped = true
				if starts(t, at + 4, ">") || starts(t, at + 4, "->") {
					escaped = false
				}
				continue
			}
			if escaped && !double && name_ends(t, at + 1, "script") { // #script-data-double-escape-start-state
				double = true
				continue
			}
		}
		if byte_at(t, at + 1) == '/' && name_ends(t, at + 2, t.raw_name) {
			if !double {
				return at
			}
			double = false // #script-data-double-escape-end-state
		}
	}
	return t.end
}

@(private)
name_ends :: proc "contextless" (t: ^Tokens, at: int, name: string) -> bool {
	if !starts_fold(t, at, name) {
		return false
	}
	c := byte_at(t, at + len(name))
	return is_space(c) || c == '/' || c == '>'
}

// -- Character references --

@(private)
names_index :: proc "contextless" (t: ^Tokens) {
	names := NAMES
	count, begins := 0, true
	for i in 0 ..< len(names) {
		if names[i] == ' ' || names[i] == '\n' {
			begins = true
		} else if begins {
			t.names[count] = u16(i)
			count += 1
			begins = false
		}
	}
}
#assert(len(NAMES) < 65536)

/*
A part of the page with its character references replaced. What comes of them is nearly always shorter, so it takes the
place of the text, which nobody reads again. Only where it is longer, as U+FFFD for a zero byte or &nGt;, all of it goes
behind all others. So a page that fills the memory for its text still has its addresses.
#character-reference-state
*/
@(private)
decoded :: proc "contextless" (t: ^Tokens, from, to: int, references, in_attribute: bool) -> Span {
	b := t.d.bytes
	first := from
	for first < to && b[first] != 0 && (b[first] != '&' || !references) {
		first += 1
	}
	if first == to {
		return span(from, to)
	}
	w := Decoded{d = t.d, from = from, at = first}
	for at := first; at < to; {
		run := at
		for at < to && b[at] != 0 && (b[at] != '&' || !references) {
			at += 1
		}
		decoded_add(&w, b[run:at], at)
		if at == to {
			break
		}
		if b[at] == 0 {
			at += 1
			if in_attribute || t.nulls {
				bytes, size := utf8.encode_rune(0xFFFD)
				decoded_add(&w, bytes[:size], at)
			}
			continue
		}
		meant, count, used := reference_take(t, b[at + 1:to], in_attribute)
		if used == 0 {
			meant[0], count = '&', 1
		}
		at += 1 + used
		decoded_add(&w, meant[:count], at)
	}
	return span(w.from, w.at if !w.moved else t.d.used)
}

@(private)
Decoded :: struct {
	d:        ^Document,
	from, at: int, // what is there so far; once it has moved, it ends where all others do
	moved:    bool,
}

// Adds to it, in front of `next`, which is still to be read.
@(private)
decoded_add :: proc "contextless" (w: ^Decoded, bytes: []u8, next: int) {
	if !w.moved && w.at + len(bytes) <= next {
		w.at += copy(w.d.bytes[w.at:], bytes)
		return
	}
	if !w.moved {
		so_far := w.d.bytes[w.from:w.at]
		w.from, w.moved = w.d.used, true
		bytes_add(w.d, so_far)
	}
	bytes_add(w.d, bytes)
}

// What is meant by the text behind an &, as UTF-8, and how much of that text it was; 0 if it is no reference.
@(private)
reference_take :: proc "contextless" (t: ^Tokens, text: []u8, in_attribute: bool) -> (meant: [8]u8, count, used: int) {
	if len(text) == 0 {
		return
	}
	if text[0] == '#' { // #numeric-character-reference-state
		at := 1
		hex := at < len(text) && lower(text[at]) == 'x'
		at += 1 if hex else 0
		first := at
		value := u32(0)
		for at < len(text) {
			c := lower(text[at])
			digit := u32(16)
			if c >= '0' && c <= '9' {
				digit = u32(c - '0')
			} else if hex && c >= 'a' && c <= 'f' {
				digit = u32(c - 'a' + 10)
			}
			if digit == 16 {
				break
			}
			value = min(value * (16 if hex else 10) + digit, 0x110000)
			at += 1
		}
		if at == first {
			return
		}
		if at < len(text) && text[at] == ';' {
			at += 1
		}
		// #numeric-character-reference-end-state
		switch value {
		case 0, 0xD800 ..= 0xDFFF, 0x110000: value = 0xFFFD
		case 0x80 ..= 0x9F:
			c, _, _ := charset.read({u8(value)}, .Windows_1252)
			value = u32(c)
		}
		bytes, size := utf8.encode_rune(rune(value))
		count = copy(meant[:], bytes[:size])
		return meant, count, at
	}
	// #named-character-reference-state: the longest name that fits
	names := NAMES
	most := 0
	for most < min(len(text), 32) && (is_letter(text[most]) || (text[most] >= '0' && text[most] <= '9')) {
		most += 1
	}
	if most < min(len(text), 32) && text[most] == ';' {
		most += 1
	}
	for length := most; length >= 2; length -= 1 {
		name := string(text[:length])
		if t.names[NAMES_COUNT - 1] == 0 {
			names_index(t)
		}
		from, until := 0, NAMES_COUNT
		for from < until {
			middle := (from + until) / 2
			if name_at(t, middle) < name {
				from = middle + 1
			} else {
				until = middle
			}
		}
		if from == NAMES_COUNT || name_at(t, from) != name {
			continue
		}
		if in_attribute && name[length - 1] != ';' && length < len(text) {
			next := text[length]
			if next == '=' || is_letter(next) || (next >= '0' && next <= '9') {
				return // as in ?a=1&copy=2
			}
		}
		value := rune(0)
		for i := int(t.names[from]) + length + 1; ; i += 1 {
			c := names[i] if i < len(names) else ' '
			switch c {
			case '0' ..= '9': value = value << 4 | rune(c - '0')
			case 'A' ..= 'F': value = value << 4 | rune(c - 'A' + 10)
			case:
				bytes, size := utf8.encode_rune(value)
				count += copy(meant[count:], bytes[:size])
				value = 0
				if c != ',' {
					return meant, count, length
				}
			}
		}
	}
	return
}

@(private)
name_at :: proc "contextless" (t: ^Tokens, number: int) -> string {
	names := NAMES
	from := int(t.names[number])
	to := from
	for names[to] != '=' {
		to += 1
	}
	return names[from:to]
}
