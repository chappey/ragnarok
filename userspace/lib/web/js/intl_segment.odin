#+vet !unused-procedures
package js

import "lib:text/unicode"

/*
Intl.Segmenter: https://402.ecma-international.org/12.0/#segmenter-objects

It breaks a text into what people see as characters, into words or into sentences, by the rules of UAX #29. Each of them can be
found from where it starts: what is before its start does not matter.

https://www.unicode.org/reports/tr29/
*/

@(private="file")
Segmenter :: struct {
	using service: Intl_Service,
	granularity:   Granularity,
}

// What `segment` gives, and what goes through that. The text is in `bound`, where the heap finds it.
@(private="file")
Segments :: struct {
	using service: Intl_Service,
	granularity:   Granularity,
	at:            int, // where a segment starts: for the iterator the next one, or else the one that was asked for last
}

@(private="file")
Granularity :: enum u8 {
	Grapheme,
	Word,
	Sentence,
}

@(private="file", rodata) GRANULARITIES := [?]string{"grapheme", "word", "sentence"}

@(private="file", rodata) METHODS := [?]Method{{"segment", segmenter_segment, 1}, {"resolvedOptions", segmenter_options, 0}}
@(private="file", rodata) SEGMENTS_METHODS := [?]Method{{"containing", segments_containing, 1}}
@(private="file", rodata) ITERATOR_METHODS := [?]Method{{"next", segments_next, 0}}

@(private)
segmenter_setup :: proc "contextless" (vm: ^VM, intl: ^Object) -> bool {
	service_add(vm, intl, "Segmenter", "Intl.Segmenter", segmenter_make, .Segmenter, METHODS[:]) or_return
	segments := vm.protos[.Segments]
	methods_add(vm, segments, SEGMENTS_METHODS[:]) or_return
	name := string_static(vm, "[Symbol.iterator]")
	(name != nil) or_return
	iterate := native_new(vm, string_value(name), segments_iterate, 0)
	(iterate != nil) or_return
	(entry_add(vm, segments, vm.names[.Iterator], object_value(iterate), HIDDEN) != nil) or_return
	iterator := vm.protos[.Segment_Iterator]
	iterator.proto = vm.protos[.Iterator_Base]
	methods_add(vm, iterator, ITERATOR_METHODS[:]) or_return
	return tag_add(vm, iterator, "Segmenter String Iterator")
}

// https://402.ecma-international.org/12.0/#sec-intl.segmenter
@(private="file")
segmenter_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto, list := service_begin(vm, .Segmenter, "Segmenter", arg(args, 0)) or_return
	options := arg(args, 1)
	options_check(vm, options) or_return
	is_lookup := option_matcher(vm, options) or_return
	granularity := option_text(vm, options, "granularity", GRANULARITIES[:], 0) or_return
	s := service_new(vm, Segmenter, .Segmenter, proto) or_return
	s.granularity = Granularity(granularity)
	found, _ := locale_find(list, is_lookup)
	s.locale = locale_name(vm, found) or_return
	return object_value(s), true
}

// https://402.ecma-international.org/12.0/#sec-intl.segmenter.prototype.resolvedoptions
@(private="file")
segmenter_options :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := service_this(vm, Segmenter, this, .Segmenter, "Segmenter") or_return
	o := plain_new(vm)
	(o != nil) or_return
	value_add(vm, o, "locale", s.locale, PLAIN) or_return
	return object_value(o), option_put(vm, o, "granularity", GRANULARITIES[s.granularity])
}

// https://402.ecma-international.org/12.0/#sec-intl.segmenter.prototype.segment
@(private="file")
segmenter_segment :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := service_this(vm, Segmenter, this, .Segmenter, "Segmenter") or_return
	keep(vm, object_value(s))
	text := to_string(vm, arg(args, 0)) or_return
	return segments_new(vm, .Segments, s.granularity, string_value(text))
}

// https://402.ecma-international.org/12.0/#sec-%25intlsegmentsprototype%25-%25symbol.iterator%25
@(private="file")
segments_iterate :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := service_this(vm, Segments, this, .Segments, "Segmenter segments object") or_return
	return segments_new(vm, .Segment_Iterator, s.granularity, s.bound)
}

@(private="file")
segments_new :: proc "contextless" (vm: ^VM, kind: Kind, granularity: Granularity, text: Value) -> (result: Value, ok: bool) {
	keep(vm, text)
	s := service_new(vm, Segments, kind, vm.protos[.Segments if kind == .Segments else .Segment_Iterator]) or_return
	s.bound, s.granularity = text, granularity
	return object_value(s), true
}

// https://402.ecma-international.org/12.0/#sec-%25intlsegmentsprototype%25.containing
@(private="file")
segments_containing :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := service_this(vm, Segments, this, .Segments, "Segmenter segments object") or_return
	keep(vm, this)
	text := as_string(s.bound)
	index := to_index(vm, arg(args, 0), -1, int(text.length)) or_return
	if index < 0 || index >= int(text.length) {
		return UNDEFINED, true
	}
	at := s.at if s.at <= index else 0 // Who goes through a text from left to right does not begin at 0 each time.
	for {
		end, is_word := segment_end(vm, text, s.granularity, at) or_return
		if end > index {
			s.at = at
			return segment_data(vm, s, at, end, is_word)
		}
		at = end
	}
}

// https://402.ecma-international.org/12.0/#sec-%25intlsegmentiteratorprototype%25.next
@(private="file")
segments_next :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := service_this(vm, Segments, this, .Segment_Iterator, "Segmenter iterator") or_return
	keep(vm, this)
	text, at := as_string(s.bound), s.at
	if at >= int(text.length) {
		return iterator_result(vm, UNDEFINED, true)
	}
	end, is_word := segment_end(vm, text, s.granularity, at) or_return
	s.at = end
	data := segment_data(vm, s, at, end, is_word) or_return
	keep(vm, data)
	return iterator_result(vm, data, false)
}

// https://402.ecma-international.org/12.0/#sec-createsegmentdataobject
@(private="file")
segment_data :: proc "contextless" (vm: ^VM, s: ^Segments, from, to: int, is_word: bool) -> (result: Value, ok: bool) {
	o := plain_new(vm)
	(o != nil) or_return
	keep(vm, object_value(o))
	part := string_slice(vm, as_string(s.bound), from, to)
	(part != nil) or_return
	value_add(vm, o, "segment", string_value(part), PLAIN) or_return
	value_add(vm, o, "index", number_value(f64(from)), PLAIN) or_return
	value_add(vm, o, "input", s.bound, PLAIN) or_return
	if s.granularity == .Word {
		value_add(vm, o, "isWordLike", bool_value(is_word), PLAIN) or_return
	}
	return object_value(o), true
}

// Where the segment ends that starts there. The text goes on at least there.
@(private="file")
segment_end :: proc "contextless" (vm: ^VM, text: ^String, granularity: Granularity, from: int) -> (end: int, is_word: bool, ok: bool) {
	switch granularity {
	case .Grapheme: end, ok = grapheme_end(vm, text, from)
	case .Word:     end, is_word, ok = word_end(vm, text, from)
	case .Sentence: end, ok = sentence_end(vm, text, from)
	}
	return
}

@(private)
Break_Class :: struct {
	grapheme: Grapheme_Class,
	word:     Word_Class,
}

// "Other" is what no rule names. Extend, Linker and ZWJ are those that go on with what is before them.
@(private="file")
Grapheme_Class :: enum u8 {
	Other,
	CR,
	LF,
	Control,
	Extend,
	Linker, // one of Extend that joins two consonants of an Indic script
	ZWJ,
	Spacing,
	Prepend,
	Consonant,
	Pictographic,
	Flag, // Regional_Indicator: two are a flag
	L,
	V,
	T,
	Hangul, // LV or LVT: which of the two can be computed
}

@(private="file")
Word_Class :: enum u8 {
	Other,
	Letter, // other for the rules, but it is a word: one of a script without spaces between words
	CR,
	Newline, // or LF
	Extend,
	Format,
	ZWJ,
	Space,
	Word_Letter,
	Hebrew,
	Number,
	Katakana,
	Connector, // ExtendNumLet
	Mid_Letter,
	Mid_Number,
	Mid_Both, // MidNumLet
	Apostrophe,
	Quote,
	Flag,
}

@(private="file") WORD_MARKS :: bit_set[Word_Class]{.Extend, .Format, .ZWJ}
@(private="file") LETTERS :: bit_set[Word_Class]{.Word_Letter, .Hebrew}

@(private="file")
break_class :: proc "contextless" (c: rune) -> Break_Class {
	switch {
	case c >= 0xE0000 && c < 0xE1000:
		return {.Extend, .Extend} if c >= 0xE0020 && c < 0xE0080 || c >= 0xE0100 && c < 0xE01F0 else {.Control, .Other}
	case c >= 0x20000:
		return {.Other, .Letter if c < 0x40000 else .Other} // Chinese characters
	}
	low, high := 0, BREAK_HIGH
	if c >= 0x10000 {
		low, high = BREAK_HIGH, len(BREAK_STARTS)
	}
	for high - low > 1 {
		middle := (low + high) / 2
		if BREAK_STARTS[middle] <= u16(c & 0xFFFF) {
			low = middle
		} else {
			high = middle
		}
	}
	letter := BREAK_CLASSES[low]
	return BREAK_PAIRS[letter - 'A' if letter <= 'Z' else letter - 'a' + 26]
}

// https://www.unicode.org/reports/tr29/#Grapheme_Cluster_Boundary_Rules
@(private="file")
grapheme_end :: proc "contextless" (vm: ^VM, text: ^String, from: int) -> (end: int, ok: bool) {
	c, units := rune_at(text, from)
	last := break_class(c).grapheme
	last_char := c
	flags := int(last == .Flag)
	has_picture := last == .Pictographic // and then only what extends it
	has_consonant, is_linked := last == .Consonant, false
	end = from + units
	for end < int(text.length) {
		burn(vm, 1) or_return
		c, units = rune_at(text, end)
		class := break_class(c).grapheme
		joins: bool
		#partial switch class {
		case .Extend, .Linker, .ZWJ, .Spacing: joins = true
		case .Consonant:    joins = is_linked
		case .Pictographic: joins = has_picture && last == .ZWJ
		case .Flag:         joins = last == .Flag && flags == 1
		case .LF:           joins = last == .CR
		case .L, .Hangul:   joins = last == .L
		case .V:            joins = last == .L || last == .V || last == .Hangul && (last_char - 0xAC00) % 28 == 0
		case .T:            joins = last == .V || last == .T || last == .Hangul
		}
		joins ||= last == .Prepend && class != .Control && class != .CR && class != .LF
		if last == .Control || last == .LF || last == .CR && class != .LF || !joins {
			break
		}
		#partial switch class {
		case .Linker: is_linked = has_consonant
		case .Extend, .ZWJ:
			if c == 0x200C { // The only one of them that keeps two consonants apart
				has_consonant, is_linked = false, false
			}
		case: has_consonant, is_linked = class == .Consonant, false
		}
		if class != .Extend && class != .Linker && class != .ZWJ {
			has_picture = class == .Pictographic
		}
		flags += int(class == .Flag)
		last, last_char = class, c
		end += units
	}
	return end, true
}

/*
A word is what has a letter or a number. Those of Chinese, Japanese and Thai would need a dictionary: here, as the rules have
it, each character of them is one, except for a run of Katakana.
https://www.unicode.org/reports/tr29/#Word_Boundary_Rules
*/
@(private="file")
word_end :: proc "contextless" (vm: ^VM, text: ^String, from: int) -> (end: int, is_word: bool, ok: bool) {
	WORDS :: bit_set[Word_Class]{.Letter, .Word_Letter, .Hebrew, .Number, .Katakana}
	c, units := rune_at(text, from)
	last := break_class(c).word // that is not a mark, if there is one
	before := last // with them
	flags := int(last == .Flag)
	is_bridged := false // The next letter or number was seen when the character between was joined.
	is_word = last in WORDS
	end = from + units
	for end < int(text.length) {
		burn(vm, 1) or_return
		c, units = rune_at(text, end)
		both := break_class(c)
		class := both.word
		if last == .Newline || last == .CR {
			if last == .CR && c == '\n' {
				end += units
			}
			break
		}
		if class in WORD_MARKS {
			before = class
			end += units
			continue
		}
		joins, bridges: bool
		#partial switch class {
		case .Word_Letter, .Hebrew: joins = last in LETTERS || last == .Number || last == .Connector || is_bridged
		case .Number:               joins = last in LETTERS || last == .Number || last == .Connector || is_bridged
		case .Katakana:             joins = last == .Katakana || last == .Connector
		case .Connector:            joins = last in LETTERS || last == .Number || last == .Katakana || last == .Connector
		case .Space:                joins = before == .Space
		case .Flag:                 joins = last == .Flag && flags == 1
		case .Mid_Letter, .Mid_Number, .Mid_Both, .Apostrophe, .Quote:
			next: Word_Class
			if last in LETTERS || last == .Number {
				next = word_after(vm, text, end + units) or_return
			}
			switch {
			case last == .Number: bridges = next == .Number && class != .Mid_Letter && class != .Quote
			case class == .Quote: bridges = last == .Hebrew && next == .Hebrew
			case last in LETTERS: bridges = next in LETTERS && class != .Mid_Number
			}
			joins = bridges || last == .Hebrew && class == .Apostrophe
		}
		if !joins && !(before == .ZWJ && both.grapheme == .Pictographic) {
			break
		}
		is_bridged = bridges
		is_word ||= class in WORDS
		flags += int(class == .Flag)
		last, before = class, class
		end += units
	}
	return end, is_word, true
}

// The class of the first character from there on that is not a mark
@(private="file")
word_after :: proc "contextless" (vm: ^VM, text: ^String, from: int) -> (class: Word_Class, ok: bool) {
	for at := from; at < int(text.length); {
		burn(vm, 1) or_return
		c, units := rune_at(text, at)
		class = break_class(c).word
		if class not_in WORD_MARKS {
			return class, true
		}
		at += units
	}
	return .Other, true
}

@(private="file")
Sentence_Class :: enum u8 {
	Other,
	Mark, // Extend or Format
	Line_End, // CR, LF or Sep
	Space,
	Lower,
	Upper,
	Letter,
	Number,
	Dot, // ATerm: it can be in an abbreviation or a number too
	Stop, // STerm: "!", "?" and those of other scripts
	Continue, // a comma and such
	Close, // quotes and parentheses
}

/*
SentenceBreakProperty.txt is made from properties that lib:text/unicode has. Asking for one goes through all of its set, but there is
no need of another table for what is asked for seldom. The few characters where this differs from the file are symbols of Coptic
and Syriac texts and the skin tones of emoji.
https://www.unicode.org/reports/tr29/#Table_Sentence_Break_Property_Values
*/
@(private="file")
sentence_class :: proc "contextless" (vm: ^VM, c: rune) -> (class: Sentence_Class, ok: bool) {
	switch c {
	case '\n', '\r', 0x85, 0x2028, 0x2029:                       return .Line_End, true
	case '.', 0x2024, 0xFE52, 0xFF0E:                            return .Dot, true
	case '!', '?':                                               return .Stop, true
	case '"', '\'', '(', ')', '[', ']', '{', '}', 0x275B ..= 0x2760: return .Close, true
	case 'a' ..= 'z':                                            return .Lower, true
	case 'A' ..= 'Z':                                            return .Upper, true
	case '\t', 0x0B, 0x0C, ' ', 0xA0, 0x1680, 0x2000 ..= 0x200A, 0x202F, 0x205F, 0x3000: return .Space, true
	case ',', '-', ':', ';', 0x37E, 0x55D, 0x60C, 0x60D, 0x7F8, 0x1802, 0x1808, 0x2013, 0x2014, 0x3001, 0xFE10, 0xFE11,
	     0xFE13, 0xFE14, 0xFE31, 0xFE32, 0xFE50, 0xFE51, 0xFE54, 0xFE55, 0xFE58, 0xFE63, 0xFF0C, 0xFF0D, 0xFF1A, 0xFF1B, 0xFF64:
		return .Continue, true
	case 0x5F3, 0x10D0 ..= 0x10FA, 0x10FD ..= 0x10FF, 0x1C90 ..= 0x1CBA, 0x1CBD ..= 0x1CBF:
		return .Letter, true // Georgian does not begin a sentence with a capital letter.
	case 0x66C:  return .Number, true
	case 0x200B: return .Mark, true
	}
	word := break_class(c).word
	if word in WORD_MARKS {
		return .Mark, true
	}
	if word == .Number {
		return .Number, true
	}
	if c < 0x80 {
		return .Other, true
	}
	burn(vm, 200) or_return
	@(static, rodata)
	ASKED := [?]struct {
		name:  string,
		class: Sentence_Class,
	}{
		{"Sentence_Terminal", .Stop}, {"Lowercase", .Lower}, {"Uppercase", .Upper}, {"Lt", .Upper}, {"Alphabetic", .Letter},
		{"Ps", .Close}, {"Pe", .Close}, {"Pi", .Close}, {"Pf", .Close},
	}
	for asked in ASKED {
		if p, has := unicode.property_find(asked.name, "", false); has && unicode.has_property(c, p) {
			return asked.class, true
		}
	}
	return .Other, true
}

/*
Every end of a line ends a sentence, and so does a stop with the quotes and spaces behind it. After a dot it depends on what
follows: "3.5", "U.S.A" and "etc. and" go on.
https://www.unicode.org/reports/tr29/#Sentence_Boundary_Rules
*/
@(private="file")
sentence_end :: proc "contextless" (vm: ^VM, text: ^String, from: int) -> (end: int, ok: bool) {
	State :: enum {
		Inside,
		Stopped, // directly behind the stop
		Closed, // behind quotes that follow it
		Spaced, // behind spaces that follow those
	}
	state: State
	is_dot, is_cased := false, false // whether the stop is a dot, and whether a letter is before it that has two cases
	last: Sentence_Class
	for end = from; end < int(text.length); {
		burn(vm, 1) or_return
		c, units := rune_at(text, end)
		class := sentence_class(vm, c) or_return
		if class == .Mark {
			end += units
			continue
		}
		if state != .Inside {
			switch {
			case class == .Line_End, class == .Continue, class == .Dot, class == .Stop: // They go on in any case.
			case class == .Close && state != .Spaced, class == .Space:
			case is_dot && class == .Number && state == .Stopped:
			case is_dot && class == .Upper && state == .Stopped && is_cased:
			case is_dot && (sentence_goes_on(vm, text, end) or_return):
			case: return end, true
			}
		}
		end += units
		#partial switch class {
		case .Line_End:
			if c == '\r' && end < int(text.length) && unit_at(text, end) == '\n' {
				end += 1
			}
			return end, true
		case .Dot, .Stop:
			state, is_dot, is_cased = .Stopped, class == .Dot, last == .Lower || last == .Upper
		case .Close: state = .Closed if state == .Stopped || state == .Closed else .Inside
		case .Space: state = .Spaced if state != .Inside else .Inside
		case: state = .Inside
		}
		last = class
	}
	return end, true
}

// Whether a small letter comes before any other letter, any other stop and the end of the line
@(private="file")
sentence_goes_on :: proc "contextless" (vm: ^VM, text: ^String, from: int) -> (goes_on: bool, ok: bool) {
	for at := from; at < int(text.length); {
		burn(vm, 1) or_return
		c, units := rune_at(text, at)
		class := sentence_class(vm, c) or_return
		#partial switch class {
		case .Lower: return true, true
		case .Upper, .Letter, .Line_End, .Dot, .Stop: return false, true
		}
		at += units
	}
	return false, true
}
