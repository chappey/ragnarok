package svg

import "lib:encoding/xml"
import "lib:math"

/*
The steps of filters that count with more than one pixel, or with none: feTile, feMorphology, feDisplacementMap,
feConvolveMatrix, feTurbulence, feDiffuseLighting and feSpecularLighting. https://www.w3.org/TR/filter-effects-1/
What an element says about its numbers is read again as it is carried out, so that a Step stays small.
*/

@(private = "file")
KERNEL_MOST :: 256 // our choice: numbers in a kernelMatrix. One with more does nothing
@(private = "file")
OCTAVES_MOST :: 16 // our choice: what comes after is smaller than one step of a color

// How far away from a pixel something can be that changes it, in the coordinates of the element
@(private)
step_reach :: proc "contextless" (c: ^Chain, step: ^Step, scale: [2]f64) -> [2]f64 {
	#partial switch step.kind {
	case .Blur:     return 3 * step.blur
	case .Offset:   return {abs(step.by.x), abs(step.by.y)}
	case .Shadow:   return 3 * step.blur + {abs(step.by.x), abs(step.by.y)}
	case .Morph:    return step.by
	case .Displace: return {abs(step.by.x), abs(step.by.y)} / 2
	case .Tile:     return {step.area[2], step.area[3]} + {step.tile[2], step.tile[3]}
	case .Light:    return 2 / scale
	case .Convolve:
		x, y := pair_find(step.attributes, "order", 3)
		return {x, y} / scale
	}
	return 0
}

// One or two numbers, the second one as the first if it is not there
@(private)
pair_find :: proc "contextless" (attributes, name: string, usual: f64) -> (x, y: f64) {
	text, has := xml.attribute(attributes, name)
	if !has {
		return usual, usual
	}
	reader := Reader{text = text}
	ok: bool
	if x, ok = number_next(&reader); !ok {
		return usual, usual
	}
	if y, ok = number_next(&reader); !ok {
		y = x
	}
	if gap_skip(&reader); reader.at < len(text) {
		return usual, usual
	}
	return
}

// The pixels of the area of a step that are there, as left, top, right and bottom
@(private = "file")
Edges :: [4]int

@(private = "file")
edges_of :: proc "contextless" (job: ^Job, area: [4]f64) -> Edges {
	r := area_rect(area, job.m)
	return {clamp(r.x, 0, job.width), clamp(r.y, 0, job.height), clamp(r.x + r.w, 0, job.width), clamp(r.y + r.h, 0, job.height)}
}

// Red, green, blue and alpha from 0 to 1, premultiplied
@(private = "file")
sum_open :: #force_inline proc "contextless" (pixel: u32, is_light: bool) -> [4]f32 {
	t := tint_open(pixel, is_light)
	return {t[0] * t[3], t[1] * t[3], t[2] * t[3], t[3]}
}

// -- feTile: https://www.w3.org/TR/filter-effects-1/#feTileElement --

@(private)
tile_do :: proc "contextless" (r: ^Render, job: ^Job, step: ^Step, from: View, out: []u32) {
	tile, room := area_rect(step.tile, job.m), edges_of(job, step.area)
	for &pixel in out {
		pixel = 0
	}
	if tile.w <= 0 || tile.h <= 0 {
		return
	}
	for y in room[1] ..< room[3] {
		row := tile.y + (y - tile.y) %% tile.h
		if row < 0 || row >= job.height {
			continue
		}
		for x in room[0] ..< room[2] {
			if column := tile.x + (x - tile.x) %% tile.w; column >= 0 && column < job.width {
				out[y * job.width + x] = from.pixels[row * job.width + column] & from.keep
			}
		}
	}
}

// -- feMorphology: https://www.w3.org/TR/filter-effects-1/#feMorphologyElement --

@(private)
morph_do :: proc "contextless" (r: ^Render, job: ^Job, step: ^Step, from: View, out: []u32) {
	charge(r, 16 * job.size)
	for &pixel, i in out {
		pixel = from.pixels[i] & from.keep
	}
	reach := [2]int{int(min(step.by.x * job.scale.x, FAR) + 0.5), int(min(step.by.y * job.scale.y, FAR) + 0.5)}
	grows := step.word == "dilate"
	if reach.x > 0 {
		for y in 0 ..< job.height {
			line_morph(job, out[y * job.width:], job.width, 1, reach.x, grows)
		}
	}
	if reach.y > 0 {
		for x in 0 ..< job.width {
			line_morph(job, out[x:], job.height, job.width, reach.y, grows)
		}
	}
}

// Each pixel becomes the most, or the least, of all that are up to `reach` away. In blocks as long as that all is, what comes
// until a pixel and what comes from it on are known, so two of them say it for any pixel (van Herk).
@(private = "file")
line_morph :: proc "contextless" (job: ^Job, line: []u32, count, step, reach: int, grows: bool) {
	pick :: #force_inline proc "contextless" (a, b: u32, grows: bool) -> (c: u32) {
		for shift := uint(0); shift < 32; shift += 8 {
			p, q := a >> shift & 255, b >> shift & 255
			c |= (max(p, q) if grows else min(p, q)) << shift
		}
		return
	}
	far := min(reach, count, BLUR_PAD)
	wide := 2 * far + 1
	long := count + 2 * far
	until, since := job.lines[0][:long], job.lines[1][:long]
	for i in 0 ..< long {
		since[i] = line[(i - far) * step] if i >= far && i < far + count else 0
		until[i] = since[i] if i % wide == 0 else pick(until[i - 1], since[i], grows)
	}
	for i := long - 2; i >= 0; i -= 1 {
		if (i + 1) % wide != 0 {
			since[i] = pick(since[i], since[i + 1], grows)
		}
	}
	for i in 0 ..< count {
		line[i * step] = pick(since[i], until[i + 2 * far], grows)
	}
}

// -- feDisplacementMap: https://www.w3.org/TR/filter-effects-1/#feDisplacementMapElement --

@(private = "file")
channel_of :: proc "contextless" (attributes, name: string) -> int {
	text, _ := xml.attribute(attributes, name)
	switch text {
	case "R": return 0
	case "G": return 1
	case "B": return 2
	}
	return 3
}

// What could tell a page about colors that it may not know does not move anything.
// https://www.w3.org/TR/filter-effects-1/#fedisplacemnentmap-restrictions
@(private)
displace_do :: proc "contextless" (r: ^Render, job: ^Job, step: ^Step, from, map_: View, out: []u32) {
	charge(r, 8 * job.size)
	x_channel, y_channel := channel_of(step.attributes, "xChannelSelector"), channel_of(step.attributes, "yChannelSelector")
	by := step.by * {job.m.a, job.m.d}
	if is_tainted(job, step.inputs[1]) {
		by = 0
	}
	for y in 0 ..< job.height {
		for x in 0 ..< job.width {
			i := y * job.width + x
			t := tint_open(map_.pixels[i] & map_.keep, step.is_light)
			column := int(math.floor(clamp(f64(x) + 0.5 + by.x * (f64(t[x_channel]) - 0.5), -FAR, FAR)))
			row := int(math.floor(clamp(f64(y) + 0.5 + by.y * (f64(t[y_channel]) - 0.5), -FAR, FAR)))
			out[i] = from.pixels[row * job.width + column] & from.keep if column >= 0 && row >= 0 && column < job.width && row < job.height else 0
		}
	}
}

@(private)
is_tainted :: proc "contextless" (c: ^Chain, input: Input) -> bool {
	return input.from >= 0 && c.steps[input.from].is_tainted
}

// -- feConvolveMatrix: https://www.w3.org/TR/filter-effects-1/#feConvolveMatrixElement --

@(private)
convolve_do :: proc "contextless" (r: ^Render, job: ^Job, step: ^Step, from: View, out: []u32) {
	a := step.attributes
	wide, high := pair_find(a, "order", 3)
	order := [2]int{int(clamp(wide, 0, KERNEL_MOST)), int(clamp(high, 0, KERNEL_MOST))}
	kernel: [KERNEL_MOST]f32
	count := 0
	text, _ := xml.attribute(a, "kernelMatrix")
	reader := Reader{text = text}
	total := f64(0)
	for count <= KERNEL_MOST {
		value := number_next(&reader) or_break
		if count < KERNEL_MOST {
			kernel[count] = f32(value)
		}
		total += value
		count += 1
	}
	gap_skip(&reader)
	target := [2]int{int(number_find(a, "targetX", f64(order.x / 2))), int(number_find(a, "targetY", f64(order.y / 2)))}
	if order.x < 1 || order.y < 1 || count != order.x * order.y || count > KERNEL_MOST || reader.at < len(text) ||
	   target.x < 0 || target.x >= order.x || target.y < 0 || target.y >= order.y { // then it changes nothing
		for &pixel, i in out {
			pixel = from.pixels[i] & from.keep
		}
		return
	}
	divisor := number_find(a, "divisor", 0)
	if divisor == 0 {
		divisor = total if total != 0 else 1
	}
	part, bias := f32(1 / divisor), f32(number_find(a, "bias", 0))
	edge_mode, _ := xml.attribute(a, "edgeMode")
	keeps, _ := xml.attribute(a, "preserveAlpha")
	keeps_alpha := keeps == "true"
	charge(r, 4 * count * job.size)
	e := edges_of(job, step.area)
	size := [2]int{e[2] - e[0], e[3] - e[1]}
	for &pixel in out {
		pixel = 0
	}
	if size.x <= 0 || size.y <= 0 {
		return
	}
	for y in e[1] ..< e[3] {
		if r.work <= 0 {
			return
		}
		for x in e[0] ..< e[2] {
			sum: [4]f32
			for row in 0 ..< order.y {
				for column in 0 ..< order.x {
					weight := kernel[(order.y - 1 - row) * order.x + order.x - 1 - column]
					at := [2]int{x - target.x + column - e[0], y - target.y + row - e[1]}
					if at.x < 0 || at.y < 0 || at.x >= size.x || at.y >= size.y {
						switch edge_mode {
						case "none": continue
						case "wrap": at = {at.x %% size.x, at.y %% size.y}
						case:        at = {clamp(at.x, 0, size.x - 1), clamp(at.y, 0, size.y - 1)}
						}
					}
					one := from.pixels[(at.y + e[1]) * job.width + at.x + e[0]] & from.keep
					sum += (tint_open(one, step.is_light) if keeps_alpha else sum_open(one, step.is_light)) * weight
				}
			}
			i := y * job.width + x
			alpha := f32(from.pixels[i] & from.keep >> 24) / 255
			sum *= part
			if keeps_alpha {
				sum += bias
				sum[3] = alpha
				out[i] = tint_close(sum, step.is_light)
				continue
			}
			sum += bias
			sum[3] = clamp(sum[3], 0, 1)
			out[i] = tint_close(plain_tint(sum, sum[3]), step.is_light)
		}
	}
}

// -- feTurbulence: https://www.w3.org/TR/filter-effects-1/#feTurbulenceElement --

// Two tables in the lines for work: 256 directions for each of four channels, and the order that they are looked up in
@(private = "file")
Noise :: struct {
	ways:  ^[4][256][2]f32,
	order: ^[256]u8,
}

// As the specification has it, down to its generator of random numbers
@(private = "file")
noise_open :: proc "contextless" (job: ^Job, seed: f64) -> (n: Noise) {
	#assert(size_of([4][256][2]f32) <= 2 * BLUR_PAD * size_of(u32))
	n.ways = (^[4][256][2]f32)(raw_data(job.lines[0]))
	n.order = (^[256]u8)(raw_data(job.lines[1]))
	LARGEST :: 2147483647
	next :: proc "contextless" (seed: int) -> int {
		made := 16807 * (seed % 127773) - 2836 * (seed / 127773)
		return made if made > 0 else made + LARGEST
	}
	at := int(clamp(seed, -LARGEST, LARGEST))
	at = -(at % (LARGEST - 1)) + 1 if at <= 0 else min(at, LARGEST - 1)
	for &channel in n.ways {
		for &way, i in channel {
			n.order[i] = u8(i)
			for &value in way {
				at = next(at)
				value = f32(at % 512 - 256) / 256
			}
			if long := math.sqrt(way.x * way.x + way.y * way.y); long > 0 {
				way /= long
			}
		}
	}
	for i := 255; i > 0; i -= 1 {
		at = next(at)
		j := at % 256
		n.order[i], n.order[j] = n.order[j], n.order[i]
	}
	return
}

@(private = "file")
Stitch :: struct {
	size, wrap: [2]int,
}

@(private = "file")
noise_at :: proc "contextless" (n: ^Noise, channel: int, at: [2]f64, stitch: ^Stitch) -> f32 {
	cell := [2]int{int(math.floor(at.x)), int(math.floor(at.y))}
	part := [2]f32{f32(at.x - f64(cell.x)), f32(at.y - f64(cell.y))}
	beyond := cell + 1
	if stitch != nil {
		for i in 0 ..< 2 {
			cell[i] -= stitch.size[i] if cell[i] >= stitch.wrap[i] else 0
			beyond[i] -= stitch.size[i] if beyond[i] >= stitch.wrap[i] else 0
		}
	}
	left, right := int(n.order[cell.x & 255]), int(n.order[beyond.x & 255])
	way :: #force_inline proc "contextless" (n: ^Noise, channel, column, row: int, x, y: f32) -> f32 {
		one := n.ways[channel][n.order[(column + row) & 255]]
		return one.x * x + one.y * y
	}
	smooth := part * part * (3 - 2 * part)
	upper := way(n, channel, left, cell.y & 255, part.x, part.y)
	upper += smooth.x * (way(n, channel, right, cell.y & 255, part.x - 1, part.y) - upper)
	lower := way(n, channel, left, beyond.y & 255, part.x, part.y - 1)
	lower += smooth.x * (way(n, channel, right, beyond.y & 255, part.x - 1, part.y - 1) - lower)
	return upper + smooth.y * (lower - upper)
}

@(private)
noise_do :: proc "contextless" (r: ^Render, job: ^Job, step: ^Step, out: []u32) {
	a := step.attributes
	f: [2]f64
	f.x, f.y = pair_find(a, "baseFrequency", 0)
	for &pixel in out {
		pixel = 0
	}
	kind, _ := xml.attribute(a, "type")
	is_fractal := kind == "fractalNoise"
	if f.x < 0 || f.y < 0 { // these count as 0, where all of the noise is
		f = 0
	}
	octaves := int(clamp(number_find(a, "numOctaves", 1), 0, OCTAVES_MOST))
	n := noise_open(job, number_find(a, "seed", 0))
	if job.m.a == 0 || job.m.d == 0 {
		return
	}
	stitches, _ := xml.attribute(a, "stitchTiles")
	first: Stitch
	is_stitched := stitches == "stitch"
	if is_stitched { // the frequencies are changed a little, so that the area has whole cells
		for i in 0 ..< 2 {
			size := step.area[2 + i]
			if f[i] > 0 && size > 0 {
				low, high := math.floor(size * f[i]) / size, math.ceil(size * f[i]) / size
				f[i] = low if low > 0 && f[i] / low < high / f[i] else high
			}
			first.size[i] = int(min(size * f[i] + 0.5, FAR))
			first.wrap[i] = int(clamp(step.area[i] * f[i], -FAR, FAR)) + first.size[i]
		}
	}
	e := edges_of(job, step.area)
	charge(r, 32 * octaves * max(e[2] - e[0], 0) * max(e[3] - e[1], 0))
	for y in e[1] ..< e[3] {
		if r.work <= 0 {
			return
		}
		for x in e[0] ..< e[2] {
			point := [2]f64{(f64(x) + 0.5 - job.m.e) / job.m.a, (f64(y) + 0.5 - job.m.f) / job.m.d} * f
			sum: [4]f32
			part := f32(1)
			stitch := first
			for _ in 0 ..< octaves {
				for channel in 0 ..< 4 {
					one := noise_at(&n, channel, point, &stitch if is_stitched else nil)
					sum[channel] += (one if is_fractal else abs(one)) * part
				}
				point *= 2
				part /= 2
				stitch = {stitch.size * 2, stitch.wrap * 2}
			}
			if is_fractal {
				sum = (sum + 1) / 2
			}
			out[y * job.width + x] = tint_close(sum, step.is_light)
		}
	}
}

// -- Light: https://www.w3.org/TR/filter-effects-1/#feDiffuseLightingElement --

@(private = "file")
Lamp :: struct {
	kind:     enum u8 {None, Distant, Point, Spot},
	at:       [3]f32, // or the way to it, for Distant
	axis:     [3]f32, // Spot: where it shines
	exponent: f32,
	least:    f32, // Spot: the cosine of the angle that it ends at, or -1
}

@(private = "file")
unit :: proc "contextless" (v: [3]f32) -> [3]f32 {
	long := math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
	return v / long if long > 0 else 0
}

// Reads the first light in an element, for the pixels of the layer.
@(private = "file")
lamp_read :: proc "contextless" (r: ^Render, job: ^Job, step: ^Step) -> (lamp: Lamp) {
	s := xml.Scanner{text = r.d.text, at = step.at}
	for level := 1 if step.at > 0 else 0; level > 0; {
		t := xml.token_next(&s) or_break
		charge(r, USE_WORK)
		#partial switch t.kind {
		case .Close: level -= 1
		case .Open:
			a := t.attributes
			level += 0 if t.is_empty else 1
			switch t.name {
			case "feDistantLight":
				lamp.kind = .Distant
				turn, up := math.radians(number_find(a, "azimuth", 0)), math.radians(number_find(a, "elevation", 0))
				lamp.at = {f32(math.cos(turn) * math.cos(up)), f32(math.sin(turn) * math.cos(up)), f32(math.sin(up))}
				return
			case "fePointLight", "feSpotLight":
				point :: proc "contextless" (job: ^Job, a: string, is_boxed: bool, names: [3]string) -> [3]f32 {
					p := [3]f64{number_find(a, names.x, 0), number_find(a, names.y, 0), number_find(a, names.z, 0)}
					if is_boxed {
						p = {job.box[0] + p.x * job.box[2], job.box[1] + p.y * job.box[3], p.z * math.sqrt((job.box[2] * job.box[2] + job.box[3] * job.box[3]) / 2)}
					}
					return {f32(p.x * job.m.a + job.m.e), f32(p.y * job.m.d + job.m.f), f32(p.z * (job.scale.x + job.scale.y) / 2)}
				}
				lamp.kind, lamp.at, lamp.least = .Point, point(job, a, step.is_boxed, {"x", "y", "z"}), -1
				if t.name == "feSpotLight" {
					lamp.kind = .Spot
					lamp.axis = unit(point(job, a, step.is_boxed, {"pointsAtX", "pointsAtY", "pointsAtZ"}) - lamp.at)
					lamp.exponent = f32(number_find(a, "specularExponent", 1))
					if cone := number_find(a, "limitingConeAngle", 1e9); cone < 1e9 {
						lamp.least = f32(math.cos(math.radians(min(abs(cone), 90))))
					}
				}
				return
			}
		}
	}
	return
}

@(private)
light_do :: proc "contextless" (r: ^Render, job: ^Job, step: ^Step, from: View, out: []u32) {
	a := step.attributes
	for &pixel in out {
		pixel = 0
	}
	lamp := lamp_read(r, job, step)
	if lamp.kind == .None { // it is dark
		return
	}
	charge(r, 32 * job.size)
	is_shine := step.word == "feSpecularLighting"
	high := f32(number_find(a, "surfaceScale", 1)) * f32(job.scale.x + job.scale.y) / 2
	strength := max(f32(number_find(a, "specularConstant" if is_shine else "diffuseConstant", 1)), 0)
	exponent := f32(number_find(a, "specularExponent", 1))
	color := tint_open(step.color | 0xFF000000, step.is_light)
	e := edges_of(job, step.area)
	for y in e[1] ..< e[3] {
		for x in e[0] ..< e[2] {
			// The slope of the surface that the alpha makes. At an edge it is worked out without what is beyond
			height :: #force_inline proc "contextless" (job: ^Job, from: View, x, y: int) -> f32 {
				return f32(from.pixels[y * job.width + x] & from.keep >> 24) / 255
			}
			slope: [2]f32
			left, right := max(x - 1, e[0]), min(x + 1, e[2] - 1)
			top, bottom := max(y - 1, e[1]), min(y + 1, e[3] - 1)
			weights: [2]f32
			for row in top ..= bottom {
				weight := f32(2 if row == y else 1)
				slope.x += weight * (height(job, from, right, row) - height(job, from, left, row))
				weights.x += weight
			}
			for column in left ..= right {
				weight := f32(2 if column == x else 1)
				slope.y += weight * (height(job, from, column, bottom) - height(job, from, column, top))
				weights.y += weight
			}
			slope *= 2 / weights /  {f32(max(right - left, 1)), f32(max(bottom - top, 1))}
			normal := unit({-high * slope.x, -high * slope.y, 1})

			way := lamp.at
			tint := [3]f32{color[0], color[1], color[2]}
			if lamp.kind != .Distant {
				way = unit(lamp.at - {f32(x) + 0.5, f32(y) + 0.5, high * height(job, from, x, y)})
			}
			if lamp.kind == .Spot {
				facing := -(way.x * lamp.axis.x + way.y * lamp.axis.y + way.z * lamp.axis.z)
				tint *= 0 if facing <= 0 || facing < lamp.least else math.pow(facing, lamp.exponent)
			}
			sum: [4]f32
			if is_shine {
				half := unit(way + {0, 0, 1})
				facing := normal.x * half.x + normal.y * half.y + normal.z * half.z
				tint *= strength * math.pow(facing, exponent) if facing > 0 else 0
				sum = {min(tint.x, 1), min(tint.y, 1), min(tint.z, 1), 0}
				sum[3] = max(sum.x, sum.y, sum.z)
				sum = plain_tint(sum, sum[3])
			} else {
				tint *= strength * max(normal.x * way.x + normal.y * way.y + normal.z * way.z, 0)
				sum = {tint.x, tint.y, tint.z, 1}
			}
			out[y * job.width + x] = tint_close(sum, step.is_light)
		}
	}
}
