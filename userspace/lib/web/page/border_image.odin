package page

import "lib:draw"
import "lib:math"
import "lib:web/css"
import "lib:web/layout"

// Borders that are made of a picture. https://www.w3.org/TR/css-backgrounds-3/#border-images

@(private = "file")
SHARPER_MOST :: 8 // our choice: how many times larger than it is a drawing is asked for, if its slices are
@(private = "file")
DRAWN_MOST   :: 4 << 20 // our choice: pixels that it is asked for in

// Where the tiles of one part are in one direction
@(private = "file")
Tiles :: struct {
	at, step, size: f32, // `at` is that of the first one
	first, last:    int, // those that can be seen, without the last one
}

// Draws the picture of a border, for a box at `r` whose border is that wide. False if there is none, or not yet: then the
// border looks as its style says.
@(private)
border_image_paint :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, border: [css.Side]int, s: ^css.Style, ends: bit_set[layout.End; u16]) -> bool {
	b, has := css.border_image_of(&p.c, s)
	if !has {
		return false
	}
	border := [4]f32{f32(border[.Top]), f32(border[.Right]), f32(border[.Bottom]), f32(border[.Left])}
	is_cut: [4]bool // it goes on in another line there
	if s.word[.Box_Decoration_Break] != .Clone { // else each part looks like a box
		is_cut = {.Goes_Above in ends, .Right not_in ends, .Goes_Below in ends, .Left not_in ends}
	}
	out: [4]int
	for one, i in b.outset {
		out[i] = 0 if is_cut[i] else int(min(one.px + one.times * border[i], 20_000) + 0.5)
	}
	area := draw.Rect{r.x - out[3], r.y - out[0], r.w + out[3] + out[1], r.h + out[0] + out[2]}
	if area.w <= 0 || area.h <= 0 {
		return true
	}
	room := [2]f32{f32(area.w), f32(area.h)}

	// How large the picture is. https://www.w3.org/TR/css-images-3/#default-sizing
	size := room
	unit := p.c.zoom * s.zoom // of a number in a slice
	is_drawing := false
	if from, whole, ok := url_picture(p, &b.pick); ok {
		own := whole * s.zoom
		ratio := own.x / own.y
		if from.loose.width || from.loose.height {
			ratio = from.loose.ratio
			own = {0 if from.loose.width else own.x, 0 if from.loose.height else own.y}
		}
		size = css.ground_size(&p.c, s, {}, room, own, ratio)
		is_drawing = from.pixels == nil
		unit = unit if is_drawing else unit / b.density
	} else if b.paint.count == 0 {
		return false
	}
	if size.x <= 0 || size.y <= 0 {
		return false
	}

	// https://www.w3.org/TR/css-backgrounds-3/#border-image-slice and #border-image-width
	slice, wide: [4]f32
	for i in 0 ..< 4 {
		axis := 1 - i % 2
		cut, width := b.slice[i], b.width[i]
		slice[i] = clamp(cut.times * unit + cut.px + f32(cut.part) * size[axis] / 10000, 0, size[axis])
		wide[i] = slice[i] if width.is_auto else max(width.times * border[i] + width.px + f32(width.part) * room[axis] / 10000, 0)
		wide[i] = 0 if is_cut[i] else wide[i]
	}
	less := min(room.x / max(wide[1] + wide[3], room.x), room.y / max(wide[0] + wide[2], room.y))
	edge: [4]int
	for i in 0 ..< 4 {
		edge[i] = int(wide[i] * less + 0.5)
	}
	edge[1], edge[2] = min(edge[1], area.w - edge[3]), min(edge[2], area.h - edge[0])
	scale: [4]f32 // of the slices, 0 if there is nothing of one
	sharper := f32(1)
	for i in 0 ..< 4 {
		scale[i] = f32(edge[i]) / slice[i] if slice[i] > 0 else 0
		sharper = max(sharper, scale[i])
	}

	drawn := size
	if is_drawing {
		drawn *= min(sharper, SHARPER_MOST)
		for drawn.x * drawn.y > DRAWN_MOST {
			drawn /= 2
		}
	}
	pixels := [2]int{max(int(min(drawn.x, 20_000) + 0.5), 1), max(int(min(drawn.y, 20_000) + 0.5), 1)}
	from, is_paint, ok := pick_open(p, s, &b.pick, pixels)
	if !ok {
		return false
	}
	if !is_paint {
		pixels = {from.width, from.height}
	}

	// Both the picture and the area in three columns and three rows
	source, target: [2][4]int
	middle, zoomed: [2]f32
	for axis in 0 ..< 2 {
		before, after := 3 if axis == 0 else 0, 1 if axis == 0 else 2
		source[axis] = {0, source_cut(slice[before], size[axis], pixels[axis]), pixels[axis] - source_cut(slice[after], size[axis], pixels[axis]), pixels[axis]}
		start := area.x if axis == 0 else area.y
		end := start + (area.w if axis == 0 else area.h)
		target[axis] = {start, start + edge[before], end - edge[after], end}
		middle[axis] = size[axis] - slice[before] - slice[after]
		first, second := 0 if axis == 0 else 3, 2 if axis == 0 else 1 // the middle part is scaled as the edge beside it
		zoomed[axis] = scale[first] if scale[first] > 0 else scale[second] if scale[second] > 0 else 1
	}
	for row in 0 ..< 3 {
		for column in 0 ..< 3 {
			if row == 1 && column == 1 && !b.fills {
				continue
			}
			part := draw.Rect{source.x[column], source.y[row], source.x[column + 1] - source.x[column], source.y[row + 1] - source.y[row]}
			place := draw.Rect{target.x[column], target.y[row], target.x[column + 1] - target.x[column], target.y[row + 1] - target.y[row]}
			into := draw.clipped(to, place)
			if part.w <= 0 || part.h <= 0 || into.clip.w <= 0 || into.clip.h <= 0 {
				continue
			}
			across := b.repeat.x if column == 1 else .Stretch
			down := b.repeat.y if row == 1 else .Stretch
			zoom := [2]f32{zoomed.x if row == 1 else scale[row], zoomed.y if column == 1 else scale[3 if column == 0 else 1]}
			xs := tiles_of(across, place.x, place.w, middle.x * zoom.x, part.w, into.clip.x, into.clip.w)
			ys := tiles_of(down, place.y, place.h, middle.y * zoom.y, part.h, into.clip.y, into.clip.h)
			for j in ys.first ..< ys.last {
				top, bottom := tile_at(&ys, j)
				for i in xs.first ..< xs.last {
					left, right := tile_at(&xs, i)
					part_draw(p, into, {left, top, right - left, bottom - top}, from, part, is_paint)
				}
			}
		}
	}
	return true
}

// How many of the pixels of a picture a slice has, at least one if there is something of it
@(private = "file")
source_cut :: proc "contextless" (slice, size: f32, pixels: int) -> int {
	return clamp(int(slice / size * f32(pixels) + 0.5), 1, pixels) if slice > 0 else 0
}

// https://www.w3.org/TR/css-backgrounds-3/#border-image-repeat
@(private = "file")
tiles_of :: proc "contextless" (how: css.Word, at, wide: int, own: f32, pixels, seen_at, seen: int) -> (t: Tiles) {
	room := f32(wide)
	size := max(own, 1) // our choice: no smaller than a pixel
	count := 1
	t = {step = room, size = room}
	#partial switch how if pixels > 1 || how == .Space else .Stretch { // of one pixel all look like one
	case .Repeat: // one is in the middle
		before := max(math.ceil((room - size) / 2 / size), 0)
		t = {at = (room - size) / 2 - before * size, step = size, size = size}
		count = 2 * int(before) + 1
	case .Round:
		count = max(int(room / size + 0.5), 1)
		t.step = room / f32(count)
		t.size = t.step
	case .Space:
		count = int(room / size + 1.0 / 256)
		gap := max(room - f32(count) * size, 0) / f32(count + 1)
		t = {at = gap, step = size + gap, size = size}
	}
	t.at += f32(at)
	t.first = clamp(int((f32(seen_at) - t.at) / t.step) - 1, 0, count)
	t.last = clamp(int((f32(seen_at + seen) - t.at) / t.step) + 2, t.first, count)
	return
}

@(private = "file")
tile_at :: #force_inline proc "contextless" (t: ^Tiles, i: int) -> (from, to: int) {
	at := t.at + f32(i) * t.step
	return int(math.floor(at + 0.5)), int(math.floor(at + t.size + 0.5))
}

// Draws a part of a picture, or of the gradient that is open, in a size of its own
@(private = "file")
part_draw :: proc "contextless" (p: ^Page, to: draw.Surface, r: draw.Rect, from: draw.Surface, part: draw.Rect, is_paint: bool) {
	if !is_paint {
		from := from
		from.pixels = from.pixels[part.y * from.pitch + part.x:]
		from.width, from.height = part.w, part.h
		picture_draw(to, r, from)
		return
	}
	seen := draw.intersect(r, to.clip)
	for y in seen.y ..< seen.y + seen.h {
		down := part.y + (2 * (y - r.y) + 1) * part.h / (2 * r.h)
		for &pixel, i in to.pixels[y * to.pitch + seen.x:][:max(seen.w, 0)] {
			across := part.x + (2 * (seen.x + i - r.x) + 1) * part.w / (2 * r.w)
			pixel = over(pixel, table_color(p, gradient_at(&p.gradient, across, down)))
		}
	}
}
