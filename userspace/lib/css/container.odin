#+vet !unused-procedures
package css

import "lib:html"

// Rules that count only where the box around an element has some size. https://www.w3.org/TR/css-contain-3/#container-queries
// Left out: style(). What a container is large is only known after the layout, which tells it with container_size and
// then asks for the styles again.

CONTAINERS_MOST :: 512 // our choice: in one page
QUERIES_MOST    :: 256 // our choice: different ones, in all sheets

// https://www.w3.org/TR/css-contain-3/#container-type
Contain :: enum u8 {
	None,
	Width,
	Both,
}

// An element that others can ask for its size. They stay the same as long as the page does, whatever the styles are.
@(private)
Container :: struct {
	node:    html.Ref,
	is_known: bool,
	is_seen:  bool, // by the layout that was just made
	w, h:    f32, // without its padding
}

@(private)
Query :: struct {
	name:      Span, // of the container, or empty
	condition: Span,
	outer:     u16, // the one around this one
	wide, tall: bool, // what it asks about
	seen:      u16, // the container that it was last held against, and what came out
	fits:      bool,
}

// The head of an @container as a number for Selector.query, or 0 if it can fit nothing.
// https://www.w3.org/TR/css-contain-3/#container-rule
@(private)
query_add :: proc "contextless" (c: ^Sheets, from, to: int) -> u16 {
	q := Query{outer = c.query}
	r := Reader{c, from, to}
	ahead := r
	if t := next_solid(&ahead); t.kind == .Ident {
		word := text_of(c, t.text)
		if html.same(word, "none") || html.same(word, "and") || html.same(word, "or") {
			return 0
		}
		if !html.same(word, "not") {
			q.name = t.text
			r = ahead
		}
	}
	q.condition = trimmed(c, r.at, to)
	for {
		t := next_solid(&r)
		if t.kind == .End {
			break
		}
		if t.kind != .Ident {
			continue
		}
		name := text_of(c, t.text)
		if len(name) > 4 && (html.same(name[:4], "min-") || html.same(name[:4], "max-")) {
			name = name[4:]
		}
		q.wide |= html.same(name, "width") || html.same(name, "inline-size")
		q.tall |= html.same(name, "height") || html.same(name, "block-size") || html.same(name, "aspect-ratio") || html.same(name, "orientation")
	}
	if q.condition.count == 0 && q.name.count == 0 {
		return 0
	}
	for i in 1 ..< c.query_count {
		one := &c.queries[i]
		if one.outer == q.outer && text_of(c, one.name) == text_of(c, q.name) && text_of(c, one.condition) == text_of(c, q.condition) {
			return u16(i)
		}
	}
	if c.query_count == QUERIES_MOST {
		c.cut = true
		return 0
	}
	c.queries[c.query_count] = q
	c.query_count += 1
	return u16(c.query_count - 1)
}

// Whether a rule counts for what is in `from`, or for its ::before. Each query looks for a container of its own.
@(private)
query_fits :: proc "contextless" (c: ^Sheets, number: u16, from: Id) -> bool {
	for at := number; at != 0; at = c.queries[at].outer {
		query_one_fits(c, &c.queries[at], from) or_return
	}
	return true
}

@(private)
query_one_fits :: proc "contextless" (c: ^Sheets, q: ^Query, from: Id) -> bool {
	for id := from; c.d.nodes[id].kind == .Element; id = c.d.nodes[id].parent {
		s := style_of(c, id)
		r := rare_of(c, s)
		if s.rare == 0 || q.wide && r.contains == .None || q.tall && r.contains != .Both {
			continue
		}
		if q.name.count > 0 && !name_in(c, r.container_name, text_of(c, q.name)) || q.name.count == 0 && r.contains == .None {
			continue
		}
		if q.condition.count == 0 {
			return true
		}
		if r.container == 0 {
			return false
		}
		if q.seen != r.container {
			one := &c.containers[r.container]
			around := Around{one.w, one.h, {s.size, c.root_size, line_of(s), s.near}, true}
			reader := Reader{c, int(q.condition.at), int(q.condition.at + q.condition.count)}
			fits, known := condition_fits(&reader, &around, 0)
			q.seen, q.fits = r.container, fits && known && one.is_known
		}
		return q.fits
	}
	return false
}

@(private)
name_in :: proc "contextless" (c: ^Sheets, names: Span, name: string) -> bool {
	r := Reader{c, int(names.at), int(names.at + names.count)}
	for {
		t := next_solid(&r)
		if t.kind != .Ident {
			return false
		}
		if text_of(c, t.text) == name {
			return true
		}
	}
}

// A condition, up to the end. What is not known stays so with a `not`, but a true `or` beside it is enough.
// https://www.w3.org/TR/mediaqueries-4/#evaluating
@(private)
condition_fits :: proc "contextless" (r: ^Reader, around: ^Around, depth: int) -> (fits, known: bool) {
	c := r.c
	inverted, either := false, false
	for count := 0; depth <= DEPTH_MOST; {
		t := next_solid(r)
		one, sure := false, false
		#partial switch t.kind {
		case .End: return fits, known
		case .Ident:
			word := text_of(c, t.text)
			switch {
			case html.same(word, "not"): inverted = true
			case html.same(word, "and"): either = false
			case html.same(word, "or"):  either = true
			case: return false, false
			}
			continue
		case .Function: block_skip(r)
		case .Open:
			inside := r.at
			block_skip(r)
			part := Reader{c, inside, r.at}
			ahead := part
			first := next_solid(&ahead)
			if first.kind == .Open || first.kind == .Function || first.kind == .Ident && html.same(text_of(c, first.text), "not") {
				part.end = max(r.at - 1, inside)
				one, sure = condition_fits(&part, around, depth + 1)
			} else {
				one, sure = feature_fits(&part, depth, around)
			}
		case: return false, false
		}
		one = sure && one != inverted
		inverted = false
		switch {
		case count == 0: fits, known = one, sure
		case either: fits, known = fits || one, known && sure || fits || one
		case: fits, known = fits && one, known && sure || known && !fits || sure && !one
		}
		count += 1
	}
	return false, false
}

// The place of an element in Sheets.containers, or 0 if there is no room
@(private)
container_of :: proc "contextless" (c: ^Sheets, id: Id) -> u16 {
	whose := html.ref_of(c.d, id)
	for i in 1 ..< c.container_count {
		if c.containers[i].node == whose {
			return u16(i)
		}
	}
	if c.container_count == CONTAINERS_MOST {
		return 0
	}
	c.containers[c.container_count] = {node = whose}
	c.container_count += 1
	return u16(c.container_count - 1)
}

// Says how large a container is inside. True if some style depends on it that was made with another size.
container_size :: proc "contextless" (c: ^Sheets, number: u16, w, h: f32) -> bool {
	one := &c.containers[number]
	one.is_seen = true
	if number == 0 || one.is_known && abs(one.w - w) < 0.01 && abs(one.h - h) < 0.01 {
		return false
	}
	one.w, one.h, one.is_known = w, h, true
	return c.query_count > 1 || c.has_near
}

// After `container_size` was called for all that have a box: any other one has no size any more.
containers_end :: proc "contextless" (c: ^Sheets) -> (changed: bool) {
	for &one in c.containers[1:c.container_count] {
		if one.is_known && !one.is_seen {
			one.is_known = false
			changed = c.query_count > 1 || c.has_near
		}
		one.is_seen = false
	}
	return
}

// Behind the name of a property that is set apart from the others by a / : container: a b / inline-size
// https://www.w3.org/TR/css-contain-3/#container-shorthand
@(private)
container_read :: proc "contextless" (c: ^Sheets, from, to: int) -> bool {
	r := Reader{c, from, to}
	middle, behind := to, to
	for {
		t := next_solid(&r)
		if t.kind == .End {
			break
		}
		if t.kind == .Delim && t.char == '/' {
			middle, behind = int(t.at), r.at
			break
		}
	}
	names := names_check(c, from, middle, false) or_return
	type := Contain.None
	if behind < to {
		type = contain_read(c, behind, to) or_return
	} else if middle < to {
		return false
	}
	put(c, of_other(.Container_Name), {kind = .Text, span = names})
	put(c, of_other(.Container_Type), {kind = .Number, number = f32(type)})
	return true
}

@(private)
contain_read :: proc "contextless" (c: ^Sheets, from, to: int) -> (type: Contain, ok: bool) {
	r := Reader{c, from, to}
	t := next_solid(&r)
	if t.kind != .Ident || next_solid(&r).kind != .End {
		return
	}
	name := text_of(c, t.text)
	switch {
	case html.same(name, "normal"):      return .None, true
	case html.same(name, "inline-size"): return .Width, true
	case html.same(name, "size"):        return .Both, true
	}
	return
}

// The size that cqw and its like are parts of. Without a container it is that of the window.
// https://www.w3.org/TR/css-contain-3/#container-lengths
@(private)
near_size :: proc "contextless" (c: ^Sheets, near: [2]u16) -> (w, h: f32) {
	w, h = c.width, c.height
	c.has_near |= near[0] != 0
	if one := &c.containers[near[0]]; near[0] != 0 && one.is_known {
		w = one.w
	}
	if one := &c.containers[near[1]]; near[1] != 0 && one.is_known {
		h = one.h
	}
	return
}
