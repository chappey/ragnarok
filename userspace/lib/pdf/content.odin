#+vet !unused-procedures
package lib_pdf

import "base:intrinsics"
import "lib:dsa"

/*
Goes through what a page draws, 7.8.2, and tells a device. There is one walk for whoever wants the text and for
whoever wants the picture, so that both have the same state, fonts and places.
*/

WINDOW_BYTES  :: 128 << 10 // of a stream at a time. No statement may be longer; our choice
OPERANDS_MOST :: 64 // the last ones count
STATES_MOST   :: 128 // our choice, for q
FORMS_MOST    :: 12 // our choice, one in the other

// What is told. Whatever is nil is not wanted, and then not worked out.
Device :: struct {
	user_ptr: rawptr,
	glyph:    proc "contextless" (user_ptr: rawptr, g: ^Glyph),
}

Glyph :: struct {
	font:    ^Font,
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
}

// Everything on a page in the order it is drawn in. Coordinates are as for `page_size`.
page_walk :: proc "contextless" (d: ^Document, page: int, device: Device) -> Error {
	if page < 0 || page >= len(d.pages) {
		return .No_Page
	}
	work_begin(d, WORK_PAGE)
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	w := (^Walk)(raw_data(dsa.arena_push(&d.arena, size_of(Walk), 16)))
	if w == nil {
		return .Too_Complex
	}
	p := &d.pages[page]
	w.d, w.device, w.page = d, device, p^
	w.text, w.line = MATRIX_ONE, MATRIX_ONE
	w.states[0] = {ctm = page_matrix(p^), scale = 1}
	resources := hold(d, page_resources(d, p))
	contents := hold(d, get(d, object_load(d, p.object), "Contents"))
	content_walk(w, contents, resources)
	annotations_walk(w, p.object)
	return .Too_Complex if d.work <= 0 else .None
}

// -- Statements --

@(private)
Reader :: struct {
	d:           ^Document,
	stream:      Stream,
	parts:       Value, // an array of streams, of which each goes on where the one before ends
	parts_at:    int,
	is_over:     bool,
	temp:        dsa.Temp_Arena, // what the current stream takes
	rest:        []u8, // of a piece that did not fit
	window:      []u8,
	used:        int,
	at:          int,
	count:       int,
	operands:    [OPERANDS_MOST]Value,
}

// `contents` is a stream or an array of them. The reader is in the arena, and so is what it reads.
@(private)
reader_open :: proc "contextless" (d: ^Document, contents: Value) -> ^Reader {
	r := (^Reader)(raw_data(dsa.arena_reserve(&d.arena, size_of(Reader), 16)))
	if r == nil {
		return nil
	}
	window := dsa.arena_reserve(&d.arena, WINDOW_BYTES, 16)
	if window == nil {
		return nil
	}
	r.d, r.window = d, window
	r.stream = {source = {read = nothing_next}}
	r.parts, r.parts_at, r.is_over, r.rest = {}, 0, false, nil
	r.used, r.at, r.count = 0, 0, 0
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

// Behind the data of a picture that stands within the page, from right behind ID. 8.9.7
@(private)
picture_skip :: proc "contextless" (r: ^Reader) {
	r.at += 1 // one blank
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
	r := reader_open(d, contents)
	if r == nil {
		return
	}
	bottom := w.depth
	lost := w.lost
	for operator in statement_next(r) {
		s := &w.states[w.depth]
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
		case "cm": s.ctm = matrix_concat(operand_matrix(r), s.ctm)
		case "gs":
			settings := get_named(d, get(d, resources, "ExtGState"), operand_last(r))
			if font := get(d, settings, "Font"); font.kind == .Array {
				at := 0
				reference, _ := item_next(d, font, &at)
				size, _ := item_get(d, font, &at)
				font_set(s, reference, size.number)
			}
		case "BI":
			for r.at < r.used || !r.is_over { // up to ID, whose data comes next
				word := statement_next(r) or_break
				if word == "ID" {
					picture_skip(r)
					break
				}
			}
		case "Do": form_walk(w, get_named(d, get(d, resources, "XObject"), operand_last(r)), resources)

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

// 8.10
@(private)
form_walk :: proc "contextless" (w: ^Walk, v, resources: Value) {
	d := w.d
	if w.form_depth == FORMS_MOST || w.depth + 1 >= len(w.states) || v.kind != .Stream || name_is(get(d, v, "Subtype"), "Image") {
		return
	}
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	form := hold(d, v)
	own := get(d, form, "Resources")
	text, line := w.text, w.line
	w.states[w.depth + 1] = w.states[w.depth]
	w.depth += 1
	w.form_depth += 1
	n: [6]f64
	if numbers_get(d, get(d, form, "Matrix"), n[:]) == 6 {
		w.states[w.depth].ctm = matrix_concat({n[0], n[1], n[2], n[3], n[4], n[5]}, w.states[w.depth].ctm)
	}
	content_walk(w, form, hold(d, own) if own.kind != .None else resources)
	w.form_depth -= 1
	w.depth -= 1
	w.text, w.line = text, line
}

// What annotations look like, such as the fields of a form. 12.5.5
@(private)
annotations_walk :: proc "contextless" (w: ^Walk, page: u32) {
	d := w.d
	annotations := hold(d, get(d, object_load(d, page), "Annots"))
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
		w.states[0] = {ctm = matrix_concat(fit, page_matrix(w.page)), scale = 1}
		form_walk(w, look, {})
	}
}

// -- Text --

@(private)
line_move :: proc "contextless" (w: ^Walk, x, y: f64) {
	w.line = matrix_concat({1, 0, 0, 1, x, y}, w.line)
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
		g := Glyph{font = font, state = s, code = code}
		g.cid = cid_of(font, code) if font.is_composite else code
		g.width = width_of(font, g.cid)
		space := s.char_space + (s.word_space if code == ' ' && bytes == 1 else 0)
		to_text := Matrix{s.size * s.scale, 0, 0, s.size, 0, s.rise}
		if font.is_vertical { // the glyph hangs from the middle of its top. 9.7.4.3
			to_text.e -= g.width / 2 * s.size * s.scale
			to_text.f -= font.hang * s.size
		}
		if w.device.glyph != nil {
			g.matrix_ = matrix_concat(to_text, matrix_concat(w.text, s.ctm))
			g.letters = letters_of(font, code)
			w.device.glyph(w.device.user_ptr, &g)
		}
		if font.is_vertical {
			text_move(w, 0, font.drop * s.size + space)
		} else {
			text_move(w, (g.width * s.size + space) * s.scale, 0)
		}
	}
}
