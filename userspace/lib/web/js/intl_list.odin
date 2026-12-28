#+vet !unused-procedures
package js

// Intl.ListFormat: https://402.ecma-international.org/12.0/#listformat-objects

@(private="file")
List_Format :: struct {
	using service: Intl_Service,
	type:          List_Type,
	style:         List_Style,
}

@(private)
List_Type :: enum u8 {
	Conjunction,
	Disjunction,
	Unit,
}

@(private)
List_Style :: enum u8 {
	Long,
	Short,
	Narrow,
}

@(private="file", rodata) TYPES := [?]string{"conjunction", "disjunction", "unit"}
@(private, rodata) LIST_STYLES := [?]string{"long", "short", "narrow"}

@(private="file", rodata)
METHODS := [?]Method{{"format", list_format_text, 1}, {"formatToParts", list_format_parts, 1}, {"resolvedOptions", list_format_options, 0}}

@(private)
list_format_setup :: proc "contextless" (vm: ^VM, intl: ^Object) -> bool {
	_, ok := service_add(vm, intl, "ListFormat", "Intl.ListFormat", list_format_make, .List_Format, METHODS[:])
	return ok
}

// https://402.ecma-international.org/12.0/#sec-Intl.ListFormat
@(private="file")
list_format_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto, list := service_begin(vm, .List_Format, "ListFormat", arg(args, 0)) or_return
	options := arg(args, 1)
	options_check(vm, options) or_return
	is_lookup := option_matcher(vm, options) or_return
	type := option_text(vm, options, "type", TYPES[:], 0) or_return
	style := option_text(vm, options, "style", LIST_STYLES[:], 0) or_return
	l := service_new(vm, List_Format, .List_Format, proto) or_return
	l.type, l.style = List_Type(type), List_Style(style)
	found, _ := locale_find(list, is_lookup)
	l.locale = locale_name(vm, found) or_return
	return object_value(l), true
}

// The strings of a list. Anything else in it is a mistake.
// https://402.ecma-international.org/12.0/#sec-createstringlistfromiterable
@(private="file")
strings_read :: proc "contextless" (vm: ^VM, from: Value) -> (list: ^Array, ok: bool) {
	list = array_new(vm)
	(list != nil) or_return
	if from == UNDEFINED {
		return list, true
	}
	iterator, next := iterator_open(vm, from) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		v, done := iterator_next(vm, iterator, next) or_return
		if done {
			return list, true
		}
		if !is_string(v) {
			throw_type(vm, "A list to be formatted can only have strings")
			iterator_close(vm, iterator, true)
			return
		}
		array_push(vm, list, v) or_return
	}
}

// What is between two of the strings: `count` is how many there are, `is_last` says that only one of them follows.
// "listPatterns" of cldr-misc-full/main/en/listPatterns.json
@(private)
list_between :: proc "contextless" (type: List_Type, style: List_Style, count: int, is_last: bool) -> string {
	switch {
	case type == .Unit:        return " " if style == .Narrow else ", "
	case !is_last:             return ", "
	case type == .Disjunction: return " or " if count == 2 else ", or "
	case style == .Long:       return " and " if count == 2 else ", and "
	case style == .Short:      return " & " if count == 2 else ", & "
	}
	return ", "
}

// https://402.ecma-international.org/12.0/#sec-createpartsfromlist
@(private="file")
list_write :: proc "contextless" (vm: ^VM, this, from: Value, wants_parts: bool) -> (result: Value, ok: bool) {
	l := service_this(vm, List_Format, this, .List_Format, "ListFormat") or_return
	list := strings_read(vm, from) or_return
	t := parts_begin(vm, wants_parts) or_return
	count := int(list.count)
	for v, i in list.items[:count] {
		s := as_string(v)
		burn(vm, 1 + int(s.length) >> 4) or_return
		if i > 0 {
			part_add(&t, .Literal, list_between(l.type, l.style, count, i == count - 1)) or_return
		}
		put_string(&t, s)
		part_end(&t, .Element) or_return
	}
	return parts_done(&t)
}

// https://402.ecma-international.org/12.0/#sec-Intl.ListFormat.prototype.format
@(private="file")
list_format_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return list_write(vm, this, arg(args, 0), false)
}

// https://402.ecma-international.org/12.0/#sec-Intl.ListFormat.prototype.formatToParts
@(private="file")
list_format_parts :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return list_write(vm, this, arg(args, 0), true)
}

// https://402.ecma-international.org/12.0/#sec-Intl.ListFormat.prototype.resolvedoptions
@(private="file")
list_format_options :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	l := service_this(vm, List_Format, this, .List_Format, "ListFormat") or_return
	o := plain_new(vm)
	(o != nil) or_return
	value_add(vm, o, "locale", l.locale, PLAIN) or_return
	option_put(vm, o, "type", TYPES[l.type]) or_return
	return object_value(o), option_put(vm, o, "style", LIST_STYLES[l.style])
}
