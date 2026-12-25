#+vet !unused-procedures
package font

/*
A font with only some of the glyphs of another, for documents that carry their fonts with them. Its glyphs have new numbers:
that of a glyph is its place in the list. A glyph may be there twice, so that each letter of a document can have a number of
its own, even where two of them look alike. It has no character map. TrueType outlines only.
*/

Subset :: struct {
	font:   ^Font,
	file:   []u8,
	glyphs: []u16, // of the font. The first is the missing glyph
	count:  int,
	places: ^[1 << 16]u16, // for each glyph of the font, where it is in there, or 0
	write:  proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool, // nil while the tables are only measured
	user_ptr: rawptr,
	is_failed: bool,
	size:   u32, // of the table so far
	sum:    u32, // the same
	tables: [Subset_Table]struct {
		size, sum: u32,
	},
	bytes:  u32, // of the whole file
	all:    u32, // its checksum, with nothing in the field for that
}

// By their names, as the directory has them. The first two and the last have what the instructions of glyphs need.
Subset_Table :: enum u8 {
	Cvt,
	Fpgm,
	Glyf,
	Head,
	Hhea,
	Hmtx,
	Loca,
	Maxp,
	Prep,
}

@(rodata, private)
subset_tags := [Subset_Table]string {
	.Cvt  = "cvt ",
	.Fpgm = "fpgm",
	.Glyf = "glyf",
	.Head = "head",
	.Hhea = "hhea",
	.Hmtx = "hmtx",
	.Loca = "loca",
	.Maxp = "maxp",
	.Prep = "prep",
}

// Whether whoever made the font lets it be part of a document, and only some of its glyphs.
// https://learn.microsoft.com/en-us/typography/opentype/spec/os2#fstype
subset_allowed :: proc "contextless" (file: []u8) -> bool {
	type := get_u16(table_find(file, "OS/2"), 8)
	return type & 0xF != 2 && type & 0x300 == 0 // restricted, not in parts, and only as bitmaps
}

/*
The first `count` of `glyphs` are what is wanted, from 1 on. What those are put together from comes after them, so there
should be room for more. False if there is not enough. All of it has to stay as it is until the font is written.
*/
subset_begin :: proc "contextless" (s: ^Subset, f: ^Font, file: []u8, glyphs: []u16, count: int, places: ^[1 << 16]u16) -> bool {
	s^ = {font = f, file = file, glyphs = glyphs, count = count, places = places}
	places^ = {}
	s.glyphs[0] = 0
	for glyph, i in s.glyphs[1:count] {
		places[glyph] = u16(i + 1)
	}
	for i := 0; i < s.count; i += 1 { // it gets longer meanwhile
		data := subset_data(s, i)
		at := 10
		for part in subset_part(data, &at) {
			glyph := get_u16(data, part)
			if glyph == 0 || places[glyph] != 0 {
				continue
			}
			if s.count == min(len(s.glyphs), 1 << 16 - 1) {
				return false
			}
			s.glyphs[s.count] = u16(glyph)
			places[glyph] = u16(s.count)
			s.count += 1
		}
	}
	s.bytes = 12 + 16 * len(Subset_Table)
	for table in Subset_Table {
		s.size, s.sum = 0, 0
		subset_table(s, table)
		s.tables[table] = {s.size, s.sum}
		s.bytes += (s.size + 3) &~ 3
		s.all += s.sum
	}
	s.size, s.sum = 0, 0
	subset_directory(s)
	s.all += s.sum
	return true
}

// Writes the font. False if `write` ever returned that.
subset_write :: proc "contextless" (s: ^Subset, write: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool, user_ptr: rawptr) -> bool {
	s.write, s.user_ptr, s.is_failed = write, user_ptr, false
	subset_directory(s)
	for table in Subset_Table {
		s.size = 0
		subset_table(s, table)
		nothing: [4]u8
		subset_put(s, nothing[:-s.size & 3])
	}
	return !s.is_failed
}

// None for a glyph that is empty or damaged
@(private)
subset_data :: proc "contextless" (s: ^Subset, i: int) -> []u8 {
	data, _ := glyph_data(s.font, u32(s.glyphs[i]))
	return data if len(data) >= 10 else nil
}

// Where the number of the next part is in a composite glyph. Begin at 10.
// https://learn.microsoft.com/en-us/typography/opentype/spec/glyf#composite-glyph-description
@(private)
subset_part :: proc "contextless" (data: []u8, at: ^int) -> (number_at: int, ok: bool) {
	if len(data) < 10 || get_i16(data, 0) >= 0 || at^ < 0 || at^ + 4 > len(data) {
		return
	}
	flags := get_u16(data, at^)
	number_at = at^ + 2
	at^ += 4 + (4 if flags & ARGS_ARE_WORDS != 0 else 2)
	at^ += 2 if flags & HAS_SCALE != 0 else 4 if flags & HAS_XY_SCALE != 0 else 8 if flags & HAS_MATRIX != 0 else 0
	if flags & MORE_PARTS == 0 {
		at^ = -1
	}
	return number_at, true
}

@(private)
subset_put :: proc "contextless" (s: ^Subset, bytes: []u8) {
	// https://learn.microsoft.com/en-us/typography/opentype/spec/otff#calculating-checksums
	if s.write == nil {
		for b in bytes {
			s.sum += u32(b) << (24 - 8 * (s.size & 3))
			s.size += 1
		}
		return
	}
	s.size += u32(len(bytes))
	s.is_failed ||= len(bytes) > 0 && !s.write(s.user_ptr, bytes)
}

@(private)
subset_u16 :: proc "contextless" (s: ^Subset, value: u32) {
	subset_put(s, {u8(value >> 8), u8(value)})
}

@(private)
subset_u32 :: proc "contextless" (s: ^Subset, value: u32) {
	subset_put(s, {u8(value >> 24), u8(value >> 16), u8(value >> 8), u8(value)})
}

// https://learn.microsoft.com/en-us/typography/opentype/spec/otff#table-directory
@(private)
subset_directory :: proc "contextless" (s: ^Subset) {
	COUNT :: len(Subset_Table)
	#assert(COUNT >= 8 && COUNT < 16)
	subset_u32(s, 0x0001_0000)
	subset_u16(s, COUNT)
	subset_u16(s, 8 * 16)
	subset_u16(s, 3)
	subset_u16(s, (COUNT - 8) * 16)
	at := u32(12 + 16 * COUNT)
	for table in Subset_Table {
		subset_put(s, transmute([]u8)subset_tags[table])
		subset_u32(s, s.tables[table].sum)
		subset_u32(s, at)
		subset_u32(s, s.tables[table].size)
		at += (s.tables[table].size + 3) &~ 3
	}
}

@(private)
subset_table :: proc "contextless" (s: ^Subset, table: Subset_Table) {
	data := table_find(s.file, subset_tags[table])
	#partial switch table {
	case .Cvt, .Fpgm, .Prep:
		subset_put(s, data)
	case .Head: // with the checksum of all, and long offsets in loca
		subset_put(s, data[:8])
		subset_u32(s, 0xB1B0_AFBA - s.all if s.write != nil else 0)
		subset_put(s, data[12:50])
		subset_u16(s, 1)
		subset_u16(s, 0)
	case .Hhea: // its last number is that of widths
		subset_put(s, data[:min(34, len(data))])
		subset_u16(s, u32(s.count))
	case .Maxp:
		subset_put(s, data[:min(4, len(data))])
		subset_u16(s, u32(s.count))
		subset_put(s, data[min(6, len(data)):])
	case .Hmtx:
		long := int(s.font.long_metrics)
		for glyph in s.glyphs[:s.count] {
			g := int(glyph)
			subset_u16(s, u32(advance_units(s.font, glyph)))
			subset_u16(s, get_u16(data, 4 * g + 2 if g < long else 4 * long + 2 * (g - long)))
		}
	case .Loca:
		at := u32(0)
		for i in 0 ..< s.count {
			subset_u32(s, at)
			at += (u32(len(subset_data(s, i))) + 3) &~ 3
		}
		subset_u32(s, at)
	case .Glyf:
		for i in 0 ..< s.count {
			glyph := subset_data(s, i)
			done, at := 0, 10
			for part in subset_part(glyph, &at) {
				subset_put(s, glyph[done:part])
				subset_u16(s, u32(s.places[get_u16(glyph, part)]))
				done = part + 2
			}
			subset_put(s, glyph[done:])
			nothing: [4]u8
			subset_put(s, nothing[:-len(glyph) & 3])
		}
	}
}