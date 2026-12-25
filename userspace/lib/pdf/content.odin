#+vet !unused-procedures
package lib_pdf

import "base:intrinsics"
import "lib:draw"
import "lib:dsa"

/*
Goes through what a page draws, 7.8.2, and tells a device. There is one walk for whoever wants the text and for
whoever wants the picture, so that both have the same state, fonts and places.
*/

WINDOW_BYTES  :: 128 << 10 // of a stream at a time. No statement may be longer; our choice
OPERANDS_MOST :: 64 // the last ones count
STATES_MOST   :: 128 // our choice, for q
FORMS_MOST    :: 12 // our choice, one in the other

// What is told. Whatever is nil is not wanted, and then not worked out. All but `glyph` need `path`.
Device :: struct {
	user_ptr:  rawptr,
	glyph:     proc "contextless" (user_ptr: rawptr, g: ^Glyph),
	path:      ^draw.Path, // gets every path, in the coordinates of the state
	paint:     proc "contextless" (user_ptr: rawptr, w: ^Walk, is_filled, is_stroked: bool, rule: draw.Rule),
	clip:      proc "contextless" (user_ptr: rawptr, w: ^Walk, rule: draw.Rule),
	shading:   proc "contextless" (user_ptr: rawptr, w: ^Walk, shading: Value),
	picture:   proc "contextless" (user_ptr: rawptr, w: ^Walk, dict: Value, data: []u8), // `data` if it is in the page
	text_over: proc "contextless" (user_ptr: rawptr, w: ^Walk),
	mask:      proc "contextless" (user_ptr: rawptr, w: ^Walk, mask: Value), // 11.6.5.2
	// Around what a transparency group draws. The end only comes if the begin was true
	layer_begin: proc "contextless" (user_ptr: rawptr, w: ^Walk, s: ^State, l: ^Layer, group, resources: Value, box: []f64) -> bool,
	layer_end:   proc "contextless" (user_ptr: rawptr, l: ^Layer),
	stop:      proc "contextless" (user_ptr: rawptr) -> bool, // asked after some work each. True ends the walk
}

Glyph :: struct {
	font:    ^Font,
	walk:    ^Walk,
	state:   ^State,
	code:    u32, // as the string has it
	cid:     u32, // of a composite font
	letters: Letters,
	matrix_: Matrix, // from the glyph, where the size of the font is 1, to the page
	width:   f64, // there as well
}

// 8.4 and 9.3
State :: struct {
	ctm:        Matrix, // up to the page as it is shown
	font:       Value, // a reference, or the dictionary itself
	font_at:    Font_Handle,
	size:       f64,
	char_space: f64,
	word_space: f64,
	scale:      f64, // 1 is as it is
	leading:    f64,
	rise:       f64,
	mode:       int,
	fill:       Ink,
	stroke:     Ink,
	line_width: f64,
	cap, join:  int,
	miter:      f64,
	dash:       [DASHES_MOST]f64,
	dash_count: int,
	dash_phase: f64,
	blend:      Blend,
	group:      f64, // the alpha and the mode of the groups around. See form_walk
	group_mode: Blend,
	// These are of whoever draws
	clip:       draw.Clip,
	hard:       draw.Clip, // the same without the soft mask, if there is one
	is_soft:    bool,
}

DASHES_MOST :: 12 // our choice: numbers in a pattern

// What something is painted with. 8.6.8
Ink :: struct {
	space:   Value, // as the resources have it, and none for a device space
	color:   u32, // 0x00RRGGBB
	alpha:   f64, // 11.6.4.4
	pattern: Value, // or none
}

// 11.3.5. The ones that do not take each color for itself count as Normal
Blend :: enum u8 {
	Normal,
	Multiply,
	Screen,
	Overlay,
	Darken,
	Lighten,
	Color_Dodge,
	Color_Burn,
	Hard_Light,
	Soft_Light,
	Difference,
	Exclusion,
}

@(private)
Walk :: struct {
	d:           ^Document,
	page:        Page,
	device:      Device,
	states:      [STATES_MOST]State,
	depth:       int, // of states below the current one
	lost:        int, // that there was no room for
	text, line:  Matrix, // 9.4.1
	form_depth:  int,
	base:        Matrix, // of the page or form, where patterns begin. 8.7.2
	resources:   Value,
	is_stencil:  bool, // colors do not count: the glyph or pattern gets that of whoever uses it
	next_stop:   int, // the work that is left when `stop` is asked again
	clip_next:   bool, // the path becomes a clip once it is painted. 8.5.4
	clip_rule:   draw.Rule,
	space_of:    Value, // which one `space` is
	space:       Space,
}

@(private)
STOP_WORK :: 1 << 18 // our choice: about a millisecond

// Asks `stop` after some work. False if the walk has to end.
@(private)
walk_goes_on :: proc "contextless" (w: ^Walk) -> bool {
	if w.d.work < w.next_stop {
		w.next_stop = w.d.work - STOP_WORK
		if w.device.stop != nil && w.device.stop(w.device.user_ptr) {
			w.d.work = 0
		}
	}
	return w.d.work > 0
}

@(private)
state_new :: proc "contextless" (ctm: Matrix, clip: draw.Clip) -> State {
	return {ctm = ctm, scale = 1, line_width = 1, miter = 10, fill = {alpha = 1}, stroke = {alpha = 1}, group = 1, clip = clip}
}

// Everything on a page in the order it is drawn in. Coordinates are as for `page_size`, and then through `to`.
page_walk :: proc "contextless" (d: ^Document, page: int, device: Device, to := MATRIX_ONE, clip := draw.Clip{}, work := WORK_PAGE) -> Error {
	if page < 0 || page >= len(d.pages) {
		return .No_Page
	}
	work_begin(d, work)
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	w := (^Walk)(raw_data(dsa.arena_push(&d.arena, size_of(Walk), 16)))
	if w == nil {
		return .Too_Complex
	}
	p := &d.pages[page]
	w.d, w.device, w.page = d, device, p^
	w.text, w.line = MATRIX_ONE, MATRIX_ONE
	w.base = draw.mat2d_concat(page_matrix(p^), to)
	w.next_stop = work - STOP_WORK
	w.states[0] = state_new(w.base, clip)
	resources := hold(d, page_resources(d, p))
	contents := hold(d, get(d, object_load(d, p.object), "Contents"))
	content_walk(w, contents, resources)
	annotations_walk(w, p.object, clip)
	return .Too_Complex if d.work <= 0 else .None
}

// -- Statements --

@(private)
Reader :: struct {
	d:           ^Document,
	walk:        ^Walk,
	stream:      Stream,
	parts:       Value, // an array of streams, of which each goes on where the one before ends
	parts_at:    int,
	is_over:     bool,
	temp:        dsa.Temp_Arena, // what the current stream takes
	rest:        []u8, // of a piece that did not fit
	window:      []u8,
	used:        int,
	at:          int,
	fills:       int, // how often what is in the window has moved
	count:       int,
	operands:    [OPERANDS_MOST]Value,
}

// `contents` is a stream or an array of them. The reader is in the arena, and so is what it reads.
@(private)
reader_open :: proc "contextless" (w: ^Walk, contents: Value) -> ^Reader {
	d := w.d
	r := (^Reader)(raw_data(dsa.arena_reserve(&d.arena, size_of(Reader), 16)))
	if r == nil {
		return nil
	}
	window := dsa.arena_reserve(&d.arena, WINDOW_BYTES, 16)
	if window == nil {
		return nil
	}
	r.d, r.walk, r.window = d, w, window
	r.stream = {source = {read = nothing_next}}
	r.parts, r.parts_at, r.is_over, r.rest = {}, 0, false, nil
	r.used, r.at, r.count, r.fills = 0, 0, 0, 0
	r.temp = dsa.arena_temp_begin(&d.arena)
	if contents.kind == .Array {
		r.parts = contents
	} else {
		stream, ok := stream_open(d, contents)
		if !ok || stream.codec != .None {
			return nil
		}
		r.stream = stream
	}
	return r
}

// Moves what is left to the front and fills up the window.
@(private)
reader_fill :: proc "contextless" (r: ^Reader) {
	left := r.used - r.at
	r.fills += 1
	r.is_over ||= !walk_goes_on(r.walk) // there can be megabytes without any operator
	intrinsics.mem_copy(raw_data(r.window), raw_data(r.window[r.at:]), left)
	charge(r.d, left)
	r.at, r.used = 0, left
	for r.used < len(r.window) && !r.is_over {
		if len(r.rest) == 0 {
			r.rest = stream_next(r.d, &r.stream)
		}
		if len(r.rest) > 0 {
			n := copy(r.window[r.used:], r.rest)
			r.used += n
			r.rest = r.rest[n:]
			continue
		}
		dsa.arena_temp_end(r.temp)
		r.stream = {source = {read = nothing_next}}
		part, ok := item_get(r.d, r.parts, &r.parts_at)
		if !ok {
			r.is_over = true
			break
		}
		if stream, good := stream_open(r.d, part); good && stream.codec == .None {
			r.stream = stream
		}
		r.window[r.used] = '\n' // no word goes over the end of a stream
		r.used += 1
	}
}

// The next operator, with what stands in front of it in `operands`, valid until the next call.
@(private)
statement_next :: proc "contextless" (r: ^Reader) -> (operator: string, ok: bool) {
	again: for {
		r.count = 0
		at := r.at
		for {
			v, next, cut := value_read(r.window[:r.used], at)
			if cut && !r.is_over {
				if r.at == 0 && r.used == len(r.window) {
					r.at = r.used // longer than the window: it is lost
				}
				reader_fill(r)
				continue again
			}
			if !charge(r.d, next - at + 1) || v.kind == .None {
				return
			}
			at = next
			if v.kind == .Word {
				r.at = at
				return string(v.data), true
			}
			if r.count == len(r.operands) {
				copy(r.operands[:], r.operands[1:])
				r.count -= 1
			}
			r.operands[r.count] = v
			r.count += 1
		}
	}
}

/*
A picture that stands within the page, 8.9.7, from right behind BI. Both parts are in the window, valid until the next
statement. Not ok if it does not fit in there, which is much more than it may have.
*/
@(private)
picture_next :: proc "contextless" (r: ^Reader) -> (dict: Value, data: []u8, ok: bool) {
	if r.used - r.at < len(r.window) / 2 && !r.is_over {
		reader_fill(r)
	}
	fills, from := r.fills, r.at
	for {
		word := statement_next(r) or_return
		if word == "ID" {
			break
		}
	}
	least := 0 // bytes that must be there, as EI can also be among them
	if r.fills == fills {
		dict = {kind = .Dict, data = r.window[from:r.at - 2]}
		if get_either(r.d, dict, "Filter", "F").kind == .None {
			width, height := integer(get_either(r.d, dict, "Width", "W")), integer(get_either(r.d, dict, "Height", "H"))
			space := get_either(r.d, dict, "ColorSpace", "CS")
			colors := 3 if name_is(space, "RGB") || name_is(space, "DeviceRGB") else 4 if name_is(space, "CMYK") || name_is(space, "DeviceCMYK") else 1
			bits := integer(get_either(r.d, dict, "BitsPerComponent", "BPC"), 1)
			if width > 0 && width < 1 << 16 && height > 0 && height < 1 << 16 && bits > 0 && bits <= 16 {
				least = (width * colors * bits + 7) / 8 * height
			}
		}
	}
	from = r.at + 1
	picture_skip(r, least)
	if r.fills != fills || r.at - 2 < from {
		return
	}
	return dict, r.window[from:r.at - 2], true
}

// Behind the data of a picture, of which `least` bytes are sure to be there.
@(private)
picture_skip :: proc "contextless" (r: ^Reader, least: int) {
	r.at = min(r.at + 1 + least, r.used) // one blank
	for {
		for r.at + 4 <= r.used {
			i := bytes_find(r.window[:r.used], r.at, "EI")
			if i < 0 {
				charge(r.d, r.used - r.at)
				r.at = r.used - 3
				break
			}
			charge(r.d, i - r.at)
			if i + 2 == r.used && !r.is_over {
				r.at = max(i - 1, r.at)
				break
			}
			r.at = i + 2
			// Pictures have these two letters as well, so there have to be blanks, and then something like text.
			if i > 0 && is_blank(r.window[i - 1]) && (r.at == r.used || is_blank(r.window[r.at])) {
				is_text := true
				for c in r.window[r.at:min(r.at + 12, r.used)] {
					is_text &&= is_blank(c) && c != 0 || (c >= ' ' && c < 0x7F)
				}
				if is_text {
					return
				}
			}
		}
		if r.is_over {
			r.at = r.used
			return
		}
		r.at = min(r.at, r.used)
		reader_fill(r)
	}
}

@(private)
operand_number :: proc "contextless" (r: ^Reader, from_last: int) -> f64 {
	i := r.count - 1 - from_last
	return clamp(r.operands[i].number, -1e9, 1e9) if i >= 0 && is_number(r.operands[i]) else 0
}

@(private)
operand_matrix :: proc "contextless" (r: ^Reader) -> Matrix {
	return {
		operand_number(r, 5),
		operand_number(r, 4),
		operand_number(r, 3),
		operand_number(r, 2),
		operand_number(r, 1),
		operand_number(r, 0),
	}
}

@(private)
operand_last :: proc "contextless" (r: ^Reader) -> Value {
	return r.operands[r.count - 1] if r.count > 0 else {}
}

// -- The walk --

@(private)
content_walk :: proc "contextless" (w: ^Walk, contents, resources: Value) {
	d := w.d
	r := reader_open(w, contents)
	if r == nil {
		return
	}
	bottom := w.depth
	lost := w.lost
	outer := w.resources
	w.resources = resources
	defer w.resources = outer
	for operator in statement_next(r) {
		s := &w.states[w.depth]
		if !walk_goes_on(w) {
			break
		}
		if path_operator(w, r, s, operator) {
			continue
		}
		switch operator {
		case "q":
			if w.depth + 1 < len(w.states) {
				w.states[w.depth + 1] = s^
				w.depth += 1
			} else {
				w.lost += 1
			}
		case "Q":
			if w.lost > lost {
				w.lost -= 1
			} else if w.depth > bottom {
				w.depth -= 1
			}
		case "cm": s.ctm = draw.mat2d_concat(operand_matrix(r), s.ctm)
		case "gs":
			settings_take(w, s, get_named(d, get(d, resources, "ExtGState"), operand_last(r)))
		case "BI":
			dict, data, ok := picture_next(r)
			if ok && w.device.picture != nil {
				w.device.picture(w.device.user_ptr, w, dict, data)
			}
		case "Do":
			v := get_named(d, get(d, resources, "XObject"), operand_last(r))
			if v.kind != .Stream || !name_is(get(d, v, "Subtype"), "Image") {
				form_walk(w, v, resources)
			} else if w.device.picture != nil {
				temp := dsa.arena_temp_begin(&d.arena)
				w.device.picture(w.device.user_ptr, w, hold(d, v), nil)
				dsa.arena_temp_end(temp)
			}
		case "sh":
			if w.device.shading != nil {
				w.device.shading(w.device.user_ptr, w, find_named(d, get(d, resources, "Shading"), operand_last(r)))
			}
		case "d1": w.is_stencil = true // 9.6.5

		// 9.3
		case "Tc": s.char_space = operand_number(r, 0)
		case "Tw": s.word_space = operand_number(r, 0)
		case "Tz": s.scale = operand_number(r, 0) / 100
		case "TL": s.leading = operand_number(r, 0)
		case "Ts": s.rise = operand_number(r, 0)
		case "Tr": s.mode = int(operand_number(r, 0))
		case "Tf":
			if r.count >= 2 {
				font_set(s, find_named(d, get(d, resources, "Font"), r.operands[r.count - 2]), operand_number(r, 0))
			}

		// 9.4
		case "BT": w.text, w.line = MATRIX_ONE, MATRIX_ONE
		case "ET":
			if w.device.text_over != nil {
				w.device.text_over(w.device.user_ptr, w)
			}
		case "Td": line_move(w, operand_number(r, 1), operand_number(r, 0))
		case "TD":
			s.leading = -operand_number(r, 0)
			line_move(w, operand_number(r, 1), operand_number(r, 0))
		case "Tm":
			w.line = operand_matrix(r)
			w.text = w.line
		case "T*": line_move(w, 0, -s.leading)
		case "Tj": text_show(w, operand_last(r))
		case "'":
			line_move(w, 0, -s.leading)
			text_show(w, operand_last(r))
		case "\"":
			s.word_space, s.char_space = operand_number(r, 2), operand_number(r, 1)
			line_move(w, 0, -s.leading)
			text_show(w, operand_last(r))
		case "TJ":
			font := font_of(w, s)
			at := 0
			for v in item_next(d, operand_last(r), &at) {
				if is_number(v) {
					move := -clamp(v.number, -1e9, 1e9) / 1000 * s.size
					if font != nil && font.is_vertical {
						text_move(w, 0, move)
					} else {
						text_move(w, move * s.scale, 0)
					}
				} else {
					text_show(w, v)
				}
			}
		}
	}
	w.depth, w.lost = bottom, lost
}

// A key that comes from a content stream may have escapes, as the one in the dictionary.
@(private)
find_named :: proc "contextless" (d: ^Document, dict, name: Value) -> Value {
	buffer: [128]u8
	return find(d, dict, name_text(name, buffer[:])) if name.kind == .Name else {}
}

@(private)
get_named :: proc "contextless" (d: ^Document, dict, name: Value) -> Value {
	return resolve(d, find_named(d, dict, name))
}

// Whatever draws a path or says what it looks like. False if the operator is another one.
@(private)
path_operator :: proc "contextless" (w: ^Walk, r: ^Reader, s: ^State, operator: string) -> bool {
	p := w.device.path
	if p == nil {
		return false
	}
	n :: operand_number
	switch operator {
	// 8.5.2
	case "m": draw.move_to(p, n(r, 1), n(r, 0))
	case "l": draw.line_to(p, n(r, 1), n(r, 0))
	case "c": draw.cubic_to(p, n(r, 5), n(r, 4), n(r, 3), n(r, 2), n(r, 1), n(r, 0))
	case "v": draw.cubic_to(p, p.at.x, p.at.y, n(r, 3), n(r, 2), n(r, 1), n(r, 0))
	case "y": draw.cubic_to(p, n(r, 3), n(r, 2), n(r, 1), n(r, 0), n(r, 1), n(r, 0))
	case "h": draw.path_close(p)
	case "re": draw.path_rect(p, n(r, 3), n(r, 2), n(r, 1), n(r, 0))
	// 8.5.3
	case "S":      path_show(w, false, true, .Non_Zero)
	case "f", "F": path_show(w, true, false, .Non_Zero)
	case "f*":     path_show(w, true, false, .Even_Odd)
	case "B":      path_show(w, true, true, .Non_Zero)
	case "B*":     path_show(w, true, true, .Even_Odd)
	case "s":
		draw.path_close(p)
		path_show(w, false, true, .Non_Zero)
	case "b":
		draw.path_close(p)
		path_show(w, true, true, .Non_Zero)
	case "b*":
		draw.path_close(p)
		path_show(w, true, true, .Even_Odd)
	case "n":  path_show(w, false, false, .Non_Zero)
	case "W":  w.clip_next, w.clip_rule = true, .Non_Zero
	case "W*": w.clip_next, w.clip_rule = true, .Even_Odd
	// 8.4.3
	case "w": s.line_width = abs(n(r, 0))
	case "J": s.cap = clamp(int(n(r, 0)), 0, 2)
	case "j": s.join = clamp(int(n(r, 0)), 0, 2)
	case "M": s.miter = n(r, 0)
	case "d":
		if r.count >= 2 {
			dash_set(w.d, s, r.operands[r.count - 2], n(r, 0))
		}
	// 8.6.8
	case "g":          ink_set(w, &s.fill, "DeviceGray", r)
	case "G":          ink_set(w, &s.stroke, "DeviceGray", r)
	case "rg":         ink_set(w, &s.fill, "DeviceRGB", r)
	case "RG":         ink_set(w, &s.stroke, "DeviceRGB", r)
	case "k":          ink_set(w, &s.fill, "DeviceCMYK", r)
	case "K":          ink_set(w, &s.stroke, "DeviceCMYK", r)
	case "cs":         space_set(w, &s.fill, operand_last(r))
	case "CS":         space_set(w, &s.stroke, operand_last(r))
	case "sc", "scn":  ink_set(w, &s.fill, "", r)
	case "SC", "SCN":  ink_set(w, &s.stroke, "", r)
	case: return false
	}
	return true
}

@(private)
path_show :: proc "contextless" (w: ^Walk, is_filled, is_stroked: bool, rule: draw.Rule) {
	is_clip, clip_rule := w.clip_next, w.clip_rule
	w.clip_next = false // a pattern has paths of its own
	if is_filled || is_stroked {
		w.device.paint(w.device.user_ptr, w, is_filled, is_stroked, rule)
	}
	if is_clip {
		w.device.clip(w.device.user_ptr, w, clip_rule)
	}
	draw.path_clear(w.device.path)
}

@(private)
dash_set :: proc "contextless" (d: ^Document, s: ^State, list: Value, phase: f64) {
	s.dash_count = numbers_get(d, list, s.dash[:])
	s.dash_phase = phase
	sum := 0.0
	for &length in s.dash[:s.dash_count] {
		length = clamp(length, 0, 1e6)
		sum += length
	}
	if sum <= 0 {
		s.dash_count = 0
	}
}

// A name that is nothing in the resources is that of a device space.
@(private)
space_set :: proc "contextless" (w: ^Walk, ink: ^Ink, name: Value) {
	if w.is_stencil {
		return
	}
	ink.space = find_named(w.d, get(w.d, w.resources, "ColorSpace"), name)
	if ink.space.kind == .None {
		for known in ([4]string{"DeviceGray", "DeviceRGB", "DeviceCMYK", "Pattern"}) {
			if name_is(name, known) {
				ink.space = {kind = .Name, data = transmute([]u8)known}
			}
		}
	}
	ink.pattern = {}
	space_use(w, ink.space)
	first: Numbers // 8.6.3 to 8.6.6
	if w.space.kind == .Cmyk && w.space.tint.kind == .None {
		first[3] = 1
	} else if w.space.tint.kind != .None && !w.space.is_indexed {
		first = 1
	}
	ink_color(w, ink, first[:max(w.space.count, 1)])
}

@(private)
space_use :: proc "contextless" (w: ^Walk, v: Value) {
	of := &w.space_of
	if of.kind == v.kind && of.number == v.number && raw_data(of.data) == raw_data(v.data) && len(of.data) == len(v.data) && w.space.count > 0 {
		return
	}
	if !space_read(w.d, v, w.resources, &w.space) {
		w.space.kind, w.space.count, w.space.is_indexed, w.space.is_none, w.space.tint = .Gray, 1, false, false, {}
	}
	of^ = v
}

@(private)
ink_color :: proc "contextless" (w: ^Walk, ink: ^Ink, numbers: []f64) {
	temp := dsa.arena_temp_begin(&w.d.arena)
	fs := Functions{d = w.d}
	ink.color = space_color(&fs, &w.space, numbers)
	if w.space.is_none {
		ink.pattern = {kind = .Null}
	}
	dsa.arena_temp_end(temp)
}

// Without a name it is a color of the space that was set before.
@(private)
ink_set :: proc "contextless" (w: ^Walk, ink: ^Ink, space: string, r: ^Reader) {
	if w.is_stencil {
		return
	}
	numbers: Numbers
	count := 0
	for v in r.operands[:r.count] {
		if is_number(v) && count < len(numbers) {
			numbers[count] = clamp(v.number, -1e9, 1e9)
			count += 1
		}
	}
	if space != "" {
		ink.space = {kind = .Name, data = transmute([]u8)space}
	}
	ink.pattern = {}
	if name := operand_last(r); name.kind == .Name {
		ink.pattern = find_named(w.d, get(w.d, w.resources, "Pattern"), name)
		if ink.pattern.kind == .None {
			ink.pattern = {kind = .Null} // it is not there, so nothing can be seen
		}
		if count == 0 {
			return
		}
	}
	space_use(w, ink.space)
	ink_color(w, ink, numbers[:count])
}

// 8.4.5
@(private)
settings_take :: proc "contextless" (w: ^Walk, s: ^State, settings: Value) {
	d := w.d
	at := 0
	for key, given in entry_next(d, settings, &at) {
		v := resolve(d, given)
		buffer: [8]u8
		switch name_text(key, buffer[:]) {
		case "Font":
			i := 0
			reference, _ := item_next(d, v, &i)
			size, _ := item_get(d, v, &i)
			font_set(s, reference, size.number)
		case "LW": s.line_width = clamp(v.number, 0, 1e9)
		case "LC": s.cap = clamp(integer(v), 0, 2)
		case "LJ": s.join = clamp(integer(v), 0, 2)
		case "ML": s.miter = v.number
		case "D":
			i := 0
			list, _ := item_get(d, v, &i)
			phase, _ := item_get(d, v, &i)
			dash_set(d, s, list, phase.number)
		case "SMask":
			if w.device.mask != nil {
				w.device.mask(w.device.user_ptr, w, v)
			}
		case "ca": s.fill.alpha = clamp(v.number, 0, 1)
		case "CA": s.stroke.alpha = clamp(v.number, 0, 1)
		case "BM":
			i := 0
			if v.kind == .Array {
				v, _ = item_get(d, v, &i)
			}
			s.blend = .Normal
			for name, mode in BLEND_NAMES {
				if name_is(v, name) {
					s.blend = mode
				}
			}
		}
	}
}

@(rodata)
@(private)
BLEND_NAMES := [Blend]string {
	.Normal      = "Normal",
	.Multiply    = "Multiply",
	.Screen      = "Screen",
	.Overlay     = "Overlay",
	.Darken      = "Darken",
	.Lighten     = "Lighten",
	.Color_Dodge = "ColorDodge",
	.Color_Burn  = "ColorBurn",
	.Hard_Light  = "HardLight",
	.Soft_Light  = "SoftLight",
	.Difference  = "Difference",
	.Exclusion   = "Exclusion",
}

// 8.10
@(private)
form_walk :: proc "contextless" (w: ^Walk, v, resources: Value) {
	d := w.d
	if v.kind != .Stream || w.form_depth == FORMS_MOST {
		return
	}
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	form := hold(d, v)
	own := hold(d, get(d, form, "Resources"))
	if own.kind == .None {
		own = resources
	}
	state := w.states[w.depth]
	n: [6]f64
	if numbers_get(d, get(d, form, "Matrix"), n[:]) == 6 {
		state.ctm = draw.mat2d_concat({n[0], n[1], n[2], n[3], n[4], n[5]}, state.ctm)
	}
	has_box := numbers_get(d, get(d, form, "BBox"), n[:4]) == 4
	box := n[:4] if has_box else nil
	layer: Layer
	group := hold(d, get(d, form, "Group"))
	is_group := name_is(get(d, group, "S"), "Transparency")
	is_layer := is_group && w.device.layer_begin != nil && w.device.layer_begin(w.device.user_ptr, w, &state, &layer, group, own, box)
	if is_group && !is_layer {
		// 11.6.6: these begin anew in a group, and count for all of it. Here each part of it gets them.
		state.group *= state.fill.alpha
		if state.blend != .Normal {
			state.group_mode = state.blend
		}
		state.fill.alpha, state.stroke.alpha, state.blend = 1, 1, .Normal
		state.is_soft = false // the mask stays in the clip
	}
	base := w.base
	w.base = state.ctm
	inner_walk(w, &state, form, own, box, w.is_stencil)
	w.base = base
	if is_layer {
		w.device.layer_end(w.device.user_ptr, &layer)
	}
}

// Something that is drawn by a stream of its own, with a state of its own, and clipped to a box if there is one.
@(private)
inner_walk :: proc "contextless" (w: ^Walk, state: ^State, contents, resources: Value, box: []f64, is_stencil: bool) {
	if w.form_depth == FORMS_MOST || w.depth + 1 >= len(w.states) {
		return
	}
	text, line, was_stencil := w.text, w.line, w.is_stencil
	w.depth += 1
	w.states[w.depth] = state^
	w.form_depth += 1
	w.is_stencil = is_stencil
	if w.device.path != nil {
		draw.path_clear(w.device.path)
		w.clip_next = false
		if box != nil {
			draw.path_rect(w.device.path, box[0], box[1], box[2] - box[0], box[3] - box[1])
			w.device.clip(w.device.user_ptr, w, .Non_Zero)
			draw.path_clear(w.device.path)
		}
	}
	content_walk(w, contents, resources)
	w.form_depth -= 1
	w.depth -= 1
	w.text, w.line, w.is_stencil = text, line, was_stencil
	w.clip_next = false // one that nothing was painted for ends here
}

// What annotations look like, such as the fields of a form. 12.5.5
@(private)
annotations_walk :: proc "contextless" (w: ^Walk, page: u32, clip: draw.Clip) {
	d := w.d
	annotations := hold(d, get(d, object_load(d, page), "Annots"))
	base := w.base
	at := 0
	for v in item_get(d, annotations, &at) {
		if integer(get(d, v, "F")) & (1 << 1 | 1 << 5) != 0 || name_is(get(d, v, "Subtype"), "Popup") { // 12.5.3: hidden
			continue
		}
		temp := dsa.arena_temp_begin(&d.arena)
		defer dsa.arena_temp_end(temp)
		rectangle: [4]f64
		if numbers_get(d, get(d, v, "Rect"), rectangle[:]) != 4 {
			continue
		}
		look := get(d, get(d, v, "AP"), "N")
		if look.kind == .Dict {
			look = get_named(d, look, get(d, v, "AS"))
		}
		if look.kind != .Stream {
			continue
		}
		// Whatever the form has in its box goes into the rectangle.
		n: [6]f64
		m := MATRIX_ONE
		if numbers_get(d, get(d, look, "Matrix"), n[:]) == 6 {
			m = {n[0], n[1], n[2], n[3], n[4], n[5]}
		}
		if numbers_get(d, get(d, look, "BBox"), n[:4]) != 4 {
			continue
		}
		box := box_around(m, n[0], n[1], n[2], n[3])
		x, y := min(rectangle[0], rectangle[2]), min(rectangle[1], rectangle[3])
		width, height := abs(rectangle[2] - rectangle[0]), abs(rectangle[3] - rectangle[1])
		if box.x1 <= box.x0 || box.y1 <= box.y0 {
			continue
		}
		fit := Matrix{width / f64(box.x1 - box.x0), 0, 0, height / f64(box.y1 - box.y0), 0, 0}
		fit.e, fit.f = x - f64(box.x0) * fit.a, y - f64(box.y0) * fit.d
		w.states[0] = state_new(draw.mat2d_concat(fit, base), clip)
		form_walk(w, look, {})
	}
}

// -- Text --

@(private)
line_move :: proc "contextless" (w: ^Walk, x, y: f64) {
	w.line = draw.mat2d_concat({1, 0, 0, 1, x, y}, w.line)
	w.text = w.line
}

@(private)
text_move :: proc "contextless" (w: ^Walk, x, y: f64) {
	w.text.e += x * w.text.a + y * w.text.c
	w.text.f += x * w.text.b + y * w.text.d
}

@(private)
font_set :: proc "contextless" (s: ^State, font: Value, size: f64) {
	s.font, s.size, s.font_at = font, clamp(size, -1e6, 1e6), {}
}

// 9.4.4
@(private)
text_show :: proc "contextless" (w: ^Walk, text: Value) {
	s := &w.states[w.depth]
	if !is_text(text) {
		return
	}
	font := font_of(w, s)
	if font == nil {
		return
	}
	at := 0
	for {
		code, bytes := code_next(font, text, &at)
		if bytes == 0 {
			break
		}
		charge(w.d, 16)
		g := Glyph{font = font, walk = w, state = s, code = code}
		g.cid = cid_of(font, code) if font.is_composite else code
		g.width = width_of(font, g.cid)
		space := s.char_space + (s.word_space if code == ' ' && bytes == 1 else 0)
		to_text := Matrix{s.size * s.scale, 0, 0, s.size, 0, s.rise}
		if font.is_vertical { // the glyph hangs from the middle of its top. 9.7.4.3
			to_text.e -= g.width / 2 * s.size * s.scale
			to_text.f -= font.hang * s.size
		}
		if w.device.glyph != nil {
			g.matrix_ = draw.mat2d_concat(to_text, draw.mat2d_concat(w.text, s.ctm))
			g.letters = letters_of(font, code)
			w.device.glyph(w.device.user_ptr, &g)
			if font.is_type3 && w.device.path != nil && s.mode != 3 {
				type3_walk(w, s, &g)
				font = font_of(w, s) // it may have used others
				if font == nil {
					return
				}
			}
		}
		if font.is_vertical {
			text_move(w, 0, font.drop * s.size + space)
		} else {
			text_move(w, (g.width * s.size + space) * s.scale, 0)
		}
	}
}

// A glyph that is drawn like a page. 9.6.5
@(private)
type3_walk :: proc "contextless" (w: ^Walk, s: ^State, g: ^Glyph) {
	d := w.d
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	dict := hold(d, resolve(d, s.font))
	buffer: [128]u8
	name := difference_name(d, get(d, get(d, dict, "Encoding"), "Differences"), int(g.code), buffer[:])
	glyphs := hold(d, get(d, dict, "CharProcs"))
	look := get(d, glyphs, name)
	if name == "" { // then the encoding is one that has a name itself
		letter := g.font.letters[g.code & 0xFF]
		at := 0
		for key, v in entry_next(d, glyphs, &at) {
			if letter != 0 && glyph_letter(name_text(key, buffer[:]), -1) == letter {
				look = resolve(d, v)
				break
			}
		}
	}
	if look.kind != .Stream {
		return
	}
	look = hold(d, look)
	own := get(d, dict, "Resources")
	n: [6]f64
	if numbers_get(d, get(d, dict, "FontMatrix"), n[:]) != 6 {
		return
	}
	state := s^
	state.ctm = draw.mat2d_concat({n[0], n[1], n[2], n[3], n[4], n[5]}, g.matrix_)
	state.stroke = state.fill
	inner_walk(w, &state, look, hold(d, own) if own.kind != .None else w.resources, nil, w.is_stencil)
}

// The name that an encoding gives a code of its own. 9.6.6.1
@(private)
difference_name :: proc "contextless" (d: ^Document, differences: Value, wanted: int, buffer: []u8) -> string {
	at, code := 0, 0
	for v in item_get(d, differences, &at) {
		if v.kind == .Name {
			if code == wanted {
				return name_text(v, buffer)
			}
			code += 1
		} else {
			code = integer(v, 256)
		}
	}
	return ""
}
