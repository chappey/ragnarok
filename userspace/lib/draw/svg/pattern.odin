package svg

import "lib:draw"
import "lib:dsa"
import "lib:encoding/xml"
import "lib:math"

// Patterns: https://www.w3.org/TR/SVG2/pservers.html#Patterns
// One tile is drawn as a small picture of its own, which the shape is then filled from. One in another one is left out.

@(private)
TILE_PIXELS :: 384 * 384 // our choice, like the next ones. A larger tile is drawn smaller, and stretched
@(private)
TILE_SIDE   :: 1024
@(private = "file")
TILE_POINTS :: 8 * 1024
@(private = "file")
TILE_EDGES  :: 8 * 1024

@(private)
Tile :: struct {
	back:          draw.Mat2D, // from the pixels of the picture to those of the tile
	width, height: int,
	pixels, white: []u32, // 0xAARRGGBB
	// Many shapes in a row often have the same one
	at:            int, // of its element in the text, or 0
	m:             draw.Mat2D,
}

@(private)
tile_bytes :: proc "contextless" (d: ^Drawing) -> int {
	if !d.has_patterns {
		return 0
	}
	return room_bytes(TILE_SIDE, TILE_SIDE, TILE_POINTS, TILE_EDGES, tile_masks(d)) + 2 * (TILE_PIXELS * size_of(u32) + 16)
}

@(private = "file")
tile_masks :: proc "contextless" (d: ^Drawing) -> int {
	return CLIPS_MOST * TILE_PIXELS if d.has_clips else 0
}

@(private)
tile_open :: proc "contextless" (r: ^Render, a: ^dsa.Arena) -> bool {
	r.inner = room_open(a, r.d, TILE_SIDE, TILE_SIDE, TILE_POINTS, TILE_EDGES, tile_masks(r.d))
	black := dsa.arena_reserve(a, TILE_PIXELS * size_of(u32), 16)
	white := dsa.arena_reserve(a, TILE_PIXELS * size_of(u32), 16)
	if r.inner == nil || black == nil || white == nil {
		return false
	}
	r.tile.pixels = ([^]u32)(raw_data(black))[:TILE_PIXELS]
	r.tile.white = ([^]u32)(raw_data(white))[:TILE_PIXELS]
	return true
}

// What the first of several linked elements says that has the attribute
@(private)
link_value :: proc "contextless" (links: []string, name: string) -> (value, from: string) {
	for attributes in links {
		if text, ok := xml.attribute(attributes, name); ok {
			return text, attributes
		}
	}
	return
}

// Makes r.tile for the shape in r.path. What a pattern does not say, or what it has nothing of in it, the one that it
// links to has. https://www.w3.org/TR/SVG2/pservers.html#PatternElementHrefAttribute
@(private)
tile_make :: proc "contextless" (r: ^Render, s: ^State, id: string) -> Shade_State {
	d := r.d
	chain: [LINKS_MOST]string // their attributes
	count, content := 0, -1
	one := id_find(r, id)
	for one != nil && count < LINKS_MOST {
		scanner := xml.Scanner{text = d.text, at = one.at}
		t := xml.token_next(&scanner) or_break
		if t.name != "pattern" {
			break
		}
		chain[count] = t.attributes
		count += 1
		for content < 0 && !t.is_empty {
			inside := xml.token_next(&scanner) or_break
			if inside.kind == .Close {
				break
			}
			content = one.at if inside.kind == .Open else content
		}
		charge(r, scanner.at - one.at) // for each shape that is filled with it
		one = id_find(r, link_of(t.attributes))
	}
	if count == 0 || r.inner == nil {
		return .Missing
	}
	if content < 0 {
		return .Nothing
	}
	all := chain[:count]
	units, _ := link_value(all, "patternUnits")
	content_units, _ := link_value(all, "patternContentUnits")
	is_user := units == "userSpaceOnUse"
	is_boxed := content_units == "objectBoundingBox"
	box := shape_box(r)
	if (!is_user || is_boxed) && (box[2] <= 0 || box[3] <= 0) { // https://www.w3.org/TR/SVG2/coords.html#ObjectBoundingBoxUnits
		return .Nothing
	}
	area: [4]f64
	for name, i in ([4]string{"x", "y", "width", "height"}) {
		text, _ := link_value(all, name)
		v, _ := length_read(text)
		area[i] = length_in(r.view if is_user else 1, v, .Down if i & 1 == 1 else .Across)
	}
	if !is_user {
		area = {box[0] + area[0] * box[2], box[1] + area[1] * box[3], area[2] * box[2], area[3] * box[3]}
	}
	if !(area[2] > 0 && area[3] > 0) { // it is not painted at all, without a mistake
		return .Nothing
	}
	m := s.m
	if text, _ := link_value(all, "patternTransform"); text != "" {
		m = draw.mat2d_concat(transform_read(text), m)
	}
	back, ok := draw.mat2d_invert(m)
	if !ok {
		return .Nothing
	}
	// As many pixels as it has on the picture, but for what is too large
	wide := area[2] * math.sqrt(m.a * m.a + m.b * m.b)
	high := area[3] * math.sqrt(m.c * m.c + m.d * m.d)
	wide, high = clamp(wide, 1, TILE_SIDE), clamp(high, 1, TILE_SIDE)
	if wide * high > TILE_PIXELS {
		less := math.sqrt(TILE_PIXELS / (wide * high))
		wide, high = max(wide * less, 1), max(high * less, 1)
		if wide * high > TILE_PIXELS { // one of them was a single pixel
			wide, high = min(wide, TILE_PIXELS / high), min(high, TILE_PIXELS / wide)
		}
	}
	tile := &r.tile
	width, height := max(int(wide + 0.5), 1), max(int(high + 0.5), 1)
	if width * height > TILE_PIXELS {
		width, height = max(int(wide), 1), max(int(high), 1)
	}
	inner := draw.MAT2D_ONE
	if text, from := link_value(all, "viewBox"); text != "" {
		view, has_view := box_read(from)
		if has_view {
			_, fit := link_value(all, "preserveAspectRatio")
			inner = draw.mat2d_concat(fit_matrix(view, area[2], area[3], fit_read(fit)), draw.mat2d_translate(area[0], area[1]))
			is_boxed = false
		}
	}
	if is_boxed {
		inner = {box[2], 0, 0, box[3], box[0], box[1]}
	}
	to_tile := draw.mat2d_concat(draw.mat2d_translate(-area[0], -area[1]), draw.mat2d_scale(f64(width) / area[2], f64(height) / area[3]))
	inner = draw.mat2d_concat(inner, to_tile)
	tile.back = draw.mat2d_concat(back, to_tile)
	if tile.at == content && tile.m == inner && tile.width == width && tile.height == height {
		return .Shade
	}
	tile.at, tile.m, tile.width, tile.height = content, inner, width, height
	black, white := tile.pixels[:width * height], tile.white[:width * height]
	for i in 0 ..< len(black) {
		black[i], white[i] = 0, 0xFFFFFF
	}
	charge(r, USE_WORK + 4 * len(black))
	q := r.inner
	q.work, q.asked, q.check, q.user_ptr, q.is_cut, q.view = r.work, r.asked, r.check, r.user_ptr, false, r.view
	q.pool, q.filters, q.shapes = r.pool, r.filters, r.shapes
	used := Used{is_pattern = true}
	for pixels in ([2][]u32{black, white}) {
		q.to = draw.surface(raw_data(pixels), width, width, height)
		q.states[0] = state_first(d, inner, q.to.clip, q.masks)
		q.states[0].view = r.view
		tree_draw(q, content, 1, 0, &used)
	}
	r.work, r.asked = q.work, q.asked
	r.is_cut |= q.is_cut
	through_join(black, white)
	return .Shade
}

// Between the pixels of the tile it mixes the four around, by how much of each is to be seen.
@(private)
tile_shade :: proc "contextless" (user_ptr: rawptr, x, y: int, colors: []u32) {
	tile := (^Tile)(user_ptr)
	p := draw.mat2d_point(tile.back, {f64(x) + 0.5, f64(y) + 0.5}) - 0.5
	step := [2]f64{tile.back.a, tile.back.b}
	size := [2]f64{f64(tile.width), f64(tile.height)}
	for &color in colors {
		at := p - {math.floor(p.x / size.x), math.floor(p.y / size.y)} * size
		p += step
		if !(at.x >= 0 && at.y >= 0 && at.x <= size.x && at.y <= size.y) { // no number, or rounded
			at = 0
		}
		left, top := min(int(at.x), tile.width - 1), min(int(at.y), tile.height - 1)
		right, bottom := left + 1 if left + 1 < tile.width else 0, top + 1 if top + 1 < tile.height else 0
		part_x, part_y := f32(clamp(at.x - f64(left), 0, 1)), f32(clamp(at.y - f64(top), 0, 1))
		if part_x < 1.0 / 256 && part_y < 1.0 / 256 {
			color = tile.pixels[top * tile.width + left]
			continue
		}
		sum: [4]f32
		add :: #force_inline proc "contextless" (sum: ^[4]f32, pixel: u32, part: f32) {
			alpha := f32(pixel >> 24) * part
			sum^ += {f32(pixel >> 16 & 0xFF) * alpha, f32(pixel >> 8 & 0xFF) * alpha, f32(pixel & 0xFF) * alpha, alpha}
		}
		add(&sum, tile.pixels[top * tile.width + left], (1 - part_x) * (1 - part_y))
		add(&sum, tile.pixels[top * tile.width + right], part_x * (1 - part_y))
		add(&sum, tile.pixels[bottom * tile.width + left], (1 - part_x) * part_y)
		add(&sum, tile.pixels[bottom * tile.width + right], part_x * part_y)
		if sum[3] <= 0 {
			color = 0
			continue
		}
		color = u32(min(sum[3], 255) + 0.5) << 24
		for i in 0 ..< 3 {
			color |= u32(min(sum[i] / sum[3], 255) + 0.5) << uint(16 - 8 * i)
		}
	}
}