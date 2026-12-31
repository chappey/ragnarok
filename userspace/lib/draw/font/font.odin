/*
TrueType outlines from an OpenType file, drawn as coverage. Services 15. The caller owns the file and
all memory; the file is hostile, and every read of it is checked. Fixed point throughout.
*/
// [doc:services/15#15]
package font

import "lib:math"

SIZE_MOST :: 256 // pixels for one em

Font :: struct {
	cmap:         []u8, // the chosen subtable and whatever follows it in the cmap table
	loca, glyf:   []u8,
	hmtx:         []u8,
	cmap_format:  u32, // 4 or 12
	glyphs:       u32,
	long_metrics: u32, // entries of hmtx that have an advance of their own
	units_per_em: i32,
	ascent:       i32, // these three in font units
	descent:      i32,
	line_gap:     i32,
	x_height:     i32, // of a small letter in font units, or 0 if the font does not say it
	cap_height:   i32, // the same of a capital one
	long_loca:    bool,
}

// In 1/64 pixel. The descent is a distance below the baseline, so usually positive, and the next
// baseline is ascent + descent + line_gap further down.
Metrics :: struct {
	ascent, descent, line_gap: i32,
}

// Big-endian integers; 0 past the end.
get_u8 :: proc "contextless" (data: []u8, at: int) -> u32 {
	return u32(data[at]) if uint(at) < uint(len(data)) else 0
}

get_u16 :: proc "contextless" (data: []u8, at: int) -> u32 {
	return get_u8(data, at) << 8 | get_u8(data, at + 1)
}

get_i16 :: proc "contextless" (data: []u8, at: int) -> i32 {
	return i32(i16(get_u16(data, at)))
}

get_u32 :: proc "contextless" (data: []u8, at: int) -> u32 {
	return get_u16(data, at) << 16 | get_u16(data, at + 2)
}

// The table named `tag`, or nothing if it is missing. One that the end of the file cuts off is as long as it can be:
// embedded fonts are sometimes short of their last glyphs.
// https://learn.microsoft.com/en-us/typography/opentype/spec/otff#table-directory
table_find :: proc "contextless" (file: []u8, tag: string) -> []u8 {
	want := u32(tag[0]) << 24 | u32(tag[1]) << 16 | u32(tag[2]) << 8 | u32(tag[3])
	for i in 0 ..< int(get_u16(file, 4)) {
		record := 12 + 16 * i
		if record + 16 > len(file) {
			break
		}
		if get_u32(file, record) == want {
			at, size := int(get_u32(file, record + 8)), int(get_u32(file, record + 12))
			return file[at:][:min(size, len(file) - at)] if at <= len(file) else nil
		}
	}
	return nil
}

// https://learn.microsoft.com/en-us/typography/opentype/spec/otff#organization-of-an-opentype-font
// "true" is what older fonts for one system have.
is_open_type :: proc "contextless" (file: []u8) -> bool {
	magic := get_u32(file, 0)
	return magic == 0x0001_0000 || magic == 0x4F54_544F /* OTTO */ || magic == 0x7472_7565 /* true */
}

// False for anything but one font with TrueType outlines, widths, and a character map we read.
open :: proc "contextless" (file: []u8) -> (f: Font, ok: bool) {
	f = tables_open(file) or_return
	return f, f.long_metrics > 0 && cmap_choose(&f, table_find(file, "cmap"))
}

// The rest works without widths and a character map, which documents leave out.
tables_open :: proc "contextless" (file: []u8) -> (f: Font, ok: bool) {
	if !is_open_type(file) {
		return
	}
	// https://learn.microsoft.com/en-us/typography/opentype/spec/head#head--font-header-table
	head := table_find(file, "head")
	// https://learn.microsoft.com/en-us/typography/opentype/spec/maxp#maxp--maximum-profile
	maxp := table_find(file, "maxp")
	// https://learn.microsoft.com/en-us/typography/opentype/spec/hhea#hhea--horizontal-header-table
	hhea := table_find(file, "hhea")
	f.hmtx, f.loca, f.glyf = table_find(file, "hmtx"), table_find(file, "loca"), table_find(file, "glyf")
	f.units_per_em = i32(get_u16(head, 18))
	f.long_loca = get_u16(head, 50) != 0
	f.glyphs = get_u16(maxp, 4)
	f.long_metrics = get_u16(hhea, 34)
	if len(head) < 54 || get_u32(head, 12) != 0x5F0F_3CF5 || f.units_per_em < 16 ||
	   f.units_per_em > 16384 || f.glyphs == 0 || f.loca == nil || f.glyf == nil {
		return
	}
	if len(hhea) < 36 || len(f.hmtx) < 4 * int(f.long_metrics) {
		f.long_metrics = 0
	}
	f.ascent, f.descent, f.line_gap = get_i16(hhea, 4), -get_i16(hhea, 6), get_i16(hhea, 8)
	// A font may say that its OS/2 numbers are the ones for spacing lines.
	// https://learn.microsoft.com/en-us/typography/opentype/spec/os2#fsselection
	os2 := table_find(file, "OS/2")
	if len(os2) >= 78 && get_u16(os2, 62) & 0x80 != 0 {
		f.ascent, f.descent, f.line_gap = get_i16(os2, 68), -get_i16(os2, 70), get_i16(os2, 72)
	}
	if len(os2) >= 88 && get_u16(os2, 0) >= 2 { // https://learn.microsoft.com/en-us/typography/opentype/spec/os2#sxheight
		f.x_height, f.cap_height = max(get_i16(os2, 86), 0), max(get_i16(os2, 88), 0) // or nothing behind the end
	}
	return f, true
}

// Takes a full Unicode map over one of the first 65536 characters, and that over a symbol font's.
// https://learn.microsoft.com/en-us/typography/opentype/spec/cmap#encoding-records-and-encodings
cmap_choose :: proc "contextless" (f: ^Font, cmap: []u8) -> bool {
	best := 0
	for i in 0 ..< int(get_u16(cmap, 2)) {
		record := 4 + 8 * i
		if record + 8 > len(cmap) {
			break
		}
		platform, encoding := get_u16(cmap, record), get_u16(cmap, record + 2)
		at := int(get_u32(cmap, record + 4))
		if (platform != 0 && platform != 3) || at >= len(cmap) {
			continue
		}
		format := get_u16(cmap, at)
		symbol := platform == 3 && encoding == 0
		rank := 3 if format == 12 else 0 if format != 4 else 1 if symbol else 2
		if rank > best {
			best, f.cmap, f.cmap_format = rank, cmap[at:], format
		}
	}
	return best > 0
}

// 0, the missing glyph, if there is none.
glyph_find :: proc "contextless" (f: ^Font, character: rune) -> u16 {
	c := u32(character)
	glyph := cmap_12(f.cmap, c) if f.cmap_format == 12 else cmap_4(f.cmap, c)
	return u16(glyph) if glyph < f.glyphs else 0
}

// https://learn.microsoft.com/en-us/typography/opentype/spec/cmap#format-4-segment-mapping-to-delta-values
cmap_4 :: proc "contextless" (table: []u8, c: u32) -> u32 {
	count := int(get_u16(table, 6) / 2)
	if c > 0xFFFF {
		return 0
	}
	low, high := 0, count // find the first segment that ends at c or after it
	for low < high {
		middle := (low + high) / 2
		if get_u16(table, 14 + 2 * middle) < c {
			low = middle + 1
		} else {
			high = middle
		}
	}
	starts := 16 + 2 * count
	start := get_u16(table, starts + 2 * low)
	if low == count || c < start {
		return 0
	}
	delta := get_u16(table, starts + 2 * count + 2 * low)
	range_at := starts + 4 * count + 2 * low
	range := get_u16(table, range_at)
	if range == 0 {
		return (c + delta) & 0xFFFF
	}
	glyph := get_u16(table, range_at + int(range) + 2 * int(c - start)) // counts from its own place
	return (glyph + delta) & 0xFFFF if glyph != 0 else 0
}

// https://learn.microsoft.com/en-us/typography/opentype/spec/cmap#format-12-segmented-coverage
cmap_12 :: proc "contextless" (table: []u8, c: u32) -> u32 {
	low, high := 0, min(int(get_u32(table, 12)), max(len(table) - 16, 0) / 12)
	for low < high {
		middle := (low + high) / 2
		group := 16 + 12 * middle
		if c < get_u32(table, group) {
			high = middle
		} else if c > get_u32(table, group + 4) {
			low = middle + 1
		} else {
			return get_u32(table, group + 8) + (c - get_u32(table, group)) // the caller checks it
		}
	}
	return 0
}

// Font units to 1/64 pixel, to the nearest.
units_scale :: proc "contextless" (f: ^Font, units, size: i32) -> i32 {
	if size < 1 || size > SIZE_MOST {
		return 0
	}
	upem := i64(f.units_per_em)
	return i32(math.floor_div(i64(units) * i64(size) * 64 + upem / 2, upem))
}

// All zero for a size that is not 1 to SIZE_MOST.
metrics :: proc "contextless" (f: ^Font, size: i32) -> Metrics {
	return {units_scale(f, f.ascent, size), units_scale(f, f.descent, size), units_scale(f, f.line_gap, size)}
}

// How far the pen moves, in 1/64 pixel. Glyphs past the last entry share its advance.
// https://learn.microsoft.com/en-us/typography/opentype/spec/hmtx#hmtx--horizontal-metrics-table
advance :: proc "contextless" (f: ^Font, glyph: u16, size: i32) -> i32 {
	return units_scale(f, advance_units(f, glyph), size)
}

// The same in font units
advance_units :: proc "contextless" (f: ^Font, glyph: u16) -> i32 {
	if u32(glyph) >= f.glyphs || f.long_metrics == 0 {
		return 0
	}
	return i32(get_u16(f.hmtx, 4 * int(min(u32(glyph), f.long_metrics - 1))))
}
