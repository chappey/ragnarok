package img

import "lib:ipc"

/*
Other sizes. A side that shrinks takes the mean of all pixels that each new one covers, with their parts at its
edges; one that grows goes in a straight line from the middle of one pixel to that of the next. Both are a few
neighbors with a weight each, first across and then down. Colors count by their alpha, so that what cannot be
seen has no say.
*/

Weights :: [4]f32 // alpha, red, green and blue

g_scale: struct {
	width, height: int,
	source:        []u32, // a row of the picture
	kept:          [2][]Weights, // rows that are as wide as the new one already
	kept_row:      [2]int, // which of the picture. -1: none
	sum:           []Weights,
}

scale_begin :: proc "contextless" (width, height: int) {
	s := &g_scale
	s.width, s.height = width, height
	s.source = ([^]u32)(ipc.memory_new(g_shape.width * size_of(u32)))[:g_shape.width]
	rows := ([^]Weights)(ipc.memory_new(3 * width * size_of(Weights)))
	s.kept = {rows[:width], rows[width:][:width]}
	s.sum = rows[2 * width:][:width]
	s.kept_row = -1
}

// The neighbors of new pixel `i`: `count` of them from `first` on, and where in units of the old ones it is.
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
weight :: proc "contextless" (n, count, from, to: int, low, high: f32) -> f32 {
	if to >= from {
		return 1 if count == 1 else 1 - low if n == 0 else low
	}
	return (min(high, f32(n + 1)) - max(low, f32(n))) * f32(to) / f32(from)
}

// A row of the picture, as wide as the new one.
@(private="file")
row_across :: proc "contextless" (y: int) -> []Weights {
	s := &g_scale
	slot := y & 1
	if s.kept_row[slot] == y {
		return s.kept[slot]
	}
	s.kept_row[slot] = y
	shape_source(y, s.source)
	for &out, x in s.kept[slot] {
		first, count, low, high := span(x, len(s.source), s.width)
		out = 0
		for n in 0 ..< count {
			pixel := s.source[first + n]
			alpha := f32(pixel >> 24)
			color := Weights{255, f32(pixel >> 16 & 255), f32(pixel >> 8 & 255), f32(pixel & 255)}
			out += color * (alpha * weight(n, count, len(s.source), s.width, low, high))
		}
	}
	return s.kept[slot]
}

scale_source :: proc "contextless" (y: int, into: []u32) {
	s := &g_scale
	first, count, low, high := span(y, g_shape.height, s.height)
	for &sum in s.sum {
		sum = 0
	}
	for n in 0 ..< count {
		part := weight(n, count, g_shape.height, s.height, low, high)
		for color, x in row_across(first + n) {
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
