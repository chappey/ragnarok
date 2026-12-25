package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:xml"

// Every token, one behind the other: <name|attributes|/ if it is empty>, </name>, (text) and [text without references]
@(private = "file")
tokens_of :: proc(text: string, is_part := false) -> string {
	b := strings.builder_make(context.temp_allocator)
	s := xml.Scanner{text = text, is_part = is_part}
	for t in xml.token_next(&s) {
		switch t.kind {
		case .Open:  fmt.sbprintf(&b, "<%s|%s|%s>", t.name, strings.trim(t.attributes, " /"), "/" if t.is_empty else "")
		case .Close: fmt.sbprintf(&b, "</%s>", t.name)
		case .Text:  fmt.sbprintf(&b, "[%s]" if t.is_raw else "(%s)", t.text)
		}
	}
	return strings.to_string(b)
}

// https://www.w3.org/TR/xml/#syntax. The first ones are like those of James Clark in the suite of the W3C.
@(test)
xml_tokens :: proc(t: ^testing.T) {
	for c in ([][2]string {
			{`<doc a1="v1" />`, `<doc|a1="v1"|/>`},
			{`<doc>a<e/>b</doc >`, `<doc||>(a)<e||/>(b)</doc>`},
			{`<?xml version="1.0"?><!DOCTYPE d [<!ELEMENT d (#PCDATA)><!ENTITY e "]>">]><d>&e;</d>`, `<d||>(&e;)</d>`},
			{`<d><![CDATA[<a>&amp;]]]]><![CDATA[>]]></d>`, `<d||>[<a>&amp;]]][>]</d>`},
			{`<d><!-- <a> - > --><?p <a>?>x</d>`, `<d||>(x)</d>`},
			{`<d a="1>2" b='"'>x</d>`, `<d|a="1>2" b='"'|>(x)</d>`},
			{`<w:p w:a="1"><:q/></w:p>`, `<p|w:a="1"|><q||/></p>`},
			{`<é/>`, `<é||/>`},
			// None of these is a tag, and nothing of it is lost.
			{`a < b <1> <a <b>`, `(a )(<)( b )(<)(1> )(<)(a )<b||>`},
			{`<a b="<c>`, `(<)(a b=")<c||>`},
			{`<!-- <a>`, `(<)(!-- )<a||>`},
			{`<![CDATA[x`, `(<)(![CDATA[x)`},
			{`<`, `(<)`}, {`</`, `(<)(/)`}, {`</>`, `(<)(/>)`}, {``, ``},
		}) {
		testing.expect_value(t, tokens_of(c[0]), c[1])
	}
	testing.expect_value(t, xml.newlines_unify(transmute([]u8)strings.clone("a\r\nb\rc\n\r\r\n", context.temp_allocator)), "a\nb\nc\n\n\n") // 2.11
}

@(test)
xml_attributes_and_characters :: proc(t: ^testing.T) {
	list := ` a="1" b = '2"' c=3 d w:e="" / f="a&lt;" a="5"`
	for c in ([][2]string{{"a", "1"}, {"b", `2"`}, {"c", "3"}, {"w:e", ""}, {"f", "a&lt;"}}) {
		value, ok := xml.attribute(list, c[0])
		testing.expectf(t, ok && value == c[1], "%s is %q", c[0], value)
	}
	for name in ([]string{"d", "e", "", "x", "="}) {
		_, ok := xml.attribute(list, name)
		testing.expectf(t, !ok, "%q is there", name)
	}
	for c in ([]struct {text: string, char: rune, bytes: int} { // 4.1, 4.6
			{"&#65;b", 'A', 5}, {"&#x20AC;", '€', 8}, {"&#X41;", 'A', 6}, {"&amp;", '&', 5}, {"&apos;", '\'', 6}, {"&eacute;", 'é', 8},
			{"&nbsp;", 0xA0, 6}, {"&yuml;", 0xFF, 6}, {"&#0;", 0xFFFD, 4}, {"&#xD800;", 0xFFFD, 8}, {"&#99999999999;", 0xFFFD, 14},
			{"&#x80;", '€', 6}, {"&", '&', 1}, {"&;", '&', 1}, {"&#;", '&', 1}, {"&#x;", '&', 1}, {"&#6a;", '&', 1}, {"&amp", '&', 1},
			{"&nobody;", '&', 1}, {"&#00000000000000000000000000000000065;", '&', 1}, {"& amp;", '&', 1}, {"\x93", '“', 1}, {"\xE2\x82\xAC", '€', 3}, {"\xE2\x82", 'â', 1},
		}) {
		at := 0
		char := xml.char_next(c.text, &at, has_references = true)
		testing.expectf(t, char == c.char && at == c.bytes, "%q is %v of %d bytes", c.text, char, at)
	}
}

/*
Random pieces, put together into anything. All tokens are parts of the text, in order. What comes in two parts gives the
same as all at once: what may go on waits in front.
*/
@(test)
xml_survives_chance :: proc(t: ^testing.T) {
	dice: Dice
	pieces := [?]string{"<", ">", "/", "a", " ", "\"", "'", "=", "<!--", "-->", "<![CDATA[", "]]>", "<?", "?>", "<!DOCTYPE", "[", "]", "&", "&lt;", "x:", "</a>", "<a>", "b='1'", "\xC3", "\n"}
	for _ in 0 ..< 20_000 {
		b := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< roll(&dice, 16) {
			strings.write_string(&b, pieces[roll(&dice, len(pieces))])
		}
		text := strings.to_string(b)
		s := xml.Scanner{text = text}
		before := 0
		for token in xml.token_next(&s) {
			testing.expect(t, s.at > before && s.at <= len(text))
			piece := token.text if token.kind == .Text else token.name
			testing.expectf(t, piece != "" || token.is_raw, "%q", text)
			place := int(uintptr(raw_data(piece)) - uintptr(raw_data(text)))
			testing.expect(t, piece == "" || place >= before && place + len(piece) <= s.at)
			before = s.at
			at := 0
			for _, value in xml.attribute_next(token.attributes, &at) {
				testing.expect(t, len(value) <= len(token.attributes))
			}
		}
		testing.expect_value(t, s.at, len(text))
		first := xml.Scanner{text = text[:roll(&dice, len(text) + 1)], is_part = true}
		for _ in xml.token_next(&first) {
		}
		testing.expectf(t, strings.concatenate({tokens_of(first.text[:first.at]), tokens_of(text[first.at:])}, context.temp_allocator) == tokens_of(text), "%q, cut at %d and %d", text, len(first.text), first.at)
	}
}
