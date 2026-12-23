#+vet !unused-procedures
package image

/*
Other sizes. A side that shrinks takes the mean of all pixels that each new one covers, with their parts at its
edges; one that grows goes in a straight line from the middle of one pixel to that of the next. Both are a few
neighbors with a weight each, first across and then down. Colors count by their alpha, so that what cannot be
seen has no say.
*/

Weights :: [4]f32 // alpha, red, green and blue

// Makes row `y` of a picture, as 0xAARRGGBB
Row_Source :: #type proc "contextless" (user_ptr: rawptr, y: int, into: []u32)

Scaler :: struct {
	from, to: [2]int, // width and height
	row:      Row_Source,
	user_ptr: rawptr,
	source:   []u32, // a row of the picture
	kept:     [2][]Weights, // rows that are as wide as the new one already
	kept_row: [2]int, // which of the picture. -1: none
	sum:      []Weights,
}

// What scale_begin needs.
scale_bytes :: proc "contextless" (from, to: [2]int) -> int {
	return 3 * to.x * size_of(Weights) + from.x * size_of(u32)
}

// `memory` is aligned like a page. For another picture of the same size, scale_restart is enough.
scale_begin :: proc "contextless" (s: ^Scaler, from, to: [2]int, memory: rawptr, row: Row_Source, user_ptr: rawptr = nil) {
	rows := ([^]Weights)(memory)
	s^ = {from = from, to = to, row = row, user_ptr = user_ptr, sum = rows[2 * to.x:][:to.x]}
	s.kept = {rows[:to.x], rows[to.x:][:to.x]}
	s.source = ([^]u32)(rows[3 * to.x:])[:from.x]
	scale_restart(s)
}

scale_restart :: proc "contextless" (s: ^Scaler) {
	s.kept_row = -1
}

// The neighbors of new pixel `i`: `count` of them from `first` on, and where in units of the old ones it is.
@(private="file")
span :: proc "contextless" (i, from, to: int) -> (first, count: int, low, high: f32) {
	if to >= from {
		middle := max((2 * i + 1) * from - to, 0) // in 1 / (2 to) of a pixel, of the middles
		first = min(middle / (2 * to), from - 1)
		part := f32(middle - first * 2 * to) / f32(2 * to)
		return first, min(2, from - first), part, 0
	}
	first = i * from / to
	end := ((i + 1) * from + to - 1) / to
	return first, end - first, f32(i * from - first * to) / f32(to), f32((i + 1) * from - first * to) / f32(to)
}

// The weight of neighbor `n`; all of them together are 1.
@(private="file")
weight :: proc "contextless" (n, count, from, to: int, low, high: f32) -> f32 {
	if to >= from {
		return 1 if count == 1 else 1 - low if n == 0 else low
	}
	return (min(high, f32(n + 1)) - max(low, f32(n))) * f32(to) / f32(from)
}

// A row of the picture, as wide as the new one.
@(private="file")
row_across :: proc "contextless" (s: ^Scaler, y: int) -> []Weights {
	slot := y & 1
	if s.kept_row[slot] == y {
		return s.kept[slot]
	}
	s.kept_row[slot] = y
	s.row(s.user_ptr, y, s.source)
	for &out, x in s.kept[slot] {
		first, count, low, high := span(x, s.from.x, s.to.x)
		out = 0
		for n in 0 ..< count {
			pixel := s.source[first + n]
			alpha := f32(pixel >> 24)
			color := Weights{255, f32(pixel >> 16 & 255), f32(pixel >> 8 & 255), f32(pixel & 255)}
			out += color * (alpha * weight(n, count, s.from.x, s.to.x, low, high))
		}
	}
	return s.kept[slot]
}

// Row `y` of the new one. They are best asked for in their order.
scale_row :: proc "contextless" (s: ^Scaler, y: int, into: []u32) {
	first, count, low, high := span(y, s.from.y, s.to.y)
	for &sum in s.sum {
		sum = 0
	}
	for n in 0 ..< count {
		part := weight(n, count, s.from.y, s.to.y, low, high)
		for color, x in row_across(s, first + n) {
			s.sum[x] += color * part
		}
	}
	for sum, x in s.sum {
		into[x] = 0
		if alpha := sum[0] / 255; alpha > 0 {
			color := sum / alpha
			into[x] = level(alpha) << 24 | level(color[1]) << 16 | level(color[2]) << 8 | level(color[3])
		}
	}
}

@(private="file")
level :: proc "contextless" (value: f32) -> u32 {
	return u32(clamp(value + 0.5, 0, 255))
}
