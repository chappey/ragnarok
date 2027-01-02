package page

import "lib:draw"
import "lib:dsa"
import "lib:draw/font"
import "lib:draw/svg"
import "lib:strings"
import "lib:web/css"
import "lib:web/html"
import "lib:web/layout"

// What there is of a picture. Its pixels have 0xAARRGGBB, and can be fewer than it has itself; none: only its size is
// known.
Picture :: struct {
	using surface: draw.Surface,
	whole:         [2]int, // width and height
	loose:         svg.Loose, // what a drawing does not say about that
}

Picture_Ask :: struct {
	node:  Id, // the element that shows it, or 0
	url:   string, // or this address, of the sheet with that number
	sheet: int,
	size:  [2]int, // in which it will be drawn, for a drawing. 0: only the size is asked for
	color: u32, // of the text around a drawing in the page
}

// The picture that is asked for. False if there is none (yet).
Picture_Of :: #type proc "contextless" (user_ptr: rawptr, ask: Picture_Ask) -> (picture: Picture, ok: bool)

FOCUS :: u32(0x3584E4) // our choice: around what has the keyboard

// Draws the part of the page that begins at x and y into the clip of a surface.
paint :: proc "contextless" (p: ^Page, to: draw.Surface, x, y: int) {
	area := to.clip
	look(p, {f32(x), f32(y), f32(area.w), f32(area.h)})
	is_cut := p.has_page && p.styles[p.d.nodes[p.d.html].user].clips != .None // then its background comes with what is in <html>
	draw.fill(to, area, p.l.ground & 0xFFFFFF if p.has_page && !is_cut else 0xFFFFFF)
	p.corner_count, p.in_group, p.text_ground, p.window = 0, false, {}, area
	p.spread, p.shadows = 0, {}
	p.group_used, p.group_depth, p.piece_count = 0, 0, 0
	rest := p.outs[p.l.out_count:]
	p.layers, p.covers = {memory = ([^]u8)(raw_data(rest))[:len(rest) * size_of(layout.Out)]}, false
	shapes_ask(p)
	if p.has_page && p.l.ground_style != 0 && !is_cut {
		ground_picture(p, to, pixels_of(p.l.ground_at, {x, y}, {area.x, area.y}), &p.styles[p.l.ground_style])
	}
	backdrops_paint(p, to, nil, {x, y}, {area.x, area.y}, 0, p.l.out_count, 0, 0)
}

/*
Draws a part of the list. `from` is the place that is seen at `corner`, a pixel of the surface. `effect` is the
innermost frame whose rounding or transform is already being taken care of.
*/
@(private)
run_paint :: #force_no_inline proc "contextless" (p: ^Page, to: draw.Surface, from, corner: [2]int, first, last: int, effect: u16, depth: int) {
	mark := 0
	area := draw.Rect{corner.x, corner.y, to.clip.x + to.clip.w - corner.x, to.clip.y + to.clip.h - corner.y}
	for i := first; i < last; {
		o := &p.outs[i]
		if below := effect_below(p, o.frame, effect); below != effect && depth < 8 {
			if scene := p.frames[below].scene; scene != 0 {
				i = scene_paint(p, to, from, corner, i, last, effect, scene, depth + 1)
				continue
			}
			end := i + 1
			for end < last && effect_below(p, p.outs[end].frame, effect) == below {
				end += 1
			}
			#partial switch p.frames[below].kind {
			case .Moved:    group_paint(p, to, from, corner, i, end, below, depth + 1)
			case .Filtered: filter_paint(p, {to, nil}, from, corner, i, end, below, depth + 1)
			case:           rounded_paint(p, to, from, corner, i, end, below, depth + 1)
			}
			i = end
			continue
		}
		s := &p.seen[o.frame]
		moved := o^
		moved.x += s.shift.x
		moved.y += s.shift.y
		clip := pixels_of(s.painted, from, corner)
		if seen := draw.intersect(draw.intersect(clip, to.clip), area); seen.w > 0 && seen.h > 0 {
			out_paint(p, to, seen, from.x, from.y, area, &moved, i, &mark)
		}
		i += 1
	}
}

// The outermost frame around a frame, below `effect`, that has an effect itself
@(private)
effect_below :: #force_inline proc "contextless" (p: ^Page, frame, effect: u16) -> u16 {
	at := p.seen[frame].effect
	for at != effect && at != 0 {
		above := p.seen[p.frames[at].outer].effect
		if above == effect || above == 0 {
			break
		}
		at = above
	}
	return at if at != 0 else effect
}

@(private)
pixels_of :: proc "contextless" (r: layout.Rect, from, corner: [2]int) -> (to: draw.Rect) {
	to.x, to.y = at_pixel(r.x, from.x, corner.x), at_pixel(r.y, from.y, corner.y)
	to.w, to.h = at_pixel(r.x + r.w, from.x, corner.x) - to.x, at_pixel(r.y + r.h, from.y, corner.y) - to.y
	return
}

@(private)
out_paint :: proc "contextless" (p: ^Page, to: draw.Surface, seen: draw.Rect, x, y: int, area: draw.Rect, o: ^layout.Out, i: int, mark: ^int) {
	reach := f32(2)
	if o.kind == .Back {
		reach += css.back_reach(&p.c, &p.styles[o.style])
	}
	s := &p.styles[o.style]
	if o.kind == .Text || o.kind == .Marker {
		reach += text_reach(p, o)
	}
	if .Shared in o.ends {
		reach += max(s.length[.Border_Top_Width].px, s.length[.Border_Bottom_Width].px) / 2
	}
	if top := f32(y + seen.y - area.y); o.y + o.h + reach < top || o.y - reach > top + f32(seen.h) {
		return
	}
	into := to
	into.clip = seen
	r: draw.Rect
	r.x, r.y = at_pixel(o.x, x, area.x), at_pixel(o.y, y, area.y)
	r.w, r.h = at_pixel(o.x + o.w, x, area.x) - r.x, at_pixel(o.y + o.h, y, area.y) - r.y
	switch o.kind {
	case .Back:
		if o.gap_w > 0 && o.gap_x > o.x && .Part not_in o.ends { // twice, on both sides of the legend, whose own part has no border
			thick := int(s.length[.Border_Top_Width].px) + 1
			from, to_ := at_pixel(o.gap_x, x, area.x), at_pixel(o.gap_x + o.gap_w, x, area.x)
			for part in ([3]draw.Rect{{r.x, r.y, from - r.x, thick}, {to_, r.y, r.x + r.w - to_, thick}, {r.x, r.y + thick, r.w, r.h - thick}}) {
				back_paint(p, draw.clipped(into, part), r, r, s, o.ends, o.frame)
			}
			return
		}
		around := r
		if .Part in o.ends {
			ground: draw.Rect
			ground.x, ground.y = at_pixel(o.gap_x, x, area.x), at_pixel(o.baseline, y, area.y)
			ground.w = at_pixel(o.gap_x + o.gap_w, x, area.x) - ground.x
			ground.h = at_pixel(o.baseline + o.gap_h, y, area.y) - ground.y
			temp := dsa.arena_temp_begin(&p.layers)
			defer dsa.arena_temp_end(temp)
			cell := &p.styles[o.ink]
			cover: Shape_Cover
			is_shaped := false
			if css.has_border_shape(&p.c, cell) {
				cover, is_shaped = shape_keep(p, into, cell, r, r)
			}
			fill(into, r, s.color[.Background_Color])
			ground_picture(p, draw.clipped(into, r), ground, s, o.frame)
			if is_shaped {
				shape_put(into, &cover, cover.outer)
			}
			return
		}
		if .Shared in o.ends {
			left, top := o.x - s.length[.Border_Left_Width].px / 2, o.y - s.length[.Border_Top_Width].px / 2
			around.x, around.y = at_pixel(left, x, area.x), at_pixel(top, y, area.y)
			around.w = at_pixel(o.x + o.w + s.length[.Border_Right_Width].px / 2, x, area.x) - around.x
			around.h = at_pixel(o.y + o.h + s.length[.Border_Bottom_Width].px / 2, y, area.y) - around.y
		}
		back_paint(p, into, r, around, s, o.ends, o.frame)
	case .Text:
		if o.run == .Across {
			text_paint(p, into, o, i, mark, {x, y}, {area.x, area.y})
		} else {
			turned_paint(p, into, r, o, i, mark, {x, y}, {area.x, area.y})
		}
	case .Picture: picture_paint(p, into, r, s, o.node)
	case .Control: control_paint(p, into, r, s, o.node)
	case .Marker: marker_paint(p, into, r, s, o, {x, y}, {area.x, area.y})
	case .Bars: bars_paint(p, into, r, o.inner)
	case .Filter: // what it does is done by filter.odin
		if p.covers {
			cover_paint(p, into, r, s)
		}
	case .Rule: // https://www.w3.org/TR/css-multicol-1/#column-gaps-and-rules
		side := css.Side.Bottom if o.turned else .Left
		line := css.Word.Ridge if o.line == .Inset else .Groove if o.line == .Outset else o.line // as in borders that collapse
		side_paint(into, r, side, max(r.h if o.turned else r.w, 1), line, ink_of(o.ink, line, side))
	case .Outline: // https://www.w3.org/TR/css-ui-4/#outline-props
		line := css.rare_of(&p.c, s).outline
		w := max(int(line.width + 0.5), 1)
		sides := [css.Side]draw.Rect {
			.Top = {r.x, r.y, r.w, w}, .Bottom = {r.x, r.y + r.h - w, r.w, w},
			.Left = {r.x, r.y + w, w, r.h - 2 * w}, .Right = {r.x + r.w - w, r.y + w, w, r.h - 2 * w},
		}
		radii: Radii
		kept: Corners
		if is_rounded(s) { // it goes around the corners as the border does
			out := line.width + line.offset
			own := radii_of(&p.c, s, f32(r.w) - 2 * out, f32(r.h) - 2 * out)
			inside := radii_around(own, line.offset)
			radii = radii_around(own, out)
			kept = corners_keep(p, into, r, &radii)
			inks: [css.Side]u32
			for side in css.Side {
				inks[side] = ink_of(line.color, line.style, side)
			}
			zones := border_corners(into, r, &radii, &inside, {.Top = w, .Right = w, .Bottom = w, .Left = w}, inks)
			if zones != {} {
				for &zone in zones {
					zone = {max(zone.x, w), max(zone.y, w)} if zone != {} else {0, w}
				}
				sides = {
					.Top = {r.x + zones[0].x, r.y, r.w - zones[0].x - zones[1].x, w},
					.Bottom = {r.x + zones[3].x, r.y + r.h - w, r.w - zones[3].x - zones[2].x, w},
					.Left = {r.x, r.y + zones[0].y, w, r.h - zones[0].y - zones[3].y},
					.Right = {r.x + r.w - w, r.y + zones[1].y, w, r.h - zones[1].y - zones[2].y},
				}
			}
		}
		for place, side in sides {
			side_paint(into, place, side, w, line.style, ink_of(line.color, line.style, side))
		}
		corners_put(p, into, r, &radii, &kept)
	}
}

@(private)
at_pixel :: #force_inline proc "contextless" (v: f32, scroll, corner: int) -> int {
	if v > -1000 {
		return int(min(v, 1e8) + 1024.5) - 1024 - scroll + corner
	}
	half := max(v, -1e6) + 0.5 // a page that begins at the right goes on there
	at := int(half)
	return at - int(f32(at) > half) - scroll + corner
}

// Fills with a color that can be partly clear.
@(private)
fill :: proc "contextless" (to: draw.Surface, r: draw.Rect, color: u32) {
	alpha := color >> 24
	if alpha == 255 {
		draw.fill(to, r, color & 0xFFFFFF)
		return
	}
	if alpha == 0 {
		return
	}
	seen := draw.intersect(r, to.clip)
	for row in seen.y ..< seen.y + seen.h {
		for &pixel in to.pixels[row * to.pitch + seen.x:][:max(seen.w, 0)] {
			pixel = draw.blend_plain(pixel, color & 0xFFFFFF, alpha)
		}
	}
}

// A text with the lines and marks at it, which runs across on `to`. `scroll` is the place that is seen at `corner`, and `run` which way the
// text runs on the page.
@(private = "file")
text_paint :: proc "contextless" (p: ^Page, into: draw.Surface, o: ^layout.Out, i: int, mark: ^int, scroll, corner: [2]int, run := layout.Run.Across) {
	s := &p.styles[o.style]
	r: draw.Rect
	r.x, r.y = at_pixel(o.x, scroll.x, corner.x), at_pixel(o.y, scroll.y, corner.y)
	r.w, r.h = at_pixel(o.x + o.w, scroll.x, corner.x) - r.x, at_pixel(o.y + o.h, scroll.y, corner.y) - r.y
	for mark^ < p.mark_count && p.marks[mark^].out < u32(i) {
		mark^ += 1
	}
	for at := mark^; at < p.mark_count && p.marks[at].out == u32(i); at += 1 {
		m := p.marks[at]
		from := f32(part_wide(&p.type, s, o, 0, int(m.from))) / 64
		wide := f32(part_wide(&p.type, s, o, int(m.from), int(m.to))) / 64
		from = o.w - from - wide if o.turned else from
		left := at_pixel(o.x + from, scroll.x, corner.x)
		draw.fill(into, {left, r.y, at_pixel(o.x + from + wide, scroll.x, corner.x) - left, r.h}, m.color)
	}
	baseline := at_pixel(o.y + o.baseline, scroll.y, corner.y)
	color := s.color[.Color]
	if o.w > 0 && max(o.plain[0], o.plain[1]) >= o.w { // only spaces at an end of a line: not even a font without them shows something
		return
	}
	lined := r // where the lines at it go
	lined.x = at_pixel(o.x + o.plain[0], scroll.x, corner.x)
	lined.w = max(at_pixel(o.x + o.w - o.plain[1], scroll.x, corner.x) - lined.x, 0)
	pen := int((o.x - f32(scroll.x)) * 64) + corner.x * 64
	w := Written{o = o, r = lined, pen = pen, baseline = baseline, from = scroll, corner = corner, run = run}
	if s.text_shadow.count > 0 {
		text_shadows_paint(p, into, &w, s)
	}
	// https://www.w3.org/TR/css-text-decor-4/#painting-order
	lines_paint(p, into, &w, {.Underline, .Overline})
	if color >> 24 == 0 && p.text_ground.is_on && draw.intersect(r, p.text_ground.rect).w > 0 {
		text_ground_paint(p, into, r, &w)
	} else {
		from, to := 0, len(o.text)
		if max(o.plain[0], o.plain[1]) > 0 { // what is not there at an end of a line is not shown as missing either
			from, to = layout.text_solid(o.text)
			from = from if o.plain[1 if o.turned else 0] > 0 else 0
			to = to if o.plain[0 if o.turned else 1] > 0 else len(o.text)
		}
		left := o.text[to:] if o.turned else o.text[:from]
		text_draw(&p.type, into, s, pen + text_wide(&p.type, s, left), baseline, o.text[from:to], color, o.turned)
	}
	marks_paint(p, into, &w)
	lines_paint(p, into, &w, {.Through})
}

/*
Draws a text whose line runs down or up. What it is drawn on is turned aside so that the line runs across, and back behind it, so that all
that can be at a text only has to know that way. If there is not enough memory for that, it is done piece by piece.
Limit: a gradient that only the text shows is not turned.
*/
@(private = "file")
turned_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, o: ^layout.Out, i: int, mark: ^int, scroll, corner: [2]int) {
	temp := dsa.arena_temp_begin(&p.layers)
	defer dsa.arena_temp_end(temp)
	reach := int(text_reach(p, o) + p.styles[o.style].size) + 2 // letters can hang out of their box
	seen := draw.intersect({r.x - reach, r.y - reach, r.w + 2 * reach, r.h + 2 * reach}, to.clip)
	if seen.w <= 0 || seen.h <= 0 {
		return
	}
	rows := min((len(p.layers.memory) - p.layers.used - 16) / size_of(u32) / seen.w, seen.h)
	if rows <= 0 {
		return
	}
	pixels := dsa.arena_reserve(&p.layers, rows * seen.w * size_of(u32), 16)
	if pixels == nil {
		return
	}
	drawn, ground := font.g_drawn, p.text_ground.rect
	font.g_drawn = nil // what it says of places would be wrong
	defer font.g_drawn, p.text_ground.rect = drawn, ground
	line := layout.in_line(o)
	for top := seen.y; top < seen.y + seen.h; top += rows {
		piece := draw.Rect{seen.x, top, seen.w, min(rows, seen.y + seen.h - top)}
		aside := draw.surface(([^]u32)(raw_data(pixels)), piece.h, piece.h, piece.w)
		pixels_turn(to, aside, piece, o.run, false)
		from := scroll + {piece.x, piece.y} - corner // on the page
		p.text_ground.rect = {ground.y - piece.y, piece.x + piece.w - ground.x - ground.w, ground.h, ground.w}
		if o.run == .Down {
			from = {from.y, layout.TURN_FROM - from.x - piece.w}
		} else {
			p.text_ground.rect.x, p.text_ground.rect.y = piece.y + piece.h - ground.y - ground.h, ground.x - piece.x
			from = {layout.TURN_FROM - from.y - piece.h, from.x}
		}
		text_paint(p, aside, &line, i, mark, from, {}, o.run)
		pixels_turn(to, aside, piece, o.run, true)
	}
}

// Copies the pixels in `r` to a surface that is turned, or `back` from there.
@(private = "file")
pixels_turn :: proc "contextless" (to, aside: draw.Surface, r: draw.Rect, run: layout.Run, back: bool) {
	for row in 0 ..< r.h {
		line := to.pixels[(r.y + row) * to.pitch + r.x:][:r.w]
		at, step := (r.w - 1) * aside.pitch + row, -aside.pitch // the right side is above
		if run == .Up {
			at, step = r.h - 1 - row, aside.pitch
		}
		for &pixel in line {
			if back {
				pixel = aside.pixels[at]
			} else {
				aside.pixels[at] = pixel
			}
			at += step
		}
	}
}

// The background of a box, and its borders on the inside of `around`
@(private)
back_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r, around: draw.Rect, s: ^css.Style, ends: bit_set[layout.End; u16], frame: u16, is_shaped := false) {
	if around.w <= 0 || around.h <= 0 {
		if ends & {.Bare, .Shared} == {} { // the picture of a border can be there without one
			border_image_paint(p, to, around, {}, s, ends)
		}
		return
	}
	if !is_shaped && css.has_border_shape(&p.c, s) {
		temp := dsa.arena_temp_begin(&p.layers)
		defer dsa.arena_temp_end(temp)
		cover, ok := shape_keep(p, to, s, r, r)
		back_paint(p, to, r, around, s, ends, frame, true)
		if ok {
			shape_border(to, &cover, s)
			shape_put(to, &cover, cover.outer)
		}
		return
	}
	border: [css.Side]int
	for side in css.Side {
		wide := s.length[css.Lengths(int(css.Lengths.Border_Top_Width) + int(side))].px
		border[side] = max(int(wide + 0.5), 1) if wide > 0 else 0
	}
	if .Bare in ends {
		border = {}
	}
	if .Left not_in ends {
		border[.Left] = 0
	}
	if .Right not_in ends {
		border[.Right] = 0
	}
	if .Goes_Above in ends {
		border[.Top] = 0
	}
	if .Goes_Below in ends {
		border[.Bottom] = 0
	}
	color := s.color[.Background_Color]
	radii: Radii
	kept: Corners
	round := is_rounded(s) && !is_shaped
	if round {
		radii = radii_of(&p.c, s, f32(r.w), f32(r.h))
		if .Left not_in ends {
			radii[0], radii[3] = {}, {}
		}
		if .Right not_in ends {
			radii[1], radii[2] = {}, {}
		}
		if .Goes_Above in ends {
			radii[0], radii[1] = {}, {}
		}
		if .Goes_Below in ends {
			radii[2], radii[3] = {}, {}
		}
	}
	if s.shadowed {
		shadows_paint(p, to, r, &radii, s, false)
	}
	if round {
		kept = corners_keep(p, to, r, &radii)
	}
	if css.is_text_ground(&p.c, s) {
		p.text_ground.is_on, p.text_ground.rect, p.text_ground.style = true, r, s
		return
	}
	if s.masked {
		mask_paint(p, to, r, s)
		color = 0
	}
	inner := draw.Rect{around.x + border[.Left], around.y + border[.Top], around.w - border[.Left] - border[.Right], around.h - border[.Top] - border[.Bottom]}
	if (color >> 24 > 0 || s.picture.count > 0) && s != &p.styles[p.l.ground_style] { // that one is there already
		origin, clip := css.ground_boxes(&p.c, s)
		within := ground_box(r, inner, s, clip)
		// One that ends inside of the border is round as the border is there. https://www.w3.org/TR/css-backgrounds-3/#corner-shaping
		is_less := round && within != r
		less: Radii
		left: Corners
		if is_less {
			less = radii_inside(radii, f32(within.y - r.y), f32(r.x + r.w - within.x - within.w), f32(r.y + r.h - within.y - within.h), f32(within.x - r.x))
			left = corners_keep(p, to, within, &less)
		}
		fill(to, within, color)
		ground_picture(p, draw.clipped(to, within), ground_box(r, inner, s, origin), s, frame)
		if is_less {
			corners_put(p, to, within, &less, &left)
		}
	}
	if s.shadowed {
		inside := radii_inside(radii, f32(border[.Top]), f32(border[.Right]), f32(border[.Bottom]), f32(border[.Left]))
		shadows_paint(p, to, inner, &inside, s, true)
	}
	if is_shaped { // its border is for whoever asks
		return
	}
	if css.has_border_image(&p.c, s) && ends & {.Bare, .Shared} == {} {
		if round { // the corners do not cut that picture
			corners_put(p, to, r, &radii, &kept)
		}
		if border_image_paint(p, to, around, border, s, ends) {
			return
		}
	}
	inks: [css.Side]u32
	for side in css.Side {
		inks[side] = border_ink(s, side)
	}
	edge := radii_inside(radii, f32(border[.Top]), f32(border[.Right]), f32(border[.Bottom]), f32(border[.Left]))
	zones := border_corners(to, around, &radii, &edge, border, inks)
	for side in css.Side {
		w := border[side]
		if w == 0 {
			continue
		}
		style := s.word[css.Words(int(css.Words.Border_Top_Style) + int(side))]
		line: draw.Rect
		switch side {
		case .Top:    line = {around.x + zones[0].x, around.y, around.w - zones[0].x - zones[1].x, w}
		case .Bottom: line = {around.x + zones[3].x, around.y + around.h - w, around.w - zones[3].x - zones[2].x, w}
		case .Left:   line = {around.x, around.y + zones[0].y, w, around.h - zones[0].y - zones[3].y}
		case .Right:  line = {around.x + around.w - w, around.y + zones[1].y, w, around.h - zones[1].y - zones[2].y}
		}
		less: [2]int // by how much the inner line of two is shorter at its ends, where it meets those of the sides beside it
		if style == .Double {
			corners := [css.Side][2]int{.Top = {0, 1}, .Right = {1, 2}, .Bottom = {3, 2}, .Left = {0, 3}}
			for beside, i in ([2]css.Side{.Top, .Bottom} if side == .Left || side == .Right else [2]css.Side{.Left, .Right}) {
				other := s.word[css.Words(int(css.Words.Border_Top_Style) + int(beside))]
				if zones[corners[side][i]] == {} && border[beside] > 0 && other == .Double {
					less[i] = border[beside] - max(border[beside] / 3, 1)
				}
			}
		}
		side_paint(to, line, side, w, style, inks[side], less)
	}
	if round {
		corners_put(p, to, r, &radii, &kept)
	}
}

// One side of a border or an outline. `less` is what the inner line of a double one leaves out at both ends.
@(private)
side_paint :: proc "contextless" (to: draw.Surface, line: draw.Rect, side: css.Side, w: int, style: css.Word, ink: u32, less := [2]int{}) {
	#partial switch style {
	case .Dotted, .Dashed:
		step := w * (2 if style == .Dotted else 5)
		on := w * (1 if style == .Dotted else 3)
		if side == .Top || side == .Bottom {
			first_at := max((to.clip.x - line.x) / step, 0)
			for at := line.x + first_at * step; at < min(line.x + line.w, to.clip.x + to.clip.w); at += step {
				fill(to, {at, line.y, min(on, line.x + line.w - at), w}, ink)
			}
		} else {
			first_at := max((to.clip.y - line.y) / step, 0)
			for at := line.y + first_at * step; at < min(line.y + line.h, to.clip.y + to.clip.h); at += step {
				fill(to, {line.x, at, w, min(on, line.y + line.h - at)}, ink)
			}
		}
	case .Double:
		third := max(w / 3, 1)
		outer, inner := line, line
		if side == .Top || side == .Bottom {
			outer.h, inner.h = third, third
			inner.x += less[0]
			inner.w -= less[0] + less[1]
		} else {
			outer.w, inner.w = third, third
			inner.y += less[0]
			inner.h -= less[0] + less[1]
		}
		#partial switch side {
		case .Top:    inner.y += w - third
		case .Left:   inner.x += w - third
		case .Bottom: outer.y += w - third
		case .Right:  outer.x += w - third
		}
		fill(to, outer, ink)
		fill(to, inner, ink)
	case: fill(to, line, ink)
	}
}

@(private)
border_ink :: proc "contextless" (s: ^css.Style, side: css.Side) -> u32 {
	ink := s.color[css.Colors(int(css.Colors.Border_Top_Color) + int(side))]
	return ink_of(ink, s.word[css.Words(int(css.Words.Border_Top_Style) + int(side))], side)
}

@(private)
ink_of :: proc "contextless" (ink: u32, style: css.Word, side: css.Side) -> u32 {
	// https://www.w3.org/TR/css-backgrounds-3/#border-style
	#partial switch style {
	case .Inset, .Groove: return shade(ink, side == .Bottom || side == .Right)
	case .Outset, .Ridge: return shade(ink, side == .Top || side == .Left)
	}
	return ink
}

// The lit and the dark side of a border that looks raised
@(private)
shade :: proc "contextless" (color: u32, light: bool) -> u32 {
	if color & 0xFFFFFF == 0 {
		return 0xFF_9A9A9A if !light else 0xFF_EEEEEE
	}
	return color & 0xFF00_0000 | draw.blend_plain(color & 0xFFFFFF, 0xFFFFFF if light else 0x000000, 90)
}

@(private)
ground_box :: proc "contextless" (r, inner: draw.Rect, s: ^css.Style, word: css.Word) -> draw.Rect {
	#partial switch word {
	case .Padding_Box: return inner
	case .Content_Box: // parts of a width are not known here
		left, top := int(s.length[.Padding_Left].px + 0.5), int(s.length[.Padding_Top].px + 0.5)
		return {inner.x + left, inner.y + top, inner.w - left - int(s.length[.Padding_Right].px + 0.5), inner.h - top - int(s.length[.Padding_Bottom].px + 0.5)}
	}
	return r
}

// Whether there is a transform around it. Nothing is fixed to the window then.
// https://www.w3.org/TR/css-transforms-1/#transform-rendering
@(private)
is_moved :: proc "contextless" (p: ^Page, frame: u16) -> bool {
	for at := frame; at != 0; at = p.frames[at].outer {
		if p.frames[at].kind == .Moved {
			return true
		}
	}
	return false
}

// The pictures that begin at a box and fill the clip. https://www.w3.org/TR/css-backgrounds-3/#background-image
@(private)
ground_picture :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, s: ^css.Style, frame := u16(0)) {
	all: [css.GROUNDS_MOST]css.Ground
	count := css.grounds_of(&p.c, s, &all)
	r := r
	// https://www.w3.org/TR/css-backgrounds-3/#the-background-attachment
	if s.word[.Background_Attachment] == .Fixed && !is_moved(p, frame) {
		r = p.window
	}
	for i := count - 1; i >= 0; i -= 1 {
		g := &all[i]
		tiles_paint(p, to, r, s, g.pick, g.size, g.place, g.repeat)
	}
}

// Its color, through the shape of a picture. https://www.w3.org/TR/css-masking-1/#the-mask-image
@(private)
mask_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, s: ^css.Style) {
	rare := css.rare_of(&p.c, s)
	if color := s.color[.Background_Color]; color >> 24 > 0 {
		tiles_paint(p, draw.clipped(to, r), r, s, css.mask_pick(&p.c, s), rare.mask_size, css.mask_place(&p.c, s), css.mask_repeat(&p.c, s), color)
	}
}

// Not for a data: address, where a # is mostly a color that was not escaped
@(private = "file")
has_fragment :: proc "contextless" (address: string) -> bool {
	return !strings.starts_fold(address, "data:") && strings.find_fold(address, "#") >= 0
}

// The picture at an address in a style, and its own size
@(private)
url_picture :: proc "contextless" (p: ^Page, pick: ^css.Pick, size := [2]int{}) -> (from: Picture, own: [2]f32, ok: bool) {
	if p.pictures == nil || pick.url.count == 0 || pick.density == 0 {
		return
	}
	address := css.text_of(&p.c, pick.url)
	from = p.pictures(p.user_ptr, {url = address, sheet = css.sheet_of(&p.c, pick.url), size = size}) or_return
	if from.loose.ratio == 0 && has_fragment(address) {
		from.loose = {} // it can name a <view> with a shape of its own, which is not read, so the usual size has to do
	}
	own = [2]f32{f32(from.whole.x), f32(from.whole.y)} * p.c.zoom
	if from.pixels != nil { // a drawing is as sharp in any size
		own /= pick.density
	}
	return from, own, own.x > 0 && own.y > 0
}

// Gets something ready to be drawn in that size: a picture, or a gradient, which is in p.gradient then
@(private)
pick_open :: proc "contextless" (p: ^Page, s: ^css.Style, pick: ^css.Pick, size: [2]int) -> (from: Picture, is_paint, ok: bool) {
	if from, _, ok = url_picture(p, pick, size); ok || pick.paint.count == 0 {
		return from, false, ok && from.pixels != nil
	}
	g := css.gradient_read(&p.c, s, pick.paint, {f32(size.x), f32(size.y)}) or_return
	gradient_table(p, &g)
	return {}, true, true
}

@(private = "file")
GROUND_LEAST :: 1.0 / 64 // our choice: what is smaller counts as nothing, and all else fills a pixel at least
@(private = "file")
DRAWN_MOST   :: 4 << 20 // our choice: pixels that a drawing is asked for in

// A picture that begins at `r`, as often as it has to be there to fill the clip. With a `tint` only its shape counts.
@(private)
tiles_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, s: ^css.Style, pick: css.Pick, size: html.Span, place: [2]css.Len, repeat: css.Word, tint := u32(0)) {
	pick := pick
	room := [2]f32{f32(r.w), f32(r.h)}
	own: [2]f32
	ratio := f32(0)
	fades: [css.FADES_MOST]css.Fade
	fade_count := 0
	if pick.fade.count > 0 {
		if fade_count = css.fades_read(&p.c, pick.fade, &fades); fade_count == 0 {
			return
		}
		own = fades_size(p, fades[:fade_count], s.zoom)
		ratio = own.x / own.y if own.x > 0 && own.y > 0 else 0
	} else if from, whole, ok := url_picture(p, &pick); ok {
		own = whole * s.zoom
		ratio = own.x / own.y
		if from.loose.width || from.loose.height {
			ratio = from.loose.ratio
			own = {0 if from.loose.width else own.x, 0 if from.loose.height else own.y}
		}
	} else if pick.paint.count == 0 {
		return
	}
	wanted := css.ground_size(&p.c, s, size, room, own, ratio)
	if wanted.x < GROUND_LEAST || wanted.y < GROUND_LEAST {
		return
	}
	one := [2]int{max(int(min(wanted.x, 20_000) + 0.5), 1), max(int(min(wanted.y, 20_000) + 0.5), 1)}
	from: Picture
	is_paint, ok: bool
	if fade_count == 0 {
		drawn := one
		for ratio > 0 && drawn.x * drawn.y > DRAWN_MOST { // it is scaled up from fewer pixels then
			drawn = {max(drawn.x / 2, 1), max(drawn.y / 2, 1)}
		}
		if from, is_paint, ok = pick_open(p, s, &pick, drawn); !ok {
			return
		}
	}
	temp := dsa.arena_temp_begin(&p.layers)
	defer dsa.arena_temp_end(temp)
	if pick.filter.count > 0 {
		if filter, grounds, is_open := filtered_open(p, s, pick.filter, one); is_open {
			for ground in grounds {
				if fade_count > 0 {
					fades_paint(p, ground, ground.clip, s, fades[:fade_count])
				} else if is_paint {
					gradient_paint(p, ground, ground.clip)
				} else {
					picture_draw(ground, ground.clip, from)
				}
			}
			if from, ok = filtered_make(p, filter, grounds); !ok {
				return
			}
			fade_count, is_paint = 0, false
		}
	}
	at := r
	at.x += int(place.x.px + f32(place.x.part) * f32(r.w - one.x) / 10000)
	at.y += int(place.y.px + f32(place.y.part) * f32(r.h - one.y) / 10000)
	across := repeat != .No_Repeat && repeat != .Repeat_Y
	down := repeat != .No_Repeat && repeat != .Repeat_X
	into := to
	first :: proc "contextless" (at, edge, step: int) -> int { // the last one that does not begin behind the edge
		return at - (at - edge + step - 1) / step * step if at > edge else at + (edge - at) / step * step
	}
	at.x = first(at.x, into.clip.x, one.x) if across else at.x
	at.y = first(at.y, into.clip.y, one.y) if down else at.y
	for top := at.y; top < into.clip.y + into.clip.h; top += one.y {
		for left := at.x; left < into.clip.x + into.clip.w; left += one.x {
			if fade_count > 0 {
				fades_paint(p, into, {left, top, one.x, one.y}, s, fades[:fade_count])
			} else if is_paint {
				gradient_paint(p, into, {left, top, one.x, one.y}, tint)
			} else {
				picture_draw(into, {left, top, one.x, one.y}, from, tint)
			}
			if !across {
				break
			}
		}
		if !down {
			break
		}
	}
}

// Draws a picture whose pixels say in their upper byte how solid they are, in a size of its own.
@(private)
picture_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect, from: draw.Surface, tint := u32(0)) {
	seen := draw.intersect(r, to.clip)
	if seen.w <= 0 || seen.h <= 0 || from.width <= 0 || from.height <= 0 {
		return
	}
	if from.width == r.w && from.height == r.h {
		for row in seen.y ..< seen.y + seen.h {
			source := from.pixels[(row - r.y) * from.pitch + seen.x - r.x:][:seen.w]
			for &pixel, i in to.pixels[row * to.pitch + seen.x:][:seen.w] {
				pixel = over(pixel, source[i] if tint == 0 else tinted(source[i], tint))
			}
		}
		return
	}
	for row in seen.y ..< seen.y + seen.h {
		for &pixel, i in to.pixels[row * to.pitch + seen.x:][:seen.w] {
			mixed := picture_at(from, r, seen.x + i, row)
			pixel = over(pixel, mixed if tint == 0 else tinted(mixed, tint))
		}
	}
}

// The color of a picture drawn in `r` at one of its pixels: the average of those that it stands for, or the one that its middle
// is in if the picture is drawn larger than it is
@(private)
picture_at :: #force_inline proc "contextless" (from: draw.Surface, r: draw.Rect, x, y: int) -> u32 {
	down, across := int(from.height < r.h), int(from.width < r.w)
	y0 := (2 * (y - r.y) + down) * from.height / (2 * r.h)
	y1 := min(clamp((y - r.y + 1) * from.height / r.h, y0 + 1, y0 + 8), from.height)
	x0 := (2 * (x - r.x) + across) * from.width / (2 * r.w)
	x1 := min(clamp((x - r.x + 1) * from.width / r.w, x0 + 1, x0 + 8), from.width)
	sum: [4]u32
	for row in y0 ..< y1 {
		for c in from.pixels[row * from.pitch + x0:][:x1 - x0] {
			alpha := c >> 24
			sum += {(c >> 16 & 255) * alpha, (c >> 8 & 255) * alpha, (c & 255) * alpha, alpha}
		}
	}
	if sum[3] == 0 {
		return 0
	}
	return (sum[3] / u32((y1 - y0) * (x1 - x0))) << 24 | (sum[0] / sum[3]) << 16 | (sum[1] / sum[3]) << 8 | sum[2] / sum[3]
}

// The color of `tint`, as solid as both together
@(private)
tinted :: #force_inline proc "contextless" (shape, tint: u32) -> u32 {
	return tint & 0xFFFFFF | ((shape >> 24) * (tint >> 24) + 127) / 255 << 24
}

@(private)
over :: #force_inline proc "contextless" (below, above: u32) -> u32 {
	alpha := above >> 24
	return above & 0xFFFFFF if alpha == 255 else below if alpha == 0 else draw.blend_plain(below, above & 0xFFFFFF, alpha)
}

// What an element shows, also if it is one of those that name a picture without being an <img>
@(private)
node_picture :: proc "contextless" (p: ^Page, ask: Picture_Ask) -> (from: Picture, ok: bool) {
	if p.pictures == nil {
		return
	}
	if from, ok = p.pictures(p.user_ptr, ask); ok {
		return
	}
	name: string
	#partial switch p.d.nodes[ask.node].tag {
	case .Img: // the program may only know its `src`
		if _, several := html.attr(&p.d, ask.node, "srcset"); !several {
			return
		}
		reference, density := source_find(p, ask.node) or_return
		if from, ok = p.pictures(p.user_ptr, {url = reference, size = ask.size, color = ask.color}); ok && density > 0 {
			from.whole = {int(f32(from.whole.x) / density + 0.5), int(f32(from.whole.y) / density + 0.5)} // which can be nothing
		}
		return
	case .Embed:  name = "src"
	case .Object: name = "data"
	case .Video:  name = "poster" // until there is something of the video
	case: return
	}
	if type, has_type := html.attr(&p.d, ask.node, "type"); has_type && name != "poster" && !css.source_type_fits(type) {
		return
	}
	reference := html.attr(&p.d, ask.node, name) or_return
	if reference == "" {
		return
	}
	return p.pictures(p.user_ptr, {url = reference, size = ask.size, color = ask.color})
}

@(private)
picture_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, s: ^css.Style, node: Id) {
	if r.w <= 0 || r.h <= 0 {
		return
	}
	if p.pictures != nil {
		ask := Picture_Ask{node = node, size = {r.w, r.h}, color = s.color[.Color]}
		at := r
		if rare := css.rare_of(&p.c, s); rare.fit.count > 0 || rare.fit_at.count > 0 {
			if own, known := node_picture(p, {node = node}); known && own.whole.x > 0 {
				from, size := css.object_place(&p.c, s, {f32(r.w), f32(r.h)}, [2]f32{f32(own.whole.x), f32(own.whole.y)} * p.c.zoom * s.zoom, svg.is_shape(own.loose))
				at = {r.x + int(from.x), r.y + int(from.y), clamp(int(size.x + 0.5), 1, 20_000), clamp(int(size.y + 0.5), 1, 20_000)}
				ask.size = {at.w, at.h}
			}
		}
		if from, ok := node_picture(p, ask); ok && from.pixels != nil {
			is_shaped := css.has_border_shape(&p.c, s)
			if !is_rounded(s) && !is_shaped {
				picture_draw(draw.clipped(to, r), at, from)
				return
			}
			less: [css.Side]f32
			for side in css.Side {
				less[side] = s.length[css.Lengths(int(css.Lengths.Border_Top_Width) + int(side))].px + s.length[css.Lengths(int(css.Lengths.Padding_Top) + int(side))].px
			}
			radii := radii_of(&p.c, s, f32(r.w) + less[.Left] + less[.Right], f32(r.h) + less[.Top] + less[.Bottom])
			radii = radii_inside(radii, less[.Top], less[.Right], less[.Bottom], less[.Left])
			if is_shaped {
				temp := dsa.arena_temp_begin(&p.layers)
				defer dsa.arena_temp_end(temp)
				left, top := int(less[.Left] + 0.5), int(less[.Top] + 0.5)
				cover, shaped := shape_keep(p, to, s, {r.x - left, r.y - top, r.w + left + int(less[.Right] + 0.5), r.h + top + int(less[.Bottom] + 0.5)}, r)
				picture_draw(draw.clipped(to, r), at, from)
				if shaped {
					shape_put(to, &cover, cover.inner)
				}
				return
			}
			kept := corners_keep(p, to, r, &radii)
			picture_draw(draw.clipped(to, r), at, from)
			corners_put(p, to, r, &radii, &kept)
			return
		}
	}
	tag := p.d.nodes[node].tag
	if tag == .Svg || tag == .Canvas || tag == .Iframe && !has_document(p, node) || r.w < 4 || r.h < 4 {
		return
	}
	// A frame, with what stands for the picture in it
	gray := u32(0xFF_C8C8C8)
	fill(to, {r.x, r.y, r.w, 1}, gray)
	fill(to, {r.x, r.y + r.h - 1, r.w, 1}, gray)
	fill(to, {r.x, r.y, 1, r.h}, gray)
	fill(to, {r.x + r.w - 1, r.y, 1, r.h}, gray)
	alt, _ := html.attr(&p.d, node, "alt")
	if tag != .Img {
		alt = html.name_of(&p.d, node)
	}
	f := face_of(&p.type, s)
	if r.h >= int(f.ascent + f.descent) {
		text_draw(&p.type, draw.clipped(to, draw.inset(r, 1)), s, (r.x + 3) * 64, r.y + 1 + int(f.ascent), alt, s.color[.Color])
	}
}

// Whether an <iframe> has more in it than about:blank. https://html.spec.whatwg.org/multipage/iframe-embed-object.html#the-iframe-element
@(private)
has_document :: proc "contextless" (p: ^Page, node: Id) -> bool {
	src, _ := html.attr(&p.d, node, "src")
	_, is_inside := html.attr(&p.d, node, "srcdoc")
	return is_inside || src != "" && !html.same(src, "about:blank")
}

@(private)
marker_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, s: ^css.Style, o: ^layout.Out, from, corner: [2]int) {
	color := s.color[.Color]
	baseline := r.y + int(o.baseline)
	if o.text != "" {
		w := Written{o = o, r = r, pen = int((o.x - f32(from.x)) * 64) + corner.x * 64, baseline = baseline, from = from, corner = corner}
		text_draw(&p.type, to, s, w.pen, baseline, o.text, color)
		marks_paint(p, to, &w)
		return
	}
	radius := max(int(s.size * 0.18), 2)
	center := [2]int{r.x + radius, baseline - int(s.size * 0.32)}
	#partial switch s.word[.List_Style_Type] {
	case .Square: draw.fill(to, {center.x - radius, center.y - radius, 2 * radius, 2 * radius}, color & 0xFFFFFF)
	case .Circle:
		draw.rounded_rect(to, {center.x - radius, center.y - radius, 2 * radius + 1, 2 * radius + 1}, radius, color & 0xFFFFFF)
		draw.rounded_rect(to, {center.x - radius + 1, center.y - radius + 1, 2 * radius - 1, 2 * radius - 1}, radius - 1, p.l.ground & 0xFFFFFF)
	case: draw.rounded_rect(to, {center.x - radius, center.y - radius, 2 * radius + 1, 2 * radius + 1}, radius, color & 0xFFFFFF)
	}
}

// -- Controls --

// Where a row of a text box ends, and the next one begins: at the end of a line, or behind the last space that fits.
// Beyond the end of the text there is no next one.
row_end :: proc "contextless" (p: ^Page, s: ^css.Style, text: string, from, room: int) -> (end, next: int) {
	w := writing_of(&p.type, s)
	wide, space := 0, -1
	for at := from; at < len(text); {
		if text[at] == '\n' {
			return at, at + 1
		}
		before := at
		c, l := letter_next(&p.type, &w, text, &at)
		wide += l.wide
		if wide > room * 64 && before > from {
			end = space if space > from else before
			return end, end
		}
		if c == ' ' {
			space = at
		}
	}
	return len(text), len(text) + 1
}

@(private)
control_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, s: ^css.Style, node: Id) {
	kind := html.control_of(&p.d, node)
	value, on := "", false
	if p.values != nil {
		value, on = p.values(p.user_ptr, node)
	}
	f := face_of(&p.type, s)
	color := s.color[.Color]
	ink := color & 0xFFFFFF
	line := int(f.ascent + f.descent)
	baseline := r.y + (r.h - line) / 2 + int(f.ascent)
	focused := focused(p) == node && node != 0
	inside := draw.clipped(to, r)
	#partial switch kind {
	case .Checkbox, .Radio:
		gray := u32(FOCUS if focused else 0x767676)
		side := min(r.w, r.h)
		if kind == .Radio {
			draw.rounded_rect(to, {r.x, r.y, side, side}, side / 2, gray)
			draw.rounded_rect(to, {r.x + 1, r.y + 1, side - 2, side - 2}, side / 2 - 1, 0xFFFFFF)
			if on {
				draw.rounded_rect(to, {r.x + 3, r.y + 3, side - 6, side - 6}, side / 2 - 3, 0x202020)
			}
		} else {
			draw.fill(to, {r.x, r.y, side, side}, gray)
			draw.fill(to, {r.x + 1, r.y + 1, side - 2, side - 2}, 0xFFFFFF)
			if on {
				for i in 0 ..< 2 {
					draw.line(to, {r.x + 2, r.y + side / 2 + i}, {r.x + side / 2 - 1, r.y + side - 4 + i}, 0x202020)
					draw.line(to, {r.x + side / 2 - 1, r.y + side - 4 + i}, {r.x + side - 3, r.y + 2 + i}, 0x202020)
				}
			}
		}
		return
	case .Submit, .Reset, .Button, .File, .Image:
		label := layout.button_label(&p.d, node, value)
		wide := text_wide(&p.type, s, label)
		text_draw(&p.type, to, s, r.x * 64 + max(r.w * 64 - wide, 0) / 2, baseline, label, color)
	case .Select:
		text_draw(&p.type, draw.clipped(to, {r.x, r.y, r.w - 14, r.h}), s, (r.x + 2) * 64, baseline, value, color)
		x, y := r.x + r.w - 8, r.y + r.h / 2
		draw.triangle(to, {x - 4, y - 2}, {x + 4, y - 2}, {x, y + 3}, ink)
	case .Area:
		y := r.y + int(f.ascent)
		if focused { // the row where one types is in sight
			rows, at := 0, 0
			for {
				_, next := row_end(p, s, value, at, r.w - 6)
				if next > len(value) || p.caret < next {
					break
				}
				at = next
				rows += 1
			}
			y -= max((rows + 1) * line - r.h, 0)
		}
		for at := 0; y < r.y + r.h + line; {
			end, next := row_end(p, s, value, at, r.w - 6)
			text_draw(&p.type, inside, s, (r.x + 2) * 64, y, value[at:end], color)
			if focused && p.caret >= at && p.caret < next {
				x := r.x + 2 + text_wide(&p.type, s, value[at:min(p.caret, end)]) / 64
				draw.fill(inside, {x, y - int(f.ascent), 1, line}, ink)
			}
			if next > len(value) {
				break
			}
			at = next
			y += line
		}
	case .Text, .Password:
		shown := value
		dots: [64]u8
		if kind == .Password {
			for &c in dots {
				c = '*'
			}
			shown = string(dots[:min(len(value), len(dots))])
		}
		pen := (r.x + 2) * 64
		wide := text_wide(&p.type, s, shown[:clamp(p.caret, 0, len(shown))]) if focused else 0
		if focused && wide > (r.w - 6) * 64 {
			pen -= wide - (r.w - 6) * 64
		}
		if value == "" && !focused {
			shown, _ = html.attr(&p.d, node, "placeholder")
			color = 0xFF_8A8A8A
		}
		text_draw(&p.type, inside, s, pen, baseline, shown, color)
		if focused {
			draw.fill(inside, {(pen + wide) / 64, baseline - int(f.ascent), 1, line}, ink)
		}
	}
	if focused {
		edge := draw.inset(r, -3)
		fill(to, {edge.x, edge.y, edge.w, 2}, 0xFF00_0000 | FOCUS)
		fill(to, {edge.x, edge.y + edge.h - 2, edge.w, 2}, 0xFF00_0000 | FOCUS)
		fill(to, {edge.x, edge.y, 2, edge.h}, 0xFF00_0000 | FOCUS)
		fill(to, {edge.x + edge.w - 2, edge.y, 2, edge.h}, 0xFF00_0000 | FOCUS)
	}
}
