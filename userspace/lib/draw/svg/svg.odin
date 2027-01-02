#+vet !unused-procedures
/*
Drawings in SVG: read as text, and drawn at whatever size is wanted. Services 69

Scalable Vector Graphics 2, of October 2018   https://www.w3.org/TR/SVG2/
CSS Transforms 1, for the attribute transform https://www.w3.org/TR/css-transforms-1/#svg-syntax
Masking 1, for clips                          https://www.w3.org/TR/css-masking-1/#ClipPathElement
Filter Effects 1                              https://www.w3.org/TR/filter-effects-1/

The shapes, groups, gradients, patterns, <use>, <symbol>, clips, filters and text, with fill, stroke and opacity, as
attributes, in style="" or from a <style> with simple selectors. Left out, and not drawn: pictures, markers, masks of
several shapes, text on paths, scripts and whatever moves. The opacity of a group counts for each shape in it by itself.
*/
// [doc:services/69#69]
package svg

import "lib:draw"
import "lib:draw/font"
import "lib:dsa"
import "lib:encoding/xml"
import "lib:math"
import "lib:strings"
import "lib:web/css"

FILE_BYTES_MOST :: 8 << 20 // our choice, as are the next ones
@(private)
LEVELS_MOST     :: 64 // elements within each other
@(private)
POINTS_MOST     :: 64 * 1024 // of one path
@(private)
CLIP_POINTS     :: 8 * 1024 // of one clip
@(private)
CLIPS_MOST      :: 3 // within each other, that are no rectangles. The next ones are only the rectangle around
@(private)
CLIP_LETTER     :: 1024 // points of one letter in a clip
@(private)
CLIP_LEVELS     :: 8 // elements within each other, of a text in a clip
@(private)
USES_MOST       :: 8 // <use> of something with a <use> in it
@(private)
USE_WORK        :: 256 // for each element that was reached through one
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

// What a drawing leaves open about its size. https://www.w3.org/TR/css-images-3/#natural-dimensions
Loose :: struct {
	width, height: bool, // it does not say that one
	ratio:         f32, // how wide it is for its height, or 0 if it does not say that either
}

// Whether it says nothing about its size, only about its shape
is_shape :: proc "contextless" (l: Loose) -> bool {
	return l.width && l.height && l.ratio > 0
}

// What is known of a drawing before it is drawn. It is large, so it needs memory of its own.
Drawing :: struct {
	text:           string,
	width, height:  f64, // in pixels, as it says itself
	loose:          Loose,
	is_flat:        bool, // its `viewBox` has no area, so nothing of it is drawn
	box:            [4]f64, // x, y, width and height in its own coordinates
	fit:            Fit,
	gradients:      [GRADIENTS_MOST]Gradient,
	gradient_count: int,
	stops:          [STOPS_MOST]Stop,
	stop_count:     int,
	ids:            [IDS_MOST]Id,
	id_count:       int,
	rules:          [RULES_MOST]Rule, // the less specific ones first
	rule_count:     int,
	has_clips:      bool,
	has_shapes:     bool, // perhaps: a `clip-path` that is no link
	has_patterns:   bool,
	has_filters:    bool, // perhaps: the word is there
	root:           int, // where its element begins
	memory_bytes:   int, // that it takes, with its text
	// The caller can set these after `open`
	color:          u32, // 0xAARRGGBB, for currentColor. https://www.w3.org/TR/SVG2/painting.html#SpecifyingPaint
	fonts:          [Family]^font.Font, // without them text is left out
	scale:          f64, // pixels for one of its own if it says nothing about its size, or 0 to fit it in
}

Family :: enum u8 {
	Sans,
	Serif,
	Mono,
}

Check :: proc "contextless" (user_ptr: rawptr)

@(private)
Ink :: struct {
	kind:  enum u8 {None, Color, Current, Gradient},
	other: enum u8 {None, Color, Current}, // if there is no such gradient or pattern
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
	clip:                         draw.Clip,
	clip_id:                      string, // of the element itself
	clip_shape:                   string, // the same: a `clip-path` that is no link, see cut.odin
	in_text:                      bool,
	letter:                       f64, // the size of the font
	family:                       Family,
	anchor:                       f64, // the part of a text that is in front of its place
	drop:                         f64, // how far below its place a text stands, as a part of `letter`
	lift:                         f64, // and how far above that
	gap:                          f64, // between two letters
	is_bold, leans:               bool,
	lists:                        int, // the last of Text.lists that counts
	overflows:                    bool, // of the element itself: what is outside of its view is seen
	filter:                       string, // of the element itself
	moves:                        Moves, // the same, see move.odin
	view:                         [2]f64, // what 100 % is
	is_isolated:                  bool, // the same
	group:                        Group, // around it
	spread:                       f64, // how wide a text has to be, or 0
	pointer:                      Pointer,
	element:                      int, // where it begins, or the outermost <use> around it: see pick.odin
}

// The size that a <use> gives to a <symbol>
@(private)
Used :: struct {
	width, height:         f64,
	has_width, has_height: bool,
	is_pattern:            bool, // it is one instead, whose tile is drawn
}

@(private)
Render :: struct {
	d:        ^Drawing,
	to:       draw.Surface,
	raster:   draw.Raster,
	path:     draw.Path,
	outline:  draw.Path, // of a clip
	masks:    []u8, // for clips
	shapes:   Shapes,
	clips:    bool, // letters are added to `outline`, for a clip, and not drawn
	text:     Text,
	text_kept: Text, // that around such letters
	inner:    ^Render, // for the tile of a pattern, or nil
	tile:     Tile,
	view:     [2]f64, // what 100 % is, for the element that is being drawn
	pool:     dsa.Arena, // for filters
	filters:  int, // within each other, that are being drawn
	sizing:   Sizing,
	pick:     Pick,
	layer:    Layer,
	until:    int, // the place in the text where drawing stops, and one more, or 0
	depth:    int, // how many <use> are around that place
	is_done:  bool, // it was reached
	shade:    draw.Gradient,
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
	text = strings.trim_controls(text)
	return xml.begins(text, "<svg") || xml.begins(text, "<?xml") || xml.begins(text, "<!--") || xml.begins(text, "<!DOCTYPE svg")
}

// Reads what has to be known first. `text` has to stay.
open :: proc "contextless" (d: ^Drawing, text: string) -> Error {
	d.text, d.gradient_count, d.stop_count = text, 0, 0
	d.id_count, d.rule_count, d.has_clips, d.has_patterns, d.color, d.fonts, d.scale = 0, 0, false, false, 0xFF000000, {}, 1
	if xml.begins(text, "\xEF\xBB\xBF") {
		d.text = text[3:]
	}
	s := xml.Scanner{text = d.text}
	none := false
	d.has_filters = xml.end_find(d.text, 0, "filter", &none) > 0
	d.has_shapes = shapes_named(d.text)
	d.has_clips = d.has_shapes
	root: xml.Token
	for {
		d.root = s.at
		t := xml.token_next(&s) or_break
		if t.kind == .Text && strings.trim_controls(t.text) == "" {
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
	defines_read(d, &s)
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
	d.loose = {width = !has_width, height = !has_height}
	if has_box {
		d.loose.ratio = f32(box[2] / box[3])
	} else if has_width && has_height {
		d.loose.ratio = f32(width / height)
	}
	d.is_flat = !has_box && box_is_flat(attributes)
	d.width, d.height = clamp(width, 1, SIDE_NATURAL), clamp(height, 1, SIDE_NATURAL)
	d.box = box if has_box else {0, 0, d.width, d.height}
	d.fit = fit_read(attributes)
}

// The part of its own coordinates that a picture of this size shows. Without a `viewBox`, a side that it leaves open is as long as the
// picture is. https://www.w3.org/TR/css-images-3/#default-sizing
@(private)
box_seen :: proc "contextless" (d: ^Drawing, width, height: f64) -> [4]f64 {
	l := d.loose
	switch {
	case l.ratio > 0 || width <= 0 || height <= 0: return d.box
	case !l.width:    return {0, 0, d.width, d.width * height / width}
	case !l.height:   return {0, 0, d.height * width / height, d.height}
	case d.scale > 0: return {0, 0, width / d.scale, height / d.scale}
	}
	return d.box
}

// How much may be done for one picture
work_most :: proc "contextless" (width, height: int) -> int {
	return WORK_LEAST + WORK_LAYERS * width * height
}

// The memory that `render` takes for a surface of this size
render_bytes :: proc "contextless" (d: ^Drawing, width, height: int) -> int {
	return room_bytes(side_of(d, width), side_of(d, height), POINTS_MOST, EDGES_MOST, clip_bytes(d, width, height)) + tile_bytes(d) + shapes_bytes(d) + pool_bytes(d, width, height) + 16
}

// The layers of filters can be larger than the picture.
@(private = "file")
side_of :: proc "contextless" (d: ^Drawing, side: int) -> int {
	return max(side, LAYER_SIDE) if d.has_filters else side
}

@(private)
room_bytes :: proc "contextless" (width, height, points, edges, masks: int) -> int {
	return size_of(Render) + (points + CLIP_POINTS) * (size_of([2]f64) + size_of(draw.Path_Op)) + draw.raster_bytes(width, height, edges) + masks + 8 * 16
}

// What it takes to draw something of this size, or nil if there is not enough memory
@(private)
room_open :: proc "contextless" (a: ^dsa.Arena, d: ^Drawing, width, height, points, edges, masks: int) -> ^Render {
	r := (^Render)(raw_data(dsa.arena_push(a, size_of(Render), 16)))
	place := dsa.arena_reserve(a, points * size_of([2]f64), 16)
	ops := dsa.arena_reserve(a, points * size_of(draw.Path_Op), 16)
	room := dsa.arena_reserve(a, draw.raster_bytes(width, height, edges), 16)
	corners := dsa.arena_reserve(a, CLIP_POINTS * size_of([2]f64), 16)
	steps := dsa.arena_reserve(a, CLIP_POINTS * size_of(draw.Path_Op), 16)
	if r == nil || place == nil || ops == nil || room == nil || corners == nil || steps == nil || !draw.raster_open(&r.raster, room, width, height, edges) {
		return nil
	}
	r.masks = dsa.arena_reserve(a, masks, 1)
	r.path = draw.path_open(([^]draw.Path_Op)(raw_data(ops))[:points], ([^][2]f64)(raw_data(place))[:points])
	r.outline = draw.path_open(([^]draw.Path_Op)(raw_data(steps))[:CLIP_POINTS], ([^][2]f64)(raw_data(corners))[:CLIP_POINTS])
	r.d = d
	return r
}

// What counts as long as no element says something else
@(private)
state_first :: proc "contextless" (d: ^Drawing, m: draw.Mat2D, area: draw.Rect, masks: []u8) -> State {
	return {
		m = m,
		clip = draw.clip_open(area, masks),
		fill = {kind = .Color, color = 0xFF000000},
		color = d.color,
		fill_opacity = 1,
		stroke_opacity = 1,
		opacity = 1,
		line = {width = 1, miter = 4},
		letter = 16,
		family = .Serif,
	}
}

/*
Draws rows of a picture that can be seen through into `black`, not premultiplied, as 0xAARRGGBB. `white` is as large. It
is drawn on black and on white: where they differ is what can be seen through.
*/
render_through :: proc "contextless" (d: ^Drawing, black, white: []u32, width, height: int, memory: []u8, top: int, work: ^int, check: Check = nil, user_ptr: rawptr = nil) -> (error: Error) {
	for i in 0 ..< len(black) {
		black[i], white[i] = 0, 0xFFFFFF
	}
	for one in ([2][]u32{black, white}) {
		if found := render(d, draw.surface(raw_data(one), width, width, len(black) / width), width, height, memory, top, check = check, user_ptr = user_ptr, work = work); found != .None {
			error = found
		}
	}
	through_join(black, white)
	return
}

// Leaves in `black` what was drawn on both.
@(private)
through_join :: proc "contextless" (black, white: []u32) {
	for &pixel, i in black {
		// The largest of three, as each of them is rounded
		alpha := 255
		for shift := uint(0); shift < 24; shift += 8 {
			alpha = min(alpha, 255 - clamp(int(white[i] >> shift & 0xFF) - int(pixel >> shift & 0xFF), 0, 255))
		}
		mixed := u32(alpha) << 24
		for shift := uint(0); shift < 24 && alpha > 0; shift += 8 {
			mixed |= u32(min((int(pixel >> shift & 0xFF) * 255 + alpha / 2) / alpha, 255)) << shift
		}
		pixel = mixed
	}
}

@(private)
clip_bytes :: proc "contextless" (d: ^Drawing, width, height: int) -> int {
	return CLIPS_MOST * width * height if d.has_clips else 0
}

/*
Draws all of it over what is there, into a view of `width` x `height` pixels, of which the surface has the rows from
`top` on. With `cover` nothing of the view stays empty, and what is left over at two sides is cut off, whatever the
drawing says about that. `check` is called now and then meanwhile. If a picture is drawn in parts, `work` is what is
left for all of them.
*/
render :: proc "contextless" (d: ^Drawing, to: draw.Surface, width, height: int, memory: []u8, top := 0, cover := false, check: Check = nil, user_ptr: rawptr = nil, work: ^int = nil) -> Error {
	if to.width < 1 || to.height < 1 || d.is_flat {
		return .None
	}
	a := dsa.Arena{memory = memory}
	r := room_open(&a, d, side_of(d, to.width), side_of(d, to.height), POINTS_MOST, EDGES_MOST, clip_bytes(d, to.width, to.height))
	if r == nil || d.has_shapes && !shapes_open(r, &a) || d.has_patterns && !tile_open(r, &a) {
		return .No_Memory
	}
	r.pool.memory = dsa.arena_reserve(&a, pool_bytes(d, to.width, to.height), 16)
	r.to, r.check, r.user_ptr = to, check, user_ptr
	r.work = work^ if work != nil else work_most(width, height)
	r.asked = r.work - WORK_CHECK
	defer if work != nil {
		work^ = r.work
	}
	fit := d.fit
	if cover {
		fit.slice, fit.stretch = true, false
	}
	box := d.box if cover else box_seen(d, f64(width), f64(height))
	r.states[0] = state_first(d, draw.mat2d_concat(fit_matrix(box, f64(width), f64(height), fit), draw.mat2d_translate(0, -f64(top))), to.clip, r.masks)
	r.view, r.states[0].view = box.zw, box.zw
	tree_draw(r, 0, 1, 0, nil)
	return .Too_Complex if r.is_cut || r.work <= 0 else .None
}

// Draws the element that begins at `at`, as a child of that whose state is one level up.
@(private)
tree_draw :: proc "contextless" (r: ^Render, at, base, uses: int, used: ^Used, bare: ^Bare = nil) {
	s := xml.Scanner{text = r.d.text, at = at}
	level := base
	for {
		first := s.at
		t := xml.token_next(&s) or_break
		// The same can be asked for again and again, also as a pattern. And a picture can be drawn in many parts, each of
		// which reads all of the text.
		charge(r, (USE_WORK if uses > 0 || used != nil else 0) + s.at - first)
		if r.work <= 0 {
			return
		}
		switch t.kind {
		case .Text:
			if level > base && level <= LEVELS_MOST && r.states[level - 1].in_text {
				text_draw(r, &r.states[level - 1], t.text, t.is_raw)
			}
			continue
		case .Close:
			level -= 1
			if level <= base {
				return
			}
			continue
		case .Open:
		}
		if r.until == first + 1 && r.depth == uses {
			r.is_done = true
			return
		}
		if level >= LEVELS_MOST {
			r.is_cut = true
		} else {
			if t.name == "text" && !r.text.is_measuring && !r.states[level - 1].in_text && !r.states[level - 1].is_out {
				text_measure(r, first, level, uses)
			}
			r.states[level] = r.states[level - 1]
			element_draw(r, level, &t, used if level == base else nil, uses, first, bare if level == base else nil)
		}
		if r.work <= 0 || r.is_done {
			return
		}
		level += 0 if t.is_empty else 1
		if level == base {
			return
		}
	}
}

// Adds what a basic shape looks like to a path. False if it is none.
@(private = "file")
shape_add :: proc "contextless" (r: ^Render, p: ^draw.Path, t: ^xml.Token) -> bool {
	a := t.attributes
	switch t.name {
	case "path":
		text, _ := xml.attribute(a, "d")
		path_read(p, text)
	case "rect": rect_add(r, p, a)
	case "circle":
		radius := length_of(r, a, "r", .Both)
		ellipse_add(p, length_of(r, a, "cx", .Across), length_of(r, a, "cy", .Down), radius, radius)
	case "ellipse":
		rx, has_x := length_auto(r, a, "rx", .Across)
		ry, has_y := length_auto(r, a, "ry", .Down)
		ellipse_add(p, length_of(r, a, "cx", .Across), length_of(r, a, "cy", .Down), rx if has_x else ry, ry if has_y else rx)
	case "line":
		draw.move_to(p, length_of(r, a, "x1", .Across), length_of(r, a, "y1", .Down))
		draw.line_to(p, length_of(r, a, "x2", .Across), length_of(r, a, "y2", .Down))
	case "polyline", "polygon":
		text, _ := xml.attribute(a, "points")
		if points_add(p, text) && t.name == "polygon" {
			draw.path_close(p)
		}
	case: return false
	}
	return true
}

@(private = "file")
element_draw :: proc "contextless" (r: ^Render, level: int, t: ^xml.Token, used: ^Used, uses, at: int, bare: ^Bare) {
	s := &r.states[level]
	if s.is_out {
		return
	}
	r.view = s.view
	if uses == 0 {
		s.element = at
	}
	is_group, is_view, is_text := false, false, false
	switch t.name {
	case "g", "a", "switch":     is_group = true
	case "svg":                  is_view = true
	case "symbol":               is_view = used != nil // https://www.w3.org/TR/SVG2/struct.html#SymbolElement
	case "pattern":              is_group = used != nil && used.is_pattern
	case "text":                 is_text = !s.in_text
	case "tspan":                is_text = s.in_text
	case "use", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon":
	case: // <defs> and all that is not known. https://www.w3.org/TR/SVG2/struct.html#DefsElement
		s.is_out = true
		return
	}
	known := is_group || is_view || is_text
	if !known && (s.in_text || t.name == "symbol" || t.name == "pattern" || t.name == "text" || t.name == "tspan") {
		s.is_out = true
		return
	}
	s.clip_id, s.clip_shape, s.overflows, s.filter, s.is_isolated, s.moves = "", "", false, "", false, {}
	looks_read(r, s, t)
	if s.is_out {
		return
	}
	if bare == nil && !r.text.is_measuring {
		moves_apply(r, s, t, level, at, uses, used)
	}
	if bare != nil {
		s.m, s.clip, s.opacity, s.clip_id, s.clip_shape, s.group = bare.m, bare.clip, 1, "", "", {}
	} else if s.filter != "" && !s.in_text && !r.text.is_measuring && !r.sizing.is_on && !r.pick.is_on && t.name != "pattern" {
		if filter_draw(r, level, at, uses, used) {
			s.is_out = true
			return
		}
	}
	if s.is_isolated && used == nil {
		s.group = {at, level, uses} if bare == nil else {}
	}
	a, p := t.attributes, &r.path
	if known || t.name == "use" {
		if s.clip_shape != "" && !r.text.is_measuring {
			part_cut(r, s, t, level, at, uses, used)
		}
	}
	switch {
	case r.text.is_measuring:
		if is_text {
			text_begin(r, s, t)
		}
	case is_group: clip_apply(r, s, nil)
	case is_view:
		clip_apply(r, s, nil)
		if at != r.d.root || used != nil {
			view_enter(r, s, a, used)
		}
	case is_text:
		clip_apply(r, s, nil)
		text_begin(r, s, t)
	case t.name == "use": // https://www.w3.org/TR/SVG2/struct.html#UseElement
		clip_apply(r, s, nil)
		if uses == USES_MOST {
			r.is_cut = true
			return
		}
		one := id_find(r, link_of(a))
		if one == nil {
			return
		}
		s.m = draw.mat2d_concat(draw.mat2d_translate(length_of(r, a, "x", .Across), length_of(r, a, "y", .Down)), s.m)
		size: Used
		size.width, size.has_width = length_auto(r, a, "width", .Across)
		size.height, size.has_height = length_auto(r, a, "height", .Down)
		tree_draw(r, one.at, level + 1, uses + 1, &size)
	case:
		draw.path_clear(p)
		shape_add(r, p, t)
		if p.error != .None {
			r.is_cut = true
		}
		if s.is_hidden && !r.sizing.is_on && !r.pick.is_on || p.op_count == 0 { // its box counts for a filter all the same
			return
		}
		clip_apply(r, s, p)
		if s.clip_shape != "" {
			box := path_box(p)
			reach := s.line.width / 2 if s.stroke.kind != .None else 0
			shape_cut(r, s, box, {box[0] - reach, box[1] - reach, box[2] + 2 * reach, box[3] + 2 * reach})
		}
		shape_paint(r, s)
	}
}

// The id that href="#id" names. https://www.w3.org/TR/SVG2/linking.html#XLinkRefAttrs
@(private)
link_of :: proc "contextless" (attributes: string) -> string {
	link, ok := xml.attribute(attributes, "href")
	if !ok {
		link, _ = xml.attribute(attributes, "xlink:href")
	}
	return link[1:] if xml.begins(link, "#") else ""
}

// An <svg> in another one, or a <symbol>: https://www.w3.org/TR/SVG2/coords.html#EstablishingANewSVGViewport. What is
// outside of its view is cut off, unless it says so itself. https://www.w3.org/TR/SVG2/render.html#OverflowAndClipProperties
@(private = "file")
view_enter :: proc "contextless" (r: ^Render, s: ^State, a: string, used: ^Used) {
	x, y := length_of(r, a, "x", .Across), length_of(r, a, "y", .Down)
	width, height := length_of(r, a, "width", .Across, r.view.x), length_of(r, a, "height", .Down, r.view.y)
	if used != nil {
		width = used.width if used.has_width else width
		height = used.height if used.has_height else height
	}
	if !(width > 0 && height > 0) {
		s.is_out = true
		return
	}
	inner := draw.mat2d_translate(x, y)
	if !s.overflows && (!s.is_hidden || r.pick.is_on) && !r.sizing.is_on {
		p, port := &r.outline, draw.mat2d_concat(inner, s.m)
		draw.path_clear(p)
		draw.path_rect(p, 0, 0, width, height)
		if port.b == 0 && port.c == 0 { // all pixels that it touches, as it has a soft edge itself
			bounds, _ := draw.path_bounds(p, port)
			draw.clip_rect(&s.clip, bounds)
		} else { // without room for a mask, it is the rectangle around
			draw.clip_path(&r.raster, &s.clip, p, port, .Non_Zero)
			charge(r, r.raster.work + s.clip.rect.w * s.clip.rect.h)
		}
	}
	if box, ok := box_read(a); ok {
		inner = draw.mat2d_concat(fit_matrix(box, max(width, 0), max(height, 0), fit_read(a)), inner)
		width, height = box[2], box[3]
	}
	s.view = {width, height}
	s.m = draw.mat2d_concat(inner, s.m)
}

/*
Leaves only what the <clipPath> has inside that the element names. All shapes in it count as one path, which is not
quite that: where two that run in opposite ways lie over each other, there is a hole. `shape` is that of the element, if
it has one: the parts of a box can be of that. A <mask> of one shape, as programs write icons, is taken for a clip too.
https://www.w3.org/TR/css-masking-1/#ClipPathElement https://www.w3.org/TR/css-masking-1/#element-attrdef-clippath-clippathunits
https://www.w3.org/TR/css-masking-1/#MaskElement
*/
@(private)
clip_apply :: proc "contextless" (r: ^Render, s: ^State, shape: ^draw.Path, depth := 0) {
	one := id_find(r, s.clip_id)
	if one == nil || s.is_hidden || r.sizing.is_on || r.clips {
		return
	}
	scanner := xml.Scanner{text = r.d.text, at = one.at}
	root, _ := xml.token_next(&scanner)
	is_mask := root.name == "mask"
	if root.name != "clipPath" && !is_mask {
		return
	}
	charge(r, scanner.at - one.at) // for each element that is cut by it, like all below
	shapes := 0
	m := draw.MAT2D_ONE
	if text, ok := xml.attribute(root.attributes, "transform"); ok {
		m = transform_read(text)
	}
	if units, _ := xml.attribute(root.attributes, "maskContentUnits" if is_mask else "clipPathUnits"); units == "objectBoundingBox" {
		if shape == nil {
			return
		}
		box := path_box(shape)
		m = draw.mat2d_concat({box[2], 0, 0, box[3], box[0], box[1]}, m) // its own transform is in the units around it
	}
	p := &r.outline
	draw.path_clear(p)
	rule := draw.Rule.Non_Zero
	level := 0 if root.is_empty else 1
	for level > 0 {
		first_byte := scanner.at
		t := xml.token_next(&scanner) or_break
		charge(r, USE_WORK + scanner.at - first_byte)
		#partial switch t.kind {
		case .Close: level -= 1
		case .Open:
			first := p.point_count
			own, is_seen := child_move(r, s, &t, first_byte)
			if !is_seen {
				level += 0 if t.is_empty else 1
				continue
			}
			if word, _ := xml.attribute(t.attributes, "fill-rule" if is_mask else "clip-rule"); word == "evenodd" {
				rule = .Even_Odd
			}
			if t.name == "use" {
				if other := id_find(r, link_of(t.attributes)); other != nil {
					at := xml.Scanner{text = r.d.text, at = other.at}
					own = draw.mat2d_concat(draw.mat2d_translate(length_of(r, t.attributes, "x", .Across), length_of(r, t.attributes, "y", .Down)), own)
					if target, ok := xml.token_next(&at); ok {
						charge(r, at.at - other.at)
						if inner, is_there := child_move(r, s, &target, other.at); is_there {
							own = draw.mat2d_concat(inner, own)
							shape_add(r, p, &target)
						}
					}
				}
			} else if t.name == "text" {
				text_clip(r, s, &root, first_byte)
			} else {
				shape_add(r, p, &t)
			}
			for &q in p.points[first:p.point_count] {
				q = draw.mat2d_point(own, q)
			}
			shapes += int(p.point_count > first)
			level += 0 if t.is_empty else 1
		}
		if r.work <= 0 {
			return
		}
	}
	if is_mask && shapes != 1 {
		return
	}
	if p.op_count == 0 {
		s.clip.rect = {}
		return
	}
	if draw.clip_path(&r.raster, &s.clip, p, draw.mat2d_concat(m, s.m), rule) != .None {
		r.is_cut = true
	}
	charge(r, r.raster.work + s.clip.rect.w * s.clip.rect.h)
	if more := url_id(strings.trim_controls(clip_named(&root))); more != "" && depth < CLIPS_MOST { // what is left is cut by that too
		own := s.clip_id
		s.clip_id = more
		clip_apply(r, s, shape, depth + 1)
		s.clip_id = own
	}
}

// What a <clipPath> says of its own clip
@(private = "file")
clip_named :: proc "contextless" (root: ^xml.Token) -> string {
	style, _ := xml.attribute(root.attributes, "style")
	for style != "" {
		one := part_take(&style, ';')
		if strings.trim_controls(part_take(&one, ':')) == "clip-path" {
			return part_take(&one, '!')
		}
	}
	text, _ := xml.attribute(root.attributes, "clip-path")
	return text
}

// How a shape in a <clipPath> is moved by its own `transform`, and whether it is there at all
@(private = "file")
child_move :: proc "contextless" (r: ^Render, s: ^State, t: ^xml.Token, at: int) -> (m: draw.Mat2D, ok: bool) {
	base := LEVELS_MOST - CLIP_LEVELS
	above, top := &r.states[base - 1], &r.states[base]
	if uintptr(s) >= uintptr(above) {
		r.is_cut = true
		return
	}
	above^ = state_first(r.d, draw.MAT2D_ONE, s.clip.rect, nil)
	above.view = s.view
	top^ = above^
	looks_read(r, top, t)
	if top.is_out || top.is_hidden {
		return
	}
	if top.moves.list != "" || top.moves.single != "" || top.moves.offset != "" {
		// Its box is found with r.path, where the shape is that is cut
		p, shape := &r.outline, r.path
		r.path = draw.path_open(p.ops[CLIP_POINTS - CLIP_LETTER:], p.points[CLIP_POINTS - CLIP_LETTER:])
		moves_apply(r, top, t, base, at, 0, nil)
		r.path = shape
	}
	return top.m, true
}

// Adds the letters of a <text> in a <clipPath> to the clip: all of them, whatever their paint is.
// https://www.w3.org/TR/css-masking-1/#ClipPathElement
@(private = "file")
text_clip :: proc "contextless" (r: ^Render, s: ^State, root: ^xml.Token, at: int) {
	base := LEVELS_MOST - CLIP_LEVELS
	top := &r.states[base - 1] // what is in a clip looks like that says, and not like what is cut by it
	if uintptr(s) >= uintptr(top) {
		r.is_cut = true
		return
	}
	top^ = state_first(r.d, draw.MAT2D_ONE, s.clip.rect, nil)
	top.view = s.view
	looks_read(r, top, root)
	// One letter at a time is at the end of the room for the clip
	p, shape := &r.outline, r.path
	r.path = draw.path_open(p.ops[CLIP_POINTS - CLIP_LETTER:], p.points[CLIP_POINTS - CLIP_LETTER:])
	r.text_kept = r.text
	r.clips = true
	bare := Bare{m = draw.MAT2D_ONE, clip = top.clip}
	tree_draw(r, at, base, 0, nil, &bare)
	r.clips = false
	r.text, r.path = r.text_kept, shape
}

// Puts the letter in r.path behind the others
@(private = "file")
letter_clip :: proc "contextless" (r: ^Render, m: draw.Mat2D) {
	p, letter := &r.outline, &r.path
	if letter.error != .None || max(p.point_count + letter.point_count, p.op_count + letter.op_count) > CLIP_POINTS - CLIP_LETTER {
		r.is_cut = true
		return
	}
	copy(p.ops[p.op_count:], letter.ops[:letter.op_count])
	for q, i in letter.points[:letter.point_count] {
		p.points[p.point_count + i] = draw.mat2d_point(m, q)
	}
	p.op_count += letter.op_count
	p.point_count += letter.point_count
}

// -- Looks --

// https://www.w3.org/TR/SVG2/styling.html#PresentationAttributes, and style="", which counts more
@(private = "file")
looks_read :: proc "contextless" (r: ^Render, s: ^State, t: ^xml.Token) {
	opacity := f64(1)
	style := ""
	at := 0
	name, class := "", ""
	for key, value in xml.attribute_next(t.attributes, &at) {
		switch key {
		case "style": style = value
		case "id":    name = value
		case "class": class = value
		case:         look_set(r, s, key, strings.trim_controls(value), &opacity)
		}
	}
	if r.d.rule_count > 0 {
		charge(r, r.d.rule_count * (8 + len(class) + len(name)))
		for &rule in r.d.rules[:r.d.rule_count] {
			if r.work > 0 && rule_fits(&rule, t.name, name, class) {
				charge(r, len(rule.list))
				list_set(r, s, rule.list, &opacity)
			}
		}
	}
	list_set(r, s, style, &opacity)
	s.opacity *= opacity
}

@(private = "file")
list_set :: proc "contextless" (r: ^Render, s: ^State, list: string, opacity: ^f64) {
	list := list
	for list != "" {
		one := part_take(&list, ';')
		key := strings.trim_controls(part_take(&one, ':'))
		value := strings.trim_controls(part_take(&one, '!'))
		look_set(r, s, SHEET_TRANSFORM if key == "transform" else key, value, opacity)
	}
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
	case "pointer-events":    pointer_read(&s.pointer, value)
	case "filter":            s.filter = value if value != "none" else ""
	case "isolation":         s.is_isolated |= value == "isolate"
	case "enable-background": s.is_isolated |= value == "new" // https://www.w3.org/TR/SVG11/filters.html#EnableBackgroundProperty
	case "clip-path":
		s.clip_id = url_id(value)
		s.clip_shape = value if s.clip_id == "" && !same(value, "none") && !xml.begins(value, "url(") else ""
	case "mask": s.clip_id = url_id(value) if s.clip_id == "" else s.clip_id
	case "font-size":
		if v, ok := length_read(value, s.letter); ok && v.number >= 0 {
			s.letter = v.number / 100 * s.letter if v.is_part else v.number
		}
	case "font-family": s.family = family_find(value)
	case "font":        font_read(s, value)
	case "font-weight": s.is_bold = is_bold(value) || value == "inherit" && s.is_bold
	case "font-style":  s.leans = value == "italic" || value == "oblique" || value == "inherit" && s.leans
	case "letter-spacing":
		if v, ok := length_read(value, s.letter); ok && !v.is_part || value == "normal" {
			s.gap = v.number
		}
	case "baseline-shift": baseline_shift(s, value)
	case "overflow":       s.overflows = value == "visible" || value == "auto"
	case "text-anchor": // https://www.w3.org/TR/SVG2/text.html#TextAnchoringProperties
		switch value {
		case "start":  s.anchor = 0
		case "middle": s.anchor = 0.5
		case "end":    s.anchor = 1
		}
	case "dominant-baseline", "alignment-baseline": s.drop = baseline_find(value)
	case "display":   s.is_out ||= value == "none"
	case "transform":        s.moves.list, s.moves.kind = value, .Attribute
	case SHEET_TRANSFORM:
		if _, ok := transform_read(value, true); ok {
			s.moves.list, s.moves.kind = value, .Sheet
		}
	case PAGE_TRANSFORM:     s.moves.list, s.moves.kind = value, .Page
	case PAGE_SINGLE:        s.moves.single = value
	case PAGE_OFFSET:        s.moves.offset = value
	case "transform-origin": s.moves.origin = value
	case "transform-box":    s.moves.box = value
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
	case value == "none":             ink^ = {}
	case same(value, "transparent"):  ink^ = {kind = .Color} // it is there for a pointer
	case same(value, "currentcolor"): ink^ = {kind = .Current}
	case xml.begins(value, "url("):
		rest := value[4:]
		part_take(&rest, ')')
		next := Ink{kind = .Gradient, id = url_id(value)}
		other: Ink
		if rest = strings.trim_controls(rest); rest != "" && !xml.begins(rest, "url(") {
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

// The id in url(#id), or nothing
@(private)
url_id :: proc "contextless" (value: string) -> string {
	if !xml.begins(value, "url(") {
		return ""
	}
	rest := value[4:]
	id := strings.trim_controls(part_take(&rest, ')'))
	if len(id) >= 2 && (id[0] == '"' || id[0] == '\'') && id[len(id) - 1] == id[0] {
		id = id[1:len(id) - 1]
	}
	return id[1:] if xml.begins(id, "#") else ""
}

// A number from 0 to 1, or a percentage
@(private)
part_read :: proc "contextless" (part: ^f64, value: string) {
	if v, ok := length_read(value); ok {
		part^ = clamp(v.number / 100 if v.is_part else v.number, 0, 1)
	}
}

// -- Painting: https://www.w3.org/TR/SVG2/render.html#PaintingShapesAndText --

@(private)
shape_paint :: proc "contextless" (r: ^Render, s: ^State) {
	if r.sizing.is_on {
		sizing_add(r, s)
		return
	}
	if r.clips {
		letter_clip(r, s.m)
		return
	}
	if r.pick.is_on {
		shape_pick(r, s)
		return
	}
	bounds, seen := draw.path_bounds(&r.path, s.m)
	if s.fill.kind != .None && seen {
		if paint, ok := paint_make(r, s, &s.fill, s.fill_opacity, bounds); ok {
			shape_fill(r, s.clip, s, &paint)
		}
	}
	if s.stroke.kind == .None || s.line.width <= 0 {
		return
	}
	line := s.line
	line.dash = s.dashes[:s.dash_count]
	reach := stroke_reach(s) + 2
	if reach < 1e6 {
		grow := int(reach)
		bounds = {bounds.x - grow, bounds.y - grow, bounds.w + 2 * grow, bounds.h + 2 * grow}
	} else {
		bounds = s.clip.rect
	}
	if paint, ok := paint_make(r, s, &s.stroke, s.stroke_opacity, bounds); ok {
		if draw.path_stroke(&r.raster, r.to, &s.clip, &r.path, s.m, &line, &paint) == .Too_Complex {
			r.is_cut = true
		}
		charge(r, r.raster.work)
	}
}

// How far a stroke is at most from its line, in pixels
@(private)
stroke_reach :: proc "contextless" (s: ^State) -> f64 {
	return s.line.width * draw.mat2d_size(s.m) * max(s.line.miter if s.line.join == .Miter else 1, 2)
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
	area := draw.intersect(bounds, s.clip.rect)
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
		is_tile := state == .Missing
		if is_tile {
			state = tile_make(r, s, ink.id)
		}
		switch state {
		case .Shade:
			if is_tile {
				charge(r, 4 * area.w * area.h)
				paint = {alpha = u8(part * 255 + 0.5), shade = tile_shade, user_ptr = &r.tile}
				return paint, paint.alpha > 0
			}
			charge(r, area.w * area.h * (1 + r.shade.count / 8))
			paint = {alpha = u8(part * 255 + 0.5), shade = draw.gradient_shade, user_ptr = &r.shade}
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
