package gift

import "base:intrinsics"
import "lib:math"
import "lib:sys"

/*
The picture, and what is done to it without lib:draw/gpu: points of light, a glow around all that is bright, water that shows
what stands above it, and making it as large as the window. An emulator adds whole numbers fast, and 16 bytes at a time
nearly as fast as one, but calls a function for each number with a point. So nothing here has one in a loop.
*/

WIDE_MOST :: 1320 // pixels, our choice: a larger window gets each of them several times
HIGH_MOST :: 760
SMALLER   :: 4 // the glow has that many times fewer pixels in each direction
SMALL_WIDE_MOST :: WIDE_MOST / SMALLER + 4
SMALL_HIGH_MOST :: HIGH_MOST / SMALLER + 2

Bytes :: #simd[16]u8
Four_Pixels :: #simd[4]u32

// A light. A place is in 256ths, so the world of lights reaches 128 to each side.
Point :: struct {
	x, y, z: i16,
	kind:    u8, // its color in a Palette
	big:     u8, // how large it is, in 16ths of the usual
}
#assert(size_of(Point) == 8)

PLACES :: 256
Palette :: [128]u32

Canvas :: struct {
	width, height: int,
	small_width, small_height: int,
	pixels: [^]u32,
	depth:  []i32, // as lib:draw/gpu wants it, with what it knows of each block behind it
}

g_canvas: Canvas
g_scale: f32 // the width of the picture in 640 pixels, by which all that is as large as so many pixels grows
g_small: [SMALL_WIDE_MOST * SMALL_HIGH_MOST]u32 // light that is spread over the picture
g_spare: [SMALL_WIDE_MOST * SMALL_HIGH_MOST]u32
@(private="file")
g_lines: [2][WIDE_MOST + 16]u32
g_near: [4096]u32 // 2^30 / z, for z below 4096
g_far: [4096]u32 // the same for 32 z

FAR_DEPTH :: 1 << 30 // as in lib:draw/gpu

// How points come onto the picture: rows of a matrix with 14 bits behind the point, the first two times the focal length.
View :: struct {
	eye, right, up, ahead: math.Vector3,
	focal:   f32, // pixels
	middle:  [2]f32,
	near, far: f32,
	x, y, z: [4]i64,
	cx, cy:  i64,
	depth_from, depth_by: i64,
}

canvas_open :: proc "contextless" () {
	for i in 1 ..< len(g_near) {
		g_near[i] = u32((1 << 30) / i)
		g_far[i] = u32((1 << 30) / (i * 32 + 16))
	}
	g_near[0], g_far[0] = g_near[1], g_far[1]
}

view_make :: proc "contextless" (eye, target: math.Vector3, roll, focal: f32, middle: [2]f32, near, far: f32) -> (v: View) {
	v.eye, v.focal, v.middle, v.near, v.far = eye, focal, middle, near, far
	v.ahead = math.normalize(target - eye)
	right := math.normalize(math.cross(v.ahead, math.Vector3{0, 1, 0}))
	up := math.cross(right, v.ahead)
	s, c := math.sincos(roll)
	v.right, v.up = right * c + up * s, up * c - right * s
	row :: proc "contextless" (axis, eye: math.Vector3, by: f32) -> (r: [4]i64) {
		ONE :: 1 << 14
		for i in 0 ..< 3 {
			r[i] = i64(axis[i] * by * ONE)
		}
		r[3] = i64(-math.dot(axis, eye) * by * ONE * PLACES)
		return
	}
	v.x, v.y, v.z = row(v.right, eye, focal), row(v.up, eye, -focal), row(v.ahead, eye, 1)
	v.cx, v.cy = i64(middle.x * 65536), i64(middle.y * 65536)
	// As the picture of lib:draw/gpu has it: (far + near) / (far - near) - 2 * far * near / (far - near) / z, in half
	v.depth_from = i64(FAR_DEPTH * (0.5 * (far + near) / (far - near) + 0.5))
	v.depth_by = i64(f64(FAR_DEPTH) * f64(far) * f64(near) / f64(far - near) * PLACES / (1 << 30) * 65536)
	return
}

// Where something is in the picture
view_place :: proc "contextless" (v: ^View, p: math.Vector3) -> (at: [2]f32, away: f32) {
	d := p - v.eye
	away = math.dot(d, v.ahead)
	if away < 0.01 {
		return
	}
	at = {v.middle.x + math.dot(d, v.right) * v.focal / away, v.middle.y - math.dot(d, v.up) * v.focal / away}
	return
}

view_sees :: proc "contextless" (v: ^View, center: math.Vector3, radius: f32) -> bool {
	d := center - v.eye
	away := math.dot(d, v.ahead)
	if away < -radius {
		return false
	}
	x, y := abs(math.dot(d, v.right)) - radius, abs(math.dot(d, v.up)) - radius
	reach := max(away, 0.1) + radius * 0.5
	return x * v.focal < reach * (f32(g_canvas.width) / 2 + 8) && y * v.focal < reach * (f32(g_canvas.height) * 0.75 + 8)
}

@(private="file")
light_add :: #force_inline proc "contextless" (to: ^u32, light: u32) {
	sum := intrinsics.simd_saturating_add(transmute(Bytes)Four_Pixels{to^, 0, 0, 0}, transmute(Bytes)Four_Pixels{light, 0, 0, 0})
	to^ = intrinsics.simd_extract(transmute(Four_Pixels)sum, 0)
}

// Adds lights to the picture, but not where something is in front of them. `large` is the size of one at a distance of 1,
// in pixels: a near one covers several.
points_draw :: #force_no_inline proc "contextless" (v: ^View, points: []Point, palette: ^Palette, large: i64, step := 1, tests := true) {
	width, height := i64(g_canvas.width), i64(g_canvas.height)
	pixels, depths := g_canvas.pixels, raw_data(g_canvas.depth)
	mx, my, mz := v.x, v.y, v.z
	cx, cy := v.cx, v.cy
	depth_from, depth_by := v.depth_from, v.depth_by
	#no_bounds_check for i := 0; i < len(points); i += step {
		p := points[i]
		x, y, z := i64(p.x), i64(p.y), i64(p.z)
		away := (mz[0] * x + mz[1] * y + mz[2] * z + mz[3]) >> 14
		if away < 48 || away >= 1 << 17 {
			continue
		}
		by := i64(g_near[away]) if away < 4096 else i64(g_far[away >> 5])
		sx := (cx + ((mx[0] * x + mx[1] * y + mx[2] * z + mx[3]) >> 14) * by >> 14) >> 16
		sy := (cy + ((my[0] * x + my[1] * y + my[2] * z + my[3]) >> 14) * by >> 14) >> 16
		if u64(sx) >= u64(width) || u64(sy) >= u64(height) {
			continue
		}
		at := sy * width + sx
		if tests && i64(depths[at]) < depth_from - (depth_by * by) >> 16 {
			continue
		}
		light := palette[p.kind & 127]
		size := large * by * i64(p.big) >> 34 // half pixels
		if size < 2 {
			light_add(&pixels[at], light)
			continue
		}
		if size < 3 {
			light_add(&pixels[at], light)
			light = light >> 1 & 0x7F7F7F
			if sx + 1 < width { light_add(&pixels[at + 1], light) }
			if sy + 1 < height { light_add(&pixels[at + width], light) }
			continue
		}
		disc_add(int(sx), int(sy), int(min(size, 24)), light)
	}
}

// A round spot, bright in the middle
disc_add :: proc "contextless" (x, y, size: int, light: u32) {
	r := size / 2 + 1
	r2 := r * r
	r_, g_, b_ := light >> 16 & 255, light >> 8 & 255, light & 255
	#no_bounds_check for dy in max(-r, -y) ..= min(r, g_canvas.height - 1 - y) {
		for dx in max(-r, -x) ..= min(r, g_canvas.width - 1 - x) {
			d := dx * dx + dy * dy
			if d < r2 {
				part := u32((r2 - d) * 256 / r2)
				part = part * part >> 8
				light_add(&g_canvas.pixels[(y + dy) * g_canvas.width + x + dx], (r_ * part >> 8) << 16 | (g_ * part >> 8) << 8 | b_ * part >> 8)
			}
		}
	}
}

words_fill :: proc "contextless" (to: [^]u32, count: int, word: u32) {
	four := Four_Pixels{word, word, word, word}
	i := 0
	#no_bounds_check for ; i + 4 <= count; i += 4 {
		intrinsics.unaligned_store((^Four_Pixels)(to[i:]), four)
	}
	for ; i < count; i += 1 {
		to[i] = word
	}
}

// Everything is far away again.
depth_clear :: proc "contextless" () {
	words_fill(([^]u32)(raw_data(g_canvas.depth)), len(g_canvas.depth), FAR_DEPTH)
}

@(private="file")
load :: #force_inline proc "contextless" (from: [^]u32) -> Bytes {
	return intrinsics.unaligned_load((^Bytes)(from))
}

@(private="file")
store :: #force_inline proc "contextless" (to: [^]u32, bytes: Bytes) {
	intrinsics.unaligned_store((^Bytes)(to), bytes)
}

// The mean of two, a little below it
@(private="file")
mean :: #force_inline proc "contextless" (a, b: Bytes) -> Bytes {
	LOW :: Four_Pixels{0x7F7F7F7F, 0x7F7F7F7F, 0x7F7F7F7F, 0x7F7F7F7F}
	ONE :: #simd[4]u32{1, 1, 1, 1}
	x := intrinsics.simd_shr(transmute(Four_Pixels)a, ONE) & LOW
	y := intrinsics.simd_shr(transmute(Four_Pixels)b, ONE) & LOW
	return transmute(Bytes)(x + y)
}

// -- The glow --

// Takes from the picture what is brighter than `least`, for g_small.
glow_take :: proc "contextless" (least: u8) {
	w, h, sw := g_canvas.width, g_canvas.height, g_canvas.small_width
	limit := Bytes(least)
	#no_bounds_check for y in 0 ..< g_canvas.small_height {
		rows := [4][^]u32{}
		for &row, i in rows {
			row = g_canvas.pixels[min(y * SMALLER + i, h - 1) * w:]
		}
		to := g_small[y * sw:]
		for x in 0 ..< w / SMALLER {
			at := x * SMALLER
			four := mean(mean(load(rows[0][at:]), load(rows[1][at:])), mean(load(rows[2][at:]), load(rows[3][at:])))
			p := transmute(Four_Pixels)intrinsics.simd_saturating_sub(four, limit)
			SHARE :: Four_Pixels{0x3F3F3F3F, 0x3F3F3F3F, 0x3F3F3F3F, 0x3F3F3F3F}
			p = intrinsics.simd_shr(p, #simd[4]u32{2, 2, 2, 2}) & SHARE
			to[x] = intrinsics.simd_reduce_add_ordered(p)
		}
	}
}

// Spreads the light in g_small: each step mixes a pixel with those `reach` away to both sides, then with those above and below.
glow_spread :: proc "contextless" (steps: int) {
	w, h := g_canvas.small_width, g_canvas.small_height
	for step in 0 ..< steps {
		reach := 1 << uint(step)
		#no_bounds_check for y in 0 ..< h {
			from, to := g_small[y * w:], g_spare[y * w:]
			for x := 0; x < w; x += 4 {
				left := load(raw_data(from[x - reach:])) if x >= reach else load(raw_data(from[0:]))
				right := load(raw_data(from[x + reach:])) if x + reach + 4 <= w else load(raw_data(from[w - 4:]))
				store(raw_data(to[x:]), mean(mean(left, right), load(raw_data(from[x:]))))
			}
		}
		#no_bounds_check for y in 0 ..< h {
			above, here, below := g_spare[max(y - reach, 0) * w:], g_spare[y * w:], g_spare[min(y + reach, h - 1) * w:]
			to := g_small[y * w:]
			for x := 0; x < w; x += 4 {
				store(raw_data(to[x:]), mean(mean(load(raw_data(above[x:])), load(raw_data(below[x:]))), load(raw_data(here[x:]))))
			}
		}
	}
}

// Makes a row of g_small four times as wide.
@(private="file")
line_widen :: proc "contextless" (to: ^[WIDE_MOST + 16]u32, y: int) {
	w := g_canvas.small_width
	from := g_small[y * w:]
	LOW :: 0x7F7F7F
	#no_bounds_check for x in 0 ..< g_canvas.width / SMALLER {
		a := from[x]
		b := from[x + 1] if x + 1 < w else a
		half := (a >> 1 & LOW) + (b >> 1 & LOW)
		to[x * 4] = a
		to[x * 4 + 1] = (a >> 1 & LOW) + (half >> 1 & LOW)
		to[x * 4 + 2] = half
		to[x * 4 + 3] = (b >> 1 & LOW) + (half >> 1 & LOW)
	}
}

// Adds g_small to rows of the picture, evened out between its pixels.
glow_add :: proc "contextless" (from_row := 0, end_row := HIGH_MOST) {
	w, last := g_canvas.width, g_canvas.small_height - 1
	end := min(end_row, g_canvas.height)
	made := -1
	above, below := &g_lines[0], &g_lines[1]
	#no_bounds_check for y in from_row ..< end {
		row := y / SMALLER
		if row != made {
			if made == row - 1 && made >= 0 {
				above, below = below, above
			} else {
				line_widen(above, min(row, last))
			}
			line_widen(below, min(row + 1, last))
			made = row
		}
		to := g_canvas.pixels[y * w:]
		part := y % SMALLER
		for x := 0; x < w; x += 4 {
			a := load(raw_data(above[x:]))
			light := a
			if part != 0 {
				b := load(raw_data(below[x:]))
				light = mean(a, b)
				if part == 1 {
					light = mean(light, a)
				} else if part == 3 {
					light = mean(light, b)
				}
			}
			store(to[x:], intrinsics.simd_saturating_add(load(to[x:]), light))
		}
	}
}

// -- Showing it --

SHOWN_MOST :: 4096
@(private="file")
g_columns: [SHOWN_MOST]struct {from: u16, part: u8} // for each column that is shown: which one of the picture, and how many quarters of the next

canvas_scale :: proc "contextless" (width: int) {
	w := g_canvas.width
	for &c, x in g_columns[:min(width, SHOWN_MOST)] {
		at := x * w * 4 / width
		c = {u16(at / 4), u8(at % 4)}
		if at / 4 >= w - 1 {
			c = {u16(w - 1), 0}
		}
	}
}

// Puts the picture on the screen as large as it shall be, evened out. canvas_scale has been called for that width.
canvas_show :: proc "contextless" (to: [^]u32, pitch, left, top, width, height: int) {
	@(static) lines: [2][SHOWN_MOST + 16]u32
	w, h := g_canvas.width, g_canvas.height
	if width == w && height == h {
		for y in 0 ..< h {
			sys.pixels_copy(to[(top + y) * pitch + left:], g_canvas.pixels[y * w:], w)
		}
		return
	}
	widen :: proc "contextless" (to: [^]u32, from: [^]u32, width: int) {
		LOW :: 0x7F7F7F
		#no_bounds_check for c, x in g_columns[:width] {
			a := from[c.from]
			if c.part != 0 {
				b := from[c.from + 1]
				half := (a >> 1 & LOW) + (b >> 1 & LOW)
				a = half if c.part == 2 else (half >> 1 & LOW) + (a >> 1 & LOW) if c.part == 1 else (half >> 1 & LOW) + (b >> 1 & LOW)
			}
			to[x] = a
		}
	}
	above, below := raw_data(lines[0][:]), raw_data(lines[1][:])
	made := -1 // the row of the picture that is above
	#no_bounds_check for y in 0 ..< height {
		at := y * h * 4 / height
		row, part := at / 4, at % 4
		if row != made {
			if row == made + 1 && made >= 0 {
				above, below = below, above
			} else {
				widen(above, g_canvas.pixels[row * w:], width)
			}
			widen(below, g_canvas.pixels[min(row + 1, h - 1) * w:], width)
			made = row
		}
		line := to[(top + y) * pitch + left:]
		if part == 0 {
			sys.pixels_copy(line, above, width)
			continue
		}
		x := 0
		for ; x + 4 <= width; x += 4 {
			a, b := load(above[x:]), load(below[x:])
			half := mean(a, b)
			store(line[x:], half if part == 2 else mean(half, a) if part == 1 else mean(half, b))
		}
		for ; x < width; x += 1 {
			line[x] = above[x]
		}
	}
}
