#+vet !unused-procedures
package js

// Bytes as base64 and hexadecimal digits, and back, by the methods of Uint8Array. atob and btoa are in encoding.odin.
// https://262.ecma-international.org/17.0/#sec-uint8array.frombase64
// https://www.rfc-editor.org/rfc/rfc4648

@(private, rodata)
BYTES_METHODS := [?]Method {
	{"setFromBase64", bytes_set_base64, 1},
	{"setFromHex", bytes_set_hex, 1},
	{"toBase64", bytes_to_base64, 0},
	{"toHex", bytes_to_hex, 0},
}

@(private, rodata)
BYTES_STATICS := [?]Method{{"fromBase64", bytes_from_base64, 1}, {"fromHex", bytes_from_hex, 1}}

// What to do with digits at the end that are fewer than four
@(private="file")
Last_Chunk :: enum u8 {
	Loose, // They are bytes too, also without padding.
	Strict, // They need their padding, and no bit may be lost.
	Stop, // They stay unread.
}

@(private="file")
Base64_Options :: struct {
	is_url: bool, // with - and _ in place of + and /
	last:   Last_Chunk,
}

// https://262.ecma-international.org/17.0/#sec-validateuint8array
@(private="file")
this_bytes :: proc "contextless" (vm: ^VM, this: Value) -> (v: ^View, ok: bool) {
	if !is_object(this) || as_object(this).kind != .View || (^View)(as_object(this)).item != .Uint8 {
		return nil, throw_type(vm, "this is not a Uint8Array")
	}
	return (^View)(as_object(this)), true
}

@(private="file")
digits_check :: proc "contextless" (vm: ^VM, v: Value) -> (s: ^String, ok: bool) {
	if !is_string(v) {
		return nil, throw_type(vm, "The digits have to be a string")
	}
	return as_string(v), true
}

// An option is one of these words and not what could be made into one. The first is meant if there is none.
@(private="file")
option_word :: proc "contextless" (vm: ^VM, options: Value, name: string, words: []string) -> (which: int, ok: bool) {
	if options == UNDEFINED {
		return 0, true
	}
	if !is_object(options) {
		return 0, throw_type(vm, "The options are not an object")
	}
	v := get(vm, options, key_of(vm, name) or_return) or_return
	if v == UNDEFINED {
		return 0, true
	}
	if is_string(v) && .Wide not_in as_string(v).flags {
		for word, i in words {
			if string(narrow(as_string(v))[:as_string(v).length]) == word {
				return i, true
			}
		}
	}
	return 0, throw_type(vm, "Invalid value for the option %s", name)
}

@(private="file")
options_read :: proc "contextless" (vm: ^VM, options: Value) -> (o: Base64_Options, ok: bool) {
	ALPHABETS := [?]string{"base64", "base64url"}
	LASTS := [?]string{"loose", "strict", "stop-before-partial"}
	alphabet := option_word(vm, options, "alphabet", ALPHABETS[:]) or_return
	last := option_word(vm, options, "lastChunkHandling", LASTS[:]) or_return
	return {alphabet == 1, Last_Chunk(last)}, true
}

/*
Up to `most` bytes, into `into` unless that is nil, when they are only counted. What comes before a mistake is written. Of
the text, `read` units are done with: digits that would give more bytes than there is room for are not.
https://262.ecma-international.org/17.0/#sec-frombase64
*/
@(private="file")
base64_read :: proc "contextless" (vm: ^VM, s: ^String, o: Base64_Options, into: []u8, most: int) -> (read, written: int, ok: bool) {
	put :: proc "contextless" (into: []u8, at: ^int, bits: u32, count: int) {
		for i in 0 ..< count {
			if into != nil {
				into[at^] = u8(bits >> uint(16 - 8 * i))
			}
			at^ += 1
		}
	}
	if most == 0 {
		return 0, 0, true
	}
	length := int(s.length)
	bits, digits, padding := u32(0), 0, 0
	for i in 0 ..< length {
		burn_portion(vm, i, length, 3) or_return
		value: u32
		switch c := unit_at(s, i); c {
		case ' ', '\t', '\n', '\f', '\r': continue
		case '=':
			padding += 1
			if digits < 2 || digits + padding > 4 {
				return read, written, base64_refuse(vm)
			}
			continue
		case 'A' ..= 'Z': value = u32(c - 'A')
		case 'a' ..= 'z': value = u32(c - 'a') + 26
		case '0' ..= '9': value = u32(c - '0') + 52
		case:
			switch c {
			case '-' if o.is_url else '+': value = 62
			case '_' if o.is_url else '/': value = 63
			case: return read, written, base64_refuse(vm)
			}
		}
		if padding > 0 {
			return read, written, base64_refuse(vm)
		}
		if digits >= 2 && most - written == digits - 1 {
			return read, written, true
		}
		bits = bits << 6 | value
		digits += 1
		if digits == 4 {
			put(into, &written, bits, 3)
			read, bits, digits = i + 1, 0, 0
			if written == most {
				return read, written, true
			}
		}
	}
	if digits > 0 {
		is_whole := digits + padding == 4
		if !is_whole && o.last == .Stop {
			return read, written, true
		}
		bits <<= uint(24 - 6 * digits)
		is_lost := bits & (0xFFFF if digits == 2 else 0xFF) != 0
		if digits == 1 || !is_whole && (padding > 0 || o.last == .Strict) || is_lost && o.last == .Strict {
			return read, written, base64_refuse(vm)
		}
		put(into, &written, bits, digits - 1)
	}
	return length, written, true
}

@(private="file")
base64_refuse :: proc "contextless" (vm: ^VM) -> bool {
	return throw_error(vm, .Syntax_Error, "The string is not base64")
}

// https://262.ecma-international.org/17.0/#sec-fromhex
@(private="file")
hex_read :: proc "contextless" (vm: ^VM, s: ^String, into: []u8) -> (read: int, ok: bool) {
	length := int(s.length)
	if length & 1 != 0 {
		return 0, throw_error(vm, .Syntax_Error, "The string has an odd number of hexadecimal digits")
	}
	count := min(length / 2, len(into))
	for i in 0 ..< count {
		burn_portion(vm, i, count, 2) or_return
		byte := 0
		for unit in ([2]u16{unit_at(s, i * 2), unit_at(s, i * 2 + 1)}) {
			digit := digit_of(u8(unit)) if unit < 0x80 else 16
			if digit > 15 {
				return i * 2, throw_error(vm, .Syntax_Error, "The string has something else than hexadecimal digits")
			}
			byte = byte << 4 | digit
		}
		into[i] = u8(byte)
	}
	return count * 2, true
}

@(private="file")
bytes_from_base64 :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := digits_check(vm, arg(args, 0)) or_return
	o := options_read(vm, arg(args, 1)) or_return
	_, count := base64_read(vm, s, o, nil, max(int)) or_return
	v := view_new(vm, .Uint8, count) or_return
	base64_read(vm, s, o, view_bytes(v), max(int)) or_return
	return object_value(v), true
}

@(private="file")
bytes_from_hex :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := digits_check(vm, arg(args, 0)) or_return
	v := view_new(vm, .Uint8, int(s.length) / 2) or_return
	hex_read(vm, s, view_bytes(v)) or_return
	return object_value(v), true
}

@(private="file")
bytes_set_base64 :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_bytes(vm, this) or_return
	s := digits_check(vm, arg(args, 0)) or_return
	o := options_read(vm, arg(args, 1)) or_return
	v, count := view_check(vm, this) or_return
	read, written := base64_read(vm, s, o, view_bytes(v), count) or_return
	return progress_object(vm, read, written)
}

@(private="file")
bytes_set_hex :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_bytes(vm, this) or_return
	s := digits_check(vm, arg(args, 0)) or_return
	v, _ := view_check(vm, this) or_return
	read := hex_read(vm, s, view_bytes(v)) or_return
	return progress_object(vm, read, read / 2)
}

@(private="file")
progress_object :: proc "contextless" (vm: ^VM, read, written: int) -> (result: Value, ok: bool) {
	o := plain_new(vm)
	(o != nil) or_return
	value_add(vm, o, "read", count_value(read), PLAIN) or_return
	return object_value(o), value_add(vm, o, "written", count_value(written), PLAIN)
}

// https://262.ecma-international.org/17.0/#sec-uint8array.prototype.tobase64
@(private="file")
bytes_to_base64 :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	ALPHABETS := [?]string{"base64", "base64url"}
	this_bytes(vm, this) or_return
	options := arg(args, 0)
	alphabet := option_word(vm, options, "alphabet", ALPHABETS[:]) or_return
	omits_padding := false
	if options != UNDEFINED {
		omits := get(vm, options, key_of(vm, "omitPadding") or_return) or_return
		omits_padding = to_boolean(omits)
	}
	v, _ := view_check(vm, this) or_return
	return base64_text(vm, view_bytes(v), alphabet == 1, omits_padding)
}

// These bytes must be in a block that a script can still reach, or be kept.
base64_text :: proc "contextless" (vm: ^VM, bytes: []u8, for_url := false, omits_padding := false) -> (result: Value, ok: bool) {
	count := len(bytes)
	length := (count + 2) / 3 * 4
	if omits_padding {
		length = (count * 4 + 2) / 3
	}
	s := string_reserve(vm, length, false)
	(s != nil) or_return
	digits := "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_" if for_url else BASE64
	text := narrow(s)
	for i := 0; i < count; i += 3 {
		burn_portion(vm, i / 3, (count + 2) / 3, 3) or_return
		bits := u32(0)
		for j in 0 ..< 3 {
			bits = bits << 8 | (u32(bytes[i + j]) if i + j < count else 0)
		}
		for j in 0 ..< 4 {
			if at := i / 3 * 4 + j; at < length {
				text[at] = digits[bits >> uint(18 - 6 * j) & 0x3F] if i + j <= count else '='
			}
		}
	}
	return string_value(s), true
}

// https://262.ecma-international.org/17.0/#sec-uint8array.prototype.tohex
@(private="file")
bytes_to_hex :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	DIGITS := "0123456789abcdef"
	this_bytes(vm, this) or_return
	v, count := view_check(vm, this) or_return
	s := string_reserve(vm, count * 2, false)
	(s != nil) or_return
	bytes, text := view_bytes(v), narrow(s)
	for i in 0 ..< count {
		burn_portion(vm, i, count, 3) or_return
		text[i * 2] = DIGITS[bytes[i] >> 4]
		text[i * 2 + 1] = DIGITS[bytes[i] & 15]
	}
	return string_value(s), true
}
