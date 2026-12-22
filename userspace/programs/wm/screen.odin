package wm

import "base:intrinsics"
import "lib:draw"
import "lib:font"
import "lib:proto"
import "lib:sys"
import "lib:theme"

// The screen: its size, which can change, and how what was drawn gets there. Kernel ABI 6.3

LINE_MOST :: 7680 // the widest screen

g_known: proto.Screen // what init said last
g_screen: Rect
g_display: ^proto.Display
g_display_peer: sys.Handle
g_pixels: [^]u32 // of the screen
g_pixels_most: int
g_dirty: [proto.PARTS_MOST]Rect // parts of the screen to draw
g_dirty_count: int

// Pixels of our own that can become more.
Buffer :: struct {
	pixels: [^]u32,
	pages:  u64,
}

buffer_fit :: proc "contextless" (b: ^Buffer, count: int) {
	pages := u64(count * size_of(u32) + sys.PAGE_BYTES - 1) / sys.PAGE_BYTES
	if pages <= b.pages {
		return
	}
	if b.pages != 0 {
		sys.region_unmap(b.pixels, b.pages)
	}
	b.pixels, b.pages = ([^]u32)(proto.memory_new(int(pages) * sys.PAGE_BYTES)), pages
}

// Takes on the size that init says. False if it is the one we have.
screen_follow :: proc "contextless" () -> bool {
	screen := intrinsics.volatile_load(&proto.g_start.screen)
	if screen == g_known {
		return false
	}
	g_known = screen
	g_screen = {0, 0, int(screen.width), int(screen.height)}
	if g_screen.w > LINE_MOST || g_screen.w * g_screen.h > g_pixels_most {
		proto.exit("The screen is too large")
	}
	if !font.text_resize(&g_text, clamp(g_screen.h / 54, 14, 48)) {
		proto.exit("The font has no such size")
	}
	g_pointer = {clamp(g_pointer.x, 0, g_screen.w - 1), clamp(g_pointer.y, 0, g_screen.h - 1)}
	pointer_shape()
	bar_fit()
	menu_fit()
	arrange()
	return true
}

dirty_add :: proc "contextless" (part: Rect) {
	r := draw.intersect(g_screen, part)
	if r.w <= 0 || r.h <= 0 {
		return
	}
	for old in g_dirty[:g_dirty_count] {
		if draw.intersect(old, r) == r {
			return
		}
	}
	if g_dirty_count == len(g_dirty) || r == g_screen {
		g_dirty[0], g_dirty_count = g_screen, 1
		return
	}
	g_dirty[g_dirty_count] = r
	g_dirty_count += 1
}

// Draws what is new, unless the last picture is still on its way: then it waits for the next.
screen_show :: proc "contextless" () {
	d := g_display
	if g_dirty_count == 0 || (!g_known.direct && intrinsics.atomic_load(&d.shown.count) != d.given.count) {
		return
	}
	for r, i in g_dirty[:g_dirty_count] {
		compose(r)
		d.parts[i] = {u32(r.x), u32(r.y), u32(r.w), u32(r.h)}
	}
	if !g_known.direct {
		d.width, d.height, d.part_count = u32(g_screen.w), u32(g_screen.h), u32(g_dirty_count)
		intrinsics.atomic_store(&d.given.count, d.given.count + 1)
		sys.event_raise(g_display_peer)
	}
	g_dirty_count = 0
}

// -- The pointer: the card draws it above everything, or else we do --

@(rodata)
g_arrow := [?]string{
	"#",
	"##",
	"#.#",
	"#..#",
	"#...#",
	"#....#",
	"#.....#",
	"#......#",
	"#.......#",
	"#....####",
	"#..#..#",
	"#.# #..#",
	"##  #..#",
	"#    ##",
}
ARROW_WIDTH :: 9

pointer_scale :: proc "contextless" () -> int {
	return clamp(g_screen.h / 800, 1, proto.POINTER_SIZE / len(g_arrow))
}

pointer_rect :: proc "contextless" (at: [2]int) -> Rect {
	return {at.x, at.y, ARROW_WIDTH * pointer_scale(), len(g_arrow) * pointer_scale()}
}

// A pixel of the pointer, from its top left.
pointer_pixel :: proc "contextless" (x, y: int) -> (color: u32, there: bool) {
	row := y / pointer_scale()
	column := x / pointer_scale()
	if row >= len(g_arrow) || column >= len(g_arrow[row]) || g_arrow[row][column] == ' ' {
		return
	}
	return theme.WHITE if g_arrow[row][column] == '.' else 0, true
}

// Gives the card its image, which is as large as suits the screen.
pointer_shape :: proc "contextless" () {
	if g_known.direct {
		return
	}
	d := g_display
	for &pixel, i in d.pointer_image.pixels {
		color, there := pointer_pixel(i % proto.POINTER_SIZE, i / proto.POINTER_SIZE)
		pixel = color | 0xFF00_0000 if there else 0
	}
	pointer_move(g_pointer)
	intrinsics.atomic_add(&d.pointer_shapes, 1)
	sys.event_raise(g_display_peer)
}

pointer_move :: proc "contextless" (to: [2]int) {
	was := g_pointer
	g_pointer = {clamp(to.x, 0, g_screen.w - 1), clamp(to.y, 0, g_screen.h - 1)}
	if g_known.direct {
		dirty_add(pointer_rect(was))
		dirty_add(pointer_rect(g_pointer))
		return
	}
	intrinsics.atomic_store((^u32)(&g_display.pointer), transmute(u32)[2]u16{u16(g_pointer.x), u16(g_pointer.y)})
	sys.event_raise(g_display_peer)
}

pointer_draw :: proc "contextless" (to: draw.Surface) {
	r := draw.intersect(to.clip, pointer_rect(g_pointer))
	for y in r.y ..< r.y + r.h {
		for x in r.x ..< r.x + r.w {
			if color, there := pointer_pixel(x - g_pointer.x, y - g_pointer.y); there {
				draw.fill(to, {x, y, 1, 1}, color)
			}
		}
	}
}
