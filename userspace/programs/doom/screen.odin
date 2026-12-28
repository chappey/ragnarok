package doom

import "lib:draw"
import "lib:math"
import "lib:sys"
import "lib:ui/app"
import "lib:ui/game"

// What everything is drawn on: numbers of colors, which a palette turns into light at the very end. So the whole
// screen can turn red at once.

WIDTH  :: 320
HEIGHT :: 200

Screen  :: [WIDTH * HEIGHT]u8
Palette :: [256][3]u8 // red, green and blue. DOOM Specs 8-1

LINE_MOST :: 8192 // our choice: pixels that the picture is wide in the window
LOSS_MOST :: 16 // our choice: so small a part of the width is given up for pixels that are all as wide

@(private="file")
MARK :: 1 << 24 // in the first pixel of the window, above its colors, where no other picture has anything

@(private="file")
g_light: [WIDTH * HEIGHT]u32 // the screen in colors
@(private="file")
g_shown: [WIDTH * HEIGHT]u32 // what the window has of it
@(private="file")
g_target_seen: draw.Surface // the window at the last picture
@(private="file")
g_is_sharp: bool // the window has a picture from here, and black around it
@(private="file")
g_was_paused: bool // at the last picture
@(private="file")
g_line: [LINE_MOST]u32 // one row of the screen, as wide as in the window
@(private="file")
g_sums: [LINE_MOST][3]u32

// The screen in colors, for what is still to be drawn over it
screen_light :: proc "contextless" (screen: ^Screen, palette: ^Palette) -> draw.Surface {
	colors: [256]u32
	for c, i in palette {
		colors[i] = u32(c.r) << 16 | u32(c.g) << 8 | u32(c.b)
	}
	for number, i in screen {
		g_light[i] = colors[number]
	}
	return draw.surface(raw_data(&g_light), WIDTH, WIDTH, HEIGHT)
}

/*
Puts the colors into the window. lib:ui/game would give each pixel of the window the nearest one of the screen, and at
most sizes some would be wider than others, which flickers when the player turns. Here a pixel that lies on two gets a
part of both, and all others stay sharp.

So `canvas` is left alone, and lib:ui/game, which only shows what is new in it, shows nothing. But when the window is
another one, or the theme, lib:ui/game blanks it and shows the canvas once more. A picture for another window therefore
goes through the canvas, as does any but the first of a pause, since no other may follow. A tick later all is sharp.
*/
light_show :: proc "contextless" (canvas: draw.Surface) {
	target := app.g_target
	was_paused := g_was_paused
	g_was_paused = game.is_paused()
	if target.pixels != g_target_seen.pixels || target.width != g_target_seen.width || target.height != g_target_seen.height || g_was_paused && was_paused {
		g_target_seen, g_is_sharp = target, false
		copy(canvas.pixels[:WIDTH * HEIGHT], g_light[:])
		return
	}
	if target.pixels[0] & MARK == 0 { // lib:ui/game has drawn over it since
		g_is_sharp = false
	}
	top, end := HEIGHT, 0
	for y in 0 ..< HEIGHT {
		light, shown := g_light[y * WIDTH:][:WIDTH], g_shown[y * WIDTH:][:WIDTH]
		for color, x in light {
			if color != shown[x] || !g_is_sharp {
				copy(shown, light)
				top, end = min(top, y), y + 1
				break
			}
		}
	}
	if end == 0 {
		return
	}
	place := light_place(target.width, target.height)
	first, last := place.y + top * place.h / HEIGHT, place.y + math.ceil_div(end * place.h, HEIGHT)
	light_scale(target, place, first, last)
	if !g_is_sharp {
		g_is_sharp = true
		draw.fill(target, {0, 0, target.width, place.y}, 0)
		draw.fill(target, {0, place.y + place.h, target.width, target.height - place.y - place.h}, 0)
		draw.fill(target, {0, place.y, place.x, place.h}, 0)
		draw.fill(target, {place.x + place.w, place.y, target.width - place.x - place.w, place.h}, 0)
		first, last = 0, target.height
	}
	target.pixels[0] |= MARK
	app.picture_show(first, last)
}

// Where the picture is in a window: 4 by 3, as on the monitors of 1993
light_place :: proc "contextless" (width, height: int) -> draw.Rect {
	w := clamp(height * 4 / 3, 1, min(width, LINE_MOST))
	if whole := w / WIDTH * WIDTH; w - whole <= w / LOSS_MOST {
		w = whole
	}
	h := clamp((w * 3 + 2) / 4, 1, height)
	return {(width - w) / 2, (height - h) / 2, w, h}
}

// Rows `first` to `last` of the window. Row y of the picture covers the rows of the screen from y * HEIGHT / h to
// (y + 1) * HEIGHT / h, so in units of 1 / h all of it is whole numbers.
light_scale :: proc "contextless" (to: draw.Surface, place: draw.Rect, first, last: int) {
	made := -1 // the row of the screen that is in g_line
	for y in first - place.y ..< last - place.y {
		row := to.pixels[(place.y + y) * to.pitch + place.x:]
		from, end := y * HEIGHT, (y + 1) * HEIGHT
		source := from / place.h
		if end <= (source + 1) * place.h {
			if source != made {
				line_make(source, place.w)
				made = source
			}
			sys.pixels_copy(row, raw_data(&g_line), place.w)
			continue
		}
		sums := g_sums[:place.w]
		for &sum in sums {
			sum = HEIGHT / 2
		}
		for ; source * place.h < end; source += 1 {
			if source != made {
				line_make(source, place.w)
				made = source
			}
			share := u32(min(end, (source + 1) * place.h) - max(from, source * place.h))
			for &sum, x in sums {
				sum += channels(g_line[x]) * share
			}
		}
		for sum, x in sums {
			row[x] = sum.r / HEIGHT << 16 | sum.g / HEIGHT << 8 | sum.b / HEIGHT
		}
	}
}

// The same for the columns of one row
@(private="file")
line_make :: proc "contextless" (row, width: int) {
	pixels := g_light[row * WIDTH:][:WIDTH]
	source := 0
	for &out, x in g_line[:width] {
		from, end := x * WIDTH, (x + 1) * WIDTH
		for (source + 1) * width <= from {
			source += 1
		}
		if end <= (source + 1) * width {
			out = pixels[source]
			continue
		}
		sum: [3]u32 = WIDTH / 2
		for i := source; i * width < end; i += 1 {
			sum += channels(pixels[i]) * u32(min(end, (i + 1) * width) - max(from, i * width))
		}
		out = sum.r / WIDTH << 16 | sum.g / WIDTH << 8 | sum.b / WIDTH
	}
}

@(private="file")
channels :: proc "contextless" (color: u32) -> [3]u32 {
	return {color >> 16 & 0xFF, color >> 8 & 0xFF, color & 0xFF}
}
