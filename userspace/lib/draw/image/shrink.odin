#+vet !unused-procedures
package image

/*
Makes a picture smaller by a whole number while its rows come, so that not all of it has to be in memory at once: `by` rows
and columns become one, as their average. What is left at the right and at the bottom becomes one more.

	by := shrink_by(size, pixels_most)
	shrink_begin(&s, size, by, into)     `into` with the pixels of shrink_size(size, by)
	shrink_row(&s, y, row)               each one, from the top
*/

SHRUNK_SIDE_MOST :: 1600 // our choice

Shrink :: struct {
	into:   []u32,
	by:     int,
	source: [2]int,
	size:   [2]int,
	sums:   [SHRUNK_SIDE_MOST][3]u32,
}

shrink_size :: proc "contextless" (source: [2]int, by: int) -> [2]int {
	return (source + by - 1) / by
}

// The least that gives a picture with no side longer than SHRUNK_SIDE_MOST, and no more pixels than that.
shrink_by :: proc "contextless" (source: [2]int, pixels_most: int) -> (by: int) {
	for by = 1;; by += 1 {
		if size := shrink_size(source, by); max(size.x, size.y) <= SHRUNK_SIDE_MOST && size.x * size.y <= max(pixels_most, 1) {
			return
		}
	}
}

shrink_begin :: proc "contextless" (s: ^Shrink, source: [2]int, by: int, into: []u32) {
	s^ = {into = into, by = by, source = source, size = shrink_size(source, by)}
}

// `row` is as wide as the source, as 0x00RRGGBB.
shrink_row :: proc "contextless" (s: ^Shrink, y: int, row: []u32) {
	if s.by == 1 {
		copy(s.into[y * s.size.x:], row)
		return
	}
	for pixel, x in row {
		s.sums[x / s.by] += {pixel >> 16 & 0xFF, pixel >> 8 & 0xFF, pixel & 0xFF}
	}
	rows := y % s.by + 1
	if rows < s.by && y + 1 < s.source.y {
		return
	}
	for &sum, x in s.sums[:s.size.x] {
		count := u32(rows * min(s.by, s.source.x - x * s.by))
		sum = (sum + count / 2) / count
		s.into[y / s.by * s.size.x + x] = sum.r << 16 | sum.g << 8 | sum.b
		sum = {}
	}
}
