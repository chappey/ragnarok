#+vet !unused-procedures
package css

import "lib:math"
import "lib:web/html"

/*
What makes boxes shine: gradients, shadows, and pictures that fit.

https://www.w3.org/TR/css-images-4/ https://www.w3.org/TR/css-backgrounds-3/
*/

GROUNDS_MOST :: 8 // our choice

Ground :: struct {
	using pick: Pick,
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
	rare := rare_of(c, s)
	r := Reader{c, int(text.at), int(text.at + text.count)}
	from := r.at
	if !has_fold(text_of(c, text), "(") { // the address in an old attribute
		all[0] = {pick = {url = text, density = 1}, repeat = .Repeat}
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
		g := Ground{pick = layer.pick, size = layer.size, repeat = s.word[.Background_Repeat]}
		g.place = {s.length[.Background_X], s.length[.Background_Y]}
		if g.size.count == 0 {
			g.size = ground_list_at(c, rare.ground_size, count)
		}
		if count > 0 {
			if layer.at.count > 0 {
				g.place = place_of(c, s, layer.at)
			}
			if word := word_find(text_of(c, layer.repeat)); layer.repeat.count > 0 && word_fits(.Background_Repeat, word) {
				g.repeat = word
			}
			if rare.ground_places.count > 0 {
				g.place = place_of(c, s, ground_list_at(c, rare.ground_places, count))
			}
			if rare.ground_repeats.count > 0 {
				own := ground_list_at(c, rare.ground_repeats, count)
				inner := Reader{c, int(own.at), int(own.at + own.count)}
				g.repeat = word_find(text_of(c, next_solid(&inner).text))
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
		if both, fits := position_take(c, pieces[:count], &sizes, true); fits {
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

GRADIENT_STOPS :: 32 // our choice: that a page has, with the hints between them
@(private)
SPACE_STEPS :: 256 // our choice: of the way between two colors in another space, for all of them together
@(private)
SPACE_STOPS :: SPACE_STEPS + 2 * GRADIENT_STOPS

Stop :: struct {
	at:    f32, // 0 is the start of the gradient, and 1 its end
	color: u32,
}

// At p it is as far as `dot(p, way) + start`, or if it is radial, the length of `(p - center) * way`. A conic one goes
// around the center, from the top to the right, and `start` is the part of a turn at which it begins.
Gradient :: struct {
	radial, conic, repeats: bool,
	way, center: [2]f32,
	start: f32,
	stops: [SPACE_STOPS]Stop,
	count: int,
}

@(private)
gradient_is :: proc "contextless" (name: string) -> bool {
	kind := name[10:] if len(name) > 10 && html.same(name[:10], "repeating-") else name
	return html.same(kind, "linear-gradient") || html.same(kind, "radial-gradient") || html.same(kind, "conic-gradient")
}

@(private)
Extent :: enum u8 {
	Farthest_Corner,
	Closest_Side,
	Closest_Corner,
	Farthest_Side,
	Given,
}

// Whether a gradient has in it what it can have. Behind its (, up to and with its ), or the end of the sheet, which closes it
// too. gradient_read takes more than that. https://www.w3.org/TR/css-images-4/#gradients
@(private)
gradient_fits :: proc "contextless" (r: ^Reader, name: string) -> bool {
	c := r.c
	kind := name[10:] if len(name) > 10 && html.same(name[:10], "repeating-") else name
	is_radial, is_conic := html.same(kind, "radial-gradient"), html.same(kind, "conic-gradient")
	sizes := Sizes{font = 16, root = 16, line = 18}

	// What comes before the first color: the way it goes and the space that it is mixed in, in any order
	t := next_solid(r)
	has_way, has_space := false, false
	for {
		if !has_space && word_is(c, &t, "in") {
			blend_read(r) or_return
			has_space, t = true, next_solid(r)
			continue
		}
		if has_way {
			break
		}
		switch {
		case is_radial: has_way = radial_fits(r, &t, &sizes) or_return
		case is_conic:
			if word_is(c, &t, "from") {
				t = next_solid(r)
				angle_fits(r, &t, &sizes) or_return
				has_way, t = true, next_solid(r)
			}
		case word_is(c, &t, "to"):
			across, along := false, false
			for t = next_solid(r); t.kind == .Ident && !word_is(c, &t, "in"); t = next_solid(r) {
				switch {
				case !across && (word_is(c, &t, "left") || word_is(c, &t, "right")): across = true
				case !along && (word_is(c, &t, "top") || word_is(c, &t, "bottom")): along = true
				case: return false
				}
			}
			if !across && !along {
				return false
			}
			has_way = true
		case t.kind == .Number, t.kind == .Dimension, t.kind == .Function && math_is(text_of(c, t.text)):
			angle_fits(r, &t, &sizes) or_return
			has_way, t = true, next_solid(r)
		}
		if (is_radial || is_conic) && word_is(c, &t, "at") {
			place_fits(r, &t, &sizes) or_return
			has_way = true
		}
		if !has_way {
			break
		}
	}
	if has_way || has_space {
		if t.kind != .Comma {
			return false
		}
		t = next_solid(r)
	}

	// The colors, each with up to two places, and one place alone between two of them as a hint.
	// https://www.w3.org/TR/css-images-4/#color-stop-syntax
	sizes.turns = is_conic
	was_color := false
	for {
		has_color, is_closed := false, false // closed: a color stands behind the places
		places := 0
		for ; t.kind != .Comma && t.kind != .Close && t.kind != .End; t = next_solid(r) {
			if t.kind == .Number || t.kind == .Percent || t.kind == .Dimension || t.kind == .Function && math_is(text_of(c, t.text)) {
				stop_place(r, &t, &sizes, 1) or_return
				places += 1
				if places > 2 || is_closed {
					return false
				}
				continue
			}
			if has_color {
				return false
			}
			tint_read(r, &t, &sizes) or_return
			has_color, is_closed = true, places > 0
		}
		if !has_color && (!was_color || places != 1) {
			return false
		}
		if t.kind != .Comma {
			return has_color
		}
		was_color, t = has_color, next_solid(r)
	}
}

@(private = "file")
word_is :: proc "contextless" (c: ^Sheets, t: ^Token, word: string) -> bool {
	return t.kind == .Ident && html.same(text_of(c, t.text), word)
}

// An angle, for which there is nothing that a percentage could be of
@(private = "file")
angle_fits :: proc "contextless" (r: ^Reader, t: ^Token, sizes: ^Sizes) -> bool {
	#partial switch t.kind {
	case .Number:    return t.number == 0
	case .Dimension: return angle_unit(text_of(r.c, t.text)) != 0
	case .Function:
		name := text_of(r.c, t.text)
		if !math_is(name) {
			return false
		}
		sizes.bare = true
		sum := function_read(r, sizes, name, 0)
		sizes.bare = false
		return sum.ok && sum.type == .Angle
	}
	return false
}

// The shape and the size of a radial gradient, in any order, up to the token behind them. `has`: there is one of them.
// https://www.w3.org/TR/css-images-4/#radial-size
@(private = "file")
radial_fits :: proc "contextless" (r: ^Reader, t: ^Token, sizes: ^Sizes) -> (has, ok: bool) {
	c := r.c
	is_circle, is_ellipse, has_extent, has_percent := false, false, false, false
	radii := 0
	for ; ; t^ = next_solid(r) {
		is_shape := is_circle || is_ellipse
		if t.kind == .Number || t.kind == .Percent || t.kind == .Dimension || t.kind == .Function && math_is(text_of(c, t.text)) {
			if radii > 0 || has_extent {
				return
			}
			for ; t.kind == .Number || t.kind == .Percent || t.kind == .Dimension || t.kind == .Function && math_is(text_of(c, t.text)); t^ = next_solid(r) {
				if t.number < 0 || radii == 2 {
					return
				}
				if t.kind == .Function {
					sum := function_read(r, sizes, text_of(c, t.text), 0)
					if !sum.ok || sum.type != .Length {
						return
					}
					has_percent |= sum.percent != 0
				} else {
					stop_place(r, t, sizes, 1) or_return
					has_percent |= t.kind == .Percent
				}
				radii += 1
			}
		}
		switch {
		case !is_shape && word_is(c, t, "circle"):  is_circle = true
		case !is_shape && word_is(c, t, "ellipse"): is_ellipse = true
		case !has_extent && radii == 0 && (word_is(c, t, "closest-side") || word_is(c, t, "closest-corner") || word_is(c, t, "farthest-side") || word_is(c, t, "farthest-corner")):
			has_extent = true
		case:
			fits := radii == 0 || radii == 1 && !is_ellipse && !has_percent || radii == 2 && !is_circle
			return is_shape || has_extent || radii > 0, fits
		}
	}
}

// The position behind an `at`, up to the token behind it. https://www.w3.org/TR/css-values-4/#typedef-position
@(private = "file")
place_fits :: proc "contextless" (r: ^Reader, t: ^Token, sizes: ^Sizes) -> bool {
	from := r.at
	loop: for t^ = next_solid(r); ; t^ = next_solid(r) {
		#partial switch t.kind {
		case .Ident:
			if word_is(r.c, t, "in") {
				break loop
			}
		case .Function:
			if !math_is(text_of(r.c, t.text)) {
				return false
			}
			block_skip(r)
		case .Number, .Percent, .Dimension:
		case: break loop
		}
	}
	pieces: [PIECES_MOST]Piece
	count := pieces_read(r.c, from, int(t.at), sizes, &pieces) or_return
	_ = position_take(r.c, pieces[:count], sizes) or_return
	return true
}
// Reads one for a box of that size. A color, alone or in image(), is one that is the same everywhere.
// https://www.w3.org/TR/css-images-4/#gradients
gradient_read :: proc "contextless" (c: ^Sheets, s: ^Style, text: Span, size: [2]f32) -> (g: Gradient, ok: bool) {
	w, h := max(size.x, 1), max(size.y, 1)
	r := Reader{c, int(text.at), int(text.at + text.count)}
	head := next_solid(&r)
	name := text_of(c, head.text) if head.kind == .Function else ""
	sizes := sizes_of(c, s)
	if !gradient_is(name) {
		if html.same(name, "image") {
			if head = next_solid(&r); head.kind == .Url || head.kind == .String {
				next_solid(&r) // the comma
				head = next_solid(&r)
			}
		}
		g.stops[0].color, g.count = color_of(tint_read(&r, &head, &sizes) or_return), 1
		return g, true
	}
	g.repeats = len(name) > 10 && html.same(name[:10], "repeating-")
	kind := name[10:] if g.repeats else name
	g.radial, g.conic = html.same(kind, "radial-gradient"), html.same(kind, "conic-gradient")
	sizes.turns = g.conic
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
			if !g.radial && !g.conic && turn != 0 {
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
			if function := text_of(c, t.text); math_is(function) && !g.radial && !g.conic {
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
			if t.number != 0 || g.radial || g.conic {
				return
			}
			way = {0, -1}
		case .Ident:
			word := text_of(c, t.text)
			switch {
			case g.conic && html.same(word, "from"):
				t = next_solid(&ahead)
				g.start = stop_place(&ahead, &t, &sizes, 0) or_return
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
	if g.conic {
		g.center = center
	} else if g.radial {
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
	marks: [GRADIENT_STOPS]Mark
	count := 0
	tint: Tint
	has_color, is_placed := false, false
	r = {c, from, end}
	for {
		t := next_solid(&r)
		#partial switch t.kind {
		case .Comma, .End:
			if has_color && !is_placed && count < len(marks) {
				marks[count] = {UNSAID, tint, false}
				count += 1
			}
			has_color, is_placed = false, false
			if t.kind == .End {
				if count == 0 {
					return
				}
				marks_place(marks[:count])
				stops_make(&g, marks[:count], how)
				return g, g.count > 0
			}
			continue
		case .Number, .Percent, .Dimension:
		case:
			if t.kind == .Function && math_is(text_of(c, t.text)) {
				break
			}
			if has_color {
				return
			}
			tint, has_color = tint_read(&r, &t, &sizes) or_return, true
			if (tint.modern || tint.missing != {}) && !has_space {
				how, has_space = {space = .Oklab}, true
			}
			continue
		}
		at := stop_place(&r, &t, &sizes, radius.x) or_return
		if count < len(marks) {
			marks[count] = {at, tint, !has_color}
			count += 1
		}
		is_placed = true
	}
}

@(private = "file")
UNSAID :: f32(-1e30)

// A color of a gradient as the page has it, or a hint where the middle between two of them is
@(private = "file")
Mark :: struct {
	at:      f32, // as in a Stop, or UNSAID
	tint:    Tint,
	is_hint: bool,
}

// Where a color is, of a gradient that is so long, or of a conic one, for which sizes.turns is set
@(private = "file")
stop_place :: proc "contextless" (r: ^Reader, t: ^Token, sizes: ^Sizes, long: f32) -> (at: f32, ok: bool) {
	#partial switch t.kind {
	case .Number:  return 0, t.number == 0
	case .Percent: return t.number / 100, true
	case .Dimension:
		name := text_of(r.c, t.text)
		if sizes.turns {
			turn := angle_unit(name)
			return t.number * turn / math.TAU, turn != 0
		}
		unit := unit_find(name) or_return
		return in_pixels(r.c, t.number, unit, sizes) / long, true
	case .Function:
		name := text_of(r.c, t.text)
		if !math_is(name) {
			return
		}
		sum := function_read(r, sizes, name, 0)
		#partial switch sum.type {
		case .Angle: return sum.px / 360, sum.ok && sizes.turns // that of a function like atan()
		case .Length:
			if sizes.turns {
				return sum.percent / 100, sum.ok && sum.px == 0
			}
			return sum.px / long + sum.percent / 100, sum.ok
		}
	}
	return
}

// Gives a place to those that have none. https://www.w3.org/TR/css-images-4/#color-stop-fixup
@(private = "file")
marks_place :: proc "contextless" (marks: []Mark) {
	last := len(marks) - 1
	if marks[0].at == UNSAID {
		marks[0].at = 0
	}
	if marks[last].at == UNSAID {
		marks[last].at = 1
	}
	most := marks[0].at
	for &mark in marks {
		if mark.at != UNSAID {
			most = max(most, mark.at)
			mark.at = most
		}
	}
	for i in 1 ..< len(marks) {
		if marks[i].at != UNSAID {
			continue
		}
		next_at := i
		for marks[next_at].at == UNSAID {
			next_at += 1
		}
		step := (marks[next_at].at - marks[i - 1].at) / f32(next_at - i + 1)
		for k in i ..< next_at {
			marks[k].at = marks[k - 1].at + step
		}
	}
}

// Between two colors that are mixed in another space or have a hint, there are others near enough to each other to go
// straight from one to the next. https://www.w3.org/TR/css-images-4/#coloring-gradient-line
@(private = "file")
stops_make :: proc "contextless" (g: ^Gradient, marks: []Mark, how: Blend) {
	add :: proc "contextless" (g: ^Gradient, at: f32, tint: Tint) {
		one := Stop{at, color_of(tint)}
		if g.count < len(g.stops) && (g.count == 0 || g.stops[g.count - 1] != one) {
			g.stops[g.count] = one
			g.count += 1
		}
	}
	colors, ways := 0, 0
	from := marks[0].at
	for mark in marks {
		if !mark.is_hint {
			colors += 1
			ways += int(mark.at > from)
			from = mark.at
		}
	}
	if marks[0].is_hint || marks[len(marks) - 1].is_hint {
		return
	}
	if colors == 1 {
		add(g, marks[0].at, marks[0].tint)
		return
	}
	steps := SPACE_STEPS // halved, so that what is written with more colors has its steps at the same places
	for steps * ways > SPACE_STEPS {
		steps /= 2
	}
	for i := 0; i < len(marks) - 1; {
		a := &marks[i]
		hint := f32(0.5)
		i += 1
		if marks[i].is_hint {
			hint = clamp((marks[i].at - a.at) / max(marks[i + 1].at - a.at, 1e-9), 0, 1)
			i += 1
			if marks[i].is_hint {
				g.count = 0
				return
			}
		}
		b := &marks[i]
		add(g, a.at, tints_mix(a.tint, b.tint, 0, how)) // which can have parts from the other one
		if b.at > a.at {
			if hint == 0 || hint == 1 {
				add(g, a.at if hint == 0 else b.at, b.tint if hint == 0 else a.tint)
			} else if hint != 0.5 || how.space != .Srgb {
				power := math.log(f32(0.5)) / math.log(hint) // https://www.w3.org/TR/css-images-4/#color-stop-syntax
				for k in 1 ..< steps {
					part := f32(k) / f32(steps)
					add(g, math.lerp(a.at, b.at, part), tints_mix(a.tint, b.tint, part if hint == 0.5 else math.pow(part, power), how))
				}
			}
		}
		add(g, b.at, tints_mix(a.tint, b.tint, 1, how))
	}
}
// The color there, mixed as if it lay on what is behind it. https://www.w3.org/TR/css-images-3/#color-stop-syntax
gradient_color :: proc "contextless" (g: ^Gradient, at: f32) -> u32 {
	stops := g.stops[:g.count]
	last := g.count - 1
	at := at
	if g.repeats {
		first := stops[0].at
		long := stops[last].at - first
		if long < 1e-6 { // https://www.w3.org/TR/css-images-4/#repeating-gradients
			return stops[last].color
		}
		at = first + math.wrap(at - first, long)
	}
	if at <= stops[0].at {
		return stops[0].color
	}
	from, to := 0, g.count // the first one that is behind it
	for from < to {
		middle := (from + to) / 2
		if stops[middle].at <= at {
			from = middle + 1
		} else {
			to = middle
		}
	}
	if from > last {
		return stops[last].color
	}
	a, b := stops[from - 1], stops[from]
	return colors_mix(a.color, b.color, (at - a.at) / (b.at - a.at))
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

// Also those that nobody can see, as they count on the way to others.
@(private)
shadows_all :: proc "contextless" (c: ^Sheets, s: ^Style, text: Span, all: ^[SHADOWS_MOST]Shadow) -> (count: int) {
	return shadows_read(c, s, text, all, unseen = true) if text.count > 0 else 0
}

@(private = "file")
shadows_read :: proc "contextless" (c: ^Sheets, s: ^Style, text: Span, all: ^[SHADOWS_MOST]Shadow, unseen := false) -> (count: int) {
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
			if length_count >= 2 && (unseen || one.color >> 24 > 0) {
				one.x, one.y, one.blur, one.spread = lengths[0], lengths[1], clamp(lengths[2], 0, 200), lengths[3]
				if unseen || one.x != 0 || one.y != 0 || one.blur > 0 || one.spread != 0 {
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

// Where a picture lies in its box, which cuts it off. If it is loose, it has no size of its own, only a shape.
object_place :: proc "contextless" (c: ^Sheets, s: ^Style, box, own: [2]f32, loose: bool) -> (at, size: [2]f32) {
	size = box
	if s.rare == 0 || own.x <= 0 || own.y <= 0 {
		return
	}
	rare := rare_of(c, s)
	word := text_of(c, rare.fit)
	x, y := box.x / own.x, box.y / own.y
	switch {
	case html.same(word, "contain"), loose && (html.same(word, "none") || html.same(word, "scale-down")):
		size = own * min(x, y)
	case html.same(word, "cover"):      size = own * max(x, y)
	case html.same(word, "none"):       size = own
	case html.same(word, "scale-down"): size = own * min(x, y, 1)
	}
	size = {max(math.floor(size.x + 0.5), 1), max(math.floor(size.y + 0.5), 1)}
	at = (box - size) / 2
	if rare.fit_at.count > 0 {
		place := place_of(c, s, rare.fit_at)
		at = {of_side(place.x, box.x - size.x), of_side(place.y, box.y - size.y)}
	}
	return
}
