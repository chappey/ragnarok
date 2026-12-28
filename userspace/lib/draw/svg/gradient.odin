package svg

import "lib:checksum"
import "lib:draw"
import "lib:encoding/xml"
import "lib:strings"
import "lib:web/css"

// Gradients: https://www.w3.org/TR/SVG2/pservers.html#Gradients

@(private)
GRADIENTS_MOST :: 512 // our choice, like the next ones
@(private)
STOPS_MOST     :: 4096
@(private)
LINKS_MOST     :: 8 // from one gradient to the next

@(private)
Place :: enum u8 {X1, Y1, X2, Y2, CX, CY, R, FX, FY, FR}

@(private)
Gradient :: struct {
	id, link:           string, // the link without its #
	hash:               u32, // of the id
	places:             [Place]Length,
	has:                bit_set[Place],
	m:                  draw.Mat2D,
	spread:             draw.Spread,
	is_radial, is_user: bool, // is_user: in the coordinates of the shape, and not in parts of its box
	has_m, has_spread, has_units: bool,
	first, count:       int, // of Drawing.stops
}

@(private)
Stop :: struct {
	part:       f32,
	color:      u32, // 0xAARRGGBB
	is_current: bool, // the color of the text
	alpha:      f32,
}

// What others can use, of a whole file: it can stand behind them. These are the gradients, all that has an id, and sheets.
@(private)
defines_read :: proc "contextless" (d: ^Drawing, s: ^xml.Scanner) {
	g: ^Gradient
	in_style := false
	for {
		at := s.at
		t := xml.token_next(s) or_break
		if t.kind == .Text {
			if in_style {
				rules_read(d, t.text)
			}
			continue
		}
		in_style = t.kind == .Open && t.name == "style" && !t.is_empty
		if t.kind == .Open {
			d.has_clips ||= t.name == "clipPath" || t.name == "mask"
			d.has_patterns ||= t.name == "pattern"
			id_add(d, t.attributes, at)
		}
		is_gradient := t.name == "linearGradient" || t.name == "radialGradient"
		switch {
		case t.kind == .Close && is_gradient: g = nil
		case t.kind != .Open:
		case is_gradient:
			g = nil
			if d.gradient_count == GRADIENTS_MOST {
				continue
			}
			g = &d.gradients[d.gradient_count]
			d.gradient_count += 1
			gradient_read(g, t.attributes)
			g.is_radial, g.first = t.name == "radialGradient", d.stop_count
			if t.is_empty {
				g = nil
			}
		case t.name == "stop" && g != nil:
			if d.stop_count == STOPS_MOST || g.count == draw.GRADIENT_STOPS_MOST {
				continue
			}
			stop := stop_read(t.attributes)
			if g.count > 0 { // https://www.w3.org/TR/SVG2/pservers.html#StopNotes
				stop.part = max(stop.part, d.stops[d.stop_count - 1].part)
			}
			d.stops[d.stop_count] = stop
			d.stop_count += 1
			g.count += 1
		}
	}
}

@(private = "file")
gradient_read :: proc "contextless" (g: ^Gradient, attributes: string) {
	@(static, rodata) NAMES := [Place]string{
		.X1 = "x1", .Y1 = "y1", .X2 = "x2", .Y2 = "y2", .CX = "cx", .CY = "cy", .R = "r", .FX = "fx", .FY = "fy", .FR = "fr",
	}
	g^ = {m = draw.MAT2D_ONE}
	at := 0
	for key, value in xml.attribute_next(attributes, &at) {
		switch key {
		case "id": g.id, g.hash = value, checksum.fnv32a(value)
		case "href", "xlink:href":
			if xml.begins(value, "#") && (g.link == "" || key == "href") {
				g.link = value[1:]
			}
		case "gradientTransform": g.m, g.has_m = transform_read(value), true
		case "gradientUnits":
			g.has_units = value == "userSpaceOnUse" || value == "objectBoundingBox"
			g.is_user = value == "userSpaceOnUse"
		case "spreadMethod":
			g.has_spread = true
			switch value {
			case "reflect": g.spread = .Reflect
			case "repeat":  g.spread = .Repeat
			case "pad":
			case: g.has_spread = false
			}
		case:
			for name, place in NAMES {
				if key == name {
					if v, ok := length_read(value); ok {
						g.places[place] = v
						g.has += {place}
					}
				}
			}
		}
	}
}

// https://www.w3.org/TR/SVG2/pservers.html#GradientStopAttributes
@(private = "file")
stop_read :: proc "contextless" (attributes: string) -> (stop: Stop) {
	set :: proc "contextless" (stop: ^Stop, key, value: string) {
		switch key {
		case "stop-color":
			if same(value, "currentcolor") {
				stop.is_current = true
			} else if color, ok := css.color_parse(value); ok {
				stop.color, stop.is_current = color, false
			}
		case "stop-opacity":
			if v, ok := length_read(value); ok {
				stop.alpha = f32(clamp(v.number / 100 if v.is_part else v.number, 0, 1))
			}
		}
	}
	stop = {color = 0xFF000000, alpha = 1}
	style := ""
	at := 0
	for key, value in xml.attribute_next(attributes, &at) {
		switch key {
		case "style": style = value
		case "offset":
			if v, ok := length_read(value); ok {
				stop.part = f32(clamp(v.number / 100 if v.is_part else v.number, 0, 1))
			}
		case: set(&stop, key, strings.trim_controls(value))
		}
	}
	for style != "" {
		one := part_take(&style, ';')
		key := strings.trim_controls(part_take(&one, ':'))
		set(&stop, key, strings.trim_controls(part_take(&one, '!')))
	}
	return
}

@(private = "file")
gradient_find :: proc "contextless" (r: ^Render, id: string) -> ^Gradient {
	if id == "" {
		return nil
	}
	hash := checksum.fnv32a(id)
	charge(r, r.d.gradient_count / 4 + len(id))
	for &g in r.d.gradients[:r.d.gradient_count] {
		if g.hash == hash && is_name(r, g.id, id) {
			return &g
		}
	}
	return nil
}

@(private)
Shade_State :: enum u8 {
	Missing,
	Nothing, // it is not to be painted at all
	Color, // Shade.color for all of it
	Shade,
}

// Works out a gradient for the shape in r.path. What it does not say, the one that it links to says.
@(private)
shade_make :: proc "contextless" (r: ^Render, s: ^State, id: string) -> Shade_State {
	d, to := r.d, &r.shade
	g := gradient_find(r, id)
	if g == nil {
		return .Missing
	}
	all := g^
	next := g
	for _ in 0 ..< LINKS_MOST {
		next = gradient_find(r, next.link)
		if next == nil {
			break
		}
		if !all.has_m {
			all.m, all.has_m = next.m, next.has_m
		}
		if !all.has_units {
			all.is_user, all.has_units = next.is_user, next.has_units
		}
		if !all.has_spread {
			all.spread, all.has_spread = next.spread, next.has_spread
		}
		if all.count == 0 {
			all.first, all.count = next.first, next.count
		}
		if all.is_radial == next.is_radial {
			for place in Place {
				if place not_in all.has && place in next.has {
					all.places[place] = next.places[place]
					all.has += {place}
				}
			}
		}
	}
	if all.count == 0 {
		return .Nothing
	}
	for stop, i in d.stops[all.first:][:all.count] {
		color := s.color if stop.is_current else stop.color
		to.parts[i] = stop.part
		to.colors[i] = {f32(color >> 16 & 0xFF), f32(color >> 8 & 0xFF), f32(color & 0xFF), f32(color >> 24) * stop.alpha}
		to.color = color & 0xFFFFFF | u32(to.colors[i][3] + 0.5) << 24
	}
	to.count, to.spread, to.is_radial = all.count, all.spread, all.is_radial
	m := s.m
	view := r.view
	if !all.is_user { // https://www.w3.org/TR/SVG2/coords.html#ObjectBoundingBoxUnits
		box := shape_box(r)
		if box[2] <= 0 || box[3] <= 0 {
			return .Nothing
		}
		m = draw.mat2d_concat({box[2], 0, 0, box[3], box[0], box[1]}, m)
		view = 1
	}
	if all.count == 1 {
		return .Color
	}
	place :: proc "contextless" (g: ^Gradient, view: [2]f64, which: Place, usual: Length) -> f64 {
		way := Direction.Both
		#partial switch which {
		case .X1, .X2, .CX, .FX: way = .Across
		case .Y1, .Y2, .CY, .FY: way = .Down
		}
		return length_in(view, g.places[which] if which in g.has else usual, way)
	}
	if all.is_radial {
		half := Length{50, true}
		to.to = {place(&all, view, .CX, half), place(&all, view, .CY, half), place(&all, view, .R, half)}
		to.from = {to.to.x, to.to.y, max(place(&all, view, .FR, {}), 0)}
		if .FX in all.has {
			to.from.x = place(&all, view, .FX, {})
		}
		if .FY in all.has {
			to.from.y = place(&all, view, .FY, {})
		}
		if to.to.z <= 0 {
			return .Color
		}
	} else {
		to.from = {place(&all, view, .X1, {}), place(&all, view, .Y1, {}), 0}
		to.to = {place(&all, view, .X2, {100, true}), place(&all, view, .Y2, {}), 0}
		if to.from == to.to { // https://www.w3.org/TR/SVG2/pservers.html#LinearGradientNotes
			return .Color
		}
	}
	ok: bool
	if to.back, ok = draw.mat2d_invert(draw.mat2d_concat(all.m, m)); !ok {
		return .Nothing
	}
	return .Shade
}
