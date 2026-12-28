#+vet !unused-procedures
package draw

import "lib:dsa"

/*
From edges to coverage. In each row of pixels the edges are put in order, and where the winding rule says that
one of them is a border of the inside, the area beside it is added to the cells it goes through; summed up from
the left, that is the exact coverage. Buffers of signed areas alone, as in "How the stb_truetype Anti-Aliased
Software Rasterizer v2 Works" (https://nothings.org/gamedev/rasterize/), are wrong where shapes overlap.

Edges whose ranges in x overlap within the row are a group, and only there does the order take work: the row is cut
into bands wherever one begins, ends or crosses another. What lies between groups has one winding number, as no edge
is there, not even a level one.
Coordinates are in 1/256 pixel, and all but the clipping is in whole numbers, which are cheap in an emulator.
*/

Rule :: enum u8 {
	Non_Zero,
	Even_Odd,
}

// Runs of pixels, never empty, each row from the left and the rows from the top. Those left out have none.
Cover :: proc "contextless" (user_ptr: rawptr, x, y: int, cover: []u8)

@(private)
GROUP_MOST :: 64 // our choice: edges put in order exactly. Larger groups are sampled
@(private)
SAMPLES :: 16 // lines of a row for those
@(private)
WORK_MOST :: 1 << 22 // our choice: edges looked at for one path. After that each row has one sample
@(private)
WORK_ALL :: 1 << 24 // and after that nothing more is drawn, so that no path can hold a program up
@(private)
WORK_STOP :: 1 << 18 // our choice: about a millisecond, between two calls of Raster.stop
@(private)
WORK_LINE :: 1 // for each line of a path or of its curves, also one that cannot be seen
@(private)
WORK_STROKE :: 4 // the same for one that gets sides and a corner
@(private)
FULL :: 1 << 25 // the coverage of a whole pixel, in Raster.cells
@(private)
RUN_LEAST :: 16 // our choice: fewer pixels of one coverage are not a run of their own

@(private)
Edge :: struct {
	x0, y0, x1, y1: i32, // y0 <= y1
	slope:          i64, // of x, in 1/2^24
	down:           i32, // 1 if the path goes down here, -1 if it goes up, 0 if it is level
	next:           i32, // that begins in the same row, or -1
}

// The part of an edge that is in the row
@(private)
Piece :: struct {
	edge, down: i32,
	y0, y1:     i32, // from the top of the row
	x0, x1:     i32,
	low, high:  i32,
}

// The same in a band
@(private)
Crossing :: struct {
	x0, x1, down: i32,
}

// All the memory that drawing takes. One is enough for everything.
Raster :: struct {
	width, height: int, // the largest part of a picture that can be drawn at once
	edges:         []Edge,
	pieces:        []Piece,
	crossings:     []Crossing,
	heads:         []i32, // the first edge that begins in each row, or -1
	cells:         []i32, // two more than there are columns. All 0 between rows
	cover:         []u8,
	colors:        []u32,
	edge_count:    int,
	first, last:   int, // rows with edges
	is_full:       bool,
	work:          int,
	asked:         int, // the work when `stop` was called last
	// The caller can set these two after raster_open. True ends the path with .Too_Complex. It must not use this raster.
	stop:          proc "contextless" (user_ptr: rawptr) -> bool,
	user_ptr:      rawptr,
	target:        Target,
}

// What is being drawn on. The rest of the raster counts from the corner of `rect`.
@(private)
Target :: struct {
	rect:     Rect,
	clip:     Clip,
	rule:     Rule,
	emit:     Cover, // or else:
	user_ptr: rawptr,
	surface:  Surface,
	paint:    Paint,
}

// The memory for a raster: 84 bytes for each edge, most of all. 64 * 1024 of those are enough for nearly any path.
raster_bytes :: proc "contextless" (width, height, edges: int) -> int {
	return edges * (size_of(Edge) + size_of(Piece) + size_of(Crossing)) +
	       height * size_of(i32) + (width + 2) * (size_of(i32) + 1) + width * size_of(u32) + 8 * 16
}

SIDE_MOST :: 32 * 1024 // our choice: pixels, so that numbers cannot overflow

// False if `memory`, which stays in use, is not large enough.
raster_open :: proc "contextless" (r: ^Raster, memory: []u8, width, height, edges: int) -> bool {
	if width < 1 || height < 1 || width > SIDE_MOST || height > SIDE_MOST || edges < 256 || edges > 1 << 24 {
		return false
	}
	a := dsa.Arena{memory = memory}
	slice :: proc "contextless" (a: ^dsa.Arena, $T: typeid, count: int) -> []T {
		bytes := dsa.arena_push(a, count * size_of(T), 16)
		return ([^]T)(raw_data(bytes))[:count] if bytes != nil else nil
	}
	r^ = {width = width, height = height}
	r.edges = slice(&a, Edge, edges)
	r.pieces = slice(&a, Piece, edges)
	r.crossings = slice(&a, Crossing, edges)
	r.heads = slice(&a, i32, height)
	r.cells = slice(&a, i32, width + 2)
	r.colors = slice(&a, u32, width)
	r.cover = slice(&a, u8, width + 2)
	for &head in r.heads {
		head = -1
	}
	r.first, r.last = height, 0
	return r.cover != nil && r.colors != nil && r.cells != nil && r.heads != nil && r.crossings != nil && r.pieces != nil && r.edges != nil
}

// -- Edges --

@(private)
edge_put :: proc "contextless" (r: ^Raster, ax, ay, bx, by: f64) {
	x0, y0 := i32(ax * 256 + 0.5), i32(ay * 256 + 0.5)
	x1, y1 := i32(bx * 256 + 0.5), i32(by * 256 + 0.5)
	if y0 == y1 && (x0 == x1 || y0 & 255 == 0) {
		return
	}
	if r.edge_count == len(r.edges) {
		r.is_full = true
		return
	}
	down := i32(1)
	if y0 > y1 {
		x0, y0, x1, y1 = x1, y1, x0, y0
		down = -1
	}
	slope := i64(0)
	if y0 == y1 {
		down = 0 // it is no border to the left or right, but holds a group together
	} else {
		slope = (i64(x1 - x0) << 24) / i64(y1 - y0)
	}
	row := int(y0 >> 8)
	r.edges[r.edge_count] = {x0, y0, x1, y1, slope, down, r.heads[row]}
	r.heads[row] = i32(r.edge_count)
	r.edge_count += 1
	r.first, r.last = min(r.first, row), max(r.last, int(y1 - 1) >> 8 + 1)
}

// From a to b, in pixels from the corner of the target. What is above or below is cut off, and so is what is to the
// right. What is to the left goes to the left border, as it matters for the winding.
@(private)
edge_add :: proc "contextless" (r: ^Raster, a, b: [2]f64) {
	a, b := a, b
	width, height := f64(r.target.rect.w), f64(r.target.rect.h)
	if min(a.x, b.x) >= 0 && max(a.x, b.x) <= width && min(a.y, b.y) >= 0 && max(a.y, b.y) <= height {
		edge_put(r, a.x, a.y, b.x, b.y)
		return
	}
	if max(a.y, b.y) <= 0 || min(a.y, b.y) >= height || min(a.x, b.x) >= width {
		return
	}
	slope := (b.x - a.x) / (b.y - a.y) // what is level has nothing above or below left
	origin := a
	for p in ([2]^[2]f64{&a, &b}) {
		if p.y < 0 || p.y > height {
			p.y = 0 if p.y < 0 else height
			p.x = origin.x + (p.y - origin.y) * slope
		}
	}
	rise := (b.y - a.y) / (b.x - a.x)
	if min(a.x, b.x) >= width {
		return
	}
	if a.x > width {
		a = {width, clamp(a.y + (width - a.x) * rise, 0, height)}
	} else if b.x > width {
		b = {width, clamp(a.y + (width - a.x) * rise, 0, height)}
	}
	if a.x < 0 && b.x < 0 {
		edge_put(r, 0, a.y, 0, b.y)
	} else if a.x < 0 || b.x < 0 {
		y := clamp(a.y - a.x * rise, 0, height)
		edge_put(r, max(a.x, 0), a.y, 0, y)
		edge_put(r, 0, y, max(b.x, 0), b.y)
	} else {
		edge_put(r, a.x, a.y, b.x, b.y)
	}
}

// A point that is no number is left out, and one that is far away comes closer.
@(private)
point_check :: proc "contextless" (p: ^[2]f64) -> bool {
	FAR :: 1e9
	if p.x != p.x || p.y != p.y { // first, as what clamp makes of it is a number
		return false
	}
	p^ = {clamp(p.x, -FAR, FAR), clamp(p.y, -FAR, FAR)}
	return true
}

// Adds a path as it is filled: each subpath closed.
@(private)
edges_of_path :: proc "contextless" (r: ^Raster, p: ^Path, m: Mat2D) {
	m := m
	m.e -= f64(r.target.rect.x)
	m.f -= f64(r.target.rect.y)
	flat := Flat{path = p, to = m, size = MAT2D_ONE, high = {f64(r.target.rect.w), f64(r.target.rect.h)}}
	start, at: [2]f64
	started := false
	for !r.is_full && r.work <= WORK_ALL {
		kind, to, _ := flat_next(&flat)
		r.work += WORK_LINE
		if kind == .Line {
			if point_check(&to) {
				if started {
					edge_add(r, at, to)
				} else {
					start, started = to, true
				}
				at = to
			}
			continue
		}
		if started {
			edge_add(r, at, start)
			at = start
		}
		if kind == .Move {
			started = point_check(&to)
			start, at = to, to
		} else if kind == .End {
			return
		}
	}
}

@(private)
edges_clear :: proc "contextless" (r: ^Raster) {
	if r.first < r.last {
		for &head in r.heads[r.first:r.last] {
			head = -1
		}
	}
	r.edge_count, r.first, r.last, r.is_full = 0, r.height, 0, false
}

@(private)
edge_x :: proc "contextless" (e: ^Edge, y: i32) -> i32 {
	return e.x0 if y <= e.y0 else e.x1 if y >= e.y1 else e.x0 + i32((i64(y - e.y0) * e.slope + 1 << 23) >> 24)
}

// -- Rows --

@(private)
Row :: struct {
	y:          int,
	low:        int, // the first cell of the group. No later one reaches further left
	sum:        i32, // of the cells before `begin`
	begin, end: int, // cells that are not shown yet
	first:      int, // with begin: pixels in Raster.cover that are not shown yet
}

@(private)
piece_before :: proc "contextless" (a, b: ^Piece) -> bool {
	return a.low < b.low
}

@(private)
crossing_before :: proc "contextless" (a, b: ^Crossing) -> bool {
	return a.x0 + a.x1 < b.x0 + b.x1
}

// Shows all edges, and forgets them.
@(private)
raster_show :: proc "contextless" (r: ^Raster) {
	count := 0
	for y in r.first ..< r.last {
		if r.stop != nil && r.work - r.asked >= WORK_STOP {
			r.asked = r.work
			if r.stop(r.user_ptr) {
				r.work = WORK_ALL + 1
			}
		}
		if r.work > WORK_ALL {
			break
		}
		top := i32(y) << 8
		old := count
		for i := r.heads[y]; i >= 0; i = r.edges[i].next {
			r.pieces[count] = {edge = i, down = r.edges[i].down}
			count += 1
		}
		for &p, i in r.pieces[:count] {
			e := &r.edges[p.edge]
			if i < old {
				p.y0, p.x0 = 0, p.x1
			} else {
				p.y0, p.x0 = e.y0 - top, e.x0
			}
			p.y1 = min(e.y1 - top, 256)
			p.x1 = e.x1 if e.y1 <= top + 256 else edge_x(e, top + p.y1)
			p.low, p.high = min(p.x0, p.x1), max(p.x0, p.x1)
		}
		moves := pieces_sort(r.pieces[:count])
		r.work += count + moves >> 2 + 16
		row := Row{y = y}
		winding := i32(0) // left of the group, in 1/256 as an edge may take only a part of the row
		for from := 0; from < count; {
			high := r.pieces[from].high
			until := from + 1
			for ; until < count && r.pieces[until].low <= high; until += 1 {
				high = max(high, r.pieces[until].high)
			}
			group := r.pieces[from:until]
			row.low = int(group[0].low >> 8)
			group_add(r, &row, group, top, winding >> 8)
			for p in group {
				winding += p.down * (p.y1 - p.y0)
			}
			from = until
		}
		row_end(r, &row)
		kept := 0
		for p in r.pieces[:count] {
			if r.edges[p.edge].y1 > top + 256 {
				r.pieces[kept] = p
				kept += 1
			}
		}
		count = kept
	}
	edges_clear(r)
}

// They are nearly in order, as they were in the row above.
@(private)
pieces_sort :: proc "contextless" (pieces: []Piece) -> (moves: int) {
	for i in 1 ..< len(pieces) {
		if pieces[i].low >= pieces[i - 1].low {
			continue
		}
		p := pieces[i]
		at := i
		for ; at > 0 && pieces[at - 1].low > p.low; at -= 1 {
			pieces[at] = pieces[at - 1]
		}
		pieces[at] = p
		moves += i - at
		if moves > 16 * len(pieces) {
			dsa.sort(pieces, piece_before)
			return 2 * moves
		}
	}
	return
}

@(private)
is_inside :: proc "contextless" (rule: Rule, winding: i32) -> bool {
	return winding & 1 != 0 if rule == .Even_Odd else winding != 0
}

// `winding`: left of all of them
@(private)
group_add :: proc "contextless" (r: ^Raster, row: ^Row, group: []Piece, top, winding: i32) {
	if len(group) == 1 {
		p := &group[0]
		one := [1]Crossing{{p.x0, p.x1, p.down}}
		band_add(r, row, one[:], p.y1 - p.y0, winding)
		return
	}
	if len(group) == 2 {
		a, b := &group[0], &group[1]
		if a.y1 <= b.y0 || b.y1 <= a.y0 { // one goes on where the other ends
			one := [1]Crossing{{a.x0, a.x1, a.down}}
			band_add(r, row, one[:], a.y1 - a.y0, winding)
			one = {{b.x0, b.x1, b.down}}
			band_add(r, row, one[:], b.y1 - b.y0, winding)
			return
		}
		if a.y0 == b.y0 && a.y1 == b.y1 {
			if a.x0 > b.x0 || a.x0 == b.x0 && a.x1 > b.x1 {
				a, b = b, a
			}
			if a.x1 <= b.x1 {
				two := [2]Crossing{{a.x0, a.x1, a.down}, {b.x0, b.x1, b.down}}
				band_add(r, row, two[:], a.y1 - a.y0, winding)
				return
			}
		}
	}
	if len(group) > GROUP_MOST || r.work > WORK_MOST {
		group_sample(r, row, group, top, winding, 1 if r.work > WORK_MOST else SAMPLES)
		return
	}

	events: [2 * GROUP_MOST]i32
	count := 0
	for p in group {
		for y in ([2]i32{p.y0, p.y1}) {
			at := count
			for ; at > 0 && events[at - 1] >= y; at -= 1 {}
			if at < count && events[at] == y {
				continue
			}
			copy(events[at + 1:], events[at:count])
			events[at] = y
			count += 1
		}
	}
	y := events[0]
	for next_event := 1; next_event < count; {
		next := events[next_event]
		list: [GROUP_MOST]Crossing
		those: [GROUP_MOST]i32
		used := 0
		for p in group {
			if p.y0 > y || p.y1 < next {
				continue
			}
			e := &r.edges[p.edge]
			c := Crossing{p.x0 if p.y0 == y else edge_x(e, top + y), p.x1 if p.y1 == next else edge_x(e, top + next), p.down}
			at := used
			for ; at > 0 && (list[at - 1].x0 > c.x0 || list[at - 1].x0 == c.x0 && list[at - 1].x1 > c.x1); at -= 1 {
				list[at], those[at] = list[at - 1], those[at - 1]
			}
			list[at], those[at] = c, p.edge
			used += 1
		}
		r.work += len(group)
		// Up to the first place where two of them cross
		cross := next
		for i in 1 ..< used {
			if over := list[i - 1].x1 - list[i].x1; over > 1 {
				before := list[i].x0 - list[i - 1].x0
				cross = min(cross, y + max(i32(i64(next - y) * i64(before) / i64(before + over)), 1))
			}
		}
		if cross < next {
			for &c, i in list[:used] {
				c.x1 = edge_x(&r.edges[those[i]], top + cross)
			}
			next = cross
		} else {
			next_event += 1
		}
		band_add(r, row, list[:used], next - y, winding)
		y = next
	}
}

// As lib:draw/font does it: the order on lines through the middle of each band counts for all of it.
@(private)
group_sample :: proc "contextless" (r: ^Raster, row: ^Row, group: []Piece, top, winding: i32, samples: i32) {
	height := 256 / samples
	for band in 0 ..< samples {
		y := band * height
		count := 0
		for p in group {
			if p.y0 > y + height / 2 || p.y1 <= y + height / 2 {
				continue
			}
			e := &r.edges[p.edge]
			r.crossings[count] = {edge_x(e, top + y), edge_x(e, top + y + height), p.down}
			count += 1
		}
		r.work += len(group) + 4 * count
		if count < 16 {
			dsa.sort_few(r.crossings[:count], crossing_before)
		} else {
			dsa.sort(r.crossings[:count], crossing_before)
		}
		band_add(r, row, r.crossings[:count], height, winding)
	}
}

// Adds the areas beside those edges that are a border. They are in order, and all as high as the band.
@(private)
band_add :: proc "contextless" (r: ^Raster, row: ^Row, list: []Crossing, height, winding: i32) {
	winding := winding
	for c in list {
		before := is_inside(r.target.rule, winding)
		winding += c.down
		if is_inside(r.target.rule, winding) == before {
			continue
		}
		area_add(r, row, min(c.x0, c.x1), max(c.x0, c.x1), -height if before else height)
	}
}

// All that is right of a line from `low` to `high`, `height` of 256 high, is inside from here on.
@(private)
area_add :: proc "contextless" (r: ^Raster, row: ^Row, low, high, height: i32) {
	first, last := int(low >> 8), int(max(high - 1, low) >> 8)
	if row.end == 0 {
		row.begin, row.first = row.low, row.low
	} else if row.low > row.end {
		row_settle(r, row, row.low)
	}
	row.end = max(row.end, last + 2)
	cells := raw_data(r.cells)[first:]
	start := low - i32(first) << 8
	if first == last {
		right := height * (start + high - i32(first) << 8) << 8
		cells[0] += height << 17 - right
		cells[1] += right
		return
	}
	// The height that each cell gets, in 1/2^16 and with 32 bits more
	step := (i64(height) << 40) / i64(high - low)
	done := step * i64(256 - start)
	part := i32(done >> 32)
	right := part * (start + 256)
	cells[0] += part << 9 - right
	carry := right
	so_far := part
	for i in 1 ..< last - first {
		done += step << 8
		part = i32(done >> 32) - so_far
		so_far += part
		cells[i] += carry + part << 8
		carry = part << 8
	}
	part = height << 8 - so_far
	right = part * (high - i32(last) << 8)
	cells[last - first] += carry + part << 9 - right
	cells[last - first + 1] += right
}

// -- Pixels --


@(private)
level_of :: proc "contextless" (sum: i32) -> u8 {
	return u8((clamp(sum >> 9, 0, FULL >> 9) * 255 + 1 << 15) >> 16)
}

// Turns the cells into pixels, and goes on to `next`, up to which all have the same coverage.
@(private)
row_settle :: proc "contextless" (r: ^Raster, row: ^Row, next: int) {
	end := min(row.end, r.target.rect.w)
	sum := row.sum
	for &cell, i in r.cells[row.begin:row.end] {
		sum += cell
		cell = 0
		r.cover[row.begin + i] = level_of(sum)
	}
	row.sum = sum
	level := level_of(sum)
	until := min(next, r.target.rect.w)
	if until - end < RUN_LEAST && level != 0 {
		for &c in r.cover[end:max(until, end)] {
			c = level
		}
	} else {
		if end > row.first {
			run_show(r, row.y, row.first, end, -1)
		}
		if level != 0 {
			run_show(r, row.y, end, until, int(level))
		}
		row.first = until
	}
	row.begin, row.end = until, until
}

@(private)
row_end :: proc "contextless" (r: ^Raster, row: ^Row) {
	if row.end == 0 {
		return
	}
	width := r.target.rect.w
	row_settle(r, row, width)
	if row.first < width {
		run_show(r, row.y, row.first, width, -1)
	}
}

// Pixels of a row, from the corner of the target: with the coverage `level`, or that in Raster.cover if it is
// below 0.
@(private)
run_show :: proc "contextless" (r: ^Raster, y, from, until, level: int) {
	t := &r.target
	r.work += (until - from) >> 3
	x, row, count := t.rect.x + from, t.rect.y + y, until - from
	level := level
	cover := r.cover[from:until]
	if t.clip.has_mask {
		mask := clip_row(&t.clip, x, row, count)
		if level >= 0 {
			for &c, i in cover {
				c = u8(part_of(u32(mask[i]), u32(level)))
			}
			level = -1
		} else {
			for &c, i in cover {
				c = u8(part_of(u32(c), u32(mask[i])))
			}
		}
	} else if level >= 0 && t.emit != nil {
		for &c in cover {
			c = u8(level)
		}
	}
	if t.emit != nil {
		t.emit(t.user_ptr, x, row, cover)
	} else if level >= 0 {
		paint_level(r, t.surface, x, row, count, u32(level), &t.paint)
	} else {
		paint_cover(r, t.surface, x, row, cover, &t.paint)
	}
}