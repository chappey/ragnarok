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

// Two ways to say the same give the same picture. https://www.w3.org/TR/SVG2/
@(test)
svg_same_pictures :: proc(t: ^testing.T) {
	SAME := [][]string {
		{ // shapes, 10
			`<rect x="2" y="3" width="8" height="9" fill="red"/>`,
			`<path d="M2 3h8v9H2z" fill="#f00"/>`,
			`<path d="M2,3 10,3l0 9-8 0" fill="rgb(255,0,0)"/>`,
			`<polygon points="2 3 10,3,10 12 2 12" fill="rgb(100%,0%,0%)"/>`,
			`<path d="m2 3 8 0 0 9-8 0" style="fill:red"/>`,
			`<g fill="red"><rect x="2" y="3" width="8" height="9"/></g>`,
			`<style>.a{fill:red}</style><rect class="b a" fill="blue" x="2" y="3" width="8" height="9"/>`,
			`<rect x="12.5%" y="3" width="50%" height="9" fill="red"/>`,
			`<rect x="2" y="3" width="8" height="9" color="red" fill="currentColor"/>`,
			`<rect x="2" y="3" width="8" height="9" fill="url(#none) red"/>`,
			// 7: where things are
			`<rect width="8" height="9" transform="translate(2 3)" fill="red"/>`,
			`<g transform="matrix(1 0 0 1 2 0)"><rect width="8" height="9" transform="translate(0,3)" fill="red"/></g>`,
			`<rect x="1" y="1" width="4" height="3" transform="scale(2 3)" fill="red"/>`,
			`<rect x="3" y="-10" width="9" height="8" transform="rotate(90)" fill="red"/>`,
			`<svg x="2" y="3" width="8" height="9" viewBox="0 0 1 1" preserveAspectRatio="none"><rect width="1" height="1" fill="red"/></svg>`,
			// 5.6, 14.3.2 of SVG 1.1: what is used again, and what it is cut to
			`<defs><rect id="r" width="8" height="9" fill="red"/></defs><use href="#r" x="2" y="3"/>`,
			`<defs><rect id="r" width="8" height="9"/></defs><use xlink:href="#r" transform="translate(2 3)" fill="red"/>`,
			`<clipPath id="c"><rect x="2" y="3" width="8" height="9"/></clipPath><rect width="16" height="16" fill="red" clip-path="url(#c)"/>`,
			`<clipPath id="c" clipPathUnits="objectBoundingBox"><rect x=".125" y=".1875" width=".5" height=".5625"/></clipPath><rect width="16" height="16" fill="red" clip-path="url(#c)"/>`,
			`<path d="M2 7.5H10" stroke="red" stroke-width="9"/>`,
			`<path d="M2 7.5H10V20" stroke="red" stroke-width="9" stroke-dasharray="8 100" fill="none"/>`,
			// 14: a gradient of one color, and a pattern of one
			`<linearGradient id="g"><stop stop-color="red"/><stop offset="1" stop-color="red"/></linearGradient><rect x="2" y="3" width="8" height="9" fill="url(#g)"/>`,
			`<pattern id="p" width="4" height="4" patternUnits="userSpaceOnUse"><rect width="4" height="4" fill="red"/></pattern><rect x="2" y="3" width="8" height="9" fill="url(#p)"/>`,
			// What is not drawn
			`<rect width="16" height="16" fill="none"/><rect width="0" height="9"/><circle r="-1"/><rect x="2" y="3" width="8" height="9" fill="red"/><path d="M0 0H9V9" display="none"/>`,
			`<!-- <rect width="16" height="16"/> --><rect x="2" y="3" width="8" height="9" fill="red"/><symbol><rect width="16" height="16"/></symbol>`,
			`<path d="M2 3h8v9H2z?M0 0H16V16" fill="red"/>`, // 9.5.4: up to what is wrong
		},
		{
			`<circle cx="8" cy="8" r="6"/>`,
			`<ellipse cx="8" cy="8" rx="6" ry="6"/>`,
			`<rect x="2" y="2" width="12" height="12" rx="6"/>`,
			`<circle cx="50%" cy="50%" r="37.5%"/>`, // 8.9
			`<path d="M14 8A6 6 0 0 1 2 8 6 6 0 0 1 14 8"/>`,
			`<path d="M14 8a6 6 0 01-12 0a6 6 0 0112 0"/>`, // flags need no space behind them, 9.3.9
			`<circle r="3" transform="translate(8 8) scale(2)"/>`,
			`<path d="M8 8h.001" fill="none" stroke="#000" stroke-width="12" stroke-linecap="round"/>`,
		},
		{ // 13.3.2: with a hole or without
			`<path d="M1 1H15V15H1zM4 4H12V12H4z" fill-rule="evenodd"/>`,
			`<path d="M1 1H15V15H1zM4 4V12H12V4z"/>`,
			`<rect x="2.5" y="2.5" width="11" height="11" fill="none" stroke="black" stroke-width="3"/>`,
		},
		{`<path d="M1 8C1 -4 8 -4 8 8S15 20 15 8"/>`, `<path d="M1 8C1 -4 8 -4 8 8C8 20 15 20 15 8"/>`, `<path d="M1 8c0-12 7-12 7 0s7 12 7 0"/>`}, // 9.3.6
		{`<path d="M1 8Q4 -6 8 8T15 8"/>`, `<path d="M1 8Q4 -6 8 8Q12 22 15 8"/>`, `<path d="M1 8q3-14 7 0t7 0"/>`}, // 9.3.7
		{ // curves
			`<path d="M1 15C1 1 15 1 15 15"/>`,
			`<path d="M1 15c0-14 14-14 14 0"/>`,
			`<path d="M1 15C1 1 15 1 15 15S15 15 15 15"/>`,
		},
		{
			`<path d="M1 15Q8 1 15 15"/>`,
			`<path d="M1 15T1 15Q8 1 15 15"/>`,
			`<path d="M1 15q7-14 14 0"/>`,
			`<path d="M1 15C5.6666667 5.6666667 10.3333333 5.6666667 15 15"/>`,
		},
		{
			`<rect width="16" height="16" opacity=".5"/>`,
			`<rect width="16" height="16" fill-opacity="50%"/>`,
			`<g opacity=".5"><rect width="16" height="16"/></g>`,
			`<rect width="16" height="16" fill="#00000080"/>`,
		},
	}
	for group, at in SAME {
		first, _ := svg_draw(t, svg_of(group[0]))
		inked := 0
		for p in first {
			inked += int(p != 0)
		}
		testing.expect(t, inked > 40)
		for text in group[1:] {
			pixels, _ := svg_draw(t, svg_of(text))
			most := 0
			for p, i in pixels {
				for shift := uint(0); shift < 32; shift += 8 {
					most = max(most, abs(int(p >> shift & 255) - int(first[i] >> shift & 255)))
				}
			}
			testing.expectf(t, most <= (0 if at == 0 else 6), "%s differs by %d from %s", text, most, group[0])
		}
	}
}

@(private = "file")
svg_of :: proc(inner: string) -> string {
	return fmt.tprintf(`<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16">%s</svg>`, inner)
}

// Drawings that lead back to themselves, and damaged ones, come to an end within their work.
@(test)
svg_comes_to_an_end :: proc(t: ^testing.T) {
	LOOPS := []string {
		`<g id="a"><use href="#a"/><use href="#a"/></g>`,
		`<g id="a"><use href="#b"/></g><g id="b"><use href="#a"/></g>`,
		`<linearGradient id="a" href="#b"/><linearGradient id="b" href="#a"/><rect width="9" height="9" fill="url(#a)"/>`,
		`<pattern id="a" width="2" height="2"><rect width="9" height="9" fill="url(#a)"/></pattern><rect width="9" height="9" fill="url(#a)"/>`,
		`<clipPath id="a"><rect width="9" height="9" clip-path="url(#a)"/></clipPath><rect width="9" height="9" clip-path="url(#a)"/>`,
		`<path d="M-1e300 0L1e300 9A1e30 1e-30 7 1 1 nan 3" stroke="red" stroke-width="1e200" stroke-dasharray="1e-9 1"/>`,
	}
	dice: Dice
	d := new(svg.Drawing, context.temp_allocator)
	pixels, second: [SIDE * SIDE]u32
	memory: []u8
	for round in 0 ..< 150 {
		bytes := transmute([]u8)svg_of(LOOPS[round % len(LOOPS)])
		if round >= len(LOOPS) {
			damage(&dice, bytes)
		}
		if svg.open(d, string(bytes)) != .None {
			continue
		}
		if most := svg.render_bytes(d, SIDE, SIDE); most > len(memory) {
			memory = make([]u8, most, context.temp_allocator)
		}
		left := svg.work_most(SIDE, SIDE)
		error := svg.render_through(d, pixels[:], second[:], SIDE, SIDE, memory, 0, &left)
		testing.expect(t, round >= len(LOOPS) || error == .None || error == .Too_Complex)
	}
}
