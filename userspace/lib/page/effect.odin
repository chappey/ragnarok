package page

import "lib:css"
import "lib:draw"
import "lib:layout"
import "lib:math"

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
	begin := p.corner_count
	kept: [4]draw.Rect
	for i in 0 ..< 4 {
		r := draw.intersect(corner_rect(box, &radii, i), to.clip)
		if r.w <= 0 || r.h <= 0 || p.corner_count + r.w * r.h > CORNER_PIXELS {
			continue
		}
		kept[i] = r
		for row in r.y ..< r.y + r.h {
			copy(p.corners[p.corner_count:][:r.w], to.pixels[row * to.pitch + r.x:][:r.w])
			p.corner_count += r.w
		}
	}
	run_paint(p, to, from, corner, first, last, effect, depth)
	at := begin
	for r, i in kept {
		for row in r.y ..< r.y + r.h {
			for column in r.x ..< r.x + r.w {
				if cover := corner_cover(box, &radii, i, column, row); cover < 255 {
					pixel := &to.pixels[row * to.pitch + column]
					pixel^ = draw.blend_plain(p.corners[at], pixel^, cover)
				}
				at += 1
			}
		}
	}
	p.corner_count = begin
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
		r := layout.Rect{o.x + s.shift.x - 1, o.y + s.shift.y - 1, o.w + 2, o.h + 2}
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

// How far a box is scrolled, at its edges
@(private)
bars_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, frame: u16) {
	f := &p.frames[frame]
	at: [2]f32
	if one := scroll_of(p, f.node, false); one != nil {
		at = one.at
	}
	COLOR :: 0x90_808080
	if scrolls_so(p, f, 1) {
		length := max(int(f32(r.h) * f.h / f.all_h), min(16, r.h))
		fill(to, {r.x + r.w - BAR_WIDE, r.y + int(f32(r.h - length) * at.y / (f.all_h - f.h)), BAR_WIDE - 1, length}, COLOR)
	}
	if scrolls_so(p, f, 0) {
		length := max(int(f32(r.w) * f.w / f.all_w), min(16, r.w))
		fill(to, {r.x + int(f32(r.w - length) * at.x / (f.all_w - f.w)), r.y + r.h - BAR_WIDE, length, BAR_WIDE - 1}, COLOR)
	}
}
