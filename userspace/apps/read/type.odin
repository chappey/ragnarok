package read

import "lib:draw"
import "lib:draw/font"
import "lib:ipc"

/*
Letters of several sizes from the proportional font and from the one with a fixed width, each drawn once and then
kept. Widths are in 1/64 of a pixel, so that a line is as long as its letters are and not as their rounded widths.
*/

GLYPHS_MOST :: 4096 // a power of two
GLYPH_BYTES :: 2 << 20 // our choice: for the pictures of all of them. Once it is full, all are drawn anew
WIDTHS      :: 0x250 // the letters whose width is looked up only once: those of Europe
STRONG      :: 32 // our choice: how much wider a letter is that is drawn twice

Type_Name :: enum u8 {
	Body,
	Title, // headings, by their level
	Section,
	Part,
	Code,
}

// Our choice: parts of the size of the body.
@(rodata)
PERCENTS := [Type_Name]i32 {
	.Body    = 100,
	.Title   = 175,
	.Section = 140,
	.Part    = 115,
	.Code    = 88,
}

Type :: struct {
	size:           i32,
	ascent, height: int, // of a line, in pixels, without any room between two
	hints:          [2]font.Hints, // of both fonts at that size
	widths:         [WIDTHS]u16, // 0xFFFF: not known yet
}

@(private = "file")
Glyph :: struct {
	key:           u32, // 0: a free place
	at:            u32,
	left, top:     i16,
	width, height: u16,
}

g_type: [Type_Name]Type
g_fonts: [2]font.Font // Sans, Mono
g_has_fonts: bool
@(private = "file")
g_glyph: [GLYPHS_MOST]Glyph
@(private = "file")
g_glyph_count: int
@(private = "file")
g_ink: [^]u8
@(private = "file")
g_ink_used: int
@(private = "file")
g_scratch: font.Scratch
@(private = "file")
g_ramp: struct {
	color, ground: u32,
	made:          bool,
	mixed:         [256]u32,
}

// Finds the fonts, once.
types_open :: proc "contextless" () -> bool {
	if !g_has_fonts {
		mono := ipc.font_request(.Mono)
		sans := ipc.font_request(.Sans)
		g_fonts[1] = font.open(mono) or_return
		g_fonts[0] = font.open(sans if sans != nil else mono) or_return
		g_ink = ipc.memory_new(GLYPH_BYTES)
		g_has_fonts = true
	}
	return true
}

types_size :: proc "contextless" (body: int) {
	if g_type[.Body].size == i32(body) {
		return
	}
	glyphs_clear()
	for &t, name in g_type {
		t.size = max(i32(body) * PERCENTS[name] / 100, 6)
		for &f, i in g_fonts {
			t.hints[i] = font.hints_make(&f, t.size, &g_scratch)
		}
		m := font.metrics(&g_fonts[1 if name == .Code else 0], t.size)
		t.ascent = int(m.ascent + 63) / 64
		t.height = t.ascent + int(m.descent + 63) / 64
		for &w in t.widths {
			w = 0xFFFF
		}
	}
}

@(private = "file")
glyphs_clear :: proc "contextless" () {
	for &g in g_glyph {
		g.key = 0
	}
	g_glyph_count, g_ink_used = 0, 0
}

// The font that has a letter: that with the fixed width knows more signs.
@(private = "file")
glyph_of :: proc "contextless" (name: Type_Name, char: rune) -> (which: int, glyph: u16) {
	if name != .Code {
		if glyph = font.glyph_find(&g_fonts[0], char); glyph != 0 {
			return 0, glyph
		}
	}
	return 1, font.glyph_find(&g_fonts[1], char)
}

char_width :: proc "contextless" (name: Type_Name, char: rune, strong: bool) -> int {
	t := &g_type[name]
	more := STRONG if strong else 0
	if char >= 0 && char < WIDTHS && t.widths[char] != 0xFFFF {
		return int(t.widths[char]) + more
	}
	which, glyph := glyph_of(name, char)
	width := font.advance(&g_fonts[which], glyph, t.size)
	if char >= 0 && char < WIDTHS {
		t.widths[char] = u16(clamp(width, 0, 0xFFFE))
	}
	return int(width) + more
}

// Draws one letter whose pen is at `x` on the baseline `y`.
char_put :: proc "contextless" (to: draw.Surface, name: Type_Name, x, y: int, char: rune, color, ground: u32, strong, leans: bool) {
	if char == ' ' || char == '\n' {
		return
	}
	g := glyph_get(name, char)
	if g == nil || g.width == 0 {
		return
	}
	if !g_ramp.made || g_ramp.color != color || g_ramp.ground != ground {
		g_ramp.color, g_ramp.ground, g_ramp.made = color, ground, true
		for &mixed, part in g_ramp.mixed {
			mixed = draw.blend(ground, color, u32(part))
		}
	}
	clip := to.clip
	for row in 0 ..< int(g.height) {
		at := y + int(g.top) + row
		if at < clip.y || at >= clip.y + clip.h {
			continue
		}
		left := x + int(g.left)
		if leans { // a fifth of the height above the baseline
			left += (y - at) / 5
		}
		cover := g_ink[int(g.at) + row * int(g.width):][:g.width]
		for i in 0 ..< (2 if strong else 1) {
			for column in max(clip.x - left - i, 0) ..< min(int(g.width), clip.x + clip.w - left - i) {
				if part := cover[column]; part != 0 {
					pixel := &to.pixels[at * to.pitch + left + i + column]
					pixel^ = g_ramp.mixed[part] if pixel^ == ground else draw.blend(pixel^, color, u32(part))
				}
			}
		}
	}
	if font.g_drawn != nil {
		t := &g_type[name]
		ink := draw.Rect{x + int(g.left), y + int(g.top), int(g.width), int(g.height)}
		font.g_drawn(to, {x, y - t.ascent, char_width(name, char, strong) >> 6, t.height}, char, ink, g_ink[g.at:][:int(g.width) * int(g.height)])
	}
}

@(private = "file")
glyph_get :: proc "contextless" (name: Type_Name, char: rune) -> ^Glyph {
	key := u32(name) << 24 | u32(char) & 0x1F_FFFF | 1 << 23
	place := key * 0x9E37_79B1 >> 20
	for {
		g := &g_glyph[place % GLYPHS_MOST]
		if g.key == key {
			return g
		}
		if g.key == 0 {
			break
		}
		place += 1
	}
	t := &g_type[name]
	which, glyph := glyph_of(name, char)
	for _ in 0 ..< 2 {
		hints := &t.hints[which] if char < 0x2500 || char > 0x259F else nil
		p, ok := font.glyph_draw(&g_fonts[which], glyph, t.size, hints, &g_scratch, g_ink[g_ink_used:GLYPH_BYTES])
		if g_glyph_count > GLYPHS_MOST / 2 || (!ok && g_ink_used > 0) {
			glyphs_clear()
			place = key * 0x9E37_79B1 >> 20
			continue
		}
		g := &g_glyph[place % GLYPHS_MOST]
		g^ = {key = key, at = u32(g_ink_used)}
		if ok {
			g.left, g.top, g.width, g.height = i16(p.left), i16(p.top), u16(p.width), u16(p.height)
			g_ink_used += len(p.pixels)
		}
		g_glyph_count += 1
		return g
	}
	return nil
}