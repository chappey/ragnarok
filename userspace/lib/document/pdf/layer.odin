#+vet !unused-procedures
package lib_pdf

import "lib:draw"
import "lib:math"

/*
What must be put together before it meets the ground: transparency groups, 11.4, and fills with their strokes,
11.7.4.4. The ground is kept in the shared memory, they are drawn over it, and then both are mixed.
*/

/*
The top byte of a pixel that nothing was drawn on yet, so that a blend mode has nothing to work with, and colors come
out as they are. The paper begins like that, as the group of a page is isolated (11.4.7), and so does each isolated
group. All that is drawn has 0 there.
*/
@(private)
BLANK :: 0xFF000000

@(private)
Layer :: struct {
	area:        draw.Rect,
	saved:       []u32, // the pixels that were there
	alpha:       u32,
	mode:        Blend,
	is_isolated: bool,
	has_mask:    bool,
	mask:        draw.Clip, // with the soft mask in it
}

/*
What a group begins on, for each mode: what changes nothing when it is blended. Then a group that is only half there
needs no alpha of its own to come out right, as blend_level is linear in the source, or nearly.
*/
@(rodata)
@(private)
NEUTRAL := [Blend]u32 {
	.Normal      = 0,
	.Multiply    = 0xFFFFFF,
	.Screen      = 0,
	.Overlay     = 0x808080,
	.Darken      = 0xFFFFFF,
	.Lighten     = 0,
	.Color_Dodge = 0,
	.Color_Burn  = 0xFFFFFF,
	.Hard_Light  = 0x808080,
	.Soft_Light  = 0x808080,
	.Difference  = 0,
	.Exclusion   = 0,
}

/*
Begins a group, whose state is changed so that its parts are drawn as if it were alone. False if it can as well be
drawn right on the page, or if there is no room, and then each part has to take the alpha and the mode for itself.
*/
@(private)
layer_begin :: proc "contextless" (user_ptr: rawptr, w: ^Walk, s: ^State, l: ^Layer, group, resources: Value, box: []f64) -> bool {
	r := (^Render)(user_ptr)
	l^ = {
		area        = s.clip.rect,
		alpha       = u32(s.fill.alpha * s.group * 255 + 0.5),
		mode        = s.blend if s.blend != .Normal else s.group_mode,
		is_isolated = is_true(get(r.d, group, "I")),
		has_mask    = s.is_soft && s.clip.has_mask,
		mask        = s.clip,
	}
	if l.alpha == 0 || l.alpha == 255 && l.mode == .Normal && !l.has_mask && !(l.is_isolated && has_blend(r.d, resources)) {
		return false
	}
	if box != nil {
		around := box_around(s.ctm, box[0], box[1], box[2], box[3])
		l.area = draw.intersect(l.area, box_pixels(around))
	}
	if !layer_save(r, l, &s.clip) {
		return false
	}
	if l.mode != .Normal || l.is_isolated {
		neutral := NEUTRAL[l.mode]
		for y in 0 ..< l.area.h {
			for &pixel in r.to.pixels[(l.area.y + y) * r.to.pitch + l.area.x:][:l.area.w] {
				if l.mode != .Normal && pixel < BLANK {
					pixel = neutral
				}
				pixel |= BLANK
			}
		}
	}
	if l.has_mask {
		s.clip.has_mask = false // it counts at the end, with what else is in it
	}
	s.clip.rect = l.area
	s.fill.alpha, s.stroke.alpha, s.blend = 1, 1, .Normal
	s.group, s.group_mode, s.is_soft = 1, .Normal, false
	return true
}

@(private)
layer_end :: proc "contextless" (user_ptr: rawptr, l: ^Layer) {
	r := (^Render)(user_ptr)
	can_be_blank := l.is_isolated || l.mode != .Normal
	charge(r.d, len(l.saved) / 4)
	for y in 0 ..< l.area.h {
		row := r.to.pixels[(l.area.y + y) * r.to.pitch + l.area.x:][:l.area.w]
		saved := l.saved[y * l.area.w:][:l.area.w]
		mask: []u8
		if l.has_mask {
			of := l.mask.of
			mask = l.mask.masks[l.mask.mask + (l.area.y + y - of.y) * of.w + l.area.x - of.x:][:l.area.w]
		}
		for &pixel, x in row {
			ground := saved[x]
			if pixel == ground || can_be_blank && pixel >= BLANK {
				pixel = ground
				continue
			}
			part := l.alpha
			if mask != nil {
				part = (part * u32(mask[x]) + 127) / 255
			}
			if part == 0 {
				pixel = ground
				continue
			}
			color := blend_color(l.mode, ground, pixel)
			pixel = draw.blend_plain(ground, color, part) if part < 255 else color & 0xFFFFFF
		}
	}
}

// Copies the pixels of the area above the masks of the clip, which then lies above them.
@(private)
layer_save :: proc "contextless" (r: ^Render, l: ^Layer, c: ^draw.Clip) -> bool {
	if draw.is_empty(l.area) {
		return false
	}
	count := l.area.w * l.area.h
	from := (c.used + 15) &~ 15
	end := from + count * size_of(u32)
	if end + 256 << 10 > r.programs { // our choice, as masks and pictures have to go behind it
		programs_drop(r)
		if end + 256 << 10 > r.programs {
			return false
		}
	}
	l.saved = ([^]u32)(raw_data(r.shared[from:]))[:count]
	for y in 0 ..< l.area.h {
		copy(l.saved[y * l.area.w:][:l.area.w], r.to.pixels[(l.area.y + y) * r.to.pitch + l.area.x:][:l.area.w])
	}
	c.used = end
	charge(r.d, count / 4)
	return true
}

// Whether something in a group asks for a blend mode. Those further inside are not looked for.
@(private)
has_blend :: proc "contextless" (d: ^Document, resources: Value) -> bool {
	settings := get(d, resources, "ExtGState")
	at := 0
	for _, v in entry_next(d, settings, &at) {
		mode := get(d, resolve(d, v), "BM")
		if mode.kind == .Array || mode.kind == .Name && !name_is(mode, "Normal") && !name_is(mode, "Compatible") {
			return true
		}
	}
	return false
}

@(private)
box_pixels :: proc "contextless" (b: Box) -> draw.Rect {
	MOST :: 1 << 24 // further out than any page goes
	x0, y0 := int(math.floor(clamp(b.x0, -MOST, MOST))), int(math.floor(clamp(b.y0, -MOST, MOST)))
	x1, y1 := int(math.ceil(clamp(b.x1, -MOST, MOST))), int(math.ceil(clamp(b.y1, -MOST, MOST)))
	return {x0, y0, x1 - x0, y1 - y0}
}

// -- Fill and stroke in one --

// What a stroke is drawn with that hides the fill below it, and lets what was there before show through.
@(private)
Knockout :: struct {
	r:     ^Render,
	layer: Layer,
	paint: draw.Paint, // of the stroke, without its mode
}

/*
Fills a path and strokes it. Where the stroke lets the ground through, that is the one from before the fill, or its
inner half would show in another color than the outer one.
*/
@(private)
shape_both :: proc "contextless" (r: ^Render, w: ^Walk, s: ^State, p: ^draw.Path, m: Matrix, rule: draw.Rule, stroke: ^draw.Stroke) {
	k := Knockout{r = r}
	k.layer.mode = s.blend if s.blend != .Normal else s.group_mode
	is_clear := s.stroke.pattern.kind != .None || s.stroke.alpha * s.group < 1 || k.layer.mode != .Normal
	clip := s.clip
	if is_clear {
		bounds, _ := draw.path_bounds(p, m)
		reach := 2 + int(min(stroke.width * max(stroke.miter, 1.5) * max(abs(m.a) + abs(m.c), abs(m.b) + abs(m.d)), 1 << 20))
		k.layer.area = draw.intersect(clip.rect, {bounds.x - reach, bounds.y - reach, bounds.w + 2 * reach, bounds.h + 2 * reach})
		is_clear = layer_save(r, &k.layer, &clip)
	}
	used := s.clip.used
	s.clip.used = clip.used
	defer s.clip.used = used
	shape_paint(r, w, s, &s.fill, p, m, rule)
	if is_clear {
		blend, group := s.blend, s.group_mode
		s.blend, s.group_mode = .Normal, .Normal
		kind := ink_paint(r, w, s, &s.stroke, &k.paint)
		s.blend, s.group_mode = blend, group
		if kind == .Nothing {
			return
		}
		if kind == .Paint {
			paint := draw.Paint{alpha = 255, shade = knockout_shade, user_ptr = rawptr(&k)}
			draw.path_stroke(&r.raster, r.to, &s.clip, p, m, stroke, &paint)
			charge(r.d, r.raster.work)
			return
		}
	}
	shape_paint(r, w, s, &s.stroke, p, m, rule, stroke)
}

@(private)
knockout_shade :: proc "contextless" (user_ptr: rawptr, x, y: int, colors: []u32) {
	k := (^Knockout)(user_ptr)
	if k.paint.shade != nil {
		k.paint.shade(k.paint.user_ptr, x, y, colors)
	} else {
		for &color in colors {
			color = 0xFF000000 | k.paint.color
		}
	}
	area := k.layer.area
	for &color, i in colors {
		if x + i < area.x || x + i >= area.x + area.w || y < area.y || y >= area.y + area.h {
			color = 0 // nothing of the stroke is that far out
			continue
		}
		ground := k.layer.saved[(y - area.y) * area.w + x + i - area.x]
		part := (color >> 24 * u32(k.paint.alpha) + 127) / 255
		color = 0xFF000000 | draw.blend_plain(ground, blend_color(k.layer.mode, ground, color), part)
	}
}

// The color that is mixed with the ground, which counts only if there is something. 11.3.5
@(private)
blend_color :: #force_inline proc "contextless" (mode: Blend, ground, color: u32) -> u32 {
	if mode == .Normal || ground >= BLANK {
		return color
	}
	result := color & 0xFF000000
	for shift := uint(0); shift < 24; shift += 8 {
		result |= u32(blend_level(mode, int(ground >> shift & 0xFF), int(color >> shift & 0xFF))) << shift
	}
	return result
}

// Takes the marks out of what the caller gets.
@(private)
blanks_clear :: proc "contextless" (to: draw.Surface, area: draw.Rect) {
	for y in 0 ..< area.h {
		row := to.pixels[(area.y + y) * to.pitch + area.x:][:area.w]
		for &pixel in row {
			pixel &= 0xFFFFFF
		}
	}
}

// Fills a surface on which nothing is drawn yet.
@(private)
blanks_fill :: proc "contextless" (pixels: []u32, color: u32) {
	for &pixel in pixels {
		pixel = BLANK | color
	}
}