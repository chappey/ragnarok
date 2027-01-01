#+vet !unused-procedures
package css

import "lib:math"
import "lib:web/html"

/*
calc-size(): a calculation with the size that a word such as `auto` comes to. https://drafts.csswg.org/css-values-5/#calc-size

If it goes by a length and not by a word, all is known but for a percentage, and it is as any other length, with a note in Len.calc of
what it came from. Otherwise it is as the word in all that the layout does, and the layout asks `calc_size` for what that size becomes.
For that, Sheets.calcs has its text, in the one form that computed values have: in pixels of the sheet, and with what can be added up added up.
*/

@(private = "file")
NESTED_MOST :: 32 // our choice

Calc :: enum u8 {
	No,
	Any, // of a length without a percentage, or of nothing
	Percent, // of a length with one: where that is of nothing, all of it is as `auto`
	Text, // of the word in Len.kind, and `px` is the place in Sheets.calcs. `part` is not 0 if there is a percentage
}

Calc_Text :: struct {
	hash:  u32, // or 0 if it is free
	lives: bool, // for calcs_clear
	text: Span, // of Sheets.calcs_bytes
}

// A calculation that is only known in part: percent + px + by * rest
@(private = "file")
Partial :: struct {
	type:        Sum_Type,
	ok:          bool,
	has_px, has_percent, is_sum: bool, // the last one: that `rest` has to be in ( ) before it is multiplied
	px, percent: f64,
	by:          f64,
	rest:        Span, // or nothing
}

@(private = "file")
Basis :: enum u8 {
	Plain, // it is no calc-size(), but a length
	Any,
	Sum,
	Word,
	Nested,
}

@(private = "file")
Calc_Size :: struct {
	ok:          bool,
	how:         Basis,
	word:        Word, // the one that is innermost, or .None_Such
	in_percent:  bool, // what is innermost has a percentage
	basis, sum:  Span,
}

// -- Texts behind Sheets.used, where they are for a short time --

@(private = "file")
add_text :: proc "contextless" (c: ^Sheets, text: string) {
	keep(c, text)
}

@(private = "file")
add_number :: proc "contextless" (c: ^Sheets, number: f64) {
	room: [40]u8
	w := Writer{into = room[:]}
	write_number(&w, number)
	add_text(c, written(&w))
}

@(private = "file")
add_rest :: proc "contextless" (c: ^Sheets, p: ^Partial, alone: bool) {
	if p.by == 1 {
		add_text(c, text_of(c, p.rest))
		return
	}
	add_text(c, "" if alone else "(")
	add_number(c, p.by)
	add_text(c, " * (" if p.is_sum else " * ")
	add_text(c, text_of(c, p.rest))
	add_text(c, ")" if p.is_sum else "")
	add_text(c, "" if alone else ")")
}

@(private = "file")
add_partial :: proc "contextless" (c: ^Sheets, p: ^Partial) {
	if p.type != .Length {
		if p.rest.count > 0 {
			if p.px != 0 {
				add_number(c, p.px)
				add_text(c, " + ")
			}
			add_rest(c, p, p.px == 0)
			return
		}
		add_number(c, p.px)
		add_text(c, "deg" if p.type == .Angle else "")
		return
	}
	first := true
	if p.has_percent {
		add_number(c, p.percent)
		add_text(c, "%")
		first = false
	}
	if p.has_px || !p.has_percent && p.rest.count == 0 {
		add_text(c, "" if first else " - " if p.px < 0 else " + ")
		add_number(c, p.px if first else abs(p.px))
		add_text(c, "px")
		first = false
	}
	if p.rest.count > 0 {
		add_text(c, "" if first else " + ")
		add_rest(c, p, first)
	}
}

// -- Reading --

@(private = "file")
is_constant :: #force_inline proc "contextless" (p: ^Partial) -> bool {
	return p.rest.count == 0
}

@(private = "file")
partial_scale :: proc "contextless" (c: ^Sheets, p: ^Partial, by: f64) {
	if by == 1 {
		return
	}
	if p.rest.count > 0 && (p.has_px || p.has_percent || p.type != .Length && p.px != 0) {
		at := c.used
		add_partial(c, p)
		p^ = {type = p.type, ok = true, by = by, rest = span(at, c.used), is_sum = true}
		return
	}
	p.px, p.percent, p.by = p.px * by, p.percent * by, p.by * by
}

@(private = "file")
partial_factor :: proc "contextless" (c: ^Sheets, p: ^Partial) {
	is_simple := is_constant(p) && !(p.has_px && p.has_percent) || p.rest.count > 0 && !p.has_px && !p.has_percent && p.px == 0 && p.by == 1 && !p.is_sum
	add_text(c, "" if is_simple else "(")
	add_partial(c, p)
	add_text(c, "" if is_simple else ")")
}

@(private = "file")
partial_sum :: proc "contextless" (r: ^Reader, s: ^Sizes, depth: int) -> (sum: Partial, end: Token) {
	c := r.c
	sum, end = partial_product(r, s, depth)
	for sum.ok && end.kind == .Delim && (end.char == '+' || end.char == '-') {
		is_less := end.char == '-'
		more: Partial
		more, end = partial_product(r, s, depth)
		if !more.ok || more.type != sum.type {
			return {}, end
		}
		if is_less {
			partial_scale(c, &more, -1)
		}
		sum.px, sum.percent = sum.px + more.px, sum.percent + more.percent
		sum.has_px |= more.has_px
		sum.has_percent |= more.has_percent
		if sum.rest.count > 0 && more.rest.count > 0 {
			at := c.used
			add_rest(c, &sum, false)
			add_text(c, " + ")
			add_rest(c, &more, false)
			sum.rest, sum.by, sum.is_sum = span(at, c.used), 1, true
		} else if more.rest.count > 0 {
			sum.rest, sum.by, sum.is_sum = more.rest, more.by, more.is_sum
		}
	}
	sum.ok &&= sum.rest.count <= VALUE_BYTES && !c.cut
	return
}

@(private = "file")
partial_product :: proc "contextless" (r: ^Reader, s: ^Sizes, depth: int) -> (all: Partial, end: Token) {
	c := r.c
	all = partial_term(r, s, depth)
	end = next_solid(r)
	for all.ok && end.kind == .Delim && (end.char == '*' || end.char == '/') {
		is_part := end.char == '/'
		more := partial_term(r, s, depth)
		end = next_solid(r)
		if !more.ok || !is_part && all.type != .Number && more.type != .Number || is_part && more.type != .Number && more.type != all.type {
			return {}, end
		}
		if more.type == .Number && is_constant(&more) {
			partial_scale(c, &all, 1 / more.px if is_part else more.px)
			continue
		}
		if !is_part && all.type == .Number && is_constant(&all) {
			by := all.px
			all = more
			partial_scale(c, &all, by)
			continue
		}
		type := all.type
		if is_part {
			type = .Number if more.type != .Number else type
		} else if type == .Number {
			type = more.type
		}
		at := c.used
		partial_factor(c, &all)
		add_text(c, " / " if is_part else " * ")
		partial_factor(c, &more)
		all = {type = type, ok = true, by = 1, rest = span(at, c.used)}
	}
	return
}

@(private = "file")
partial_term :: proc "contextless" (r: ^Reader, s: ^Sizes, depth: int) -> (one: Partial) {
	c := r.c
	if depth > MATH_DEPTH {
		return
	}
	before := r^
	t := next_solid(r)
	name := text_of(c, t.text)
	if t.kind == .Ident && s.size != nil && html.same(name, "size") {
		at := c.used
		add_text(c, "size")
		return {type = .Length, ok = true, by = 1, rest = span(at, c.used)}
	}
	if t.kind == .Open && t.char == '(' || t.kind == .Function && html.same(name, "calc") {
		end: Token
		one, end = partial_sum(r, s, depth + 1)
		one.ok &&= end.kind == .Close || end.kind == .End
		return
	}
	if t.kind == .Function {
		if !math_is(name) {
			return
		}
		inside := r^
		if !waits(r) {
			r^ = before
		} else {
			r^ = inside
			tried := inside
			sum := arguments_read(&tried, s, math_find(name), depth + 1) // whether it is valid, and what it comes to
			if !sum.ok {
				return
			}
			return partial_function(r, s, name, sum.type, depth)
		}
	} else {
		r^ = before
	}
	sum := term_read(r, s, depth)
	one = {type = sum.type, ok = sum.ok, px = f64(sum.px), percent = f64(sum.percent), by = 1}
	if one.ok && sum.type == .Length {
		one.px /= f64(max(c.zoom * zoom_of(s), 1e-3))
		one.has_percent = t.kind == .Percent || sum.percent != 0
		one.has_px = !one.has_percent || sum.px != 0
	}
	return
}

// Whether something in a block is only known later. Goes past its end.
@(private = "file")
waits :: proc "contextless" (r: ^Reader) -> (found: bool) {
	for depth := 1; depth > 0; {
		t := next_solid(r)
		#partial switch t.kind {
		case .End: return
		case .Function, .Open: depth += 1
		case .Close: depth -= 1
		case .Percent: found = true
		case .Ident: found |= html.same(text_of(r.c, t.text), "size")
		}
	}
	return
}

@(private = "file")
partial_function :: proc "contextless" (r: ^Reader, s: ^Sizes, name: string, type: Sum_Type, depth: int) -> (one: Partial) {
	ARGUMENTS_MOST :: 16 // our choice
	c := r.c
	texts: [ARGUMENTS_MOST]Span
	count := 0
	for {
		if count == len(texts) {
			return
		}
		before := r^
		end: Token
		if t := next_solid(r); t.kind == .Ident && !html.same(text_of(c, t.text), "size") { // how to round, or `none`
			behind := r^
			if end = next_solid(r); end.kind == .Comma || end.kind == .Close {
				texts[count] = t.text
			}
			r^ = behind
		}
		if texts[count].count > 0 {
			end = next_solid(r)
		} else {
			r^ = before
			sum: Partial
			sum, end = partial_sum(r, s, depth + 1)
			if !sum.ok {
				return
			}
			at := c.used
			add_partial(c, &sum)
			texts[count] = span(at, c.used)
		}
		count += 1
		if end.kind != .Comma {
			if end.kind != .Close && end.kind != .End {
				return
			}
			break
		}
	}
	at := c.used
	add_text(c, name)
	add_text(c, "(")
	for text, i in texts[:count] {
		add_text(c, ", " if i > 0 else "")
		add_text(c, text_of(c, text))
	}
	add_text(c, ")")
	return {type = type, ok = !c.cut, by = 1, rest = span(at, c.used)}
}

@(private = "file")
calc_word :: proc "contextless" (p: Lengths, word: Word) -> bool {
	#partial switch word {
	case .Auto: return p != .Max_Width && p != .Max_Height
	case .Content: return p == .Flex_Basis
	}
	return size_word(word)
}

// Behind the ( of one, up to and with its )
@(private = "file")
calc_inside :: proc "contextless" (r: ^Reader, p: Lengths, s: ^Sizes, depth: int) -> (one: Calc_Size) {
	if depth > NESTED_MOST {
		return
	}
	c := r.c
	outer := s.size
	defer s.size = outer
	s.size = nil
	before := r^
	t := next_solid(r)
	name := text_of(c, t.text)
	end: Token
	word := word_find(name) if t.kind == .Ident else .None_Such
	switch {
	case t.kind == .Ident && html.same(name, "any"):
		one.how = .Any
		at := c.used
		add_text(c, "any")
		one.basis = span(at, c.used)
		end = next_solid(r)
	case t.kind == .Ident && calc_word(p, word):
		one.how, one.word = .Word, word
		at := c.used
		add_text(c, word_names[word])
		one.basis = span(at, c.used)
		end = next_solid(r)
	case t.kind == .Function && html.same(name, "calc-size"):
		inner := calc_inside(r, p, s, depth + 1)
		if !inner.ok {
			return
		}
		one.how, one.word, one.in_percent = .Nested, inner.word, inner.in_percent
		one.basis = calc_add(c, &inner)
		end = next_solid(r)
	case:
		r^ = before
		sum: Partial
		sum, end = partial_sum(r, s, 0)
		if !sum.ok || sum.type != .Length {
			return
		}
		one.how, one.in_percent = .Sum, sum.has_percent
		at := c.used
		add_partial(c, &sum)
		one.basis = span(at, c.used)
	}
	if end.kind != .Comma {
		return
	}
	some := Sum{px = 100, type = .Length, ok = true}
	s.size = &some if one.how != .Any else nil
	sum: Partial
	sum, end = partial_sum(r, s, 0)
	at := c.used
	add_partial(c, &sum)
	one.sum = span(at, c.used)
	one.ok = sum.ok && sum.type == .Length && (end.kind == .Close || end.kind == .End) && !c.cut
	return
}

@(private = "file")
calc_add :: proc "contextless" (c: ^Sheets, one: ^Calc_Size) -> Span {
	at := c.used
	add_text(c, "calc-size(")
	add_text(c, text_of(c, one.basis))
	add_text(c, ", ")
	add_text(c, text_of(c, one.sum))
	add_text(c, ")")
	return span(at, c.used)
}

// Reads a whole value that is a calc-size(). What is found is behind Sheets.used from before.
@(private = "file")
calc_read :: proc "contextless" (c: ^Sheets, p: Lengths, from, to: int, s: ^Sizes) -> (one: Calc_Size, is_one: bool) {
	r := Reader{c, from, to}
	t := next_solid(&r)
	if t.kind != .Function || !html.same(text_of(c, t.text), "calc-size") {
		return
	}
	sizes := s^ if s != nil else Sizes{font = 16, root = 16, line = 18}
	sizes.anchors, sizes.origin = nil, nil
	one = calc_inside(&r, p, &sizes, 0)
	one.ok &&= next_solid(&r).kind == .End
	return one, true
}

// Whether that is a calc-size(), and a valid one
@(private)
calc_check :: proc "contextless" (c: ^Sheets, p: Lengths, from, to: int, s: ^Sizes) -> (fits, is_one: bool) {
	used, cut := c.used, c.cut
	defer c.used, c.cut = used, cut
	one: Calc_Size
	one, is_one = calc_read(c, p, from, to, s)
	return one.ok, is_one
}

// What one comes to, behind its (. `size` is that of its word.
@(private = "file")
calc_work :: proc "contextless" (r: ^Reader, s: ^Sizes, size: Sum, depth: int) -> (sum: Sum) {
	if depth > NESTED_MOST {
		return
	}
	s.size = nil
	before := r^
	t := next_solid(r)
	basis := size
	switch {
	case t.kind == .Ident: next_solid(r)
	case t.kind == .Function && html.same(text_of(r.c, t.text), "calc-size"):
		basis = calc_work(r, s, size, depth + 1)
		next_solid(r)
	case:
		r^ = before
		basis, _ = sum_read(r, s, 0)
	}
	s.size = &basis
	sum, _ = sum_read(r, s, 0)
	s.size = nil
	if sum.percent == 0 { // https://www.w3.org/TR/css-values-4/#calc-range
		sum.px = max(0 if math.is_nan(sum.px) else min(sum.px, 1e9), 0)
	}
	return
}

// The size that a word has become, in pixels of the window. `size` is without it, and `whole` is what a percentage is of.
calc_size :: proc "contextless" (c: ^Sheets, s: ^Style, v: Len, size, whole: f32) -> f32 {
	at := int(v.px)
	if v.calc != .Text || at <= 0 || at >= len(c.calcs) {
		return size
	}
	text := c.calcs[at].text
	bytes := c.bytes // it is as if that was the memory of the sheets, which can be full
	c.bytes = c.calcs_bytes
	defer c.bytes = bytes
	sizes := Sizes{font = 16, root = 16, line = 18, zoom = s.zoom, whole = max(whole, 0), has_whole = true}
	r := Reader{c, int(text.at), int(text.at + text.count)}
	next_solid(&r)
	sum := calc_work(&r, &sizes, {px = size, type = .Length, ok = true}, 0)
	return max(sum.px, 0) if sum.ok else size
}

// Gives a style the size that such a text says
@(private)
calc_put :: proc "contextless" (c: ^Sheets, s: ^Style, p: Lengths, text: Span, s_: ^Sizes) {
	used, cut := c.used, c.cut
	defer c.used, c.cut = used, cut
	one, _ := calc_read(c, p, int(text.at), int(text.at + text.count), s_)
	if !one.ok {
		s.length[p] = c.styles[0].length[p]
		return
	}
	all := calc_add(c, &one)
	if c.cut {
		return
	}
	if one.word == .None_Such {
		r := Reader{c, int(all.at), int(all.at + all.count)}
		next_solid(&r)
		sizes := Sizes{font = 16, root = 16, line = 18, zoom = s_.zoom}
		sum := calc_work(&r, &sizes, {}, 0)
		d := Decl{kind = .Percent, number = sum.percent, color = transmute(u32)sum.px}
		v := length_make(c, &d, &sizes)
		v.calc = .Percent if one.in_percent else .Any
		s.length[p] = v
		return
	}
	v: Len
	#partial switch one.word {
	case .Min_Content: v.kind = .Min_Content
	case .Max_Content, .Content: v.kind = .Max_Content
	case .Fit_Content: v.kind = .Fit_Content
	case .Stretch, .Webkit_Fill_Available: v = {part = 10000, kind = .Stretch}
	case: v.kind = .Auto
	}
	if at := calc_keep(c, text_of(c, all)); at != 0 {
		v.px, v.calc = f32(at), .Text
		if v.part == 0 {
			for letter in text_of(c, all) {
				v.part = 1 if letter == '%' else v.part
			}
		}
	}
	s.length[p] = v
}

// The place of a text in Sheets.calcs, or 0 if there is no room
@(private = "file")
calc_keep :: proc "contextless" (c: ^Sheets, text: string) -> int {
	TRIES :: 64 // our choice
	if len(c.calcs) < 2 || len(text) > VALUE_BYTES {
		return 0
	}
	hash := u32(len(text))
	for i in 0 ..< len(text) { // as in tint_keep
		hash = (hash ~ u32(text[i])) * 0x9E3779B1
		hash ~= hash >> 15
	}
	hash = max(hash, 1)
	for i in 0 ..< u32(TRIES) {
		at := 1 + (hash % 0xFFFF0000 + i) % u32(len(c.calcs) - 1)
		one := &c.calcs[at]
		if one.hash == 0 {
			if c.calcs_used + len(text) > len(c.calcs_bytes) {
				return 0
			}
			copy(c.calcs_bytes[c.calcs_used:], text)
			one^ = {hash = hash, text = span(c.calcs_used, c.calcs_used + len(text))}
			c.calcs_used += len(text)
			c.calcs_count += 1
			return int(at)
		}
		if one.hash == hash && string(c.calcs_bytes[one.text.at:][:one.text.count]) == text {
			return int(at)
		}
	}
	return 0
}

// Once many are there, forgets all texts but those of the styles from before, which have their places in it too
@(private)
calcs_clear :: proc "contextless" (c: ^Sheets) {
	if 2 * c.calcs_count <= len(c.calcs) && 2 * c.calcs_used <= len(c.calcs_bytes) {
		return
	}
	for &s in c.before.styles if c.before.is_there else nil {
		for v, p in s.length {
			if v.calc == .Text && is_sizing(of_length(p)) {
				c.calcs[int(v.px)].lives = true
			}
		}
	}
	used, cut := c.used, c.cut
	c.calcs_count, c.calcs_used = 0, 0
	for &one in c.calcs { // in between, they are where there is room for a moment
		kept := keep(c, string(c.calcs_bytes[one.text.at:][:one.text.count])) if one.lives else {}
		one = {hash = one.hash, text = kept} if kept.count > 0 else {}
	}
	for &one in c.calcs {
		if one.hash != 0 {
			copy(c.calcs_bytes[c.calcs_used:], text_of(c, one.text))
			one.text = span(c.calcs_used, c.calcs_used + int(one.text.count))
			c.calcs_used += int(one.text.count)
			c.calcs_count += 1
		}
	}
	c.used, c.cut = used, cut
}

// How a size is said that came from a calc-size(). `zoom` is how many pixels of the window one of the sheet has.
@(private)
calc_text :: proc "contextless" (c: ^Sheets, v: Len, zoom: f32, into: []u8) -> string {
	w := Writer{into = into}
	if v.calc == .Text {
		text := c.calcs[int(v.px)].text
		write(&w, string(c.calcs_bytes[text.at:][:text.count]))
		return written(&w) if !w.full else ""
	}
	write(&w, "calc-size(any, " if v.calc == .Any else "calc-size(100%, ")
	has_px := v.px != 0 || v.part == 0
	if v.calc == .Any {
		if v.part != 0 {
			write_number(&w, f64(v.part) / 100)
			write(&w, "%")
			write(&w, "" if !has_px else " - " if v.px < 0 else " + ")
		}
		if has_px {
			write_number(&w, f64((abs(v.px) if v.part != 0 else v.px) / zoom))
			write(&w, "px")
		}
	} else {
		if has_px {
			write_number(&w, f64(v.px / zoom))
			write(&w, "px")
		}
		if v.part == 10000 && !has_px {
			write(&w, "size")
		} else if v.part != 0 {
			write(&w, " + (" if has_px else "")
			write_number(&w, f64(v.part) / 10000)
			write(&w, " * size")
			write(&w, ")" if has_px else "")
		}
	}
	write(&w, ")")
	return written(&w)
}

// -- Between two of them: https://drafts.csswg.org/css-values-5/#interpolate-calc-size --

@(private)
is_sizing :: #force_inline proc "contextless" (p: Property) -> bool {
	return p <= of_length(.Max_Height) || p == of_length(.Flex_Basis)
}

// Whether the text of a value is one word for a size, for which there can be a calc-size()
@(private)
is_size_word :: proc "contextless" (p: Property, text: string) -> bool {
	return is_sizing(p) && calc_word(Lengths(p), word_find(text))
}

// Where a word and a length meet, the word as what does the same but can go over into a length.
// https://drafts.csswg.org/css-values-5/#interpolate-size
@(private)
size_word_open :: proc "contextless" (p: Property, text, other: string, into: []u8) -> string {
	if !is_size_word(p, text) || is_size_word(p, other) || other == "none" || other == "" || has_fold(other, "calc-size(") {
		return text
	}
	w := Writer{into = into}
	write(&w, "calc-size(")
	write(&w, text)
	write(&w, ", size)")
	return written(&w)
}

// Whether the sizes in some declarations, as the text of a `style`, can go by what is in a box. At the end of a way from or to one, it
// is still not just that end. Others have such words too, which are as they are at an end.
has_size_word :: proc "contextless" (text: string) -> bool {
	for at := 0; at < len(text); {
		end, colon := at, -1
		for end < len(text) && text[end] != ';' {
			if colon < 0 && text[end] == ':' {
				colon = end
			}
			end += 1
		}
		if colon >= 0 {
			from := at
			for from < colon && html.is_space(text[from]) {
				from += 1
			}
			p, short, ok := property_find(text[from:colon])
			value := text[colon + 1:end]
			if ok && (short == .Flex || short == .None && is_sizing(p)) &&
			   (has_fold(value, "calc-size(") || has_fold(value, "-content") || has_fold(value, "auto") || has_fold(value, "stretch")) {
				return true
			}
		}
		at = end + 1
	}
	return false
}

// One part of a way, as its text is read again
@(private = "file")
side_read :: proc "contextless" (c: ^Sheets, p: Property, text: Span) -> (one: Calc_Size) {
	if found, is_one := calc_read(c, Lengths(p), int(text.at), int(text.at + text.count), &Sizes{font = 16, root = 16, line = 18}); is_one {
		return found
	}
	if is_size_word(p, text_of(c, text)) {
		at := c.used
		add_text(c, "size")
		return {ok = true, how = .Word, word = word_find(text_of(c, text)), basis = text, sum = span(at, c.used)}
	}
	s := Sizes{font = 16, root = 16, line = 18}
	r := Reader{c, int(text.at), int(text.at + text.count)}
	sum, end := partial_sum(&r, &s, 0)
	if !sum.ok || sum.type != .Length || end.kind != .End {
		return
	}
	at := c.used
	add_partial(c, &sum)
	return {ok = true, how = .Plain, sum = span(at, c.used)}
}

// Writes a sum with something in the place of each `size`, or of each percentage a part of `size`
@(private = "file")
sum_put_in :: proc "contextless" (c: ^Sheets, sum: Span, size: Span, of_percent: bool) -> (done: Span, ok: bool) {
	r := Reader{c, int(sum.at), int(sum.at + sum.count)}
	at, from := c.used, int(sum.at)
	for {
		t := next(&r)
		if t.kind == .End {
			break
		}
		if of_percent ? t.kind != .Percent : t.kind != .Ident || !html.same(text_of(c, t.text), "size") {
			continue
		}
		add_text(c, string(c.bytes[from:int(t.at)]))
		add_text(c, "(")
		if of_percent {
			add_number(c, f64(t.number) / 100)
			add_text(c, " * size")
		} else {
			add_text(c, text_of(c, size))
		}
		add_text(c, ")")
		from = r.at
		if c.cut || c.used - at > VALUE_BYTES { // https://github.com/w3c/csswg-drafts/issues/10369
			return
		}
	}
	add_text(c, string(c.bytes[from:int(sum.at + sum.count)]))
	return span(at, c.used), !c.cut && c.used - at <= VALUE_BYTES
}

// Makes one of those that are in each other, and of a length that it goes by: what is left goes by a word, by 100% or by nothing.
@(private = "file")
calc_flatten :: proc "contextless" (c: ^Sheets, p: Property, one: Calc_Size, depth := 0) -> (flat: Calc_Size) {
	flat = one
	#partial switch one.how {
	case .Nested:
		inner := side_read(c, p, one.basis)
		if !inner.ok || depth > NESTED_MOST {
			return {}
		}
		flat = calc_flatten(c, p, inner, depth + 1)
		if flat.ok {
			flat.sum, flat.ok = sum_put_in(c, one.sum, flat.sum, false)
		}
	case .Sum:
		basis := one.basis
		if one.in_percent {
			basis, flat.ok = sum_put_in(c, basis, {}, true)
		}
		if flat.ok {
			flat.sum, flat.ok = sum_put_in(c, one.sum, basis, false)
		}
		flat.how = .Sum if one.in_percent else .Any
		at := c.used
		add_text(c, "100%" if one.in_percent else "any")
		flat.basis = span(at, c.used)
	}
	return
}

// The same as texts_mix, for sizes of which at least one is a calc-size()
@(private)
calcs_mix :: proc "contextless" (c: ^Sheets, w: ^Writer, p: Property, a, b: Span, by: [2]f64) -> bool {
	x, y := side_read(c, p, a), side_read(c, p, b)
	if !x.ok || !y.ok {
		return false
	}
	is_same := x.how != .Sum && y.how != .Sum && text_of(c, x.basis) == text_of(c, y.basis)
	if !is_same && !(x.how == .Plain && y.how != .Sum) && !(y.how == .Plain && x.how != .Sum) {
		x, y = calc_flatten(c, p, x), calc_flatten(c, p, y)
		if !x.ok || !y.ok {
			return false
		}
	}
	x_free, y_free := x.how == .Plain || x.how == .Any, y.how == .Plain || y.how == .Any
	if !x_free && !y_free && text_of(c, x.basis) != text_of(c, y.basis) {
		// Two with one in the other each, of which that is the same, were made flat above
		return false
	}
	from := &y if x_free && !(y.how == .Plain) else &x
	out := from^
	at := c.used
	for side, i in ([2]Span{x.sum, y.sum}) {
		add_text(c, " + (" if i > 0 else "(")
		add_text(c, text_of(c, side))
		add_text(c, ") * ")
		add_number(c, math.floor(by[i] * 1e5 + 0.5) / 1e5) // as in `near`
	}
	out.sum = span(at, c.used)
	whole := calc_add(c, &out)
	one, _ := calc_read(c, Lengths(p), int(whole.at), int(whole.at + whole.count), nil) // adds up what can be
	if !one.ok {
		return false
	}
	write(w, text_of(c, calc_add(c, &one)))
	return !w.full && !c.cut
}
