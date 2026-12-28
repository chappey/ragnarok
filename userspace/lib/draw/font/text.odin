#+vet !unused-procedures
package font

import "lib:draw"

// Text in a font whose characters all have the same width, drawn into a picture of 32-bit pixels.

SLOTS_MOST  :: 512 // characters kept
SLOTS_BYTES :: 512 * 1024 // of their coverage. Large text has fewer slots, not larger ones
SLOT_BYTES  :: 4096 // the largest: enough for 48 pixels for one em
#assert(SLOTS_BYTES / SLOT_BYTES >= 128) // so that no two characters of ASCII ever share a slot
RAMPS_MOST :: 64 // our choice: pairs of colors kept

// All mixtures of two colors
@(private)
Ramp :: struct {
	color, ground: u32,
	made:          bool,
	mixed:         [256]u32,
}

Renderer :: struct {
	font:          Font,
	hints:         Hints,
	size:          i32,
	width, height: int, // of a character's cell
	baseline:      int, // rows below its top
	margin:        int, // columns on each side of the cell that a character may reach into
	scratch:       Scratch,
	drawn:         [WIDTH_MOST * 16]u8, // a glyph before it is cut to its slot
	kept:          [SLOTS_MOST]rune,
	slots:         [SLOTS_BYTES]u8, // coverage of each cell and its margins, without gaps
	slot_count:    int, // that fit at this size
	ramps:         [RAMPS_MOST]Ramp,
}

// Called for each character once it is drawn, if set: its cell, and where its coverage is. Only lib:system/screen_text sets it, while
// somebody wants to know what a window shows, so without that it costs one comparison.
g_drawn: proc "contextless" (to: draw.Surface, cell: draw.Rect, character: rune, ink: draw.Rect, cover: []u8)

text_open :: proc "contextless" (t: ^Renderer, file: []u8, size: int) -> bool {
	t.font = open(file) or_return
	t.size = 0 // what it holds is of another font
	return text_resize(t, size)
}

// Goes on with the same font at another size. False if a character of it does not fit: then nothing changes.
text_resize :: proc "contextless" (t: ^Renderer, size: int) -> bool {
	if t.size == i32(size) && t.size != 0 {
		return true
	}
	m := metrics(&t.font, i32(size))
	width := int(advance(&t.font, glyph_find(&t.font, 'M'), i32(size)) + 32) / 64
	baseline := int(m.ascent + 63) / 64
	height := baseline + int(m.descent + m.line_gap + 63) / 64
	if width <= 0 || height <= 0 || (width + width / 2 * 2) * height > SLOT_BYTES {
		return false
	}
	t.size, t.width, t.height, t.baseline, t.margin = i32(size), width, height, baseline, width / 2
	t.slot_count = min(SLOTS_MOST, SLOTS_BYTES / ((width + 2 * t.margin) * height))
	t.hints = hints_make(&t.font, t.size, &t.scratch)
	for &character in t.kept {
		character = 0
	}
	return true
}

// The coverage of a character, row after row, each `width` and a margin on both sides.
@(private)
slot_get :: proc "contextless" (t: ^Renderer, character: rune) -> []u8 {
	character := character if character > 0 else ' '
	number := int(character) % max(t.slot_count, 1)
	pitch := t.width + 2 * t.margin
	bytes := pitch * t.height
	slot := t.slots[number * bytes:][:bytes]
	if t.kept[number] == character {
		return slot
	}
	t.kept[number] = character
	for &c in slot {
		c = 0
	}
	// Lines and blocks have to meet those of the next cell, so they stay where they are.
	hints := &t.hints if character < 0x2500 || character > 0x259F else nil
	if p, ok := glyph_draw(&t.font, glyph_find(&t.font, character), t.size, hints, &t.scratch, t.drawn[:]); ok {
		left, top := t.margin + p.left, t.baseline + p.top
		for row in max(0, -top) ..< min(p.height, t.height - top) {
			for column in max(0, -left) ..< min(p.width, pitch - left) {
				slot[(top + row) * pitch + left + column] = p.pixels[row * p.width + column]
			}
		}
	}
	return slot
}

@(private)
ramp_get :: proc "contextless" (t: ^Renderer, color, ground: u32) -> ^[256]u32 {
	ramp := &t.ramps[((color * 31 + ground * 17) >> 4) % RAMPS_MOST]
	if !ramp.made || ramp.color != color || ramp.ground != ground {
		ramp.color, ramp.ground, ramp.made = color, ground, true
		for &mixed, part in ramp.mixed {
			mixed = draw.blend(ground, color, u32(part))
		}
	}
	return &ramp.mixed
}

// Draws one character with its background, as far as the clip of the surface lets it.
text_put :: proc "contextless" (t: ^Renderer, to: draw.Surface, x, y: int, character: rune, color, ground: u32) {
	draw.fill(to, {x, y, t.width, t.height}, ground)
	ink_put(t, to, x, y, character, color, ground)
}

// Draws only the character, also where it reaches out of its cell. Most of what is there is `ground`.
// To keep all of a text, fill the ground of the whole of it first.
ink_put :: proc "contextless" (t: ^Renderer, to: draw.Surface, x, y: int, character: rune, color, ground: u32) {
	if character == ' ' || character == 0 {
		return
	}
	cover := slot_get(t, character)
	cover_put(t, to, x - t.margin, y, cover, t.width + 2 * t.margin, t.height, color, ground)
	if g_drawn != nil {
		g_drawn(to, {x, y, t.width, t.height}, character, {x - t.margin, y, t.width + 2 * t.margin, t.height}, cover)
	}
}

// Draws through coverage that the caller keeps, such as what glyph_draw gave. Its top left is at (x, y).
cover_put :: proc "contextless" (t: ^Renderer, to: draw.Surface, x, y: int, cover: []u8, width, height: int, color, ground: u32) {
	ramp := ramp_get(t, color, ground)
	r := draw.intersect({x, y, width, height}, to.clip)
	for row in r.y - y ..< r.y - y + r.h {
		for column in r.x - x ..< r.x - x + r.w {
			part := cover[row * width + column]
			if part == 0 {
				continue
			}
			pixel := &to.pixels[(y + row) * to.pitch + x + column]
			pixel^ = ramp[part] if pixel^ == ground else draw.blend(pixel^, color, u32(part))
		}
	}
}
