package gift

import "lib:draw"
import "lib:draw/font"
import "lib:math"
import "lib:ui/app"

// Words: some are written on the picture, and some are made of lights that come together or fall apart.

SOURCE :: #load("../../../kernel/main.odin", string)

WORD_LIGHTS_MOST :: 26_000
LABEL_SIZE :: 11 // pixels of a picture 640 wide

Lights :: struct { // of one text
	first, count: int,
	width, height: f32, // in the world
	pixel: f32, // from one to the next
}

g_word_lights: [WORD_LIGHTS_MOST]Point // where each is when the text is whole. `big` tells when it comes and goes, by its letter.
g_word_moved: [WORD_LIGHTS_MOST]Point
g_word_light_count: int
g_code, g_greeting: Lights

// Renders text into a corner of the picture and takes the pixels as lights. `pixel` is their distance in the world.
@(private="file")
lights_make :: proc "contextless" (text: string, size: int, pixel: f32, wide_most: int) -> (l: Lights) {
	r := &app.g_grid.renderer
	if !font.text_resize(r, size) {
		return
	}
	l.first, l.pixel = g_word_light_count, pixel
	columns := wide_most
	letters := 0
	for c in text {
		letters += 0 if c == ' ' || c == '\t' || c == '\n' else 1
	}
	surface := draw.surface(g_canvas.pixels, 128, 128, 80)
	column, row, number, widest := 0, 0, 0, 0
	for c in text {
		if c == '\n' {
			column, row = 0, row + 1
			continue
		}
		if c == '\t' {
			column += 4
			continue
		}
		if c != ' ' && column < columns {
			words_fill(g_canvas.pixels, 128 * 80, 0)
			font.ink_put(r, surface, 8, 0, c, 0xFFFFFF, 0)
			for y in 0 ..< min(r.height, 80) {
				for x in 0 ..< min(r.width + 16, 128) {
					light := g_canvas.pixels[y * 128 + x] & 255
					if light < 50 || g_word_light_count == WORD_LIGHTS_MOST {
						continue
					}
					at := [2]f32{f32(column * r.width + x - 8), f32(row * r.height + y)} * pixel * PLACES
					g_word_lights[g_word_light_count] = {i16(at.x), i16(-at.y), 0, u8(light / 2), u8(number * 255 / max(letters, 1))}
					g_word_light_count += 1
				}
			}
			number += 1
		}
		column += 1
		widest = min(max(widest, column), columns)
	}
	l.count = g_word_light_count - l.first
	l.width, l.height = f32(widest * r.width) * pixel, f32((row + 1) * r.height) * pixel
	for &p in g_word_lights[l.first:][:l.count] { // its middle is at 0
		p.x -= i16(l.width * PLACES / 2)
		p.y += i16(l.height * PLACES / 2)
	}
	return
}

CODE_PIXEL :: 0.05

// Needs the picture, but nothing that is in it.
words_open :: proc "contextless" () {
	text := SOURCE
	from := 0
	FIRST :: "@(export, link_name=\"efi_main\")"
	for from < len(text) && !begins(text[from:], FIRST) {
		from += 1
	}
	end, lines := from, 0
	for end < len(text) && lines < 15 {
		lines += 1 if text[end] == '\n' else 0
		end += 1
	}
	g_code = lights_make(text[from:max(end - 1, from)], 13, CODE_PIXEL, 101)
	g_greeting = lights_make("God jul", 40, 0.32, 40)
}

/*
A text in the world, `at` its middle and `right` along its lines. `shown` goes from 0 to 1 as its letters come, one after the
other. `loose` goes from 0 up as they come off, and says for how many seconds the first has been falling.
*/
lights_draw :: proc "contextless" (v: ^View, l: ^Lights, at, right: Vector3, shown, loose: f32, color: Vector3, seconds: f32, gathers := false) {
	lights := g_word_lights[l.first:][:l.count]
	moved := g_word_moved[l.first:][:l.count]
	last := i32(shown * 256)
	fall := i32(loose * 256)
	drift := i32(seconds * 30)
	count := 0
	#no_bounds_check for p, i in lights {
		when_ := i32(p.big)
		if when_ >= last {
			continue
		}
		q := p
		hash := i32(u32(i) * 2654435769 >> 20) // 12 bits
		t := fall - when_ * 3 - hash >> 3
		if gathers {
			t = max(256 - (last - when_) * 5, 0) + (0 if shown < 1.6 else fall)
		}
		if t > 0 {
			// Slowly at first, as snow does and not as stones do
			down := min(t * t >> 7, t * 5)
			q.x = i16(clamp(i32(q.x) + (wave(drift + hash) * t >> 12) + (hash - 1600) * t >> 10, -32000, 32000))
			q.y = i16(clamp(i32(q.y) + (down if gathers else -down) * (1700 + hash) >> 10, -32000, 32000))
			q.z = i16(clamp((hash & 1023 - 512) * t >> 7, -32000, 32000))
		}
		q.big = 15
		moved[count] = q
		count += 1
	}
	palette: Palette
	for &p, i in palette {
		p = word_of(color * (f32(i) / 127))
	}
	own := v^
	forward := math.cross(right, Vector3{0, 1, 0})
	row :: proc "contextless" (m: [4]i64, x, z, at: Vector3) -> [4]i64 {
		a := Vector3{f32(m[0]), f32(m[1]), f32(m[2])}
		return {i64(math.dot(a, x)), m[1], i64(math.dot(a, z)), i64(math.dot(a, at) * PLACES) + m[3]}
	}
	own.x, own.y, own.z = row(v.x, right, forward, at), row(v.y, right, forward, at), row(v.z, right, forward, at)
	points_draw(&own, moved[:count], &palette, i64(v.focal * l.pixel * 1.25 * 512), 1, false)
}

// Writes on the picture. `strength` is from 0 to 1.
text_put :: proc "contextless" (x, y: int, text: string, color: Vector3, strength: f32) {
	r := &app.g_grid.renderer
	k := clamp(strength, 0, 1)
	if k < 0.03 || y < 0 || y + r.height > g_canvas.height {
		return
	}
	to := draw.surface(g_canvas.pixels, g_canvas.width, g_canvas.width, g_canvas.height)
	if x >= 3 && x + text_wide(text) + 3 <= g_canvas.width { // it stands on a shade, as there may be lights behind it
		share := u32(256 - k * 150)
		for row in y ..< y + r.height {
			for &p in g_canvas.pixels[row * g_canvas.width + x - 3:][:text_wide(text) + 6] {
				p = (p & 0xFF00FF) * share >> 8 & 0xFF00FF | (p & 0xFF00) * share >> 8 & 0xFF00
			}
		}
	}
	at := x
	for c in text {
		if at >= 0 && at + r.width + 2 <= g_canvas.width && y + r.height + 2 <= g_canvas.height {
			font.ink_put(r, to, at + 1, y + 1, c, 0, 0xFFFFFF)
			font.ink_put(r, to, at - 1, y, c, 0, 0xFFFFFF)
		}
		at += r.width
	}
	at = x
	for c in text {
		if at >= 0 && at + r.width <= g_canvas.width {
			ground := g_canvas.pixels[(y + r.height / 2) * g_canvas.width + at + r.width / 2] & 0xFFFFFF
			font.ink_put(r, to, at, y, c, colors_mix(ground, word_of(color), u32(k * 256)), ground)
		}
		at += r.width
	}
}

text_wide :: proc "contextless" (text: string) -> int {
	count := 0
	for _ in text {
		count += 1
	}
	return count * app.g_grid.renderer.width
}

text_middle :: proc "contextless" (y: int, text: string, color: Vector3, strength: f32) {
	text_put((g_canvas.width - text_wide(text)) / 2, y, text, color, strength)
}

// 224837 as "224,837"
number_put :: proc "contextless" (into: []u8, value: int) -> string {
	digits: [24]u8
	at, count, rest := len(digits), 0, max(value, 0)
	for {
		if count > 0 && count % 3 == 0 {
			at -= 1
			digits[at] = ','
		}
		at -= 1
		digits[at] = u8('0' + rest % 10)
		rest /= 10
		count += 1
		if rest == 0 {
			break
		}
	}
	return string(into[:copy(into, digits[at:])])
}
