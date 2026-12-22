package font

// Text in a font whose characters all have the same width, drawn into a picture of 32-bit pixels.

SLOTS_MOST :: 512 // characters kept
CELL_BYTES :: 4096 // enough for 64 pixels for one em

Renderer :: struct {
	font:          Font,
	size:          i32,
	width, height: int, // of a character's cell
	baseline:      int, // rows below its top
	scratch:          Scratch,
	drawn:         [WIDTH_MOST * 16]u8, // a glyph before it is cut to its cell
	kept:          [SLOTS_MOST]rune,
	cells:         [SLOTS_MOST][CELL_BYTES]u8, // coverage
}

Target :: struct {
	pixels:        [^]u32,
	pitch:         int,
	width, height: int,
}

text_open :: proc "contextless" (t: ^Renderer, file: []u8, size: int) -> bool {
	t.font = open(file) or_return
	t.size = i32(size)
	m := metrics(&t.font, t.size)
	t.width = int(advance(&t.font, glyph_find(&t.font, 'M'), t.size) + 32) / 64
	t.baseline = int(m.ascent + 63) / 64
	t.height = t.baseline + int(m.descent + m.line_gap + 63) / 64
	return t.width > 0 && t.height > 0 && t.width * t.height <= CELL_BYTES
}

// Draws one character, with its background, where that is inside the target.
text_put :: proc "contextless" (t: ^Renderer, to: Target, x, y: int, character: rune, color, ground: u32) {
	character := character if character > 0 else ' '
	slot := int(character) % SLOTS_MOST
	cell := t.cells[slot][:t.width * t.height]
	if t.kept[slot] != character {
		t.kept[slot] = character
		for &c in cell {
			c = 0
		}
		if p, ok := draw(&t.font, glyph_find(&t.font, character), t.size, &t.scratch, t.drawn[:]); ok {
			for row in max(0, -t.baseline - p.top) ..< min(p.height, t.height - t.baseline - p.top) {
				for column in max(0, -p.left) ..< min(p.width, t.width - p.left) {
					cell[(t.baseline + p.top + row) * t.width + p.left + column] = p.pixels[row * p.stride + column]
				}
			}
		}
	}
	for row in max(0, -y) ..< min(t.height, to.height - y) {
		for column in max(0, -x) ..< min(t.width, to.width - x) {
			to.pixels[(y + row) * to.pitch + x + column] = blend(ground, color, u32(cell[row * t.width + column]))
		}
	}
}

// `part` of 255 of `b` over `a`.
blend :: proc "contextless" (a, b, part: u32) -> u32 {
	if part == 0 || part == 255 {
		return b if part != 0 else a
	}
	outer := (a & 0xFF00FF) * (255 - part) + (b & 0xFF00FF) * part + 0x800080
	green := (a >> 8 & 0xFF) * (255 - part) + (b >> 8 & 0xFF) * part + 0x80
	return outer >> 8 & 0xFF00FF | green & 0xFF00
}
