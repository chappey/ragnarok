#+vet !unused-procedures
// Formats values and sizes as text. Nothing is allocated.
package lib_fmt // not fmt: meta/ also uses core:fmt, and package names must be unique

import "../encoding/hex"
import "../strconv"
import "../text/utf8"

/*
Formats values into a buffer of the caller, as C and core:fmt do:

  %s   a string
  %i   an integer of any type
  %x   the same in hexadecimal, padded to the width of its type: two digits for a u8
  %f   a float with three decimals, or as 1.234e+20 if it is very large
  %v   any of these, a rune or a bool
  %%   %

After Micro-fmt by Jakub Tomšů: https://gist.github.com/jakubtomsu/4ec74e2250ced5bf27f038d844ca2fec, without its
allocation, and without printing structures, which would put their type information into every program. A text that is
too long is cut between two characters. A missing value or one of the wrong type shows as %!i, an extra one as %!.
*/
bprintf :: proc "contextless" (buffer: []u8, format: string, args: ..any) -> string {
	o := Output{bytes = buffer}
	used := 0
	for at := 0; at < len(format); at += 1 {
		if format[at] != '%' || at + 1 == len(format) {
			byte_put(&o, format[at])
			continue
		}
		at += 1
		if format[at] == '%' {
			byte_put(&o, '%')
			continue
		}
		if used == len(args) || !value_put(&o, args[used], format[at]) {
			string_put(&o, "%!")
			byte_put(&o, format[at])
		}
		used = min(used + 1, len(args))
	}
	if used < len(args) {
		string_put(&o, "%!")
	}
	if o.is_cut {
		start := o.count
		for start > 0 && buffer[start - 1] & 0xC0 == 0x80 {
			start -= 1
		}
		start = max(start - 1, 0)
		if _, size := utf8.decode_rune(buffer[start:o.count]); size != o.count - start {
			o.count = start
		}
	}
	return string(buffer[:o.count])
}

// A buffer that text is appended to. What doesn't fit is dropped.
Output :: struct {
	bytes:  []u8,
	count:  int,
	is_cut: bool, // it was full, and takes no more
}

byte_put :: proc "contextless" (o: ^Output, byte: u8) {
	if o.is_cut || o.count == len(o.bytes) {
		o.is_cut = true
		return
	}
	o.bytes[o.count] = byte
	o.count += 1
}

string_put :: proc "contextless" (o: ^Output, text: string) {
	for i in 0 ..< len(text) {
		byte_put(o, text[i])
	}
}

number_put :: proc "contextless" (o: ^Output, value: u64, least := 1) {
	buffer: [20]u8
	digits := strconv.format_u64(&buffer, value)
	for _ in len(digits) ..< least {
		byte_put(o, '0')
	}
	string_put(o, digits)
}

// False if the verb does not apply to the type.
@(private)
value_put :: proc "contextless" (o: ^Output, value: any, verb: u8) -> bool {
	switch v in value {
	case string:
		if verb == 's' || verb == 'v' {
			string_put(o, v)
			return true
		}
	case bool:
		if verb == 'v' {
			string_put(o, "true" if v else "false")
			return true
		}
	case rune:
		if verb == 'v' {
			bytes, count := utf8.encode_rune(v)
			string_put(o, string(bytes[:count]))
			return true
		}
	case f32: return float_put(o, f64(v), verb)
	case f64: return float_put(o, v, verb)
	case u8:  return integer_put(o, u64(v), false, 2, verb)
	case u16: return integer_put(o, u64(v), false, 4, verb)
	case u32: return integer_put(o, u64(v), false, 8, verb)
	case u64: return integer_put(o, v, false, 16, verb)
	case i8:  return integer_put(o, u64(v), v < 0, 2, verb)
	case i16: return integer_put(o, u64(v), v < 0, 4, verb)
	case i32: return integer_put(o, u64(v), v < 0, 8, verb)
	case i64: return integer_put(o, u64(v), v < 0, 16, verb)
	case int: return integer_put(o, u64(v), v < 0, 16, verb)
	case uint:    return integer_put(o, u64(v), false, 16, verb)
	case uintptr: return integer_put(o, u64(v), false, 16, verb)
	}
	return false
}

// `bits` is the number, sign-extended to 64 bits.
@(private)
integer_put :: proc "contextless" (o: ^Output, bits: u64, is_negative: bool, hex_digits: int, verb: u8) -> bool {
	switch verb {
	case 'i', 'v':
		if is_negative {
			byte_put(o, '-')
		}
		number_put(o, -bits if is_negative else bits)
	case 'x':
		for i := hex_digits - 1; i >= 0; i -= 1 {
			byte_put(o, hex.digit(u8(bits >> uint(i * 4))))
		}
	case: return false
	}
	return true
}

@(private)
float_put :: proc "contextless" (o: ^Output, value: f64, verb: u8) -> bool {
	if verb != 'f' && verb != 'v' {
		return false
	}
	if value != value {
		string_put(o, "NaN")
		return true
	}
	size, exponent := abs(value), 0
	if value < 0 {
		byte_put(o, '-')
	}
	if size > max(f64) {
		string_put(o, "Inf")
		return true
	}
	if size >= 1e15 { // above this, three decimals are not exact or overflow a u64
		for size >= 9.9995 {
			size /= 10
			exponent += 1
		}
	}
	thousandths := u64(size * 1000 + 0.5)
	number_put(o, thousandths / 1000)
	byte_put(o, '.')
	number_put(o, thousandths % 1000, 3)
	if exponent > 0 {
		string_put(o, "e+")
		number_put(o, u64(exponent))
	}
	return true
}
