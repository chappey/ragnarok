#+vet !unused-procedures
package css

import "lib:math"
import "lib:web/html"

/*
The properties `filter` and `backdrop-filter`. What their functions do to pixels is in lib:draw/svg, and where that happens in
lib:web/page. https://www.w3.org/TR/filter-effects-1/ https://drafts.csswg.org/filter-effects-2/
*/

FILTERS_MOST :: 16 // our choice: functions in one value. One with more does nothing

// One function of a list. Lengths are in pixels of the page, with its zoom.
Filter :: struct {
	kind:   Filter_Kind,
	amount: f32, // of 1, or the angle of Hue_Rotate in degrees
	by:     [2]f32, // Drop_Shadow
	blur:   f32, // Blur and Drop_Shadow: the standard deviation
	color:  u32, // Drop_Shadow
	link:   Span, // Url: the address
	is_tainted: bool, // it has currentColor, which filters may not tell a page
}

// https://www.w3.org/TR/filter-effects-1/#supported-filter-functions
Filter_Kind :: enum u8 {
	Url,
	Blur,
	Brightness,
	Contrast,
	Drop_Shadow,
	Grayscale,
	Hue_Rotate,
	Invert,
	Opacity,
	Saturate,
	Sepia,
}

Effects :: bit_set[Effect; u8]

// What follows for an element from how it is drawn as a whole, or will be
Effect :: enum u8 {
	Context, // it is a stacking context
	Layer, // it is one if its z-index counts
	Root, // a backdrop root: no filter in it sees what is behind it. https://drafts.csswg.org/filter-effects-2/#BackdropRoot
	Holds, // what is fixed or positioned in it goes by it
	Moves, // both Context and Holds if it is a box that can be transformed, which an inline one is not
}

// By all but transforms and opacity. That of `mix-blend-mode` is not carried out beyond this.
effects_of :: proc "contextless" (c: ^Sheets, s: ^Style) -> (effects: Effects) {
	if s.masked || s.clips != .None { // https://www.w3.org/TR/css-masking-1/#the-clip-path
		effects = {.Context, .Root}
	}
	r := rare_of(c, s)
	if r.filter.count | r.backdrop_filter.count != 0 {
		return {.Context, .Root, .Holds}
	}
	if r.blend.count | r.view_name.count != 0 { // https://drafts.csswg.org/css-view-transitions-1/#named-and-transitioning
		effects += {.Context, .Root}
	}
	if keeps_of(c, s) & {.Layout, .Paint} != {} { // https://www.w3.org/TR/css-contain-2/#containment-layout
		effects += {.Moves}
	}
	if r.will_change.count > 0 {
		reader := Reader{c, int(r.will_change.at), int(r.will_change.at + r.will_change.count)}
		for t := next_solid(&reader); t.kind != .End; t = next_solid(&reader) {
			effects += will_of(text_of(c, t.text)) if t.kind == .Ident else {}
		}
	}
	return
}

// What a property does once it has another value than the first one. https://drafts.csswg.org/css-will-change-1/#will-change
@(private = "file")
will_of :: proc "contextless" (name: string) -> Effects {
	for one in ([?]string{"filter", "backdrop-filter"}) {
		if html.same(name, one) {
			return {.Context, .Root, .Holds}
		}
	}
	for one in ([?]string{"opacity", "mask", "mask-image", "mask-border", "clip-path", "mix-blend-mode", "view-transition-name"}) {
		if html.same(name, one) {
			return {.Context, .Root}
		}
	}
	for one in ([?]string{"transform", "translate", "rotate", "scale", "perspective", "transform-style", "contain", "offset-path"}) {
		if html.same(name, one) {
			return {.Moves}
		}
	}
	if html.same(name, "z-index") {
		return {.Layer}
	}
	return {.Context} if html.same(name, "position") || html.same(name, "isolation") else {}
}

// auto | <custom-ident>#, without the words that all properties have. Gives nothing for `auto`.
@(private)
will_read :: proc "contextless" (c: ^Sheets, from, to: int) -> (kept: Span, ok: bool) {
	r := Reader{c, from, to}
	for count := 0;; count += 1 {
		t := next_solid(&r)
		if t.kind != .Ident {
			return
		}
		name := text_of(c, t.text)
		end := next_solid(&r)
		if html.same(name, "auto") {
			return {}, count == 0 && end.kind == .End
		}
		for one in ([?]string{"none", "all", "will-change", "inherit", "initial", "unset", "revert", "revert-layer", "revert-rule", "default"}) {
			if html.same(name, one) {
				return
			}
		}
		if end.kind == .End {
			return span(from, to), true
		}
		if end.kind != .Comma {
			return
		}
	}
}

// https://www.w3.org/TR/compositing-1/#mix-blend-mode. Gives nothing for `normal`.
@(private)
blend_mode_read :: proc "contextless" (c: ^Sheets, from, to: int) -> (kept: Span, ok: bool) {
	r := Reader{c, from, to}
	t := next_solid(&r)
	if t.kind != .Ident || next_solid(&r).kind != .End {
		return
	}
	name := text_of(c, t.text)
	if html.same(name, "normal") {
		return {}, true
	}
	for one in ([?]string{
		"multiply", "screen", "overlay", "darken", "lighten", "color-dodge", "color-burn", "hard-light", "soft-light", "difference",
		"exclusion", "hue", "saturation", "color", "luminosity", "plus-lighter", "plus-darker",
	}) {
		if html.same(name, one) {
			return span(from, to), true
		}
	}
	return
}

// Reads the value of one of the two properties for an element with that style. 0 for `none`.
filters_of :: proc "contextless" (c: ^Sheets, s: ^Style, text: Span, all: ^[FILTERS_MOST]Filter) -> (count: int) {
	if text.count == 0 {
		return
	}
	sizes := sizes_of(c, s)
	found, ok := filters_take(c, int(text.at), int(text.at + text.count), &sizes, all[:])
	return found if ok && found <= len(all) else 0
}

// Keeps the value if it is valid. https://www.w3.org/TR/filter-effects-1/#FilterProperty
@(private)
filter_read :: proc "contextless" (c: ^Sheets, property: Property, from, to: int) -> bool {
	r := Reader{c, from, to}
	s := span(from, to)
	if t := next_solid(&r); t.kind == .Ident {
		if word_find(text_of(c, t.text)) != .None || next_solid(&r).kind != .End {
			return false
		}
		s = {}
	} else if !filters_fit(c, from, to) {
		return false
	}
	put(c, property, {kind = .Text, span = s})
	return true
}

// Whether this is a list of filter functions, with at least one
@(private)
filters_fit :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	sizes := Sizes{font = 16, root = 16, line = 18}
	count, ok := filters_take(c, from, to, &sizes, nil)
	return ok && count > 0
}

// Counts all functions, and stores as many as there is room for.
@(private = "file")
filters_take :: proc "contextless" (c: ^Sheets, from, to: int, sizes: ^Sizes, all: []Filter) -> (count: int, ok: bool) {
	r := Reader{c, from, to}
	for t := next_solid(&r); t.kind != .End; t = next_solid(&r) {
		one: Filter
		if t.kind == .Url {
			one.link = t.text
		} else {
			if t.kind != .Function {
				return
			}
			start, end := r.at, 0
			for depth := 1; depth > 0; {
				inner := next(&r)
				#partial switch inner.kind {
				case .Open, .Function: depth += 1
				case .Close:           depth -= 1
				case .End:             return
				}
				end = int(inner.at)
			}
			one = filter_take(c, text_of(c, t.text), start, end, sizes) or_return
		}
		if count < len(all) {
			all[count] = one
		}
		count += 1
	}
	return count, true
}

@(private = "file")
filter_take :: proc "contextless" (c: ^Sheets, name: string, from, to: int, sizes: ^Sizes) -> (f: Filter, ok: bool) {
	NAMES := [Filter_Kind]string {
		.Url = "url", .Blur = "blur", .Brightness = "brightness", .Contrast = "contrast", .Drop_Shadow = "drop-shadow",
		.Grayscale = "grayscale", .Hue_Rotate = "hue-rotate", .Invert = "invert", .Opacity = "opacity", .Saturate = "saturate", .Sepia = "sepia",
	}
	known := false
	for one, kind in NAMES {
		if html.same(name, one) {
			f.kind, known = kind, true
			break
		}
	}
	if !known {
		return
	}
	inside := Reader{c, from, to}
	first := next_solid(&inside)
	is_empty := first.kind == .End
	#partial switch f.kind {
	case .Url:
		f.link = first.text if first.kind == .String else span(from, to)
		return f, !is_empty
	case .Drop_Shadow: return shadow_take(c, from, to, sizes)
	case .Hue_Rotate:
		if is_empty {
			return f, true
		}
		a := argument_read(c, from, to, sizes) or_return
		f.amount = a.value * 180 / math.PI
		return f, a.is_angle
	}
	if is_empty {
		f.amount = 1
		return f, true
	}
	pieces: [PIECES_MOST]Piece
	count := pieces_read(c, from, to, sizes, &pieces) or_return
	d := &pieces[0].d
	if count != 1 || d.number < 0 && !d.computed {
		return
	}
	if f.kind == .Blur {
		f.blur = max(length_make(c, d, sizes).px, 0)
		return f, d.kind == .Length || d.kind == .Number && d.number == 0
	}
	f.amount = max(d.number / 100 if d.kind == .Percent else d.number, 0)
	#partial switch f.kind {
	case .Grayscale, .Invert, .Opacity, .Sepia: f.amount = min(f.amount, 1)
	}
	return f, d.kind == .Number || d.kind == .Percent
}

// Two or three lengths, and a color in front of them or behind.
// https://www.w3.org/TR/filter-effects-1/#funcdef-filter-drop-shadow
@(private = "file")
shadow_take :: proc "contextless" (c: ^Sheets, from, to: int, sizes: ^Sizes) -> (f: Filter, ok: bool) {
	f = {kind = .Drop_Shadow, color = sizes.color, is_tainted = true}
	pieces: [PIECES_MOST]Piece
	count := pieces_read(c, from, to, sizes, &pieces) or_return
	lengths: [3]f32
	length_count, colors := 0, 0
	for &piece, i in pieces[:count] {
		#partial switch piece.d.kind {
		case .Color, .Current:
			colors += 1
			if i != 0 && i != count - 1 {
				return
			}
			f.color = piece.d.color if piece.d.kind == .Color else sizes.color
			f.is_tainted = piece.d.kind == .Current
		case .Length, .Number:
			if piece.d.kind == .Number && piece.d.number != 0 || length_count == 3 || length_count == 2 && piece.d.number < 0 {
				return
			}
			lengths[length_count] = length_make(c, &piece.d, sizes).px
			length_count += 1
		case: return
		}
		if piece.comma || piece.slash {
			return
		}
	}
	f.by, f.blur = lengths.xy, lengths.z
	NAME :: "currentcolor"
	text := text_of(c, span(from, to))
	for i in 0 ..= len(text) - len(NAME) {
		f.is_tainted ||= html.same(text[i:][:len(NAME)], NAME)
	}
	return f, colors < 2 && length_count >= 2
}
