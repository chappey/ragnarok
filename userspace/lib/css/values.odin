#+vet !unused-procedures
package css

import "lib:html"

// Values of properties. https://www.w3.org/TR/css-values-4/

Unit :: enum u8 {
	Px, Em, Rem, Ex, Ch, Lh, Vw, Vh, Vmin, Vmax, Cqw, Cqh, Cqi, Cqb, Cqmin, Cqmax, Pt, Pc, In, Cm, Mm, Q,
}

@(private, rodata)
unit_names := [Unit]string {
	.Px = "px", .Em = "em", .Rem = "rem", .Ex = "ex", .Ch = "ch", .Lh = "lh", .Vw = "vw", .Vh = "vh", .Vmin = "vmin",
	.Vmax = "vmax", .Cqw = "cqw", .Cqh = "cqh", .Cqi = "cqi", .Cqb = "cqb", .Cqmin = "cqmin", .Cqmax = "cqmax", .Pt = "pt", .Pc = "pc", .In = "in", .Cm = "cm", .Mm = "mm", .Q = "q",
}

@(private)
unit_find :: proc "contextless" (name: string) -> (Unit, bool) {
	for known, unit in unit_names {
		if html.same(known, name) {
			return unit, true
		}
	}
	// https://www.w3.org/TR/css-values-4/#viewport-variants: here all of them are the same.
	if len(name) == 3 && (html.lower(name[0]) == 's' || html.lower(name[0]) == 'l' || html.lower(name[0]) == 'd') {
		return .Vw if html.same(name[1:], "vw") else .Vh, html.same(name[1:], "vw") || html.same(name[1:], "vh")
	}
	return html.same(name, "rlh") ? .Lh : .Px, html.same(name, "rlh")
}

// What relative lengths are relative to
@(private)
Sizes :: struct {
	font, root, line: f32,
	near: [2]u16, // Style.near
}

// https://www.w3.org/TR/css-values-4/#lengths
@(private)
in_pixels :: proc "contextless" (c: ^Sheets, number: f32, unit: Unit, s: ^Sizes) -> f32 {
	number := number
	if unit == .Px || unit >= .Pt {
		number *= c.zoom
	}
	switch unit {
	case .Px:  return number
	case .Em:  return number * s.font
	case .Rem: return number * s.root
	case .Ex, .Ch: return number * s.font / 2
	case .Lh:  return number * s.line
	case .Vw:  return number * c.width / 100
	case .Vh:  return number * c.height / 100
	case .Vmin: return number * min(c.width, c.height) / 100
	case .Vmax: return number * max(c.width, c.height) / 100
	case .Cqw, .Cqh, .Cqi, .Cqb, .Cqmin, .Cqmax:
		w, h := near_size(c, s.near)
		#partial switch unit {
		case .Cqw, .Cqi: return number * w / 100
		case .Cqh, .Cqb: return number * h / 100
		case .Cqmin: return number * min(w, h) / 100
		}
		return number * max(w, h) / 100
	case .Pt:  return number * 4 / 3
	case .Pc:  return number * 16
	case .In:  return number * 96
	case .Cm:  return number * 96 / 2.54
	case .Mm:  return number * 96 / 25.4
	case .Q:   return number * 96 / 101.6
	}
	return number
}

// -- Calculations: https://www.w3.org/TR/css-values-4/#math --

@(private)
math_is :: proc "contextless" (name: string) -> bool {
	return html.same(name, "calc") || html.same(name, "min") || html.same(name, "max") || html.same(name, "clamp")
}

// A sum of pixels and a part of something, or only a number
@(private)
Sum :: struct {
	px, percent: f32,
	is_number:   bool,
	ok:          bool,
}

@(private)
MATH_DEPTH :: 16 // our choice

// Behind the ( of one of them, up to and with its ). https://www.w3.org/TR/css-values-4/#calc-func
// https://www.w3.org/TR/css-values-4/#comp-func
@(private)
function_read :: proc "contextless" (r: ^Reader, s: ^Sizes, name: string, depth: int) -> (all: Sum) {
	if depth > MATH_DEPTH {
		return
	}
	is_min, is_max, is_clamp := html.same(name, "min"), html.same(name, "max"), html.same(name, "clamp")
	parts: [3]Sum
	count := 0
	for {
		one, end := sum_read(r, s, depth)
		if !one.ok {
			return
		}
		// Which one is less when parts of a width are in them is only known later. A width of the window stands in for it.
		value := one.px + one.percent * r.c.width / 100
		if count > 0 && one.is_number != all.is_number { // https://www.w3.org/TR/css-values-4/#calc-type-checking
			return {}
		}
		if count == 0 {
			all = one
		} else if have := all.px + all.percent * r.c.width / 100; (is_min && value < have) || (is_max && value > have) {
			all = one
		}
		if count < 3 {
			parts[count] = one
		}
		count += 1
		if end.kind != .Comma {
			all.ok &= end.kind == .Close || end.kind == .End
			break
		}
	}
	if is_clamp {
		if count != 3 {
			return {}
		}
		at := proc "contextless" (r: ^Reader, x: Sum) -> f32 {
			return x.px + x.percent * r.c.width / 100
		}
		all = parts[1]
		if at(r, all) > at(r, parts[2]) {
			all = parts[2]
		}
		if at(r, all) < at(r, parts[0]) {
			all = parts[0]
		}
	}
	return
}

@(private)
sum_read :: proc "contextless" (r: ^Reader, s: ^Sizes, depth: int) -> (sum: Sum, end: Token) {
	sum, end = product_read(r, s, depth)
	for sum.ok && end.kind == .Delim && (end.char == '+' || end.char == '-') {
		sign := f32(-1 if end.char == '-' else 1)
		more: Sum
		more, end = product_read(r, s, depth)
		sum = {sum.px + sign * more.px, sum.percent + sign * more.percent, sum.is_number, more.ok && sum.is_number == more.is_number}
	}
	return
}

@(private)
product_read :: proc "contextless" (r: ^Reader, s: ^Sizes, depth: int) -> (sum: Sum, end: Token) {
	sum = term_read(r, s, depth)
	end = next_solid(r)
	for sum.ok && end.kind == .Delim && (end.char == '*' || end.char == '/') {
		more := term_read(r, s, depth)
		if end.char == '/' {
			if !more.is_number || more.px == 0 {
				return {}, end
			}
			sum.px /= more.px
			sum.percent /= more.px
		} else {
			if !more.is_number {
				sum, more = more, sum
			}
			sum = {sum.px * more.px, sum.percent * more.px, sum.is_number, sum.ok && more.ok && more.is_number}
		}
		end = next_solid(r)
	}
	return
}

@(private)
term_read :: proc "contextless" (r: ^Reader, s: ^Sizes, depth: int) -> (sum: Sum) {
	t := next_solid(r)
	#partial switch t.kind {
	case .Number:  return {t.number, 0, true, true}
	case .Percent: return {0, t.number, false, true}
	case .Dimension:
		if unit, ok := unit_find(text_of(r.c, t.text)); ok {
			return {in_pixels(r.c, t.number, unit, s), 0, false, true}
		}
	case .Open: return function_read(r, s, "calc", depth + 1)
	case .Function:
		if name := text_of(r.c, t.text); math_is(name) {
			return function_read(r, s, name, depth + 1)
		}
	}
	return
}

// -- Colors: https://www.w3.org/TR/css-color-4/ --

COLOR_BYTES_MOST :: 128 // our choice: no color takes more to write

// A color that stands alone, as 0xAARRGGBB: #hex, a name, rgb() and hsl().
color_parse :: proc "contextless" (text: string) -> (color: u32, ok: bool) {
	if len(text) > COLOR_BYTES_MOST {
		return
	}
	is_word := true // most are one, or #hex, and need none of what is below
	for i in 0 ..< len(text) {
		is_word &&= html.is_letter(text[i])
	}
	if is_word {
		return color_named(text)
	}
	if text[0] == '#' {
		if color, ok = color_hex(text[1:]); ok {
			return
		}
	}
	return color_parse_any(text)
}

// Apart, as it takes much of the stack
@(private = "file")
color_parse_any :: #force_no_inline proc "contextless" (text: string) -> (color: u32, ok: bool) {
	c: Sheets
	c.bytes, c.used = transmute([]u8)text, len(text)
	r := Reader{&c, 0, len(text)}
	t := next_solid(&r)
	color = color_token(&r, &t) or_return
	return color, next_solid(&r).kind == .End
}

@(private)
color_named :: proc "contextless" (name: string) -> (u32, bool) {
	folded: [24]u8
	if len(name) > len(folded) {
		return 0, false
	}
	for i in 0 ..< len(name) {
		folded[i] = html.lower(name[i])
	}
	key := string(folded[:len(name)])
	from, to := 0, len(NAMED_COLORS)
	for from < to {
		middle := (from + to) / 2
		if NAMED_COLORS[middle].name < key {
			from = middle + 1
		} else {
			to = middle
		}
	}
	if from < len(NAMED_COLORS) && NAMED_COLORS[from].name == key {
		return NAMED_COLORS[from].color, true
	}
	if key == "transparent" {
		return 0, true
	}
	// https://www.w3.org/TR/css-color-4/#css-system-colors
	switch key {
	case "canvas", "field", "buttonface": return 0xFF_FFFFFF if key != "buttonface" else 0xFF_EFEFEF, true
	case "canvastext", "fieldtext", "buttontext", "windowtext", "text": return 0xFF_000000, true
	case "graytext": return 0xFF_808080, true
	case "linktext": return 0xFF_0000EE, true
	}
	return 0, false
}

// https://www.w3.org/TR/css-color-4/#hex-notation
@(private)
color_hex :: proc "contextless" (text: string) -> (color: u32, ok: bool) {
	digits: [8]u32
	n := len(text)
	if n != 3 && n != 4 && n != 6 && n != 8 {
		return
	}
	for i in 0 ..< n {
		digit := hex_digit(text[i])
		if digit < 0 {
			return
		}
		digits[i] = u32(digit)
	}
	part: [4]u32
	part[3] = 255
	for i in 0 ..< (n if n < 5 else n / 2) {
		part[i] = digits[i] * 17 if n < 5 else digits[2 * i] << 4 | digits[2 * i + 1]
	}
	return part[3] << 24 | part[0] << 16 | part[1] << 8 | part[2], true
}

// A color from an old attribute. https://html.spec.whatwg.org/multipage/common-microsyntaxes.html#rules-for-parsing-a-legacy-colour-value
color_legacy :: proc "contextless" (text: string) -> (color: u32, ok: bool) {
	name := text
	for name != "" && html.is_space(name[0]) {
		name = name[1:]
	}
	for name != "" && html.is_space(name[len(name) - 1]) {
		name = name[:len(name) - 1]
	}
	if name == "" || html.same(name, "transparent") {
		return
	}
	if color, ok = color_named(name); ok {
		return
	}
	if len(name) == 4 && name[0] == '#' {
		if color, ok = color_hex(name[1:]); ok {
			return
		}
	}
	name = name[1:] if name[0] == '#' else name
	digits: [128]u32
	n := min(len(name), len(digits))
	for i in 0 ..< n {
		digits[i] = u32(max(hex_digit(name[i]), 0))
	}
	size := max((n + 2) / 3, 1)
	skip := max(size - 8, 0)
	keep_ := size - skip
	for keep_ > 2 && digits[skip] == 0 && digits[size + skip] == 0 && digits[(2 * size + skip) % 128] == 0 {
		skip += 1
		keep_ -= 1
	}
	color = 0xFF
	for i in 0 ..< 3 {
		at := i * size + skip
		value := digits[at] if at < 128 else 0
		if keep_ > 1 {
			value = value << 4 | (digits[at + 1] if at + 1 < 128 else 0)
		}
		color = color << 8 | value
	}
	return color, true
}

@(private)
COLOR_DEPTH :: 8 // our choice: colors within each other

// Behind the ( of rgb(), hsl() and their like, with commas or without
@(private)
color_function :: proc "contextless" (r: ^Reader, name: string, depth := 0) -> (color: u32, ok: bool) {
	if depth > COLOR_DEPTH {
		return
	}
	is_rgb := html.same(name, "rgb") || html.same(name, "rgba")
	is_hsl := html.same(name, "hsl") || html.same(name, "hsla")
	is_oklab, is_oklch := html.same(name, "oklab"), html.same(name, "oklch")
	is_lab, is_lch := html.same(name, "lab"), html.same(name, "lch")
	wide := is_oklab || is_oklch || is_lab || is_lch || html.same(name, "color")
	if html.same(name, "color-mix") {
		return color_mix(r, depth)
	}
	if !is_rgb && !is_hsl && !wide {
		if html.same(name, "light-dark") { // the first one
			t := next_solid(r)
			color, ok = color_token(r, &t, depth + 1)
			block_skip(r)
		}
		return
	}
	parts: [4]f32
	parts[3] = 1
	count := 0
	sizes := Sizes{16, 16, 16, {}}
	for {
		t := next_solid(r)
		value := t.number
		is_percent := t.kind == .Percent
		#partial switch t.kind {
		case .Close, .End:
			if count < 3 || count > 4 {
				return
			}
			if is_hsl {
				parts = hsl_mix(parts[0], parts[1], parts[2], parts[3])
			} else if is_oklab || is_oklch {
				parts = oklab_mix(polar(parts) if is_oklch else parts)
			} else if is_lab || is_lch {
				parts = lab_mix(polar(parts) if is_lch else parts)
			}
			color = u32(clamp(parts[3], 0, 1) * 255 + 0.5)
			for p in parts[:3] {
				color = color << 8 | u32(clamp(p, 0, 255) + 0.5)
			}
			return color, true
		case .Comma: continue
		case .Delim:
			if t.char == '/' {
				continue
			}
			return
		case .Number, .Percent, .Dimension:
		case .Ident:
			word := text_of(r.c, t.text)
			if wide && count == 0 && (html.same(word, "srgb") || html.same(word, "display-p3")) {
				continue // the two are close enough for a page
			}
			if !html.same(word, "none") {
				return
			}
			value = 0
		case .Function:
			fn := text_of(r.c, t.text)
			if !math_is(fn) {
				return
			}
			sum := function_read(r, &sizes, fn, 0)
			if !sum.ok {
				return
			}
			is_percent = sum.percent != 0
			value = sum.percent if is_percent else sum.px
		case: return
		}
		if count == 4 {
			return
		}
		if count == 3 {
			value = value / 100 if is_percent else value
		} else if wide { // https://www.w3.org/TR/css-color-4/#ok-lab
			full := f32(255)
			if is_oklab || is_oklch {
				full = 1 if count == 0 else 0.4
			} else if is_lab || is_lch {
				full = 100 if count == 0 else 150 if is_lch else 125
			}
			value = value / 100 * full if is_percent else value * (255 if full == 255 else 1)
		} else if is_rgb && is_percent {
			value *= 2.55
		}
		parts[count] = value
		count += 1
	}
}

// https://www.w3.org/TR/css-color-4/#hsl-to-rgb
@(private)
hsl_mix :: proc "contextless" (hue, saturation, lightness, alpha: f32) -> (mixed: [4]f32) {
	h := hue
	for _ in 0 ..< 8 {
		h += 360 if h < 0 else -360 if h >= 360 else 0
	}
	h = clamp(h, 0, 360)
	s, l := clamp(saturation, 0, 100) / 100, clamp(lightness, 0, 100) / 100
	for i in 0 ..< 3 {
		k := (0 if i == 0 else 8 if i == 1 else 4) + h / 30
		k -= 12 if k >= 12 else 0
		mixed[i] = 255 * (l - s * min(l, 1 - l) * max(-1, min(k - 3, 9 - k, 1)))
	}
	mixed[3] = alpha
	return
}

@(private)
color_token :: proc "contextless" (r: ^Reader, t: ^Token, depth := 0) -> (color: u32, ok: bool) {
	#partial switch t.kind {
	case .Hash:     return color_hex(text_of(r.c, t.text))
	case .Ident:    return color_named(text_of(r.c, t.text))
	case .Function: return color_function(r, text_of(r.c, t.text), depth)
	}
	return
}

// -- Properties --

// One part of a value, with whatever functions it had read already
@(private)
Piece :: struct {
	d:     Decl, // only its value
	comma: bool, // one was in front of it
	slash: bool,
	name:  Span, // of a word, or of a function that is not known here
}

@(private)
PIECES_MOST :: 48

@(private)
pieces_read :: proc "contextless" (c: ^Sheets, from, to: int, s: ^Sizes, pieces: ^[PIECES_MOST]Piece) -> (count: int, ok: bool) {
	r := Reader{c, from, to}
	comma, slash := false, false
	for {
		t := next_solid(&r)
		p := Piece{comma = comma, slash = slash, name = t.text}
		#partial switch t.kind {
		case .End: return count, count > 0
		case .Comma:
			comma = true
			continue
		case .Delim:
			if t.char != '/' {
				return
			}
			slash = true
			continue
		case .Ident:
			name := text_of(c, t.text)
			p.d.kind = .Word
			p.d.word = word_find(name)
			if html.same(name, "currentcolor") {
				p.d.kind = .Current
			} else if color, is_color := color_named(name); is_color {
				p.d.kind, p.d.color = .Color, color
			}
		case .Hash:
			p.d.kind = .Color
			p.d.color = color_hex(text_of(c, t.text)) or_return
		case .String, .Url: p.d.kind, p.d.span = .Text, t.text
			if t.kind == .String {
				p.d.unit = .Q // says that it was one
			}
		case .Number:  p.d.kind, p.d.number = .Number, t.number
		case .Percent: p.d.kind, p.d.number = .Percent, t.number
		case .Dimension:
			unit, known := unit_find(text_of(c, t.text))
			p.d.kind, p.d.number, p.d.unit = .Length if known else .Nothing, t.number, unit
			c.passed_over |= !known
		case .Function:
			name := text_of(c, t.text)
			if math_is(name) && s != nil {
				sum := function_read(&r, s, name, 0)
				if !sum.ok {
					return
				}
				p.d.kind, p.d.number, p.d.unit, p.d.computed = .Number if sum.is_number else .Length, sum.px, .Px, true
				if sum.percent != 0 {
					p.d.kind, p.d.number = .Percent, sum.percent
					p.d.color = transmute(u32)sum.px // both of them: see length_make
				}
			} else if color, is_color := color_function(&r, name); is_color {
				p.d.kind, p.d.color = .Color, color
			} else {
				p.d.kind = .Nothing // a gradient, a counter, or passed over: attr()
				p.d.span = t.text if gradient_is(name) else {}
				c.passed_over |= p.d.span.count == 0 && !counter_function_is(name)
				r.at = int(t.text.at + t.text.count) + 1
				block_skip(&r)
			}
		case: return
		}
		if count == PIECES_MOST {
			return
		}
		pieces[count] = p
		count += 1
		comma, slash = false, false
	}
}

@(private)
put :: proc "contextless" (c: ^Sheets, p: Property, d: Decl) {
	d := d
	d.property = p
	decl_add(c, d)
}

// Reads the value of a property and adds what it sets. `s` is there once the element is known.
@(private)
value_read :: proc "contextless" (c: ^Sheets, property: Property, short: Short, from, to: int, s: ^Sizes) -> bool {
	// https://www.w3.org/TR/css-values-4/#common-keywords
	word := word_find(string(c.bytes[from:to]))
	#partial switch word {
	case .Inherit, .Initial, .Unset, .Revert, .Revert_Layer:
		kind := Value_Kind.Inherit if word == .Inherit else .Initial if word == .Initial else .Unset
		if short == .None {
			put(c, property, {kind = kind})
			return true
		}
		for p in 0 ..< Property(PROPERTIES) {
			if covers(short, p) {
				put(c, p, {kind = kind})
			}
		}
		return true
	}
	if grid_is(property, short) {
		return grid_read(c, property, short, from, to, s)
	}
	if short == .None && property >= of_other(.Transform) && property <= of_other(.Transform_Origin) {
		return move_read(c, property, from, to)
	}
	if ground_is(property, short) {
		return ground_read(c, property, short, from, to)
	}
	if short == .None && (property == of_word(.Clip) || property == of_word(.Clip_Path)) {
		return clip_read(c, property, string(c.bytes[from:to]))
	}
	if short == .Container {
		return container_read(c, from, to)
	}
	if short == .None && property == of_other(.Container_Type) {
		type := contain_read(c, from, to) or_return
		put(c, property, {kind = .Number, number = f32(type)})
		return true
	}
	if short == .None && property == of_other(.Container_Name) {
		names := names_check(c, from, to, false) or_return
		put(c, property, {kind = .Text, span = names})
		return true
	}
	if short == .None && property >= of_other(.Counter_Reset) && property <= of_other(.Counter_Set) {
		names := names_check(c, from, to, true) or_return
		put(c, property, {kind = .Text, span = names})
		return true
	}
	pieces: [PIECES_MOST]Piece
	count, ok := pieces_read(c, from, to, s, &pieces)
	if !ok && !(property == of_other(.Font_Family) && short == .None) {
		return false
	}
	if short == .None {
		if property == of_other(.Background_Image) && has_picture(pieces[:count]) {
			put(c, property, {kind = .Text, span = span(from, to)})
			return true
		}
		if property == of_other(.Content) {
			for at := from; at + len(LIST_ITEM) <= to && c.item_name.count == 0; at += 1 {
				if string(c.bytes[at:][:len(LIST_ITEM)]) == LIST_ITEM {
					c.item_name = span(at, at + len(LIST_ITEM))
				}
			}
			if !content_fits(c, from, to) {
				return false
			}
			put(c, property, {kind = .Text, span = span(from, to)})
			return true
		}
		if property == of_other(.Quotes) {
			marks := 0
			for piece in pieces[:count] {
				marks += int(piece.d.kind == .Text && piece.d.unit == .Q)
			}
			is_word := count == 1 && pieces[0].d.kind == .Word && (pieces[0].d.word == .None || pieces[0].d.word == .Auto)
			if !is_word && (count == 0 || count % 2 == 1 || marks != count) {
				return false
			}
			put(c, property, {kind = .Text, span = span(from, to)})
			return true
		}
		return longhand_read(c, property, pieces[:count])
	}
	if short == .Background { // the part that needs its text
		layer := ground_layer(c, from, to)
		put(c, of_other(.Background_Size), {kind = .Text, span = layer.size})
		put(c, of_other(.Background_Origin), {kind = .Text, span = layer.origin})
		put(c, of_other(.Background_Clip), {kind = .Text, span = layer.clip})
		return background_read(c, pieces[:count], span(from, to))
	}
	return shorthand_read(c, short, pieces[:count])
}

// Whether counter() and counters() have in them what they can have. https://www.w3.org/TR/css-lists-3/#counter-functions
@(private)
content_fits :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	r := Reader{c, from, to}
	for {
		t := next_solid(&r)
		if t.kind == .End {
			return true
		}
		if t.kind != .Function || !counter_function_is(text_of(c, t.text)) {
			continue
		}
		begins := r.at
		block_skip(&r)
		inner := Reader{c, begins, max(r.at - 1, begins)}
		if next_solid(&inner).kind != .Ident {
			return false
		}
		after := next_solid(&inner)
		if t.text.count == len("counters") {
			if after.kind != .Comma || next_solid(&inner).kind != .String {
				return false
			}
			after = next_solid(&inner)
		}
		if after.kind == .Comma {
			if style := next_solid(&inner); style.kind != .Ident && style.kind != .String && style.kind != .Function {
				return false
			}
			after = next_solid(&inner)
		}
		if after.kind != .End {
			return false
		}
	}
}

/*
How pages keep a text only for those who hear it, until it has the keyboard. Shapes that leave something are not known.
https://www.w3.org/TR/css-masking-1/#funcdef-clip-rect and https://www.w3.org/TR/css-shapes-1/#funcdef-basic-shape-inset
*/
@(private)
clip_read :: proc "contextless" (c: ^Sheets, property: Property, whole: string) -> bool {
	at, to := 0, len(whole)
	for at < to && html.is_space(whole[at]) {
		at += 1
	}
	for to > at && html.is_space(whole[to - 1]) {
		to -= 1
	}
	text := whole[at:to]
	is_path := property == of_word(.Clip_Path)
	if html.same(text, "none" if is_path else "auto") {
		put(c, property, {kind = .Word, word = .Visible})
		return true
	}
	name := "inset(" if is_path else "rect("
	if len(text) < len(name) || !html.same(text[:len(name)], name) {
		return false
	}
	sides: [4]int // whole numbers are enough
	count := 0
	percent := true
	for i := len(name); i < len(text) && text[i] != ')' && count < 4; {
		if text[i] < '0' || text[i] > '9' {
			if text[i] == '-' || text[i] == '.' || html.lower(text[i]) == 'a' {
				return false
			}
			i += 1
			continue
		}
		for ; i < len(text) && text[i] >= '0' && text[i] <= '9'; i += 1 {
			sides[count] = min(sides[count] * 10 + int(text[i] - '0'), 1000)
		}
		percent &&= i < len(text) && text[i] == '%'
		count += 1
	}
	if is_path {
		if count == 0 || !percent || sides[0] < 50 {
			return false
		}
	} else if count < 4 || sides[1] - sides[3] > 1 || sides[2] - sides[0] > 1 {
		return false
	}
	put(c, property, {kind = .Word, word = .Hidden})
	return true
}

@(private)
longhand_read :: proc "contextless" (c: ^Sheets, property: Property, pieces: []Piece) -> bool {
	if len(pieces) == 0 {
		return false
	}
	pieces := pieces
	at := int(property)
	if len(pieces) == 2 && at >= P_WORDS && at < P_COLORS { // https://www.w3.org/TR/css-align-3/#overflow-values
		#partial switch Words(at - P_WORDS) {
		case .Justify_Content, .Align_Items, .Align_Self, .Align_Content, .Justify_Items, .Justify_Self:
			switch text_of(c, pieces[0].name) {
			case "safe":
				pieces = pieces[1:]
				#partial switch pieces[0].d.word {
				case .Center: pieces[0].d.word = .Safe_Center
				case .End, .Flex_End, .Self_End, .Right: pieces[0].d.word = .Safe_End
				case .Flex_Start: pieces[0].d.word = .Safe_Flex_Start
				}
			case "unsafe", "first": pieces = pieces[1:]
			case "last": // as we do for one that stands alone: https://www.w3.org/TR/css-align-3/#baseline-values
				if pieces[1].d.word == .Baseline {
					pieces = pieces[1:]
					pieces[0].d.word = .Self_End
				}
			}
		}
	}
	if at >= P_WORDS && at < P_OTHERS && len(pieces) != 1 {
		return false
	}
	d := pieces[0].d
	switch {
	case at < P_WORDS:
		if len(pieces) != 1 {
			return false
		}
		length_fits(Lengths(at), &d) or_return
	case at < P_COLORS:
		if d.kind == .Word && d.word == .Break_Word && property == of_word(.Word_Break) {
			property_ := of_word(.Overflow_Wrap) // https://www.w3.org/TR/css-text-3/#word-break-property
			put(c, property_, {kind = .Word, word = .Anywhere})
			return true
		}
		if d.kind != .Word || !word_fits(Words(at - P_WORDS), d.word) {
			return false
		}
	case at < P_OTHERS:
		if d.kind != .Color && d.kind != .Current {
			return false
		}
	case:
		return other_read(c, Others(at - P_OTHERS), pieces)
	}
	put(c, property, d)
	return true
}

// Whether a property can have this length, or number, or word
@(private)
length_fits :: proc "contextless" (p: Lengths, d: ^Decl) -> bool {
	#partial switch d.kind {
	case .Length, .Percent:
		if d.computed && d.kind == .Length && d.number < 0 { // https://www.w3.org/TR/css-values-4/#calc-range
			#partial switch p {
			case .Top, .Right, .Bottom, .Left, .Margin_Top, .Margin_Right, .Margin_Bottom, .Margin_Left, .Background_X, .Background_Y,
			     .Vertical_Shift, .Text_Indent, .Letter_Spacing, .Word_Spacing:
			case: d.number = 0
			}
		}
		#partial switch p {
		case .Border_Top_Width, .Border_Right_Width, .Border_Bottom_Width, .Border_Left_Width: return d.kind == .Length && d.number >= 0
		case .Width, .Height, .Min_Width, .Min_Height, .Max_Width, .Max_Height, .Padding_Top, .Padding_Right, .Padding_Bottom,
		     .Padding_Left, .Flex_Basis, .Row_Gap, .Column_Gap: return d.number >= 0 || d.kind == .Percent && d.color != 0
		}
		return true
	case .Number:
		d.kind, d.unit = .Length, .Px
		if d.number == 0 {
			return true
		}
		// https://quirks.spec.whatwg.org/#the-unitless-length-quirk
		#partial switch p {
		case .Flex_Basis, .Row_Gap, .Column_Gap: return false
		}
		return false
	case .Word:
		#partial switch p {
		case .Width, .Height, .Min_Width, .Min_Height, .Flex_Basis:
			return d.word == .Auto || d.word == .Min_Content || d.word == .Max_Content || d.word == .Fit_Content || (d.word == .Content && p == .Flex_Basis)
		case .Max_Width, .Max_Height: return d.word == .None || d.word == .Min_Content || d.word == .Max_Content || d.word == .Fit_Content
		case .Top, .Right, .Bottom, .Left, .Margin_Top, .Margin_Right, .Margin_Bottom, .Margin_Left: return d.word == .Auto
		case .Letter_Spacing, .Word_Spacing, .Row_Gap, .Column_Gap:
			ok := d.word == .Normal
			d.kind, d.number, d.unit = .Length, 0, .Px
			return ok
		case .Border_Top_Width, .Border_Right_Width, .Border_Bottom_Width, .Border_Left_Width:
			// https://www.w3.org/TR/css-backgrounds-3/#border-width
			ok := d.word == .Thin || d.word == .Medium || d.word == .Thick
			d.kind, d.unit = .Length, .Px
			d.number = 1 if d.word == .Thin else 3 if d.word == .Medium else 5
			return ok
		}
	}
	return false
}

@(private)
other_read :: proc "contextless" (c: ^Sheets, p: Others, pieces: []Piece) -> bool {
	d := pieces[0].d if len(pieces) > 0 else Decl{}
	switch p {
	case .Font_Size:
		#partial switch d.kind {
		case .Length, .Percent: if d.number < 0 {
				return false
			}
		case .Number:
			if d.number != 0 {
				return false
			}
			d.kind = .Length
		case .Word:
			#partial switch d.word {
			case .Xx_Small, .X_Small, .Small, .Medium, .Large, .X_Large, .Xx_Large, .Xxx_Large, .Smaller, .Larger:
			case: return false
			}
		case: return false
		}
	case .Font_Weight: // https://www.w3.org/TR/css-fonts-4/#font-weight-prop
		if d.kind == .Word {
			#partial switch d.word {
			case .Normal: d.kind, d.number = .Number, 400
			case .Bold:   d.kind, d.number = .Number, 700
			case .Bolder, .Lighter:
			case: return false
			}
		} else if d.kind != .Number || d.number < 1 || d.number > 1000 {
			return false
		}
	case .Font_Family:
		family, ok := family_find(c, pieces)
		if !ok {
			return len(pieces) > 0 && false
		}
		d = {kind = .Number, number = f32(family)}
	case .Line_Height:
		if d.kind == .Word && d.word == .Normal {
			d.kind, d.number = .Number, LINE_NORMAL
		} else if (d.kind != .Length && d.kind != .Percent && d.kind != .Number) || d.number < 0 {
			return false
		}
	case .Flex_Grow, .Flex_Shrink, .Opacity:
		if p == .Opacity && d.kind == .Percent {
			d.kind, d.number = .Number, d.number / 100
		}
		if d.kind != .Number || (d.number < 0 && p != .Opacity) {
			return false
		}
	case .Order, .Z_Index:
		if d.kind == .Word && d.word == .Auto && p == .Z_Index {
			d.kind = .Word
		} else if d.kind != .Number {
			return false
		}
	case .Decoration: // https://www.w3.org/TR/css-text-decor-3/#text-decoration-line-property
		bits: bit_set[Decoration; u8]
		known := false
		for piece in pieces {
			#partial switch piece.d.word {
			case .None:         known = true
			case .Underline:    known = true; bits += {.Underline}
			case .Overline:     known = true; bits += {.Overline}
			case .Line_Through: known = true; bits += {.Through}
			}
		}
		if !known {
			return false
		}
		d = {kind = .Number, number = f32(transmute(u8)bits)}
	case .Background_Image:
		if d.kind == .Word && d.word == .None || d.kind == .Nothing {
			d = {kind = .Text}
		} else if d.kind != .Text {
			return false
		}
	case .Outline_Style, .Outline_Width, .Outline_Offset, .Outline_Color:
		if len(pieces) != 1 {
			return false
		}
		outline_fits(c, p, &pieces[0], &d) or_return
	case .Aspect_Ratio: return ratio_read(c, pieces)
	case .Content, .Grid_Columns, .Grid_Rows, .Grid_Auto_Columns, .Grid_Auto_Rows, .Grid_Areas, .Column_Start, .Column_End,
	     .Row_Start, .Row_End, .Background_Size, .Mask, .Mask_Size, .Mask_Position, .Mask_Repeat, .Fill, .Stroke, .Stroke_Width,
	     .Transform, .Translate, .Rotate, .Scale, .Transform_Origin, .Box_Shadow, .Object_Fit, .Object_Position, .Background_Origin, .Background_Clip,
	     .Counter_Reset, .Counter_Increment, .Counter_Set, .Container_Type, .Container_Name, .Quotes:
		return false // see value_read
	}
	put(c, of_other(p), d)
	return true
}

// https://www.w3.org/TR/css-ui-4/#outline-props
@(private)
outline_fits :: proc "contextless" (c: ^Sheets, p: Others, piece: ^Piece, d: ^Decl) -> bool {
	#partial switch p {
	case .Outline_Style: return d.kind == .Word && (d.word == .Auto || d.word != .Hidden && word_fits(.Border_Top_Style, d.word))
	case .Outline_Width: return length_fits(.Border_Top_Width, d)
	case .Outline_Offset: return d.kind != .Percent && d.kind != .Word && length_fits(.Text_Indent, d)
	}
	if name := text_of(c, piece.name); html.same(name, "auto") || html.same(name, "invert") {
		d^ = {kind = .Current}
	}
	return d.kind == .Color || d.kind == .Current
}

RATIO_MOST :: 1e5 // our choice

// auto || <ratio>, in which auto is a word beside the number. https://www.w3.org/TR/css-sizing-4/#aspect-ratio
@(private)
ratio_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> bool {
	d := Decl{kind = .Number}
	numbers := 0
	for piece, i in pieces {
		#partial switch piece.d.kind {
		case .Word:
			if piece.d.word != .Auto || d.word == .Auto || numbers > 0 && i != len(pieces) - 1 {
				return false
			}
			d.word = .Auto
		case .Number:
			n := piece.d.number
			if n < 0 || piece.slash != (numbers == 1) || numbers == 2 || numbers == 1 && pieces[i - 1].d.kind != .Number {
				return false
			}
			// One with a 0 is as auto. https://www.w3.org/TR/css-values-4/#ratios
			d.number = n if numbers == 0 else d.number / n if n > 0 else 0
			numbers += 1
		case: return false
		}
	}
	d.number = 0 if d.number == 0 else clamp(d.number, 1 / f32(RATIO_MOST), RATIO_MOST)
	put(c, of_other(.Aspect_Ratio), d)
	return numbers > 0 || d.word == .Auto
}

// The first of the names that says which of the three fonts comes near. https://www.w3.org/TR/css-fonts-4/#font-family-prop
@(private)
family_find :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> (family: Family, ok: bool) {
	for i := 0; i < len(pieces); i += 1 {
		name := text_of(c, pieces[i].name if pieces[i].d.kind != .Text else pieces[i].d.span)
		switch {
		case has_fold(name, "material icons"), has_fold(name, "material symbols"): return .Icons, true
		case has_fold(name, "mono"), has_fold(name, "courier"), has_fold(name, "consol"), has_fold(name, "menlo"), has_fold(name, "code"),
		     has_fold(name, "terminal"), has_fold(name, "fixed"): return .Mono, true
		case has_fold(name, "sans"), has_fold(name, "arial"), has_fold(name, "helvetica"), has_fold(name, "verdana"), has_fold(name, "tahoma"),
		     has_fold(name, "system-ui"), has_fold(name, "segoe"), has_fold(name, "roboto"), has_fold(name, "trebuchet"),
		     has_fold(name, "calibri"), has_fold(name, "geneva"), has_fold(name, "lucida"), has_fold(name, "inter"),
		     has_fold(name, "ubuntu"): return .Sans, true
		case has_fold(name, "serif"), has_fold(name, "georgia"), has_fold(name, "times"), has_fold(name, "palatino"), has_fold(name, "garamond"),
		     has_fold(name, "cambria"), has_fold(name, "charter"), has_fold(name, "libertine"), has_fold(name, "antiqua"),
		     has_fold(name, "bookman"), has_fold(name, "baskerville"): return .Serif, true
		}
	}
	return
}

@(private)
has_fold :: proc "contextless" (text, part: string) -> bool {
	for i := 0; i + len(part) <= len(text); i += 1 {
		if html.same(text[i:][:len(part)], part) {
			return true
		}
	}
	return false
}

// -- Shorthands --

@(private)
in_four :: proc "contextless" (first: Lengths, p: Property) -> bool {
	return p >= of_length(first) && p < of_length(first) + 4
}

// Whether a shorthand sets a property. https://www.w3.org/TR/css-cascade-4/#shorthand
@(private)
covers :: proc "contextless" (short: Short, p: Property) -> bool {
	switch short {
	case .None: return false
	case .All:  return true
	case .Margin:         return in_four(.Margin_Top, p)
	case .Margin_Block:   return p == of_length(.Margin_Top) || p == of_length(.Margin_Bottom)
	case .Margin_Inline:  return p == of_length(.Margin_Left) || p == of_length(.Margin_Right)
	case .Padding:        return in_four(.Padding_Top, p)
	case .Padding_Block:  return p == of_length(.Padding_Top) || p == of_length(.Padding_Bottom)
	case .Padding_Inline: return p == of_length(.Padding_Left) || p == of_length(.Padding_Right)
	case .Inset:          return in_four(.Top, p)
	case .Border:         return covers(.Border_Width, p) || covers(.Border_Style, p) || covers(.Border_Color, p)
	case .Border_Top, .Border_Right, .Border_Bottom, .Border_Left:
		side := Property(short) - Property(Short.Border_Top)
		return p == of_length(.Border_Top_Width) + side || p == of_word(.Border_Top_Style) + side || p == of_color(.Border_Top_Color) + side
	case .Border_Width:   return in_four(.Border_Top_Width, p)
	case .Border_Style:   return p >= of_word(.Border_Top_Style) && p <= of_word(.Border_Left_Style)
	case .Border_Color:   return p >= of_color(.Border_Top_Color) && p <= of_color(.Border_Left_Color)
	case .Border_Radius:  return in_four(.Radius_Top_Left, p)
	case .Border_Spacing: return p == of_length(.Spacing_X) || p == of_length(.Spacing_Y)
	case .Background:
		return p == of_color(.Background_Color) || p == of_other(.Background_Image) || p == of_other(.Background_Size) || p == of_other(.Background_Origin) || p == of_other(.Background_Clip) || p == of_word(.Background_Repeat) || p == of_word(.Background_Attachment) || covers(.Background_Position, p)
	case .Mask: return p == of_other(.Mask) || p == of_other(.Mask_Size) || p == of_other(.Mask_Position) || p == of_other(.Mask_Repeat)
	case .Background_Position: return p == of_length(.Background_X) || p == of_length(.Background_Y)
	case .Font:
		return p == of_other(.Font_Size) || p == of_other(.Font_Weight) || p == of_other(.Font_Family) || p == of_other(.Line_Height) || p == of_word(.Font_Style)
	case .List_Style:     return p == of_word(.List_Style_Type) || p == of_word(.List_Style_Position)
	case .Flex:           return p == of_other(.Flex_Grow) || p == of_other(.Flex_Shrink) || p == of_length(.Flex_Basis)
	case .Flex_Flow:      return p == of_word(.Flex_Direction) || p == of_word(.Flex_Wrap)
	case .Gap:            return p == of_length(.Row_Gap) || p == of_length(.Column_Gap)
	case .Overflow:       return p == of_word(.Overflow_X) || p == of_word(.Overflow_Y)
	case .Text_Decoration: return p == of_other(.Decoration)
	case .Vertical_Align: return p == of_word(.Vertical_Align) || p == of_length(.Vertical_Shift)
	case .Place_Items:    return p == of_word(.Align_Items) || p == of_word(.Justify_Items)
	case .Place_Self:     return p == of_word(.Align_Self) || p == of_word(.Justify_Self)
	case .Grid_Column:    return p == of_other(.Column_Start) || p == of_other(.Column_End)
	case .Grid_Row:       return p == of_other(.Row_Start) || p == of_other(.Row_End)
	case .Grid_Area:      return p >= of_other(.Column_Start) && p <= of_other(.Row_End)
	case .Grid_Template:  return p == of_other(.Grid_Columns) || p == of_other(.Grid_Rows) || p == of_other(.Grid_Areas)
	case .Grid:           return p >= of_other(.Grid_Columns) && p <= of_other(.Grid_Areas) || p == of_word(.Grid_Flow)
	case .Outline:        return p == of_other(.Outline_Style) || p == of_other(.Outline_Width) || p == of_other(.Outline_Color)
	case .Container:      return p == of_other(.Container_Type) || p == of_other(.Container_Name)
	case .Place_Content:  return p == of_word(.Align_Content) || p == of_word(.Justify_Content)
	}
	return false
}

// One to four values for the sides, or one or two for a pair
@(private)
sides_put :: proc "contextless" (c: ^Sheets, first: Property, pieces: []Piece, step := 1, count := 4) -> bool {
	n := len(pieces)
	if n > count {
		return false
	}
	for i in 0 ..< count {
		at := i
		for at >= n {
			at = at - 2 if at >= 2 else 0
		}
		longhand_read(c, first + Property(i * step), pieces[at:][:1]) or_return
	}
	return true
}

@(private)
shorthand_read :: proc "contextless" (c: ^Sheets, short: Short, pieces: []Piece) -> bool {
	n := len(pieces)
	switch short {
	case .None, .All, .Background, .Mask, .Container, .Grid, .Grid_Template, .Grid_Column, .Grid_Row, .Grid_Area: return false
	// https://www.w3.org/TR/css-align-3/#place-items-property https://www.w3.org/TR/css-align-3/#place-self-property
	case .Place_Items: return n <= 2 && longhand_read(c, of_word(.Align_Items), pieces[:1]) && longhand_read(c, of_word(.Justify_Items), pieces[n - 1:])
	case .Place_Self:  return n <= 2 && longhand_read(c, of_word(.Align_Self), pieces[:1]) && longhand_read(c, of_word(.Justify_Self), pieces[n - 1:])
	case .Margin:         return sides_put(c, of_length(.Margin_Top), pieces)
	case .Margin_Block:   return sides_put(c, of_length(.Margin_Top), pieces, 2, 2)
	case .Padding:        return sides_put(c, of_length(.Padding_Top), pieces)
	case .Padding_Block:  return sides_put(c, of_length(.Padding_Top), pieces, 2, 2)
	case .Margin_Inline, .Padding_Inline: // left comes last
		first := of_length(.Margin_Right if short == .Margin_Inline else .Padding_Right)
		return n <= 2 && longhand_read(c, first + 2, pieces[:1]) && longhand_read(c, first, pieces[n - 1:])
	case .Inset:          return sides_put(c, of_length(.Top), pieces)
	case .Border_Width:   return sides_put(c, of_length(.Border_Top_Width), pieces)
	case .Border_Style:   return sides_put(c, of_word(.Border_Top_Style), pieces)
	case .Border_Color:   return sides_put(c, of_color(.Border_Top_Color), pieces)
	case .Border_Radius:
		round := n
		for piece, i in pieces { // the second radius of each corner does not count here
			if piece.slash {
				round = i
				break
			}
		}
		return round > 0 && sides_put(c, of_length(.Radius_Top_Left), pieces[:round])
	case .Border_Spacing:
		return n <= 2 && longhand_read(c, of_length(.Spacing_X), pieces[:1]) && longhand_read(c, of_length(.Spacing_Y), pieces[n - 1:])
	case .Gap:            return n <= 2 && longhand_read(c, of_length(.Row_Gap), pieces[:1]) && longhand_read(c, of_length(.Column_Gap), pieces[n - 1:])
	case .Overflow:       return n <= 2 && longhand_read(c, of_word(.Overflow_X), pieces[:1]) && longhand_read(c, of_word(.Overflow_Y), pieces[n - 1:])
	case .Place_Content:  return n <= 2 && longhand_read(c, of_word(.Align_Content), pieces[:1]) && longhand_read(c, of_word(.Justify_Content), pieces[n - 1:])
	case .Text_Decoration: return other_read(c, .Decoration, pieces)
	case .Vertical_Align:
		d := pieces[0].d
		if d.kind == .Word {
			put(c, of_length(.Vertical_Shift), {kind = .Length})
			return n == 1 && longhand_read(c, of_word(.Vertical_Align), pieces)
		}
		put(c, of_word(.Vertical_Align), {kind = .Word, word = .Baseline})
		return n == 1 && longhand_read(c, of_length(.Vertical_Shift), pieces)
	case .Border, .Border_Top, .Border_Right, .Border_Bottom, .Border_Left:
		return border_read(c, short, pieces)
	case .Background_Position: return position_put(c, pieces)
	case .Outline:
		width, style, color := Decl{kind = .Length, number = 3}, Decl{kind = .Word, word = .None}, Decl{kind = .Current}
		for &piece in pieces {
			d := piece.d
			switch {
			case outline_fits(c, .Outline_Style, &piece, &d): style = d
			case outline_fits(c, .Outline_Width, &piece, &d): width = d
			case outline_fits(c, .Outline_Color, &piece, &d): color = d
			case: return false
			}
		}
		put(c, of_other(.Outline_Style), style)
		put(c, of_other(.Outline_Width), width)
		put(c, of_other(.Outline_Color), color)
	case .Font: return font_read(c, pieces)
	case .List_Style: // https://www.w3.org/TR/css-lists-3/#list-style-property
		type, position := Word.Disc, Word.Outside
		for piece in pieces {
			switch {
			case piece.d.kind == .Text:
			case word_fits(.List_Style_Type, piece.d.word): type = piece.d.word
			case word_fits(.List_Style_Position, piece.d.word): position = piece.d.word
			case: return false
			}
		}
		put(c, of_word(.List_Style_Type), {kind = .Word, word = type})
		put(c, of_word(.List_Style_Position), {kind = .Word, word = position})
	case .Flex_Flow:
		direction, wrap := Word.Row, Word.Nowrap
		for piece in pieces {
			switch {
			case word_fits(.Flex_Direction, piece.d.word): direction = piece.d.word
			case word_fits(.Flex_Wrap, piece.d.word): wrap = piece.d.word
			case: return false
			}
		}
		put(c, of_word(.Flex_Direction), {kind = .Word, word = direction})
		put(c, of_word(.Flex_Wrap), {kind = .Word, word = wrap})
	case .Flex: // https://www.w3.org/TR/css-flexbox-1/#flex-property
		grow, shrink := f32(1), f32(1)
		basis := Decl{kind = .Percent}
		if n == 1 && pieces[0].d.kind == .Word {
			#partial switch pieces[0].d.word {
			case .None: grow, shrink = 0, 0
			case .Auto:
			case: return false
			}
			basis = {kind = .Word, word = .Auto}
		} else {
			numbers := 0
			for piece in pieces {
				if piece.d.kind == .Number && numbers < 2 {
					if numbers == 0 {
						grow = piece.d.number
					} else {
						shrink = piece.d.number
					}
					numbers += 1
				} else {
					basis = piece.d
					length_fits(.Flex_Basis, &basis) or_return
				}
			}
		}
		put(c, of_other(.Flex_Grow), {kind = .Number, number = max(grow, 0)})
		put(c, of_other(.Flex_Shrink), {kind = .Number, number = max(shrink, 0)})
		put(c, of_length(.Flex_Basis), basis)
	}
	return true
}

// https://www.w3.org/TR/css-backgrounds-3/#border-shorthands
@(private)
border_read :: proc "contextless" (c: ^Sheets, short: Short, pieces: []Piece) -> bool {
	width := Decl{kind = .Length, number = 3}
	style := Decl{kind = .Word, word = .None}
	color := Decl{kind = .Current}
	for piece in pieces {
		d := piece.d
		switch {
		case d.kind == .Color || d.kind == .Current: color = d
		case d.kind == .Word && word_fits(.Border_Top_Style, d.word): style = d
		case length_fits(.Border_Top_Width, &d): width = d
		case: return false
		}
	}
	for i in 0 ..< Property(4) {
		if short != .Border && i != Property(short) - Property(Short.Border_Top) {
			continue
		}
		put(c, of_length(.Border_Top_Width) + i, width)
		put(c, of_word(.Border_Top_Style) + i, style)
		put(c, of_color(.Border_Top_Color) + i, color)
	}
	return true
}

// https://www.w3.org/TR/css-values-4/#position, of one or two values
@(private)
position_put :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> bool {
	both := position_take(pieces) or_return
	put(c, of_length(.Background_X), both[0])
	put(c, of_length(.Background_Y), both[1])
	return true
}

@(private)
position_take :: proc "contextless" (pieces: []Piece) -> (both: [2]Decl, ok: bool) {
	both = {{kind = .Percent, number = 50}, {kind = .Percent, number = 50}}
	at := 0
	for piece in pieces {
		if piece.comma {
			break
		}
		d := piece.d
		if d.kind == .Word {
			#partial switch d.word {
			case .Left:   both[0].number = 0
			case .Right:  both[0].number = 100
			case .Top:    both[1].number = 0
			case .Bottom: both[1].number = 100
			case .Center:
			case: return
			}
		} else {
			length_fits(.Background_X, &d) or_return
			if at < 2 {
				both[at] = d
			}
		}
		at += 1
	}
	return both, true
}

// https://www.w3.org/TR/css-backgrounds-3/#background: the color, and the place of the first picture
@(private)
has_picture :: proc "contextless" (pieces: []Piece) -> bool {
	for piece in pieces {
		if piece.d.kind == .Text || piece.d.kind == .Nothing && piece.d.span.count > 0 {
			return true
		}
	}
	return false
}

@(private)
background_read :: proc "contextless" (c: ^Sheets, pieces: []Piece, all: Span) -> bool {
	color := Decl{kind = .Color}
	image := Decl{kind = .Text, span = all if has_picture(pieces) else {}}
	repeat, attached := Word.Repeat, Word.Scroll
	places: [4]Piece
	place_count, layer := 0, 0
	sized := false
	for piece in pieces {
		if piece.comma {
			layer += 1
		}
		sized |= piece.slash
		d := piece.d
		switch {
		case d.kind == .Color || d.kind == .Current: color = d
		case d.kind == .Text, d.kind == .Nothing: // a picture or a gradient
		case d.kind == .Word && word_fits(.Background_Repeat, d.word):
			repeat = d.word if layer == 0 else repeat
		case d.kind == .Word && word_fits(.Background_Attachment, d.word):
			attached = d.word if layer == 0 else attached
		case d.kind == .Word && (d.word == .Left || d.word == .Right || d.word == .Top || d.word == .Bottom || d.word == .Center),
		     d.kind == .Length, d.kind == .Percent, d.kind == .Number && d.number == 0:
			if layer == 0 && !sized && place_count < 2 {
				places[place_count] = piece
				places[place_count].comma = false
				place_count += 1
			}
		case d.kind == .Word && d.word != .None_Such:
		case: return false
		}
	}
	put(c, of_color(.Background_Color), color)
	put(c, of_other(.Background_Image), image)
	put(c, of_word(.Background_Repeat), {kind = .Word, word = repeat})
	put(c, of_word(.Background_Attachment), {kind = .Word, word = attached})
	if place_count > 0 {
		return position_put(c, places[:place_count])
	}
	put(c, of_length(.Background_X), {kind = .Percent})
	put(c, of_length(.Background_Y), {kind = .Percent})
	return true
}

// https://www.w3.org/TR/css-fonts-4/#font-prop
@(private)
font_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> bool {
	style := Word.Normal
	weight := Decl{kind = .Number, number = 400}
	at := 0
	for ; at < len(pieces); at += 1 {
		d := pieces[at].d
		if d.kind == .Word && (d.word == .Italic || d.word == .Oblique) {
			style = d.word
		} else if d.kind == .Word && (d.word == .Bold || d.word == .Bolder || d.word == .Lighter) || (d.kind == .Number && d.number >= 1) {
			first := c.decl_count
			other_read(c, .Font_Weight, pieces[at:][:1]) or_return
			weight = c.decls[max(c.decl_count - 1, 0)] if c.decl_count > first else weight
			c.decl_count = first
		} else if d.kind != .Word || (d.word != .Normal && d.word != .Small_Caps) {
			break
		}
	}
	if at >= len(pieces) {
		return false
	}
	other_read(c, .Font_Size, pieces[at:][:1]) or_return
	at += 1
	if at < len(pieces) && pieces[at].slash {
		other_read(c, .Line_Height, pieces[at:][:1]) or_return
		at += 1
	} else {
		put(c, of_other(.Line_Height), {kind = .Number, number = LINE_NORMAL})
	}
	if at >= len(pieces) {
		return false
	}
	other_read(c, .Font_Family, pieces[at:])
	put(c, of_word(.Font_Style), {kind = .Word, word = style})
	put(c, of_other(.Font_Weight), weight)
	return true
}
