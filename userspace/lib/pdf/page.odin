#+vet !unused-procedures
package lib_pdf

import "lib:dsa"

// The pages, 7.7.3, found once when the file is opened, as the size of each is wanted soon.

Page :: struct {
	object:    u32,
	resources: u32, // the object that has them: the page or one above it
	rotate:    u16, // clockwise: 0, 90, 180 or 270
	box:       [4]f32, // what is shown: left, bottom, right, top
}

PAGE_DEEP_MOST :: 64 // our choice

// A rectangle on a page as it is shown: in points, 1/72 inch, from the top left corner, with x0 <= x1 and y0 <= y1.
Box :: struct {
	x0, y0, x1, y1: f32,
}

@(private)
Node :: struct {
	at:     int, // in its /Kids
	kids:   Value, // kept, as a node can have thousands and would be read again for each
	mark:   int, // of the arena, in front of it
	// What it hands down. 7.7.3.4
	using page: Page,
	crop:   [4]f32,
}

@(private)
pages_read :: proc "contextless" (d: ^Document) -> Error {
	d.pages = nil
	root := find(d, get(d, d.trailer, "Root"), "Pages")
	if root.kind != .Reference {
		return .Damaged
	}
	for &e in d.entries {
		e.marks -= {.Node}
	}
	/* Nobody knows how many there will be, so they are put at the end of the memory, each in front of the one before,
	while the arena below them is still in use. */
	all := d.arena.memory
	defer if d.pages == nil {
		d.arena.memory = all
	}
	end := len(all) - int((uintptr(raw_data(all)) + uintptr(len(all))) % align_of(Page))
	count := 0
	stack := (^[PAGE_DEEP_MOST]Node)(raw_data(dsa.arena_push(&d.arena, size_of([PAGE_DEEP_MOST]Node), 16)))
	if stack == nil {
		return .Too_Large
	}
	mark := d.arena.used
	defer d.arena.used = mark - size_of([PAGE_DEEP_MOST]Node)
	letter := [4]f32{0, 0, 612, 792} // what most take where nothing is said
	depth := 0
	if node, is_page, ok := node_read(d, u32(min(root.number, f64(max(u32)))), {box = letter, crop = {0, 0, -1, -1}}); ok && !is_page {
		stack[0], depth = node, 1
		kids_take(d, &stack[0]) or_return
	}
	for depth > 0 {
		node := &stack[depth - 1]
		kid, ok := item_next(d, node.kids, &node.at)
		if !ok {
			d.arena.used = node.mark
			depth -= 1
			continue
		}
		if kid.kind != .Reference || kid.number >= f64(len(d.entries)) {
			continue
		}
		below, is_page, good := node_read(d, u32(kid.number), node^)
		if !good {
			continue
		}
		if !is_page {
			if depth < len(stack) {
				stack[depth] = below
				depth += 1
				kids_take(d, &stack[depth - 1]) or_return
			}
			continue
		}
		if count == PAGES_MOST {
			break
		}
		if end - (count + 1) * size_of(Page) < d.arena.used + 64 << 10 {
			return .Too_Large
		}
		count += 1
		([^]Page)(&raw_data(all)[end - count * size_of(Page)])[0] = page_of(below)
		d.arena.memory = all[:end - count * size_of(Page)]
	}
	if d.work <= 0 {
		return .Too_Complex
	}
	if count == 0 {
		return .No_Pages
	}
	d.pages = ([^]Page)(&raw_data(all)[end - count * size_of(Page)])[:count]
	for i in 0 ..< count / 2 {
		d.pages[i], d.pages[count - 1 - i] = d.pages[count - 1 - i], d.pages[i]
	}
	return .None
}

@(private)
kids_take :: proc "contextless" (d: ^Document, node: ^Node) -> Error {
	node.mark = d.arena.used
	kids := get(d, object_load(d, node.object), "Kids")
	node.kids = hold(d, kids)
	return .Too_Large if node.kids.kind == .None && kids.kind != .None else .None
}

// Looks at a page or a node above pages. Not ok if it is neither, or a node that was there before.
@(private)
node_read :: proc "contextless" (d: ^Document, object: u32, above: Node) -> (node: Node, is_page, ok: bool) {
	v := object_load(d, object)
	if v.kind != .Dict {
		return
	}
	node = above
	node.object, node.at = object, 0
	is_page = find(d, v, "Kids").kind == .None
	if !is_page {
		if .Node in d.entries[object].marks {
			return
		}
		d.entries[object].marks += {.Node}
	} else if type := find(d, v, "Type"); name_is(type, "Pages") {
		return // without any
	}
	if find(d, v, "Resources").kind != .None {
		node.resources = object
	}
	if r := get(d, v, "Rotate"); is_number(r) {
		node.rotate = u16((integer(r) % 360 + 360) % 360 / 90 * 90)
	}
	box_read(d, get(d, v, "MediaBox"), &node.box)
	box_read(d, get(d, v, "CropBox"), &node.crop)
	return node, is_page, true
}

// 7.9.5. The corners can be any two.
@(private)
box_read :: proc "contextless" (d: ^Document, v: Value, box: ^[4]f32) {
	n: [4]f64
	if numbers_get(d, v, n[:]) != 4 {
		return
	}
	for &x in n {
		x = clamp(x, -1e6, 1e6)
	}
	to := [4]f32{f32(min(n[0], n[2])), f32(min(n[1], n[3])), f32(max(n[0], n[2])), f32(max(n[1], n[3]))}
	if to[2] - to[0] >= 1 && to[3] - to[1] >= 1 {
		box^ = to
	}
}

@(private)
page_of :: proc "contextless" (node: Node) -> Page {
	page := node.page
	if node.crop[2] > node.crop[0] { // only what is in both. 14.11.2
		both := [4]f32{max(page.box[0], node.crop[0]), max(page.box[1], node.crop[1]), min(page.box[2], node.crop[2]), min(page.box[3], node.crop[3])}
		if both[2] - both[0] >= 1 && both[3] - both[1] >= 1 {
			page.box = both
		}
	}
	return page
}

page_count :: proc "contextless" (d: ^Document) -> int {
	return len(d.pages)
}

// In points, as the page is shown, so already turned. Pages count from 0; one that is not there has no size.
page_size :: proc "contextless" (d: ^Document, page: int) -> [2]f32 {
	if page < 0 || page >= len(d.pages) {
		return {}
	}
	p := &d.pages[page]
	size := [2]f32{p.box[2] - p.box[0], p.box[3] - p.box[1]}
	return size.yx if p.rotate % 180 == 90 else size
}

page_rotation :: proc "contextless" (d: ^Document, page: int) -> int {
	return int(d.pages[page].rotate) if page >= 0 && page < len(d.pages) else 0
}

// From the coordinates of a page's contents to where that is shown: points from the top left.
page_matrix :: proc "contextless" (p: Page) -> Matrix {
	x0, y0, x1, y1 := f64(p.box[0]), f64(p.box[1]), f64(p.box[2]), f64(p.box[3])
	switch p.rotate {
	case 90:  return {0, 1, 1, 0, -y0, -x0}
	case 180: return {-1, 0, 0, 1, x1, -y0}
	case 270: return {0, -1, -1, 0, y1, x1}
	}
	return {1, 0, 0, -1, -x0, y1}
}

// The smallest box around a rectangle that was moved.
@(private)
box_around :: proc "contextless" (m: Matrix, x0, y0, x1, y1: f64) -> Box {
	low, high := [2]f64{1e9, 1e9}, [2]f64{-1e9, -1e9}
	for corner in ([4][2]f64{{x0, y0}, {x1, y0}, {x0, y1}, {x1, y1}}) {
		p := matrix_point(m, corner.x, corner.y)
		low = {min(low.x, p.x), min(low.y, p.y)}
		high = {max(high.x, p.x), max(high.y, p.y)}
	}
	return {f32(low.x), f32(low.y), f32(high.x), f32(high.y)}
}

@(private)
page_resources :: proc "contextless" (d: ^Document, page: ^Page) -> Value {
	return get(d, object_load(d, page.resources), "Resources") if page.resources != 0 else {}
}

// The page that is an object, or -1.
@(private)
page_find :: proc "contextless" (d: ^Document, object: Value) -> int {
	charge(d, len(d.pages) / 4)
	for &p, i in d.pages {
		if f64(p.object) == object.number {
			return i
		}
	}
	return -1
}
