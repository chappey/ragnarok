#+vet !unused-procedures
package css

import "lib:html"
import "lib:math"

/*
What makes boxes shine: gradients, shadows, pictures that fit, and the colors of other spaces.

https://www.w3.org/TR/css-images-3/ https://www.w3.org/TR/css-backgrounds-3/ https://www.w3.org/TR/css-color-4/
Left out: conic-gradient(), and spaces to mix colors in other than that of the screen.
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

GRADIENT_STOPS :: 24 // our choice

Stop :: struct {
	at:    f32, // 0 is the start of the gradient, and 1 its end
	color: u32,
}

// At p it is as far as `dot(p, way) + start`, or if it is radial, the length of `(p - center) * way`
Gradient :: struct {
	radial, repeats: bool,
	way, center: [2]f32,
	start: f32,
	stops: [GRADIENT_STOPS]Stop,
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
			case html.same(word, "in"): // a color space, which we do not mind
				for {
					before := ahead
					one := next_solid(&ahead)
					if one.kind == .Ident && !html.same(text_of(c, one.text), "at") {
						continue
					}
					ahead = before
					break
				}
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
			if i + 1 < count && !pieces[i + 1].comma {
				continue // its place comes next
			}
			if g.count < len(g.stops) {
				g.stops[g.count] = {UNSAID, color}
				g.count += 1
			}
		case .Length, .Percent, .Number:
			if fresh || !has_color || g.count == len(g.stops) {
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
	return g, true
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
	text := rare_of(c, s).shadow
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

// How far they reach out of the box
shadow_reach :: proc "contextless" (c: ^Sheets, s: ^Style) -> (reach: f32) {
	all: [SHADOWS_MOST]Shadow
	for one in all[:shadows_of(c, s, &all)] {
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

// -- Colors --

// Between two colors, each as strong as it is solid. https://www.w3.org/TR/css-color-4/#interpolation-alpha
@(private)
colors_mix :: proc "contextless" (a, b: u32, part: f32) -> (mixed: u32) {
	part_a, part_b := f32(a >> 24) * (1 - part), f32(b >> 24) * part
	alpha := part_a + part_b
	if alpha <= 0 {
		return b & 0xFFFFFF
	}
	mixed = u32(clamp(alpha, 0, 255) + 0.5)
	for shift in ([3]u32{16, 8, 0}) {
		value := (f32(a >> shift & 255) * part_a + f32(b >> shift & 255) * part_b) / alpha
		mixed = mixed << 8 | u32(clamp(value, 0, 255) + 0.5)
	}
	return
}

// Behind the ( of color-mix(). The space to mix in is taken for that of the screen.
// https://www.w3.org/TR/css-color-5/#color-mix
@(private)
color_mix :: proc "contextless" (r: ^Reader, depth: int) -> (color: u32, ok: bool) {
	colors: [2]u32
	parts := [2]f32{-1, -1}
	at, commas := 0, 0
	has: [2]bool
	for {
		t := next_solid(r)
		#partial switch t.kind {
		case .End, .Close:
			if !has[0] || !has[1] {
				return
			}
			a, b := parts[0], parts[1]
			a, b = a if a >= 0 else 100 - b if b >= 0 else 50, b if b >= 0 else 100 - a if a >= 0 else 50
			sum := a + b
			if sum <= 0 {
				return
			}
			color = colors_mix(colors[0], colors[1], b / sum)
			if sum < 100 {
				color = color & 0xFFFFFF | u32(f32(color >> 24) * sum / 100 + 0.5) << 24
			}
			return color, true
		case .Comma:
			commas += 1
			at = commas - 1
			if at > 1 {
				return
			}
		case .Percent:
			if commas == 0 {
				return
			}
			parts[at] = clamp(t.number, 0, 100)
		case:
			if commas > 0 {
				colors[at] = color_token(r, &t, depth + 1) or_return
				has[at] = true
			}
		}
	}
}

// From how strong and in which direction to the two axes. https://www.w3.org/TR/css-color-4/#lch-to-lab
@(private)
polar :: proc "contextless" (p: [4]f32) -> [4]f32 {
	sine, cosine := math.sincos(clamp(p[2], -1e5, 1e5) * math.PI / 180)
	return {p[0], max(p[1], 0) * cosine, max(p[1], 0) * sine, p[3]}
}

// https://www.w3.org/TR/css-color-4/#color-conversion-code
@(private)
from_light :: proc "contextless" (r, g, b, alpha: f32) -> (mixed: [4]f32) {
	for v, i in ([3]f32{r, g, b}) {
		mixed[i] = 255 * (12.92 * v if v <= 0.0031308 else 1.055 * math.pow(min(v, 1), 1 / 2.4) - 0.055)
	}
	mixed[3] = alpha
	return
}

@(private)
oklab_mix :: proc "contextless" (p: [4]f32) -> [4]f32 {
	light := clamp(p[0], 0, 1)
	l := light + 0.3963377774 * p[1] + 0.2158037573 * p[2]
	m := light - 0.1055613458 * p[1] - 0.0638541728 * p[2]
	s := light - 0.0894841775 * p[1] - 1.2914855480 * p[2]
	l, m, s = l * l * l, m * m * m, s * s * s
	return from_light(
		4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
		-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
		-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
		p[3],
	)
}

@(private)
lab_mix :: proc "contextless" (p: [4]f32) -> [4]f32 {
	fy := (clamp(p[0], 0, 100) + 16) / 116
	back :: proc "contextless" (f: f32) -> f32 {
		return f * f * f if f > 24.0 / 116 else (116 * f - 16) * 27 / 24389
	}
	// As it is under the white of paper, D50, with what turns that into the one of the screen
	x, y, z := back(fy + p[1] / 500) * 0.9642957, back(fy), back(fy - p[2] / 200) * 0.8251046
	return from_light(
		3.1341359 * x - 1.6173864 * y - 0.4906620 * z,
		-0.9787955 * x + 1.9162544 * y + 0.0334427 * z,
		0.0719554 * x - 0.2289768 * y + 1.4053861 * z,
		p[3],
	)
}
