#+vet !unused-procedures
package draw

// Filling paths and strokes with colors, and the clip that they are cut by. Services 18.6 [doc:services/18#18]

// Which numbers are mixed where something covers only a part of a pixel, or lets the ground through.
Blend :: enum u8 {
	Plain, // those of sRGB, as documents expect it
	Light, // the light itself, as the desktop does. See light.odin
}

Paint :: struct {
	color:    u32, // 0x00RRGGBB
	alpha:    u8, // 255 hides what is below, and 0 paints nothing
	blend:    Blend,
	// If there is one, it gives each pixel from (x, y) to the right a color of its own, 0xAARRGGBB, where the alpha
	// counts besides the one above. For pictures and patterns
	shade:    proc "contextless" (user_ptr: rawptr, x, y: int, colors: []u32),
	user_ptr: rawptr,
}

@(private)
part_of :: proc "contextless" (a, b: u32) -> u32 {
	t := a * b + 128
	return (t + t >> 8) >> 8
}

// `part` of 255 of b over a, by their numbers.
blend_plain :: proc "contextless" (a, b, part: u32) -> u32 {
	p := part + part >> 7
	red_blue := ((b & 0xFF00FF) * p + (a & 0xFF00FF) * (256 - p) + 0x800080) >> 8 & 0xFF00FF
	green := ((b & 0x00FF00) * p + (a & 0x00FF00) * (256 - p) + 0x008000) >> 8 & 0x00FF00
	return red_blue | green
}

@(private)
paint_level :: proc "contextless" (r: ^Raster, to: Surface, x, y, count: int, level: u32, paint: ^Paint) {
	pixels := to.pixels[y * to.pitch + x:][:count]
	part := part_of(level, u32(paint.alpha))
	if paint.shade != nil {
		colors := r.colors[:count]
		paint.shade(paint.user_ptr, x, y, colors)
		if part == 255 && paint.blend == .Plain {
			run_glass(raw_data(pixels), raw_data(colors), count)
			return
		}
		for &pixel, i in pixels {
			pixel = mix(pixel, colors[i], part_of(part, colors[i] >> 24), paint.blend)
		}
	} else if part == 255 {
		run_fill(raw_data(pixels), count, paint.color)
	} else if part != 0 && paint.blend == .Plain {
		run_blend(raw_data(pixels), count, paint.color, part)
	} else if part != 0 && count > 0 {
		below, mixed := pixels[0], blend(pixels[0], paint.color & 0xFFFFFF, part)
		for &pixel in pixels {
			if pixel != below { // most have the same ground as the one before
				below, mixed = pixel, blend(pixel, paint.color & 0xFFFFFF, part)
			}
			pixel = mixed
		}
	}
}

@(private)
paint_cover :: proc "contextless" (r: ^Raster, to: Surface, x, y: int, cover: []u8, paint: ^Paint) {
	pixels := to.pixels[y * to.pitch + x:][:len(cover)]
	if paint.shade != nil {
		colors := r.colors[:len(cover)]
		paint.shade(paint.user_ptr, x, y, colors)
		for &pixel, i in pixels {
			if c := part_of(u32(cover[i]), u32(paint.alpha)); c != 0 {
				pixel = mix(pixel, colors[i], part_of(c, colors[i] >> 24), paint.blend)
			}
		}
		return
	}
	for &pixel, i in pixels {
		switch c := part_of(u32(cover[i]), u32(paint.alpha)); c {
		case 0:
		case 255: pixel = paint.color
		case:     pixel = mix(pixel, paint.color, c, paint.blend)
		}
	}
}

@(private)
mix :: #force_inline proc "contextless" (a, b, part: u32, how: Blend) -> u32 {
	return blend_plain(a, b, part) if how == .Plain else blend(a, b & 0xFFFFFF, part)
}

// -- Clips --

/*
What can be drawn on: a rectangle, and perhaps the coverage of each pixel in it. It is a value, so a state is saved
by copying it, and restored by putting the copy back. The masks lie one after the other in memory of the caller, each
above those of the states around it.
*/
Clip :: struct {
	rect:     Rect,
	masks:    []u8,
	used:     int, // bytes of it, up to the end of the mask
	mask:     int, // where that begins
	of:       Rect, // the pixels it has a byte for
	has_mask: bool,
}

// Without `masks` there is only room for rectangles.
clip_open :: proc "contextless" (r: Rect, masks: []u8) -> Clip {
	return {rect = r, masks = masks}
}

clip_rect :: proc "contextless" (c: ^Clip, r: Rect) {
	c.rect = intersect(c.rect, r)
}

// The mask of some pixels in the rectangle of a clip that has one
clip_row :: proc "contextless" (c: ^Clip, x, y, count: int) -> []u8 {
	return c.masks[c.mask + (y - c.of.y) * c.of.w + x - c.of.x:][:count]
}

// Leaves only what the path has inside. A rectangle along the axes takes no mask: it goes to the nearest whole
// pixels, so that neighbors meet. With an error the clip is that rectangle around the path.
clip_path :: proc "contextless" (r: ^Raster, c: ^Clip, p: ^Path, m: Mat2D, rule: Rule) -> Path_Error {
	if exact, ok := path_is_rect(p, m); ok {
		clip_rect(c, exact)
		return p.error
	}
	bounds, _ := path_bounds(p, m)
	clip_rect(c, bounds)
	if is_empty(c.rect) {
		return p.error
	}
	bytes := c.rect.w * c.rect.h
	if bytes > len(c.masks) - c.used {
		return .No_Room
	}
	next := c^
	next.mask, next.of, next.has_mask = c.used, c.rect, true
	next.used += bytes
	for &b in next.masks[next.mask:next.used] {
		b = 0
	}
	keep :: proc "contextless" (user_ptr: rawptr, x, y: int, cover: []u8) {
		copy(clip_row((^Clip)(user_ptr), x, y, len(cover)), cover)
	}
	error := path_cover(r, c, p, m, rule, keep, rawptr(&next))
	if error != .Too_Complex && error != .No_Room {
		c^ = next
	}
	return error
}

// -- Drawing --

// Makes the raster ready for what of the clip can be seen. False if that is nothing.
@(private)
target_begin :: proc "contextless" (r: ^Raster, clip: ^Clip, rect: Rect, t: Target) -> (seen: bool, error: Path_Error) {
	r.target = t
	r.target.clip, r.target.rect = clip^, rect
	r.work, r.asked = 0, 0
	if is_empty(rect) {
		return false, .None
	}
	if rect.w > r.width || rect.h > r.height {
		return false, .No_Room
	}
	return true, .None
}

@(private)
fill_show :: proc "contextless" (r: ^Raster, p: ^Path, m: Mat2D) -> Path_Error {
	edges_of_path(r, p, m)
	if r.is_full {
		edges_clear(r)
		return .Too_Complex
	}
	raster_show(r)
	return .Too_Complex if r.work > WORK_ALL else p.error
}

// Fills what is inside of a path, each subpath as if it were closed. `clip` must not reach out of the surface.
path_fill :: proc "contextless" (r: ^Raster, to: Surface, clip: ^Clip, p: ^Path, m: Mat2D, rule: Rule, paint: ^Paint) -> Path_Error {
	seen := target_begin(r, clip, intersect(clip.rect, to.clip), {rule = rule, surface = to, paint = paint^}) or_return
	return fill_show(r, p, m) if seen else p.error
}

// Draws along a path. One with more edges than there is room for is drawn in parts, which shows where they meet if the
// paint lets the ground through.
path_stroke :: proc "contextless" (r: ^Raster, to: Surface, clip: ^Clip, p: ^Path, m: Mat2D, s: ^Stroke, paint: ^Paint) -> Path_Error {
	seen := target_begin(r, clip, intersect(clip.rect, to.clip), {surface = to, paint = paint^}) or_return
	if seen {
		stroke_show(r, p, m, s)
	}
	return .Too_Complex if r.work > WORK_ALL else p.error
}

// These two only say how much of each pixel is covered, for soft masks, for glyphs that are kept, or for other ways to
// mix colors.
path_cover :: proc "contextless" (r: ^Raster, clip: ^Clip, p: ^Path, m: Mat2D, rule: Rule, emit: Cover, user_ptr: rawptr) -> Path_Error {
	seen := target_begin(r, clip, clip.rect, {rule = rule, emit = emit, user_ptr = user_ptr}) or_return
	return fill_show(r, p, m) if seen else p.error
}

path_stroke_cover :: proc "contextless" (r: ^Raster, clip: ^Clip, p: ^Path, m: Mat2D, s: ^Stroke, emit: Cover, user_ptr: rawptr) -> Path_Error {
	seen := target_begin(r, clip, clip.rect, {emit = emit, user_ptr = user_ptr}) or_return
	if seen {
		stroke_show(r, p, m, s)
	}
	return .Too_Complex if r.work > WORK_ALL else p.error
}

// Paints through a picture of coverage, row after row, such as a glyph that was kept. Its top left is at (x, y).
mask_paint :: proc "contextless" (r: ^Raster, to: Surface, clip: ^Clip, x, y: int, cover: []u8, width, height: int, paint: ^Paint) -> Path_Error {
	if width < 0 || height < 0 || height > 0 && width > len(cover) / height {
		return .No_Room
	}
	part := intersect({x, y, width, height}, intersect(clip.rect, to.clip))
	seen := target_begin(r, clip, part, {surface = to, paint = paint^}) or_return
	if !seen {
		return .None
	}
	for row in part.y ..< part.y + part.h {
		from := cover[(row - y) * width + part.x - x:][:part.w]
		if clip.has_mask {
			mask := clip_row(clip, part.x, row, part.w)
			for &c, i in r.cover[:part.w] {
				c = u8(part_of(u32(from[i]), u32(mask[i])))
			}
			from = r.cover[:part.w]
		}
		paint_cover(r, to, part.x, row, from, paint)
	}
	return .None
}

// What to add to a number before its fraction is cut off, in 64th, so that on average nothing is lost and a
// slow gradient shows no steps. Ordered dithering: neighbors get numbers that are far apart.
threshold :: proc "contextless" (x, y: int) -> (value: u32) {
	a, b := u32(x ~ y), u32(y)
	for bit in u32(0) ..< 3 {
		value = value << 2 | (a >> bit & 1) << 1 | b >> bit & 1
	}
	return
}
