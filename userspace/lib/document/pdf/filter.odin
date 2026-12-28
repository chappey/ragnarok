#+vet !unused-procedures
package lib_pdf

import "base:intrinsics"
import "lib:compress/inflate"
import "lib:draw/image"
import "lib:dsa"

/*
What is in a stream, 7.3.8, through its filters, 7.4. Each is a stage that pulls from the one before, so nobody
needs room for all of it. The stages live in the arena until whoever opened the stream puts that back.
*/

STAGES_MOST    :: 8 // our choice
RAW_BYTES      :: 64 << 10 // of the file at a time
STAGE_BYTES    :: 16 << 10 // that the small filters put out at a time
ROW_BYTES_MOST :: 1 << 20 // our choice, for predictors

// What the bytes that come out are still packed with. These filters are for pictures only.
Codec :: enum u8 {
	None,
	Dct, // JPEG, for lib:draw/image
	Jpx, // JPEG 2000. This and the next ones are not read
	Jbig2,
	Ccitt,
	Unknown,
}

Stream :: struct {
	using source: Source,
	codec:        Codec,
	parameters:   Value, // of the codec
}

@(private)
Source :: struct {
	read:     inflate.Read, // the next piece, or nothing at the end, and then so again
	user_ptr: rawptr,
}

// Bytes one by one from the stage before
@(private)
Input :: struct {
	using source: Source,
	document:     ^Document,
	piece:        []u8,
	at:           int,
}

@(private)
input_more :: proc "contextless" (in_: ^Input) -> bool {
	in_.piece, in_.at = in_.read(in_.user_ptr), 0
	if !charge(in_.document, len(in_.piece)) {
		in_.piece = nil
	}
	return len(in_.piece) > 0
}

@(private)
input_byte :: #force_inline proc "contextless" (in_: ^Input) -> (c: u8, ok: bool) {
	if in_.at >= len(in_.piece) && !input_more(in_) {
		return
	}
	c = in_.piece[in_.at]
	in_.at += 1
	return c, true
}

// Fills as much as there is.
@(private)
input_read :: proc "contextless" (in_: ^Input, into: []u8) -> (count: int) {
	for count < len(into) {
		if in_.at >= len(in_.piece) && !input_more(in_) {
			break
		}
		n := copy(into[count:], in_.piece[in_.at:])
		in_.at += n
		count += n
	}
	return
}

// The next piece of what is in the stream, valid until the next call. Empty at the end.
stream_next :: proc "contextless" (d: ^Document, s: ^Stream) -> []u8 {
	piece := s.read(s.user_ptr)
	return piece if charge(d, len(piece)) else nil
}

// Reads a stream up to its end, or as much as there is room for.
stream_load :: proc "contextless" (d: ^Document, s: ^Stream, into: []u8) -> (count: int, whole: bool) {
	for {
		piece := stream_next(d, s)
		if len(piece) == 0 {
			return count, true
		}
		n := copy(into[count:], piece)
		count += n
		if n < len(piece) {
			return count, false
		}
	}
}

@(private)
Raw :: struct {
	bytes: []u8,
	at:    int,
}

@(private)
raw_next :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	r := (^Raw)(user_ptr)
	piece := r.bytes[r.at:min(r.at + RAW_BYTES, len(r.bytes))]
	r.at += len(piece)
	return piece
}

// Not zeroed: most of a stage is tables and buffers, and a page can open thousands of small streams.
@(private)
stage_new :: proc "contextless" (d: ^Document, $T: typeid) -> ^T {
	charge(d, 1024)
	return (^T)(raw_data(dsa.arena_reserve(&d.arena, size_of(T), 16)))
}

/*
The bytes of a stream as they are in the file, 7.3.8.2. Its length is often wrong, so the end has to be where it
says, and otherwise is looked for.
*/
stream_bytes :: proc "contextless" (d: ^Document, v: Value) -> []u8 {
	if v.kind != .Stream || v.body > len(d.bytes) {
		return nil
	}
	body := d.bytes[v.body:]
	length := get(d, v, "Length")
	if count := integer(length, -1); count >= 0 && count <= len(body) {
		end := count
		for end < len(body) && end < count + 4 && is_blank(body[end]) {
			end += 1
		}
		if begins_with(body, end, "endstream") || begins_with(body, end, "endobj") {
			return body[:count]
		}
	}
	end := bytes_find(body, 0, "endstream")
	charge(d, end if end >= 0 else len(body))
	if end < 0 {
		return body
	}
	if end > 0 && body[end - 1] == '\n' {
		end -= 1
	}
	if end > 0 && body[end - 1] == '\r' {
		end -= 1
	}
	return body[:end]
}

// Not ok if it is no stream, a filter has impossible parameters, or there is no room.
stream_open :: proc "contextless" (d: ^Document, v: Value) -> (s: Stream, ok: bool) {
	if v.kind != .Stream {
		return
	}
	return filters_open(d, v, stream_bytes(d, v), v.owner, stream_method(d, v)), true
}

// The same for bytes that are somewhere else, with the short names that pictures within a page may have. 8.9.7
@(private)
filters_open :: proc "contextless" (d: ^Document, dict: Value, bytes: []u8, owner := Object_Id{}, method := Crypt_Method.None) -> (s: Stream) {
	raw := stage_new(d, Raw)
	if raw == nil {
		return {source = {read = nothing_next}}
	}
	raw^ = {bytes = bytes}
	s.source = {raw_next, raw}
	if method != .None && !unseal_add(d, &s, owner, method, bytes) {
		s.source = {nothing_next, nil}
		return
	}
	filters := get_either(d, dict, "Filter", "F")
	parameters := get_either(d, dict, "DecodeParms", "DP")
	at, parameters_at := 0, 0
	for _ in 0 ..< STAGES_MOST {
		name, given := filters, parameters
		if filters.kind == .Array {
			name = item_get(d, filters, &at) or_break
			if parameters.kind == .Array {
				given, _ = item_get(d, parameters, &parameters_at)
			}
		}
		if name.kind != .Name || s.codec != .None {
			break
		}
		if !filter_add(d, &s, name, given) {
			s.source = {nothing_next, nil}
			break
		}
		if filters.kind != .Array {
			break
		}
	}
	return
}

@(private)
nothing_next :: proc "contextless" (_: rawptr) -> []u8 {
	return nil
}

@(private)
filter_add :: proc "contextless" (d: ^Document, s: ^Stream, name, parameters: Value) -> bool {
	in_ := Input{source = s.source, document = d}
	buffer: [24]u8
	switch name_text(name, buffer[:]) {
	case "FlateDecode", "Fl":
		stage := stage_new(d, Flate)
		if stage == nil {
			return false
		}
		stage.input = in_
		stage.raw = (^Raw)(s.user_ptr) if s.read == raw_next else nil
		inflate.decode_begin(&stage.decoder, .Zlib, nil, max(int), flate_input, stage)
		s.source = {flate_next, stage}
		return predictor_add(d, s, parameters)
	case "LZWDecode", "LZW":
		stage := stage_new(d, Lzw)
		if stage == nil {
			return false
		}
		stage.input = in_
		stage.early = 1 if integer(get(d, parameters, "EarlyChange"), 1) != 0 else 0
		stage.bits, stage.bit_count, stage.is_over = 0, 0, false
		lzw_clear(stage)
		s.source = {lzw_next, stage}
		return predictor_add(d, s, parameters)
	case "ASCII85Decode", "A85":   return small_add(d, s, in_, ascii85_next)
	case "ASCIIHexDecode", "AHx":  return small_add(d, s, in_, ascii_hex_next)
	case "RunLengthDecode", "RL":  return small_add(d, s, in_, run_length_next)
	case "Crypt":                  return true // stream_method has seen to it
	case "DCTDecode", "DCT":       s.codec = .Dct
	case "JPXDecode":              s.codec = .Jpx
	case "JBIG2Decode":            s.codec = .Jbig2
	case "CCITTFaxDecode", "CCF":  s.codec = .Ccitt
	case:                          s.codec = .Unknown
	}
	s.parameters = parameters
	return true
}

// -- Flate, 7.4.4 --

@(private)
Flate :: struct {
	input:   Input,
	raw:     ^Raw, // if it reads right from the file
	decoder: inflate.Decoder,
}

@(private)
flate_input :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	f := (^Flate)(user_ptr)
	input_more(&f.input)
	return f.input.piece
}

// What was good before the data is damaged counts, as does everything if only the sum behind it is wrong.
@(private)
flate_next :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	f := (^Flate)(user_ptr)
	chunk, _ := inflate.decode_next(&f.decoder)
	if f.decoder.error == .Bad_Header && f.raw != nil && len(f.raw.bytes) > 2 {
		f.raw.at = 2 // the two bytes of the header are wrong, which does not say much
		inflate.decode_begin(&f.decoder, .Raw, nil, max(int), flate_input, f)
		f.raw = nil
		chunk, _ = inflate.decode_next(&f.decoder)
	}
	return chunk
}

// -- LZW, 7.4.4.2 --

@(private)
LZW_CODES :: 4096

@(private)
Lzw :: struct {
	input:     Input,
	bits:      u32,
	bit_count: uint,
	width:     uint, // of the next code
	early:     int, // so many codes too soon it gets wider
	count:     int, // of codes that there are
	last:      int, // the code before, or -1
	is_over:   bool,
	before:    [LZW_CODES]u16, // each code is another one
	letter:    [LZW_CODES]u8, // and this byte
	length:    [LZW_CODES]u16,
	out:       [STAGE_BYTES]u8,
}
#assert(STAGE_BYTES > 2 * LZW_CODES)

@(private)
lzw_clear :: proc "contextless" (l: ^Lzw) {
	l.width, l.count, l.last = 9, 258, -1
	for i in 0 ..< 256 {
		l.letter[i], l.length[i] = u8(i), 1
	}
}

@(private)
lzw_next :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	l := (^Lzw)(user_ptr)
	used := 0
	for !l.is_over && used + LZW_CODES <= len(l.out) {
		for l.bit_count < l.width {
			byte, ok := input_byte(&l.input)
			if !ok {
				l.is_over = true
				return l.out[:used]
			}
			l.bits = l.bits << 8 | u32(byte)
			l.bit_count += 8
		}
		l.bit_count -= l.width
		code := int(l.bits >> l.bit_count & (1 << l.width - 1))
		switch {
		case code == 256:
			lzw_clear(l)
			continue
		case code == 257 || code > l.count || (code == l.count && l.last < 0):
			l.is_over = true
			continue
		}
		// A code that is not there yet is the one before with its own first byte.
		from := code if code < l.count else l.last
		length := int(l.length[from])
		at := from
		for i := length - 1; i >= 0; i -= 1 {
			l.out[used + i] = l.letter[at]
			at = int(l.before[at])
		}
		first := l.out[used]
		used += length
		if code == l.count {
			l.out[used] = first
			used += 1
		}
		if l.last >= 0 && l.count < LZW_CODES {
			l.before[l.count], l.letter[l.count], l.length[l.count] = u16(l.last), first, l.length[l.last] + 1
			l.count += 1
		}
		l.last = code
		if l.count + l.early >= 1 << l.width && l.width < 12 {
			l.width += 1
		}
	}
	return l.out[:used]
}

// -- The small ones --

@(private)
Small :: struct {
	input:   Input,
	is_over: bool,
	out:     [STAGE_BYTES]u8,
}

@(private)
small_add :: proc "contextless" (d: ^Document, s: ^Stream, in_: Input, next: inflate.Read) -> bool {
	stage := stage_new(d, Small)
	if stage == nil {
		return false
	}
	stage.input, stage.is_over = in_, false
	s.source = {next, stage}
	return true
}

// 7.4.2
@(private)
ascii_hex_next :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	h := (^Small)(user_ptr)
	used := 0
	for !h.is_over && used < len(h.out) {
		digits, value := 0, u8(0)
		for digits < 2 {
			c, ok := input_byte(&h.input)
			if !ok || c == '>' {
				h.is_over = true
				break
			}
			digit := u8(0)
			switch c {
			case '0' ..= '9': digit = c - '0'
			case 'a' ..= 'f': digit = c - 'a' + 10
			case 'A' ..= 'F': digit = c - 'A' + 10
			case:             continue
			}
			value = value << 4 | digit
			digits += 1
		}
		if digits > 0 {
			h.out[used] = value << 4 if digits == 1 else value
			used += 1
		}
	}
	return h.out[:used]
}

// 7.4.3
@(private)
ascii85_next :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	a := (^Small)(user_ptr)
	used := 0
	for !a.is_over && used + 4 <= len(a.out) {
		group, count := u32(0), 0
		for count < 5 {
			c, ok := input_byte(&a.input)
			if !ok || c == '~' {
				a.is_over = true
				break
			}
			if c == 'z' && count == 0 {
				count = 5
			} else if c >= '!' && c <= 'u' {
				group = group * 85 + u32(c - '!') // one that is too large just wraps around
				count += 1
			}
		}
		for _ in count ..< 5 {
			group = group * 85 + 84
		}
		for i in 0 ..< count - 1 { // the last group has a byte less than it has letters
			a.out[used] = u8(group >> uint(24 - 8 * i))
			used += 1
		}
	}
	return a.out[:used]
}

// 7.4.5
@(private)
run_length_next :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	r := (^Small)(user_ptr)
	used := 0
	for !r.is_over && used + 128 <= len(r.out) {
		length, ok := input_byte(&r.input)
		if !ok || length == 128 {
			r.is_over = true
			break
		}
		if length < 128 {
			count := input_read(&r.input, r.out[used:][:int(length) + 1])
			used += count
			r.is_over = count == 0
			continue
		}
		c: u8
		if c, ok = input_byte(&r.input); !ok {
			r.is_over = true
			break
		}
		for _ in 0 ..< 257 - int(length) {
			r.out[used] = c
			used += 1
		}
	}
	return r.out[:used]
}

// -- Predictors, 7.4.4.4 --

@(private)
Predictor :: struct {
	input:              Input,
	is_png:             bool,
	colors, bits, step: int, // `step` is bytes from one pixel to the next, or 1
	row_bytes:          int,
	last:               []u8, // the row before
	rows:               []u8, // that are put out at once
}

@(private)
predictor_add :: proc "contextless" (d: ^Document, s: ^Stream, parameters: Value) -> bool {
	kind := integer(get(d, parameters, "Predictor"), 1)
	if kind <= 1 {
		return true
	}
	colors := integer(get(d, parameters, "Colors"), 1)
	bits := integer(get(d, parameters, "BitsPerComponent"), 8)
	columns := integer(get(d, parameters, "Columns"), 1)
	if colors < 1 || colors > 64 || bits < 1 || bits > 16 || columns < 1 || columns > ROW_BYTES_MOST {
		return false
	}
	row_bytes := (colors * bits * columns + 7) / 8
	stage := stage_new(d, Predictor)
	if row_bytes > ROW_BYTES_MOST || stage == nil {
		return false
	}
	stage^ = {
		input     = {source = s.source, document = d},
		is_png    = kind >= 10,
		colors    = colors,
		bits      = bits,
		step      = max(colors * bits / 8, 1),
		row_bytes = row_bytes,
		last      = dsa.arena_push(&d.arena, row_bytes, 16),
		rows      = dsa.arena_reserve(&d.arena, max(STAGE_BYTES / row_bytes, 1) * row_bytes, 16),
	}
	s.source = {predictor_next, stage}
	return stage.last != nil && stage.rows != nil
}

@(private)
predictor_next :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	p := (^Predictor)(user_ptr)
	used := 0
	before := p.last
	for used < len(p.rows) {
		filter := u8(0)
		if p.is_png {
			ok: bool
			if filter, ok = input_byte(&p.input); !ok {
				break
			}
		}
		row := p.rows[used:][:p.row_bytes]
		count := input_read(&p.input, row)
		if count == 0 {
			break
		}
		intrinsics.mem_zero(raw_data(row[count:]), len(row) - count)
		if p.is_png {
			image.row_unfilter(row, before, filter, p.step)
		} else {
			row_add_left(p, row)
		}
		before = row
		used += count // the last row can be shorter
		if count < len(row) {
			break
		}
	}
	if used >= p.row_bytes {
		copy(p.last, p.rows[used - p.row_bytes:][:p.row_bytes])
	}
	return p.rows[:used]
}

// Each component is what it adds to the one on its left.
@(private)
row_add_left :: proc "contextless" (p: ^Predictor, row: []u8) {
	switch p.bits {
	case 8:
		for i in p.colors ..< len(row) {
			row[i] += row[i - p.colors]
		}
	case 16:
		for i := 2 * p.colors; i + 1 < len(row); i += 2 {
			k := i - 2 * p.colors
			sum := (u16(row[i]) << 8 | u16(row[i + 1])) + (u16(row[k]) << 8 | u16(row[k + 1]))
			row[i], row[i + 1] = u8(sum >> 8), u8(sum)
		}
	case 1, 2, 4:
		mask := u8(1 << uint(p.bits) - 1)
		each := 8 / p.bits
		for i in p.colors ..< len(row) * each {
			k := i - p.colors
			left := row[k / each] >> uint((each - 1 - k % each) * p.bits) & mask
			shift := uint((each - 1 - i % each) * p.bits)
			sum := (row[i / each] >> shift + left) & mask
			row[i / each] = row[i / each] &~ (mask << shift) | sum << shift
		}
	}
}
