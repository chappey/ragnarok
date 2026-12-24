package glyphs

import "lib:draw"
import "lib:font"

/*
The coverage of glyphs that were drawn, so that the pointer, the keys and the wheel move over them without a look at an
outline. A Renderer keeps characters too, but some share one place there, and marks and the preview have none. Services 48.7
*/

SLOTS_MOST :: 1024 // our choice: more than there are cells in a large window
SIDE_MOST  :: 80 // pixels of the largest cell: a Renderer ends at 50 pixels for one em, which are 66 for a line

Look :: enum u8 {
	Plain,
	Mark, // drawn over the character before it, and so left of the pen
	Blank, // a space, or anything else that leaves no ink
}

Slot :: struct {
	owner: int, // index in g_slot_of
	look:  Look,
	box:   draw.Rect, // from the pen, on top of the line
	cover: [SIDE_MOST * SIDE_MOST]u8,
}

@(private = "file")
g_slots: [SLOTS_MOST]Slot
@(private = "file")
g_slot_of: [CHARACTERS_MOST + 1]u16 // 1 above the slot, or 0. By the index in g_all; the last is for what the font lacks
@(private = "file")
g_slot_next: int // the oldest, once all are taken
@(private = "file")
g_slot_size: i32 // what all of them were drawn for

// After g_glyphs has another size
slots_check :: proc "contextless" () {
	if g_slot_size != g_glyphs.size {
		g_slot_size, g_slot_next, g_slot_of = g_glyphs.size, 0, {}
		for &slot in g_slots {
			slot.owner = -1
		}
	}
}

// Good until the next call. What reaches out of a cell with this side is cut off.
slot_get :: proc "contextless" (character: rune, side: int) -> ^Slot {
	owner := set_find(&g_all, character)
	owner = owner if owner >= 0 else CHARACTERS_MOST
	if at := g_slot_of[owner]; at != 0 {
		return &g_slots[at - 1]
	}
	slot := &g_slots[g_slot_next]
	if slot.owner >= 0 {
		g_slot_of[slot.owner] = 0
	}
	g_slot_of[owner] = u16(g_slot_next + 1)
	g_slot_next = (g_slot_next + 1) % SLOTS_MOST
	slot.owner, slot.box = owner, {}
	slot.look = .Blank if is_blank(character) else .Mark if is_mark(character) else .Plain
	if slot.look == .Blank {
		return slot
	}
	// Lines and blocks stay as they are, as in every other window, and so do marks.
	hints := &g_glyphs.hints if slot.look == .Plain && (character < 0x2500 || character > 0x259F) else nil
	f := &g_glyphs.font
	p, ok := font.glyph_draw(f, font.glyph_find(f, character), g_glyphs.size, hints, &g_glyphs.scratch, g_coverage[:])
	if !ok {
		return slot
	}
	reach := min(side, SIDE_MOST)
	cell := draw.Rect{(g_glyphs.width - reach) / 2, (g_glyphs.height - reach) / 2, reach, reach}
	if slot.look == .Mark {
		cell.x -= g_glyphs.width
	}
	left, top := p.left, g_glyphs.baseline + p.top
	slot.box = draw.intersect({left, top, p.width, p.height}, cell)
	for row in 0 ..< slot.box.h {
		from := p.pixels[(slot.box.y - top + row) * p.width + slot.box.x - left:][:slot.box.w]
		copy(slot.cover[row * slot.box.w:], from)
	}
	return slot
}

// `x` is the pen, `y` the top of the line.
slot_draw :: proc "contextless" (to: draw.Surface, x, y: int, slot: ^Slot, color, ground: u32) {
	box := slot.box
	font.cover_put(&g_glyphs, to, x + box.x, y + box.y, slot.cover[:], box.w, box.h, color, ground)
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
		f := &g_glyphs.font
		ok: bool
		if p.bitmap, ok = font.glyph_draw(f, font.glyph_find(f, character), size, nil, &g_glyphs.scratch, p.cover[:]); !ok {
			p.bitmap = {}
		}
	}
	font.cover_put(&g_glyphs, to, x + p.left, y + p.top, p.pixels, p.width, p.height, color, ground)
}
