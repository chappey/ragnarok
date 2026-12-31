package glyphs

import "lib:draw"
import "lib:draw/font"
import "lib:ipc"
import "lib:ui/theme"

/*
The font that the characters are from, and the coverage of glyphs that were drawn, so that the pointer, the keys and the
wheel move over them without a look at an outline. A Renderer keeps characters too, but some share one place there, all
have one width, and marks and the preview have none. [doc:services/48-glyphs#48] (48.7)
*/

Face :: enum u8 {
	Mono,
	Sans,
	Serif,
}

g_face: Face
g_font: font.Font
@(private = "file")
g_hints: font.Hints
@(private = "file")
g_files: [Face][]u8 // those that were asked for

// Takes another font. False if it is not there: then all stays as it is. The slots and g_all have to be made again.
face_open :: proc "contextless" (face: Face) -> bool {
	if g_files[face] == nil {
		if face == .Mono {
			g_files[face] = ipc.font_map()
		} else {
			g_files[face] = ipc.font_request(.Sans if face == .Sans else .Serif)
		}
	}
	f := font.open(g_files[face]) or_return
	g_face, g_font, g_slot_size = face, f, 0
	g_previews[0].size, g_previews[1].size = 0, 0
	return true
}

// -- The cells --

COVER_BYTES :: 8 << 20 // our choice: all characters of a font, in cells of up to 58 pixels
SIDE_MOST   :: 80 // pixels of the largest cell: a Renderer ends at 50 pixels for one em, which are 66 for a line

Look :: enum u8 {
	Plain,
	Mark, // drawn over the character before it, and so left of the pen
	Blank, // a space, or anything else that leaves no ink
}

Slot :: struct {
	owner: int, // index in g_slot_of
	look:  Look,
	width: int, // how far the pen moves
	box:   draw.Rect, // from the pen, on top of the line
	cover: []u8,
}

@(private = "file")
g_cover: []u8 // of all slots at this size, at most COVER_BYTES
@(private = "file")
g_slots: [CHARACTERS_MOST]Slot
@(private = "file")
g_slot_of: [CHARACTERS_MOST + 1]u16 // 1 above the slot, or 0. By the index in g_all; the last is for what the font lacks
@(private = "file")
g_slot_count: int // that there is memory for at this size
@(private = "file")
g_slot_next: int // the oldest, once all are taken
@(private = "file")
g_slot_size: i32 // what all of them were drawn for. 0: another font
@(private = "file")
g_side: int // pixels of a slot, both ways

// After g_glyphs has another size
slots_check :: proc "contextless" () {
	if g_slot_size == g_glyphs.size {
		return
	}
	g_slot_size, g_slot_next, g_slot_of = g_glyphs.size, 0, {}
	g_side = clamp(g_glyphs.height + theme.GAP_OUT, 1, SIDE_MOST)
	g_slot_count = min(g_all.count + 1, CHARACTERS_MOST, COVER_BYTES / (g_side * g_side)) // one for what the font lacks
	if g_cover != nil {
		ipc.memory_free(raw_data(g_cover), len(g_cover))
	}
	bytes := g_slot_count * g_side * g_side
	g_cover = ipc.memory_new(bytes)[:bytes]
	g_hints = font.hints_make(&g_font, g_slot_size, &g_glyphs.scratch)
	for &slot in g_slots {
		slot.owner = -1
	}
}

// Good until the next call. What reaches out of a cell is cut off.
slot_get :: proc "contextless" (character: rune) -> ^Slot {
	owner := set_find(&g_all, character)
	owner = owner if owner >= 0 else CHARACTERS_MOST
	if at := g_slot_of[owner]; at != 0 {
		return &g_slots[at - 1]
	}
	number, bytes := g_slot_next, g_side * g_side
	slot := &g_slots[number]
	if slot.owner >= 0 {
		g_slot_of[slot.owner] = 0
	}
	g_slot_of[owner] = u16(number + 1)
	g_slot_next = (number + 1) % g_slot_count
	glyph := font.glyph_find(&g_font, character)
	slot.owner, slot.box, slot.cover = owner, {}, g_cover[number * bytes:][:bytes]
	slot.width = int(font.advance(&g_font, glyph, g_slot_size) + 32) / 64
	slot.look = .Blank if is_blank(character) else .Mark if is_mark(character) else .Plain
	if slot.look == .Blank {
		return slot
	}
	// Lines and blocks stay as they are, as in every other window, and so do marks.
	hints := &g_hints if slot.look == .Plain && (character < 0x2500 || character > 0x259F) else nil
	p, ok := font.glyph_draw(&g_font, glyph, g_slot_size, hints, &g_glyphs.scratch, g_coverage[:])
	if !ok {
		return slot
	}
	cell := draw.Rect{(slot.width - g_side) / 2, (g_glyphs.height - g_side) / 2, g_side, g_side}
	if slot.look == .Mark { // its circle is about as wide as that
		cell.x -= g_glyphs.width / 2
	}
	left, top := p.left, g_glyphs.baseline + p.top
	if slot.look == .Mark {
		left = mark_left(p, g_slot_size)
	}
	slot.box = draw.intersect({left, top, p.width, p.height}, cell)
	for row in 0 ..< slot.box.h {
		from := p.pixels[(slot.box.y - top + row) * p.width + slot.box.x - left:][:slot.box.w]
		copy(slot.cover[row * slot.box.w:], from)
	}
	return slot
}

// Where a mark begins, from the pen. Most lie left of it, over what came before, but some only say in other tables where
// they belong: those go to the middle of the circle.
@(private = "file")
mark_left :: proc "contextless" (p: font.Bitmap, size: i32) -> int {
	if p.left + p.width / 2 <= 0 {
		return p.left
	}
	return -(int(font.advance(&g_font, font.glyph_find(&g_font, MARKED), size)) / 64 + p.width) / 2
}

// `x` is the pen, `y` the top of the line.
@(private = "file")
slot_draw :: proc "contextless" (to: draw.Surface, x, y: int, slot: ^Slot, color, ground: u32) {
	box := slot.box
	font.cover_put(&g_glyphs, to, x + box.x, y + box.y, slot.cover, box.w, box.h, color, ground)
}

// A character in the middle of a cell. A mark is on a circle in the other color, if the font has one.
glyph_put :: proc "contextless" (to: draw.Surface, r: draw.Rect, character: rune, color, weak, ground: u32) {
	to := to
	to = draw.clipped(to, r)
	slot := slot_get(character)
	y := r.y + (r.h - g_glyphs.height) / 2
	switch slot.look {
	case .Plain: slot_draw(to, r.x + (r.w - slot.width) / 2, y, slot, color, ground)
	case .Mark:
		x := r.x + r.w / 2
		if set_find(&g_all, MARKED) >= 0 {
			circle := slot_get(MARKED)
			x -= circle.width / 2
			slot_draw(to, x, y, circle, weak, ground)
			x += circle.width
		}
		slot_draw(to, x, y, slot_get(character), color, ground)
	case .Blank:
		side := g_glyphs.width / 2
		draw.stroke(to, {r.x + (r.w - side) / 2, r.y + (r.h - side) / 2, side, side}, 1, theme.MUTED)
	}
}

// -- The preview --

Preview :: struct {
	character:    rune,
	size:         i32, // 0 for none
	using bitmap: font.Bitmap,
	cover:        [GLYPH_BYTES]u8,
}

@(private = "file")
g_previews: [2]Preview // the picked character, and the circle below a mark

// Of any size and reach. `x` is the pen, `y` the baseline.
preview_glyph :: proc "contextless" (to: draw.Surface, x, y: int, size: i32, character: rune, color, ground: u32) {
	p := &g_previews[1 if character == MARKED else 0]
	if p.character != character || p.size != size {
		p.character, p.size = character, size
		ok: bool
		if p.bitmap, ok = font.glyph_draw(&g_font, font.glyph_find(&g_font, character), size, nil, &g_glyphs.scratch, p.cover[:]); !ok {
			p.bitmap = {}
		}
		if is_mark(character) {
			p.left = mark_left(p.bitmap, size)
		}
	}
	font.cover_put(&g_glyphs, to, x + p.left, y + p.top, p.pixels, p.width, p.height, color, ground)
}