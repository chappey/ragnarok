#+vet !unused-procedures
package css

import "lib:web/html"

/*
The one text that every way to say a shape has: https://www.w3.org/TR/css-shapes-1/#basic-shape-serialization

What goes in has its numbers and its white space in order already: as block.odin writes them for a value that is asked back, or as
plain_put does for that of an element. What can be left out is left out here, and a place always has both of its axes.
Left out: the commands of a path() stay relative, also in the value of an element.
*/

@(private)
Shape_Form :: enum u8 {
	Said, // as in a sheet
	Computed, // places are percentages, and no radius is below 0
	Mixed, // the same, but with what could be left out of a corner or an arc, so that there is a way to one that has it
}

@(private = "file")
Shape_Out :: struct {
	c:    ^Sheets,
	w:    ^Writer,
	r:    Reader,
	form: Shape_Form,
}

// False if it is none of the functions, or one that cannot be written. Then the text is fine as it is.
@(private)
shape_put :: proc "contextless" (c: ^Sheets, w: ^Writer, p: Property, text: Span, form: Shape_Form) -> bool {
	o := Shape_Out{c, w, Reader{c, int(text.at), int(text.at + text.count)}, form}
	box: Span
	is_written := false
	for {
		t := next_solid(&o.r)
		#partial switch t.kind {
		case .End:
			usual := "border-box" if p == of_other(.Clip_Path) else "margin-box"
			if box.count > 0 && !html.same(text_of(c, box), usual) {
				write(w, " ")
				write(w, text_of(c, box))
			}
			return is_written && !w.full
		case .Ident: box = t.text
		case .Function:
			if is_written {
				return false
			}
			function_put(&o, text_of(c, t.text)) or_return
			is_written = true
		case: return false
		}
	}
}

// The value that an element with that style has, or nothing if it is none of the functions. A rectangle stays what it is: see inset_text.
@(private)
shape_text :: proc "contextless" (c: ^Sheets, s: ^Style, p: Property, text: Span, form: Shape_Form, into: []u8) -> string {
	if text.count == 0 {
		return ""
	}
	used, cut := c.used, c.cut
	defer c.used, c.cut = used, cut
	plain := Writer{into = into}
	plain_put(c, s, &plain, p, text)
	kept := keep(c, written(&plain))
	w := Writer{into = into}
	if plain.full || c.cut || !shape_put(c, &w, p, kept, form) {
		return ""
	}
	return written(&w)
}

@(private = "file")
function_put :: proc "contextless" (o: ^Shape_Out, name: string) -> bool {
	write(o.w, name)
	write(o.w, "(")
	switch {
	case html.same(name, "circle"), html.same(name, "ellipse"): round_put(o) or_return
	case html.same(name, "inset"):   sides_put(o, true) or_return
	case html.same(name, "rect"), html.same(name, "xywh"): sides_put(o, false) or_return
	case html.same(name, "polygon"): polygon_put(o) or_return
	case html.same(name, "path"):    path_put(o) or_return
	case html.same(name, "shape"):   commands_put(o) or_return
	case: return false
	}
	write(o.w, ")")
	return true
}

// -- What they are made of --

@(private = "file")
is_end :: #force_inline proc "contextless" (t: ^Token) -> bool {
	return t.kind == .Close || t.kind == .End
}

@(private = "file")
is_named :: #force_inline proc "contextless" (o: ^Shape_Out, t: ^Token, name: string) -> bool {
	return t.kind == .Ident && html.same(text_of(o.c, t.text), name)
}

// All of a token, with what is in its brackets
@(private = "file")
whole_of :: proc "contextless" (o: ^Shape_Out, t: ^Token) -> Span {
	if t.kind == .Function {
		block_skip(&o.r)
	}
	return span(int(t.at), o.r.at)
}

// A length, a percentage or a word
@(private = "file")
one_put :: proc "contextless" (o: ^Shape_Out, text: Span, is_radius := false) {
	r := Reader{o.c, int(text.at), int(text.at + text.count)}
	t := next(&r)
	#partial switch t.kind {
	case .Number:
		if t.number == 0 {
			write(o.w, "0px")
			return
		}
	case .Percent, .Dimension:
		if o.form != .Said && is_radius && t.number < 0 {
			write(o.w, "0%" if t.kind == .Percent else "0px")
			return
		}
	case .Function:
		if o.form == .Said && sum_put(o.c, o.w, text) {
			return
		}
	}
	write(o.w, text_of(o.c, text))
}

@(private = "file")
is_zero :: proc "contextless" (c: ^Sheets, text: Span) -> bool {
	r := Reader{c, int(text.at), int(text.at + text.count)}
	t := next(&r)
	return (t.kind == .Number || t.kind == .Dimension) && t.number == 0
}

// Where a word of a place is on its axis, in percent. The axis is -1 for the center, which nothing at all stands for too.
@(private = "file")
place_word :: proc "contextless" (c: ^Sheets, text: Span) -> (axis: int, percent: string, ok: bool) {
	name := text_of(c, text)
	switch {
	case name == "", html.same(name, "center"):             return -1, "50%", true
	case html.same(name, "left"), html.same(name, "x-start"):  return 0, "0%", true
	case html.same(name, "right"), html.same(name, "x-end"):   return 0, "100%", true
	case html.same(name, "top"), html.same(name, "y-start"):   return 1, "0%", true
	case html.same(name, "bottom"), html.same(name, "y-end"):  return 1, "100%", true
	}
	return
}

@(private = "file")
axis_put :: proc "contextless" (o: ^Shape_Out, text: Span) {
	if _, percent, is_word := place_word(o.c, text); is_word && o.form != .Said {
		write(o.w, percent)
	} else if text.count == 0 {
		write(o.w, "center")
	} else {
		one_put(o, text)
	}
}

// Across comes first. https://www.w3.org/TR/css-values-4/#position-serialization
@(private = "file")
place_put :: proc "contextless" (o: ^Shape_Out, parts: []Span) -> bool {
	if len(parts) == 0 {
		return false
	}
	first, _, first_is := place_word(o.c, parts[0])
	switch len(parts) {
	case 1, 2:
		both := [2]Span{parts[0], parts[1] if len(parts) == 2 else {}}
		second, _, second_is := place_word(o.c, both[1])
		if first_is && first == 1 || second_is && second == 0 {
			both = both.yx
		}
		axis_put(o, both[0])
		write(o.w, " ")
		axis_put(o, both[1])
		return true
	case 4:
		for k in 0 ..< 2 {
			i := 2 * (1 - k if first == 1 else k)
			write(o.w, " " if k > 0 else "")
			_, percent, _ := place_word(o.c, parts[i])
			if o.form == .Said {
				write(o.w, text_of(o.c, parts[i]))
				write(o.w, " ")
				one_put(o, parts[i + 1])
			} else if percent == "100%" {
				from_end_put(o.c, o.w, parts[i + 1]) or_return
			} else {
				one_put(o, parts[i + 1])
			}
		}
		return true
	}
	return false
}

// -- The functions, behind their ( and up to their ) --

// circle() and ellipse()
@(private = "file")
round_put :: proc "contextless" (o: ^Shape_Out) -> bool {
	radii: [2]Span
	place: [4]Span
	count, place_count := 0, 0
	has_place, is_usual := false, true
	for t := next_solid(&o.r); !is_end(&t); t = next_solid(&o.r) {
		if is_named(o, &t, "at") {
			has_place = true
			continue
		}
		list, n := radii[:], &count
		if has_place {
			list, n = place[:], &place_count
		}
		if n^ == len(list) {
			return false
		}
		is_usual &&= has_place || is_named(o, &t, "closest-side")
		list[n^] = whole_of(o, &t)
		n^ += 1
	}
	if !is_usual {
		for one, i in radii[:count] {
			write(o.w, " " if i > 0 else "")
			one_put(o, one, true)
		}
	}
	if has_place {
		write(o.w, "at " if is_usual else " at ")
		return place_put(o, place[:place_count])
	}
	return true
}

// inset(), rect() and xywh(). Only the sides of the first can be less than four.
@(private = "file")
sides_put :: proc "contextless" (o: ^Shape_Out, is_inset: bool) -> bool {
	lists: [3][4]Span // the sides, and the radii across and down
	counts: [3]int
	at := 0
	for t := next_solid(&o.r); !is_end(&t); t = next_solid(&o.r) {
		if at == 0 && is_named(o, &t, "round") || at == 1 && t.kind == .Delim && t.char == '/' {
			at += 1
			continue
		}
		if counts[at] == 4 {
			return false
		}
		lists[at][counts[at]] = whole_of(o, &t)
		counts[at] += 1
	}
	same :: proc "contextless" (c: ^Sheets, a, b: Span) -> bool {
		return text_of(c, a) == text_of(c, b) || is_zero(c, a) && is_zero(c, b)
	}
	is_round, is_even := false, true
	for &list, i in lists {
		if counts[i] == 0 {
			continue
		}
		for k in counts[i] ..< 4 {
			list[k] = list[k - 2] if k >= 2 else list[0]
		}
		for one in list {
			is_round ||= i > 0 && !is_zero(o.c, one)
		}
		counts[i] = 4
		if i > 0 || is_inset {
			counts[i] = 4 if !same(o.c, list[3], list[1]) else 3 if !same(o.c, list[2], list[0]) else 2 if !same(o.c, list[1], list[0]) else 1
		}
	}
	if counts[2] > 0 {
		for one, k in lists[2] {
			is_even &&= same(o.c, one, lists[1][k])
		}
	}
	for &list, i in lists {
		if i > 0 && !is_round || i == 2 && is_even {
			break
		}
		write(o.w, "" if i == 0 else " round " if i == 1 else " / ")
		for one, k in list[:counts[i]] {
			write(o.w, " " if k > 0 else "")
			one_put(o, one, i > 0)
		}
	}
	return true
}

@(private = "file")
polygon_put :: proc "contextless" (o: ^Shape_Out) -> bool {
	start := o.w.count
	is_first := true // nothing or a comma is in front
	has_radius := o.form != .Mixed // or needs none
	for t := next_solid(&o.r); !is_end(&t); t = next_solid(&o.r) {
		if !has_radius && !is_named(o, &t, "evenodd") && !is_named(o, &t, "nonzero") {
			has_radius = true
			if !is_named(o, &t, "round") {
				write(o.w, "round 0px" if is_first else " round 0px")
				write(o.w, ", " if t.kind != .Comma else "")
			}
		}
		if t.kind == .Comma {
			write(o.w, ", " if o.w.count > start else "")
			is_first = true
			continue
		}
		if is_named(o, &t, "nonzero") {
			continue
		}
		radius: Span
		if is_named(o, &t, "round") {
			next_ := next_solid(&o.r)
			radius = whole_of(o, &next_)
			if is_zero(o.c, radius) && o.form != .Mixed {
				continue
			}
		}
		write(o.w, "" if is_first else " ")
		is_first = false
		if radius.count > 0 {
			write(o.w, "round ")
			one_put(o, radius, true)
		} else {
			one_put(o, whole_of(o, &t))
		}
	}
	return true
}

// Each command and each number of a path for itself. https://www.w3.org/TR/SVG2/paths.html#PathDataBNF
@(private = "file")
path_put :: proc "contextless" (o: ^Shape_Out) -> bool {
	t := next_solid(&o.r)
	if t.kind == .Ident {
		write(o.w, "evenodd, " if is_named(o, &t, "evenodd") else "")
		next_solid(&o.r) // the comma
		t = next_solid(&o.r)
	}
	if t.kind != .String {
		return false
	}
	is_digit :: #force_inline proc "contextless" (c: u8) -> bool {
		return c >= '0' && c <= '9'
	}
	text := text_of(o.c, t.text)
	write(o.w, "\"")
	command := u8(0)
	count := 0 // of numbers behind it
	is_first := true
	for i := 0; i < len(text); {
		c := text[i]
		if c == ',' || c == ' ' || c >= '\t' && c <= '\r' {
			i += 1
			continue
		}
		write(o.w, "" if is_first else " ")
		is_first = false
		from := i
		i += 1
		if lower := html.lower(c); lower >= 'a' && lower <= 'z' {
			command, count = lower, 0
			write(o.w, "Z" if lower == 'z' else text[from:i])
			continue
		}
		part := count % 7
		count += 1
		if command == 'a' && (part == 3 || part == 4) { // one digit that says yes or no, with nothing behind it
			write(o.w, text[from:i])
			continue
		}
		has_point := c == '.'
		if !is_digit(c) && !has_point && c != '-' && c != '+' {
			return false
		}
		for ; i < len(text); i += 1 {
			if text[i] == '.' && !has_point {
				has_point = true
			} else if !is_digit(text[i]) {
				break
			}
		}
		if i < len(text) && html.lower(text[i]) == 'e' {
			i += 1
			if i < len(text) && (text[i] == '-' || text[i] == '+') {
				i += 1
			}
			for i < len(text) && is_digit(text[i]) {
				i += 1
			}
		}
		number := text[from:i]
		if number[0] == '-' || number[0] == '+' {
			write(o.w, "-" if number[0] == '-' else "")
			number = number[1:]
		}
		write(o.w, "0" if number != "" && number[0] == '.' else "")
		write(o.w, number)
	}
	write(o.w, "\"")
	t = next_solid(&o.r)
	return is_end(&t)
}

// -- shape() --

// A place, or two lengths
@(private = "file")
point_put :: proc "contextless" (o: ^Shape_Out) -> bool {
	parts: [2]Span
	count := 0
	for count < 2 {
		before := o.r
		t := next_solid(&o.r)
		text := whole_of(o, &t)
		_, _, is_place := place_word(o.c, text)
		if is_end(&t) || t.kind == .Comma || t.kind == .Delim || t.kind == .Ident && !is_place {
			o.r = before
			break
		}
		parts[count] = text
		count += 1
	}
	return place_put(o, parts[:count])
}

// One that pulls at a curve, with what it is relative to if that is not the usual
@(private = "file")
pull_put :: proc "contextless" (o: ^Shape_Out, is_by: bool) -> bool {
	point_put(o) or_return
	before := o.r
	if t := next_solid(&o.r); !is_named(o, &t, "from") {
		o.r = before
		return true
	}
	t := next_solid(&o.r)
	if !is_named(o, &t, "start" if is_by else "origin") {
		write(o.w, " from ")
		write(o.w, text_of(o.c, t.text))
	}
	return true
}

@(private = "file")
commands_put :: proc "contextless" (o: ^Shape_Out) -> bool {
	t := next_solid(&o.r)
	if !is_named(o, &t, "from") {
		write(o.w, "evenodd " if is_named(o, &t, "evenodd") else "")
		t = next_solid(&o.r)
	}
	write(o.w, "from ")
	point_put(o) or_return
	for t = next_solid(&o.r); t.kind == .Comma; {
		t = next_solid(&o.r)
		name := text_of(o.c, t.text)
		write(o.w, ", ")
		write(o.w, name)
		if html.same(name, "close") {
			t = next_solid(&o.r)
			continue
		}
		way := next_solid(&o.r)
		is_by := is_named(o, &way, "by")
		write(o.w, " by " if is_by else " to ")
		if html.same(name, "hline") || html.same(name, "vline") {
			t = next_solid(&o.r)
			axis_put(o, whole_of(o, &t))
			t = next_solid(&o.r)
			continue
		}
		point_put(o) or_return
		t = next_solid(&o.r)
		if is_named(o, &t, "with") {
			write(o.w, " with ")
			pull_put(o, is_by) or_return
			t = next_solid(&o.r)
			if t.kind == .Delim {
				write(o.w, " / ")
				pull_put(o, is_by) or_return
				t = next_solid(&o.r)
			}
		} else if is_named(o, &t, "of") {
			write(o.w, " of")
			is_cw, is_large := false, false
			turn: Span
			for t = next_solid(&o.r); t.kind != .Comma && !is_end(&t); t = next_solid(&o.r) {
				switch {
				case is_named(o, &t, "cw"):    is_cw = true
				case is_named(o, &t, "large"): is_large = true
				case is_named(o, &t, "rotate"):
					t = next_solid(&o.r)
					turn = whole_of(o, &t)
				case t.kind == .Ident: // ccw and small, which are usual
				case:
					write(o.w, " ")
					one_put(o, whole_of(o, &t))
				}
			}
			is_all := o.form == .Mixed
			write(o.w, " cw" if is_cw else " ccw" if is_all else "")
			write(o.w, " large" if is_large else " small" if is_all else "")
			if turn.count == 0 && is_all {
				write(o.w, " rotate 0deg")
			} else if turn.count > 0 && (is_all || !is_zero(o.c, turn)) {
				write(o.w, " rotate ")
				write(o.w, text_of(o.c, turn))
			}
		}
	}
	return is_end(&t)
}
