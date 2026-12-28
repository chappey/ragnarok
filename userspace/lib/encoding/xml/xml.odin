#+vet !unused-procedures
/*
A tokenizer for XML 1.0, 2.4 to 2.8 and 3.1: https://www.w3.org/TR/xml/#syntax. It allocates nothing and does not check
that a document is well formed: what cannot be a tag is returned as text. Runs in linear time, as no search is repeated.
*/
package xml

import "lib:encoding/hex"
import "lib:strings"
import "lib:text/utf8"

Token :: struct {
	kind:       enum u8 {Text, Open, Close},
	prefix:     string, // the namespace prefix, before the colon
	name:       string, // without the prefix
	attributes: string,
	text:       string,
	is_empty:   bool, // <br/>, for which no Close comes
	is_raw:     bool, // from CDATA, so & is not a reference
}

Scanner :: struct {
	text: string,
	at:   int,
	ends: [enum u8 {Comment, Data, Instruction, Doctype}]bool, // none of these ends follows, so don't search again
	is_part: bool, // more text will follow: a token that may be incomplete is not returned, and `at` stays before it
}

token_next :: proc "contextless" (s: ^Scanner) -> (t: Token, ok: bool) {
	for s.at < len(s.text) {
		rest := s.text[s.at:]
		if rest[0] != '<' {
			end := 1
			for end < len(rest) && rest[end] != '<' {
				end += 1
			}
			if end == len(rest) && s.is_part {
				return
			}
			s.at += end
			return {text = rest[:end]}, true
		}
		end := 0
		switch {
		case begins(rest, "<!--"): end = end_find(rest, 4, "-->", &s.ends[.Comment])
		case begins(rest, "<?"):   end = end_find(rest, 2, "?>", &s.ends[.Instruction])
		case begins(rest, "<![CDATA["):
			if end = end_find(rest, 9, "]]>", &s.ends[.Data]); end > 0 {
				s.at += end
				return {text = rest[9:end - 3], is_raw = true}, true
			}
		case begins(rest, "<!"):
			if !s.ends[.Doctype] {
				end = doctype_end(rest)
				s.ends[.Doctype] = end == 0
			}
		case:
			if t, end = tag_read(rest); end > 0 {
				s.at += end
				return t, true
			}
		}
		if end == 0 && s.is_part && !sign_alone(rest) {
			s.ends = {}
			return
		}
		if end == 0 { // a < that begins no tag
			s.at += 1
			return {text = rest[:1]}, true
		}
		s.at += end
	}
	return
}

// Whether a < can't begin a tag, whatever text follows, because another < comes before its >.
@(private = "file")
sign_alone :: proc "contextless" (text: string) -> bool {
	if len(text) < 2 || text[1] == '!' || text[1] == '?' {
		return false
	}
	for i in 1 ..< len(text) {
		if text[i] == '<' {
			return true
		}
	}
	return false
}

begins :: proc "contextless" (text, start: string) -> bool {
	return len(text) >= len(start) && text[:len(start)] == start
}

// Returns the index after the next `end`, or 0. Sets `none` if there is none, and then never searches again.
end_find :: proc "contextless" (text: string, from: int, end: string, none: ^bool) -> int {
	if !none^ {
		for at in from ..= len(text) - len(end) {
			if text[at] == end[0] && text[at:][:len(end)] == end {
				return at + len(end)
			}
		}
		none^ = true
	}
	return 0
}

// Declarations in brackets can contain a > themselves.
@(private = "file")
doctype_end :: proc "contextless" (text: string) -> int {
	inside, quote := false, u8(0)
	for at in 2 ..< len(text) {
		c := text[at]
		switch {
		case quote != 0:            quote = 0 if c == quote else quote
		case c == '"' || c == '\'': quote = c
		case c == '[':              inside = true
		case c == ']':              inside = false
		case c == '>' && !inside:   return at + 1
		}
	}
	return 0
}

// A tag contains no <, not even in quotes. 3.1, "No < in Attribute Values"
@(private = "file")
tag_read :: proc "contextless" (text: string) -> (t: Token, end: int) {
	at := 1
	t.kind = .Open
	if at < len(text) && text[at] == '/' {
		t.kind = .Close
		at += 1
	}
	start := at
	first := at
	for at < len(text) && !strings.is_space(text[at]) && text[at] != '/' && text[at] != '>' && text[at] != '<' {
		at += 1
		if text[at - 1] == ':' {
			first = at
		}
	}
	t.prefix, t.name = text[start:max(first - 1, start)], text[first:at]
	if t.name == "" || !(t.name[0] == '_' || t.name[0] >= 0x80 || (strings.lower(t.name[0]) >= 'a' && strings.lower(t.name[0]) <= 'z')) {
		return {}, 0
	}
	first = at
	quote := u8(0)
	for ; at < len(text) && text[at] != '<'; at += 1 {
		c := text[at]
		switch {
		case quote != 0:            quote = 0 if c == quote else quote
		case c == '"' || c == '\'': quote = c
		case c == '>':
			t.attributes = text[first:at]
			t.is_empty = t.kind == .Open && at > first && text[at - 1] == '/'
			return t, at + 1
		}
	}
	return {}, 0
}

// Returns the raw value of an attribute, with references not decoded.
attribute :: proc "contextless" (attributes, name: string) -> (value: string, ok: bool) {
	at := 0
	for key, one in attribute_next(attributes, &at) {
		if key == name {
			return one, true
		}
	}
	return
}

// Iterates over attributes, starting with `at` 0. Attributes without a value are skipped.
attribute_next :: proc "contextless" (attributes: string, at_: ^int) -> (key, value: string, ok: bool) {
	at := at_^
	defer at_^ = at
	for {
		for at < len(attributes) && (strings.is_space(attributes[at]) || attributes[at] == '/' || attributes[at] == '=') {
			at += 1
		}
		first := at
		for at < len(attributes) && !strings.is_space(attributes[at]) && attributes[at] != '=' {
			at += 1
		}
		if at == first {
			return
		}
		key = attributes[first:at]
		for at < len(attributes) && strings.is_space(attributes[at]) {
			at += 1
		}
		if at == len(attributes) || attributes[at] != '=' {
			continue
		}
		at += 1
		for at < len(attributes) && strings.is_space(attributes[at]) {
			at += 1
		}
		if at == len(attributes) {
			return
		}
		quote := attributes[at]
		quoted := quote == '"' || quote == '\''
		if quoted {
			at += 1
		}
		first = at
		for at < len(attributes) && (attributes[at] != quote if quoted else !strings.is_space(attributes[at])) {
			at += 1
		}
		value = attributes[first:at]
		at += 1 if quoted else 0
		return key, value, true
	}
}

// -- Characters --

// Decodes the next character and moves `at`. Bytes that are not valid UTF-8 are read as Windows-1252, for old files.
char_next :: proc "contextless" (text: string, at: ^int, has_references := false) -> rune {
	if has_references && text[at^] == '&' {
		if c, bytes := reference_read(text[at^:]); bytes > 0 {
			at^ += bytes
			return c
		}
	}
	c, bytes := utf8.decode_rune(transmute([]u8)text[at^:])
	if bytes == 0 {
		c, bytes = windows_char(rune(text[at^])), 1
	}
	at^ += bytes
	return c
}

// Maps 0x80 to 0x9F, control characters in Unicode, to what Windows-1252 has there. 0 for the five it leaves undefined.
@(private = "file")
windows_char :: proc "contextless" (c: rune) -> rune {
	@(static, rodata)
	CHARS := [32]u16{
		0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0, 0x017D, 0,
		0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0, 0x017E, 0x0178,
	}
	return rune(CHARS[c - 0x80]) if c >= 0x80 && c < 0xA0 else c
}

// The names of 0xA0 to 0xFF, in order
@(private = "file")
LATIN_NAMES :: "nbsp iexcl cent pound curren yen brvbar sect uml copy ordf laquo not shy reg macr deg plusmn sup2 sup3 acute " +
	"micro para middot cedil sup1 ordm raquo frac14 frac12 frac34 iquest Agrave Aacute Acirc Atilde Auml Aring AElig Ccedil " +
	"Egrave Eacute Ecirc Euml Igrave Iacute Icirc Iuml ETH Ntilde Ograve Oacute Ocirc Otilde Ouml times Oslash Ugrave Uacute " +
	"Ucirc Uuml Yacute THORN szlig agrave aacute acirc atilde auml aring aelig ccedil egrave eacute ecirc euml igrave iacute " +
	"icirc iuml eth ntilde ograve oacute ocirc otilde ouml divide oslash ugrave uacute ucirc uuml yacute thorn yuml "

@(private = "file")
Name :: struct {
	name: string,
	char: rune,
}

@(private = "file", rodata)
g_names := [?]Name{
	{"amp", '&'}, {"lt", '<'}, {"gt", '>'}, {"quot", '"'}, {"apos", '\''},
	{"ndash", 0x2013}, {"mdash", 0x2014}, {"hellip", 0x2026}, {"lsquo", 0x2018}, {"rsquo", 0x2019}, {"ldquo", 0x201C},
	{"rdquo", 0x201D}, {"sbquo", 0x201A}, {"bdquo", 0x201E}, {"lsaquo", 0x2039}, {"rsaquo", 0x203A}, {"bull", 0x2022},
	{"trade", 0x2122}, {"dagger", 0x2020}, {"Dagger", 0x2021}, {"prime", 0x2032}, {"Prime", 0x2033}, {"euro", 0x20AC},
	{"minus", 0x2212}, {"larr", 0x2190}, {"uarr", 0x2191}, {"rarr", 0x2192}, {"darr", 0x2193}, {"ensp", 0x2002},
	{"emsp", 0x2003}, {"thinsp", 0x2009}, {"zwnj", 0x200C}, {"zwj", 0x200D}, {"OElig", 0x152}, {"oelig", 0x153},
	{"Scaron", 0x160}, {"scaron", 0x161}, {"Yuml", 0x178},
}

REFERENCE_BYTES :: 32 // our choice

/*
Decodes a reference such as &#8212;, &#x2014;, or &amp;. Known names are the five of XML and the common ones of XHTML.
4.1 and 4.6: https://www.w3.org/TR/xml/#sec-references. `bytes` is 0 if it is unknown or invalid.
*/
reference_read :: proc "contextless" (text: string) -> (c: rune, bytes: int) {
	end := 1
	for end < min(len(text), REFERENCE_BYTES) && text[end] != ';' {
		end += 1
	}
	if end >= min(len(text), REFERENCE_BYTES) || end == 1 {
		return
	}
	name := text[1:end]
	bytes = end + 1
	if name[0] == '#' {
		is_hex := len(name) > 1 && strings.lower(name[1]) == 'x'
		digits := name[2:] if is_hex else name[1:]
		value := u32(0)
		for i in 0 ..< len(digits) {
			digit := u32(hex.digit_value(digits[i]))
			if digit >= (16 if is_hex else 10) {
				return 0, 0
			}
			value = min(value * (16 if is_hex else 10) + digit, 0x110000)
		}
		if digits == "" {
			return 0, 0
		}
		if value == 0 || value > 0x10FFFF || (value >= 0xD800 && value <= 0xDFFF) {
			return 0xFFFD, bytes
		}
		return windows_char(rune(value)), bytes
	}
	for one in g_names {
		if one.name == name {
			return one.char, bytes
		}
	}
	names := LATIN_NAMES
	c = 0xA0
	first := 0
	for at in 0 ..< len(names) {
		if names[at] == ' ' {
			if names[first:at] == name {
				return c, bytes
			}
			first = at + 1
			c += 1
		}
	}
	return 0, 0
}

// Converts every line end to \n, in place. XML 1.0, 2.11
newlines_unify :: proc "contextless" (text: []u8) -> string {
	count := 0
	for at := 0; at < len(text); at += 1 {
		c := text[at]
		if c == '\r' {
			c = '\n'
			if at + 1 < len(text) && text[at + 1] == '\n' {
				at += 1
			}
		}
		text[count] = c
		count += 1
	}
	return string(text[:count])
}