package page

import "lib:css"
import "lib:draw"
import "lib:html"
import "lib:layout"

// What there is of a picture. Its pixels have 0xAARRGGBB, and can be fewer than it has itself; none: only its size is
// known.
Picture :: struct {
	using surface: draw.Surface,
	whole:         [2]int, // width and height
}

// The picture that an element shows, or the one behind it if `url` says which, of the sheet with that number. False if
// there is none (yet).
Picture_Of :: #type proc "contextless" (user_ptr: rawptr, node: Id, url: string, sheet: int) -> (picture: Picture, ok: bool)

FOCUS :: u32(0x3584E4) // our choice: around what has the keyboard

// Draws the part of the page that begins at x and y into the clip of a surface.
paint :: proc "contextless" (p: ^Page, to: draw.Surface, x, y: int) {
	area := to.clip
	draw.fill(to, area, p.l.ground & 0xFFFFFF if p.has_page else 0xFFFFFF)
	top, bottom := f32(y), f32(y + area.h)
	mark := 0
	for &o, i in outs(p) {
		if o.y + o.h + 2 < top || o.y > bottom {
			continue
		}
		clip := p.clips[o.clip]
		seen := draw.Rect{}
		seen.x, seen.y = max(at_pixel(clip.x, x, area.x), area.x), max(at_pixel(clip.y, y, area.y), area.y)
		seen.w = min(at_pixel(clip.x + clip.w, x, area.x), area.x + area.w) - seen.x
		seen.h = min(at_pixel(clip.y + clip.h, y, area.y), area.y + area.h) - seen.y
		if seen.w <= 0 || seen.h <= 0 {
			continue
		}
		into := to
		into.clip = seen
		r: draw.Rect
		r.x, r.y = at_pixel(o.x, x, area.x), at_pixel(o.y, y, area.y)
		r.w, r.h = at_pixel(o.x + o.w, x, area.x) - r.x, at_pixel(o.y + o.h, y, area.y) - r.y
		s := &p.styles[o.style]
		switch o.kind {
		case .Back:
			if o.gap_w > 0 && o.gap_x > o.x { // twice, on both sides of the legend, whose own part has no border
				thick := int(s.length[.Border_Top_Width].px) + 1
				from, to_ := at_pixel(o.gap_x, x, area.x), at_pixel(o.gap_x + o.gap_w, x, area.x)
				for part in ([3]draw.Rect{{r.x, r.y, from - r.x, thick}, {to_, r.y, r.x + r.w - to_, thick}, {r.x, r.y + thick, r.w, r.h - thick}}) {
					back_paint(p, draw.clipped(into, part), r, s, o.ends)
				}
				continue
			}
			back_paint(p, into, r, s, o.ends)
		case .Text:
			for mark < p.mark_count && p.marks[mark].out < u32(i) {
				mark += 1
			}
			for at := mark; at < p.mark_count && p.marks[at].out == u32(i); at += 1 {
				m := p.marks[at]
				from := f32(text_wide(&p.type, s, o.text[:m.from])) / 64
				wide := f32(text_wide(&p.type, s, o.text[m.from:m.to])) / 64
				left := at_pixel(o.x + from, x, area.x)
				draw.fill(into, {left, r.y, at_pixel(o.x + from + wide, x, area.x) - left, r.h}, m.color)
			}
			baseline := at_pixel(o.y + o.baseline, y, area.y)
			color := s.color[.Color]
			text_draw(&p.type, into, s, int((o.x - f32(x)) * 64) + area.x * 64, baseline, o.text, color)
			if s.decoration != {} && color >> 24 > 40 {
				thick := max(int(s.size / 14), 1)
				if .Underline in s.decoration {
					draw.fill(into, {r.x, baseline + max(int(s.size / 10), 1), r.w, thick}, color & 0xFFFFFF)
				}
				if .Through in s.decoration {
					draw.fill(into, {r.x, baseline - int(s.size * 0.28), r.w, thick}, color & 0xFFFFFF)
				}
				if .Overline in s.decoration {
					draw.fill(into, {r.x, r.y, r.w, thick}, color & 0xFFFFFF)
				}
			}
		case .Picture: picture_paint(p, into, r, s, o.node)
		case .Control: control_paint(p, into, r, s, o.node)
		case .Marker: marker_paint(p, into, r, s, &o, x, area.x)
		}
	}
}

@(private)
at_pixel :: #force_inline proc "contextless" (v: f32, scroll, corner: int) -> int {
	return int(clamp(v, -1e6, 1e8) + 1024.5) - 1024 - scroll + corner if v > -1000 else int(max(v, -1e6)) - scroll + corner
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

@(private)
back_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, s: ^css.Style, ends: bit_set[layout.End; u8]) {
	if r.w <= 0 || r.h <= 0 {
		return
	}
	border: [css.Side]int
	for side in css.Side {
		wide := s.length[css.Lengths(int(css.Lengths.Border_Top_Width) + int(side))].px
		border[side] = max(int(wide + 0.5), 1) if wide > 0 else 0
	}
	if .Left not_in ends {
		border[.Left] = 0
	}
	if .Right not_in ends {
		border[.Right] = 0
	}
	color := s.color[.Background_Color] if !s.masked else 0
	round := int(max(length_px(s.length[.Radius_Top_Left], r), length_px(s.length[.Radius_Bottom_Right], r)))
	first := s.color[.Border_Top_Color]
	if round > 1 && .Left in ends && .Right in ends && to_opaque(color) && to_opaque(first) {
		same := border[.Top] == border[.Bottom] && border[.Left] == border[.Right] && border[.Top] == border[.Left]
		if same {
			round = min(round, r.w / 2, r.h / 2)
			if border[.Top] > 0 {
				draw.rounded_rect(to, r, round, first & 0xFFFFFF)
				draw.rounded_rect(to, draw.inset(r, border[.Top]), max(round - border[.Top], 0), color & 0xFFFFFF)
			} else {
				draw.rounded_rect(to, r, round, color & 0xFFFFFF)
			}
			ground_picture(p, to, r, s)
			return
		}
	}
	fill(to, r, color)
	ground_picture(p, to, r, s)
	for side in css.Side {
		w := border[side]
		if w == 0 {
			continue
		}
		style := s.word[css.Words(int(css.Words.Border_Top_Style) + int(side))]
		ink := s.color[css.Colors(int(css.Colors.Border_Top_Color) + int(side))]
		// https://www.w3.org/TR/css-backgrounds-3/#border-style
		#partial switch style {
		case .Inset, .Groove: ink = shade(ink, side == .Bottom || side == .Right)
		case .Outset, .Ridge: ink = shade(ink, side == .Top || side == .Left)
		}
		line: draw.Rect
		switch side {
		case .Top:    line = {r.x, r.y, r.w, w}
		case .Bottom: line = {r.x, r.y + r.h - w, r.w, w}
		case .Left:   line = {r.x, r.y, w, r.h}
		case .Right:  line = {r.x + r.w - w, r.y, w, r.h}
		}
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
			if side == .Top || side == .Bottom {
				fill(to, {line.x, line.y, line.w, third}, ink)
				fill(to, {line.x, line.y + w - third, line.w, third}, ink)
			} else {
				fill(to, {line.x, line.y, third, line.h}, ink)
				fill(to, {line.x + w - third, line.y, third, line.h}, ink)
			}
		case: fill(to, line, ink)
		}
	}
}

@(private)
to_opaque :: #force_inline proc "contextless" (color: u32) -> bool {
	return color >> 24 == 255
}

@(private)
length_px :: proc "contextless" (v: css.Len, r: draw.Rect) -> f32 {
	return v.px + f32(v.part) * f32(min(r.w, r.h)) / 10000
}

// The lit and the dark side of a border that looks raised
@(private)
shade :: proc "contextless" (color: u32, light: bool) -> u32 {
	if color & 0xFFFFFF == 0 {
		return 0xFF_9A9A9A if !light else 0xFF_EEEEEE
	}
	return color & 0xFF00_0000 | draw.blend_plain(color & 0xFFFFFF, 0xFFFFFF if light else 0x000000, 90)
}

// https://www.w3.org/TR/css-backgrounds-3/#background-image
@(private)
ground_picture :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, s: ^css.Style) {
	if s.picture.count == 0 || p.pictures == nil {
		return
	}
	from, ok := p.pictures(p.user_ptr, 0, css.text_of(&p.c, s.picture), css.sheet_of(&p.c, s.picture))
	if !ok || from.pixels == nil || from.width <= 0 || from.height <= 0 {
		return
	}
	at := r
	x, y := s.length[.Background_X], s.length[.Background_Y]
	at.x += int(x.px + f32(x.part) * f32(r.w - from.width) / 10000)
	at.y += int(y.px + f32(y.part) * f32(r.h - from.height) / 10000)
	repeat := s.word[.Background_Repeat]
	if repeat == .Repeat || repeat == .Repeat_X {
		at.x -= (at.x - r.x + from.width - 1) / from.width * from.width if at.x > r.x else 0
	}
	if repeat == .Repeat || repeat == .Repeat_Y {
		at.y -= (at.y - r.y + from.height - 1) / from.height * from.height if at.y > r.y else 0
	}
	into := draw.clipped(to, r)
	for top := at.y; top < into.clip.y + into.clip.h; top += from.height {
		if top + from.height > into.clip.y {
			for left := at.x; left < into.clip.x + into.clip.w; left += from.width {
				if left + from.width > into.clip.x {
					clear_blit(into, left, top, from)
				}
				if repeat != .Repeat && repeat != .Repeat_X {
					break
				}
			}
		}
		if repeat != .Repeat && repeat != .Repeat_Y {
			break
		}
	}
}

// Copies a picture whose pixels say in their upper byte how solid they are.
@(private)
clear_blit :: proc "contextless" (to: draw.Surface, x, y: int, from: draw.Surface) {
	seen := draw.intersect({x, y, from.width, from.height}, to.clip)
	for row in seen.y ..< seen.y + seen.h {
		source := from.pixels[(row - y) * from.pitch + seen.x - x:][:max(seen.w, 0)]
		for &pixel, i in to.pixels[row * to.pitch + seen.x:][:max(seen.w, 0)] {
			pixel = over(pixel, source[i])
		}
	}
}

@(private)
over :: #force_inline proc "contextless" (below, above: u32) -> u32 {
	alpha := above >> 24
	return above & 0xFFFFFF if alpha == 255 else below if alpha == 0 else draw.blend_plain(below, above & 0xFFFFFF, alpha)
}

@(private)
picture_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, s: ^css.Style, node: Id) {
	if r.w <= 0 || r.h <= 0 {
		return
	}
	from: Picture
	ok := false
	if p.pictures != nil {
		from, ok = p.pictures(p.user_ptr, node, "", 0)
	}
	ok &&= from.pixels != nil
	if ok && from.width == r.w && from.height == r.h {
		clear_blit(to, r.x, r.y, from)
		return
	}
	if ok && from.width > 0 && from.height > 0 { // each pixel is the average of those that it stands for
		seen := draw.intersect(r, to.clip)
		for row in seen.y ..< seen.y + seen.h {
			y0 := (row - r.y) * from.height / r.h
			y1 := clamp((row - r.y + 1) * from.height / r.h, y0 + 1, y0 + 8)
			for column in seen.x ..< seen.x + seen.w {
				x0 := (column - r.x) * from.width / r.w
				x1 := clamp((column - r.x + 1) * from.width / r.w, x0 + 1, x0 + 8)
				sum: [4]u32
				for sy in y0 ..< min(y1, from.height) {
					for c in from.pixels[sy * from.pitch + x0:][:min(x1, from.width) - x0] {
						alpha := c >> 24
						sum += {(c >> 16 & 255) * alpha, (c >> 8 & 255) * alpha, (c & 255) * alpha, alpha}
					}
				}
				if sum[3] > 0 {
					count := u32((min(y1, from.height) - y0) * (min(x1, from.width) - x0))
					mixed := (sum[3] / count) << 24 | (sum[0] / sum[3]) << 16 | (sum[1] / sum[3]) << 8 | sum[2] / sum[3]
					pixel := &to.pixels[row * to.pitch + column]
					pixel^ = over(pixel^, mixed)
				}
			}
		}
		return
	}
	tag := p.d.nodes[node].tag
	if tag == .Svg || r.w < 4 || r.h < 4 {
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

@(private)
marker_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, s: ^css.Style, o: ^layout.Out, x, corner: int) {
	color := s.color[.Color]
	baseline := r.y + int(o.baseline)
	if o.text != "" {
		text_draw(&p.type, to, s, int((o.x - f32(x)) * 64) + corner * 64, baseline, o.text, color)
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
	f := face_of(&p.type, s)
	wide, space := 0, -1
	for at := from; at < len(text); {
		if text[at] == '\n' {
			return at, at + 1
		}
		before := at
		c := rune_next(text, &at)
		wide += char_width(&p.type, f, c)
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
	focused := p.focus == node && node != 0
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
		label := layout.button_label(&p.d, node)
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
