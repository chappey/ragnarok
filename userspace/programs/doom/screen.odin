package doom

import "lib:draw"

// What everything is drawn on: numbers of colors, which a palette turns into light at the very end. So the whole
// screen can turn red at once.

WIDTH  :: 320
HEIGHT :: 200

Screen  :: [WIDTH * HEIGHT]u8
Palette :: [256][3]u8 // red, green and blue. DOOM Specs 8-1

screen_show :: proc "contextless" (screen: ^Screen, palette: ^Palette, canvas: draw.Surface) {
	colors: [256]u32
	for c, i in palette {
		colors[i] = u32(c.r) << 16 | u32(c.g) << 8 | u32(c.b)
	}
	for number, i in screen {
		canvas.pixels[i] = colors[number]
	}
}
