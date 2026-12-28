package solitaire

import "lib:draw"
import "lib:draw/font"
import "lib:math"
import "lib:ui/app"
import "lib:ui/theme"

// What a card looks like, at any size. The suits are shapes made here, since the font is too small for the large
// ones and has them with the thin strokes of text.

PAPER     :: u32(0xF3F0E8) // our choice, as are all of these
EDGE      :: u32(0x8E8B84)
RED       :: u32(0xC6303E)
BLACK     :: u32(0x26282E)
BACK_LINE :: u32(0x5C7AB8)
SIDE_MOST :: 160 // pixels, of a suit

// How much of each pixel a suit covers, for one size.
Mask :: struct {
	side:  int,
	cover: [Suit][SIDE_MOST * SIDE_MOST]u8,
}

// The measures of a card, all from its width.
Face :: struct {
	w, h:   int,
	margin: int, // to the rank and the small suit
	strip:  int, // the height that shows both
	radius: int,
}

g_face: Face
g_ranks: font.Renderer // the font at the size of the ranks
g_small, g_large: Mask

@(rodata)
RANK_NAMES := [RANKS]string{"A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K"}

face_resize :: proc "contextless" (w: int) {
	if g_face.w == w {
		return
	}
	g_ranks.font = app.g_grid.renderer.font
	size := clamp(w * 28 / 100, 11, 48)
	for !font.text_resize(&g_ranks, size) && size > 8 {
		size -= 1
	}
	capital := size * 73 / 100 // the height of a capital in this font
	g_face = {w = w, h = w * 7 / 5, margin = max(w / 12, 2), radius = clamp(w / 12, 2, 12)}
	g_face.strip = capital + 2 * g_face.margin
	mask_make(&g_small, capital + capital / 8)
	mask_make(&g_large, w * 54 / 100)
}

mask_make :: proc "contextless" (m: ^Mask, side: int) {
	FINE :: 8 // samples of a pixel, each way
	m.side = clamp(side, 1, SIDE_MOST)
	scale := 2 / f32(m.side * FINE)
	for &cover, suit in m.cover {
		for &part, at in cover[:m.side * m.side] {
			count := 0
			for i in 0 ..< FINE * FINE {
				x := f32(at % m.side * FINE + i % FINE) + 0.5
				y := f32(at / m.side * FINE + i / FINE) + 0.5
				count += 1 if suit_has(suit, x * scale - 1, y * scale - 1) else 0
			}
			part = u8(count * 255 / (FINE * FINE))
		}
	}
}

// If a point is inside, in a square from -1 to 1 with y downwards.
suit_has :: proc "contextless" (suit: Suit, x, y: f32) -> bool {
	stem :: proc "contextless" (x, y: f32) -> bool {
		t := (y - 0.1) / 0.9
		return t >= 0 && abs(x) <= 0.06 + 0.32 * t * t * t
	}
	// The heart (x^2 + y^2 - 1)^3 = x^2 y^3, with y upwards
	heart :: proc "contextless" (x, y: f32) -> bool {
		a := x * x + y * y - 1
		return a * a * a <= x * x * y * y * y
	}
	circle :: proc "contextless" (x, y: f32) -> bool {
		return x * x + y * y <= 0.46 * 0.46
	}
	switch suit {
	case .Spade:   return heart(x * 1.2, (y + 1) * 1.38 - 1) || stem(x, y)
	case .Heart:   return heart(x * 1.16, 0.12 - y * 1.13)
	case .Club:    return circle(x, y + 0.52) || circle(abs(x) - 0.52, y - 0.2) || abs(x) < 0.2 && abs(y) < 0.3 || stem(x, y)
	case .Diamond: return abs(x) * 1.25 + abs(y) <= 1
	}
	return false
}

mask_draw :: proc "contextless" (to: draw.Surface, m: ^Mask, suit: Suit, x, y: int, color: u32) {
	r := draw.intersect({x, y, m.side, m.side}, to.clip)
	for row in r.y ..< r.y + r.h {
		for column in r.x ..< r.x + r.w {
			pixel := &to.pixels[row * to.pitch + column]
			pixel^ = draw.blend(pixel^, color, u32(m.cover[suit][(row - y) * m.side + column - x]))
		}
	}
}

// Where no card lies: an outline, with what belongs there.
slot_draw :: proc "contextless" (to: draw.Surface, x, y: int, edge: u32, text := "") {
	r := draw.Rect{x, y, g_face.w, g_face.h}
	draw.rounded_rect(to, r, g_face.radius, edge)
	draw.rounded_rect(to, draw.inset(r, 2), g_face.radius - 2, theme.BG)
	text_draw(to, x + (g_face.w - g_ranks.width) / 2, y + (g_face.h - g_ranks.height) / 2, text, theme.BORDER_HI, theme.BG)
}

text_draw :: proc "contextless" (to: draw.Surface, x, y: int, text: string, color, ground: u32) {
	x, bold := x, max(int(g_ranks.size) / 16, 0) // the font has one weight, so it is drawn again next to that
	for character in text {
		for more in 0 ..= bold {
			font.ink_put(&g_ranks, to, x + more, y, character, color, ground)
		}
		x += g_ranks.width
	}
}

// Only the upper `seen` pixels, if another card lies on it. `thick` is how wide its edge is.
card_draw :: proc "contextless" (on: draw.Surface, x, y: int, card: Card, up: bool, seen: int, edge := EDGE, thick := 1) {
	f := &g_face
	r := draw.Rect{x, y, f.w, f.h}
	to := draw.clipped(on, {x, y, f.w, min(seen, f.h)})
	if draw.is_empty(to.clip) {
		return
	}
	draw.rounded_rect(to, r, f.radius, edge)
	draw.rounded_rect(to, draw.inset(r, thick), f.radius - thick, PAPER)
	if !up {
		back_draw(to, draw.inset(r, max(f.w / 30, 2)))
		return
	}
	suit, name := card_suit(card), RANK_NAMES[card_rank(card) - 1]
	color := RED if is_red(card) else BLACK
	capital := int(g_ranks.size) * 73 / 100
	text_draw(to, x + f.margin, y + f.margin + capital - g_ranks.baseline, name, color, PAPER)
	small, large := g_small.side, g_large.side
	mask_draw(to, &g_small, suit, x + f.w - f.margin - small, y + f.margin - (small - capital) / 2, color)
	mask_draw(to, &g_large, suit, x + (f.w - large) / 2, y + f.strip + (f.h - f.strip - large) / 2, color)
}

// Crossed lines on blue. They begin at the corner of the card, so that they look the same wherever it lies.
back_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect) {
	draw.rounded_rect(to, r, g_face.radius - 1, theme.SELECTED)
	part := draw.intersect(draw.inset(r, 2), to.clip)
	step := max(g_face.w / 9, 5)
	middle := r.w / 2
	for y in part.y ..< part.y + part.h {
		for x in part.x ..< part.x + part.w {
			right, down := x - r.x - middle, y - r.y
			if math.floor_div(right + down, step) * step == right + down || math.floor_div(right - down, step) * step == right - down {
				to.pixels[y * to.pitch + x] = BACK_LINE
			}
		}
	}
}
