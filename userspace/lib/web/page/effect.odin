package page

import "lib:draw"
import "lib:math"
import "lib:web/css"
import "lib:web/layout"

// Effects on all that is in a box: corners that are round, and transforms that are more than a shift.

GROUP_PIXELS  :: 256 << 10 // our choice, like the next one: of what is drawn aside to be scaled or turned
CORNER_PIXELS :: 64 << 10

// Of the four corners, from the upper left one on: how far each reaches across and down
Radii :: [4][2]f32

@(private)
is_rounded :: proc "contextless" (s: ^css.Style) -> bool {
	for i in 0 ..< 4 {
		if v := s.length[css.Lengths(int(css.Lengths.Radius_Top_Left) + i)]; v.px > 0.5 || v.part > 0 {
			return true
		}
	}
	return false
}

// https://www.w3.org/TR/css-backgrounds-3/#corner-overlap
@(private)
radii_of :: proc "contextless" (s: ^css.Style, w, h: f32) -> (radii: Radii) {
	for &one, i in radii {
		v := s.length[css.Lengths(int(css.Lengths.Radius_Top_Left) + i)]
		one = {max(v.px + f32(v.part) * w / 10000, 0), max(v.px + f32(v.part) * h / 10000, 0)}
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
		one *= factor
	}
	return
}

// Those of a box that lies inside of another by that much at each side
@(private)
radii_inside :: proc "contextless" (radii: Radii, top, right, bottom, left: f32) -> Radii {
	r := radii
	less := Radii{{left, top}, {right, top}, {right, bottom}, {left, bottom}}
	for &one, i in r {
		one -= less[i]
		if one.x <= 0 || one.y <= 0 {
			one = {}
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
	radii := radii_of(s, f.w + border[int(css.Side.Left)] + border[int(css.Side.Right)], f.h + border[int(css.Side.Top)] + border[int(css.Side.Bottom)])
	radii = radii_inside(radii, border[int(css.Side.Top)], border[int(css.Side.Right)], border[int(css.Side.Bottom)], border[int(css.Side.Left)])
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
Draws the corners of a border, where two sides meet and where they are round, and says how much of the sides that took.
Those that are square and of one color are left to the sides. https://www.w3.org/TR/css-backgrounds-3/#corner-transitions
*/
@(private)
border_corners :: proc "contextless" (to: draw.Surface, r: draw.Rect, radii: ^Radii, border: [css.Side]int, s: ^css.Style) -> (zones: [4][2]int) {
	inner := draw.Rect{r.x + border[.Left], r.y + border[.Top], r.w - border[.Left] - border[.Right], r.h - border[.Top] - border[.Bottom]}
	inside := radii_inside(radii^, f32(border[.Top]), f32(border[.Right]), f32(border[.Bottom]), f32(border[.Left]))
	for i in 0 ..< 4 {
		beside := css.Side.Left if i == 0 || i == 3 else css.Side.Right
		above := css.Side.Top if i < 2 else css.Side.Bottom
		wide, high := border[beside], border[above]
		ink_beside, ink_above := border_ink(s, beside), border_ink(s, above)
		if wide == 0 && high == 0 || radii[i] == {} && (ink_beside == ink_above || wide == 0 || high == 0) {
			continue
		}
		zone := [2]int{min(max(wide, int(radii[i].x + 0.99)), r.w), min(max(high, int(radii[i].y + 0.99)), r.h)}
		zones[i] = zone
		at := draw.Rect{r.x if beside == .Left else r.x + r.w - zone.x, r.y if above == .Top else r.y + r.h - zone.y, zone.x, zone.y}
		seen := draw.intersect(at, to.clip)
		slope := math.sqrt(f32(wide * wide + high * high))
		for y in seen.y ..< seen.y + seen.h {
			for x in seen.x ..< seen.x + seen.w {
				part := u32(255)
				if draw.contains(inner, {x, y}) {
					part = 255 - corner_cover(inner, &inside, i, x, y)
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
text_ground_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, s: ^css.Style, pen, baseline: int, text: string, turned: bool) {
	ground := &p.text_ground
	seen := draw.intersect({r.x - 4, r.y - 4, r.w + 8, r.h + 8}, to.clip)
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
		text_draw(&p.type, to, s, pen, baseline, text, plain if plain >> 24 > 0 else 0xFF_000000, turned)
		return
	}
	aside := draw.surface(&p.group[0][0], seen.w, seen.w, seen.h)
	draw.fill(aside, aside.clip, 0)
	text_draw(&p.type, aside, s, pen - seen.x * 64, baseline - seen.y, text, 0xFF_FFFFFF, turned)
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
	if m.of.text_shadow != s.text_shadow || m.of.size != s.size || m.of.used != s.used || m.of.color[.Color] != s.color[.Color] || m.of.near != s.near || m.of.line != s.line || m.of.line_factor != s.line_factor {
		m.of.text_shadow, m.of.size, m.of.color[.Color], m.of.near = s.text_shadow, s.size, s.color[.Color], s.near
		m.of.line, m.of.line_factor, m.of.used = s.line, s.line_factor, s.used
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
		over := draw.Rect{r.x + x, r.y + y, r.w, r.h}
		color := one.color
		if one.blur < 0.5 {
			text_draw(&p.type, to, s, pen + x * 64, baseline + y, text, color, turned)
			lines_paint(p, to, written, LINES_ALL, {x, y}, color)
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
/*
Draws a run aside, on black and on white, so that it is known what can be seen through, and then as its transform wants
it. What is too large for that, or within another such run, is only shifted.
https://www.w3.org/TR/css-transforms-1/#transform-rendering
*/
@(private)
group_paint :: proc "contextless" (p: ^Page, to: draw.Surface, from, corner: [2]int, first, last: int, effect: u16, depth: int) {
	f := &p.frames[effect]
	m := out_of_space(p, effect)
	back, ok := matrix_back(m)
	if !ok {
		return
	}
	// What is seen, in the coordinates inside
	clip := draw.intersect(pixels_of(p.seen[f.outer].clip, from, corner), to.clip)
	if clip.w <= 0 || clip.h <= 0 {
		return
	}
	shown := layout.rect_moved(back, {f32(clip.x - corner.x + from.x), f32(clip.y - corner.y + from.y), f32(clip.w), f32(clip.h)})
	x0, y0, x1, y1 := f32(1e9), f32(1e9), f32(-1e9), f32(-1e9)
	for &o in p.outs[first:last] {
		s := &p.seen[o.frame]
		reach := f32(1)
		if o.kind == .Back && p.styles[o.style].shadowed {
			reach += css.shadow_reach(&p.c, &p.styles[o.style])
		} else if o.kind == .Text {
			reach += text_reach(p, &o)
		}
		r := layout.Rect{o.x + s.shift.x - reach, o.y + s.shift.y - reach, o.w + 2 * reach, o.h + 2 * reach}
		if s.space == effect {
			r = cut(cut(r, s.clip), shown)
		}
		if r.w > 0 && r.h > 0 {
			x0, y0, x1, y1 = min(x0, r.x), min(y0, r.y), max(x1, r.x + r.w), max(y1, r.y + r.h)
		}
	}
	if x1 <= x0 || y1 <= y0 {
		return
	}
	left, top := int(math.floor(x0)), int(math.floor(y0))
	w, h := int(min(x1 - f32(left), 1e6)) + 1, int(min(y1 - f32(top), 1e6)) + 1
	if p.in_group || w * h > GROUP_PIXELS {
		middle := [2]f32{f.x + f.w / 2, f.y + f.h / 2}
		by := through(m, middle) - middle
		run_paint(p, to, from - {int(by.x), int(by.y)}, corner, first, last, effect, depth)
		return
	}
	p.in_group = true
	for &buffer, i in p.group {
		aside := draw.surface(&buffer[0], w, w, h)
		draw.fill(aside, aside.clip, 0 if i == 0 else 0xFFFFFF)
		run_paint(p, aside, {left, top}, {}, first, last, effect, depth)
	}
	p.in_group = false
	area := draw.intersect(pixels_of(layout.rect_moved(m, {f32(left), f32(top), f32(w), f32(h)}), from, corner), clip)
	black, white := p.group[0][:w * h], p.group[1][:w * h]
	for row in area.y ..< area.y + area.h {
		for column in area.x ..< area.x + area.w {
			at := through(back, {f32(column - corner.x + from.x) + 0.5, f32(row - corner.y + from.y) + 0.5}) - {f32(left) + 0.5, f32(top) + 0.5}
			if at.x <= -1 || at.y <= -1 || at.x >= f32(w) || at.y >= f32(h) {
				continue
			}
			sx, sy := int(at.x + 1) - 1, int(at.y + 1) - 1
			fx, fy := u32((at.x - f32(sx)) * 256), u32((at.y - f32(sy)) * 256)
			sum: [4]u32 // red, green, blue and what shows through, times 65536
			for part in 0 ..< 4 {
				px, py := sx + part & 1, sy + part >> 1
				weight := (fx if part & 1 == 1 else 256 - fx) * (fy if part >> 1 == 1 else 256 - fy)
				if px < 0 || py < 0 || px >= w || py >= h {
					sum[3] += 255 * weight
					continue
				}
				b, c := black[py * w + px], white[py * w + px]
				sum += {b >> 16 & 255, b >> 8 & 255, b & 255, max(c >> 8 & 255, b >> 8 & 255) - b >> 8 & 255} * weight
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
