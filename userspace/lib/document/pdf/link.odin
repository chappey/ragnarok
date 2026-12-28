#+vet !unused-procedures
package lib_pdf

import "lib:dsa"

// What leads to places in the file: destinations, 12.3.2, the outline, 12.3.3, and links on a page, 12.5.6.5.

Target_Kind :: enum u8 {
	None, // to nowhere, or to what is not there
	Page,
	Uri, // out of the file, which nobody here follows
	Other, // another file, or something to do. The same
}

Target :: struct {
	kind:         Target_Kind,
	page:         int,
	x, y:         f32, // on the page as it is shown, in points from its top left; the corner itself if nothing is said
	has_x, has_y: bool,
}

NAMES_DEEP_MOST :: 32 // our choice

// What a destination means: where it is, or its name.
@(private)
target_read :: proc "contextless" (d: ^Document, value: Value) -> (t: Target) {
	v := value
	for _ in 0 ..< 4 { // a name leads to a dictionary, and that to an array
		#partial switch v.kind {
		case .Name, .String, .Hex: v = name_find(d, v)
		case .Dict:                v = get(d, v, "D")
		}
	}
	at := 0
	first, ok := item_next(d, v, &at)
	if !ok {
		return
	}
	page := page_find(d, first) if first.kind == .Reference else integer(first, -1)
	if page < 0 || page >= len(d.pages) {
		return
	}
	t.kind, t.page = .Page, page
	how, _ := item_next(d, v, &at)
	n: [4]Value // left, bottom, right, top
	places: string // of the numbers that follow in there
	buffer: [8]u8
	switch name_text(how, buffer[:]) {
	case "XYZ":           places = "\x00\x03"
	case "FitH", "FitBH": places = "\x03"
	case "FitV", "FitBV": places = "\x00"
	case "FitR":          places = "\x00\x01\x02\x03"
	}
	for i in 0 ..< len(places) {
		n[places[i]], _ = item_get(d, v, &at)
	}
	p := d.pages[page]
	x, y := f64(p.box[0]), f64(p.box[3])
	x = n[0].number if is_number(n[0]) else x
	y = n[3].number if is_number(n[3]) else y
	to := matrix_point(page_matrix(p), clamp(x, -1e6, 1e6), clamp(y, -1e6, 1e6))
	size := page_size(d, page)
	t.x, t.y = clamp(f32(to.x), 0, size.x), clamp(f32(to.y), 0, size.y)
	t.has_x, t.has_y = is_number(n[0]), is_number(n[3])
	if p.rotate % 180 == 90 {
		t.has_x, t.has_y = t.has_y, t.has_x
	}
	return
}

// The destination with a name: in the catalog, or by the tree of names. 12.3.2.3, 7.9.6
@(private)
name_find :: proc "contextless" (d: ^Document, wanted: Value) -> Value {
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	name := string_open(d, hold(d, wanted))
	catalog := get(d, d.trailer, "Root")
	if name.kind == .Name {
		dests := get(d, catalog, "Dests")
		at := 0
		for key, v in entry_next(d, dests, &at) {
			if text_compare(key, name) == 0 {
				return resolve(d, v)
			}
		}
	}
	node := get(d, get(d, get(d, d.trailer, "Root"), "Names"), "Dests")
	down: for _ in 0 ..< NAMES_DEEP_MOST {
		at := 0
		if names := get(d, node, "Names"); names.kind == .Array {
			for {
				key := item_next(d, names, &at) or_break
				v := item_next(d, names, &at) or_break
				if key.kind == .Reference {
					key = resolve(d, key)
				}
				if is_text(key) && text_order(d, key, name) == 0 {
					return resolve(d, v)
				}
			}
			break
		}
		kids := hold(d, get(d, node, "Kids"))
		for kid in item_get(d, kids, &at) {
			limits := get(d, kid, "Limits")
			limits_at := 0
			low, _ := item_get(d, limits, &limits_at)
			high, _ := item_get(d, limits, &limits_at)
			if !is_text(low) || !is_text(high) || (text_order(d, low, name) <= 0 && text_order(d, high, name) >= 0) {
				node = kid
				continue down
			}
		}
		break
	}
	return {}
}

// The same as text_compare for one that may be encrypted, and one that is not.
@(private)
text_order :: proc "contextless" (d: ^Document, sealed, name: Value) -> int {
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	return text_compare(string_open(d, sealed), name)
}

// Where a link or an entry of the outline goes. The address of a Uri goes into the buffer.
@(private)
target_of :: proc "contextless" (d: ^Document, object: Value, buffer: []u8) -> (t: Target, uri: string) {
	if dest := get(d, object, "Dest"); dest.kind != .None {
		return target_read(d, dest), ""
	}
	action := get(d, object, "A")
	kind := get(d, action, "S")
	switch {
	case name_is(kind, "GoTo"): t = target_read(d, get(d, action, "D")) // 12.6.4.2
	case name_is(kind, "URI"): // 12.6.4
		t.kind = .Uri
		temp := dsa.arena_temp_begin(&d.arena)
		defer dsa.arena_temp_end(temp)
		v := string_open(d, get(d, action, "URI"))
		at, count := 0, 0
		for c in string_byte(v, &at) {
			if count == len(buffer) {
				break
			}
			if c > ' ' && c < 0x7F { // it has nothing else
				buffer[count] = c
				count += 1
			}
		}
		uri = string(buffer[:count])
	case kind.kind == .Name: t.kind = .Other
	}
	return
}

// -- The outline --

OUTLINE_DEEP_MOST :: 32 // our choice

Outline :: struct {
	next:  [OUTLINE_DEEP_MOST]u32, // the object to go on with at each level, or 0
	depth: int,
}

Outline_Entry :: struct {
	level:  int, // from 0
	title:  string, // in the buffer of the caller
	target: Target,
}

/*
Goes through the outline from top to bottom:

	outline := pdf.outline_begin(&d)
	for entry in pdf.outline_next(&d, &outline, buffer[:]) {}

One at a time, as beginning again forgets what was seen.
*/
outline_begin :: proc "contextless" (d: ^Document) -> (o: Outline) {
	work_begin(d, WORK_PAGE)
	for &e in d.entries {
		e.marks -= {.Outline}
	}
	o.next[0] = object_number(d, find(d, get(d, get(d, d.trailer, "Root"), "Outlines"), "First"))
	o.depth = 1
	return
}

outline_next :: proc "contextless" (d: ^Document, o: ^Outline, buffer: []u8) -> (entry: Outline_Entry, ok: bool) {
	d.nesting = 0
	for o.depth > 0 {
		object := o.next[o.depth - 1]
		if object == 0 || .Outline in d.entries[object].marks {
			o.depth -= 1
			continue
		}
		d.entries[object].marks += {.Outline}
		v := object_load(d, object)
		o.next[o.depth - 1] = object_number(d, find(d, v, "Next"))
		if v.kind != .Dict {
			continue
		}
		temp := dsa.arena_temp_begin(&d.arena)
		entry = {level = o.depth - 1, title = text_decode(string_open(d, get(d, v, "Title")), buffer)}
		dsa.arena_temp_end(temp)
		first := object_number(d, find(d, v, "First"))
		nowhere: [0]u8
		entry.target, _ = target_of(d, v, nowhere[:])
		if first != 0 && o.depth < len(o.next) {
			o.next[o.depth] = first
			o.depth += 1
		}
		return entry, true
	}
	return
}

// The object of a reference, or 0.
@(private)
object_number :: proc "contextless" (d: ^Document, v: Value) -> u32 {
	return u32(v.number) if v.kind == .Reference && v.number < f64(len(d.entries)) else 0
}

// -- Links --

Link :: struct {
	box:    Box,
	target: Target,
	uri:    string, // in the buffer of the caller
}

Links :: struct {
	list: Value,
	at:   int,
	page: int,
	temp: dsa.Temp_Arena,
}

/*
Goes through the links of a page:

	links := pdf.links_begin(&d, page)
	for link in pdf.link_next(&d, &links, buffer[:]) {}
	pdf.links_end(&links)

Nothing else may use the document until the end. One budget of work is for all of them together.
*/
links_begin :: proc "contextless" (d: ^Document, page: int) -> (l: Links) {
	work_begin(d, WORK_PAGE)
	l.temp = dsa.arena_temp_begin(&d.arena)
	if page >= 0 && page < len(d.pages) {
		l.page = page
		l.list = hold(d, get(d, object_load(d, d.pages[page].object), "Annots"))
	}
	return
}

links_end :: proc "contextless" (l: ^Links) {
	dsa.arena_temp_end(l.temp)
}

link_next :: proc "contextless" (d: ^Document, l: ^Links, buffer: []u8) -> (link: Link, ok: bool) {
	if l.list.kind != .Array {
		return
	}
	p := d.pages[l.page]
	for {
		v := item_get(d, l.list, &l.at) or_return
		if !name_is(get(d, v, "Subtype"), "Link") {
			continue
		}
		n: [4]f64
		if numbers_get(d, get(d, v, "Rect"), n[:]) != 4 {
			continue
		}
		for &x in n {
			x = clamp(x, -1e6, 1e6)
		}
		link.box = box_around(page_matrix(p), n[0], n[1], n[2], n[3])
		link.target, link.uri = target_of(d, v, buffer)
		return link, true
	}
}
