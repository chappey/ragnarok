#+vet !unused-procedures
package css

import "lib:web/html"

/*
What a style can name as a picture: an address, a gradient, a color, one out of several, or several at once.

https://www.w3.org/TR/css-images-4/
Left out: filter() in another one, whose functions then do nothing, image() with a direction or a part of a picture,
element(), a cross-fade() in another, and the old form of -webkit-cross-fade().
*/

Pick :: struct {
	url:     Span, // of a file, or none
	paint:   Span, // a gradient or a color, for gradient_read. With a `url` it is there until that is
	fade:    Span, // a cross-fade(), for fades_read
	filter:  Span, // what is done to it then, for filters_of
	density: f32, // how many of the pixels of the file make one of the page. 0: nothing is to be seen
}

FADES_MOST :: 8 // our choice: pictures in one cross-fade()

@(private = "file")
PICKS_DEPTH :: 4 // our choice: pictures within each other

@(private)
is_set :: proc "contextless" (name: string) -> bool {
	return html.same(name, "image-set") || html.same(name, "-webkit-image-set")
}

// Whether a function can be nothing but a picture
@(private)
picture_is :: proc "contextless" (name: string) -> bool {
	return gradient_is(name) || is_set(name) || html.same(name, "image") || html.same(name, "cross-fade")
}

// Reads the picture that begins with `t`, up to its end. False if it is none, or not a good one.
@(private)
pick_read :: proc "contextless" (r: ^Reader, t: ^Token, depth := 0) -> (pick: Pick, ok: bool) {
	c := r.c
	if t.kind == .Url {
		return {url = t.text, density = 1}, true
	}
	if t.kind != .Function || depth == PICKS_DEPTH {
		return
	}
	name := text_of(c, t.text)
	switch {
	case gradient_is(name):
		gradient_fits(r, name) or_return
		return {paint = span(int(t.at), r.at), density = 1}, true
	case html.same(name, "image"): // https://www.w3.org/TR/css-images-4/#image-notation
		pick.density = 1
		one := next_solid(r)
		if one.kind == .Url || one.kind == .String {
			pick.url = one.text
			if one = next_solid(r); one.kind == .Close {
				return pick, true
			} else if one.kind != .Comma {
				return
			}
			one = next_solid(r)
		}
		sizes := Sizes{font = 16, root = 16, line = 18}
		tint_read(r, &one, &sizes) or_return
		pick.paint = span(int(t.at), r.at)
		return pick, next_solid(r).kind == .Close
	case is_set(name): return set_read(r, depth)
	case html.same(name, "cross-fade"): // https://www.w3.org/TR/css-images-4/#cross-fade-function
		for {
			_, _, end := fade_read(r, depth) or_return
			if end.kind == .Close {
				return {fade = span(int(t.at), r.at), density = 1}, true
			}
		}
	case html.same(name, "filter"): // https://www.w3.org/TR/filter-effects-1/#FilterCSSImageValue
		one := next_solid(r)
		pick = pick_read(r, &one, depth + 1) or_return
		if next_solid(r).kind != .Comma {
			return
		}
		from, end := r.at, 0
		for level := 1; level > 0; {
			t := next(r)
			#partial switch t.kind {
			case .Open, .Function: level += 1
			case .Close:           level -= 1
			case .End:             return
			}
			end = int(t.at)
		}
		pick.filter = span(from, end)
		return pick, filters_fit(c, from, end)
	case html.same(name, "light-dark"): // the first one, as for colors
		one := next_solid(r)
		pick = pick_read(r, &one, depth + 1) or_return
		if next_solid(r).kind != .Comma {
			return
		}
		one = next_solid(r)
		pick_read(r, &one, depth + 1) or_return
		return pick, next_solid(r).kind == .Close
	}
	return
}

// The one that is made for a screen like this. https://www.w3.org/TR/css-images-4/#image-set-notation
@(private = "file")
set_read :: proc "contextless" (r: ^Reader, depth: int) -> (best: Pick, ok: bool) {
	c := r.c
	has := false
	enough := c.zoom * 0.999
	for {
		t := next_solid(r)
		one: Pick
		if t.kind == .String {
			one = {url = t.text}
		} else {
			one = pick_read(r, &t, depth + 1) or_return
		}
		one.density = 1
		fits, has_density, has_type := true, false, false
		for {
			t = next_solid(r)
			if t.kind == .Comma || t.kind == .Close {
				break
			}
			if t.kind == .Function && html.same(text_of(c, t.text), "type") {
				type := next_solid(r)
				if has_type || type.kind != .String || next_solid(r).kind != .Close {
					return
				}
				fits, has_type = source_type_fits(text_of(c, type.text)), true
				continue
			}
			if has_density {
				return
			}
			has_density = true
			#partial switch t.kind {
			case .Dimension:
				dots := dots_unit(text_of(c, t.text))
				if dots == 0 || t.number < 0 {
					return
				}
				one.density = t.number * dots
			case .Function:
				name := text_of(c, t.text)
				if !math_is(name) {
					return
				}
				sizes := Sizes{font = 16, root = 16, line = 18}
				sum := function_read(r, &sizes, name, 0)
				if !sum.ok || sum.type != .Resolution {
					return
				}
				one.density = max(sum.px, 0)
			case: return
			}
		}
		if fits && (!has || (one.density >= enough && one.density < best.density if best.density >= enough else one.density > best.density)) {
			best, has = one, true
		}
		if t.kind == .Close {
			return best, true // which is nothing if none fits
		}
	}
}

// One picture or color of a cross-fade() and its part of 1, below 0 if that is not said, and the comma or ) behind it
@(private = "file")
fade_read :: proc "contextless" (r: ^Reader, depth: int) -> (pick: Pick, part: f32, end: Token, ok: bool) {
	part = -1
	has := false
	for {
		end = next_solid(r)
		#partial switch end.kind {
		case .Comma, .Close: return pick, part, end, has
		case .Percent:
			if part >= 0 || end.number < 0 || end.number > 100 {
				return
			}
			part = end.number / 100
			continue
		}
		if has {
			return
		}
		has = true
		inside := r.at
		is_picture: bool
		if pick, is_picture = pick_read(r, &end, depth + 1); !is_picture {
			r.at = inside
			sizes := Sizes{font = 16, root = 16, line = 18}
			tint_read(r, &end, &sizes) or_return
			pick = {paint = span(int(end.at), r.at), density = 1}
		}
	}
}

Fade :: struct {
	using pick: Pick,
	part:       f32, // of 1
}

// What is in a cross-fade(), each with its part. https://www.w3.org/TR/css-images-4/#cross-fade-function
fades_read :: proc "contextless" (c: ^Sheets, text: Span, all: ^[FADES_MOST]Fade) -> (count: int) {
	r := Reader{c, int(text.at), int(text.at + text.count)}
	next_solid(&r) // its name
	said, unsaid := f32(0), 0
	for count < len(all) {
		pick, part, end, ok := fade_read(&r, 0)
		if !ok {
			return 0
		}
		all[count] = {pick, part}
		count += 1
		said += max(part, 0)
		unsaid += int(part < 0)
		if end.kind == .Close {
			break
		}
	}
	for &one in all[:count] {
		if one.part < 0 { // those share what the others leave
			one.part = max(1 - said, 0) / f32(unsaid)
		}
		one.part /= max(said, 1)
	}
	return
}
