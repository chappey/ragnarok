package wm

import "base:intrinsics"
import "lib:font"
import "lib:proto/window"

// Drawing: any part of the screen, row by row, each finished in memory before the screen gets it.

LINE_MOST :: 7680 // the widest screen
BAR_MOST  :: 80 // rows

GROUND   :: u32(0x0B0E14)
SLATE    :: u32(0x3B4252)
FROST    :: u32(0x88C0D0)
ASH      :: u32(0x9FA8B8)
SNOW     :: u32(0xECEFF4)
BAR_TEXT :: 640 // characters

g_line: [LINE_MOST]u32
g_bar: Rect
g_bar_pixels: [LINE_MOST * BAR_MOST]u32
g_bar_shown: [BAR_TEXT]u8 // what it says, to see if that is new

compose :: proc "contextless" (part: Rect) {
	r := cut(g_screen, part)
	if r.w <= 0 || r.h <= 0 {
		return
	}
	screen := ([^]u32)(uintptr(d) + uintptr(d.screen_at))
	line := g_line[r.x:][:r.w]
	for y in r.y ..< r.y + r.h {
		for &pixel in line {
			pixel = GROUND
		}
		if y < g_bar.y + g_bar.h && g_bar.w > 0 {
			copy(line, g_bar_pixels[y * g_screen.w + r.x:][:r.w])
		}
		for _, w in g_rect {
			window_line(w, y, r)
		}
		pointer_line(y, r)
		if d.red_first {
			for &pixel in line {
				pixel = pixel & 0x00FF00 | pixel >> 16 | (pixel & 0xFF) << 16
			}
		}
		intrinsics.mem_copy_non_overlapping(&screen[y * int(d.pitch) + r.x], raw_data(line), r.w * size_of(u32))
	}
}

// What row `y` has of a window and its border, between the sides of `part`.
window_line :: proc "contextless" (w, y: int, part: Rect) {
	r := g_rect[w]
	if r.w <= 0 || y < r.y - BORDER || y >= r.y + r.h + BORDER {
		return
	}
	color := FROST if w == focused() else SLATE
	inside := y >= r.y && y < r.y + r.h
	for x in max(r.x - BORDER, part.x) ..< min(r.x + r.w + BORDER, part.x + part.w) {
		if inside && x == max(r.x, part.x) {
			break
		}
		g_line[x] = color
	}
	if !inside {
		return
	}
	for x in max(r.x + r.w, part.x) ..< min(r.x + r.w + BORDER, part.x + part.w) {
		g_line[x] = color
	}
	t := the_window(w)
	width := int(min(intrinsics.volatile_load(&t.drawn_width), d.width))
	height := int(min(intrinsics.volatile_load(&t.drawn_height), d.height))
	from, end := max(r.x, part.x), min(r.x + r.w, part.x + part.w)
	have := r.x + width if y - r.y < height else r.x
	if n := min(end, have) - from; n > 0 {
		intrinsics.mem_copy_non_overlapping(&g_line[from], &window.pixels(t)[(y - r.y) * width + from - r.x], n * size_of(u32))
	}
	for x in max(from, have) ..< end { // it has not drawn at this size yet
		g_line[x] = GROUND
	}
}

// -- The pointer --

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
	return max(g_screen.h / 800, 1)
}

pointer_rect :: proc "contextless" (at: [2]int) -> Rect {
	return {at.x, at.y, ARROW_WIDTH * pointer_scale(), len(g_arrow) * pointer_scale()}
}

pointer_line :: proc "contextless" (y: int, part: Rect) {
	scale := pointer_scale()
	r := cut(part, pointer_rect(g_pointer))
	if y < r.y || y >= r.y + r.h {
		return
	}
	row := g_arrow[(y - g_pointer.y) / scale]
	for x in r.x ..< r.x + r.w {
		if i := (x - g_pointer.x) / scale; i < len(row) && row[i] != ' ' {
			g_line[x] = SNOW if row[i] == '.' else 0
		}
	}
}

// -- The status line: workspaces, the name of the window, the clock --

// Draws it if it has something new to say.
bar_draw :: proc "contextless" () -> bool {
	columns := min(g_screen.w / g_text.width, BAR_TEXT)
	says: [BAR_TEXT]u8
	at := 1
	for root, i in g_root {
		if root != 0 || i == g_space {
			says[at] = u8('1' + i)
			at += 2
		}
	}
	if w := focused(); w >= 0 {
		t := the_window(w)
		title := t.title
		count := min(int(t.title_count), len(title), max(columns - at - 22, 0))
		copy(says[max((columns - count) / 2, at + 1):], title[:count])
	}
	clock := clock_text()
	if columns > len(clock) + at + 1 {
		copy(says[columns - len(clock) - 1:], clock[:])
	}
	marked := says
	marked[0] = u8(g_space) // so that another one on show is something new
	if marked == g_bar_shown {
		return false
	}
	g_bar_shown = marked
	to := font.Target{raw_data(g_bar_pixels[:]), g_screen.w, g_screen.w, min(g_bar.h, BAR_MOST)}
	for &pixel in g_bar_pixels[:to.width * to.height] {
		pixel = GROUND
	}
	for c, i in says[:columns] {
		if c != 0 {
			here := i < at && c == u8('1' + g_space)
			font.text_put(&g_text, to, i * g_text.width, 2, rune(c) if c >= ' ' && c < 0x7F else '?', GROUND if here else ASH, FROST if here else GROUND)
		}
	}
	return true
}

// "YYYY-MM-DD HH:MM:SS", in UTC
clock_text :: proc "contextless" () -> (text: [19]u8) {
	seconds := d.unix_start + i64((u64(intrinsics.read_cycle_counter()) - d.clock_start) / (d.clock_khz * 1000))
	days, rest := seconds / 86400, seconds % 86400
	year := i64(1970)
	leap :: proc "contextless" (year: i64) -> i64 {
		return 1 if year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) else 0
	}
	for days >= 365 + leap(year) {
		days -= 365 + leap(year)
		year += 1
	}
	@(static, rodata) lengths := [12]i64{31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31}
	month := 0
	for ; month < 11; month += 1 {
		length := lengths[month] + (leap(year) if month == 1 else 0)
		if days < length {
			break
		}
		days -= length
	}
	copy(text[:], "0000-00-00 00:00:00")
	two :: proc "contextless" (to: []u8, value: i64) {
		to[0], to[1] = u8('0' + value / 10 % 10), u8('0' + value % 10)
	}
	two(text[0:], year / 100)
	two(text[2:], year)
	two(text[5:], i64(month) + 1)
	two(text[8:], days + 1)
	two(text[11:], rest / 3600)
	two(text[14:], rest / 60 % 60)
	two(text[17:], rest % 60)
	return
}
