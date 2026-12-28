#+vet !unused-procedures
package css

import "lib:math"
import "lib:web/html"

/*
What makes boxes shine: gradients, shadows, and pictures that fit.

https://www.w3.org/TR/css-images-3/ https://www.w3.org/TR/css-backgrounds-3/
Left out: conic-gradient().
*/

GROUNDS_MOST :: 8 // our choice

Ground :: struct {
	url, gradient: Span, // one of them, or none
	place:  [2]Len,
	size:   Span, // for ground_size
	repeat: Word,
}

// The layers behind a box, the topmost one first. https://www.w3.org/TR/css-backgrounds-3/#layering
grounds_of :: proc "contextless" (c: ^Sheets, s: ^Style, all: ^[GROUNDS_MOST]Ground) -> (count: int) {
	text := s.picture
	if text.count == 0 {
		return
	}
	r := Reader{c, int(text.at), int(text.at + text.count)}
	from := r.at
	if !has_fold(text_of(c, text), "(") { // the address in an old attribute
		all[0] = {url = text, repeat = .Repeat}
		return 1
	}
	for {
		t := next(&r)
		if t.kind == .Function || t.kind == .Open {
			block_skip(&r)
			continue
		}
		if t.kind != .End && t.kind != .Comma {
			continue
		}
		layer := ground_layer(c, from, int(t.at) if t.kind == .Comma else int(text.at + text.count))
		g := Ground{url = layer.url, gradient = layer.gradient, size = layer.size, repeat = s.word[.Background_Repeat]}
		g.place = {s.length[.Background_X], s.length[.Background_Y]}
		if g.size.count == 0 {
			g.size = rare_of(c, s).ground_size
		}
		if count > 0 {
			if layer.at.count > 0 {
				g.place = place_of(c, s, layer.at)
			}
			if word := word_find(text_of(c, layer.repeat)); layer.repeat.count > 0 && word_fits(.Background_Repeat, word) {
				g.repeat = word
			}
		}
		all[count] = g
		count += 1
		if t.kind == .End || count == len(all) {
			return
		}
		from = r.at
	}
}

// Where something is within something else, of a position in a text
@(private)
place_of :: proc "contextless" (c: ^Sheets, s: ^Style, text: Span) -> (place: [2]Len) {
	pieces: [PIECES_MOST]Piece
	sizes := sizes_of(c, s)
	if count, ok := pieces_read(c, int(text.at), int(text.at + text.count), &sizes, &pieces); ok {
		if both, fits := position_take(pieces[:count]); fits {
			return {length_make(c, &both[0], &sizes), length_make(c, &both[1], &sizes)}
		}
	}
	return
}

@(private)
of_side :: #force_inline proc "contextless" (l: Len, side: f32) -> f32 {
	return l.px + f32(l.part) * side / 10000
}

// The background is only seen where the text is. https://www.w3.org/TR/css-backgrounds-4/#background-clip
is_text_ground :: proc "contextless" (c: ^Sheets, s: ^Style) -> bool {
	return s.rare != 0 && html.same(text_of(c, rare_of(c, s).ground_clip), "text")
}

// -- Gradients --

GRADIENT_STOPS :: 24 // our choice: that a page has
@(private)
SPACE_STOPS :: 48 // our choice: with those that stand in for the way between two colors in another space

Stop :: struct {
	at:    f32, // 0 is the start of the gradient, and 1 its end
	color: u32,
}

// At p it is as far as `dot(p, way) + start`, or if it is radial, the length of `(p - center) * way`
Gradient :: struct {
	radial, repeats: bool,
	way, center: [2]f32,
	start: f32,
	stops: [SPACE_STOPS]Stop,
	count: int,
}

@(private)
gradient_is :: proc "contextless" (name: string) -> bool {
	return html.same(name, "linear-gradient") || html.same(name, "radial-gradient") ||
		html.same(name, "repeating-linear-gradient") || html.same(name, "repeating-radial-gradient")
}

@(private)
Extent :: enum u8 {
	Farthest_Corner,
	Closest_Side,
	Closest_Corner,
	Farthest_Side,
	Given,
}

// Reads one for a box of that size. https://www.w3.org/TR/css-images-3/#gradients
gradient_read :: proc "contextless" (c: ^Sheets, s: ^Style, text: Span, size: [2]f32) -> (g: Gradient, ok: bool) {
	w, h := max(size.x, 1), max(size.y, 1)
	r := Reader{c, int(text.at), int(text.at + text.count)}
	head := next_solid(&r)
	if head.kind != .Function {
		return
	}
	name := text_of(c, head.text)
	g.radial = html.same(name, "radial-gradient") || html.same(name, "repeating-radial-gradient")
	g.repeats = len(name) > 10 && html.same(name[:10], "repeating-")
	sizes := sizes_of(c, s)
	way := [2]f32{0, 1}
	center := [2]f32{w / 2, h / 2}
	how := Blend{}
	has_space := false // else it is that of the screen, or Oklab with a color that is not in an old form
	circle, extent := false, Extent.Farthest_Corner
	radius: [2]f32
	radius_count := 0

	// What comes before the first color, if anything does
	ahead := r
	from := r.at
	seen := false
	loop: for {
		t := next_solid(&ahead)
		#partial switch t.kind {
		case .Comma: break loop
		case .Dimension:
			turn := angle_unit(text_of(c, t.text))
			if !g.radial && turn != 0 {
				sine, cosine := math.sincos(clamp(t.number, -1e6, 1e6) * turn)
				way = {sine, -cosine}
			} else if unit, known := unit_find(text_of(c, t.text)); g.radial && known && radius_count < 2 {
				radius[radius_count] = in_pixels(c, t.number, unit, &sizes)
				radius_count += 1
			} else {
				return
			}
		case .Function: // an angle, or else a color
			before := ahead
			sum: Sum
			if function := text_of(c, t.text); math_is(function) && !g.radial {
				sum = function_read(&ahead, &sizes, function, 0)
			}
			if !sum.ok || sum.type != .Angle {
				ahead = before
				break loop
			}
			sine, cosine := math.sincos(clamp(sum.px, -1e6, 1e6) * math.PI / 180)
			way = {sine, -cosine}
		case .Percent:
			if !g.radial || radius_count == 2 {
				return
			}
			radius[radius_count] = t.number / 100 * (w if radius_count == 0 else h)
			radius_count += 1
		case .Number:
			if t.number != 0 || g.radial {
				return
			}
			way = {0, -1}
		case .Ident:
			word := text_of(c, t.text)
			switch {
			case html.same(word, "to"):
				way = {}
			case html.same(word, "left"):   way.x = -1
			case html.same(word, "right"):  way.x = 1
			case html.same(word, "top"):    way.y = -1
			case html.same(word, "bottom"): way.y = 1
			case html.same(word, "circle"):  circle = true
			case html.same(word, "ellipse"):
			case html.same(word, "closest-side"):    extent = .Closest_Side
			case html.same(word, "closest-corner"):  extent = .Closest_Corner
			case html.same(word, "farthest-side"):   extent = .Farthest_Side
			case html.same(word, "farthest-corner"): extent = .Farthest_Corner
			case html.same(word, "in"):
				how = blend_read(&ahead) or_return
				has_space = true
			case html.same(word, "at"):
				begin_ := ahead.at
				end := begin_
				for {
					before := ahead
					one := next_solid(&ahead)
					if one.kind == .Comma || one.kind == .End || one.kind == .Close || one.kind == .Ident && html.same(text_of(c, one.text), "in") {
						ahead = before
						break
					}
					if one.kind == .Function {
						block_skip(&ahead)
					}
					end = ahead.at
				}
				place := place_of(c, s, span(begin_, end))
				center = {of_side(place.x, w), of_side(place.y, h)}
			case: break loop
			}
		case: break loop // a color
		}
		seen = true
	}
	if seen {
		// The loop stopped behind the comma
		from = ahead.at
	}
	if g.radial {
		near := [2]f32{min(abs(center.x), abs(w - center.x)), min(abs(center.y), abs(h - center.y))}
		far := [2]f32{max(abs(center.x), abs(w - center.x)), max(abs(center.y), abs(h - center.y))}
		// https://www.w3.org/TR/css-images-3/#radial-gradients
		if radius_count > 0 {
			radius.y = radius.y if radius_count == 2 else radius.x
		} else if circle {
			long: f32
			switch extent {
			case .Closest_Side:    long = min(near.x, near.y)
			case .Farthest_Side:   long = max(far.x, far.y)
			case .Closest_Corner:  long = math.sqrt(near.x * near.x + near.y * near.y)
			case .Farthest_Corner, .Given: long = math.sqrt(far.x * far.x + far.y * far.y)
			}
			radius = {long, long}
		} else {
			radius = near if extent == .Closest_Side || extent == .Closest_Corner else far
			if extent == .Closest_Corner || extent == .Farthest_Corner {
				radius *= 1.41421356
			}
		}
		radius = {max(radius.x, 0.01), max(radius.y, 0.01)}
		g.center, g.way = center, {1 / radius.x, 1 / radius.y}
	} else {
		if way.x != 0 && way.y != 0 && abs(way.x) == 1 { // to a corner: https://www.w3.org/TR/css-images-3/#linear-gradient-syntax
			way = {way.x * h, way.y * w}
			way /= math.sqrt(way.x * way.x + way.y * way.y)
		}
		long := max(abs(way.x) * w + abs(way.y) * h, 0.01)
		g.way = way / long
		g.start = 0.5 - (g.way.x * w + g.way.y * h) / 2
		radius.x = long
	}
	end := int(text.at + text.count) - 1
	if end <= from || c.bytes[end] != ')' {
		return
	}
	pieces: [PIECES_MOST]Piece
	count := pieces_read(c, from, end, &sizes, &pieces) or_return
	UNSAID :: f32(-1e9)
	color := u32(0)
	has_color := false
	for i in 0 ..< count {
		d := &pieces[i].d
		fresh := pieces[i].comma || i == 0
		#partial switch d.kind {
		case .Color, .Current:
			color, has_color = d.color if d.kind == .Color else s.color[.Color], true
			if d.unit == .Q && !has_space {
				how, has_space = {space = .Oklab}, true
			}
			if i + 1 < count && !pieces[i + 1].comma {
				continue // its place comes next
			}
			if g.count < GRADIENT_STOPS {
				g.stops[g.count] = {UNSAID, color}
				g.count += 1
			}
		case .Length, .Percent, .Number:
			if fresh || !has_color || g.count == GRADIENT_STOPS {
				continue // a hint for the middle
			}
			g.stops[g.count] = {of_side(length_make(c, d, &sizes), radius.x) / radius.x, color}
			g.count += 1
		case: return
		}
	}
	if g.count < 1 {
		return
	}
	// https://www.w3.org/TR/css-images-3/#color-stop-fixup
	stops := g.stops[:g.count]
	if stops[0].at == UNSAID {
		stops[0].at = 0
	}
	if stops[g.count - 1].at == UNSAID {
		stops[g.count - 1].at = 1
	}
	most := stops[0].at
	for &stop in stops {
		if stop.at != UNSAID {
			most = max(most, stop.at)
			stop.at = most
		}
	}
	for i := 1; i < g.count; i += 1 {
		if stops[i].at != UNSAID {
			continue
		}
		next_at := i
		for stops[next_at].at == UNSAID {
			next_at += 1
		}
		step := (stops[next_at].at - stops[i - 1].at) / f32(next_at - i + 1)
		for k in i ..< next_at {
			stops[k].at = stops[k - 1].at + step
		}
	}
	if how.space != .Srgb {
		stops_bend(&g, how)
	}
	return g, true
}

// Puts colors between those of a gradient that is mixed in another space, near enough to each other to go straight from
// one to the next. https://www.w3.org/TR/css-images-4/#coloring-gradient-line
@(private = "file")
stops_bend :: proc "contextless" (g: ^Gradient, how: Blend) {
	if g.count < 2 {
		return
	}
	own := g.stops
	count := g.count
	steps := (SPACE_STOPS - 1) / (count - 1)
	steps -= steps % 2 if steps > 1 else 0 // so that the middle is right
	g.count = 0
	for i in 0 ..< count - 1 {
		a, b := own[i], own[i + 1]
		from, to := tint_of(a.color), tint_of(b.color)
		for k in 0 ..< (steps if b.at > a.at else 1) {
			part := f32(k) / f32(steps)
			g.stops[g.count] = {math.lerp(a.at, b.at, part), a.color if k == 0 else color_of(tints_mix(from, to, part, how))}
			g.count += 1
		}
	}
	g.stops[g.count] = own[count - 1]
	g.count += 1
}

// The color there, mixed as if it lay on what is behind it. https://www.w3.org/TR/css-images-3/#color-stop-syntax
gradient_color :: proc "contextless" (g: ^Gradient, at: f32) -> u32 {
	stops := g.stops[:g.count]
	last := g.count - 1
	at := at
	if g.repeats {
		first := stops[0].at
		if long := stops[last].at - first; long > 1e-4 {
			at = first + math.wrap(at - first, long)
		}
	}
	if at <= stops[0].at {
		return stops[0].color
	}
	for i in 1 ..= last {
		if at < stops[i].at {
			a, b := stops[i - 1], stops[i]
			return colors_mix(a.color, b.color, (at - a.at) / (b.at - a.at))
		}
	}
	return stops[last].color
}

// -- Shadows: https://www.w3.org/TR/css-backgrounds-3/#box-shadow --

SHADOWS_MOST :: 8 // our choice

Shadow :: struct {
	inset: bool,
	color: u32,
	x, y, blur, spread: f32,
}

// Those of a box, the topmost one first
shadows_of :: proc "contextless" (c: ^Sheets, s: ^Style, all: ^[SHADOWS_MOST]Shadow) -> (count: int) {
	return shadows_read(c, s, rare_of(c, s).shadow, all)
}

// Those of a text, which have no spread. https://www.w3.org/TR/css-text-decor-4/#text-shadow-property
text_shadows_of :: proc "contextless" (c: ^Sheets, s: ^Style, all: ^[SHADOWS_MOST]Shadow) -> (count: int) {
	return shadows_read(c, s, s.text_shadow, all) if s.text_shadow.count > 0 else 0
}

@(private = "file")
shadows_read :: proc "contextless" (c: ^Sheets, s: ^Style, text: Span, all: ^[SHADOWS_MOST]Shadow) -> (count: int) {
	pieces: [PIECES_MOST]Piece
	sizes := sizes_of(c, s)
	number, ok := pieces_read(c, int(text.at), int(text.at + text.count), &sizes, &pieces)
	if !ok {
		return
	}
	lengths: [4]f32
	length_count := 0
	one := Shadow{color = s.color[.Color]}
	for i in 0 ..= number {
		if i == number || pieces[i].comma {
			if length_count >= 2 && one.color >> 24 > 0 {
				one.x, one.y, one.blur, one.spread = lengths[0], lengths[1], clamp(lengths[2], 0, 200), lengths[3]
				if one.x != 0 || one.y != 0 || one.blur > 0 || one.spread != 0 {
					all[count] = one
					count += 1
				}
			}
			if i == number || count == len(all) {
				break
			}
			one = {color = s.color[.Color]}
			lengths, length_count = {}, 0
		}
		d := &pieces[i].d
		#partial switch d.kind {
		case .Color: one.color = d.color
		case .Word:  one.inset |= html.same(text_of(c, pieces[i].name), "inset")
		case .Length, .Number:
			if length_count < 4 {
				lengths[length_count] = clamp(length_make(c, d, &sizes).px, -4000, 4000)
				length_count += 1
			}
		}
	}
	return
}

// How far they reach out of the box, or those of a text out of that
shadow_reach :: proc "contextless" (c: ^Sheets, s: ^Style, of_text := false) -> (reach: f32) {
	all: [SHADOWS_MOST]Shadow
	for one in all[:text_shadows_of(c, s, &all) if of_text else shadows_of(c, s, &all)] {
		if !one.inset {
			reach = max(reach, max(abs(one.x), abs(one.y)) + one.blur * 1.5 + one.spread)
		}
	}
	return
}

// -- Pictures: https://www.w3.org/TR/css-images-3/#the-object-fit --

// Where a picture lies in its box, which cuts it off
object_place :: proc "contextless" (c: ^Sheets, s: ^Style, box, own: [2]f32) -> (at, size: [2]f32) {
	size = box
	if s.rare == 0 || own.x <= 0 || own.y <= 0 {
		return
	}
	rare := rare_of(c, s)
	word := text_of(c, rare.fit)
	x, y := box.x / own.x, box.y / own.y
	switch {
	case html.same(word, "contain"):    size = own * min(x, y)
	case html.same(word, "cover"):      size = own * max(x, y)
	case html.same(word, "none"):       size = own
	case html.same(word, "scale-down"): size = own * min(x, y, 1)
	case: return
	}
	at = (box - size) / 2
	if rare.fit_at.count > 0 {
		place := place_of(c, s, rare.fit_at)
		at = {of_side(place.x, box.x - size.x), of_side(place.y, box.y - size.y)}
	}
	return
}
