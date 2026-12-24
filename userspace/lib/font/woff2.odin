#+vet !unused-procedures
package font

import "lib:brotli"

/*
Fonts of the web, https://www.w3.org/TR/WOFF2/: the tables of an OpenType file as one Brotli stream, with the outlines
taken apart so that they pack better. Here they become a file again that `open` and `face_open` take.
*/

Woff_Error :: enum u8 {
	None,
	Not_Woff2,
	Collection, // of several fonts
	Damaged,
	Too_Long, // for the memory there is
}

woff_error_text :: proc "contextless" (error: Woff_Error) -> string {
	switch error {
	case .None:       return ""
	case .Not_Woff2:  return "not a WOFF2 font"
	case .Collection: return "a collection of fonts"
	case .Damaged:    return "a damaged WOFF2 font"
	case .Too_Long:   return "a font that is too large"
	}
	return ""
}

@(private="file")
HEADER_BYTES :: 48 // https://www.w3.org/TR/WOFF2/#woff20Header-0
@(private="file")
TABLES_MOST  :: 64 // our choice

@(private="file")
Table :: struct {
	tag:       u32,
	version:   u8, // of how it was transformed
	at, size:  int, // in the stream
	size_was:  int,
	to, count: int, // in the file that comes out
}

// Bytes in a row, big-endian. Past the end it gives 0 and is no longer good.
@(private="file")
Stream :: struct {
	data: []u8,
	at:   int,
	bad:  bool,
}

// Where the file grows. What does not fit is left out.
@(private="file")
Writer :: struct {
	data: []u8,
	at:   int,
	full: bool,
}

/*
Unpacks a font to the front of `into`. The scratch memory is for the stream: a power of two, at least brotli.RING_LEAST,
and no less than all tables have in it. Neither may be a part of the other, or of the file.

	file, error := font.woff2_unpack(&g_decoder, packed, g_scratch[:], g_file[:])
*/
woff2_unpack :: proc "contextless" (d: ^brotli.Decoder, packed, scratch, into: []u8) -> (file: []u8, error: Woff_Error) {
	r := Stream{data = packed}
	if u32_next(&r) != 0x774F_4632 {
		return nil, .Not_Woff2
	}
	flavor, length, count := u32_next(&r), int(u32_next(&r)), int(u16_next(&r))
	if flavor == 0x7474_6366 /* ttcf */ {
		return nil, .Collection
	}
	r.at = 20
	stream := int(u32_next(&r))
	if len(packed) < HEADER_BYTES || length != len(packed) || count == 0 || count > TABLES_MOST {
		return nil, .Damaged
	}
	list: [TABLES_MOST]Table
	tables := list[:count]
	r.at = HEADER_BYTES
	total := tables_read(&r, tables) or_return
	if r.bad || stream > len(packed) - r.at || !blocks_ok(packed, r.at + stream) {
		return nil, .Damaged
	}
	if total > len(scratch) {
		return nil, .Too_Long
	}

	// The ring is as large as all of the output, so nothing in it is ever written over.
	brotli.decode_begin(d, packed[r.at:][:stream], scratch, total)
	for _ in brotli.decode_next(d) {}
	if d.error != .None || d.written != total || d.taken != stream {
		return nil, .Too_Long if d.error == .No_Memory else .Damaged
	}
	return file_build(tables, flavor, scratch[:total], into)
}

// https://www.w3.org/TR/WOFF2/#table_dir_format-0. Returns how many bytes all of them have in the stream.
@(private="file")
tables_read :: proc "contextless" (r: ^Stream, tables: []Table) -> (total: int, error: Woff_Error) {
	@(static, rodata) TAGS := "cmapheadhheahmtxmaxpnameOS/2postcvt fpgmglyflocaprepCFF VORGEBDT" +
		"EBLCgasphdmxkernLTSHPCLTVDMXvheavmtxBASEGDEFGPOSGSUBEBSCJSTFMATH" +
		"CBDTCBLCCOLRCPALSVG sbixacntavarbdatblocbslncvarfdscfeatfmtxfvar" +
		"gvarhstyjustlcarmortmorxopbdproptrakZapfSilfGlatGlocFeatSill"
	#assert(len("cmapheadhheahmtxmaxpnameOS/2postcvt fpgmglyflocaprepCFF VORGEBDT") == 64)
	for &t, i in tables {
		flags := u8_next(r)
		if known := int(flags & 63); known < 63 {
			t.tag = get_u32(transmute([]u8)TAGS, 4 * known)
		} else {
			t.tag = u32_next(r)
		}
		t.version = u8(flags >> 6)
		size, ok := base_128(r)
		if !ok {
			return 0, .Damaged
		}
		t.size, t.size_was = size, size
		plain := t.version == 0
		switch t.tag {
		case GLYF, LOCA:
			plain = t.version == 3
			if t.version != 3 && t.version != 0 {
				return 0, .Damaged
			}
		case HMTX:
			if t.version > 1 {
				return 0, .Damaged
			}
		case:
			if t.version != 0 {
				return 0, .Damaged
			}
		}
		if !plain {
			if t.size, ok = base_128(r); !ok {
				return 0, .Damaged
			}
		}
		for other in tables[:i] {
			if other.tag == t.tag {
				return 0, .Damaged
			}
		}
		t.at = total
		total += t.size
	}
	return
}

@(private="file")
GLYF :: 0x676C_7966
@(private="file")
LOCA :: 0x6C6F_6361
@(private="file")
HMTX :: 0x686D_7478
@(private="file")
HHEA :: 0x6868_6561
@(private="file")
HEAD :: 0x6865_6164

// Behind the tables may only be what the header says, and up to three bytes in front of it.
// https://www.w3.org/TR/WOFF2/#FileStructure-0
@(private="file")
blocks_ok :: proc "contextless" (packed: []u8, end: int) -> bool {
	end := end
	for at in ([2]int{28, 40}) { // metadata, and private data
		from, size := int(get_u32(packed, at)), int(get_u32(packed, at + 4))
		if size == 0 {
			continue
		}
		if from != (end + 3) &~ 3 || size > len(packed) - from {
			return false
		}
		end = from + size
	}
	return len(packed) == end || len(packed) == (end + 3) &~ 3
}

@(private="file")
table_named :: proc "contextless" (tables: []Table, tag: u32) -> ^Table {
	for &t in tables {
		if t.tag == tag {
			return &t
		}
	}
	return nil
}

@(private="file")
file_build :: proc "contextless" (tables: []Table, flavor: u32, stream, into: []u8) -> (file: []u8, error: Woff_Error) {
	w := Writer{data = into, at = 12 + 16 * len(tables)}
	glyf, loca, hmtx := table_named(tables, GLYF), table_named(tables, LOCA), table_named(tables, HMTX)
	// Both or neither: https://www.w3.org/TR/WOFF2/#loca_table_format-0
	if (glyf == nil) != (loca == nil) || glyf != nil && glyf.version != loca.version {
		return nil, .Damaged
	}
	if glyf != nil && glyf.version == 0 {
		glyphs_build(&w, glyf, loca, stream) or_return
	}
	for &t in tables {
		if t.tag == HMTX && t.version == 1 || (t.tag == GLYF || t.tag == LOCA) && t.version == 0 {
			continue
		}
		t.to, t.count = w.at, t.size
		bytes_put(&w, stream[t.at:][:t.size])
		pad(&w, 4)
	}
	if w.full {
		return nil, .Too_Long
	}
	if hmtx != nil && hmtx.version == 1 {
		widths_build(&w, tables, hmtx, stream) or_return
		pad(&w, 4)
	}
	end := w.at

	// The directory is sorted, and has the sum of each table.
	// https://learn.microsoft.com/en-us/typography/opentype/spec/otff#table-directory
	w.at = 0
	log := 0
	for 2 << uint(log) <= len(tables) {
		log += 1
	}
	u32_put(&w, flavor)
	u16_put(&w, len(tables))
	u16_put(&w, 16 << uint(log))
	u16_put(&w, log)
	u16_put(&w, 16 * len(tables) - 16 << uint(log))
	head := table_named(tables, HEAD)
	if head != nil && head.count >= 12 {
		place := Writer{data = into, at = head.to + 8}
		u32_put(&place, 0)
	}
	all, before := u32(0), u32(0)
	for i in 0 ..< len(tables) {
		next: ^Table
		for &t in tables {
			if (i == 0 || t.tag > before) && (next == nil || t.tag < next.tag) {
				next = &t
			}
		}
		before = next.tag
		sum := sum_of(into[next.to:][:(next.count + 3) &~ 3])
		all += sum
		u32_put(&w, next.tag)
		u32_put(&w, sum)
		u32_put(&w, u32(next.to))
		u32_put(&w, u32(next.count))
	}
	if head != nil && head.count >= 12 {
		place := Writer{data = into, at = head.to + 8}
		u32_put(&place, 0xB1B0_AFBA - all - sum_of(into[:w.at]))
	}
	if w.full {
		return nil, .Too_Long
	}
	return into[:end], .None
}

// https://learn.microsoft.com/en-us/typography/opentype/spec/otff#calculating-checksums
@(private="file")
sum_of :: proc "contextless" (data: []u8) -> (sum: u32) {
	for at := 0; at < len(data); at += 4 {
		sum += get_u32(data, at)
	}
	return
}

// -- Outlines --

@(private="file")
Outlines :: struct {
	contours, points, flags, glyphs, parts, boxes, instructions: Stream,
	has_box, overlaps: []u8, // a bit for each glyph
}

// https://www.w3.org/TR/WOFF2/#glyf_table_format-0
@(private="file")
glyphs_build :: proc "contextless" (w: ^Writer, glyf, loca: ^Table, stream: []u8) -> Woff_Error {
	r := Stream{data = stream[glyf.at:][:glyf.size]}
	u16_next(&r)
	options, count, is_long := u16_next(&r), int(u16_next(&r)), u16_next(&r) != 0
	size := 4 if is_long else 2
	if loca.size != 0 || loca.size_was != (count + 1) * size {
		return .Damaged
	}
	sizes: [7]int
	for &one in sizes {
		one = int(u32_next(&r))
	}
	o: Outlines
	for s, i in ([7]^Stream{&o.contours, &o.points, &o.flags, &o.glyphs, &o.parts, &o.boxes, &o.instructions}) {
		s.data = bytes_next(&r, sizes[i])
	}
	o.has_box = bytes_next(&o.boxes, (count + 31) / 32 * 4)
	if options & 1 != 0 {
		o.overlaps = bytes_next(&r, (count + 7) / 8)
	}
	if r.bad || o.boxes.bad {
		return .Damaged
	}

	loca.to, loca.count = w.at, (count + 1) * size
	places := Writer{data = w.data, at = w.at}
	w.at += loca.count
	pad(w, 4)
	glyf.to = w.at
	for i in 0 ..= count {
		at := w.at - glyf.to
		if is_long {
			u32_put(&places, u32(at))
		} else {
			if at > 0x1_FFFE {
				return .Damaged
			}
			u16_put(&places, at / 2)
		}
		if w.full || places.full {
			return .Too_Long
		}
		if i < count {
			glyph_build(w, &o, i) or_return
			pad(w, size)
		}
	}
	glyf.count = w.at - glyf.to
	pad(w, 4)
	return .None
}

@(private="file")
bit_of :: proc "contextless" (bits: []u8, i: int) -> bool {
	return get_u8(bits, i / 8) << uint(i % 8) & 0x80 != 0
}

@(private="file")
glyph_build :: proc "contextless" (w: ^Writer, o: ^Outlines, i: int) -> Woff_Error {
	contours := int(i16(u16_next(&o.contours)))
	has_box := bit_of(o.has_box, i)
	if contours < -1 || o.contours.bad || contours == 0 && has_box || contours == -1 && !has_box {
		return .Damaged
	}
	if contours == 0 {
		return .None
	}
	u16_put(w, contours)
	box := Writer{data = w.data, at = w.at}
	if has_box {
		bytes_put(w, bytes_next(&o.boxes, 8))
	} else {
		w.at += 8
	}
	if contours == -1 {
		parts_build(w, o)
	} else {
		contours_build(w, o, contours, bit_of(o.overlaps, i), nil if has_box else &box) or_return
	}
	if o.points.bad || o.flags.bad || o.glyphs.bad || o.parts.bad || o.boxes.bad || o.instructions.bad {
		return .Damaged
	}
	return .None
}

// https://www.w3.org/TR/WOFF2/#CompositeGlyph0
@(private="file")
parts_build :: proc "contextless" (w: ^Writer, o: ^Outlines) {
	// https://learn.microsoft.com/en-us/typography/opentype/spec/glyf#composite-glyph-description
	WORDS, SCALE, MORE, SCALES, MATRIX, INSTRUCTIONS :: 0x01, 0x08, 0x20, 0x40, 0x80, 0x100
	instructs := false
	for more := true; more && !o.parts.bad; {
		flags := u16_next(&o.parts)
		u16_put(w, int(flags))
		size := 2 + (4 if flags & WORDS != 0 else 2)
		size += 2 if flags & SCALE != 0 else 4 if flags & SCALES != 0 else 8 if flags & MATRIX != 0 else 0
		bytes_put(w, bytes_next(&o.parts, size))
		instructs ||= flags & INSTRUCTIONS != 0
		more = flags & MORE != 0
	}
	if instructs {
		instructions_build(w, o)
	}
}

@(private="file")
instructions_build :: proc "contextless" (w: ^Writer, o: ^Outlines) {
	size := u255_next(&o.glyphs)
	u16_put(w, size)
	bytes_put(w, bytes_next(&o.instructions, size))
}

// https://www.w3.org/TR/WOFF2/#SimpleGlyph. `box` is where the bounds go if they are to be found out.
@(private="file")
contours_build :: proc "contextless" (w: ^Writer, o: ^Outlines, contours: int, overlaps: bool, box: ^Writer) -> Woff_Error {
	points := 0
	for _ in 0 ..< contours {
		points += u255_next(&o.points)
		if points == 0 || points > 0xFFFF || o.points.bad {
			return .Damaged
		}
		u16_put(w, points - 1)
	}
	// Flags, then all x and then all y: so the stream of the points is read three times.
	flags := bytes_next(&o.flags, points)
	size := 0
	for flag in flags {
		size += point_bytes(flag & 127)
	}
	places := bytes_next(&o.glyphs, size)
	instructions_build(w, o)
	if o.flags.bad || o.glyphs.bad || o.instructions.bad {
		return .Damaged
	}

	// https://learn.microsoft.com/en-us/typography/opentype/spec/glyf#simpleGlyphFlags
	ON, SHORT_X, SHORT_Y, REPEAT, SAME_X, SAME_Y, OVERLAPS :: 1, 2, 4, 8, 16, 32, 64
	r := Stream{data = places}
	last, repeats := -1, 0
	at, low, high: [2]int
	for flag, i in flags {
		by := point_next(&r, flag)
		at += by
		if i == 0 {
			low, high = at, at
		}
		low, high = {min(low.x, at.x), min(low.y, at.y)}, {max(high.x, at.x), max(high.y, at.y)}
		out := ON if flag & 128 == 0 else 0
		out |= SAME_X if by.x == 0 else SHORT_X if by.x > -256 && by.x < 0 else SHORT_X | SAME_X if by.x > 0 && by.x < 256 else 0
		out |= SAME_Y if by.y == 0 else SHORT_Y if by.y > -256 && by.y < 0 else SHORT_Y | SAME_Y if by.y > 0 && by.y < 256 else 0
		if i == 0 && overlaps {
			out |= OVERLAPS
		}
		if out == last && repeats < 255 {
			repeats += 1
			continue
		}
		flag_put(w, last, repeats, REPEAT)
		last, repeats = out, 0
	}
	flag_put(w, last, repeats, REPEAT)
	for axis in 0 ..< 2 {
		r = {data = places}
		for flag in flags {
			by := point_next(&r, flag)[axis]
			if abs(by) > 255 {
				u16_put(w, by)
			} else if by != 0 {
				u8_put(w, abs(by))
			}
		}
	}
	if box != nil {
		for v in ([4]int{low.x, low.y, high.x, high.y}) {
			u16_put(box, v)
		}
	}
	return .None
}

@(private="file")
flag_put :: proc "contextless" (w: ^Writer, flag, repeats, repeat: int) {
	switch {
	case flag < 0:
	case repeats == 0:
		u8_put(w, flag)
	case repeats == 1:
		u8_put(w, flag)
		u8_put(w, flag)
	case:
		u8_put(w, flag | repeat)
		u8_put(w, repeats)
	}
}

// How many bytes a point has beside its flag. https://www.w3.org/TR/WOFF2/#triplet_decoding-0
@(private="file")
point_bytes :: proc "contextless" (kind: u8) -> int {
	return 1 if kind < 84 else 2 if kind < 120 else 3 if kind < 124 else 4
}

// How far a point is from the one before, by the table in that section
@(private="file")
point_next :: proc "contextless" (r: ^Stream, flag: u8) -> (by: [2]int) {
	kind := int(flag & 127)
	switch {
	case kind < 10:
		by.y = kind >> 1 << 8 + int(u8_next(r))
	case kind < 20:
		by.x = (kind - 10) >> 1 << 8 + int(u8_next(r))
	case kind < 84:
		b, near := int(u8_next(r)), (kind - 20) >> 2
		by = {near >> 2 << 4 + 1 + b >> 4, near & 3 << 4 + 1 + b & 15}
	case kind < 120:
		near := (kind - 84) >> 2
		by.x = near / 3 << 8 + 1 + int(u8_next(r))
		by.y = near % 3 << 8 + 1 + int(u8_next(r))
	case kind < 124:
		b := int(u8_next(r)) << 16 | int(u16_next(r))
		by = {b >> 12, b & 4095}
	case:
		by.x = int(u16_next(r))
		by.y = int(u16_next(r))
	}
	// The lowest bits say which are positive: only one of them if only one coordinate changes.
	if kind < 10 {
		by.y = by.y if kind & 1 == 1 else -by.y
	} else {
		by.x = by.x if kind & 1 == 1 else -by.x
		by.y = by.y if kind & 2 == 2 else -by.y
	}
	return
}

// The bearings on the left that were left out are those of the outlines. https://www.w3.org/TR/WOFF2/#hmtx_table_format-0
@(private="file")
widths_build :: proc "contextless" (w: ^Writer, tables: []Table, hmtx: ^Table, stream: []u8) -> Woff_Error {
	glyf, loca, hhea, head := table_named(tables, GLYF), table_named(tables, LOCA), table_named(tables, HHEA), table_named(tables, HEAD)
	if glyf == nil || hhea == nil || head == nil {
		return .Damaged
	}
	is_long := get_u16(w.data[head.to:][:head.count], 50) != 0
	places, outlines := w.data[loca.to:][:loca.count], w.data[glyf.to:][:glyf.count]
	count := loca.count / (4 if is_long else 2) - 1
	wide := int(get_u16(w.data[hhea.to:][:hhea.count], 34)) // those with a width of their own
	r := Stream{data = stream[hmtx.at:][:hmtx.size]}
	flags := u8_next(&r)
	if flags & 3 == 0 || flags &~ 3 != 0 || wide == 0 || wide > count {
		return .Damaged
	}
	widths := Stream{data = bytes_next(&r, 2 * wide)}
	hmtx.to = w.at
	for i in 0 ..< count {
		if i < wide {
			u16_put(w, int(u16_next(&widths)))
		}
		if flags & (1 if i < wide else 2) == 0 {
			u16_put(w, int(u16_next(&r)))
			continue
		}
		from := int(get_u32(places, 4 * i)) if is_long else 2 * int(get_u16(places, 2 * i))
		to := int(get_u32(places, 4 * i + 4)) if is_long else 2 * int(get_u16(places, 2 * i + 2))
		u16_put(w, int(get_u16(outlines, from + 2)) if to > from else 0)
	}
	hmtx.count = w.at - hmtx.to
	return .Damaged if r.bad else .Too_Long if w.full else .None
}

// -- Numbers --

@(private="file")
u8_next :: proc "contextless" (r: ^Stream) -> u8 {
	if r.at >= len(r.data) {
		r.bad = true
		return 0
	}
	r.at += 1
	return r.data[r.at - 1]
}

@(private="file")
u16_next :: proc "contextless" (r: ^Stream) -> u32 {
	high := u32(u8_next(r))
	return high << 8 | u32(u8_next(r))
}

@(private="file")
u32_next :: proc "contextless" (r: ^Stream) -> u32 {
	high := u16_next(r)
	return high << 16 | u16_next(r)
}

@(private="file")
bytes_next :: proc "contextless" (r: ^Stream, count: int) -> []u8 {
	if count > len(r.data) - r.at {
		r.bad = true
		return nil
	}
	r.at += count
	return r.data[r.at - count:][:count]
}

// https://www.w3.org/TR/WOFF2/#255UInt16-0
@(private="file")
u255_next :: proc "contextless" (r: ^Stream) -> int {
	switch code := u8_next(r); code {
	case 253: return int(u16_next(r))
	case 254: return 506 + int(u8_next(r))
	case 255: return 253 + int(u8_next(r))
	case:     return int(code)
	}
}

// https://www.w3.org/TR/WOFF2/#UIntBase128-0
@(private="file")
base_128 :: proc "contextless" (r: ^Stream) -> (value: int, ok: bool) {
	for i in 0 ..< 5 {
		b := u8_next(r)
		if i == 0 && b == 0x80 || value >> 25 != 0 {
			return
		}
		value = value << 7 | int(b & 127)
		if b & 128 == 0 {
			return value, !r.bad
		}
	}
	return
}

@(private="file")
bytes_put :: proc "contextless" (w: ^Writer, bytes: []u8) {
	if w.full || len(bytes) > len(w.data) - w.at {
		w.full = true
		return
	}
	w.at += copy(w.data[w.at:], bytes)
}

@(private="file")
u8_put :: proc "contextless" (w: ^Writer, value: int) {
	if w.at >= len(w.data) {
		w.full = true
		return
	}
	w.data[w.at] = u8(value)
	w.at += 1
}

@(private="file")
u16_put :: proc "contextless" (w: ^Writer, value: int) {
	bytes_put(w, {u8(value >> 8), u8(value)})
}

@(private="file")
u32_put :: proc "contextless" (w: ^Writer, value: u32) {
	bytes_put(w, {u8(value >> 24), u8(value >> 16), u8(value >> 8), u8(value)})
}

@(private="file")
pad :: proc "contextless" (w: ^Writer, to: int) {
	for !w.full && w.at % to != 0 {
		u8_put(w, 0)
	}
}
