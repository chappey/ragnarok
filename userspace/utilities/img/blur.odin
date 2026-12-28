package img

import "lib:draw/image"
import "lib:ipc"
import "lib:math"
import "lib:system/utility"

/*
A blur by the bell curve, across each row and then down over the rows, which are kept in a ring. So it needs no
second picture, only 8 bytes for each pixel of those rows. Colors count by their alpha, so that what cannot be seen
has no say, and at the edges the last pixel goes on.
*/

RADIUS      :: 4 // our choice, as are the next ones
RADIUS_MOST :: 100 // some 26 MiB for the widest picture
SHARP_REACH :: 3

g_blur: struct {
	reach:   int, // pixels on each side that count
	weights: [2 * RADIUS_MOST + 1]f32, // which are 1 together
	source:  []u32, // a row, with `reach` more pixels on each side
	rows:    [][4]u16, // `2 reach + 1` of them: red, green and blue by their alpha, and that, in 1/256
	next:    int, // the row of the picture that is not in the ring yet
	sums:    [][4]f32,
}

blur :: proc "contextless" () {
	reach := RADIUS
	if value, given := utility.option("radius"); given {
		reach = option_number("radius", value.text, 1, RADIUS_MOST)
	}
	picture_open()
	blur_begin(reach)
	save(g_shape.width, g_shape.height, blur_source)
}

// What is lost by a small blur, added once more.
sharpen :: proc "contextless" () {
	picture_open()
	blur_begin(SHARP_REACH)
	save(g_shape.width, g_shape.height, proc "contextless" (y: int, into: []u32) {
		@(static) plain: [image.SIDE_MOST]u32
		blur_source(y, into)
		shape_source(y, plain[:])
		for &pixel, x in into {
			sharp := plain[x] & 0xFF000000
			for shift := uint(0); shift < 24; shift += 8 {
				have, soft := int(plain[x] >> shift & 255), int(pixel >> shift & 255)
				sharp |= u32(clamp(2 * have - soft, 0, 255)) << shift
			}
			pixel = sharp
		}
	})
}

blur_begin :: proc "contextless" (reach: int) {
	b := &g_blur
	b.reach = reach
	width, rows := g_shape.width, 2 * reach + 1
	total := f32(0)
	for &weight, i in b.weights[:rows] {
		far := f32(i - reach) * 3 / f32(reach + 1) // the curve is as good as over at three times its deviation
		weight = math.exp(-far * far / 2)
		total += weight
	}
	for &weight in b.weights[:rows] {
		weight /= total
	}
	memory := ipc.memory_new(width * size_of([4]f32) + width * rows * size_of([4]u16) + (width + 2 * reach) * size_of(u32))
	b.sums = ([^][4]f32)(memory)[:width]
	b.rows = ([^][4]u16)(memory[width * size_of([4]f32):])[:width * rows]
	b.source = ([^]u32)(memory[width * size_of([4]f32) + width * rows * size_of([4]u16):])[:width + 2 * reach]
}

// Wants its rows in their order.
blur_source :: proc "contextless" (y: int, into: []u32) {
	b := &g_blur
	width, count := len(into), 2 * b.reach + 1
	for b.next <= min(y + b.reach, g_shape.height - 1) {
		blur_across(b.next, b.rows[b.next % count * width:][:width])
		b.next += 1
	}
	for &sum in b.sums {
		sum = 0
	}
	for weight, i in b.weights[:count] {
		row := clamp(y + i - b.reach, 0, g_shape.height - 1)
		for part, x in b.rows[row % count * width:][:width] {
			b.sums[x] += {f32(part[0]), f32(part[1]), f32(part[2]), f32(part[3])} * weight
		}
	}
	for sum, x in b.sums {
		into[x] = 0
		if alpha := u32(sum[3] / 256 + 0.5); alpha > 0 {
			color := sum * (255 / sum[3])
			into[x] = min(alpha, 255) << 24 | blur_level(color[0]) << 16 | blur_level(color[1]) << 8 | blur_level(color[2])
		}
	}
}

blur_level :: proc "contextless" (value: f32) -> u32 {
	return u32(clamp(value + 0.5, 0, 255))
}

blur_across :: proc "contextless" (y: int, into: [][4]u16) {
	b := &g_blur
	width := len(into)
	shape_source(y, b.source[b.reach:][:width])
	for i in 0 ..< b.reach {
		b.source[i], b.source[b.reach + width + i] = b.source[b.reach], b.source[b.reach + width - 1]
	}
	for &out, x in into {
		sum: [4]f32
		for pixel, i in b.source[x:][:2 * b.reach + 1] {
			alpha := f32(pixel >> 24)
			sum += {f32(pixel >> 16 & 255), f32(pixel >> 8 & 255), f32(pixel & 255), 255} * (alpha * b.weights[i])
		}
		sum = sum * (256.0 / 255) + 0.5
		out = {u16(min(sum[0], 65535)), u16(min(sum[1], 65535)), u16(min(sum[2], 65535)), u16(min(sum[3], 65535))}
	}
}
