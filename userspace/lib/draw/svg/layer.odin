package svg

import "lib:draw"
import "lib:draw/font"
import "lib:dsa"
import "lib:encoding/xml"
import "lib:math"

/*
What the steps of a filter do, in pictures of their own: https://www.w3.org/TR/filter-effects-1/
An element with a filter is drawn into a layer, on black and on white so that one knows what can be seen through. Each
step makes a layer out of others, and the last one is painted where the element would be. Layers are 0xAARRGGBB,
premultiplied, by the numbers of sRGB. They have the pixels of the picture unless the element is turned or slanted: then
they are upright in its own coordinates, and are turned as they are painted.
*/

@(private)
LAYER_SIDE  :: 4096 // our choice, like the next ones. What is larger is drawn smaller, and stretched
@(private = "file")
POOL_LEAST  :: 512 * 1024 // pixels
@(private = "file")
POOL_MOST   :: 4 << 20
@(private = "file")
POOL_LAYERS :: 10 // and in between, so many as large as the picture
@(private = "file")
BLUR_MOST   :: 1024 // pixels, for a deviation. A larger one looks nearly the same
@(private)
BLUR_PAD    :: BLUR_MOST + 4 // beside a line: a little more than half a box

// What is measured of an element before it is drawn, in its own coordinates
@(private)
Sizing :: struct {
	is_on:             bool,
	low, high:         [2]f64, // https://www.w3.org/TR/SVG2/coords.html#BoundingBoxes
	ink_low, ink_high: [2]f64, // with strokes
	is_stroked:        bool, // half of each stroke counts for the box too
}

// For the element that a layer is of: it is drawn without what comes after its filter
@(private)
Bare :: struct {
	m:    draw.Mat2D,
	clip: draw.Clip,
}

// Where an isolated group begins. https://www.w3.org/TR/compositing-1/#isolatedgroups
@(private)
Group :: struct {
	at, level, uses: int, // level 0: there is none
}

// The one that is painted
@(private)
Layer :: struct {
	pixels:        []u32,
	width, height: int,
	back:          draw.Mat2D, // from the pixels of the picture
	is_flat:       bool, // that only moves by whole pixels
}

// All about one filter while it is carried out
@(private)
Job :: struct {
	using chain:         ^Chain,
	own:                 ^State, // of the element
	level, at, uses:     int,
	used:                ^Used,
	pixels:              []u32, // of all slots
	lines:               [2][]u32, // as long as the longer side, with room beside it
	masks:               []u8,
	width, height, size: int,
	m:                   draw.Mat2D, // from the element to the layer
	scale:               [2]f64,
	is_wide:             bool, // areas cover all pixels that they touch: see Layer_Ask
}

// A layer as a step sees it
@(private)
View :: struct {
	pixels: []u32,
	keep:   u32, // bits
}

@(private)
pool_bytes :: proc "contextless" (d: ^Drawing, width, height: int) -> int {
	return clamp(POOL_LAYERS * width * height, POOL_LEAST, POOL_MOST) * size_of(u32) if d.has_filters else 0
}

// -- Boxes --

@(private = "file")
box_find :: proc "contextless" (r: ^Render, job: ^Job) {
	z := &r.sizing
	z^ = {is_on = true, low = 1e300, high = -1e300, ink_low = 1e300, ink_high = -1e300}
	bare := Bare{m = draw.MAT2D_ONE}
	tree_draw(r, job.at, job.level, job.uses, job.used, &bare)
	z.is_on = false
	box :: proc "contextless" (low, high: [2]f64) -> [4]f64 {
		return {low.x, low.y, high.x - low.x, high.y - low.y} if low.x <= high.x && low.y <= high.y else {}
	}
	job.box, job.ink = box(z.low, z.high), box(z.ink_low, z.ink_high)
}

// The box around an element in its own coordinates, for its own transform. https://www.w3.org/TR/css-transforms-1/#transform-box
@(private)
own_box :: proc "contextless" (r: ^Render, s: ^State, t: ^xml.Token, level, at, uses: int, used: ^Used, stroked: bool) -> [4]f64 {
	own, around, view := s^, r.sizing, r.view
	z := &r.sizing
	z^ = {is_on = true, low = 1e300, high = -1e300, ink_low = 1e300, ink_high = -1e300}
	is_group := t.name == "g" || t.name == "use" || t.name == "a" || t.name == "svg"
	z.is_stroked = stroked && is_group
	bare := Bare{m = draw.MAT2D_ONE}
	tree_draw(r, at, level, uses, used, &bare)
	low, high := z.low, z.high
	if stroked && own.stroke.kind != .None && !is_group {
		low, high = low - own.line.width / 2, high + own.line.width / 2
	}
	s^, r.sizing, r.view = own, around, view
	return {low.x, low.y, high.x - low.x, high.y - low.y} if low.x <= high.x && low.y <= high.y else {}
}

// Instead of painting the shape in r.path
@(private)
sizing_add :: proc "contextless" (r: ^Render, s: ^State) {
	p, z := &r.path, &r.sizing
	for &q in p.points[:p.point_count] {
		q = draw.mat2d_point(s.m, q)
	}
	charge(r, p.point_count)
	box := path_box(p)
	low, high := box.xy, box.xy + box.zw
	if !r.text.has_box { // else its letters count as whole cells
		if z.is_stroked && s.stroke.kind != .None {
			half := s.line.width * draw.mat2d_size(s.m) / 2
			low, high = low - half, high + half
		}
		z.low, z.high = {min(z.low.x, low.x), min(z.low.y, low.y)}, {max(z.high.x, high.x), max(z.high.y, high.y)}
	}
	reach := f64(0)
	if s.stroke.kind != .None {
		reach = stroke_reach(s)
	} else if s.fill.kind == .None {
		return
	}
	z.ink_low = {min(z.ink_low.x, low.x - reach), min(z.ink_low.y, low.y - reach)}
	z.ink_high = {max(z.ink_high.x, high.x + reach), max(z.ink_high.y, high.y + reach)}
}

// The cell of a letter whose place is `pen`
@(private)
sizing_cell :: proc "contextless" (r: ^Render, s: ^State, f: ^font.Font, pen: [2]f64, size, step: f64) {
	z := &r.sizing
	for i in 0 ..< 4 {
		q := pen + {step if i & 1 == 1 else 0, f64(f.descent) * size if i & 2 == 2 else -f64(f.ascent) * size}
		q = draw.mat2d_point(s.m, q)
		z.low, z.high = {min(z.low.x, q.x), min(z.low.y, q.y)}, {max(z.high.x, q.x), max(z.high.y, q.y)}
	}
}

@(private = "file")
corners_of :: proc "contextless" (area: [4]f64, m: draw.Mat2D) -> (low, high: [2]f64) {
	low, high = 1e300, -1e300
	for i in 0 ..< 4 {
		q := draw.mat2d_point(m, {area[0] + (area[2] if i & 1 == 1 else 0), area[1] + (area[3] if i & 2 == 2 else 0)})
		low, high = {min(low.x, q.x), min(low.y, q.y)}, {max(high.x, q.x), max(high.y, q.y)}
	}
	return
}

@(private = "file")
rect_between :: proc "contextless" (low, high: [2]f64) -> draw.Rect {
	x, y := int(math.floor(clamp(low.x, -FAR, FAR))), int(math.floor(clamp(low.y, -FAR, FAR)))
	return {x, y, max(int(math.ceil(clamp(high.x, -FAR, FAR))) - x, 0), max(int(math.ceil(clamp(high.y, -FAR, FAR))) - y, 0)}
}

// To the nearest whole pixels, but at least one
@(private)
area_rect :: proc "contextless" (area: [4]f64, job: ^Job) -> draw.Rect {
	low, high := corners_of(area, job.m)
	if job.is_wide {
		return rect_between(low + 1e-3, high - 1e-3)
	}
	if high.x - low.x >= 1 {
		low.x, high.x = math.floor(low.x + 0.5), math.floor(high.x + 0.5)
	}
	if high.y - low.y >= 1 {
		low.y, high.y = math.floor(low.y + 0.5), math.floor(high.y + 0.5)
	}
	return rect_between(low, high)
}

// -- Filters --

// Draws an element that has a filter, with all that is in it. False if it is to be drawn as if it had none.
@(private)
filter_draw :: proc "contextless" (r: ^Render, level, at, uses: int, used: ^Used) -> (done: bool) {
	s := &r.states[level]
	own, until := s^, r.until
	temp := dsa.arena_temp_begin(&r.pool)
	defer {
		dsa.arena_temp_end(temp)
		s^ = own
		r.until = until
	}
	chain := (^Chain)(raw_data(dsa.arena_push(&r.pool, size_of(Chain), 16)))
	if chain == nil || r.filters == FILTERS_MOST {
		return false
	}
	r.until = 0
	job := Job{chain = chain, level = level, at = at, uses = uses, used = used}
	if box_find(r, &job); r.sizing.low.x > r.sizing.high.x && is_shape(r, at) { // https://www.w3.org/TR/SVG2/geometry.html#Sizing
		return true
	}
	s^ = own // what follows needs none of what was in there
	job.own = &own
	switch chain_read(r, &own, chain) {
	case .Without: return false
	case .Nothing: return true
	case .Filter:
	}

	// What comes after the filter: https://www.w3.org/TR/filter-effects-1/#placement
	draw.path_clear(&r.path)
	draw.path_rect(&r.path, job.box[0], job.box[1], job.box[2], job.box[3])
	after := own
	clip_apply(r, &after, &r.path if job.box[2] > 0 && job.box[3] > 0 else nil)
	shape_cut(r, &after, job.box, job.box)
	opacity := u8(clamp(own.opacity, 0, 1) * 255 + 0.5)
	if draw.is_empty(after.clip.rect) || opacity == 0 {
		return true
	}
	layer := Layer{is_flat = own.m.b == 0 && own.m.c == 0, back = draw.MAT2D_ONE}
	job.m, job.scale = own.m, {abs(own.m.a), abs(own.m.d)}
	if !layer.is_flat {
		job.scale = {math.sqrt(own.m.a * own.m.a + own.m.b * own.m.b), math.sqrt(own.m.c * own.m.c + own.m.d * own.m.d)}
		job.m = draw.mat2d_scale(job.scale.x, job.scale.y)
		inverse, ok := draw.mat2d_invert(own.m)
		if !ok {
			return true
		}
		layer.back = draw.mat2d_concat(inverse, job.m)
	}
	if !(job.scale.x > 1e-9 && job.scale.y > 1e-9) {
		return true
	}
	rect := layer_rect(&job, after.clip.rect, layer.back)
	need := slots_settle(chain, r.d.has_clips)
	if draw.is_empty(rect) || r.work <= 0 {
		return true
	}

	// One that is too large is drawn smaller. Its sides are rounded up, so that can take more than one try.
	SHRINKS_MOST :: 16 // our choice
	room := (len(r.pool.memory) - r.pool.used) / size_of(u32) - 2 * (LAYER_SIDE + 2 * BLUR_PAD) - 64
	width, height := min(r.raster.width, LAYER_SIDE), min(r.raster.height, LAYER_SIDE)
	for tries := 0; rect.w > width || rect.h > height || need * rect.w * rect.h > room; tries += 1 {
		if tries == SHRINKS_MOST || room <= 0 {
			r.is_cut = true
			return true
		}
		part := min(f64(width) / f64(rect.w), f64(height) / f64(rect.h), 1)
		part = min(part, math.sqrt(f64(room) / (f64(need) * f64(rect.w) * f64(rect.h)))) * 0.95
		less := draw.mat2d_scale(part, part)
		job.m, layer.back = draw.mat2d_concat(job.m, less), draw.mat2d_concat(layer.back, less)
		job.scale *= part
		layer.is_flat = false
		rect = rect_between(corners_of({f64(rect.x), f64(rect.y), f64(rect.w), f64(rect.h)}, less))
	}
	corner := draw.mat2d_translate(-f64(rect.x), -f64(rect.y))
	job.m, layer.back = draw.mat2d_concat(job.m, corner), draw.mat2d_concat(layer.back, corner)
	job.width, job.height, job.size = rect.w, rect.h, rect.w * rect.h

	pixels := dsa.arena_reserve(&r.pool, need * job.size * size_of(u32), 16)
	long := max(rect.w, rect.h) + 2 * BLUR_PAD
	lines := dsa.arena_reserve(&r.pool, 2 * long * size_of(u32), 16)
	if pixels == nil || lines == nil {
		return true
	}
	job.pixels = ([^]u32)(raw_data(pixels))[:need * job.size]
	job.lines = {([^]u32)(raw_data(lines))[:long], ([^]u32)(raw_data(lines))[long:][:long]}
	if r.d.has_clips {
		job.masks = pixels[2 * job.size * size_of(u32):][:CLIPS_MOST * job.size]
	}
	r.filters += 1
	defer r.filters -= 1
	if source_needed(chain) {
		layer_draw(r, &job, slot(&job, 0), nil)
	}
	for &step in chain.steps[:chain.count] {
		if r.work <= 0 {
			return true
		}
		step_do(r, &job, &step)
	}

	layer.pixels, layer.width, layer.height = slot(&job, chain.steps[chain.count - 1].slot), rect.w, rect.h
	r.layer = layer
	p, m := &r.path, draw.MAT2D_ONE
	draw.path_clear(p)
	draw.path_rect(p, 0, 0, f64(rect.w), f64(rect.h))
	m, _ = draw.mat2d_invert(layer.back)
	paint := draw.Paint{alpha = opacity, shade = layer_shade, user_ptr = &r.layer}
	draw.path_fill(&r.raster, r.to, &after.clip, p, m, .Non_Zero, &paint)
	seen := after.clip.rect
	charge(r, r.raster.work + 4 * min(seen.w * seen.h, 2 * job.size))
	return true
}

// Whether the element there is one that is not drawn at all if it has no size
@(private = "file")
is_shape :: proc "contextless" (r: ^Render, at: int) -> bool {
	s := xml.Scanner{text = r.d.text, at = at}
	t, _ := xml.token_next(&s)
	switch t.name {
	case "rect", "circle", "ellipse", "line", "path", "polygon", "polyline", "image": return true
	}
	return false
}

// The pixels that a layer has to have for what is seen through `clip`
@(private)
layer_rect :: proc "contextless" (job: ^Job, clip: draw.Rect, back: draw.Mat2D) -> draw.Rect {
	reach: [2]f64
	for &step in job.steps[:job.count] {
		reach += step_reach(job.chain, &step, job.scale)
	}
	reach = reach * job.scale + 2 * f64(job.count)
	low, high := corners_of({f64(clip.x), f64(clip.y), f64(clip.w), f64(clip.h)}, back)
	seen := rect_between(low - reach, high + reach)
	if job.functions == 0 && job.filters == 1 {
		return draw.intersect(seen, area_rect(job.region, job))
	}
	// Nothing is painted but from the element on, and in the regions
	low, high = 1e300, -1e300
	if job.ink[2] > 0 || job.ink[3] > 0 {
		low, high = corners_of(job.ink, job.m)
	}
	if job.filters > 0 {
		from, until := corners_of({job.low.x, job.low.y, job.high.x - job.low.x, job.high.y - job.low.y}, job.m)
		low, high = {min(low.x, from.x), min(low.y, from.y)}, {max(high.x, until.x), max(high.y, until.y)}
	}
	return draw.intersect(seen, rect_between(low - reach, high + reach)) if low.x <= high.x else {}
}

// Finds out how long each layer is needed, and gives it a place. Returns how many there are: the first is the element
// itself, then comes one for work, and one for the masks of clips.
@(private)
slots_settle :: proc "contextless" (c: ^Chain, has_clips: bool) -> (count: int) {
	first := 3 if has_clips else 2
	busy: [STEPS_MOST]int // the last step that needs what is there
	for &one in busy {
		one = -1
	}
	for &step, i in c.steps[:c.count] {
		for input in step.inputs {
			if input.from >= 0 {
				c.steps[input.from].last = i
			}
		}
	}
	c.steps[c.count - 1].last = c.count
	count = first
	for &step, i in c.steps[:c.count] {
		at := 0
		for busy[at] >= i {
			at += 1
		}
		busy[at] = step.last
		step.slot = first + at
		count = max(count, step.slot + 1)
	}
	return
}

@(private = "file")
source_needed :: proc "contextless" (c: ^Chain) -> bool {
	for &step in c.steps[:c.count] {
		if step.inputs[0].from == SOURCE || step.inputs[1].from == SOURCE {
			return true
		}
	}
	return false
}

@(private)
slot :: proc "contextless" (job: ^Job, at: int) -> []u32 {
	return job.pixels[at * job.size:][:job.size]
}

@(private = "file")
view_of :: proc "contextless" (job: ^Job, input: Input) -> View {
	keep := u32(0xFF000000 if input.alpha_only else 0xFFFFFFFF)
	switch input.from {
	case NOTHING: return {slot(job, 0), 0}
	case SOURCE:  return {slot(job, 0), keep}
	}
	return {slot(job, job.steps[input.from].slot), keep}
}

// Draws into a layer: the element itself, or what a step shows.
@(private = "file")
layer_draw :: proc "contextless" (r: ^Render, job: ^Job, out: []u32, step: ^Step) {
	to, white := r.to, slot(job, 1)
	area := draw.Rect{0, 0, job.width, job.height}
	bare := Bare{m = job.m, clip = draw.clip_open(area, job.masks)}
	s := &r.states[job.level]
	charge(r, 4 * job.size)
	for i in 0 ..< job.size {
		out[i], white[i] = 0, 0xFFFFFF
	}
	for ground in ([2][]u32{out, white}) {
		r.to = draw.surface(raw_data(ground), job.width, job.width, job.height)
		switch {
		case step == nil: tree_draw(r, job.at, job.level, job.uses, job.used, &bare)
		case step.kind == .Image: // it stands in the corner of its area, as resvg and the older browsers have it
			used: Used
			s^ = state_first(r.d, draw.mat2d_concat(draw.mat2d_translate(step.by.x, step.by.y), job.m), area, job.masks)
			tree_draw(r, step.at, job.level + 1, job.uses + 1, &used)
		case step.kind == .Paint:
			s^ = job.own^
			s.m, s.clip, s.opacity = bare.m, bare.clip, 1
			if step.word == "StrokePaint" {
				s.fill, s.fill_opacity = s.stroke, s.stroke_opacity
			}
			s.stroke = {}
			draw.path_clear(&r.path)
			draw.path_rect(&r.path, step.area[0], step.area[1], step.area[2], step.area[3])
			shape_paint(r, s)
		case step.kind == .Back: // the group around it once more, up to here
			group := job.own.group
			inverse, ok := draw.mat2d_invert(job.own.m)
			if group.level == 0 || !ok {
				break
			}
			s^ = r.states[group.level - 1]
			s.m = draw.mat2d_concat(s.m, draw.mat2d_concat(inverse, job.m))
			s.clip, s.opacity = bare.clip, 1
			r.until, r.depth = job.at + 1, job.uses
			tree_draw(r, group.at, job.level + 1, group.uses, nil)
			r.until, r.is_done = 0, false
		}
	}
	r.to = to
	layer_join(out, white)
}

// Leaves in `black` what was drawn on black and on white, as 0xAARRGGBB and premultiplied.
layer_join :: proc "contextless" (black, white: []u32) {
	for &pixel, i in black {
		alpha := 255 // the largest of three, as each of them is rounded
		for shift := uint(0); shift < 24; shift += 8 {
			alpha = min(alpha, 255 - clamp(int(white[i] >> shift & 0xFF) - int(pixel >> shift & 0xFF), 0, 255))
		}
		mixed := u32(alpha) << 24
		for shift := uint(0); shift < 24; shift += 8 {
			mixed |= min(pixel >> shift & 0xFF, u32(alpha)) << shift
		}
		pixel = mixed
	}
}

// Gives the colors of r.layer, not premultiplied.
@(private = "file")
layer_shade :: proc "contextless" (user_ptr: rawptr, x, y: int, colors: []u32) {
	layer := (^Layer)(user_ptr)
	p := draw.mat2d_point(layer.back, {f64(x) + 0.5, f64(y) + 0.5})
	step := [2]f64{layer.back.a, layer.back.b}
	if layer.is_flat {
		row := clamp(int(math.floor(p.y)), 0, layer.height - 1) * layer.width
		left := int(math.floor(p.x))
		for &color, i in colors {
			color = plain_of(layer.pixels[row + clamp(left + i, 0, layer.width - 1)])
		}
		return
	}
	size := [2]f64{f64(layer.width - 1), f64(layer.height - 1)}
	p -= 0.5
	for &color in colors {
		q := [2]f64{clamp(p.x, 0, size.x), clamp(p.y, 0, size.y)}
		p += step
		left, top := int(q.x), int(q.y)
		right, bottom := min(left + 1, layer.width - 1), min(top + 1, layer.height - 1)
		part := [2]f32{f32(q.x - f64(left)), f32(q.y - f64(top))}
		a, b := parts_of(layer.pixels[top * layer.width + left]), parts_of(layer.pixels[top * layer.width + right])
		c, d := parts_of(layer.pixels[bottom * layer.width + left]), parts_of(layer.pixels[bottom * layer.width + right])
		upper, lower := a + (b - a) * part.x, c + (d - c) * part.x
		sum := upper + (lower - upper) * part.y + 0.5
		color = plain_of(u32(sum[3]) << 24 | u32(sum[0]) << 16 | u32(sum[1]) << 8 | u32(sum[2]))
	}
}

@(private = "file")
parts_of :: #force_inline proc "contextless" (pixel: u32) -> [4]f32 {
	return {f32(pixel >> 16 & 0xFF), f32(pixel >> 8 & 0xFF), f32(pixel & 0xFF), f32(pixel >> 24)}
}

// The same color, not premultiplied
@(private = "file")
plain_of :: #force_inline proc "contextless" (pixel: u32) -> u32 {
	a := pixel >> 24
	if a == 0 || a == 255 {
		return pixel
	}
	red := min(((pixel >> 16 & 0xFF) * 255 + a / 2) / a, 255)
	green := min(((pixel >> 8 & 0xFF) * 255 + a / 2) / a, 255)
	blue := min(((pixel & 0xFF) * 255 + a / 2) / a, 255)
	return a << 24 | red << 16 | green << 8 | blue
}

// -- Steps --

// What a step counts with: red, green, blue and alpha from 0 to 1, not premultiplied, by their numbers or their light
@(private)
tint_open :: proc "contextless" (pixel: u32, is_light: bool) -> [4]f32 {
	if pixel >> 24 == 0 {
		return 0
	}
	plain := plain_of(pixel)
	if !is_light {
		return parts_of(plain) / 255
	}
	light := [3]u32{draw.light_of(u8(plain >> 16)), draw.light_of(u8(plain >> 8)), draw.light_of(u8(plain))}
	return {f32(light[0]) / 65535, f32(light[1]) / 65535, f32(light[2]) / 65535, f32(plain >> 24) / 255}
}

@(private)
tint_close :: proc "contextless" (tint: [4]f32, is_light: bool) -> u32 {
	a := u32(clamp(tint[3], 0, 1) * 255 + 0.5)
	pixel := a << 24
	for i in 0 ..< (3 if a > 0 else 0) {
		value := clamp(tint[i], 0, 1)
		number := u32(draw.number_of(u32(value * 65535 + 0.5))) if is_light else u32(value * 255 + 0.5)
		pixel |= (number * a + 127) / 255 << uint(16 - 8 * i)
	}
	return pixel
}

@(private)
step_do :: proc "contextless" (r: ^Render, job: ^Job, step: ^Step) {
	out := slot(job, step.slot)
	a, b := view_of(job, step.inputs[0]), view_of(job, step.inputs[1])
	charge(r, 4 * job.size)
	by := [2]int{int(math.floor(clamp(step.by.x * job.m.a, -FAR, FAR) + 0.5)), int(math.floor(clamp(step.by.y * job.m.d, -FAR, FAR) + 0.5))}
	switch step.kind {
	case .Empty:
		for &pixel in out {
			pixel = 0
		}
	case .Flood:
		pixel := tint_close(parts_of(step.color) / 255, false)
		for &one in out {
			one = pixel
		}
	case .Image, .Back, .Paint: layer_draw(r, job, out, step)
	case .Offset:
		for &pixel, i in out {
			pixel = moved(job, a, i, by)
		}
	case .Blur:
		charge(r, 24 * job.size)
		blur_do(job, a, out, step.blur * job.scale, step.is_light)
	case .Shadow:
		charge(r, 24 * job.size)
		cover := slot(job, 1)
		for &one, i in cover {
			one = moved(job, a, i, by) >> 24 * 257
		}
		spread(job, cover, step.blur * job.scale)
		color := tint_open(step.color | 0xFF000000, step.is_light)
		alpha := f32(step.color >> 24) / 255
		for &pixel, i in out {
			color[3] = f32(cover[i]) / 65535 * alpha
			pixel = over(a.pixels[i] & a.keep, color, step.is_light)
		}
	case .Matrix:
		n := &step.numbers
		for &pixel, i in out {
			// Many neighbors are the same
			if from := a.pixels[i] & a.keep; i > 0 && from == a.pixels[i - 1] & a.keep {
				pixel = out[i - 1]
			} else {
				t := tint_open(from, step.is_light)
				made: [4]f32
				for row in 0 ..< 4 {
					made[row] = n[row * 5] * t[0] + n[row * 5 + 1] * t[1] + n[row * 5 + 2] * t[2] + n[row * 5 + 3] * t[3] + n[row * 5 + 4]
				}
				pixel = tint_close(made, step.is_light)
			}
		}
	case .Transfer: transfer_do(r, job, step, a, out)
	case .Tile:     tile_do(r, job, step, a, out)
	case .Morph:    morph_do(r, job, step, a, out)
	case .Displace: displace_do(r, job, step, a, b, out)
	case .Convolve: convolve_do(r, job, step, a, out)
	case .Noise:    noise_do(r, job, step, out)
	case .Light:    light_do(r, job, step, a, out)
	case .Blend:
		for &pixel, i in out {
			pixel = blend_two(a.pixels[i] & a.keep, b.pixels[i] & b.keep, step.word, step.is_light)
		}
	case .Composite:
		for &pixel, i in out {
			pixel = composite_two(a.pixels[i] & a.keep, b.pixels[i] & b.keep, step)
		}
	}
	if step.is_everywhere {
		return
	}
	area := area_rect(step.area, job)
	for y in 0 ..< job.height {
		row := out[y * job.width:][:job.width]
		left, right := clamp(area.x, 0, job.width), clamp(area.x + area.w, 0, job.width)
		if y < area.y || y >= area.y + area.h {
			left, right = 0, 0
		}
		for &pixel in row[:left] {
			pixel = 0
		}
		for &pixel in row[right:] {
			pixel = 0
		}
	}
}

// What is at the pixel `i` once all was moved
@(private = "file")
moved :: #force_inline proc "contextless" (job: ^Job, from: View, i: int, by: [2]int) -> u32 {
	x, y := i % job.width - by.x, i / job.width - by.y
	return from.pixels[y * job.width + x] & from.keep if x >= 0 && y >= 0 && x < job.width && y < job.height else 0
}

@(private = "file")
over :: proc "contextless" (upper: u32, lower: [4]f32, is_light: bool) -> u32 {
	if upper >> 24 == 255 {
		return upper
	}
	t := tint_open(upper, is_light)
	left := lower[3] * (1 - t[3])
	return tint_close(plain_tint(t * t[3] + lower * left, t[3] + left), is_light)
}

// From a sum of premultiplied colors
@(private)
plain_tint :: #force_inline proc "contextless" (sum: [4]f32, alpha: f32) -> [4]f32 {
	if alpha <= 0 {
		return 0
	}
	return {sum[0] / alpha, sum[1] / alpha, sum[2] / alpha, alpha}
}

// https://www.w3.org/TR/filter-effects-1/#feCompositeElement
@(private = "file")
composite_two :: proc "contextless" (upper, lower: u32, step: ^Step) -> u32 {
	a, b := upper >> 24, lower >> 24
	switch step.word {
	case "in":
		if a == 0 || b == 255 { return upper if a > 0 else 0 }
		if b == 0 { return 0 }
	case "out":
		if a == 0 || b == 0 { return upper }
		if b == 255 { return 0 }
	case "atop", "xor", "lighter", "arithmetic":
	case:
		if a == 255 || b == 0 { return upper }
		if a == 0 { return lower }
	}
	p, q := tint_open(upper, step.is_light), tint_open(lower, step.is_light)
	part, other := p[3], q[3]
	p, q = p * part, q * other
	p[3], q[3] = part, other
	sum: [4]f32
	switch step.word {
	case "in":      sum = p * other
	case "out":     sum = p * (1 - other)
	case "atop":    sum = p * other + q * (1 - part)
	case "xor":     sum = p * (1 - other) + q * (1 - part)
	case "lighter": sum = p + q
	case "arithmetic":
		n := &step.numbers
		sum = p * q * n[0] + p * n[1] + q * n[2] + n[3]
	case: sum = p + q * (1 - part)
	}
	return tint_close(plain_tint(sum, clamp(sum[3], 0, 1)), step.is_light)
}

// https://www.w3.org/TR/compositing-1/#blending. The four modes that mix whole colors count as `normal`.
@(private = "file")
blend_two :: proc "contextless" (upper, lower: u32, mode: string, is_light: bool) -> u32 {
	if upper >> 24 == 0 {
		return lower
	}
	if lower >> 24 == 0 {
		return upper
	}
	t, g := tint_open(upper, is_light), tint_open(lower, is_light)
	hard :: proc "contextless" (s, b: f32) -> f32 {
		return 2 * s * b if s <= 0.5 else b + (2 * s - 1) - b * (2 * s - 1)
	}
	sum: [4]f32
	for i in 0 ..< 3 {
		s, b := t[i], g[i]
		mixed := s
		switch mode {
		case "multiply":   mixed = s * b
		case "screen":     mixed = s + b - s * b
		case "darken":     mixed = min(s, b)
		case "lighten":    mixed = max(s, b)
		case "overlay":    mixed = hard(b, s)
		case "hard-light": mixed = hard(s, b)
		case "color-dodge": mixed = 0 if b <= 0 else 1 if s >= 1 else min(b / (1 - s), 1)
		case "color-burn":  mixed = 1 if b >= 1 else 0 if s <= 0 else 1 - min((1 - b) / s, 1)
		case "difference": mixed = abs(s - b)
		case "exclusion":  mixed = s + b - 2 * s * b
		case "soft-light":
			if s <= 0.5 {
				mixed = b - (1 - 2 * s) * b * (1 - b)
			} else {
				curve := ((16 * b - 12) * b + 4) * b if b <= 0.25 else math.sqrt(b)
				mixed = b + (2 * s - 1) * (curve - b)
			}
		}
		sum[i] = t[3] * (1 - g[3]) * s + t[3] * g[3] * mixed + (1 - t[3]) * g[3] * b
	}
	return tint_close(plain_tint(sum, t[3] + g[3] - t[3] * g[3]), is_light)
}

@(private = "file")
Curve :: struct {
	kind:                                          enum u8 {Identity, Table, Discrete, Linear, Gamma},
	values:                                        [32]f32, // our choice: more are left out
	count:                                         int,
	slope, intercept, amplitude, exponent, offset: f32,
}

// https://www.w3.org/TR/filter-effects-1/#feComponentTransferElement
@(private = "file")
transfer_do :: proc "contextless" (r: ^Render, job: ^Job, step: ^Step, from: View, out: []u32) {
	curves: [4]Curve
	s := xml.Scanner{text = r.d.text, at = step.at}
	for level := 1 if step.at > 0 else 0; level > 0; {
		t := xml.token_next(&s) or_break
		charge(r, USE_WORK)
		#partial switch t.kind {
		case .Close: level -= 1
		case .Open:
			level += 0 if t.is_empty else 1
			switch t.name {
			case "feFuncR": curve_read(&curves[0], t.attributes)
			case "feFuncG": curve_read(&curves[1], t.attributes)
			case "feFuncB": curve_read(&curves[2], t.attributes)
			case "feFuncA": curve_read(&curves[3], t.attributes)
			}
		}
	}
	for &pixel, i in out {
		one := from.pixels[i] & from.keep
		if i > 0 && one == from.pixels[i - 1] & from.keep {
			pixel = out[i - 1]
			continue
		}
		t := tint_open(one, step.is_light)
		for &curve, channel in curves {
			t[channel] = curve_at(&curve, t[channel])
		}
		pixel = tint_close(t, step.is_light)
	}
}

@(private = "file")
curve_read :: proc "contextless" (curve: ^Curve, attributes: string) {
	curve^ = {
		slope = f32(number_find(attributes, "slope", 1)), intercept = f32(number_find(attributes, "intercept", 0)),
		amplitude = f32(number_find(attributes, "amplitude", 1)), exponent = f32(number_find(attributes, "exponent", 1)),
		offset = f32(number_find(attributes, "offset", 0)),
	}
	text, _ := xml.attribute(attributes, "tableValues")
	reader := Reader{text = text}
	for curve.count < len(curve.values) {
		value := number_next(&reader) or_break
		curve.values[curve.count] = f32(value)
		curve.count += 1
	}
	if gap_skip(&reader); reader.at < len(text) && curve.count < len(curve.values) { // a mistake
		curve.count = 0
	}
	kind, _ := xml.attribute(attributes, "type")
	switch kind {
	case "table":    curve.kind = .Table if curve.count > 0 else .Identity
	case "discrete": curve.kind = .Discrete if curve.count > 0 else .Identity
	case "linear":   curve.kind = .Linear
	case "gamma":    curve.kind = .Gamma
	}
}

@(private = "file")
curve_at :: proc "contextless" (curve: ^Curve, value: f32) -> f32 {
	switch curve.kind {
	case .Identity:
	case .Table:
		at := value * f32(curve.count - 1)
		first := min(int(at), curve.count - 1)
		next := min(first + 1, curve.count - 1)
		return curve.values[first] + (at - f32(first)) * (curve.values[next] - curve.values[first])
	case .Discrete: return curve.values[min(int(value * f32(curve.count)), curve.count - 1)]
	case .Linear:   return value * curve.slope + curve.intercept
	case .Gamma:    return curve.amplitude * math.pow(value, curve.exponent) + curve.offset
	}
	return value
}

// -- Blur: https://www.w3.org/TR/filter-effects-1/#feGaussianBlurElement --

// It is worked out with 16 bits for each channel, two of them in a number: alpha and red in the slot for work, green and
// blue in `out`.
@(private = "file")
blur_do :: proc "contextless" (job: ^Job, from: View, out: []u32, deviation: [2]f64, is_light: bool) {
	first := slot(job, 1)
	for &pixel, i in out {
		one := from.pixels[i] & from.keep
		if !is_light {
			first[i], pixel = one >> 24 * 257 << 16 | one >> 16 & 0xFF * 257, one >> 8 & 0xFF * 257 << 16 | one & 0xFF * 257
			continue
		}
		a, plain := one >> 24, plain_of(one)
		red, green, blue := draw.light_of(u8(plain >> 16)), draw.light_of(u8(plain >> 8)), draw.light_of(u8(plain))
		first[i] = a * 257 << 16 | (red * a + 127) / 255
		pixel = (green * a + 127) / 255 << 16 | (blue * a + 127) / 255
	}
	spread(job, first, deviation)
	spread(job, out, deviation)
	for &pixel, i in out {
		alpha := first[i] >> 16
		channels := [3]u32{first[i] & 0xFFFF, pixel >> 16, pixel & 0xFFFF}
		a := (alpha + 128) / 257
		pixel = a << 24
		for channel, place in channels {
			value := min((channel + 128) / 257, a)
			if is_light && a > 0 {
				value = (u32(draw.number_of(min(u32(u64(channel) * 65535 / u64(alpha)), 65535))) * a + 127) / 255
			}
			pixel |= value << uint(16 - 8 * place)
		}
	}
}

@(private = "file")
spread :: proc "contextless" (job: ^Job, halves: []u32, deviation: [2]f64) {
	if deviation.x > 0 {
		for y in 0 ..< job.height {
			line_spread(job, halves[y * job.width:], job.width, 1, deviation.x)
		}
	}
	if deviation.y > 0 {
		for x in 0 ..< job.width {
			line_spread(job, halves[x:], job.height, job.width, deviation.y)
		}
	}
}

// Blurs `count` pairs of numbers, a `step` from one to the next. From a deviation of 2 on, three boxes do as well. What
// one of them spreads beyond the ends the next one spreads back, so there is room for it.
@(private = "file")
line_spread :: proc "contextless" (job: ^Job, line: []u32, count, step: int, deviation: f64) {
	wide := int(min(deviation, BLUR_MOST) * 3 * 2.5066282746 / 4 + 0.5) // 3 sqrt(2 pi) / 4, as the specification has it
	half := wide / 2
	pad := half + 1 if deviation >= 2 else 7 if job.is_mirrored else 0
	long := count + 2 * pad
	from, to := job.lines[0][:long], job.lines[1][:long]
	for i in 0 ..< pad {
		from[i], from[long - 1 - i] = 0, 0
	}
	for i in 0 ..< count {
		from[pad + i] = line[i * step]
	}
	if job.is_mirrored {
		line_mirror(from, pad)
	}
	if deviation < 2 {
		line_sharp(from, to, deviation)
	} else {
		less := 1 - wide & 1 // boxes with an even side stand half a pixel to the left, and then to the right
		line_mean(from, to, half, half - less)
		if job.is_mirrored {
			line_mirror(to, pad)
		}
		line_mean(to, from, half - less, half)
		if job.is_mirrored {
			line_mirror(from, pad)
		}
		line_mean(from, to, half, half)
	}
	for i in 0 ..< count {
		line[i * step] = to[pad + i]
	}
}

// Fills the room beside a line with what is at the other side of its ends, back and forth if it is short.
// https://drafts.csswg.org/filter-effects-2/#backdrop-filter-operation
@(private = "file")
line_mirror :: proc "contextless" (line: []u32, pad: int) {
	count := len(line) - 2 * pad
	for i in 0 ..< pad {
		at := i % (2 * count)
		at = at if at < count else 2 * count - 1 - at
		line[pad - 1 - i], line[pad + count + i] = line[pad + at], line[pad + count - 1 - at]
	}
}

@(private = "file")
line_sharp :: proc "contextless" (from, to: []u32, deviation: f64) {
	SHARP :: 6 // three times the largest deviation
	weights: [SHARP + 1]u32
	sum := f64(1)
	for i in 1 ..= SHARP {
		sum += 2 * math.exp(-f64(i * i) / (2 * deviation * deviation))
	}
	weights[0] = 1 << 16
	for i in 1 ..= SHARP {
		weights[i] = u32(math.exp(-f64(i * i) / (2 * deviation * deviation)) / sum * (1 << 16))
		weights[0] -= 2 * weights[i]
	}
	for &made, i in to {
		high, low := from[i] >> 16 * weights[0] + 1 << 15, from[i] & 0xFFFF * weights[0] + 1 << 15
		for weight, j in weights {
			if j == 0 {
				continue
			}
			if weight == 0 {
				break
			}
			if i >= j {
				high += from[i - j] >> 16 * weight
				low += from[i - j] & 0xFFFF * weight
			}
			if i + j < len(from) {
				high += from[i + j] >> 16 * weight
				low += from[i + j] & 0xFFFF * weight
			}
		}
		made = high >> 16 << 16 | low >> 16
	}
}

// Each becomes the mean of itself and so many before and behind it. No box is so wide that a sum overflows.
@(private = "file")
line_mean :: proc "contextless" (from, to: []u32, before, behind: int) {
	wide := u32(before + behind + 1)
	high, low := wide / 2, wide / 2
	for one in from[:min(behind, len(from))] {
		high += one >> 16
		low += one & 0xFFFF
	}
	for &made, i in to {
		if i + behind < len(from) {
			high += from[i + behind] >> 16
			low += from[i + behind] & 0xFFFF
		}
		made = high / wide << 16 | low / wide
		if i >= before {
			high -= from[i - before] >> 16
			low -= from[i - before] & 0xFFFF
		}
	}
}
