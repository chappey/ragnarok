#+vet !unused-procedures
/*
Drawings in SVG: read as text, and drawn at whatever size is wanted. Services 69

Scalable Vector Graphics 2, of October 2018   https://www.w3.org/TR/SVG2/
CSS Transforms 1, for the attribute transform https://www.w3.org/TR/css-transforms-1/#svg-syntax

The shapes, groups and gradients, with fill, stroke and opacity, as attributes or in style="". Left out, and not drawn:
text, pictures, <use>, patterns, markers, clips, masks, filters, sheets in <style>, scripts and whatever moves. The
opacity of a group counts for each shape in it by itself.
*/
package svg

import "lib:css"
import "lib:draw"
import "lib:dsa"
import "lib:math"
import "lib:xml"

FILE_BYTES_MOST :: 8 << 20 // our choice, as are the next ones
@(private)
LEVELS_MOST     :: 64 // elements within each other
@(private)
POINTS_MOST     :: 64 * 1024 // of one path
@(private)
EDGES_MOST      :: 64 * 1024
@(private)
DASHES_MOST     :: 16
@(private)
WORK_LEAST      :: 1 << 26 // pixels and edges, for one picture. No drawing may hold a program up
@(private)
WORK_LAYERS     :: 64 // and so many times all of its pixels
@(private)
WORK_CHECK      :: 1 << 23 // between two calls of `check`
@(private)
SIDE_NATURAL    :: 1e6

Error :: enum u8 {
	None,
	Not_Svg,
	Too_Large,
	No_Memory,
	Too_Complex, // what is there until then can be shown
}

error_text :: proc "contextless" (error: Error) -> string {
	switch error {
	case .None:
	case .Not_Svg:     return "This is not an SVG drawing"
	case .Too_Large:   return "The drawing is too large"
	case .No_Memory:   return "There is not enough memory for the drawing"
	case .Too_Complex: return "The drawing takes too much work"
	}
	return ""
}

// What is known of a drawing before it is drawn. It is large, so it needs memory of its own.
Drawing :: struct {
	text:           string,
	width, height:  f64, // in pixels, as it says itself
	box:            [4]f64, // x, y, width and height in its own coordinates
	fit:            Fit,
	gradients:      [GRADIENTS_MOST]Gradient,
	gradient_count: int,
	stops:          [STOPS_MOST]Stop,
	stop_count:     int,
	memory_bytes:   int, // that it takes, with its text
}

Check :: proc "contextless" (user_ptr: rawptr)

@(private)
Ink :: struct {
	kind:  enum u8 {None, Color, Current, Gradient},
	other: enum u8 {None, Color, Current}, // if there is no such gradient
	color: u32, // 0xAARRGGBB
	id:    string,
}

// What an element hands to those in it. https://www.w3.org/TR/SVG2/painting.html
@(private)
State :: struct {
	m:                            draw.Mat2D, // to pixels
	fill, stroke:                 Ink,
	color:                        u32,
	fill_opacity, stroke_opacity: f64,
	opacity:                      f64, // of all groups around it
	line:                         draw.Stroke, // without its dashes
	dashes:                       [DASHES_MOST]f64,
	dash_count:                   int,
	rule:                         draw.Rule,
	is_out:                       bool, // nothing in it is drawn
	is_hidden:                    bool,
}

@(private)
Render :: struct {
	d:        ^Drawing,
	to:       draw.Surface,
	clip:     draw.Clip,
	raster:   draw.Raster,
	path:     draw.Path,
	view:     [2]f64, // what 100 % is
	shade:    Shade,
	states:   [LEVELS_MOST]State,
	work:     int,
	asked:    int, // the work that is left when `check` is called again
	check:    Check,
	user_ptr: rawptr,
	is_cut:   bool,
}

// Whether these bytes can be the beginning of an SVG file. No other picture begins with a <
is_svg :: proc "contextless" (start: []u8) -> bool {
	text := string(start)
	if xml.begins(text, "\xEF\xBB\xBF") {
		text = text[3:]
	}
	text = trimmed(text)
	return xml.begins(text, "<svg") || xml.begins(text, "<?xml") || xml.begins(text, "<!--") || xml.begins(text, "<!DOCTYPE svg")
}

// Reads what has to be known first. `text` has to stay.
open :: proc "contextless" (d: ^Drawing, text: string) -> Error {
	d.text, d.gradient_count, d.stop_count = text, 0, 0
	if xml.begins(text, "\xEF\xBB\xBF") {
		d.text = text[3:]
	}
	s := xml.Scanner{text = d.text}
	root: xml.Token
	for t in xml.token_next(&s) {
		if t.kind == .Text && trimmed(t.text) == "" {
			continue
		}
		if t.kind != .Open || t.name != "svg" {
			return .Not_Svg
		}
		root = t
		break
	}
	if root.name == "" {
		return .Not_Svg
	}
	size_read(d, root.attributes)
	gradients_read(d, &s)
	return .None
}

// The size of the root. https://www.w3.org/TR/SVG2/coords.html#SizingSVGInCSS
@(private = "file")
size_read :: proc "contextless" (d: ^Drawing, attributes: string) {
	width, height: f64
	has_width, has_height := false, false
	if v, ok := length_find(attributes, "width"); ok && !v.is_part && v.number > 0 {
		width, has_width = min(v.number, SIDE_NATURAL), true
	}
	if v, ok := length_find(attributes, "height"); ok && !v.is_part && v.number > 0 {
		height, has_height = min(v.number, SIDE_NATURAL), true
	}
	box, has_box := box_read(attributes)
	switch {
	case has_box && !has_width && !has_height: width, height = box[2], box[3]
	case has_box && !has_width:                width = height * box[2] / box[3]
	case has_box && !has_height:               height = width * box[3] / box[2]
	case:
		width = width if has_width else 300
		height = height if has_height else 150
	}
	d.width, d.height = clamp(width, 1, SIDE_NATURAL), clamp(height, 1, SIDE_NATURAL)
	d.box = box if has_box else {0, 0, d.width, d.height}
	d.fit = fit_read(attributes)
}

// How much may be done for one picture
work_most :: proc "contextless" (width, height: int) -> int {
	return WORK_LEAST + WORK_LAYERS * width * height
}

// The memory that `render` takes for a surface of this size
render_bytes :: proc "contextless" (width, height: int) -> int {
	return size_of(Render) + POINTS_MOST * (size_of([2]f64) + size_of(draw.Path_Op)) + draw.raster_bytes(width, height, EDGES_MOST) + 4 * 16
}

/*
Draws all of it over what is there, into a view of `width` x `height` pixels, of which the surface has the rows from
`top` on. With `cover` nothing of the view stays empty, and what is left over at two sides is cut off, whatever the
drawing says about that. `check` is called now and then meanwhile. If a picture is drawn in parts, `work` is what is
left for all of them.
*/
render :: proc "contextless" (d: ^Drawing, to: draw.Surface, width, height: int, memory: []u8, top := 0, cover := false, check: Check = nil, user_ptr: rawptr = nil, work: ^int = nil) -> Error {
	if to.width < 1 || to.height < 1 {
		return .None
	}
	a := dsa.Arena{memory = memory}
	r := (^Render)(raw_data(dsa.arena_push(&a, size_of(Render), 16)))
	points := dsa.arena_reserve(&a, POINTS_MOST * size_of([2]f64), 16)
	ops := dsa.arena_reserve(&a, POINTS_MOST * size_of(draw.Path_Op), 16)
	room := dsa.arena_reserve(&a, draw.raster_bytes(to.width, to.height, EDGES_MOST), 16)
	if r == nil || points == nil || ops == nil || room == nil || !draw.raster_open(&r.raster, room, to.width, to.height, EDGES_MOST) {
		return .No_Memory
	}
	r.path = draw.path_open(([^]draw.Path_Op)(raw_data(ops))[:POINTS_MOST], ([^][2]f64)(raw_data(points))[:POINTS_MOST])
	r.d, r.to, r.check, r.user_ptr = d, to, check, user_ptr
	r.clip = draw.clip_open(to.clip, nil)
	r.work = work^ if work != nil else work_most(width, height)
	r.asked = r.work - WORK_CHECK
	defer if work != nil {
		work^ = r.work
	}
	fit := d.fit
	if cover {
		fit.slice, fit.stretch = true, false
	}
	first := State {
		m = draw.mat2d_concat(fit_matrix(d.box, f64(width), f64(height), fit), draw.mat2d_translate(0, -f64(top))),
		fill = {kind = .Color, color = 0xFF000000},
		color = 0xFF000000,
		fill_opacity = 1,
		stroke_opacity = 1,
		opacity = 1,
		line = {width = 1, miter = 4},
	}
	r.view = d.box.zw
	s := xml.Scanner{text = d.text}
	level := 0 // elements that are open
	for t in xml.token_next(&s) {
		switch t.kind {
		case .Text: continue
		case .Close:
			level -= 1
			if level <= 0 {
				return .Too_Complex if r.is_cut else .None
			}
			continue
		case .Open:
		}
		if level >= LEVELS_MOST {
			r.is_cut = true
		} else {
			state := first if level == 0 else r.states[level - 1]
			element_draw(r, &state, t, level == 0)
			r.states[level] = state
		}
		if r.work <= 0 {
			return .Too_Complex
		}
		level += 0 if t.is_empty else 1
		if level == 0 {
			break
		}
	}
	return .Too_Complex if r.is_cut else .None
}

@(private = "file")
element_draw :: proc "contextless" (r: ^Render, s: ^State, t: xml.Token, is_root: bool) {
	if s.is_out {
		return
	}
	Shape :: enum u8 {Group, Rect, Circle, Ellipse, Line, Polyline, Polygon, Path}
	shape: Shape
	switch t.name {
	case "svg", "g", "a", "switch": shape = .Group
	case "path":     shape = .Path
	case "rect":     shape = .Rect
	case "circle":   shape = .Circle
	case "ellipse":  shape = .Ellipse
	case "line":     shape = .Line
	case "polyline": shape = .Polyline
	case "polygon":  shape = .Polygon
	case: // <defs> and all that is not known
		s.is_out = true
		return
	}
	looks_read(r, s, t.attributes)
	if s.is_out {
		return
	}
	a, p := t.attributes, &r.path
	draw.path_clear(p)
	switch shape {
	case .Group:
		if t.name == "svg" && !is_root {
			x, y := length_of(r, a, "x", .Across), length_of(r, a, "y", .Down)
			width, height := length_of(r, a, "width", .Across, r.view.x), length_of(r, a, "height", .Down, r.view.y)
			inner := draw.mat2d_translate(x, y)
			if box, ok := box_read(a); ok {
				inner = draw.mat2d_concat(fit_matrix(box, max(width, 0), max(height, 0), fit_read(a)), inner)
			}
			s.m = draw.mat2d_concat(inner, s.m)
		}
		return
	case .Path:
		text, _ := xml.attribute(a, "d")
		path_read(p, text)
	case .Rect:
		rect_add(r, p, a)
	case .Circle:
		radius := length_of(r, a, "r", .Both)
		ellipse_add(p, length_of(r, a, "cx", .Across), length_of(r, a, "cy", .Down), radius, radius)
	case .Ellipse:
		rx, has_x := length_auto(r, a, "rx", .Across)
		ry, has_y := length_auto(r, a, "ry", .Down)
		ellipse_add(p, length_of(r, a, "cx", .Across), length_of(r, a, "cy", .Down), rx if has_x else ry, ry if has_y else rx)
	case .Line:
		draw.move_to(p, length_of(r, a, "x1", .Across), length_of(r, a, "y1", .Down))
		draw.line_to(p, length_of(r, a, "x2", .Across), length_of(r, a, "y2", .Down))
	case .Polyline, .Polygon:
		text, _ := xml.attribute(a, "points")
		points_add(p, text)
		if shape == .Polygon && p.op_count > 0 {
			draw.path_close(p)
		}
	}
	if p.error != .None {
		r.is_cut = true
	}
	if !s.is_hidden && p.op_count > 0 {
		shape_paint(r, s)
	}
}

// -- Looks --

// https://www.w3.org/TR/SVG2/styling.html#PresentationAttributes, and style="", which counts more
@(private = "file")
looks_read :: proc "contextless" (r: ^Render, s: ^State, attributes: string) {
	opacity := f64(1)
	style := ""
	at := 0
	for key, value in xml.attribute_next(attributes, &at) {
		if key == "style" {
			style = value
		} else {
			look_set(r, s, key, trimmed(value), &opacity)
		}
	}
	for style != "" {
		one := part_take(&style, ';')
		key := trimmed(part_take(&one, ':'))
		value := trimmed(part_take(&one, '!'))
		look_set(r, s, key, value, &opacity)
	}
	s.opacity *= opacity
}

// What is wrong, or `inherit`, changes nothing.
@(private = "file")
look_set :: proc "contextless" (r: ^Render, s: ^State, key, value: string, opacity: ^f64) {
	if value == "" {
		return
	}
	switch key {
	case "fill":           ink_read(&s.fill, value)
	case "stroke":         ink_read(&s.stroke, value)
	case "color":
		if color, ok := css.color_parse(value); ok {
			s.color = color
		}
	case "opacity":        part_read(opacity, value)
	case "fill-opacity":   part_read(&s.fill_opacity, value)
	case "stroke-opacity": part_read(&s.stroke_opacity, value)
	case "fill-rule":
		switch value {
		case "evenodd": s.rule = .Even_Odd
		case "nonzero": s.rule = .Non_Zero
		}
	case "stroke-width":
		if v, ok := length_read(value); ok && v.number >= 0 {
			s.line.width = length_whole(r, v, .Both)
		}
	case "stroke-linecap":
		switch value {
		case "butt":   s.line.cap = .Butt
		case "round":  s.line.cap = .Round
		case "square": s.line.cap = .Square
		}
	case "stroke-linejoin":
		switch value {
		case "miter", "miter-clip", "arcs": s.line.join = .Miter
		case "round": s.line.join = .Round
		case "bevel": s.line.join = .Bevel
		}
	case "stroke-miterlimit":
		if v, ok := length_read(value); ok && v.number >= 1 {
			s.line.miter = v.number
		}
	case "stroke-dashoffset":
		if v, ok := length_read(value); ok {
			s.line.phase = length_whole(r, v, .Both)
		}
	case "stroke-dasharray": dashes_read(r, s, value)
	case "visibility":
		switch value {
		case "hidden", "collapse": s.is_hidden = true
		case "visible":            s.is_hidden = false
		}
	case "display":   s.is_out ||= value == "none"
	case "transform": s.m = draw.mat2d_concat(transform_read(value), s.m)
	}
}

// https://www.w3.org/TR/SVG2/painting.html#StrokeDashing
@(private = "file")
dashes_read :: proc "contextless" (r: ^Render, s: ^State, value: string) {
	if value == "inherit" {
		return
	}
	reader := Reader{text = value}
	count := 0
	sum := f64(0)
	list: [DASHES_MOST]f64
	for count < DASHES_MOST {
		v := length_next(&reader) or_break
		if v.number < 0 {
			return
		}
		list[count] = length_whole(r, v, .Both)
		sum += list[count]
		count += 1
	}
	s.dashes, s.dash_count = list, count if sum > 0 else 0
}

// https://www.w3.org/TR/SVG2/painting.html#SpecifyingPaint
@(private = "file")
ink_read :: proc "contextless" (ink: ^Ink, value: string) {
	switch {
	case value == "none", value == "transparent": ink^ = {}
	case same(value, "currentcolor"):             ink^ = {kind = .Current}
	case xml.begins(value, "url("):
		rest := value[4:]
		id := trimmed(part_take(&rest, ')'))
		if len(id) >= 2 && (id[0] == '"' || id[0] == '\'') && id[len(id) - 1] == id[0] {
			id = id[1:len(id) - 1]
		}
		next := Ink{kind = .Gradient}
		if xml.begins(id, "#") {
			next.id = id[1:]
		}
		other: Ink
		if rest = trimmed(rest); rest != "" && !xml.begins(rest, "url(") {
			ink_read(&other, rest)
		}
		#partial switch other.kind {
		case .Color:   next.other, next.color = .Color, other.color
		case .Current: next.other = .Current
		}
		ink^ = next
	case:
		if color, ok := css.color_parse(value); ok {
			ink^ = {kind = .Color, color = color}
		}
	}
}

// A number from 0 to 1, or a percentage
@(private = "file")
part_read :: proc "contextless" (part: ^f64, value: string) {
	if v, ok := length_read(value); ok {
		part^ = clamp(v.number / 100 if v.is_part else v.number, 0, 1)
	}
}

// -- Painting: https://www.w3.org/TR/SVG2/render.html#PaintingShapesAndText --

@(private = "file")
shape_paint :: proc "contextless" (r: ^Render, s: ^State) {
	bounds, seen := draw.path_bounds(&r.path, s.m)
	if s.fill.kind != .None && seen {
		if paint, ok := paint_make(r, s, &s.fill, s.fill_opacity, bounds); ok {
			shape_fill(r, r.clip, s, &paint)
		}
	}
	if s.stroke.kind == .None || s.line.width <= 0 {
		return
	}
	line := s.line
	line.dash = s.dashes[:s.dash_count]
	reach := line.width * draw.mat2d_size(s.m) * max(line.miter if line.join == .Miter else 1, 2) + 2
	if reach < 1e6 {
		grow := int(reach)
		bounds = {bounds.x - grow, bounds.y - grow, bounds.w + 2 * grow, bounds.h + 2 * grow}
	} else {
		bounds = r.clip.rect
	}
	if paint, ok := paint_make(r, s, &s.stroke, s.stroke_opacity, bounds); ok {
		if draw.path_stroke(&r.raster, r.to, &r.clip, &r.path, s.m, &line, &paint) == .Too_Complex {
			r.is_cut = true
		}
		charge(r, r.raster.work)
	}
}

// A path with more edges than there is room for is drawn in halves.
@(private = "file")
shape_fill :: proc "contextless" (r: ^Render, clip: draw.Clip, s: ^State, paint: ^draw.Paint, depth := 0) {
	HALVES_MOST :: 6 // our choice
	clip := clip
	error := draw.path_fill(&r.raster, r.to, &clip, &r.path, s.m, s.rule, paint)
	charge(r, r.raster.work)
	if error != .Too_Complex || r.work <= 0 {
		return
	}
	if depth == HALVES_MOST || clip.rect.h < 2 {
		r.is_cut = true
		return
	}
	upper, lower := clip, clip
	upper.rect.h /= 2
	lower.rect.y += upper.rect.h
	lower.rect.h -= upper.rect.h
	shape_fill(r, upper, s, paint, depth + 1)
	shape_fill(r, lower, s, paint, depth + 1)
}

// False if there is nothing to paint.
@(private = "file")
paint_make :: proc "contextless" (r: ^Render, s: ^State, ink: ^Ink, opacity: f64, bounds: draw.Rect) -> (paint: draw.Paint, ok: bool) {
	area := draw.intersect(bounds, r.clip.rect)
	charge(r, 256 + r.path.point_count)
	if draw.is_empty(area) || r.work <= 0 {
		return
	}
	charge(r, area.w * area.h)
	color := ink.color
	kind := ink.kind
	part := opacity * s.opacity
	if kind == .Gradient {
		state := shade_make(r, s, ink.id)
		switch state {
		case .Shade:
			charge(r, area.w * area.h * (1 + r.shade.count / 8))
			paint = {alpha = u8(part * 255 + 0.5), shade = gradient_shade, user_ptr = &r.shade}
			return paint, paint.alpha > 0
		case .Color:   color, kind = r.shade.color, .Color
		case .Nothing: return
		case .Missing:
			#partial switch ink.other {
			case .Color:   kind = .Color
			case .Current: kind = .Current
			case:          return
			}
		}
	}
	if kind == .Current {
		color = s.color
	}
	paint = {color = color & 0xFFFFFF, alpha = u8(f64(color >> 24) * part + 0.5)}
	return paint, paint.alpha > 0
}

@(private)
charge :: proc "contextless" (r: ^Render, work: int) {
	r.work -= work
	if r.work < r.asked {
		r.asked = r.work - WORK_CHECK
		if r.check != nil {
			r.check(r.user_ptr)
		}
	}
}

// Rows and columns are the same to a circle, and a percentage then is one of this.
// https://www.w3.org/TR/SVG2/coords.html#Units
@(private)
diagonal :: proc "contextless" (view: [2]f64) -> f64 {
	return math.sqrt((view.x * view.x + view.y * view.y) / 2)
}
