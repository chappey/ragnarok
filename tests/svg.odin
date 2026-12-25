package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:svg"

@(private = "file")
SIDE :: 16

// What is drawn, and the work that it took
@(private = "file")
svg_draw :: proc(t: ^testing.T, text: string) -> (pixels: [SIDE * SIDE]u32, work: int) {
	d := new(svg.Drawing, context.temp_allocator)
	testing.expect_value(t, svg.open(d, text), svg.Error.None)
	memory := make([]u8, svg.render_bytes(d, SIDE, SIDE), context.temp_allocator)
	second: [SIDE * SIDE]u32
	left := svg.work_most(SIDE, SIDE)
	testing.expect_value(t, svg.render_through(d, pixels[:], second[:], SIDE, SIDE, memory, 0, &left), svg.Error.None)
	return pixels, svg.work_most(SIDE, SIDE) - left
}

// Each shape can look for a name among all others, which are as long as the file likes. That has to count.
@(test)
svg_counts_what_it_looks_for :: proc(t: ^testing.T) {
	SHAPES :: 100
	LONG :: 1000
	long := strings.repeat("a", LONG, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16">`)
	for i in 0 ..< 100 {
		fmt.sbprintf(&b, `<linearGradient id="%s%d"><stop offset="0" stop-color="red"/></linearGradient>`, long, 1000 + i)
	}
	for _ in 0 ..< SHAPES {
		fmt.sbprintf(&b, `<path fill="url(#%s9999)" d="M1 1h1v1z"/>`, long)
	}
	strings.write_string(&b, `</svg>`)
	_, work := svg_draw(t, strings.to_string(b))
	// Two passes over the text, on black and on white, and in each a search among the gradients and one among all ids.
	testing.expect(t, work >= 2 * strings.builder_len(b) * 9 / 10 + 2 * SHAPES * 2 * LONG)
}

// Two names with the same FNV-1a hash of 32 bits are still two names.
@(test)
svg_tells_names_apart :: proc(t: ^testing.T) {
	pixels, _ := svg_draw(t, `<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16">
<linearGradient id="costarring"><stop offset="0" stop-color="red"/></linearGradient>
<linearGradient id="liquid"><stop offset="0" stop-color="blue"/></linearGradient>
<rect width="16" height="16" fill="url(#liquid)"/></svg>`)
	testing.expect_value(t, pixels[8 * SIDE + 8], 0xFF0000FF)
	hash :: proc(name: string) -> (h: u32) {
		h = 0x811C9DC5
		for c in transmute([]u8)name {
			h = (h ~ u32(c)) * 0x01000193
		}
		return
	}
	testing.expect_value(t, hash("costarring"), hash("liquid"))
}
