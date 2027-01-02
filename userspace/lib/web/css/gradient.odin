package css

import "lib:math"
import "lib:web/html"

/*
A gradient as a script reads it from an element: with what it begins with left out, and its lengths, angles and colors as
they are for that element. https://www.w3.org/TR/css-images-4/#serialization
*/

// A length, a percentage or both, or else an angle in degrees
@(private = "file")
Amount :: struct {
	px, percent: f32,
	type:        enum u8 {
		Length,
		Percent,
		Angle,
	},
}

// Of a gradient that fits, behind its (, up to and with its )
@(private)
gradient_write :: proc "contextless" (w: ^Writer, r: ^Reader, name: string, s: ^Sizes, zoom: f32) -> bool {
	c := r.c
	kind := name[10:] if len(name) > 10 && html.same(name[:10], "repeating-") else name
	is_radial, is_conic := html.same(kind, "radial-gradient"), html.same(kind, "conic-gradient")
	across, along, extent: string
	is_circle, has_angle, has_space, seen := false, false, false, false
	angle: Amount
	radii: [2]Amount
	count := 0
	place := [2]Amount{{percent = 50, type = .Percent}, {percent = 50, type = .Percent}}
	how: Blend

	t := next_solid(r)
	ahead: for ; ; t = next_solid(r) {
		#partial switch t.kind {
		case .Ident:
			word := text_of(c, t.text)
			switch {
			case html.same(word, "in"):
				how = blend_read(r) or_return
				has_space = true
			case is_conic && html.same(word, "from"):
				t = next_solid(r)
				angle = amount_read(r, &t, s, true) or_return
			case (is_radial || is_conic) && html.same(word, "at"):
				place = place_read(r, s) or_return
			case html.same(word, "to"), html.same(word, "ellipse"), html.same(word, "farthest-corner"):
			case html.same(word, "left"):           across = " left"
			case html.same(word, "right"):          across = " right"
			case html.same(word, "top"):            along = " top"
			case html.same(word, "bottom"):         along = " bottom"
			case html.same(word, "circle"):         is_circle = true
			case html.same(word, "closest-side"):   extent = "closest-side"
			case html.same(word, "closest-corner"): extent = "closest-corner"
			case html.same(word, "farthest-side"):  extent = "farthest-side"
			case: break ahead // a color
			}
		case .Number, .Percent, .Dimension, .Function:
			if is_conic || t.kind == .Function && !math_is(text_of(c, t.text)) {
				break ahead
			}
			one := amount_read(r, &t, s, !is_radial) or_return
			if !is_radial {
				angle, has_angle = one, true
			} else if count < len(radii) {
				if one.type == .Length {
					one.px = max(one.px, 0)
				}
				radii[count] = one
				count += 1
			}
		case: break ahead
		}
		seen = true
	}
	if seen {
		if t.kind != .Comma {
			return false
		}
		t = next_solid(r)
	}

	// Whether the space is the one that it has anyway depends on the colors
	before, first := r^, t
	nowhere: Writer
	is_modern := stops_write(&nowhere, &before, &first, s, is_conic, zoom) or_return
	usual := Blend{space = .Oklab} if is_modern else Blend{}

	for i in 0 ..< len(name) {
		letter := [1]u8{html.lower(name[i])}
		write(w, string(letter[:]))
	}
	write(w, "(")
	from := w.count
	part :: proc "contextless" (w: ^Writer, from: int, text: string) {
		write(w, " " if w.count > from else "")
		write(w, text)
	}
	switch {
	case is_radial:
		if is_circle && count == 0 {
			part(w, from, "circle")
		}
		if extent != "" {
			part(w, from, extent)
		}
		for radius in radii[:count] {
			part(w, from, "")
			amount_write(w, radius, zoom)
		}
	case is_conic:
		if angle.px != 0 {
			part(w, from, "from ")
			amount_write(w, angle, zoom)
		}
	case has_angle: amount_write(w, angle, zoom)
	case across != "" || along == " top": // it goes to the bottom anyway
		write(w, "to")
		write(w, across)
		write(w, along)
	}
	middle := Amount{percent = 50, type = .Percent}
	if place != {middle, middle} {
		part(w, from, "at ")
		amount_write(w, place.x, zoom)
		write(w, " ")
		amount_write(w, place.y, zoom)
	}
	if has_space && how != usual {
		part(w, from, "in ")
		write(w, space_names[how.space])
		switch how.hue {
		case .Shorter:
		case .Longer:     write(w, " longer hue")
		case .Increasing: write(w, " increasing hue")
		case .Decreasing: write(w, " decreasing hue")
		}
	}
	if w.count > from {
		write(w, ", ")
	}
	stops_write(w, r, &t, s, is_conic, zoom) or_return
	write(w, ")")
	return true
}

// The colors and hints from `t` on. `is_modern`: one of the colors is not in an old form, so they are mixed in Oklab.
@(private = "file")
stops_write :: proc "contextless" (w: ^Writer, r: ^Reader, t: ^Token, s: ^Sizes, is_conic: bool, zoom: f32) -> (is_modern, ok: bool) {
	for {
		places: [2]Amount
		count := 0
		has_color := false
		for ; t.kind != .Comma && t.kind != .Close && t.kind != .End; t^ = next_solid(r) {
			if t.kind == .Number || t.kind == .Percent || t.kind == .Dimension || t.kind == .Function && math_is(text_of(r.c, t.text)) {
				if count == len(places) {
					return
				}
				places[count] = amount_read(r, t, s, is_conic) or_return
				count += 1
				continue
			}
			tint := tint_read(r, t, s) or_return
			has_color = true
			is_modern |= tint.modern || tint.missing != {}
			if tint.modern {
				write_tint(w, tint)
			} else {
				write_color(w, color_of(tint))
			}
		}
		for place, i in places[:count] {
			write(w, " " if has_color || i > 0 else "")
			amount_write(w, place, zoom)
		}
		if t.kind != .Comma {
			return is_modern, true
		}
		write(w, ", ")
		t^ = next_solid(r)
	}
}

// Behind an `at`, up to what is not of it
@(private = "file")
place_read :: proc "contextless" (r: ^Reader, s: ^Sizes) -> (place: [2]Amount, ok: bool) {
	from, end := r.at, r.at
	for {
		before := r^
		t := next_solid(r)
		if t.kind == .Comma || t.kind == .Close || t.kind == .End || t.kind == .Ident && html.same(text_of(r.c, t.text), "in") {
			r^ = before
			break
		}
		if t.kind == .Function {
			block_skip(r)
		}
		end = r.at
	}
	pieces: [PIECES_MOST]Piece
	count := pieces_read(r.c, from, end, s, &pieces) or_return
	both := position_take(r.c, pieces[:count], s) or_return
	for &d, i in both {
		if d.kind == .Percent {
			place[i] = {px = transmute(f32)d.color, percent = d.number, type = .Percent} // see length_make
		} else {
			place[i].px = in_pixels(r.c, d.number, d.unit, s)
		}
	}
	return place, true
}

@(private = "file")
amount_read :: proc "contextless" (r: ^Reader, t: ^Token, s: ^Sizes, is_angle: bool) -> (one: Amount, ok: bool) {
	one.type = .Angle if is_angle else .Length
	#partial switch t.kind {
	case .Number:  return one, t.number == 0
	case .Percent: return {percent = t.number, type = .Percent}, true
	case .Dimension:
		name := text_of(r.c, t.text)
		if is_angle {
			turn := angle_unit(name)
			one.px = t.number * turn * 180 / math.PI
			return one, turn != 0
		}
		one.px = in_pixels(r.c, t.number, unit_find(name) or_return, s)
		return one, true
	case .Function:
		name := text_of(r.c, t.text)
		before := r^
		sum := function_read(r, s, name, 0)
		if is_angle && !sum.ok { // an angle and a percentage together are a part of a turn
			r^ = before
			s.turns = true
			sum = function_read(r, s, name, 0)
			s.turns = false
		}
		#partial switch sum.type {
		case .Angle:
			one.px = sum.px
			return one, sum.ok && is_angle
		case .Length:
			one = {sum.px, sum.percent, .Percent if is_angle || sum.percent != 0 else .Length}
			return one, sum.ok && (!is_angle || sum.px == 0)
		}
	}
	return
}

@(private = "file")
amount_write :: proc "contextless" (w: ^Writer, one: Amount, zoom: f32) {
	switch one.type {
	case .Length:
		write_number(w, f64(one.px / zoom))
		write(w, "px")
	case .Angle:
		write_number(w, f64(one.px))
		write(w, "deg")
	case .Percent:
		write(w, "calc(" if one.px != 0 else "")
		write_number(w, f64(one.percent))
		write(w, "%")
		if one.px != 0 {
			write(w, " - " if one.px < 0 else " + ")
			write_number(w, f64(abs(one.px) / zoom))
			write(w, "px)")
		}
	}
}
