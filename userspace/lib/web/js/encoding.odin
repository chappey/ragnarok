package js

import "base:intrinsics"
import "lib:encoding/charset"
import "lib:encoding/hex"
import "lib:encoding/base64"
import "lib:text/utf8"

// Text as bytes and bytes as text, and random ones: https://encoding.spec.whatwg.org/, atob and btoa, and what of
// https://w3c.github.io/webcrypto/ gives random bytes.

// -- TextEncoder and TextDecoder --

// With what is left of a character whose other bytes come with the next call
Text_Decoder :: struct {
	using object: Object,
	code:         u32, // in UTF-16 the first half of a pair, or 0
	needed, seen: u8, // bytes of the character. In all but UTF-8 `needed` is how many there are of a unit or character that goes on,
	low, high:    u8, // where the next byte has to be, or 0 for 0x80 to 0xBF. In all but UTF-8 they are those bytes.
	encoding:     charset.Encoding,
	state:        charset.State, // in ISO-2022-JP
	is_fatal:     bool,
	keeps_mark:   bool, // ignoreBOM, which means that it is not taken out
	has_begun:    bool, // so there can be no more byte order mark
	goes_on:      bool,
}

@(private="file", rodata)
ENCODER_METHODS := [?]Method{{"encode", encoder_encode, 0}, {"encodeInto", encoder_into, 2}}

@(private="file", rodata)
DECODER_METHODS := [?]Method{{"decode", decoder_decode, 0}}


@(private)
encoder_setup :: proc "contextless" (vm: ^VM) -> (f: ^Function, ok: bool) {
	f = class_make(vm, "TextEncoder", encoder_make, 0, .Text_Encoder, ENCODER_METHODS[:]) or_return
	getter_add(vm, vm.protos[.Text_Encoder], "encoding", text_get, data = 0) or_return
	return f, tag_add(vm, vm.protos[.Text_Encoder], "TextEncoder")
}

@(private)
decoder_setup :: proc "contextless" (vm: ^VM) -> (f: ^Function, ok: bool) {
	f = class_make(vm, "TextDecoder", decoder_make, 0, .Text_Decoder, DECODER_METHODS[:]) or_return
	for name, i in ([?]string{"encoding", "fatal", "ignoreBOM"}) {
		getter_add(vm, vm.protos[.Text_Decoder], name, text_get, data = i) or_return
	}
	return f, tag_add(vm, vm.protos[.Text_Decoder], "TextDecoder")
}

@(private="file")
this_text :: proc "contextless" (vm: ^VM, this: Value, kind: Kind) -> (o: ^Object, ok: bool) {
	if !is_object(this) || as_object(this).kind != kind {
		return nil, throw_type(vm, "Illegal invocation")
	}
	return as_object(this), true
}

@(private="file")
text_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) || as_object(this).kind != .Text_Encoder {
		d := (^Text_Decoder)(this_text(vm, this, .Text_Decoder) or_return)
		switch as_int(vm.callee.data[0]) {
		case 1: return bool_value(d.is_fatal), true
		case 2: return bool_value(d.keeps_mark), true
		}
	}
	name: [16]u8
	encoding := charset.Encoding.Utf8 if as_object(this).kind == .Text_Encoder else (^Text_Decoder)(as_object(this)).encoding
	count := copy(name[:], charset.names[encoding])
	for &c in name[:count] {
		c += 32 if c >= 'A' && c <= 'Z' else 0
	}
	s := string_new(vm, string(name[:count]))
	return string_value(s), s != nil
}

@(private="file")
encoder_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor TextEncoder requires 'new'")
	}
	proto := proto_for(vm, vm.new_target, .Text_Encoder) or_return
	o := object_new(vm, Object, .Text_Encoder, proto)
	return object_value(o), o != nil
}

// https://encoding.spec.whatwg.org/#dom-textencoder-encode
@(private="file")
encoder_encode :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_text(vm, this, .Text_Encoder) or_return
	s := as_string(vm.names[.Empty])
	if arg(args, 0) != UNDEFINED {
		s = to_string(vm, args[0]) or_return
		keep(vm, string_value(s))
	}
	_, size := units_encode(vm, s, nil, true) or_return
	v := view_new(vm, .Uint8, size) or_return
	units_encode(vm, s, view_bytes(v)) or_return
	return object_value(v), true
}

// UTF-8 for as much of a string as there is room for, or only the size of all of it. No character is cut.
@(private="file")
units_encode :: proc "contextless" (vm: ^VM, s: ^String, into: []u8, is_count := false) -> (read, written: int, ok: bool) {
	length := int(s.length)
	if .Wide not_in s.flags { // ASCII
		if is_count {
			return length, length, true
		}
		burn(vm, min(length, len(into)) >> 8) or_return
		read = copy(into, narrow(s)[:length])
		return read, read, true
	}
	for next := 0; read < length; {
		if read >= next {
			burn_portion(vm, 0, length - read, 3 if is_count else 2) or_return
			next = read + PORTION
		}
		c, units := rune_at(s, read)
		code, size := utf8.encode_rune(0xFFFD if c >= 0xD800 && c < 0xE000 else c)
		if !is_count {
			if written + size > len(into) {
				break
			}
			copy(into[written:], code[:size])
		}
		written += size
		read += units
	}
	return read, written, true
}

// As much as there is room for. No character is cut.
// https://encoding.spec.whatwg.org/#dom-textencoder-encodeinto
@(private="file")
encoder_into :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	this_text(vm, this, .Text_Encoder) or_return
	s := to_string(vm, arg(args, 0)) or_return
	keep(vm, string_value(s))
	to := arg(args, 1)
	if !is_object(to) || as_object(to).kind != .View || (^View)(as_object(to)).item != .Uint8 {
		return UNDEFINED, throw_type(vm, "The second argument is not a Uint8Array")
	}
	mutable_check(vm, (^View)(as_object(to)).buffer) or_return
	read, written := units_encode(vm, s, view_bytes((^View)(as_object(to)))) or_return
	o := plain_new(vm)
	(o != nil) or_return
	value_add(vm, o, "read", count_value(read), PLAIN) or_return
	return object_value(o), value_add(vm, o, "written", count_value(written), PLAIN)
}

// https://encoding.spec.whatwg.org/#dom-textdecoder
@(private="file")
decoder_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor TextDecoder requires 'new'")
	}
	proto := proto_for(vm, vm.new_target, .Text_Decoder) or_return
	d := text_decoder_new(vm, arg(args, 0), arg(args, 1), proto) or_return
	return object_value(d), true
}

// What `new TextDecoder` makes, also for a host that needs one. `proto`: nil for the usual one
text_decoder_new :: proc "contextless" (vm: ^VM, label, options: Value, proto: ^Object = nil) -> (d: ^Text_Decoder, ok: bool) {
	encoding := charset.Encoding.Utf8
	if label != UNDEFINED {
		s := to_string(vm, label) or_return
		buffer: [32]u8
		encoding = .Unknown
		// Only blanks of ASCII are left out around it, and not all that a script takes for one:
		// https://encoding.spec.whatwg.org/#concept-encoding-get
		is_blank :: proc "contextless" (c: u16) -> bool {
			return c == ' ' || c == '\t' || c == '\n' || c == '\f' || c == '\r'
		}
		burn(vm, int(s.length) >> 4) or_return
		from, to := 0, int(s.length)
		for from < to && is_blank(unit_at(s, from)) {
			from += 1
		}
		for to > from && is_blank(unit_at(s, to - 1)) {
			to -= 1
		}
		if to - from <= len(buffer) {
			is_plain := true
			for i in from ..< to {
				c := unit_at(s, i)
				buffer[i - from] = u8(min(c, 0x7F))
				is_plain &&= !is_blank(c) && c != '"' && c != '\'' && c != ';' // which charset.encoding_find skips
			}
			if is_plain {
				encoding = charset.encoding_find(string(buffer[:to - from]), .Unknown)
			}
		}
		if encoding == .Unknown {
			return nil, throw_range(vm, "The encoding '%s' is not supported", string_text(s, buffer[:]))
		}
	}
	flags: [2]bool
	if options != NULL {
		flags = switches_read(vm, options, {"fatal", "ignoreBOM"}) or_return
	}
	d = object_new(vm, Text_Decoder, .Text_Decoder, proto if proto != nil else vm.protos[.Text_Decoder])
	(d != nil) or_return
	d.is_fatal, d.keeps_mark, d.encoding = flags[0], flags[1], encoding
	return d, true
}

// Options that are true or false. An empty name is none.
// https://webidl.spec.whatwg.org/#js-dictionary
@(private="file")
switches_read :: proc "contextless" (vm: ^VM, options: Value, names: [2]string) -> (flags: [2]bool, ok: bool) {
	if is_nullish(options) {
		return flags, true
	}
	if !is_object(options) {
		return flags, throw_type(vm, "The options are not an object")
	}
	for name, i in names {
		if name != "" {
			v := get(vm, options, key_of(vm, name) or_return) or_return
			flags[i] = to_boolean(v)
		}
	}
	return flags, true
}

@(private="file")
decoder_decode :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := (^Text_Decoder)(this_text(vm, this, .Text_Decoder) or_return)
	input := arg(args, 0)
	if _, is_bytes := vm_bytes(input); !is_bytes && input != UNDEFINED {
		return UNDEFINED, throw_type(vm, "The input is not an ArrayBuffer or a view of one")
	}
	flags := switches_read(vm, arg(args, 1), {"stream", ""}) or_return
	return text_decode(vm, d, input, flags[0])
}

/*
The text for a buffer, a view or nothing. `goes_on`: more comes, so the beginning of a character waits for its end.
Bytes that are no character become one U+FFFD for the part of a character that they could have been the beginning of. The
byte that did not fit is looked at again.
https://encoding.spec.whatwg.org/#utf-8-decoder
*/
text_decode :: proc "contextless" (vm: ^VM, d: ^Text_Decoder, input: Value, goes_on: bool) -> (result: Value, ok: bool) {
	if !d.goes_on {
		d.needed, d.seen, d.code, d.has_begun, d.state = 0, 0, 0, false, {}
	}
	d.goes_on = goes_on
	// No script runs from here on, so the bytes stay as they are.
	bytes, _ := vm_bytes(input)
	burn(vm, len(bytes) >> 7) or_return
	if d.encoding != .Utf8 {
		return other_decode(vm, d, bytes)
	}
	is_ascii := d.needed == 0
	for byte in bytes {
		is_ascii &&= byte < 0x80
	}
	if is_ascii && len(bytes) > 0 {
		s := string_reserve(vm, len(bytes), false)
		(s != nil) or_return
		copy(narrow(s)[:len(bytes)], bytes)
		d.has_begun = true
		return string_value(s), true
	}
	b := builder(vm, max(len(bytes), 16))
	next := 0
	for i := 0; i < len(bytes); {
		if i >= next {
			burn_portion(vm, 0, len(bytes) - i, 2) or_return
			next = i + PORTION
		}
		byte := bytes[i]
		if d.needed == 0 {
			i += 1
			d.low, d.high, d.seen = 0x80, 0xBF, 0
			switch byte {
			case 0 ..= 0x7F: decoded_put(d, &b, rune(byte))
			case 0xC2 ..= 0xDF: d.needed, d.code = 1, u32(byte & 0x1F)
			case 0xE0 ..= 0xEF:
				d.needed, d.code = 2, u32(byte & 0xF)
				d.low = 0xA0 if byte == 0xE0 else 0x80
				d.high = 0x9F if byte == 0xED else 0xBF
			case 0xF0 ..= 0xF4:
				d.needed, d.code = 3, u32(byte & 7)
				d.low = 0x90 if byte == 0xF0 else 0x80
				d.high = 0x8F if byte == 0xF4 else 0xBF
			case: decoder_wrong(vm, d, &b) or_return
			}
			continue
		}
		if byte < d.low || byte > d.high {
			decoder_wrong(vm, d, &b) or_return
			continue
		}
		i += 1
		d.low, d.high = 0x80, 0xBF
		d.code = d.code << 6 | u32(byte & 0x3F)
		d.seen += 1
		if d.seen == d.needed {
			d.needed = 0
			decoded_put(d, &b, rune(d.code))
		}
	}
	if d.needed != 0 && !d.goes_on {
		decoder_wrong(vm, d, &b) or_return
	}
	return builder_done(&b)
}

// The text of a whole file for the host, that is, without a script that could want to know of errors in it
string_decoded :: proc "contextless" (vm: ^VM, bytes: []u8, encoding: charset.Encoding) -> (result: Value, ok: bool) {
	if encoding == .Utf8 || encoding == .Unknown {
		s := string_new(vm, string(bytes))
		return string_value(s), s != nil
	}
	b := builder(vm, max(len(bytes), 16))
	state: charset.State
	for at := 0; at < len(bytes); {
		c, size, mark := charset.read(bytes[at:], encoding, &state)
		if c != charset.NOTHING {
			put_rune(&b, c)
		}
		if mark != 0 {
			put_rune(&b, mark)
		}
		at += size
	}
	return builder_done(&b)
}

// https://encoding.spec.whatwg.org/#single-byte-decoder, #shared-utf-16-decoder, #euc-kr-decoder, #big5-decoder,
// #shift_jis-decoder, #euc-jp-decoder and #iso-2022-jp-decoder
@(private="file")
other_decode :: proc "contextless" (vm: ^VM, d: ^Text_Decoder, bytes: []u8) -> (result: Value, ok: bool) {
	b := builder(vm, max(len(bytes), 16))
	is_pairs := d.encoding == .Utf16_Le || d.encoding == .Utf16_Be
	for byte, i in bytes {
		burn_portion(vm, i, len(bytes), 2) or_return
		if !is_pairs {
			given, count := [3]u8{d.low, d.high, 0}, int(d.needed)
			given[count] = byte
			given_decode(vm, d, &b, given, count + 1, false) or_return
			continue
		}
		if d.needed == 0 {
			d.needed, d.low = 1, byte
			continue
		}
		d.needed = 0
		unit := u32(d.low) << 8 | u32(byte) if d.encoding == .Utf16_Be else u32(byte) << 8 | u32(d.low)
		if first := d.code; first != 0 {
			d.code = 0
			if unit >= 0xDC00 && unit < 0xE000 {
				decoded_put(d, &b, rune(0x10000 + (first - 0xD800) << 10 + (unit - 0xDC00)))
				continue
			}
			decoder_wrong(vm, d, &b) or_return // and what came instead is looked at by itself
		}
		switch unit {
		case 0xD800 ..< 0xDC00: d.code = unit
		case 0xDC00 ..< 0xE000: decoder_wrong(vm, d, &b) or_return
		case:                   decoded_put(d, &b, rune(unit))
		}
	}
	if !is_pairs && !d.goes_on {
		given_decode(vm, d, &b, {d.low, d.high, 0}, int(d.needed), true) or_return
	}
	if !d.goes_on && (d.needed != 0 || d.code != 0) {
		d.code = 0
		decoder_wrong(vm, d, &b) or_return
	}
	return builder_done(&b)
}

// Reads characters from the first `count` bytes, and keeps what is only the beginning of one unless these are the last. If the
// first of them are no character, those after them are looked at by themselves.
@(private="file")
given_decode :: proc "contextless" (vm: ^VM, d: ^Text_Decoder, b: ^Builder, given: [3]u8, count: int, is_last: bool) -> bool {
	given, count := given, count
	for count > 0 && (is_last || !charset.is_begun(given[:count], d.encoding, d.state)) {
		c, size, mark := charset.read(given[:count], d.encoding, &d.state)
		switch c {
		case charset.NOTHING:
		case 0xFFFD: decoder_wrong(vm, d, b) or_return
		case:
			decoded_put(d, b, c)
			if mark != 0 {
				decoded_put(d, b, mark)
			}
		}
		copy(given[:], given[size:count])
		count -= size
	}
	d.low, d.high, d.needed = given[0], given[1], u8(count)
	return true
}

@(private="file")
decoded_put :: proc "contextless" (d: ^Text_Decoder, b: ^Builder, c: rune) {
	if c != 0xFEFF || d.has_begun || d.keeps_mark {
		put_rune(b, c)
	}
	d.has_begun = true
}

@(private="file")
decoder_wrong :: proc "contextless" (vm: ^VM, d: ^Text_Decoder, b: ^Builder) -> bool {
	d.needed = 0
	if d.is_fatal {
		d.goes_on = false
		return throw_type(vm, "The encoded data was not valid for encoding %s", charset.names[d.encoding])
	}
	decoded_put(d, b, 0xFFFD)
	return true
}

// -- Base64 --

@(private="file", rodata)
BASE64_METHODS := [?]Method{{"atob", base64_decode, 1}, {"btoa", base64_encode, 1}}

@(private)
encoding_setup :: proc "contextless" (vm: ^VM) -> bool {
	return methods_add(vm, vm.global, BASE64_METHODS[:])
}

// https://html.spec.whatwg.org/multipage/webappapis.html#dom-btoa
@(private="file")
base64_encode :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if len(args) == 0 {
		return UNDEFINED, throw_type(vm, "btoa needs an argument")
	}
	s := to_string(vm, args[0]) or_return
	keep(vm, string_value(s))
	length := int(s.length)
	made := string_reserve(vm, (length + 2) / 3 * 4, false)
	(made != nil) or_return
	text, at := narrow(made), 0
	for i := 0; i < length; i += 3 {
		burn_portion(vm, i / 3, (length + 2) / 3, 3) or_return
		three: [3]u8
		count := min(length - i, 3)
		for j in 0 ..< count {
			unit := unit_at(s, i + j)
			if unit > 0xFF {
				return UNDEFINED, throw_named(vm, "InvalidCharacterError", "The string to be encoded contains characters outside of the Latin1 range.")
			}
			three[j] = u8(unit)
		}
		four := base64.encode_group(three[:count])
		at += copy(text[at:][:4], four[:])
	}
	return string_value(made), true
}

// https://infra.spec.whatwg.org/#forgiving-base64-decode
@(private="file")
base64_decode :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if len(args) == 0 {
		return UNDEFINED, throw_type(vm, "atob needs an argument")
	}
	s := to_string(vm, args[0]) or_return
	keep(vm, string_value(s))
	b := builder(vm, max(int(s.length) / 4 * 3, 16))
	bits, digits, padding := u32(0), 0, 0
	is_right := true
	for i in 0 ..< int(s.length) {
		burn_portion(vm, i, int(s.length), 3) or_return
		c := unit_at(s, i)
		switch c {
		case ' ', '\t', '\n', '\f', '\r': continue
		case '=':
			padding += 1
			continue
		}
		value := base64.digit_value(u8(c)) if c < 0x80 else base64.NO_DIGIT
		if padding > 0 || value == base64.NO_DIGIT {
			is_right = false
			break
		}
		bits = bits << 6 | u32(value)
		digits += 1
		if digits % 4 == 0 {
			for shift in ([3]uint{16, 8, 0}) {
				put_unit(&b, u16(bits >> shift & 0xFF))
			}
			bits = 0
		}
	}
	rest := digits % 4
	// The padding is all there, or not at all.
	if !is_right || rest == 1 || padding > 0 && (padding > 2 || rest + padding != 4) {
		return UNDEFINED, throw_named(vm, "InvalidCharacterError", "The string to be decoded is not correctly encoded.")
	}
	if rest >= 2 {
		bits <<= uint(6 * (4 - rest))
		put_unit(&b, u16(bits >> 16 & 0xFF))
		if rest == 3 {
			put_unit(&b, u16(bits >> 8 & 0xFF))
		}
	}
	return builder_done(&b)
}

// -- Random bytes --

@(private="file", rodata)
CRYPTO_METHODS := [?]Method{{"getRandomValues", crypto_values, 1}, {"randomUUID", crypto_uuid, 0}}

@(private)
crypto_new :: proc "contextless" (vm: ^VM) -> (o: ^Object, ok: bool) {
	o = plain_new(vm)
	(o != nil) or_return
	methods_add(vm, o, CRYPTO_METHODS[:], usual = PLAIN) or_return
	if vm.get_subtle != nil {
		getter_add(vm, o, "subtle", vm.get_subtle) or_return
	}
	return o, tag_add(vm, o, "Crypto")
}

// Keys and tokens are made of these, so there is nothing to put in their place. Math.random is no such source.
random_fill :: proc "contextless" (vm: ^VM, bytes: []u8) -> bool {
	if len(bytes) == 0 || vm.random_bytes != nil && vm.random_bytes(vm.random_user_ptr, bytes) {
		return true
	}
	intrinsics.mem_zero(raw_data(bytes), len(bytes))
	return throw_named(vm, "OperationError", "There is no source of random bytes")
}

// https://w3c.github.io/webcrypto/#Crypto-method-getRandomValues
@(private="file")
crypto_values :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := arg(args, 0)
	if !is_object(v) || as_object(v).kind != .View && as_object(v).kind != .Data_View {
		return UNDEFINED, throw_type(vm, "The argument is not a view of an ArrayBuffer")
	}
	if (^View)(as_object(v)).buffer.is_shared { // Web IDL: a view of one needs [AllowShared]
		return UNDEFINED, throw_type(vm, "The array shows a SharedArrayBuffer")
	}
	mutable_check(vm, (^View)(as_object(v)).buffer) or_return
	item := (^View)(as_object(v)).item
	if as_object(v).kind == .Data_View || item >= .Float16 && item <= .Float64 {
		return UNDEFINED, throw_named(vm, "TypeMismatchError", "The array does not have whole numbers")
	}
	bytes := view_bytes((^View)(as_object(v)))
	if len(bytes) > 65536 {
		return UNDEFINED, throw_named(vm, "QuotaExceededError", "More than 65536 random bytes were asked for at once")
	}
	burn(vm, len(bytes) >> 5) or_return
	return v, random_fill(vm, bytes)
}

// https://w3c.github.io/webcrypto/#Crypto-method-randomUUID
@(private="file")
crypto_uuid :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	bytes: [16]u8
	random_fill(vm, bytes[:]) or_return
	bytes[6] = bytes[6] & 0xF | 0x40
	bytes[8] = bytes[8] & 0x3F | 0x80
	text: [36]u8
	at := 0
	for byte, i in bytes {
		if i == 4 || i == 6 || i == 8 || i == 10 {
			text[at] = '-'
			at += 1
		}
		text[at], text[at + 1] = hex.digit(byte >> 4), hex.digit(byte)
		at += 2
	}
	s := string_new(vm, string(text[:]))
	return string_value(s), s != nil
}