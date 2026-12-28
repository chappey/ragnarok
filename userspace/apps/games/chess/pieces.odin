/*
What the pieces look like. Each is a few shapes in a text, drawn once for a size: several times as large, by the
primitives of lib:draw, and then brought down so that the edges are smooth.
*/
package chess

import "lib:draw"
import "lib:math"
import "lib:strconv"

UNITS       :: 200 // of the shapes, along a square
SIZE_MOST   :: 128 // our choice: pixels of the largest piece
FINE_SIDE   :: 512 // pixels of the drawing that a piece is made from
FINER_MOST  :: 8 // our choice: how much larger it is at most
POINTS_MOST :: 96 // of one shape, its curves taken apart
CURVE_STEPS :: 8 // our choice
ROUND       :: 2 // units: how round the corners are
OUTLINE     :: 5 // units: how wide the border is

/*
A letter and its numbers, from the top left of the square:
  o x y r   a disc
  p x y ..  the corners of an area. After ~ comes the control point of a quadratic curve
  m x y ..  the same, but only its right half from the top down, and the left one mirrors it
  l x y ..  a line on top of all areas
  e x y r   a disc like a line
*/
@(rodata)
SHAPES := [Kind]string {
	.None = "",
	.Pawn =
		"m 100 88 114 88 ~ 116 132 140 154 100 154" +
		"o 100 60 25" +
		"m 100 86 124 86 124 92 100 92" +
		"m 100 155 148 157 ~ 154 164 154 176 100 176",
	.Knight =
		"p 58 154 ~ 58 128 92 104 ~ 76 104 64 120 ~ 54 128 44 118 ~ 34 108 42 98 ~ 58 78 62 58 ~ 68 44 82 38 82 18 ~ 98 26 104 36" +
		"~ 158 50 156 112 ~ 156 134 148 154" +
		"m 100 155 156 157 ~ 162 164 162 176 100 176" +
		"e 80 64 5 e 50 108 3" +
		"l 108 52 ~ 140 66 138 124",
	.Bishop =
		"m 100 116 116 116 ~ 118 144 142 154 100 154" +
		"m 100 34 ~ 136 60 138 86 ~ 138 104 122 112 100 112" +
		"o 100 27 8" +
		"m 100 114 126 114 126 122 100 122" +
		"m 100 155 150 157 ~ 156 164 156 176 100 176" +
		"l 100 62 100 96 l 85 78 115 78",
	.Rook =
		"m 100 64 130 64 134 140 146 154 100 154" +
		"m 100 34 112 34 112 44 128 44 128 34 146 34 146 58 134 68 100 68" +
		"m 100 155 154 157 ~ 160 164 160 176 100 176" +
		"l 74 72 126 72 l 70 138 130 138",
	.Queen =
		"m 100 40 116 94 138 48 142 98 170 64 150 132 100 132" +
		"o 100 32 9 o 139 40 9 o 61 40 9 o 173 56 9 o 27 56 9" +
		"m 100 128 150 128 ~ 140 142 150 154 100 154" +
		"m 100 155 156 157 ~ 162 164 162 176 100 176" +
		"l 56 132 ~ 100 122 144 132",
	.King =
		"m 100 18 106 18 106 30 118 30 118 41 106 41 106 60 100 60" +
		"m 100 76 ~ 110 56 140 58 ~ 172 62 168 92 ~ 164 114 148 130 100 130" +
		"o 100 66 13" +
		"m 100 126 148 126 ~ 140 142 150 154 100 154" +
		"m 100 155 156 157 ~ 162 164 162 176 100 176" +
		"l 100 84 100 118 l 56 132 ~ 100 122 144 132",
}

// What a pixel of the large drawing is
Part :: enum u32 {
	Outside,
	Outline,
	Body,
	Line,
}

Colors :: struct {
	outline, light, dark, line: u32, // the body goes from light on the left to dark on the right
}

// All pieces in one size, from 1 to SIZE_MOST: 0xAARRGGBB with how much of the pixel is covered on top
Sprites :: struct {
	size:   int,
	pixels: [Side][Kind][SIZE_MOST * SIZE_MOST]u32,
}

g_fine: [FINE_SIDE * FINE_SIDE]u32

sprites_make :: proc "contextless" (s: ^Sprites, size: int, colors: ^[Side]Colors) {
	if s.size == size {
		return
	}
	s.size = size
	finer := min(FINE_SIDE / size, FINER_MOST)
	fine := draw.surface(raw_data(&g_fine), size * finer, size * finer, size * finer)
	for kind in Kind.Pawn ..= Kind.King {
		draw.fill(fine, fine.clip, u32(Part.Outside))
		shapes_draw(fine, SHAPES[kind], ROUND + OUTLINE, .Outline)
		shapes_draw(fine, SHAPES[kind], ROUND, .Body)
		shapes_draw(fine, SHAPES[kind], ROUND, .Line)
		for side in Side {
			for y in 0 ..< size {
				for x in 0 ..< size {
					s.pixels[side][kind][y * size + x] = pixel_mix(fine, x, y, finer, &colors[side])
				}
			}
		}
	}
}

// One pixel from finer * finer of the large drawing
pixel_mix :: proc "contextless" (fine: draw.Surface, x, y, finer: int, colors: ^Colors) -> u32 {
	counts: [Part]u32
	for row in y * finer ..< (y + 1) * finer {
		for part in fine.pixels[row * fine.pitch + x * finer:][:finer] {
			counts[Part(part)] += 1
		}
	}
	covered := counts[.Outline] + counts[.Body] + counts[.Line]
	if covered == 0 {
		return 0
	}
	shade := clamp(x * finer * 255 * 5 / (fine.width * 3) - 64, 1, 255) // from the left side of a piece to its right
	color := draw.blend(colors.light, colors.dark, u32(shade))
	color = draw.blend(color, colors.line, counts[.Line] * 255 / max(counts[.Line] + counts[.Body], 1))
	color = draw.blend(color, colors.outline, counts[.Outline] * 255 / covered)
	return color | covered * 255 / u32(finer * finer) << 24
}

sprite_draw :: proc "contextless" (to: draw.Surface, s: ^Sprites, piece: Piece, left, top: int, strength := u32(255)) {
	seen := draw.intersect(to.clip, {left, top, s.size, s.size})
	for y in seen.y ..< seen.y + seen.h {
		for x in seen.x ..< seen.x + seen.w {
			pixel := s.pixels[piece.side][piece.kind][(y - top) * s.size + x - left]
			under := &to.pixels[y * to.pitch + x]
			under^ = draw.blend(under^, pixel & 0xFFFFFF, (pixel >> 24) * strength / 255)
		}
	}
}

// -- Shapes --

Outline :: struct {
	points: [POINTS_MOST][2]int, // in pixels
	count:  int,
}

point_add :: proc "contextless" (o: ^Outline, point: [2]int) {
	if o.count < len(o.points) {
		o.points[o.count] = point
		o.count += 1
	}
}

// Draws the areas, or the lines if that is what `part` is, all `grown` units larger than they are.
shapes_draw :: proc "contextless" (to: draw.Surface, text: string, grown: int, part: Part) {
	// The letter is '0' if it is a number, and 0 at the end.
	next :: proc "contextless" (text: ^string) -> (letter: u8, number: int) {
		for len(text) > 0 && text[0] == ' ' {
			text^ = text[1:]
		}
		if len(text) == 0 {
			return
		}
		letter = '0'
		value, digits := strconv.read_u64(text^)
		if digits == 0 {
			letter, digits = text[0], 1
		}
		text^ = text[digits:]
		return letter, int(value)
	}
	scaled :: proc "contextless" (to: draw.Surface, units: int) -> int {
		return (units * to.width + UNITS / 2) / UNITS
	}
	text := text
	outline: Outline
	letter, number := next(&text)
	for letter != 0 {
		shape := letter
		outline.count = 0
		radius: int
		control: [2]int
		is_curve := false
		for { // the numbers of this shape
			letter, number = next(&text)
			if letter == '~' {
				is_curve = true
				_, number = next(&text)
				control.x = scaled(to, number)
				_, number = next(&text)
				control.y = scaled(to, number)
				continue
			}
			if letter != '0' {
				break
			}
			if outline.count == 1 && (shape == 'o' || shape == 'e') {
				radius = scaled(to, number + (grown if shape == 'o' else 0))
				continue
			}
			point := [2]int{scaled(to, number), 0}
			_, number = next(&text)
			point.y = scaled(to, number)
			if is_curve {
				curve_add(&outline, control, point)
			} else {
				point_add(&outline, point)
			}
			is_curve = false
		}
		if (shape == 'l' || shape == 'e') != (part == .Line) {
			continue
		}
		switch shape {
		case 'o', 'e': draw.circle(to, outline.points[0], radius, u32(part))
		case 'l':      stroke_draw(to, &outline, scaled(to, 5), false, part)
		case 'p', 'm':
			if shape == 'm' {
				for i := outline.count - 1; i >= 0; i -= 1 {
					point_add(&outline, {to.width - outline.points[i].x, outline.points[i].y})
				}
			}
			area_draw(to, &outline, part)
			stroke_draw(to, &outline, scaled(to, 2 * grown), true, part)
		}
	}
}

// From the last point on
curve_add :: proc "contextless" (o: ^Outline, control, to: [2]int) {
	from := o.points[max(o.count - 1, 0)]
	for v in 1 ..= CURVE_STEPS {
		u := CURVE_STEPS - v
		point_add(o, (from * u * u + control * 2 * u * v + to * v * v + CURVE_STEPS * CURVE_STEPS / 2) / (CURVE_STEPS * CURVE_STEPS))
	}
}

// A line with round ends and corners
stroke_draw :: proc "contextless" (to: draw.Surface, o: ^Outline, width: int, is_closed: bool, part: Part) {
	for a, i in o.points[:o.count] {
		draw.circle(to, a, width / 2, u32(part))
		if i + 1 == o.count && !is_closed {
			return
		}
		b := o.points[(i + 1) % o.count]
		along := [2]f32{f32(b.x - a.x), f32(b.y - a.y)}
		length := math.length(along)
		if length == 0 {
			continue
		}
		// As wide as the discs, which have a pixel in their middle; from the same side for any direction
		along *= (f32(width) + 1) / 2 / length
		across := [2]int{int(math.floor(along.y + 0.5)), int(math.floor(0.5 - along.x))}
		draw.triangle(to, a - across, a + across, b + across, u32(part))
		draw.triangle(to, a - across, b + across, b - across, u32(part))
	}
}

// All that is inside by the even-odd rule: between the first and second crossing of a row of pixels, and so on
area_draw :: proc "contextless" (to: draw.Surface, o: ^Outline, part: Part) {
	for y in 0 ..< to.height {
		crossings: [16]int
		count := 0
		for a, i in o.points[:o.count] {
			b := o.points[(i + 1) % o.count]
			if (a.y <= y) == (b.y <= y) || count == len(crossings) {
				continue
			}
			x := a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y)
			at := count
			for ; at > 0 && crossings[at - 1] > x; at -= 1 {
				crossings[at] = crossings[at - 1]
			}
			crossings[at] = x
			count += 1
		}
		for i := 0; i + 1 < count; i += 2 {
			draw.hline(to, crossings[i], y, crossings[i + 1] - crossings[i], u32(part))
		}
	}
}
