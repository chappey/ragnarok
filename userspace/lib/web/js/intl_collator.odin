#+vet !unused-procedures
package js

import "lib:text/unicode"

/*
Intl.Collator: https://402.ecma-international.org/12.0/#collator-objects

The order of texts, which String.prototype.localeCompare asks for too. It is that of the Unicode Collation Algorithm with the
data of CLDR, https://www.unicode.org/reports/tr10/: first what the letters are, then their accents, then their case. intl_order.odin
has Latin, Greek and Cyrillic letters and punctuation. This is left out:
- Other scripts come after these in the order of their code points, and their digits are not those from 0 to 9. Small kana are other
  letters than large ones.
- Other symbols, such as arrows and emoji, come in the order of their code points, between punctuation and currencies.
- Several characters are never one letter, as "ch" is in some languages. English has none of these.
*/

@(private="file")
Collator :: struct {
	using service: Intl_Service,
	using rules:   Collation,
	is_search:     bool,
}

@(private="file")
Collation :: struct {
	sensitivity:       Sensitivity,
	first:             Case_First,
	is_numeric:        bool,
	skips_punctuation: bool,
}

@(private="file")
Sensitivity :: enum u8 {
	Variant, // It is the usual one.
	Base,
	Accent,
	Case,
}

@(private="file", rodata)
SENSITIVITIES := [?]string{"variant", "base", "accent", "case"} // as in Sensitivity

@(private="file")
Case_First :: enum u8 {
	False,
	Upper,
	Lower,
}

@(private="file", rodata)
CASES_FIRST := [?]string{"false", "upper", "lower"} // as in Case_First

@(private="file") USAGES :: [2]string{"sort", "search"}

@(private="file", rodata)
METHODS := [?]Method{{"resolvedOptions", collator_options, 0}}

@(private)
collator_setup :: proc "contextless" (vm: ^VM, intl: ^Object) -> bool {
	service_add(vm, intl, "Collator", "Intl.Collator", collator_make, .Collator, METHODS[:]) or_return
	return getter_add(vm, vm.protos[.Collator], "compare", collator_getter)
}

// https://402.ecma-international.org/12.0/#sec-intl.collator
@(private="file")
collator_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for(vm, vm.new_target, .Collator) or_return
	keep(vm, object_value(proto))
	return collator_new(vm, proto, arg(args, 0), arg(args, 1))
}

@(private="file")
collator_new :: proc "contextless" (vm: ^VM, proto: ^Object, locales, given: Value) -> (result: Value, ok: bool) {
	list := locales_read(vm, locales) or_return
	options := options_coerce(vm, given) or_return
	r: Collation
	is_search := option_is(vm, options, "usage", USAGES) or_return
	is_lookup := option_matcher(vm, options) or_return
	buffer: [16]u8
	option_type(vm, options, "collation", buffer[:]) or_return // There is only one order.
	numeric := option_get(vm, options, "numeric") or_return
	first := option_get(vm, options, "caseFirst") or_return
	if first != UNDEFINED {
		s := to_string(vm, first) or_return
		which := text_index(string_value(s), CASES_FIRST[:])
		if which < 0 {
			return UNDEFINED, throw_range(vm, "Invalid value for the option caseFirst")
		}
		r.first = Case_First(which)
	}
	r.is_numeric = numeric != UNDEFINED && to_boolean(numeric)

	// What the tag asks for counts if no option does, and is named in the locale if it is what is done.
	found, extension := locale_find(list, is_lookup)
	followed: [32]u8
	size := 0
	if value, has := extension_value(extension, "kf"); has {
		for text, i in CASES_FIRST {
			if text != value {
				continue
			}
			if first == UNDEFINED {
				r.first = Case_First(i)
			}
			if r.first == Case_First(i) {
				size += copy(followed[size:], "-kf-")
				size += copy(followed[size:], text)
			}
		}
	}
	if value, has := extension_value(extension, "kn"); has && (value == "" || value == "true" || value == "false") {
		wants := value != "false"
		if numeric == UNDEFINED {
			r.is_numeric = wants
		}
		if r.is_numeric == wants {
			size += copy(followed[size:], "-kn" if wants else "-kn-false")
		}
	}
	r.sensitivity = Sensitivity(option_text(vm, options, "sensitivity", SENSITIVITIES[:], 0) or_return)
	skips := option_get(vm, options, "ignorePunctuation") or_return
	r.skips_punctuation = skips != UNDEFINED && to_boolean(skips)

	c := service_new(vm, Collator, .Collator, proto) or_return
	c.rules, c.is_search = r, is_search
	c.locale = locale_name(vm, found, string(followed[:size])) or_return
	return object_value(c), true
}

// https://402.ecma-international.org/12.0/#sec-intl.collator.prototype.compare
@(private="file")
collator_getter :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	c := service_this(vm, Collator, this, .Collator, "Collator") or_return
	if c.bound == UNDEFINED {
		c.bound = native_with(vm, collator_bound, 2, this) or_return
	}
	return c.bound, true
}

// https://402.ecma-international.org/12.0/#sec-collator-compare-functions
@(private="file")
collator_bound :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	c := service_this(vm, Collator, vm.callee.data[0], .Collator, "Collator") or_return
	a := to_string(vm, arg(args, 0)) or_return
	b := to_string(vm, arg(args, 1)) or_return
	return texts_compare(vm, &c.rules, a, b)
}

// https://402.ecma-international.org/12.0/#sup-String.prototype.localeCompare
@(private)
string_locale_compare :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if is_nullish(this) {
		return UNDEFINED, throw_type(vm, "String.prototype.localeCompare called on null or undefined")
	}
	a := to_string(vm, this) or_return
	b := to_string(vm, arg(args, 0)) or_return
	rules: Collation
	if arg(args, 1) != UNDEFINED || arg(args, 2) != UNDEFINED {
		intl_make(vm) or_return
		v := collator_new(vm, vm.protos[.Collator], arg(args, 1), arg(args, 2)) or_return
		rules = (^Collator)(as_object(v)).rules
	}
	return texts_compare(vm, &rules, a, b)
}

// https://402.ecma-international.org/12.0/#sec-intl.collator.prototype.resolvedoptions
@(private="file")
collator_options :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	c := service_this(vm, Collator, this, .Collator, "Collator") or_return
	o := plain_new(vm)
	(o != nil) or_return
	usages := USAGES
	value_add(vm, o, "locale", c.locale, PLAIN) or_return
	option_put(vm, o, "usage", usages[int(c.is_search)]) or_return
	option_put(vm, o, "sensitivity", SENSITIVITIES[c.sensitivity]) or_return
	value_add(vm, o, "ignorePunctuation", bool_value(c.skips_punctuation), PLAIN) or_return
	option_put(vm, o, "collation", "default") or_return
	value_add(vm, o, "numeric", bool_value(c.is_numeric), PLAIN) or_return
	return object_value(o), option_put(vm, o, "caseFirst", CASES_FIRST[c.first])
}

// -- The comparison --

@(private="file")
Level :: enum {
	Letters,
	Accents,
	Case, // only large or small
	Forms, // of letters: case, and characters that only look like others
}

// https://402.ecma-international.org/12.0/#sec-collator-comparestrings
// https://www.unicode.org/reports/tr10/#Step_3
@(private="file")
texts_compare :: proc "contextless" (vm: ^VM, rules: ^Collation, a, b: ^String) -> (result: Value, ok: bool) {
	if a == b {
		return int_value(0), true
	}
	keep(vm, string_value(a))
	keep(vm, string_value(b))
	x := as_string(text_normalize(vm, a, false, false) or_return) // What is the same to a reader is equal.
	keep(vm, string_value(x))
	y := as_string(text_normalize(vm, b, false, false) or_return)
	levels := bit_set[Level]{.Letters}
	switch rules.sensitivity {
	case .Base:
	case .Accent:  levels += {.Accents}
	case .Case:    levels += {.Case}
	case .Variant: levels += {.Accents, .Forms}
	}
	for level in levels {
		p, q := Weights{vm = vm, rules = rules, s = x}, Weights{vm = vm, rules = rules, s = y}
		for {
			v, w := weight_next(&p, level), weight_next(&q, level)
			if vm.error != .None {
				return UNDEFINED, false
			}
			if v != w {
				return int_value(-1 if v < w else 1), true
			}
			if v == 0 {
				break
			}
		}
	}
	return int_value(0), true
}

// Goes through the weights of a text
@(private="file")
Weights :: struct {
	vm:           ^VM,
	rules:        ^Collation,
	s:            ^String,
	at:           int,
	runes:        [unicode.PARTS_MOST]u32, // what one character is made of
	next, count:  int, // of these
	several:      int, // the place in WEIGHTS_SEVERAL, or 0, one too high
	looks_alike:  bool, // They are what a character only looks like.
	digits_to:    int, // where the number ends whose digits are being given
	is_skipping:  bool, // the accents on punctuation that does not count
}

@(private="file") FORM_USUAL :: 2
@(private="file") FORM_ALIKE :: 4
@(private="file") FORM_LARGE :: 8

// The next weight of a level that is not 0, which stands for the end. If the VM has to stop it is 0 too.
@(private="file")
weight_next :: proc "contextless" (w: ^Weights, level: Level) -> u64 {
	for burn(w.vm, 1) {
		letter, accent, form, more := element_next(w)
		if !more {
			return 0
		}
		if w.rules.skips_punctuation {
			if letter != 0 {
				w.is_skipping = letter >> 32 <= WEIGHT_PUNCTUATION
			}
			if w.is_skipping {
				continue
			}
		}
		weight := letter
		switch level {
		case .Letters:
		case .Accents: weight = u64(accent) + 1 if letter | u64(accent) != 0 else 0
		case .Case:    weight = 1 + u64(is_large(form) != (w.rules.first == .Upper)) if letter != 0 else 0
		case .Forms:
			weight = 0
			if letter | u64(accent) != 0 {
				comes_later := w.rules.first != .False && is_large(form) != (w.rules.first == .Upper)
				weight = u64(form) + 1 + (32 if comes_later else 0)
			}
		}
		if weight != 0 {
			return weight
		}
	}
	return 0
}

// https://www.unicode.org/reports/tr10/#Tertiary_Weight_Table
@(private="file")
is_large :: proc "contextless" (form: u32) -> bool {
	return form >= FORM_LARGE && form <= 12 || form == 29
}

/*
What a character, or a part of one, counts for. The weight of a letter has its kind in the upper half: that of intl_order.odin,
or one above all of these, and in the lower half what tells it from others of its kind.
*/
@(private="file")
element_next :: proc "contextless" (w: ^Weights) -> (letter: u64, accent, form: u32, more: bool) {
	if w.several != 0 {
		weight := WEIGHTS_SEVERAL[w.several - 1]
		w.several = w.several + 1 if weight & 0x8000 != 0 else 0
		letter, accent, form = weight_split(weight)
		return letter, accent, form, true
	}
	if w.next == w.count {
		if w.at >= int(w.s.length) {
			return
		}
		c, units := rune_at(w.s, w.at)
		if w.rules.is_numeric && c >= '0' && c <= '9' && w.at >= w.digits_to {
			letter, more = number_next(w)
			return letter, 0, FORM_USUAL, more
		}
		w.at += units
		w.runes[0], w.next, w.count = u32(c), 0, 1
		w.looks_alike = false
		if !is_weighed(c) {
			w.count = unicode.decompose(w.runes[:], c, true)
			w.looks_alike = w.count > 1 || w.runes[0] & unicode.CHAR_MASK != u32(c)
		}
	}
	c := rune(w.runes[w.next] & unicode.CHAR_MASK)
	w.next += 1
	more = true
	if is_weighed(c) {
		weight := WEIGHTS[c if c < WEIGHTS_FIRST_END else c - WEIGHTS_SECOND + WEIGHTS_FIRST_END]
		if weight & 0x8000 != 0 {
			w.several = int(weight & 0x7FFF) + 1
			letter, accent, form, _ = element_next(w)
		} else {
			letter, accent, form = weight_split(weight)
		}
		if w.looks_alike {
			form = max(form, FORM_ALIKE) if form < FORM_LARGE else form + 1
		}
		return
	}

	burn(w.vm, 4) // for looking things up
	form = FORM_ALIKE if w.looks_alike else FORM_USUAL
	if unicode.class_of(c) != 0 {
		return 0, WEIGHT_LETTER + u32(c), form, true
	}
	small := unicode.lower_of(c)
	if small != c {
		form = FORM_LARGE + form - FORM_USUAL
	}
	switch small {
	case 0x180B ..= 0x180F, 0xFE00 ..= 0xFE0F, 0xFEFF, 0xE0000 ..= 0xE0FFF: // How the character before is drawn
		return 0, 0, 0, true
	case 0x30A1 ..= 0x30F6: // Katakana are the same letters as Hiragana.
		small -= 0x60
		form = 18 if w.looks_alike else 17
	case 0x20D0 ..= 0x2BFF, 0x3000 ..= 0x303F, 0x1F000 ..= 0x1FAFF:
		return WEIGHT_SYMBOL << 32 | u64(small), 0, form, true
	}
	return 0xFFFF << 32 | u64(small), 0, form, true
}

@(private="file")
is_weighed :: #force_inline proc "contextless" (c: rune) -> bool {
	return c < WEIGHTS_FIRST_END || c >= WEIGHTS_SECOND && c < WEIGHTS_SECOND_END
}

@(private="file")
weight_split :: #force_inline proc "contextless" (weight: u16) -> (letter: u64, accent, form: u32) {
	kind := u32(weight & 0x3FF)
	form = u32(weight >> 10 & 31)
	return u64(kind) << 32 if kind >= WEIGHT_LETTER else 0, 0 if kind >= WEIGHT_LETTER else kind, form
}

// Numbers are in the order of how many digits they have, and then of these, which come next.
@(private="file")
number_next :: proc "contextless" (w: ^Weights) -> (letter: u64, more: bool) {
	from := w.at
	for w.at < int(w.s.length) && unit_at(w.s, w.at) == '0' {
		w.at += 1
	}
	w.digits_to = w.at
	for w.digits_to < int(w.s.length) && unit_at(w.s, w.digits_to) >= '0' && unit_at(w.s, w.digits_to) <= '9' {
		w.digits_to += 1
	}
	return WEIGHT_DIGIT << 32 | u64(w.digits_to - w.at), burn(w.vm, (w.digits_to - from) >> 2)
}
