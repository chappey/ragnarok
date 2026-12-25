package tests

import "core:fmt"
import "core:math"
import "core:slice"
import "core:testing"
import "lib:brotli"
import "lib:draw"
import "lib:font"

@(private = "file")
MONO := #load("../userspace/lib/font/JetBrainsMono-Regular.ttf")
@(private = "file")
SANS := #load("../userspace/lib/font/LiberationSans-Regular.ttf")

@(private = "file")
Table :: struct {
	tag:  string,
	data: []u8,
}

@(private = "file")
Bytes :: [dynamic]u8

@(private = "file")
put :: proc(b: ^Bytes, count: int, value: int) {
	for i := count - 1; i >= 0; i -= 1 {
		append(b, u8(value >> uint(8 * i)))
	}
}

@(private = "file")
bytes_new :: proc() -> Bytes {
	return make(Bytes, context.temp_allocator)
}

@(private = "file")
u16_at :: proc(data: []u8, at: int) -> int {
	return int(data[at]) << 8 | int(data[at + 1])
}

@(private = "file")
i16_at :: proc(data: []u8, at: int) -> int {
	return int(i16(u16_at(data, at)))
}

@(private = "file")
u32_at :: proc(data: []u8, at: int) -> int {
	return u16_at(data, at) << 16 | u16_at(data, at + 2)
}

// https://learn.microsoft.com/en-us/typography/opentype/spec/otff#table-directory
@(private = "file")
tables_of :: proc(file: []u8) -> []Table {
	tables := make([]Table, u16_at(file, 4), context.temp_allocator)
	for &t, i in tables {
		record := file[12 + 16 * i:]
		t = {string(record[:4]), file[u32_at(record, 8):][:u32_at(record, 12)]}
	}
	return tables
}

@(private = "file")
table_of :: proc(tables: []Table, tag: string) -> ^Table {
	for &t in tables {
		if t.tag == tag {
			return &t
		}
	}
	panic("the font has no such table")
}

@(private = "file")
file_of :: proc(tables: []Table) -> []u8 {
	b, body := bytes_new(), bytes_new()
	put(&b, 4, 0x10000)
	put(&b, 2, len(tables))
	put(&b, 6, 0)
	for t in tables {
		append(&b, t.tag)
		put(&b, 4, 0)
		put(&b, 4, 12 + 16 * len(tables) + len(body))
		put(&b, 4, len(t.data))
		append(&body, ..t.data)
		for len(body) % 4 != 0 {
			append(&body, 0)
		}
	}
	append(&b, ..body[:])
	return b[:]
}

// The first glyphs of a font, and all else that it has for them
@(private = "file")
font_cut :: proc(file: []u8, glyphs: int) -> []Table {
	all := tables_of(file)
	tables := make([dynamic]Table, context.temp_allocator)
	for tag in ([]string{"cmap", "glyf", "head", "hhea", "hmtx", "loca", "maxp"}) {
		append(&tables, Table{tag, slice.clone(table_of(all, tag).data, context.temp_allocator)})
	}
	loca, hhea, maxp := table_of(tables[:], "loca"), table_of(tables[:], "hhea"), table_of(tables[:], "maxp")
	is_long := u16_at(table_of(tables[:], "head").data, 50) != 0
	loca.data = loca.data[:(glyphs + 1) * (4 if is_long else 2)]
	end := u32_at(loca.data, 4 * glyphs) if is_long else 2 * u16_at(loca.data, 2 * glyphs)
	table_of(tables[:], "glyf").data = table_of(tables[:], "glyf").data[:end]
	wide := min(u16_at(hhea.data, 34), glyphs * 3 / 4)
	hhea.data[34], hhea.data[35] = u8(wide >> 8), u8(wide)
	maxp.data[4], maxp.data[5] = u8(glyphs >> 8), u8(glyphs)
	hmtx := table_of(tables[:], "hmtx")
	for i in wide ..< glyphs { // these have only a bearing, as in the table of all of them each has a width too
		copy(hmtx.data[2 * wide + 2 * i:], hmtx.data[4 * i + 2:][:2])
	}
	hmtx.data = hmtx.data[:2 * wide + 2 * glyphs]
	return tables[:]
}

// -- What a font says about itself --

@(test)
font_letters_and_widths :: proc(t: ^testing.T) {
	for file in ([3][]u8{MONO, SANS, file_of(font_cut(SANS, 200))}) {
		tables := tables_of(file)
		cmap, hmtx, hhea := table_of(tables, "cmap").data, table_of(tables, "hmtx").data, table_of(tables, "hhea").data
		f, ok := font.open(file)
		testing.expect(t, ok)
		wide := u16_at(hhea, 34)
		for glyph in 0 ..< int(f.glyphs) {
			width := u16_at(hmtx, 4 * min(glyph, wide - 1))
			testing.expect_value(t, int(font.advance_units(&f, u16(glyph))), width)
		}

		// Each segment of a map in the format 4, one after the other. The library halves its way to the right one.
		// https://learn.microsoft.com/en-us/typography/opentype/spec/cmap#format-4-segment-mapping-to-delta-values
		found := 0
		for i in 0 ..< u16_at(cmap, 2) {
			at := u32_at(cmap, 8 + 8 * i)
			if u16_at(cmap, at) != 4 || u16_at(cmap, 4 + 8 * i) != 3 {
				continue
			}
			c := font.cmap_open(file, 3, u32(u16_at(cmap, 6 + 8 * i))) or_continue
			double := u16_at(cmap, at + 6)
			last := -1
			for s := 0; s < double; s += 2 {
				end, start := u16_at(cmap, at + 14 + s), u16_at(cmap, at + 16 + double + s)
				delta, range_at := u16_at(cmap, at + 16 + 2 * double + s), at + 16 + 3 * double + s
				if last + 1 < start {
					testing.expect_value(t, font.cmap_glyph(&c, u32(start - 1)), 0)
				}
				for code in start ..= end {
					wanted := code + delta
					if range := u16_at(cmap, range_at); range != 0 && code != 0xFFFF {
						wanted = u16_at(cmap, range_at + range + 2 * (code - start))
						wanted += delta if wanted != 0 else 0
					}
					if code != 0xFFFF {
						testing.expect_value(t, font.cmap_glyph(&c, u32(code)), u32(wanted & 0xFFFF))
						glyph := wanted & 0xFFFF
						testing.expect_value(t, int(font.glyph_find(&f, rune(code))), glyph if glyph < int(f.glyphs) else 0)
						found += 1
					}
				}
				last = end
			}
		}
		testing.expect(t, found > 1000)
		testing.expect_value(t, font.glyph_find(&f, 0x10_FFFF), 0)
	}

	// Two segments: 10 to 12 by a sum, and 20 to 22 by a list, of which one is missing, and a sum behind it
	b := bytes_new()
	for word in ([]int{4, 0, 0, 6, 0, 0, 0, 12, 22, 0xFFFF, 0, 10, 20, 0xFFFF, 5, 100, 1, 0, 4, 0, 7, 0, 9}) {
		put(&b, 2, word)
	}
	c := font.Cmap{b[:], 4}
	for wanted, code in ([24]u32{10 = 15, 11 = 16, 12 = 17, 20 = 107, 22 = 109}) {
		testing.expect_value(t, font.cmap_glyph(&c, u32(code)), wanted)
	}
}

@(private = "file")
Outline :: struct {
	ops:    [4096]draw.Path_Op,
	points: [8192][2]f64,
}

@(private = "file")
outline_of :: proc(o: ^Outline, face: ^font.Face, glyph: int) -> (path: draw.Path, width: f64, error: font.Outline_Error) {
	path = draw.path_open(o.ops[:], o.points[:])
	width, error = font.face_path(face, u32(glyph), &path)
	return
}

@(private = "file")
Crossing :: struct {
	x:  f64,
	by: int,
}

// How much of each pixel a path covers, along the same 16 lines through each row that the library takes, but in floating
// point and with each curve in 32 pieces.
@(private = "file")
cover_of :: proc(p: ^draw.Path, scale: f64, left, top, width, height: int) -> []f64 {
	lines := make([][dynamic]Crossing, height * 16, context.temp_allocator)
	for &line in lines {
		line.allocator = context.temp_allocator
	}
	edge :: proc(lines: [][dynamic]Crossing, a, b: [2]f64) {
		low, high := min(a.y, b.y), max(a.y, b.y)
		for i in max(int(math.ceil(low * 16 - 0.5)), 0) ..< min(int(math.ceil(high * 16 - 0.5)), len(lines)) {
			y := (f64(i) + 0.5) / 16
			append(&lines[i], Crossing{a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y), 1 if b.y > a.y else -1})
		}
	}
	place := proc(v: [2]f64, scale: f64, left, top: int) -> [2]f64 {
		return {v.x * scale - f64(left), -v.y * scale - f64(top)}
	}
	at, start: [2]f64
	next := 0
	for op in p.ops[:p.op_count] {
		switch op {
		case .Move:
			at = place(p.points[next], scale, left, top)
			start = at
			next += 1
		case .Line:
			to := place(p.points[next], scale, left, top)
			edge(lines, at, to)
			at = to
			next += 1
		case .Quad:
			c, to := place(p.points[next], scale, left, top), place(p.points[next + 1], scale, left, top)
			from := at
			for i in 1 ..= 32 {
				v := f64(i) / 32
				point := from * (1 - v) * (1 - v) + c * 2 * v * (1 - v) + to * v * v
				edge(lines, at, point)
				at = point
			}
			next += 2
		case .Cubic:
			panic("TrueType has none")
		case .Close:
			edge(lines, at, start)
			at = start
		}
	}
	cover := make([]f64, width * height, context.temp_allocator)
	for &line, i in lines {
		slice.sort_by(line[:], proc(a, b: Crossing) -> bool {return a.x < b.x})
		winding := 0
		for c, k in line {
			if winding != 0 {
				from := line[k - 1].x
				for x in max(int(from), 0) ..= min(int(c.x), width - 1) {
					cover[i / 16 * width + x] += max(min(c.x, f64(x + 1)) - max(from, f64(x)), 0) / 16
				}
			}
			winding += c.by
		}
	}
	return cover
}

// The two ways from the file to a picture: `glyph_draw`, in whole numbers, and the path, filled the slow way above. The
// box and the bearing that the file has for a glyph have to fit too.
@(test)
font_draws_its_outlines :: proc(t: ^testing.T) {
	s, o := new(font.Scratch), new(Outline)
	into := make([]u8, 1 << 20)
	defer {
		free(s)
		free(o)
		delete(into)
	}
	for file in ([2][]u8{MONO, SANS}) {
		f, _ := font.open(file)
		face, _ := font.face_open(file)
		drawn := 0
		for glyph := 1; glyph < int(f.glyphs); glyph += 41 {
			size := 12 + i32(glyph % 30)
			path, width, error := outline_of(o, &face, glyph)
			testing.expect_value(t, error, font.Outline_Error.None)
			testing.expect_value(t, int(width), int(font.advance_units(&f, u16(glyph))))
			data, _ := font.glyph_data(&f, u32(glyph))
			p, ok := font.glyph_draw(&f, u16(glyph), size, nil, s, into)
			testing.expect(t, ok)
			testing.expect_value(t, len(p.pixels) == 0, len(data) == 0)
			if len(data) == 0 {
				continue
			}
			for v in path.points[:path.point_count] {
				inside := int(v.x) >= i16_at(data, 2) && int(v.y) >= i16_at(data, 4) && int(v.x) <= i16_at(data, 6) && int(v.y) <= i16_at(data, 8)
				testing.expectf(t, inside, "glyph %d has a point outside of its box", glyph)
			}
			cover := cover_of(&path, f64(size) / f64(f.units_per_em), p.left, p.top, p.width, p.height)
			worst, sum, wanted := 0.0, 0.0, 0.0
			for part, i in cover {
				worst = max(worst, abs(part - f64(p.pixels[i]) / 255))
				sum, wanted = sum + f64(p.pixels[i]) / 255, wanted + part
			}
			testing.expectf(t, worst < 0.1 && abs(sum - wanted) < 0.01 * wanted + 0.5, "glyph %d at %d: off by %v, %v and not %v in all", glyph, size, worst, sum, wanted)
			drawn += 1
			free_all(context.temp_allocator)
		}
		testing.expect(t, drawn > 30)
	}
}

// A page brings its own fonts, and draws thousands of letters before it does anything else. So none may take long, also
// one that is nearly as high as the library can draw and that every line crosses 250 times.
@(test)
font_glyphs_have_a_bound_on_work :: proc(t: ^testing.T) {
	POINTS :: 250
	s := new(font.Scratch)
	into := make([]u8, 1 << 20)
	defer {
		free(s)
		delete(into)
	}
	zigzag :: proc(points, height: int, flags: u8) -> font.Font {
		glyf, loca := bytes_new(), bytes_new()
		put(&glyf, 2, 1)
		put(&glyf, 8, 0)
		put(&glyf, 2, points - 1)
		put(&glyf, 2, 0)
		for _ in 0 ..< points {
			append(&glyf, flags)
		}
		for i in 0 ..< points {
			put(&glyf, 2, (points if i == 0 else -1) if height != 0 else i & 1 * 2 - 1)
		}
		for i in 0 ..< points {
			put(&glyf, 2, 0 if i == 0 else height if i % 2 == 1 else -height)
		}
		put(&loca, 4, 0)
		put(&loca, 4, len(glyf))
		return {glyf = glyf[:], loca = loca[:], long_loca = true, glyphs = 1, units_per_em = 16}
	}
	few, many := zigzag(20, 16, 1), zigzag(POINTS, 1000, 1)
	_, ok := font.glyph_draw(&few, 0, 16, nil, s, into)
	testing.expect(t, ok)
	_, ok = font.glyph_draw(&many, 0, 16, nil, s, into)
	testing.expect(t, !ok)
	testing.expect(t, s.work > -POINTS * POINTS) // all but the last line of samples
	low := zigzag(POINTS, 2, 1) // most of the work is to sort where the lines are crossed
	_, ok = font.glyph_draw(&low, 0, 16, nil, s, into)
	testing.expect(t, !ok)
	level := zigzag(60_000, 0, 0) // no edge, and only curves
	_, ok = font.glyph_draw(&level, 0, 16, nil, s, into)
	testing.expect(t, !ok)

	// The largest real glyphs still take much less than that.
	f, _ := font.open(SANS)
	least := max(int)
	for glyph := 0; glyph < int(f.glyphs); glyph += 97 {
		_, ok = font.glyph_draw(&f, u16(glyph), font.SIZE_MOST, nil, s, into)
		testing.expect(t, ok)
		least = min(least, s.work)
	}
	testing.expect(t, least > font.WORK_MOST * (font.SIZE_MOST + 32) * 3 / 4)
}

// -- WOFF2 --

// Makes a file as https://www.w3.org/TR/WOFF2/ wants it, but not packed at all: Brotli may keep bytes as they are.
@(private = "file")
woff_make :: proc(tables: []Table, transforms: bool) -> []u8 {
	list, stream := bytes_new(), bytes_new()
	for t in tables {
		data := t.data
		version := 3 if t.tag == "glyf" || t.tag == "loca" else 0
		if transforms {
			switch t.tag {
			case "glyf": version, data = 0, woff_glyf(tables)
			case "loca": version, data = 0, nil
			case "hmtx":
				if short := woff_hmtx(tables); short != nil {
					version, data = 1, short
				}
			}
		}
		append(&list, u8(version << 6 | 63))
		append(&list, t.tag)
		put_128(&list, len(t.data))
		if transforms && (version == 1 || version == 0 && (t.tag == "glyf" || t.tag == "loca")) {
			put_128(&list, len(data))
		}
		append(&stream, ..data)
	}
	packed := bytes_new()
	// https://www.rfc-editor.org/rfc/rfc7932.html#section-9.2: ISLAST 0, MNIBBLES 0, MLEN - 1, ISUNCOMPRESSED 1. In
	// front of the first of them a 0 for a window of 16 bits, and at the end an empty one that is the last.
	for at := 0; at < len(stream); at += 1 << 16 {
		part := stream[at:min(at + 1 << 16, len(stream))]
		header := (len(part) - 1) << 3 | 1 << 19
		header <<= uint(at == 0)
		append(&packed, u8(header), u8(header >> 8), u8(header >> 16))
		append(&packed, ..part)
	}
	append(&packed, 3)

	b := bytes_new()
	put(&b, 4, 0x774F_4632)
	put(&b, 4, 0x10000)
	put(&b, 4, 48 + len(list) + len(packed))
	put(&b, 2, len(tables))
	put(&b, 2, 0)
	put(&b, 4, 0) // the size it was, which is only a hint
	put(&b, 4, len(packed))
	put(&b, 8, 0)
	put(&b, 8, 0)
	put(&b, 8, 0)
	append(&b, ..list[:])
	append(&b, ..packed[:])
	return b[:]
}

// https://www.w3.org/TR/WOFF2/#UIntBase128-0
@(private = "file")
put_128 :: proc(b: ^Bytes, value: int) {
	started := false
	for shift := uint(28); shift > 0; shift -= 7 {
		if part := value >> shift & 127; part != 0 || started {
			append(b, u8(part | 128))
			started = true
		}
	}
	append(b, u8(value & 127))
}

// https://www.w3.org/TR/WOFF2/#255UInt16-0
@(private = "file")
put_255 :: proc(b: ^Bytes, value: int) {
	switch {
	case value < 253: append(b, u8(value))
	case value < 506: append(b, 255, u8(value - 253))
	case value < 762: append(b, 254, u8(value - 506))
	case:
		append(b, 253)
		put(b, 2, value)
	}
}

// How one point goes on from the last. https://www.w3.org/TR/WOFF2/#triplet_decoding-0
@(private = "file")
put_point :: proc(flags, places: ^Bytes, by: [2]int, on: bool) {
	x, y := abs(by.x), abs(by.y)
	signs := (1 if by.x > 0 else 0) + (2 if by.y > 0 else 0)
	kind: int
	switch {
	case x == 0 && y < 1280:
		kind = y >> 8 * 2 + signs >> 1
		append(places, u8(y))
	case y == 0 && x < 1280:
		kind = 10 + x >> 8 * 2 + signs
		append(places, u8(x))
	case x > 0 && y > 0 && x <= 64 && y <= 64:
		kind = 20 + (x - 1) / 16 * 16 + (y - 1) / 16 * 4 + signs
		append(places, u8((x - 1) % 16 * 16 + (y - 1) % 16))
	case x > 0 && y > 0 && x <= 768 && y <= 768:
		kind = 84 + (x - 1) / 256 * 12 + (y - 1) / 256 * 4 + signs
		append(places, u8(x - 1), u8(y - 1))
	case x < 4096 && y < 4096:
		kind = 120 + signs
		put(places, 3, x << 12 | y)
	case:
		kind = 124 + signs
		put(places, 2, x)
		put(places, 2, y)
	}
	append(flags, u8(kind) | (0 if on else 128))
}

@(private = "file")
glyph_bytes :: proc(tables: []Table, glyph: int) -> []u8 {
	loca := table_of(tables, "loca").data
	from, to: int
	if u16_at(table_of(tables, "head").data, 50) != 0 {
		from, to = u32_at(loca, 4 * glyph), u32_at(loca, 4 * glyph + 4)
	} else {
		from, to = 2 * u16_at(loca, 2 * glyph), 2 * u16_at(loca, 2 * glyph + 2)
	}
	return table_of(tables, "glyf").data[from:to]
}

// https://www.w3.org/TR/WOFF2/#glyf_table_format-0
@(private = "file")
woff_glyf :: proc(tables: []Table) -> []u8 {
	glyphs := u16_at(table_of(tables, "maxp").data, 4)
	contours, points, flags, places, parts, boxes, instructions, bits := bytes_new(), bytes_new(), bytes_new(), bytes_new(), bytes_new(), bytes_new(), bytes_new(), bytes_new()
	resize(&bits, (glyphs + 31) / 32 * 4)
	for glyph in 0 ..< glyphs {
		data := glyph_bytes(tables, glyph)
		if len(data) == 0 {
			put(&contours, 2, 0)
			continue
		}
		count := i16_at(data, 0)
		put(&contours, 2, count)
		has_box := true
		if count < 0 {
			// https://learn.microsoft.com/en-us/typography/opentype/spec/glyf#composite-glyph-description
			at, more, instructs := 10, true, false
			for more {
				flag := u16_at(data, at)
				size := 8 if flag & 1 != 0 else 6
				size += 2 if flag & 8 != 0 else 4 if flag & 0x40 != 0 else 8 if flag & 0x80 != 0 else 0
				append(&parts, ..data[at:][:size])
				at += size
				more, instructs = flag & 0x20 != 0, instructs || flag & 0x100 != 0
			}
			if instructs {
				put_255(&places, u16_at(data, at))
				append(&instructions, ..data[at + 2:][:u16_at(data, at)])
			}
		} else {
			// https://learn.microsoft.com/en-us/typography/opentype/spec/glyf#simple-glyph-description
			total := 0
			for i in 0 ..< count {
				end := u16_at(data, 10 + 2 * i) + 1
				put_255(&points, end - total)
				total = end
			}
			at := 10 + 2 * count
			code := data[at + 2:][:u16_at(data, at)]
			at += 2 + len(code)
			kinds := make([]u8, total, context.temp_allocator)
			for i := 0; i < total; i += 1 {
				kinds[i] = data[at]
				at += 1
				if kinds[i] & 8 != 0 {
					for _ in 0 ..< data[at] {
						kinds[i + 1] = kinds[i]
						i += 1
					}
					at += 1
				}
			}
			moves := make([][2]int, total, context.temp_allocator)
			for axis in 0 ..< 2 {
				short, same := u8(2 << uint(axis)), u8(16 << uint(axis))
				for kind, i in kinds {
					if kind & short != 0 {
						moves[i][axis] = int(data[at]) * (1 if kind & same != 0 else -1)
						at += 1
					} else if kind & same == 0 {
						moves[i][axis] = i16_at(data, at)
						at += 2
					}
				}
			}
			place, low, high: [2]int
			for by, i in moves {
				put_point(&flags, &places, by, kinds[i] & 1 != 0)
				place += by
				if i == 0 {
					low, high = place, place
				}
				low, high = {min(low.x, place.x), min(low.y, place.y)}, {max(high.x, place.x), max(high.y, place.y)}
			}
			put_255(&places, len(code))
			append(&instructions, ..code)
			has_box = low != {i16_at(data, 2), i16_at(data, 4)} || high != {i16_at(data, 6), i16_at(data, 8)}
		}
		if has_box {
			bits[glyph / 8] |= 0x80 >> uint(glyph % 8)
			append(&boxes, ..data[2:10])
		}
	}
	b := bytes_new()
	put(&b, 4, 0)
	put(&b, 2, glyphs)
	put(&b, 2, u16_at(table_of(tables, "head").data, 50))
	append(&bits, ..boxes[:])
	streams := [7][]u8{contours[:], points[:], flags[:], places[:], parts[:], bits[:], instructions[:]}
	for s in streams {
		put(&b, 4, len(s))
	}
	for s in streams {
		append(&b, ..s)
	}
	return b[:]
}

// Leaves out the bearings that are the left end of the box, if all of a kind are.
// https://www.w3.org/TR/WOFF2/#hmtx_table_format-0
@(private = "file")
woff_hmtx :: proc(tables: []Table) -> []u8 {
	hmtx, wide := table_of(tables, "hmtx").data, u16_at(table_of(tables, "hhea").data, 34)
	glyphs := u16_at(table_of(tables, "maxp").data, 4)
	is_same := [2]bool{true, true}
	for i in 0 ..< glyphs {
		data := glyph_bytes(tables, i)
		left := i16_at(data, 2) if len(data) > 0 else 0
		is_same[int(i >= wide)] &&= left == i16_at(hmtx, 4 * i + 2 if i < wide else 2 * wide + 2 * i)
	}
	if is_same == {false, false} {
		return nil
	}
	b := bytes_new()
	append(&b, (1 if is_same[0] else 0) | (2 if is_same[1] else 0))
	for i in 0 ..< wide {
		append(&b, ..hmtx[4 * i:][:2])
	}
	for i in 0 ..< glyphs {
		if !is_same[int(i >= wide)] {
			append(&b, ..hmtx[4 * i + 2 if i < wide else 2 * wide + 2 * i:][:2])
		}
	}
	return b[:]
}

@(private = "file")
Woff_Room :: struct {
	decoder: brotli.Decoder,
	stream:  [1 << 19]u8,
	file:    [1 << 19]u8,
}

// Taken apart as a web font and put together again, a font is the same: all tables but those of the outlines byte by
// byte, and those point by point.
@(test)
font_woff2_gives_the_same_font :: proc(t: ^testing.T) {
	room, o, other := new(Woff_Room), new(Outline), new(Outline)
	defer {
		free(room)
		free(o)
		free(other)
	}
	// The second one has points that are far apart, bearings that say nothing new, and a box that is too large.
	far := font_cut(MONO, 60)
	head := table_of(far, "head")
	is_long := u16_at(head.data, 50) != 0
	glyf, loca := bytes_new(), bytes_new()
	hmtx := table_of(far, "hmtx")
	wide := u16_at(table_of(far, "hhea").data, 34)
	for glyph in 0 ..< 60 {
		put(&loca, 4 if is_long else 2, len(glyf) if is_long else len(glyf) / 2)
		data := glyph_bytes(far, glyph)
		if glyph == 7 {
			moves := [][2]int{{300, 0}, {-1279, 0}, {0, 1279}, {0, -1280}, {1280, 0}, {64, 64}, {-65, 64}, {768, -768}, {-769, 1}, {4095, -4095}, {-4096, 3}, {1, -4096}, {1, 256}, {-257, -512}, {513, 16}, {17, -33}, {0, 0}}
			b := bytes_new()
			put(&b, 2, 1)
			for v in ([4]int{-9000, -9000, 9000, 9000}) {
				put(&b, 2, v)
			}
			put(&b, 2, len(moves) - 1)
			put(&b, 2, 600) // instructions, which nothing here reads
			resize(&b, len(b) + 600)
			append(&b, 0x09, 2) // one flag for three points
			for i in 3 ..< len(moves) {
				append(&b, u8(i & 1))
			}
			for axis in 0 ..< 2 {
				for by in moves {
					put(&b, 2, by[axis])
				}
			}
			data = b[:]
		}
		left := i16_at(data, 2) if len(data) > 0 else 0
		at := 4 * glyph + 2 if glyph < wide else 2 * wide + 2 * glyph
		hmtx.data[at], hmtx.data[at + 1] = u8(left >> 8), u8(left)
		append(&glyf, ..data)
		for len(glyf) % 4 != 0 {
			append(&glyf, 0)
		}
	}
	put(&loca, 4 if is_long else 2, len(glyf) if is_long else len(glyf) / 2)
	table_of(far, "glyf").data, table_of(far, "loca").data = glyf[:], loca[:]

	for tables, i in ([3][]Table{tables_of(MONO), far, font_cut(SANS, 200)}) {
		file := file_of(tables)
		was, first := font.face_open(file)
		testing.expect_value(t, first, font.Outline_Error.None)
		for transforms in ([2]bool{false, true}) {
			packed := woff_make(tables, transforms)
			out, error := font.woff2_unpack(&room.decoder, packed, room.stream[:], room.file[:])
			testing.expect_value(t, error, font.Woff_Error.None)
			if error != .None {
				continue
			}
			sum := u32(0)
			for at := 0; at < len(out); at += 4 {
				sum += u32(u32_at(out, at))
			}
			testing.expect_value(t, sum, 0xB1B0_AFBA) // https://learn.microsoft.com/en-us/typography/opentype/spec/otff#calculating-checksums
			back := tables_of(out)
			testing.expect_value(t, len(back), len(tables))
			for table in tables {
				data := table_of(back, table.tag).data
				switch {
				case table.tag == "head":
					testing.expect(t, slice.equal(data[:8], table.data[:8]) && slice.equal(data[12:], table.data[12:]))
				case !transforms || table.tag != "glyf" && table.tag != "loca":
					testing.expectf(t, slice.equal(data, table.data), "font %d has another table %s", i, table.tag)
				}
			}
			if !transforms {
				continue
			}
			face, again := font.face_open(out)
			testing.expect_value(t, again, font.Outline_Error.None)
			testing.expect_value(t, face.glyphs, was.glyphs)
			for glyph := 0; glyph < int(face.glyphs); glyph += 1 if i > 0 else 5 {
				one, width, bad := outline_of(o, &was, glyph)
				two, wide_again, bad_again := outline_of(other, &face, glyph)
				a, b := glyph_bytes(tables, glyph), glyph_bytes(back, glyph)
				head := 0
				if len(a) > 0 { // the box and, of a simple glyph, the ends of its contours and how many instructions it has
					head = 10 if i16_at(a, 0) < 0 else 12 + 2 * i16_at(a, 0)
				}
				same := width == wide_again && bad == bad_again && len(b) >= head && slice.equal(a[:head], b[:head])
				same &&= slice.equal(one.ops[:one.op_count], two.ops[:two.op_count]) && slice.equal(one.points[:one.point_count], two.points[:two.point_count])
				testing.expectf(t, same, "glyph %d of font %d is another", glyph, i)
			}
		}
	}
}

@(test)
font_survives_damage :: proc(t: ^testing.T) {
	room, s, o := new(Woff_Room), new(font.Scratch), new(Outline)
	into := make([]u8, 1 << 16)
	defer {
		free(room)
		free(s)
		free(o)
		delete(into)
	}
	tables := font_cut(MONO, 60)
	kinds := [2][]u8{slice.clone(file_of(tables)), slice.clone(woff_make(tables, true))}
	defer for kind in kinds {
		delete(kind)
	}
	dice: Dice
	opened := [2]int{}
	for round in 0 ..< 400 {
		which := round & 1
		file := slice.clone(kinds[which], context.temp_allocator)
		if round % 8 < 2 {
			file = file[:roll(&dice, len(file))]
		} else {
			damage(&dice, file)
			// Most is outlines, so a second place in the front, where the other tables are listed
			file[roll(&dice, 200)] = u8(roll(&dice, 256)) if round % 8 < 4 else file[0]
		}
		if which == 1 {
			unpacked, error := font.woff2_unpack(&room.decoder, file, room.stream[:], room.file[:1 << 17 + roll(&dice, 5)])
			if error != .None {
				continue
			}
			file = unpacked
		}
		if f, ok := font.open(file); ok {
			opened[which] += 1
			hints := font.hints_make(&f, 16, s)
			for _ in 0 ..< 4 {
				font.glyph_draw(&f, font.glyph_find(&f, rune(roll(&dice, 600))), 16, &hints, s, into)
				font.glyph_draw(&f, u16(roll(&dice, 60)), 16, nil, s, into[:roll(&dice, 1000)])
			}
		}
		if face, error := font.face_open(file); error == .None {
			outline_of(o, &face, roll(&dice, 61))
		}
		free_all(context.temp_allocator)
	}
	testing.expectf(t, opened[0] > 50 && opened[1] > 10, "only %v opened", opened)
}

// -- CFF and Type 1 --

@(private = "file")
index_put :: proc(b: ^Bytes, objects: ..[]u8) {
	put(b, 2, len(objects))
	if len(objects) == 0 {
		return
	}
	append(b, 2)
	at := 1
	put(b, 2, at)
	for object in objects {
		at += len(object)
		put(b, 2, at)
	}
	for object in objects {
		append(b, ..object)
	}
}

// A number in a DICT and an operator. Adobe Technical Note #5176, section 4
@(private = "file")
entry_put :: proc(b: ^Bytes, operator: u8, values: ..int) {
	for value in values {
		append(b, 29)
		put(b, 4, value)
	}
	append(b, operator)
}

// A font with those charstrings, a global subroutine and one of its own, and numbers that make a width of 500 + n
@(private = "file")
cff_make :: proc(glyphs: [][]u8, subrs: [2][]u8) -> []u8 {
	b: Bytes
	chars_at, private_at := 0, 0
	private := bytes_new()
	entry_put(&private, 20, 1000) // defaultWidthX
	entry_put(&private, 21, 500) // nominalWidthX
	entry_put(&private, 19, 18) // Subrs, from the start of this
	for _ in 0 ..< 2 { // the second time the places are known
		b = bytes_new()
		append(&b, 1, 0, 4, 2)
		index_put(&b, {'A'})
		top := bytes_new()
		entry_put(&top, 17, chars_at)
		entry_put(&top, 18, len(private), private_at)
		index_put(&b, top[:])
		index_put(&b)
		index_put(&b, subrs[0])
		chars_at = len(b)
		index_put(&b, ..glyphs)
		private_at = len(b)
		append(&b, ..private[:])
		index_put(&b, subrs[1])
	}
	return b[:]
}

// Numbers and operators, as Adobe Technical Note #5177 writes them. An operator is negative.
@(private = "file")
charstring :: proc(words: ..int) -> []u8 {
	b := bytes_new()
	for word in words {
		switch {
		case word <= -2000: append(&b, 12, u8(-word - 2000))
		case word <= -1000: append(&b, u8(-word - 1000))
		case word >= -107 && word <= 107: append(&b, u8(word + 139))
		case word >= 108 && word <= 1131: append(&b, u8(247 + (word - 108) >> 8), u8(word - 108))
		case word <= -108: append(&b, u8(251 + (-word - 108) >> 8), u8(-word - 108))
		case:
			append(&b, 28)
			put(&b, 2, word)
		}
	}
	return b[:]
}

// Section 4.1 of #5177 says of each operator which lines and curves it stands for, so spelled out they are the same.
@(test)
font_charstrings_as_spelled_out :: proc(t: ^testing.T) {
	HSTEM, RLINE, HLINE, VLINE, CURVE, CALL, RETURN, END, HSTEMHM, MASK, RMOVE, VSTEMHM, CURVE_LINE, LINE_CURVE, VV, HH, GCALL, VH, HV :: -1001, -1005, -1006, -1007, -1008, -1010, -1011, -1014, -1018, -1019, -1021, -1023, -1024, -1025, -1026, -1027, -1029, -1030, -1031
	NOT, ADD, SUB, DIV, NEG, DROP, PUT, GET, IFELSE, MUL, DUP, EXCH, INDEX, ROLL, HFLEX, FLEX, HFLEX1, FLEX1 :: -2005, -2010, -2011, -2012, -2014, -2018, -2020, -2021, -2022, -2024, -2027, -2028, -2029, -2030, -2034, -2035, -2036, -2037
	pairs := [][2][]int{
		{{10, 200, -300, HLINE}, {10, 0, RLINE, 0, 200, RLINE, -300, 0, RLINE}},
		{{10, 200, VLINE}, {0, 10, 200, 0, RLINE}},
		{{1, 2, 3, 4, 5, 6, 7, 8, CURVE_LINE}, {1, 2, 3, 4, 5, 6, CURVE, 7, 8, RLINE}},
		{{1, 2, 3, 4, 5, 6, 7, 8, LINE_CURVE}, {1, 2, RLINE, 3, 4, 5, 6, 7, 8, CURVE}},
		{{9, 1, 2, 3, 4, 5, 6, 7, 8, HH}, {1, 9, 2, 3, 4, 0, CURVE, 5, 0, 6, 7, 8, 0, CURVE}},
		{{9, 1, 2, 3, 4, 5, 6, 7, 8, VV}, {9, 1, 2, 3, 0, 4, CURVE, 0, 5, 6, 7, 0, 8, CURVE}},
		{{1, 2, 3, 4, HV}, {1, 0, 2, 3, 0, 4, CURVE}},
		{{1, 2, 3, 4, 5, 6, 7, 8, 9, HV}, {1, 0, 2, 3, 0, 4, CURVE, 0, 5, 6, 7, 8, 9, CURVE}},
		{{1, 2, 3, 4, 5, VH}, {0, 1, 2, 3, 4, 5, CURVE}},
		{{1, 2, 3, 4, 5, 6, 7, 8, VH}, {0, 1, 2, 3, 4, 0, CURVE, 5, 0, 6, 7, 0, 8, CURVE}},
		{{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 50, FLEX}, {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, CURVE}},
		{{1, 2, 3, 4, 5, 6, 7, HFLEX}, {1, 0, 2, 3, 4, 0, 5, 0, 6, -3, 7, 0, CURVE}},
		{{1, 2, 3, 4, 5, 6, 7, 8, 9, HFLEX1}, {1, 2, 3, 4, 5, 0, 6, 0, 7, 8, 9, -14, CURVE}},
		{{10, 2, 30, 4, 50, 6, 70, 8, 90, 10, 11, FLEX1}, {10, 2, 30, 4, 50, 6, 70, 8, 90, 10, 11, -30, CURVE}},
		{{1, 20, 3, 40, 5, 60, 7, 80, 9, 100, 11, FLEX1}, {1, 20, 3, 40, 5, 60, 7, 80, 9, 100, -25, 11, CURVE}},
		{{3, 4, -107, CALL}, {3, 4, RLINE}}, // the first subroutine, with the bias of section 4.7
		{{3, 4, -107, GCALL}, {3, 4, RLINE, 5, 6, RLINE}},
		{{1, 2, 3, 4, 5, 6, HSTEMHM, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, MASK, END, END, 7, 8, RLINE}, {7, 8, RLINE}}, // 9 stems, so two bytes
		{{30, 4, ADD, 9, 4, SUB, RLINE}, {34, 5, RLINE}},
		{{30, 4, DIV, 2, MUL, 9, NEG, RLINE}, {15, -9, RLINE}},
		{{0, NOT, 5, NOT, RLINE}, {1, 0, RLINE}},
		{{77, 5, PUT, 5, GET, 8, 99, DROP, RLINE}, {77, 8, RLINE}},
		{{1, 2, 3, 4, IFELSE, 1, 2, 4, 3, IFELSE, RLINE, 1, 2, 3, 3, IFELSE, 5, RLINE}, {1, 2, RLINE, 1, 5, RLINE}},
		{{7, DUP, RLINE, 1, 2, EXCH, RLINE}, {7, 7, RLINE, 2, 1, RLINE}},
		{{10, 20, 30, 2, INDEX, RLINE, 40, 30, RLINE}, {10, 20, 30, 10, RLINE, 40, 30, RLINE}},
		{{1, 2, 3, 4, 4, 1, ROLL, RLINE}, {4, 1, 2, 3, RLINE}}, // the last goes to the front
	}
	o, other := new(Outline), new(Outline)
	defer {
		free(o)
		free(other)
	}
	glyphs := make([dynamic][]u8, context.temp_allocator)
	for pair in pairs {
		for words in pair {
			all := make([dynamic]int, context.temp_allocator)
			append(&all, 23, 100, 200, RMOVE) // the width first: section 3.1
			append(&all, ..words)
			append(&all, END)
			append(&glyphs, charstring(..all[:]))
		}
	}
	append(&glyphs, charstring(100, 200, RMOVE, END))
	broken := [][]int{{1, 2, 4, 1, ROLL}, {1, 2, -1, 1, ROLL}, {1, ROLL}, {ADD}, {1, 1, INDEX}, {CALL}, {5, CALL}, {RETURN}}
	for words in broken {
		append(&glyphs, charstring(..words))
	}
	file := cff_make(glyphs[:], {charstring(RLINE, 5, 6, RLINE, RETURN), charstring(RLINE, RETURN)})
	face, error := font.face_open(file)
	testing.expect_value(t, error, font.Outline_Error.None)
	testing.expect_value(t, int(face.glyphs), len(glyphs))
	for pair, i in pairs {
		one, width, bad := outline_of(o, &face, 2 * i)
		two, width_two, bad_two := outline_of(other, &face, 2 * i + 1)
		testing.expectf(t, bad == .None && bad_two == .None && width == 523 && width_two == 523, "%v: %v, %v, %v, %v", pair[0], bad, bad_two, width, width_two)
		same := one.op_count > 1 && slice.equal(one.ops[:one.op_count], two.ops[:two.op_count]) && slice.equal(one.points[:one.point_count], two.points[:two.point_count])
		testing.expectf(t, same, "%v: %v and not %v", pair[0], one.points[:one.point_count], two.points[:two.point_count])
	}
	_, width, _ := outline_of(o, &face, 2 * len(pairs))
	testing.expect_value(t, width, 1000)
	for words, i in broken {
		_, _, bad := outline_of(o, &face, 2 * len(pairs) + 1 + i)
		testing.expectf(t, bad == .Damaged, "%v: %v", words, bad)
	}

	dice: Dice
	for _ in 0 ..< 500 {
		bytes := slice.clone(file, context.temp_allocator)
		damage(&dice, bytes)
		if damaged, bad := font.face_open(bytes); bad == .None {
			for _ in 0 ..< 4 {
				outline_of(o, &damaged, roll(&dice, len(glyphs)))
			}
		}
	}
}

// Adobe Type 1 Font Format, 7.1
@(private = "file")
type1_encrypt :: proc(plain: []u8, key: u16) -> []u8 {
	out := make([]u8, len(plain), context.temp_allocator)
	key := key
	for p, i in plain {
		out[i] = p ~ u8(key >> 8)
		key = (u16(out[i]) + key) * 52845 + 22719
	}
	return out
}

@(test)
font_type1_in_both_forms :: proc(t: ^testing.T) {
	o := new(Outline)
	defer free(o)
	object :: proc(b: ^Bytes, skip: int, name: string, words: ..int) {
		dice: Dice
		code := type1_encrypt(slice.concatenate([][]u8{roll_bytes(&dice, skip), charstring(..words)}, context.temp_allocator), 4330)
		append(b, fmt.tprintf("%s %d RD ", name, len(code)))
		append(b, ..code)
		append(b, " ND\n")
	}
	HSBW, RMOVE, RLINE, HLINE, CLOSE, CALL, RETURN, END, DIV :: -1013, -1021, -1005, -1006, -1009, -1010, -1011, -1014, -2012
	HEAD :: "%!PS-AdobeFont-1.0: A\n/FontMatrix [0.002 0 0 0.002 0 0] readonly def\n/Encoding 256 array\ndup 65 /A put\nreadonly def\ncurrentfile eexec\n"
	for is_hex in ([2]bool{false, true}) {
		b := bytes_new()
		append(&b, "xxxxdup /Private 8 dict dup begin ")
		append(&b, "/lenIV 1 def\n/Subrs 1 array\n" if is_hex else "\n/Subrs 1 array\n")
		skip := 1 if is_hex else 4 // the random bytes in front: 4 if it says nothing
		object(&b, skip, "dup 0", 10, 20, RLINE, RETURN)
		append(&b, "2 index /CharStrings 2 dict dup begin\n")
		object(&b, skip, "/A", 50, 600, HSBW, 100, 2, DIV, 7, RMOVE, 0, CALL, -30, HLINE, CLOSE, END)
		object(&b, skip, "/.notdef", 0, 250, HSBW, END)
		append(&b, "end end readonly put mark currentfile closefile\n")
		body := type1_encrypt(b[:], 55665)
		if is_hex {
			hex := bytes_new()
			for c, i in body {
				append(&hex, fmt.tprintf("%02x%s", c, "\n" if i % 32 == 31 else ""))
			}
			body = hex[:]
		}
		file := slice.concatenate([][]u8{transmute([]u8)string(HEAD), body}, context.temp_allocator)
		clean := slice.clone(file, context.temp_allocator)
		index: [16]font.Type1_Entry
		type1, used, error := font.type1_open(file, index[:])
		testing.expect_value(t, error, font.Outline_Error.None)
		testing.expect_value(t, used, 3)
		glyph, ok := font.type1_name_glyph(&type1, "A")
		testing.expect(t, ok && glyph == 1)
		at := 0
		code, name, found := font.type1_code_next(&type1, &at)
		testing.expect(t, found && code == 65 && name == "A")
		path := draw.path_open(o.ops[:], o.points[:])
		width, bad := font.type1_path(&type1, glyph, &path)
		testing.expect(t, bad == .None && width == 600 && type1.matrix_.a == 0.002)
		testing.expectf(t, slice.equal(path.points[:path.point_count], [][2]f64{{100, 7}, {110, 27}, {80, 27}}), "%v", path.points[:path.point_count])
		path = draw.path_open(o.ops[:], o.points[:])
		width, bad = font.type1_path(&type1, 0, &path)
		testing.expect(t, bad == .None && width == 250 && path.op_count == 0)

		dice: Dice
		for _ in 0 ..< 300 {
			bytes := slice.clone(clean, context.temp_allocator)
			damage(&dice, bytes)
			damaged, _, broken := font.type1_open(bytes, index[:roll(&dice, len(index))])
			if broken == .None {
				path = draw.path_open(o.ops[:], o.points[:])
				font.type1_path(&damaged, u32(roll(&dice, 3)), &path)
			}
		}
	}
}
