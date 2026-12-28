/*
From edges to coverage. Each row of pixels is sampled along 16 lines; along a line the inside, by
the nonzero winding rule, is measured exactly. Unlike a buffer of signed areas that is summed up,
this is right where contours overlap, as they do in variable fonts and composites.
*/
package font

SAMPLES :: 16 // lines per pixel row
EDGES_MOST :: 6656
CROSSINGS_MOST :: 256 // of one line with the outline
WIDTH_MOST :: 2048 // the widest glyph seen is 5.4 em
HEIGHT_MOST :: 1024 // the tallest is 2.3 em
WORK_MOST :: 8192 // our choice: steps for one glyph, times its size and 32

// All a drawing needs besides the picture. It need not be cleared.
Scratch :: struct {
	edges:      [EDGES_MOST]Edge,
	in_row:     [EDGES_MOST]u16, // the edges that reach into the row being drawn
	crossings:  [CROSSINGS_MOST]i32, // x << 1, the low bit set where the edge goes down
	line:       [WIDTH_MOST]u16, // one row: 256 for each sample line that covers a pixel
	flats:      [FLATS_MOST]Flat, // the level pieces of the outline
	count:      int, // of edges
	flat_count: int,
	parts:      int,
	points:     int,
	work:       int, // that is left for this glyph
}
#assert(size_of(Scratch) < 128 * 1024)

// Coverage, a byte a pixel, row after row without gaps. Its first byte belongs `left` pixels right of
// the pen and `top` pixels below the baseline; `top` is negative for what rises above it.
Bitmap :: struct {
	pixels:        []u8,
	width, height: int,
	left, top:     int,
}

// Puts the edges of a glyph into the scratch.
@(private)
outline_start :: proc "contextless" (f: ^Font, glyph: u16, size: i32, scratch: ^Scratch) -> bool {
	if size < 1 || size > SIZE_MOST {
		return false
	}
	scratch.count, scratch.flat_count, scratch.parts, scratch.points = 0, 0, 0, 0
	scratch.work = WORK_MOST * (int(size) + 32)
	return outline(f, u32(glyph), size, {xx = 1 << 16, yy = 1 << 16}, 0, scratch)
}

@(private)
edges_bounds :: proc "contextless" (scratch: ^Scratch) -> (low, high: Point) {
	low = {max(i32), max(i32)}
	high = {min(i32), min(i32)}
	for e in scratch.edges[:scratch.count] {
		low = {min(low.x, e.x0, e.x1), min(low.y, e.y0, e.y1)}
		high = {max(high.x, e.x0, e.x1), max(high.y, e.y0, e.y1)}
	}
	return
}

/*
Draws `glyph` at `size` pixels for one em into `into`, fitted to the rows if there are hints for that
size. False, with nothing promised about `into`, if it is too small, the glyph is broken or it breaks a
limit.
*/
glyph_draw :: proc "contextless" (f: ^Font, glyph: u16, size: i32, hints: ^Hints, scratch: ^Scratch, into: []u8) -> (p: Bitmap, ok: bool) {
	outline_start(f, glyph, size, scratch) or_return
	if scratch.count == 0 {
		return {}, true
	}
	if hints != nil {
		hint(scratch, hints)
	}
	low, high := edges_bounds(scratch)
	p.left, p.top = int(low.x >> 8), int(low.y >> 8)
	p.width, p.height = int((high.x + 255) >> 8) - p.left, int((high.y + 255) >> 8) - p.top
	if p.width > WIDTH_MOST || p.height > HEIGHT_MOST || p.width * p.height > len(into) {
		return {}, false
	}
	p.pixels = into[:p.width * p.height]
	for row in 0 ..< p.height {
		if !row_draw(scratch, i32(p.left) << 8, i32(p.top + row) << 8, p.pixels[row * p.width:][:p.width]) {
			return {}, false
		}
	}
	return p, true
}

row_draw :: proc "contextless" (scratch: ^Scratch, left, top: i32, out: []u8) -> bool {
	reaching := 0
	for e, i in scratch.edges[:scratch.count] {
		if max(e.y0, e.y1) > top && min(e.y0, e.y1) < top + 256 {
			scratch.in_row[reaching] = u16(i)
			reaching += 1
		}
	}
	scratch.work -= scratch.count / 8 + SAMPLES * reaching + len(out)
	line := scratch.line[:len(out)]
	for &sum in line {
		sum = 0
	}
	for sample in 0 ..< i32(SAMPLES) {
		y := top + sample * (256 / SAMPLES) + 128 / SAMPLES
		count := 0
		for i in scratch.in_row[:reaching] {
			e := scratch.edges[i]
			// The upper end belongs to an edge and the lower does not, so that a corner counts once.
			if (e.y0 <= y) == (e.y1 <= y) {
				continue
			}
			if count == CROSSINGS_MOST {
				return false
			}
			x := e.x0 + i32(i64(e.x1 - e.x0) * i64(y - e.y0) / i64(e.y1 - e.y0))
			crossing := (x - left) << 1 | i32(e.y1 > e.y0)
			at := count
			for ; at > 0 && scratch.crossings[at - 1] > crossing; at -= 1 {
				scratch.crossings[at] = scratch.crossings[at - 1]
			}
			scratch.crossings[at] = crossing
			scratch.work -= count - at
			count += 1
		}
		if scratch.work < 0 {
			return false
		}
		winding := 0
		from: i32
		for crossing in scratch.crossings[:count] {
			before := winding
			winding += 1 if crossing & 1 != 0 else -1
			if before == 0 {
				from = crossing >> 1
			} else if winding == 0 {
				span_add(line, from, crossing >> 1)
			}
		}
	}
	for sum, i in line {
		out[i] = u8((u32(sum) * 255 + SAMPLES * 128) / (SAMPLES * 256))
	}
	return true
}

// Covers from `a` to `b`, in 1/256 pixel from the left of the line.
span_add :: proc "contextless" (line: []u16, a, b: i32) {
	first, last := int(a >> 8), int(b >> 8)
	if first == last {
		if b > a {
			line[first] += u16(b - a)
		}
		return
	}
	line[first] += u16(256 - a & 255)
	for &sum in line[first + 1:last] {
		sum += 256
	}
	if b & 255 != 0 {
		line[last] += u16(b & 255)
	}
}
