package page

import "lib:draw"
import "lib:draw/svg"
import "lib:dsa"
import "lib:encoding/base64"
import "lib:encoding/hex"
import "lib:math"
import "lib:strings"
import "lib:web/css"
import "lib:web/layout"

/*
Elements with `filter` or `backdrop-filter`. What is in one with a filter is drawn aside as one picture, on black and on white
as in effect.odin, and lib:draw/svg carries the filters out on that. https://www.w3.org/TR/filter-effects-1/#placement

A backdrop is what was drawn until then since its backdrop root began: the page, or the innermost Filtered frame around it. So
each of these is drawn in parts, and between two of them the filters change what is there.
https://drafts.csswg.org/filter-effects-2/#backdrop-filter-operation

The layers are in what is left of the list of what to draw, so they take no memory of their own. That is 6 MiB for most pages,
enough for one function on all of a window of 1000 x 500. What needs more is drawn in bands, or else without its filter.
*/

@(private = "file")
BAND_LEAST  :: 16 // our choice: rows that are drawn at once, if not all fit
@(private = "file")
SHRINK_MOST :: 8 // our choice: how much smaller a backdrop can be while it is blurred

@(private = "file")
NAMES_BYTES :: 4 << 10 // our choice: what is left free behind the text of the filters

// A list of filters that is ready for its box, which is drawn so many times as large. nil: that is to be drawn as if it had none.
@(private = "file")
filter_open :: proc "contextless" (p: ^Page, s: ^css.Style, text: css.Span, box: draw.Rect, times: f32, is_mirrored: bool, is_wide := false) -> ^svg.Layer_Filter {
	list: [css.FILTERS_MOST]css.Filter
	names: [css.FILTERS_MOST]string
	count := css.filters_of(&p.c, s, text, &list)
	if count == 0 {
		return nil
	}
	links := 0
	file := "" // all links lead into the page, or all into this one
	for &one, i in list[:count] {
		if one.kind == .Url {
			link := css.text_of(&p.c, one.link)
			at := strings.find_fold(link, "#")
			if at < 0 || at + 1 == len(link) || at > 0 && !strings.starts_fold(link, DATA) || links > 0 && link[:at] != file { // files are not read
				return nil
			}
			names[i], file = link[at + 1:], link[:at]
			links += 1
		}
		one.by *= times
		one.blur *= times
	}
	ask := svg.Layer_Ask {
		list = list[:count], names = names[:count], box = box, is_mirrored = is_mirrored, is_wide = is_wide,
		scale = f64(p.c.zoom * s.zoom * times), color = s.color[.Color],
	}
	if !(ask.scale > 1e-3) {
		return nil
	}
	ask.letter = f64(s.size) / f64(p.c.zoom * s.zoom)
	if links > 0 {
		ok: bool
		if ask.text, ok = drawing_linked(p, file, ask.names, "filter"); !ok {
			return nil
		}
	}
	return svg.layer_filter_open(&p.layers, &ask)
}

// The drawing that has the elements with these names, as links say it: that of the page for no `file`, or what is in a data: address.
// Its text is in p.layers. Not ok if there is none.
@(private)
drawing_linked :: proc "contextless" (p: ^Page, file: string, names: []string, kind: string) -> (text: string, ok: bool) {
	left := p.layers.memory[p.layers.used:]
	if len(left) < NAMES_BYTES || file != "" && !strings.starts_fold(file, DATA) { // files are not read
		return
	}
	if file != "" {
		text = data_read(file, left[:len(left) - NAMES_BYTES]) or_return
	} else {
		text = parts_text(p, names, kind, left[:len(left) - NAMES_BYTES]) or_return
	}
	dsa.arena_reserve(&p.layers, len(text), 1)
	return text, true
}

@(private = "file")
DATA :: "data:image/svg+xml"

// What a data: address of a drawing holds. https://fetch.spec.whatwg.org/#data-url-processor
@(private = "file")
data_read :: proc "contextless" (address: string, into: []u8) -> (text: string, ok: bool) {
	comma := strings.find_fold(address, ",")
	if comma < 0 {
		return
	}
	head, body := strings.trim_controls(address[:comma]), address[comma + 1:]
	BASE64 :: "base64"
	if len(body) > len(into) {
		return
	}
	plain := hex.percent_decode(into, body)
	if len(head) < len(BASE64) || !strings.equal_fold(head[len(head) - len(BASE64):], BASE64) {
		return plain, true
	}
	if 2 * len(plain) > len(into) {
		return
	}
	bytes := base64.decode(into[len(plain):], plain) or_return
	return string(into[:copy(into, bytes)]), true
}

@(private = "file")
filter_run :: proc "contextless" (p: ^Page, f: ^svg.Layer_Filter, pixels: []u32, rect: draw.Rect) -> (made: []u32, ok: bool) {
	fonts := &p.type.fonts
	return svg.layer_filter_run(f, &p.layers, pixels, rect, {.Sans = &fonts[.Sans], .Serif = &fonts[.Serif], .Mono = &fonts[.Mono]})
}

@(private = "file")
pixels_take :: proc "contextless" (p: ^Page, count: int) -> []u32 {
	room := dsa.arena_reserve(&p.layers, count * size_of(u32), 16)
	return ([^]u32)(raw_data(room))[:count] if room != nil else nil
}

// How many pixels there is room for, beside what the filters take for lines
@(private = "file")
pixels_left :: proc "contextless" (p: ^Page, side: int) -> int {
	return (len(p.layers.memory) - p.layers.used) / size_of(u32) - 2 * side - 8 << 10
}

// Where something in a Filtered frame can be seen once its filters are done
@(private)
filtered_area :: proc "contextless" (p: ^Page, frame: u16, r: layout.Rect) -> layout.Rect {
	s := &p.styles[p.frames[frame].style]
	text := css.rare_of(&p.c, s).filter
	if text.count == 0 {
		return r
	}
	list: [css.FILTERS_MOST]css.Filter
	reach: [2]f32
	for &one in list[:css.filters_of(&p.c, s, text, &list)] {
		if one.kind == .Url { // that can paint anywhere
			return FAR
		}
		reach += {abs(one.by.x), abs(one.by.y)} + 3 * one.blur
	}
	if r.w <= 0 || r.h <= 0 {
		return r
	}
	return {r.x - reach.x, r.y - reach.y, r.w + 2 * reach.x, r.h + 2 * reach.y}
}

// Draws a run whose backdrop root is `root`, from one backdrop to the next. `white` is the second surface of a layer.
@(private)
backdrops_paint :: proc "contextless" (p: ^Page, to: draw.Surface, white: ^draw.Surface, from, corner: [2]int, first, last: int, root: u16, depth: int) {
	for at, next := first, first; at < last; {
		end := next
		for end < last && !is_backdrop(p, end, root) {
			end += 1
		}
		if end > at {
			run_paint(p, to, from, corner, at, end, root, depth)
			if white != nil {
				run_paint(p, white^, from, corner, at, end, root, depth)
			}
		}
		at, next = end, end + 1
		if end == last {
			break
		}
		frame := p.outs[end].frame
		one := &p.styles[p.outs[end].style]
		if css.rare_of(&p.c, one).filter.count == 0 && one.clips == .None || effect_below(p, frame, root) != frame {
			backdrop_paint(p, {to, white}, from, corner, end, root, depth)
			continue
		}
		for next < last && effect_below(p, p.outs[next].frame, root) == frame { // `filter` and `clip-path` are for the backdrop too
			next += 1
		}
		filter_paint(p, {to, white}, from, corner, end, next, frame, depth + 1, end)
		at = next
	}
}

@(private = "file")
is_backdrop :: #force_inline proc "contextless" (p: ^Page, out: int, root: u16) -> bool {
	o := &p.outs[out]
	return o.kind == .Filter && p.frames[o.frame].node != p.d.html && p.seen[p.frames[o.frame].outer].filter == root && css.rare_of(&p.c, &p.styles[o.style]).backdrop_filter.count > 0
}

// What is drawn into, and the same on white if it is known that way what can be seen through
@(private)
Grounds :: struct {
	black: draw.Surface,
	white: ^draw.Surface, // or nil
}

// The shape of the box that a backdrop is seen in
@(private)
cover_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, s: ^css.Style) {
	if !is_rounded(s) {
		draw.fill(to, r, 0xFFFFFF)
		return
	}
	radii := radii_of(&p.c, s, f32(r.w), f32(r.h))
	kept := corners_keep(p, to, r, &radii)
	draw.fill(to, r, 0xFFFFFF)
	corners_put(p, to, r, &radii, &kept)
}

// Puts a layer over what is there. `part` is how much of it is seen, up to 255.
@(private = "file")
layer_mix :: #force_inline proc "contextless" (below, above, part: u32) -> (pixel: u32) {
	clear := 255 - above >> 24
	for shift := uint(0); shift < 24; shift += 8 {
		was := below >> shift & 255
		now := min(above >> shift & 255 + (was * clear + 127) / 255, 255)
		pixel |= (now * part + was * (255 - part) + 127) / 255 << shift
	}
	return
}

// Carries out the filters on what is behind a box. `out` is the Filter of its frame. It is put there, or `into` a layer, whose
// corner is at `into_at` on what `behind` has.
@(private = "file")
backdrop_paint :: #force_no_inline proc "contextless" (p: ^Page, behind: Grounds, from, corner: [2]int, out: int, root: u16, depth: int, into: ^Grounds = nil, into_at := [2]int{}) {
	to := behind.black
	o := &p.outs[out]
	s := &p.styles[o.style]
	opacity := u32(s.opacity * 255 + 0.5) if into == nil else 255 // that layer has it as well
	temp := dsa.arena_temp_begin(&p.layers)
	defer dsa.arena_temp_end(temp)

	// Where it is, seen and unseen, in pixels of the surface
	p.covers = true
	defer p.covers = false
	all, _, any := run_area(p, out, out + 1, root, {f32(to.clip.x - corner.x + from.x), f32(to.clip.y - corner.y + from.y), f32(to.clip.w), f32(to.clip.h)})
	if !any || opacity == 0 {
		return
	}
	shown := draw.intersect(pixels_of(all, from, corner), to.clip)
	whole := layout.Rect{o.x + p.seen[o.frame].shift.x, o.y + p.seen[o.frame].shift.y, o.w, o.h}
	times := f32(1)
	for space := p.seen[o.frame].space; space != p.seen[root].space && space != 0; space = p.seen[p.frames[space].outer].space {
		m := css.flat_of(painted_space(p, space))
		whole = layout.rect_moved(m, whole)
		times *= f32(math.sqrt(abs(m[0] * m[4] - m[1] * m[3])) / max(abs(m[8]), 1e-6))
	}
	box := pixels_of(whole, from, corner)
	source := draw.intersect(box, to.clip)
	shown = draw.intersect(shown, source)
	if draw.is_empty(shown) {
		return
	}

	text := css.rare_of(&p.c, s).backdrop_filter
	f := filter_open(p, s, text, box, times, true)
	if f == nil || f.state == .Without || f.state == .Nothing {
		return
	}
	shrink := 1
	rows := shown.h
	if f.reach == {} {
		source = shown
		rows = min(pixels_left(p, source.w) / (source.w * (f.slots + 1)), shown.h)
	} else {
		// What is too far away to count is left out, and a large one is blurred with fewer pixels
		near := draw.Rect{shown.x - f.reach.x, shown.y - f.reach.y, shown.w + 2 * f.reach.x, shown.h + 2 * f.reach.y}
		source = draw.intersect(source, near)
		for shrink < SHRINK_MOST {
			w, h := (source.w + shrink - 1) / shrink, (source.h + shrink - 1) / shrink
			if shown.w * shown.h + w * h * f.slots <= pixels_left(p, max(w, h)) {
				break
			}
			shrink += 1
		}
		if shrink > 1 {
			dsa.arena_temp_end(temp)
			less := draw.Rect{box.x / shrink, box.y / shrink, max(box.w / shrink, 1), max(box.h / shrink, 1)}
			if f = filter_open(p, s, text, less, times / f32(shrink), true); f == nil || f.state != .Filter {
				return
			}
		}
	}
	if rows <= 0 {
		return
	}
	for top := shown.y; top < shown.y + shown.h; top += rows {
		band := draw.Rect{shown.x, top, shown.w, min(rows, shown.y + shown.h - top)}
		part := source
		if f.reach == {} {
			part = band
		}
		backdrop_band(p, behind, from, corner, out, root, depth, f, band, part, shrink, opacity, into^ if into != nil else behind, into_at) or_break
	}
}

// Does that for some rows. `part` is what is read for them.
@(private = "file")
backdrop_band :: proc "contextless" (p: ^Page, behind: Grounds, from, corner: [2]int, out: int, root: u16, depth: int, f: ^svg.Layer_Filter, band, part: draw.Rect, shrink: int, opacity: u32, into: Grounds, into_at: [2]int) -> bool {
	to, white := behind.black, behind.white
	into := into
	temp := dsa.arena_temp_begin(&p.layers)
	defer dsa.arena_temp_end(temp)
	shape := pixels_take(p, band.w * band.h)
	w, h := (part.w + shrink - 1) / shrink, (part.h + shrink - 1) / shrink
	pixels := pixels_take(p, f.slots * w * h)
	if shape == nil || pixels == nil {
		return false
	}
	cover := draw.surface(raw_data(shape), band.w, band.w, band.h)
	draw.fill(cover, cover.clip, 0)
	run_paint(p, cover, from + {band.x - corner.x, band.y - corner.y}, {}, out, out + 1, root, depth)

	for y in 0 ..< h {
		for x in 0 ..< w {
			sum: [4]u32
			columns, rows := min(shrink, part.w - x * shrink), min(shrink, part.h - y * shrink)
			for row in 0 ..< rows {
				for column in 0 ..< columns {
					at := (part.y + y * shrink + row) * to.pitch + part.x + x * shrink + column
					pixel := to.pixels[at] & 0xFFFFFF
					alpha := u32(255)
					if white != nil {
						bright := white.pixels[at] >> 8 & 255
						alpha = 255 - (bright - min(pixel >> 8 & 255, bright))
					}
					sum += {pixel >> 16, pixel >> 8 & 255, pixel & 255, alpha}
				}
			}
			count := u32(columns * rows)
			sum = (sum + count / 2) / count
			pixels[y * w + x] = sum[3] << 24 | min(sum[0], sum[3]) << 16 | min(sum[1], sum[3]) << 8 | min(sum[2], sum[3])
		}
	}
	made := filter_run(p, f, pixels, {part.x / shrink, part.y / shrink, w, h}) or_return
	for y in 0 ..< band.h {
		for x in 0 ..< band.w {
			seen := shape[y * band.w + x] & 255 * opacity / 255
			if seen == 0 {
				continue
			}
			above: u32
			if shrink == 1 {
				above = made[(band.y + y - part.y) * w + band.x + x - part.x]
			} else {
				above = stretched(made, w, h, band.x + x - part.x, band.y + y - part.y, shrink)
			}
			column, row := band.x + x - into_at.x, band.y + y - into_at.y
			if column < 0 || row < 0 || column >= into.black.width || row >= into.black.height {
				continue
			}
			for ground in ([2]^draw.Surface{&into.black, into.white}) {
				if ground != nil {
					pixel := &ground.pixels[row * ground.pitch + column]
					pixel^ = layer_mix(pixel^, above, seen)
				}
			}
		}
	}
	return true
}

// What is at a pixel of a layer that is so many times as large as its pixels say
@(private = "file")
stretched :: proc "contextless" (layer: []u32, w, h, x, y, shrink: int) -> (pixel: u32) {
	whole := 2 * shrink
	// In halves of a pixel, as the middle of both is what counts
	fx, fy := clamp(2 * x + 1 - shrink, 0, (w - 1) * whole), clamp(2 * y + 1 - shrink, 0, (h - 1) * whole)
	left, top := fx / whole, fy / whole
	right, bottom := min(left + 1, w - 1), min(top + 1, h - 1)
	px, py := u32(fx % whole), u32(fy % whole)
	all := u32(whole)
	a, b, c, d := layer[top * w + left], layer[top * w + right], layer[bottom * w + left], layer[bottom * w + right]
	for shift := uint(0); shift < 32; shift += 8 {
		upper := a >> shift & 255 * (all - px) + b >> shift & 255 * px
		lower := c >> shift & 255 * (all - px) + d >> shift & 255 * px
		pixel |= (upper * (all - py) + lower * py + all * all / 2) / (all * all) << shift
	}
	return
}

// Draws what is in a Filtered frame: first its filters count, then its clip, and then its opacity.
// https://www.w3.org/TR/css-masking-1/#placement
// `backdrop` is its Filter if what is behind it goes through its filters as well, or -1.
@(private)
filter_paint :: #force_no_inline proc "contextless" (p: ^Page, onto: Grounds, from, corner: [2]int, first, last: int, effect: u16, depth: int, backdrop := -1) {
	to := onto.black
	plain :: proc "contextless" (p: ^Page, onto: Grounds, clip: draw.Rect, from, corner: [2]int, first, last: int, effect: u16, depth: int) {
		run_paint(p, draw.clipped(onto.black, clip), from, corner, first, last, effect, depth)
		if onto.white != nil {
			run_paint(p, draw.clipped(onto.white^, clip), from, corner, first, last, effect, depth)
		}
	}
	f := &p.frames[effect]
	s := &p.styles[f.style]
	clip := draw.intersect(pixels_of(p.seen[f.outer].painted, from, corner), to.clip)
	if draw.is_empty(clip) {
		return
	}
	text := css.rare_of(&p.c, s).filter
	is_alone := text.count == 0 && s.opacity >= 1
	for i := first; i < last && is_alone; i += 1 {
		is_alone = !is_backdrop(p, i, effect)
	}
	is_alone &&= backdrop < 0
	temp := dsa.arena_temp_begin(&p.layers)
	defer dsa.arena_temp_end(temp)
	cut: draw.Clip
	if is_clipped(p, effect) && !p.covers {
		cut = clip_make(p, effect, {clip.x - corner.x + from.x, clip.y - corner.y + from.y, clip.w, clip.h})
		if draw.is_empty(cut.rect) {
			return
		}
		clip = {cut.rect.x - from.x + corner.x, cut.rect.y - from.y + corner.y, cut.rect.w, cut.rect.h}
		is_alone &&= !cut.has_mask && f.node != p.d.html // the background of the page is clipped with that one
	}
	if is_alone || p.covers {
		plain(p, onto, clip, from, corner, first, last, effect, depth)
		return
	}
	border := shifted(f.rect, p.seen[f.outer].shift)
	box := pixels_of(border, {}, {})
	filter: ^svg.Layer_Filter
	slots, reach := 2, [2]int{}
	fainter, is_fainter := opacity_of(p, s, text)
	if !is_fainter {
		filter = filter_open(p, s, text, pixels_of(moved_bounds(p, effect, border), {}, {}), 1, false, p.enlarged == effect)
		if filter != nil && filter.state == .Nothing {
			return
		}
		if filter != nil && filter.state == .Filter {
			slots, reach = filter.slots, filter.reach
		} else {
			filter = nil
		}
	}

	// What there is to draw, and what has to be drawn for what is seen, in pixels of the space that the frame is in
	shown := draw.Rect{clip.x - corner.x + from.x, clip.y - corner.y + from.y, clip.w, clip.h}
	near := draw.Rect{shown.x - reach.x, shown.y - reach.y, shown.w + 2 * reach.x, shown.h + 2 * reach.y}
	ink := near
	if f.node != p.d.html { // that one has all of the window for its background
		all, _, any := run_area(p, first, last, effect, {f32(near.x), f32(near.y), f32(near.w), f32(near.h)})
		ink = {}
		if any {
			ink.x, ink.y = int(math.floor(all.x)), int(math.floor(all.y))
			ink.w, ink.h = int(math.ceil(all.x + all.w)) - ink.x, int(math.ceil(all.y + all.h)) - ink.y
		}
		if backdrop >= 0 {
			ink = around(ink, draw.intersect(box, near))
		}
	}
	rect := svg.layer_filter_rect(filter, ink, shown) if filter != nil else draw.intersect(ink, shown)
	if draw.is_empty(rect) {
		return
	}
	rows := rect.h
	if most := pixels_left(p, max(rect.w, rect.h)) / (slots * rect.w); most < rows {
		if rows = most - 2 * reach.y; rows < BAND_LEAST || filter != nil && filter.has_shape {
			plain(p, onto, clip, from, corner, first, last, effect, depth)
			return
		}
	}
	opacity := u32(s.opacity * fainter * 255 + 0.5)
	is_over := filter == nil && backdrop < 0 && f.node != p.d.html
	for i := first; i < last && is_over; i += 1 {
		is_over = !is_backdrop(p, i, effect) // that one is not to see what is behind the layer
	}
	for top := rect.y; top < rect.y + rect.h; top += rows {
		band := draw.Rect{rect.x, top, rect.w, min(rows, rect.y + rect.h - top)}
		part := draw.intersect(rect, {rect.x, top - reach.y, rect.w, band.h + 2 * reach.y}) if rows < rect.h else rect
		filter_band(p, onto, clip, from, corner, first, last, effect, depth, filter, slots, band, part, opacity, backdrop, is_over, &cut) or_break
	}
}

/*
The box that the lengths of its filters are parts of: the border box, and our choice, as browsers do, all boxes in it that are
transformed, unless something between cuts them off. What is only positioned outside does not count.
https://github.com/w3c/csswg-drafts/issues/13964
*/
@(private = "file")
moved_bounds :: proc "contextless" (p: ^Page, effect: u16, border: layout.Rect) -> layout.Rect {
	x0, y0, x1, y1 := border.x, border.y, border.x + border.w, border.y + border.h
	is_empty := border.w <= 0 || border.h <= 0
	next: for i in int(effect) + 1 ..< p.l.frame_count { // a frame comes behind those around it
		f := &p.frames[i]
		if f.kind != .Moved || f.is_away {
			continue
		}
		r := f.rect
		for at := u16(i); at != effect; at = p.frames[at].outer {
			if at < effect || p.frames[at].kind != .Moved {
				continue next
			}
			r = layout.rect_moved(css.flat_of(p.frames[at].m), r)
		}
		if r.w <= 0 || r.h <= 0 {
			continue
		}
		r = shifted(r, p.seen[effect].shift)
		if is_empty {
			x0, y0, x1, y1, is_empty = r.x, r.y, r.x + r.w, r.y + r.h, false
		} else {
			x0, y0, x1, y1 = min(x0, r.x), min(y0, r.y), max(x1, r.x + r.w), max(y1, r.y + r.h)
		}
	}
	return {x0, y0, x1 - x0, y1 - y0}
}

/*
Where the one <filter> of a frame paints, in the space that it is in. That can end between two pixels of that, which are on
the page if the space is enlarged. Not ok if there is no such filter.
https://www.w3.org/TR/filter-effects-1/#FilterEffectsRegion
*/
@(private)
region_seen :: proc "contextless" (p: ^Page, frame: u16) -> (r: layout.Rect, ok: bool) {
	f := &p.frames[frame]
	s := &p.styles[f.style]
	temp := dsa.arena_temp_begin(&p.layers)
	defer dsa.arena_temp_end(temp)
	box := pixels_of(moved_bounds(p, frame, shifted(f.rect, p.seen[f.outer].shift)), {}, {})
	filter := filter_open(p, s, css.rare_of(&p.c, s).filter, box, 1, false)
	if filter == nil || filter.state != .Filter || filter.region == {} {
		return
	}
	return {f32(filter.region[0]), f32(filter.region[1]), f32(filter.region[2]), f32(filter.region[3])}, true
}

// How much all filters of a list leave to be seen, if they do nothing else. Not ok if one of them does, and then it is 1.
// https://www.w3.org/TR/filter-effects-1/#funcdef-filter-opacity
@(private = "file")
opacity_of :: proc "contextless" (p: ^Page, s: ^css.Style, text: css.Span) -> (part: f32, ok: bool) {
	if text.count == 0 {
		return 1, true
	}
	list: [css.FILTERS_MOST]css.Filter
	part = 1
	for &one in list[:css.filters_of(&p.c, s, text, &list)] {
		if one.kind != .Opacity {
			return 1, false
		}
		part *= one.amount
	}
	return part, true
}

// Does that for some rows. `part` is what is drawn for them. `is_over`: it is drawn over a copy of what is there, and mixed with that.
// So the edges of letters stay as they are without a layer, where a pixel lets more through of one color than of another.
@(private = "file")
filter_band :: proc "contextless" (p: ^Page, onto: Grounds, clip: draw.Rect, from, corner: [2]int, first, last: int, effect: u16, depth: int, filter: ^svg.Layer_Filter, slots: int, band, part: draw.Rect, opacity: u32, backdrop: int, is_over: bool, cut: ^draw.Clip) -> bool {
	to := onto.black
	temp := dsa.arena_temp_begin(&p.layers)
	defer dsa.arena_temp_end(temp)
	size := part.w * part.h
	pixels := pixels_take(p, slots * size)
	if pixels == nil {
		return false
	}
	all := p.layers.used
	p.layers.used = all - (slots - 2) * size * size_of(u32) // what comes behind the first two is free for filters in this one
	grounds := [2]draw.Surface{draw.surface(raw_data(pixels), part.w, part.w, part.h), draw.surface(raw_data(pixels[size:]), part.w, part.w, part.h)}
	window := p.window
	p.window.x += from.x - corner.x - part.x
	p.window.y += from.y - corner.y - part.y
	shift := [2]int{corner.x - from.x, corner.y - from.y} // from that space to the pixels of the surface
	for ground, i in grounds {
		if is_over {
			if below := &to if i == 0 else onto.white; below != nil {
				for y in 0 ..< part.h {
					copy(ground.pixels[y * ground.pitch:][:part.w], below.pixels[(part.y + y + shift.y) * below.pitch + part.x + shift.x:][:part.w])
				}
			}
			continue
		}
		draw.fill(ground, ground.clip, 0 if i == 0 else 0xFFFFFF)
		if p.frames[effect].node == p.d.html { // https://www.w3.org/TR/filter-effects-1/#FilterProperty: that of the root is for the background of the page too
			draw.fill(ground, ground.clip, p.l.ground & 0xFFFFFF)
			if p.l.ground_style != 0 {
				ground_picture(p, ground, pixels_of(p.l.ground_at, {part.x, part.y}, {}), &p.styles[p.l.ground_style])
			}
		}
	}
	if backdrop >= 0 {
		into := Grounds{grounds[0], &grounds[1]}
		backdrop_paint(p, onto, from, corner, backdrop, p.seen[p.frames[effect].outer].filter, depth, &into, {part.x - from.x + corner.x, part.y - from.y + corner.y})
	}
	backdrops_paint(p, grounds[0], &grounds[1] if !is_over || onto.white != nil else nil, {part.x, part.y}, {}, first, last, effect, depth)
	p.window = window
	p.layers.used = all
	made := pixels[:size]
	if !is_over {
		svg.layer_join(made, pixels[size:][:size])
	}
	if filter != nil {
		made = filter_run(p, filter, pixels, part) or_return
	}
	into := draw.intersect({band.x - from.x + corner.x, band.y - from.y + corner.y, band.w, band.h}, draw.intersect(to.clip, clip))
	for y in into.y ..< into.y + into.h {
		start := (y - corner.y + from.y - part.y) * part.w + into.x - corner.x + from.x - part.x
		row := made[start:][:into.w]
		cover: []u8
		if cut.has_mask {
			cover = draw.clip_row(cut, into.x - corner.x + from.x, y - corner.y + from.y, into.w)
		}
		for above, i in row {
			if above == 0 && !is_over {
				continue
			}
			seen := opacity if cover == nil else (opacity * u32(cover[i]) + 127) / 255
			for ground, which in ([2]^draw.Surface{&to, onto.white}) {
				if ground != nil {
					pixel := &ground.pixels[y * ground.pitch + into.x + i]
					pixel^ = layer_mix(pixel^, pixels[which * size + start + i] | 0xFF << 24 if is_over else above, seen)
				}
			}
		}
	}
	return true
}

@(private = "file")
around :: proc "contextless" (a, b: draw.Rect) -> (r: draw.Rect) {
	if draw.is_empty(a) || draw.is_empty(b) {
		return b if draw.is_empty(a) else a
	}
	r.x, r.y = min(a.x, b.x), min(a.y, b.y)
	r.w, r.h = max(a.x + a.w, b.x + b.w) - r.x, max(a.y + a.h, b.y + b.h) - r.y
	return
}

/*
The picture of a filter() in that size, out of what `paint` draws on the two surfaces. It is in p.layers, so that whoever asks
has to give that back. Not ok if it is to be drawn as if there was no filter.
https://www.w3.org/TR/filter-effects-1/#FilterCSSImageValue
*/
@(private)
filtered_open :: proc "contextless" (p: ^Page, s: ^css.Style, text: css.Span, size: [2]int) -> (f: ^svg.Layer_Filter, grounds: [2]draw.Surface, ok: bool) {
	box := draw.Rect{0, 0, size.x, size.y}
	f = filter_open(p, s, text, box, 1, false)
	if f == nil || f.state == .Without || size.x * size.y * max(f.slots, 2) > pixels_left(p, max(size.x, size.y)) {
		return
	}
	pixels := pixels_take(p, max(f.slots, 2) * size.x * size.y)
	if pixels == nil {
		return
	}
	for &ground, i in grounds {
		ground = draw.surface(raw_data(pixels[i * size.x * size.y:]), size.x, size.x, size.y)
		draw.fill(ground, box, 0 if i == 0 else 0xFFFFFF)
	}
	return f, grounds, true
}

// Once all is drawn there: the picture, whose pixels say in their upper byte how solid they are
@(private)
filtered_make :: proc "contextless" (p: ^Page, f: ^svg.Layer_Filter, grounds: [2]draw.Surface) -> (made: Picture, ok: bool) {
	w, h := grounds[0].width, grounds[0].height
	pixels := ([^]u32)(grounds[0].pixels)[:max(f.slots, 2) * w * h]
	svg.layer_join(pixels[:w * h], pixels[w * h:][:w * h])
	layer := pixels[:w * h]
	if f.state == .Nothing {
		for &pixel in layer {
			pixel = 0
		}
	} else {
		layer = filter_run(p, f, pixels, {0, 0, w, h}) or_return
	}
	for &pixel in layer {
		if a := pixel >> 24; a > 0 && a < 255 {
			red, green, blue := (pixel >> 16 & 255 * 255 + a / 2) / a, (pixel >> 8 & 255 * 255 + a / 2) / a, (pixel & 255 * 255 + a / 2) / a
			pixel = a << 24 | min(red, 255) << 16 | min(green, 255) << 8 | min(blue, 255)
		}
	}
	return {surface = draw.surface(raw_data(layer), w, w, h), whole = {w, h}}, true
}
