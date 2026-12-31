/*
What a picture shows as text, for the bridge: while one is drawn that it has asked for, lib:draw/font names each character.
Of these only the ones count that can be seen once the picture is whole. Services 24.15
*/
// [doc:services/24#24]
package screen_text

import "lib:draw"
import "lib:dsa"
import "lib:draw/font"
import "lib:ipc"
import "lib:sys"
import "lib:text/utf8"

GLYPHS_MOST :: 16_384 // our choice: a screen full of small text

@(private)
Glyph :: struct {
	x, y:          i16,
	width, height: i16,
	character:     rune,
	order:         u32, // of drawing
	at:            u32, // a pixel with much ink, and how that looked once it was drawn
	pixel:         u32,
}

@(private)
g_glyphs: [^]Glyph // nil: nobody wants to know
@(private)
g_count: int
@(private)
g_cut: bool
@(private)
g_pixels: [^]u32

// Before a picture is drawn there. Does nothing unless the bridge has asked.
begin :: proc "contextless" (pixels: [^]u32) {
	if !ipc.shown_is_asked() {
		return
	}
	if g_glyphs == nil {
		// Only for as long as it takes. Without memory nobody is told, which is no reason to end.
		region, error := sys.region_new(PAGES)
		if error != .None {
			return
		}
		at, no_place := sys.region_map(region, {.Read, .Write})
		sys.handle_close(region)
		if no_place != .None {
			return
		}
		g_glyphs = ([^]Glyph)(at)
	}
	g_count, g_cut, g_pixels = 0, false, pixels
	font.g_drawn = glyph_add
}

// Once it is, and before it changes again.
end :: proc "contextless" () {
	if font.g_drawn == nil {
		return
	}
	font.g_drawn = nil
	if room := ipc.shown_room(); room != nil {
		count := pieces_write(room)
		ipc.shown_tell(u32(count), g_cut)
	} else {
		ipc.shown_tell(ipc.SHOWN_LOST, false)
	}
	sys.region_unmap(g_glyphs, PAGES)
	g_glyphs = nil
}

@(private)
PAGES :: u64(GLYPHS_MOST * size_of(Glyph) + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES

@(private)
glyph_add :: proc "contextless" (to: draw.Surface, cell: draw.Rect, character: rune, ink: draw.Rect, cover: []u8) {
	if to.pixels != g_pixels { // it goes somewhere else first, where its place means nothing
		return
	}
	seen := draw.intersect(ink, to.clip)
	most, nearest := 0, max(int)
	at, beside := 0, 0
	middle := ink.x + ink.w / 2
	for y in seen.y ..< seen.y + seen.h {
		for x in seen.x ..< seen.x + seen.w {
			part := cover[(y - ink.y) * ink.w + x - ink.x]
			// Not one at its side if there is another, as the next character can reach in there
			if good := int(part) * (ink.w - abs(x - middle)); good > most {
				most, at = good, y * to.pitch + x
			}
			if part == 0 && abs(x - middle) < nearest {
				nearest, beside = abs(x - middle), y * to.pitch + x
			}
		}
	}
	// Nothing of it is within the clip, or it has the color of its ground
	if most == 0 || nearest != max(int) && to.pixels[at] == to.pixels[beside] {
		return
	}
	if g_count == GLYPHS_MOST {
		g_cut = true
		return
	}
	g_glyphs[g_count] = {
		i16(cell.x), i16(cell.y), i16(cell.w), i16(cell.h),
		character, u32(g_count), u32(at), to.pixels[at],
	}
	g_count += 1
}

// All of them in the order of reading, as Shown_Pieces. Returns the bytes.
@(private)
pieces_write :: proc "contextless" (into: []u8) -> (count: int) {
	left := 0
	for g in g_glyphs[:g_count] {
		if g_pixels[g.at] == g.pixel { // else something was drawn over it
			g_glyphs[left] = g
			left += 1
		}
	}
	glyphs := g_glyphs[:left]
	dsa.sort(glyphs, proc "contextless" (a, b: ^Glyph) -> bool {
		return middle(a) < middle(b)
	})
	for len(glyphs) > 0 {
		// A line is what is no more than half of its height below the first
		n := 1
		for n < len(glyphs) && middle(&glyphs[n]) - middle(&glyphs[0]) <= int(glyphs[0].height) / 2 {
			n += 1
		}
		line := glyphs[:n]
		glyphs = glyphs[n:]
		dsa.sort(line, proc "contextless" (a, b: ^Glyph) -> bool {
			return a.x < b.x || a.x == b.x && a.order < b.order
		})
		fresh := true
		for len(line) > 0 {
			n = 1
			for n < len(line) && gap(&line[n - 1], &line[n]) < int(line[n - 1].height) {
				n += 1
			}
			bytes, ok := piece_write(into[count:], line[:n], fresh)
			if !ok {
				return
			}
			count += bytes
			line = line[n:]
			fresh = false
		}
	}
	return
}

@(private)
piece_write :: proc "contextless" (into: []u8, line: []Glyph, fresh: bool) -> (count: int, ok: bool) {
	HEAD :: size_of(ipc.Shown_Piece)
	piece := ipc.Shown_Piece{new_line = b8(fresh), x = line[0].x, y = line[0].y}
	right, bottom := int(piece.x), int(piece.y)
	count = HEAD
	for &g, i in line {
		// One space is a sixth of a line high at least, in any font that we have
		spaces := i > 0 && gap(&line[i - 1], &g) * 6 >= int(g.height)
		bytes, n := utf8.encode_rune(g.character)
		if count + n + 1 > len(into) || count + n + 1 > int(max(u16)) {
			g_cut = true
			return 0, false
		}
		if spaces {
			into[count] = ' '
			count += 1
		}
		count += copy(into[count:], bytes[:n])
		piece.y = min(piece.y, g.y)
		right, bottom = max(right, int(g.x) + int(g.width)), max(bottom, int(g.y) + int(g.height))
	}
	piece.count = u16(count - HEAD)
	piece.width, piece.height = u16(right - int(piece.x)), u16(bottom - int(piece.y))
	head := transmute([HEAD]u8)piece
	copy(into, head[:])
	return count, true
}

@(private)
middle :: proc "contextless" (g: ^Glyph) -> int {
	return int(g.y) + int(g.height) / 2
}

@(private)
gap :: proc "contextless" (a, b: ^Glyph) -> int {
	return int(b.x) - int(a.x) - int(a.width)
}