#+vet !unused-procedures
package js

/*
Intl.PluralRules: https://402.ecma-international.org/12.0/#pluralrules-objects

Which form of a word goes with a number: "1 day" but "2 days", and "1st" but "2nd". `notation`, and numbers in strings and BigInts
that keep all their digits, are from the draft for the next edition, as test262 has them: https://tc39.es/ecma402/.
*/

@(private="file")
Plural_Rules :: struct {
	using service: Intl_Service,
	using digits:  Digit_Rules,
	is_ordinal:    bool,
}

@(private="file") TYPES :: [2]string{"cardinal", "ordinal"}

@(private="file", rodata)
METHODS := [?]Method{{"resolvedOptions", plural_options, 0}, {"select", plural_select, 1}, {"selectRange", plural_select_range, 2}}

@(private)
plural_rules_setup :: proc "contextless" (vm: ^VM, intl: ^Object) -> bool {
	_, ok := service_add(vm, intl, "PluralRules", "Intl.PluralRules", plural_make, .Plural_Rules, METHODS[:])
	return ok
}

// https://tc39.es/ecma402/#sec-intl.pluralrules
@(private="file")
plural_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto, list := service_begin(vm, .Plural_Rules, "PluralRules", arg(args, 0)) or_return
	options := options_coerce(vm, arg(args, 1)) or_return
	is_lookup := option_matcher(vm, options) or_return
	is_ordinal := option_is(vm, options, "type", TYPES) or_return
	digits: Digit_Rules
	digits.notation = Notation(option_text(vm, options, "notation", NOTATIONS[:], 0) or_return)
	digits.is_long = option_is(vm, options, "compactDisplay", COMPACT_DISPLAYS) or_return
	digit_rules_read(vm, options, &digits, 0, 3) or_return

	p := object_new(vm, Plural_Rules, .Plural_Rules, proto)
	(p != nil) or_return
	p.digits, p.is_ordinal = digits, is_ordinal
	found, _ := locale_find(list, is_lookup)
	p.locale = locale_name(vm, found) or_return
	return object_value(p), true
}

// In English a range always goes with the form for others, so that is all there is to it.
// https://www.unicode.org/reports/tr35/tr35-numbers.html#Language_Plural_Rules, and "en" of plurals.json and ordinals.json in
// cldr-core/supplemental
@(private="file")
plural_form :: proc "contextless" (p: ^Plural_Rules, w: ^Written) -> string {
	if !p.is_ordinal {
		return "one" if is_one(w) else "other"
	}
	point := w.point + w.exponent
	if w.kind != .Finite || w.count == 0 || w.count > point {
		return "other"
	}
	digits := exact_digits(&w.exact)[w.from:w.from + w.count]
	if w.count < point || point > 1 && digits[point - 2] == '1' { // 10th, 11th
		return "other"
	}
	switch digits[point - 1] {
	case '1': return "one"
	case '2': return "two"
	case '3': return "few"
	}
	return "other"
}

@(private="file")
plural_read :: proc "contextless" (vm: ^VM, p: ^Plural_Rules, v: Value, w: ^Written) -> bool {
	exact_from_value(vm, v, &w.exact) or_return
	if w.kind == .Finite {
		w.least, w.exponent = number_round(vm, &p.digits, &w.exact) or_return
	}
	return true
}

// https://tc39.es/ecma402/#sec-intl.pluralrules.prototype.select
@(private="file")
plural_select :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := service_this(vm, Plural_Rules, this, .Plural_Rules, "PluralRules") or_return
	w: Written
	plural_read(vm, p, arg(args, 0), &w) or_return
	form := string_static(vm, plural_form(p, &w))
	return string_value(form), form != nil
}

// https://tc39.es/ecma402/#sec-intl.pluralrules.prototype.selectrange
// https://tc39.es/ecma402/#sec-resolvepluralrange
@(private="file")
plural_select_range :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := service_this(vm, Plural_Rules, this, .Plural_Rules, "PluralRules") or_return
	if arg(args, 0) == UNDEFINED || arg(args, 1) == UNDEFINED {
		return UNDEFINED, throw_type(vm, "A range needs a start and an end")
	}
	a, b: Written
	plural_read(vm, p, args[0], &a) or_return
	plural_read(vm, p, args[1], &b) or_return
	if a.kind == .Nan || b.kind == .Nan {
		return UNDEFINED, throw_range(vm, "A range cannot begin or end with NaN")
	}
	is_same := a.is_negative == b.is_negative && has_same_digits(&a, &b)
	form := string_static(vm, plural_form(p, &a) if is_same else "other")
	return string_value(form), form != nil
}

// https://tc39.es/ecma402/#sec-intl.pluralrules.prototype.resolvedoptions
@(private="file")
plural_options :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	p := service_this(vm, Plural_Rules, this, .Plural_Rules, "PluralRules") or_return
	o := plain_new(vm)
	(o != nil) or_return
	types := TYPES
	value_add(vm, o, "locale", p.locale, PLAIN) or_return
	option_put(vm, o, "type", types[int(p.is_ordinal)]) or_return
	option_put(vm, o, "notation", NOTATIONS[p.notation]) or_return
	if p.notation == .Compact {
		option_put(vm, o, "compactDisplay", COMPACT_DISPLAYS[int(p.is_long)]) or_return
	}
	digit_rules_put(vm, o, &p.digits) or_return
	forms := array_new(vm)
	(forms != nil) or_return
	for form in ([4]string{"one", "two", "few", "other"}) {
		if p.is_ordinal || form == "one" || form == "other" {
			s := string_static(vm, form)
			(s != nil && array_push(vm, forms, string_value(s))) or_return
		}
	}
	value_add(vm, o, "pluralCategories", object_value(forms), PLAIN) or_return
	return object_value(o), rounding_put(vm, o, &p.digits)
}
