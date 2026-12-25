#+vet !unused-procedures
package js

// RegExp.escape: a text as the part of a pattern that matches it and nothing else
// https://262.ecma-international.org/16.0/#sec-regexp.escape

@(private, rodata)
REGEXP_STATICS := [?]Method{{"escape", regexp_escape, 1}}

@(private="file")
regexp_escape :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_string(arg(args, 0)) {
		return UNDEFINED, throw_type(vm, "The argument of RegExp.escape is not a string")
	}
	s := as_string(args[0])
	length := int(s.length)
	b := builder(vm, length + length / 4 + 8)
	for i := 0; i < length; i += 1 {
		burn(vm, 1) or_return
		unit := unit_at(s, i)
		// What comes before it in a pattern could end with \0, \1 or \c.
		is_first := i == 0 && (unit >= '0' && unit <= '9' || unit | 0x20 >= 'a' && unit | 0x20 <= 'z')
		if unit >= 0xD800 && unit < 0xDC00 && i + 1 < length {
			if next := unit_at(s, i + 1); next >= 0xDC00 && next < 0xE000 {
				put_unit(&b, unit)
				put_unit(&b, next)
				i += 1
				continue
			}
		}
		if is_first {
			put_hex(&b, unit)
		} else {
			escaped_put(&b, unit)
		}
	}
	return builder_done(&b)
}

// https://262.ecma-international.org/16.0/#sec-encodeforregexpescape
@(private="file")
escaped_put :: proc "contextless" (b: ^Builder, unit: u16) {
	switch unit {
	case '^', '$', '\\', '.', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|', '/':
		put_unit(b, '\\')
		put_unit(b, unit)
	case 9 ..= 13:
		CONTROLS := "tnvfr"
		put_unit(b, '\\')
		put_unit(b, u16(CONTROLS[unit - 9]))
	case ',', '-', '=', '<', '>', '#', '&', '!', '%', ':', ';', '@', '~', '\'', '`', '"', 0xD800 ..= 0xDFFF: put_hex(b, unit)
	case:
		if is_space(unit) {
			put_hex(b, unit)
		} else {
			put_unit(b, unit)
		}
	}
}

@(private="file")
put_hex :: proc "contextless" (b: ^Builder, unit: u16) {
	DIGITS := "0123456789abcdef"
	is_short := unit <= 0xFF
	put_unit(b, '\\')
	put_unit(b, 'x' if is_short else 'u')
	for shift := 4 if is_short else 12; shift >= 0; shift -= 4 {
		put_unit(b, u16(DIGITS[unit >> uint(shift) & 0xF]))
	}
}
