package page

import "lib:draw"
import "lib:dsa"
import "lib:math"
import "lib:web/css"
import "lib:web/layout"

// Effects on all that is in a box: corners that are round, and transforms that are more than a shift.

GROUP_PIXELS  :: 256 << 10 // our choice, like the next one: of what is drawn aside to be scaled or turned
CORNER_PIXELS :: 256 << 10 // a circle as wide as 512 of them

// Of the four corners, from the upper left one on: how far each reaches across and down, and how it bends: css.corner_curve, less 1.
// So one that is {} is sharp.
Radii :: [4][3]f32

@(private)
is_rounded :: proc "contextless" (s: ^css.Style) -> bool {
	for i in 0 ..< 4 {
		if v := s.length[css.Lengths(int(css.Lengths.Radius_Top_Left) + i)]; v.px > 0.5 || v.part > 0 {
			return true
		}
	}
	return false
}

// How much of a border a corner loses at its inner edge, as the line of both has the same width all around. Our choice: between the
// shapes that are easily worked out it goes evenly.
@(private = "file")
bend_part :: proc "contextless" (bend: f32) -> f32 {
	STRAIGHT :: 0.5858 // 2 - sqrt(2)
	switch {
	case bend >= 0:  return 1
	case bend >= -1: return 1 + bend * (1 - STRAIGHT)
	case:            return max(2 + bend, 0) * STRAIGHT
	}
}

// How far a place is inside of the line of a corner, along with the slope there. `at` are parts of how far it reaches, from where
// its center is if it is round. https://drafts.csswg.org/css-borders-4/#corner-shape-rendering
@(private = "file")
bend_off :: proc "contextless" (at: [2]f32, bend: f32) -> (off: f32, slope: [2]f32) {
	STEEP :: 8 // our choice: from here on it is a corner
	curve := bend + 1
	at := at
	if abs(curve) >= STEEP {
		return 1 if curve > 0 else -1, {}
	}
	if curve < 0 { // the same from the other side
		at = 1 - at
	}
	power := math.pow(f32(2), abs(curve))
	x, y := math.pow(max(at.x, 1e-6), power - 1), math.pow(max(at.y, 1e-6), power - 1)
	off = 1 - x * at.x - y * at.y
	return -off if curve < 0 else off, {power * x, power * y}
}

// By how much corners across from each other have to shrink so that they do not meet, if one of them goes inward. The other one
// counts as straight at least. https://drafts.csswg.org/css-borders-4/#corner-shape-constrain-radii
@(private = "file")
across_fit :: proc "contextless" (a, b: [3]f32, size: [2]f32) -> f32 {
	if a == {} || b == {} || a.z >= -1 && b.z >= -1 || a.x + b.x <= size.x || a.y + b.y <= size.y {
		return 1
	}
	STEPS :: 64 // our choice, like the 20 below
	power := math.pow(f32(2), min(abs(min(a.z, -1) + 1), 8))
	low, high := f32(0), f32(1)
	for _ in 0 ..< 20 {
		factor := (low + high) / 2
		meets := false
		for i in 0 ..= STEPS {
			sine, cosine := math.sincos(f32(i) / STEPS * math.PI / 2)
			along := [2]f32{math.pow(max(cosine, 0), 2 / power), math.pow(max(sine, 0), 2 / power)} * a.xy * factor // from its corner
			at := 1 - (size - along) / (b.xy * factor)
			if at.x > 0 && at.y > 0 {
				off, _ := bend_off(at, min(b.z, -1))
				meets ||= off < 0
			}
		}
		if meets {
			high = factor
		} else {
			low = factor
		}
	}
	return high
}

// https://www.w3.org/TR/css-backgrounds-3/#corner-overlap
@(private)
radii_of :: proc "contextless" (c: ^css.Sheets, s: ^css.Style, w, h: f32) -> (radii: Radii) {
	for &one, i in radii {
		across, down := s.length[css.Lengths(int(css.Lengths.Radius_Top_Left) + i)], css.radius_down(c, s, i)
		one = {max(across.px + f32(across.part) * w / 10000, 0), max(down.px + f32(down.part) * h / 10000, 0), css.corner_curve(c, s, i) - 1}
		if one.x == 0 || one.y == 0 { // it is square then
			one = {}
		}
	}
	factor := f32(1)
	fit :: proc "contextless" (factor: ^f32, a, b, side: f32) {
		if a + b > side && a + b > 0 {
			factor^ = min(factor^, max(side, 0) / (a + b))
		}
	}
	fit(&factor, radii[0].x, radii[1].x, w)
	fit(&factor, radii[3].x, radii[2].x, w)
	fit(&factor, radii[0].y, radii[3].y, h)
	fit(&factor, radii[1].y, radii[2].y, h)
	for &one in radii {
		one.xy *= factor
	}
	factor = min(across_fit(radii[0], radii[2], {w, h}), across_fit({radii[1].y, radii[1].x, radii[1].z}, {radii[3].y, radii[3].x, radii[3].z}, {h, w}))
	for &one in radii {
		one.xy *= factor
	}
	return
}

// Those of a box that lies inside of another by that much at each side
@(private)
radii_inside :: proc "contextless" (radii: Radii, top, right, bottom, left: f32) -> Radii {
	r := radii
	less := [4][2]f32{{left, top}, {right, top}, {right, bottom}, {left, bottom}}
	for &one, i in r {
		one.xy -= less[i] * bend_part(one.z)
		if one.x <= 0 || one.y <= 0 {
			one = {}
		}
	}
	return r
}

// Those of a line around a box, at that distance. They keep their center, unless a corner is nearly sharp.
// https://www.w3.org/TR/css-backgrounds-3/#shadow-shape
// With the size of that box, one that is round all over stays so. https://drafts.csswg.org/css-borders-4/#corner-shaping
@(private)
radii_around :: proc "contextless" (radii: Radii, out: f32, size := [2]f32{}) -> Radii {
	r := radii
	for &one in r {
		if one == {} {
			continue
		}
		covered := f32(0)
		if size.x > 0 && size.y > 0 {
			covered = min(2 * one.x / size.x, 2 * one.y / size.y, 1)
		}
		for &radius in one[:2] {
			part := min(radius / out, 1) - 1 if out > 0 else 0
			radius = max(radius + out * (1 + part * part * part * (1 - covered * covered * covered)) * bend_part(one.z), 0)
		}
	}
	return r
}

// The part of a corner of a rectangle, in pixels, that its rounding can touch
@(private)
corner_rect :: proc "contextless" (r: draw.Rect, radii: ^Radii, i: int) -> draw.Rect {
	w, h := min(int(radii[i].x + 0.99), r.w), min(int(radii[i].y + 0.99), r.h)
	return {r.x if i == 0 || i == 3 else r.x + r.w - w, r.y if i < 2 else r.y + r.h - h, w, h}
}

// How much of a pixel lies inside of the rounding of a corner, up to 255
@(private)
corner_cover :: proc "contextless" (r: draw.Rect, radii: ^Radii, i, x, y: int) -> u32 {
	reach := radii[i]
	if reach.x <= 0 || reach.y <= 0 {
		return 255
	}
	dx := f32(x - r.x) + 0.5 if i == 0 || i == 3 else f32(r.x + r.w - x) - 0.5
	dy := f32(y - r.y) + 0.5 if i < 2 else f32(r.y + r.h - y) - 0.5
	dx, dy = (reach.x - dx) / reach.x, (reach.y - dy) / reach.y
	if dx <= 0 || dy <= 0 {
		return 255
	}
	if reach.z != 0 {
		off, steep := bend_off({dx, dy}, reach.z)
		if steep == {} {
			return 255 if off > 0 else 0
		}
		steep /= reach.xy
		return u32(clamp(off / math.sqrt(steep.x * steep.x + steep.y * steep.y) + 0.5, 0, 1) * 255 + 0.5)
	}
	// The way to an ellipse, as good as it gets from its slope
	off := 1 - dx * dx - dy * dy
	slope := 2 * math.sqrt(dx * dx / (reach.x * reach.x) + dy * dy / (reach.y * reach.y))
	return u32(clamp(off / slope + 0.5, 0, 1) * 255 + 0.5)
}

// Draws a run and then puts back what was at the corners before. https://www.w3.org/TR/css-backgrounds-3/#corner-clipping
@(private)
rounded_paint :: proc "contextless" (p: ^Page, to: draw.Surface, from, corner: [2]int, first, last: int, effect: u16, depth: int) {
	f := &p.frames[effect]
	s := &p.styles[f.style]
	box := pixels_of(shifted(f.rect, p.seen[f.outer].shift), from, corner)
	border := [4]f32{}
	for side in css.Side {
		border[int(side)] = s.length[css.Lengths(int(css.Lengths.Border_Top_Width) + int(side))].px
	}
	if css.has_border_shape(&p.c, s) {
		temp := dsa.arena_temp_begin(&p.layers)
		defer dsa.arena_temp_end(temp)
		left, top := int(border[int(css.Side.Left)] + 0.5), int(border[int(css.Side.Top)] + 0.5)
		whole := draw.Rect{box.x - left, box.y - top, box.w + left + int(border[int(css.Side.Right)] + 0.5), box.h + top + int(border[int(css.Side.Bottom)] + 0.5)}
		cover, ok := shape_keep(p, to, s, whole, box)
		run_paint(p, to, from, corner, first, last, effect, depth)
		if ok {
			shape_put(to, &cover, cover.inner)
		}
		return
	}
	radii := radii_of(&p.c, s, f.w + border[int(css.Side.Left)] + border[int(css.Side.Right)], f.h + border[int(css.Side.Top)] + border[int(css.Side.Bottom)])
	edge := css.cut_edge(&p.c, s)
	less: [4]f32
	is_inside := true
	for &one, i in less {
		one = 0 if edge.box == .Border_Box else border[i]
		if edge.box == .Content_Box {
			one += s.length[css.Lengths(int(css.Lengths.Padding_Top) + i)].px
		}
		is_inside &&= one >= edge.out
	}
	// As browsers do, what reaches out of the box goes around the corners of the one that it is measured from
	out := edge.out if !is_inside else 0
	less -= edge.out - out
	radii = radii_inside(radii, less[int(css.Side.Top)], less[int(css.Side.Right)], less[int(css.Side.Bottom)], less[int(css.Side.Left)])
	size := [2]f32{f.w + border[int(css.Side.Left)] + border[int(css.Side.Right)], f.h + border[int(css.Side.Top)] + border[int(css.Side.Bottom)]}
	size -= {less[int(css.Side.Left)] + less[int(css.Side.Right)], less[int(css.Side.Top)] + less[int(css.Side.Bottom)]}
	radii = radii_around(radii, out, size)
	box = pixels_of(shifted(f.cut, p.seen[f.outer].shift), from, corner)
	kept := corners_keep(p, to, box, &radii)
	run_paint(p, to, from, corner, first, last, effect, depth)
	corners_put(p, to, box, &radii, &kept)
}

// What was at the corners of something round before it was drawn
@(private)
Corners :: struct {
	at:    int, // in Page.corners
	rects: [4]draw.Rect,
}

@(private)
corners_keep :: proc "contextless" (p: ^Page, to: draw.Surface, box: draw.Rect, radii: ^Radii) -> (kept: Corners) {
	kept.at = p.corner_count
	for i in 0 ..< 4 {
		r := draw.intersect(corner_rect(box, radii, i), to.clip)
		if r.w <= 0 || r.h <= 0 || p.corner_count + r.w * r.h > CORNER_PIXELS {
			continue
		}
		kept.rects[i] = r
		for row in r.y ..< r.y + r.h {
			copy(p.corners[p.corner_count:][:r.w], to.pixels[row * to.pitch + r.x:][:r.w])
			p.corner_count += r.w
		}
	}
	return
}

@(private)
corners_put :: proc "contextless" (p: ^Page, to: draw.Surface, box: draw.Rect, radii: ^Radii, kept: ^Corners) {
	at := kept.at
	for r, i in kept.rects {
		for row in r.y ..< r.y + r.h {
			for column in r.x ..< r.x + r.w {
				if cover := corner_cover(box, radii, i, column, row); cover < 255 {
					pixel := &to.pixels[row * to.pitch + column]
					pixel^ = draw.blend_plain(p.corners[at], pixel^, cover)
				}
				at += 1
			}
		}
	}
	p.corner_count = kept.at
}

/*
Draws the corners of a border, where two sides meet and where they are round, and says how much of the sides that took. `inside` are
the radii of its inner edge.
Those that are square and of one color are left to the sides. https://www.w3.org/TR/css-backgrounds-3/#corner-transitions
*/
@(private)
border_corners :: proc "contextless" (to: draw.Surface, r: draw.Rect, radii, inside: ^Radii, border: [css.Side]int, inks: [css.Side]u32) -> (zones: [4][2]int) {
	inner := draw.Rect{r.x + border[.Left], r.y + border[.Top], r.w - border[.Left] - border[.Right], r.h - border[.Top] - border[.Bottom]}
	for i in 0 ..< 4 {
		beside := css.Side.Left if i == 0 || i == 3 else css.Side.Right
		above := css.Side.Top if i < 2 else css.Side.Bottom
		wide, high := border[beside], border[above]
		ink_beside, ink_above := inks[beside], inks[above]
		if wide == 0 && high == 0 || radii[i] == {} && inside[i] == {} && (ink_beside == ink_above || wide == 0 || high == 0) {
			continue
		}
		zone := [2]int{min(max(wide + int(inside[i].x + 0.99), int(radii[i].x + 0.99)), r.w), min(max(high + int(inside[i].y + 0.99), int(radii[i].y + 0.99)), r.h)}
		zones[i] = zone
		at := draw.Rect{r.x if beside == .Left else r.x + r.w - zone.x, r.y if above == .Top else r.y + r.h - zone.y, zone.x, zone.y}
		seen := draw.intersect(at, to.clip)
		slope := math.sqrt(f32(wide * wide + high * high))
		for y in seen.y ..< seen.y + seen.h {
			for x in seen.x ..< seen.x + seen.w {
				part := u32(255)
				if draw.contains(inner, {x, y}) {
					part = 255 - corner_cover(inner, inside, i, x, y)
					if part == 0 {
						continue
					}
				}
				dx := f32(x - r.x) + 0.5 if beside == .Left else f32(r.x + r.w - x) - 0.5
				dy := f32(y - r.y) + 0.5 if above == .Top else f32(r.y + r.h - y) - 0.5
				share := u32(clamp((dx * f32(high) - dy * f32(wide)) / slope + 0.5, 0, 1) * 255) if ink_above != ink_beside else 255
				pixel := &to.pixels[y * to.pitch + x]
				if share > 0 {
					pixel^ = draw.blend_plain(pixel^, ink_above & 0xFFFFFF, (ink_above >> 24) * part / 255 * share / 255)
				}
				if share < 255 {
					// What is left of the pixel, once the other one is on it
					rest := (255 - share) * 255 / max(255 - share * (ink_above >> 24) / 255 * part / 255, 1)
					pixel^ = draw.blend_plain(pixel^, ink_beside & 0xFFFFFF, (ink_beside >> 24) * part / 255 * min(rest, 255) / 255)
				}
			}
		}
	}
	return
}

// -- Gradients --

@(private)
TABLE_MOST :: 1024 // our choice: steps of a gradient

@(private)
gradient_table :: proc "contextless" (p: ^Page, g: ^css.Gradient) {
	p.gradient = g^
	from, to := f32(0), f32(1)
	if g.repeats {
		from, to = g.stops[0].at, max(g.stops[g.count - 1].at, g.stops[0].at + 1e-4)
	} else {
		from, to = min(g.stops[0].at, 0), max(g.stops[g.count - 1].at, 1)
	}
	p.table_from, p.table_step = from, (to - from) / (TABLE_MOST - 1)
	p.gradient_sharp = g.count > 1 && to - from > 2
	for stop, i in g.stops[:g.count] {
		p.gradient_sharp |= i > 0 && stop.at - g.stops[i - 1].at < p.table_step && stop.color != g.stops[i - 1].color
	}
	if p.gradient_sharp {
		return
	}
	once := g^
	once.repeats = false
	for &color, i in p.table {
		color = css.gradient_color(&once, from + f32(i) * p.table_step)
	}
}

@(private)
table_color :: #force_inline proc "contextless" (p: ^Page, at: f32) -> u32 {
	if p.gradient_sharp {
		return css.gradient_color(&p.gradient, at)
	}
	step := (at - p.table_from) / p.table_step
	if p.gradient.repeats {
		step = math.wrap(step, f32(TABLE_MOST - 1))
	}
	return p.table[int(clamp(step, 0, TABLE_MOST - 1) + 0.5) & (TABLE_MOST - 1)]
}

// How far the gradient is at the middle of a pixel, from the upper left corner of its box
@(private)
gradient_at :: #force_inline proc "contextless" (g: ^css.Gradient, x, y: int) -> f32 {
	at := [2]f32{f32(x) + 0.5, f32(y) + 0.5}
	if g.conic { // https://www.w3.org/TR/css-images-4/#conic-gradients
		d := at - g.center
		return math.wrap(math.atan2(d.x, -d.y) / math.TAU - g.start, 1)
	}
	if g.radial {
		d := (at - g.center) * g.way
		return math.sqrt(d.x * d.x + d.y * d.y)
	}
	return at.x * g.way.x + at.y * g.way.y + g.start
}

@(private)
gradient_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, tint := u32(0)) {
	seen := draw.intersect(r, to.clip)
	g := &p.gradient
	for y in seen.y ..< seen.y + seen.h {
		row := to.pixels[y * to.pitch + seen.x:][:max(seen.w, 0)]
		if !g.radial && !g.conic && abs(g.way.x) * f32(r.w) < p.table_step / 2 { // the whole row is of one color
			color := table_color(p, gradient_at(g, 0, y - r.y))
			color = color if tint == 0 else tinted(color, tint)
			for &pixel in row {
				pixel = over(pixel, color)
			}
			continue
		}
		for &pixel, i in row {
			color := table_color(p, gradient_at(g, seen.x + i - r.x, y - r.y))
			pixel = over(pixel, color if tint == 0 else tinted(color, tint))
		}
	}
}

// The background of a box that only its text shows
@(private)
Text_Ground :: struct {
	is_on: bool,
	rect:  draw.Rect,
	style: ^css.Style,
}

// Draws text in the colors of a gradient: first aside as a shape, then through it.
@(private)
text_ground_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, w: ^Written) {
	o := w.o
	s, text, turned, pen, baseline := &p.styles[o.style], o.text, o.turned, w.pen, w.baseline
	ground := &p.text_ground
	far := 4 + (int(text_reach(p, o)) if s.emphasis.shape != .None else 0)
	seen := draw.intersect({r.x - 4, r.y - far, r.w + 8, r.h + 2 * far}, to.clip)
	if seen.w <= 0 || seen.h <= 0 {
		return
	}
	all: [css.GROUNDS_MOST]css.Ground
	has := false
	if css.grounds_of(&p.c, ground.style, &all) > 0 && all[0].paint.count > 0 {
		if g, ok := css.gradient_read(&p.c, ground.style, all[0].paint, {f32(ground.rect.w), f32(ground.rect.h)}); ok {
			gradient_table(p, &g)
			has = true
		}
	}
	plain := ground.style.color[.Background_Color]
	if p.in_group || seen.w * seen.h > GROUP_PIXELS || !has { // one color for all of it
		if has {
			plain = table_color(p, gradient_at(&p.gradient, r.x + r.w / 2 - ground.rect.x, r.y + r.h / 2 - ground.rect.y))
		}
		plain = plain if plain >> 24 > 0 else 0xFF_000000
		text_draw(&p.type, to, s, pen, baseline, text, plain, turned)
		marks_paint(p, to, w, {}, plain)
		return
	}
	aside := draw.surface(&p.group[0][0], seen.w, seen.w, seen.h)
	draw.fill(aside, aside.clip, 0)
	text_draw(&p.type, aside, s, pen - seen.x * 64, baseline - seen.y, text, 0xFF_FFFFFF, turned)
	marks_paint(p, aside, w, {-seen.x, -seen.y}, 0xFF_FFFFFF)
	for y in 0 ..< seen.h {
		for x in 0 ..< seen.w {
			if part := p.group[0][y * seen.w + x] & 255; part > 0 {
				color := table_color(p, gradient_at(&p.gradient, seen.x + x - ground.rect.x, seen.y + y - ground.rect.y))
				pixel := &to.pixels[(seen.y + y) * to.pitch + seen.x + x]
				pixel^ = draw.blend_plain(pixel^, color & 0xFFFFFF, (color >> 24) * part / 255)
			}
		}
	}
}

// -- Shadows --

@(private)
TEXT_BLUR_MOST :: 60 // our choice, in pixels
@(private)
SPREAD_MOST    :: 3 << 20 // our choice: pixels in one painting. Each costs six steps

// The shadows that were read last, as most texts have those of the one before
@(private)
Text_Shadows :: struct {
	of:    css.Style, // only what they depend on
	all:   [css.SHADOWS_MOST]css.Shadow,
	count: int,
	reach: f32,
}

@(private)
shadows_find :: proc "contextless" (p: ^Page, s: ^css.Style) -> ^Text_Shadows {
	m := &p.shadows
	if m.of.text_shadow != s.text_shadow || m.of.size != s.size || m.of.color[.Color] != s.color[.Color] || m.of.near != s.near || m.of.line != s.line || m.of.line_factor != s.line_factor {
		m.of.text_shadow, m.of.size, m.of.color[.Color], m.of.near = s.text_shadow, s.size, s.color[.Color], s.near
		m.of.line, m.of.line_factor = s.line, s.line_factor
		m.count = css.text_shadows_of(&p.c, s, &m.all)
		m.reach = css.shadow_reach(&p.c, s, true)
	}
	return m
}

/*
Draws those of a text with its lines, the last one first. A blurred one is drawn aside, a pixel for each byte of cover, and
then spread three times, which comes near to the curve that is asked for. What is too large for that, or in something that is
drawn aside itself, or comes when enough was blurred for one painting, is not blurred but pale.
https://www.w3.org/TR/css-text-decor-4/#text-shadow-property https://www.w3.org/TR/css-backgrounds-3/#shadow-blur
*/
@(private)
text_shadows_paint :: proc "contextless" (p: ^Page, to: draw.Surface, written: ^Written, s: ^css.Style) {
	r, pen, baseline, text, turned := written.r, written.pen, written.baseline, written.o.text, written.o.turned
	shadows := shadows_find(p, s)
	for i := shadows.count - 1; i >= 0; i -= 1 {
		one := &shadows.all[i]
		x, y := int(math.floor(one.x + 0.5)), int(math.floor(one.y + 0.5))
		switch written.run {
		case .Across:
		case .Down: x, y = y, -x
		case .Up:   x, y = -y, x
		}
		over := draw.Rect{r.x + x, r.y + y, r.w, r.h}
		color := one.color
		if one.blur < 0.5 {
			text_draw(&p.type, to, s, pen + x * 64, baseline + y, text, color, turned)
			lines_paint(p, to, written, LINES_ALL, {x, y}, color)
			marks_paint(p, to, written, {x, y}, color)
			continue
		}
		// https://www.w3.org/TR/filter-effects-1/#feGaussianBlurElement
		deviation := min(one.blur, TEXT_BLUR_MOST) / 2
		wide := max(int(deviation * 3 * 2.5066283 / 4 + 0.5), 1) | 1
		reach := 3 * (wide / 2) + 1
		slack := int(s.size / 2) + 2 // letters can hang out of their box
		seen := draw.intersect({over.x - reach - slack, over.y - reach - slack, over.w + 2 * (reach + slack), over.h + 2 * (reach + slack)}, to.clip)
		if seen.w <= 0 || seen.h <= 0 {
			continue
		}
		// What is not seen itself still shines into what is
		w, h := seen.w + 2 * reach, seen.h + 2 * reach
		if p.in_group || w * h > GROUP_PIXELS || p.spread + w * h > SPREAD_MOST {
			text_draw(&p.type, to, s, pen + x * 64, baseline + y, text, color & 0xFFFFFF | color >> 25 << 24, turned)
			continue
		}
		p.spread += w * h
		aside := draw.surface(&p.group[0][0], w, w, h)
		draw.fill(aside, aside.clip, 0)
		left, top := seen.x - reach, seen.y - reach
		text_draw(&p.type, aside, s, pen + (x - left) * 64, baseline + y - top, text, 0xFF_FFFFFF, turned)
		lines_paint(p, aside, written, LINES_ALL, {x - left, y - top}, 0xFF_FFFFFF)
		marks_paint(p, aside, written, {x - left, y - top}, 0xFF_FFFFFF)
		cover := p.group[0][:w * h]
		for &pixel in cover {
			pixel = (pixel & 255) << 16 // a fraction, so that nothing is lost on the way
		}
		for _ in 0 ..< 3 {
			for row in 0 ..< h {
				line_spread(cover[row * w:], p.group[1][:w], w, 1, wide)
			}
			for column in 0 ..< w {
				line_spread(cover[column:], p.group[1][:h], h, w, wide)
			}
		}
		alpha := color >> 24
		for row in 0 ..< seen.h {
			for column in 0 ..< seen.w {
				if part := (cover[(row + reach) * w + column + reach] >> 8) * alpha / 255 >> 8; part > 0 {
					pixel := &to.pixels[(seen.y + row) * to.pitch + seen.x + column]
					pixel^ = draw.blend_plain(pixel^, color & 0xFFFFFF, part)
				}
			}
		}
	}
}

// Makes each of `count` numbers, a `step` from one to the next, the mean of the `wide` ones around it.
@(private)
line_spread :: proc "contextless" (line, aside: []u32, count, step, wide: int) {
	half := wide / 2
	sum := u32(0) // of at most 57 numbers below 2^24
	for i in 0 ..< count {
		aside[i] = line[i * step]
	}
	for i in 0 ..< min(half, count) {
		sum += aside[i]
	}
	for i in 0 ..< count {
		sum += aside[i + half] if i + half < count else 0
		line[i * step] = sum / u32(wide)
		sum -= aside[i - half] if i >= half else 0
	}
}

/*
Draws those outside of a box, or those inside of it. How dark a pixel is comes from its distance to the edge of the
shape, as if that were straight there: at the end of a blurred corner it is a little off, which one cannot see.
https://www.w3.org/TR/css-backgrounds-3/#shadow-blur
*/
@(private)
shadows_paint :: proc "contextless" (p: ^Page, to: draw.Surface, box: draw.Rect, radii: ^Radii, s: ^css.Style, inset: bool) {
	all: [css.SHADOWS_MOST]css.Shadow
	count := css.shadows_of(&p.c, s, &all)
	for i := count - 1; i >= 0; i -= 1 {
		one := &all[i]
		if one.inset != inset {
			continue
		}
		spread := -one.spread if inset else one.spread
		left, top := f32(box.x) + one.x - spread, f32(box.y) + one.y - spread
		w, h := f32(box.w) + 2 * spread, f32(box.h) + 2 * spread
		if w <= 0 || h <= 0 {
			if inset {
				fill(to, box, one.color)
			}
			continue
		}
		sigma := one.blur / 2 // the standard deviation: #shadow-blur
		reach := one.blur * 1.5 + 1
		round: [4]f32
		for &radius, k in round {
			radius = max(radii[k].x, radii[k].y)
			if radius > 0 || one.blur > 0 {
				radius = max(radius + spread, sigma * 1.2, 0)
			}
			radius = min(radius, w / 2, h / 2)
		}
		// One without blur has corners that bend as those of the box do. (Limit: a blurred one is round)
		is_bent := false
		for &radius in radii {
			is_bent ||= one.blur <= 0.5 && radius.z != 0
		}
		whole := draw.Rect{int(math.floor(left + 0.5)), int(math.floor(top + 0.5)), int(w + 0.5), int(h + 0.5)}
		bent := radii_around(radii^, spread) if spread >= 0 else radii_inside(radii^, -spread, -spread, -spread, -spread)
		area := box
		if !inset {
			area = {int(left - reach) - 1, int(top - reach) - 1, int(w + 2 * reach) + 3, int(h + 2 * reach) + 3}
		}
		seen := draw.intersect(area, to.clip)
		alpha := f32(one.color >> 24)
		center := [2]f32{left + w / 2, top + h / 2}
		for y in seen.y ..< seen.y + seen.h {
			dy := f32(y) + 0.5 - center.y
			for x := seen.x; x < seen.x + seen.w; x += 1 {
				hidden := u32(0) // by the box itself: https://www.w3.org/TR/css-backgrounds-3/#shadow-shape
				if !inset && draw.contains(box, {x, y}) {
					corner := (0 if x < box.x + box.w / 2 else 1) if y < box.y + box.h / 2 else 3 if x < box.x + box.w / 2 else 2
					hidden = corner_cover(box, radii, corner, x, y)
					if hidden == 255 {
						// All up to the corner on the other side is hidden as well
						other := 1 if y < box.y + box.h / 2 else 2
						if stop := box.x + box.w - int(radii[other].x) - 2; x > box.x + int(radii[0].x) && x > box.x + int(radii[3].x) && x < stop {
							x = min(stop, seen.x + seen.w - 1)
						}
						continue
					}
				}
				dx := f32(x) + 0.5 - center.x
				radius := round[(0 if dx < 0 else 1) if dy < 0 else 3 if dx < 0 else 2]
				qx, qy := abs(dx) - w / 2 + radius, abs(dy) - h / 2 + radius
				away := min(max(qx, qy), 0) - radius
				if qx > 0 && qy > 0 {
					away += math.sqrt(qx * qx + qy * qy)
				} else {
					away += max(qx, qy, 0)
				}
				part := clamp(0.5 - away, 0, 1)
				if one.blur > 0.5 {
					part = smooth_step(away / sigma)
				} else if is_bent {
					cover := u32(255 if draw.contains(whole, {x, y}) else 0)
					for corner := 0; corner < 4 && cover > 0; corner += 1 {
						cover = min(cover, corner_cover(whole, &bent, corner, x, y))
					}
					part = f32(cover) / 255
				}
				if inset {
					part = 1 - part
				}
				if level := u32(part * alpha + 0.5) * (255 - hidden) / 255; level > 0 {
					pixel := &to.pixels[y * to.pitch + x]
					pixel^ = draw.blend_plain(pixel^, one.color & 0xFFFFFF, level)
				}
			}
		}
	}
}

// How much of a blurred half is seen that many deviations from its edge: 1 - Phi(x), good to a thousandth
@(private)
smooth_step :: proc "contextless" (x: f32) -> f32 {
	if x <= -3 {
		return 1
	}
	if x >= 3 {
		return 0
	}
	// Abramowitz and Stegun, Handbook of Mathematical Functions, 26.2.18
	a := abs(x)
	d := 1 + a * (0.196854 + a * (0.115194 + a * (0.000344 + a * 0.019527)))
	d *= d
	tail := 0.5 / (d * d)
	return tail if x > 0 else 1 - tail
}

// How much room a run takes in the space of a frame that is around all of it, of what is `shown` there. `nests`: there are
// other spaces in that one.
@(private)
run_area :: proc "contextless" (p: ^Page, first, last: int, space: u16, shown: layout.Rect) -> (area: layout.Rect, nests, ok: bool) {
	x0, y0, x1, y1 := f32(1e9), f32(1e9), f32(-1e9), f32(-1e9)
	for &o in p.outs[first:last] {
		s := &p.seen[o.frame]
		reach := f32(1)
		if o.kind == .Back {
			reach += css.back_reach(&p.c, &p.styles[o.style])
		} else if o.kind == .Text {
			reach += text_reach(p, &o)
		}
		r := cut({o.x + s.shift.x - reach, o.y + s.shift.y - reach, o.w + 2 * reach, o.h + 2 * reach}, s.painted)
		for at := s.effect; at != space && at != 0; {
			f := &p.frames[at]
			outer := &p.seen[f.outer]
			if f.kind == .Filtered && !p.covers {
				r = cut(filtered_area(p, at, r), outer.painted)
			} else if p.seen[at].space == at {
				nests = true
				r = cut(layout.rect_moved(css.flat_of(painted_space(p, at)), r), outer.painted)
			}
			at = outer.effect
		}
		if r = cut(r, shown); r.w > 0 && r.h > 0 {
			x0, y0, x1, y1 = min(x0, r.x), min(y0, r.y), max(x1, r.x + r.w), max(y1, r.y + r.h)
		}
	}
	return {x0, y0, x1 - x0, y1 - y0}, nests, x1 > x0 && y1 > y0
}

@(private)
GROUP_DEPTH :: 3 // our choice, like the next one: transforms in transforms. Each one draws all that is in it twice
@(private)
GROUP_BANDS :: 16

/*
Draws a run aside, on black and on white, so that it is known what can be seen through, and then as its transform wants
it, in bands of rows if there is no room for all of it. What is too large even for that, or too deep within other such runs,
is only shifted. Only what is on the right side of all `cuts` is drawn: see scene.odin.
https://www.w3.org/TR/css-transforms-1/#transform-rendering
*/
@(private)
group_paint :: proc "contextless" (p: ^Page, to: draw.Surface, from, corner: [2]int, first, last: int, effect: u16, depth: int, cuts: [][3]f32 = nil) {
	f := &p.frames[effect]
	m := css.flat_of(painted_space(p, effect))
	back, ok := css.flat_back(m)
	if !ok || f.is_away {
		return
	}
	effect := effect
	// What is seen, in the coordinates inside
	clip := draw.intersect(pixels_of(p.seen[f.outer].painted, from, corner), to.clip)
	if clip.w <= 0 || clip.h <= 0 {
		return
	}
	if css.flat_is_shift(m) && len(cuts) == 0 && max(abs(m[2]), abs(m[5])) < 1e6 {
		run_paint(p, draw.clipped(to, clip), from - {int(math.floor(m[2] + 0.5)), int(math.floor(m[5] + 0.5))}, corner, first, last, effect, depth)
		return
	}
	shown := layout.rect_moved(back, {f32(clip.x - corner.x + from.x), f32(clip.y - corner.y + from.y), f32(clip.w), f32(clip.h)})
	// If all of it is in one more transform, both are done at once, so that its edges are as sharp as with one of them
	for len(cuts) == 0 {
		inner := only_below(p, first, last, effect)
		g := &p.frames[inner]
		if inner == effect || g.kind != .Moved || g.scene != 0 || g.is_away || cut(p.seen[g.outer].painted, shown) != shown {
			break
		}
		both := css.flat_join(css.flat_of(painted_space(p, inner)), m)
		again := css.flat_back(both) or_break
		f, m, back, effect = g, both, again, inner
		shown = layout.rect_moved(back, {f32(clip.x - corner.x + from.x), f32(clip.y - corner.y + from.y), f32(clip.w), f32(clip.h)})
	}
	// The same for the edges of a filter, if all of it is in that
	enlarged := p.enlarged
	defer p.enlarged = enlarged
	if inner := only_below(p, first, last, effect); inner != effect && p.frames[inner].kind == .Filtered && css.flat_is_even(m) && m[1] == 0 && m[3] == 0 && max(abs(m[0]), abs(m[4])) > abs(m[8]) {
		if region, is_one := region_seen(p, inner); is_one {
			p.enlarged = inner
			clip = draw.intersect(clip, pixels_of(layout.rect_moved(m, region), from, corner))
		}
	}
	all, nests, any := run_area(p, first, last, effect, shown)
	if !any {
		return
	}
	left, top := int(math.floor(all.x)), int(math.floor(all.y))
	w, h := int(min(all.x + all.w - f32(left), 1e6)) + 1, int(min(all.y + all.h - f32(top), 1e6)) + 1
	room := GROUP_PIXELS - p.group_used
	if nests && p.group_depth + 1 < GROUP_DEPTH {
		room /= 2
	}
	rows := min(room / w, h)
	if p.group_depth == GROUP_DEPTH || rows < min(h, 2) || h > GROUP_BANDS * rows {
		middle := [2]f64{f64(f.x + f.w / 2), f64(f.y + f.h / 2)}
		if place, seen := css.flat_point(m, middle); seen {
			by := place - middle
			run_paint(p, draw.clipped(to, clip), from - {int(clamp(by.x, -1e6, 1e6)), int(clamp(by.y, -1e6, 1e6))}, corner, first, last, effect, depth)
		}
		return
	}
	used, around := p.group_used, p.in_group
	step := rows if rows == h else rows - 1 // two rows are mixed, so each band has the first one of the next
	for band := 0; band < h; band += step {
		count := min(rows, h - band)
		p.in_group, p.group_used, p.group_depth = true, used + w * count, p.group_depth + 1
		for &buffer, i in p.group {
			aside := draw.surface(&buffer[used], w, w, count)
			draw.fill(aside, aside.clip, 0 if i == 0 else 0xFFFFFF)
			run_paint(p, aside, {left, top + band}, {}, first, last, effect, depth)
		}
		p.in_group, p.group_used, p.group_depth = around, used, p.group_depth - 1
		is_last := band + count == h
		part := Aside {
			black = p.group[0][used:][:w * count], white = p.group[1][used:][:w * count],
			w = w, h = count, left = left, top = top + band,
			low = -1 if band == 0 else 0, high = count if is_last else step,
		}
		area := draw.intersect(pixels_of(layout.rect_moved(m, {f32(left) - 1, f32(top + band) - 1, f32(w) + 2, f32(count) + 2}), from, corner), clip)
		aside_paint(to, area, &part, back, {from.x - corner.x, from.y - corner.y}, cuts)
		if is_last {
			break
		}
	}
}

// The frame that effect_below gives for all of a run, or `effect` if they are in several
@(private = "file")
only_below :: proc "contextless" (p: ^Page, first, last: int, effect: u16) -> u16 {
	inner := effect_below(p, p.outs[first].frame, effect)
	for i in first + 1 ..< last {
		if effect_below(p, p.outs[i].frame, effect) != inner {
			return effect
		}
	}
	return inner
}

@(private)
Aside :: struct {
	black, white: []u32,
	w, h:         int,
	left, top:    int, // of it, in the space inside
	low, high:    int, // the rows that it is for: from the first of them to before the last
}

/*
Each pixel is as what lies under it, at up to 4 x 4 places if that is much. What is made larger keeps its edges: between two
of its pixels only as much is mixed as one on the page has of both.
*/
@(private)
aside_paint :: proc "contextless" (to: draw.Surface, area: draw.Rect, a: ^Aside, back: css.Flat, by: [2]int, cuts: [][3]f32) {
	reach_of :: #force_inline proc "contextless" (back: css.Flat, at: [2]f64, q: f64) -> [2]f64 { // how far one pixel is inside
		x := [2]f64{back[0] - at.x * back[6], back[1] - at.x * back[7]} / q
		y := [2]f64{back[3] - at.y * back[6], back[4] - at.y * back[7]} / q
		return {math.sqrt(x.x * x.x + x.y * x.y), math.sqrt(y.x * y.x + y.y * y.y)}
	}
	is_even := css.flat_is_even(back)
	reach := reach_of(back, {}, back[8]) if is_even else {}
	for row in area.y ..< area.y + area.h {
		columns: for column in area.x ..< area.x + area.w {
			x, y := f64(column + by.x) + 0.5, f64(row + by.y) + 0.5
			for one in cuts {
				if one.x * f32(x) + one.y * f32(y) + one.z < 0 {
					continue columns
				}
			}
			if !is_even {
				at, seen := css.flat_point(back, {x, y})
				if !seen {
					continue
				}
				reach = reach_of(back, at, back[6] * x + back[7] * y + back[8])
			}
			taps := clamp(int(math.ceil(max(reach.x, reach.y) / 2 - 0.01)), 1, 4)
			sum: [4]u32 // red, green, blue and what shows through, times 65536, of all places
			any := false
			for tap in 0 ..< taps * taps {
				off := [2]f64{f64(tap % taps) + 0.5, f64(tap / taps) + 0.5} / f64(taps) - 0.5
				at, seen := css.flat_point(back, {x, y} + off)
				at -= {f64(a.left) + 0.5, f64(a.top) + 0.5}
				if !seen || at.x <= -1 || at.y <= -1 || at.x >= f64(a.w) || at.y >= f64(a.h) {
					sum[3] += 255 << 16
					continue
				}
				sx, sy := int(at.x + 1) - 1, int(at.y + 1) - 1
				if sy < a.low || sy >= a.high {
					if taps == 1 {
						continue columns
					}
					sum[3] += 255 << 16
					continue
				}
				any = true
				mixed :: #force_inline proc "contextless" (part, reach: f64) -> u32 {
					part := clamp((part - 0.5) / reach + 0.5, 0, 1) if reach < 1 && reach > 0 else part
					return u32(part * 256 + 0.5)
				}
				fx, fy := mixed(at.x - f64(sx), reach.x), mixed(at.y - f64(sy), reach.y)
				for part in 0 ..< 4 {
					px, py := sx + part & 1, sy + part >> 1
					weight := (fx if part & 1 == 1 else 256 - fx) * (fy if part >> 1 == 1 else 256 - fy)
					if weight == 0 {
						continue
					}
					if px < 0 || py < 0 || px >= a.w || py >= a.h {
						sum[3] += 255 * weight
						continue
					}
					b, c := a.black[py * a.w + px], a.white[py * a.w + px]
					sum += {b >> 16 & 255, b >> 8 & 255, b & 255, max(c >> 8 & 255, b >> 8 & 255) - b >> 8 & 255} * weight
				}
			}
			if !any {
				continue
			}
			if taps > 1 {
				sum /= u32(taps * taps)
			}
			pixel := &to.pixels[row * to.pitch + column]
			clear := sum[3] >> 16
			mix :: #force_inline proc "contextless" (above, below, clear: u32) -> u32 {
				return min((above + 32768) >> 16 + (below * clear + 127) / 255, 255)
			}
			pixel^ = mix(sum[0], pixel^ >> 16 & 255, clear) << 16 | mix(sum[1], pixel^ >> 8 & 255, clear) << 8 | mix(sum[2], pixel^ & 255, clear)
		}
	}
}

BAR_WIDE :: 6 // our choice
BAR_THIN :: 4

// How far a box is scrolled, at its edges
@(private)
bars_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, frame: u16) {
	f := &p.frames[frame]
	// https://www.w3.org/TR/css-scrollbars-1/#scrollbar-width
	width := p.styles[f.style].word[.Scrollbar_Width]
	if width == .None {
		return
	}
	wide := BAR_THIN if width == .Thin else BAR_WIDE
	at: [2]f32
	if one := scroll_of(p, f.node, false); one != nil {
		at = one.at
	}
	COLOR :: 0x90_808080
	if scrolls_so(p, f, 1) {
		length := max(int(f32(r.h) * f.h / f.all_h), min(16, r.h))
		fill(to, {r.x + r.w - wide, r.y + int(f32(r.h - length) * at.y / (f.all_h - f.h)), wide - 1, length}, COLOR)
	}
	if scrolls_so(p, f, 0) {
		length := max(int(f32(r.w) * f.w / f.all_w), min(16, r.w))
		fill(to, {r.x + int(f32(r.w - length) * at.x / (f.all_w - f.w)), r.y + r.h - wide, length, wide - 1}, COLOR)
	}
}
