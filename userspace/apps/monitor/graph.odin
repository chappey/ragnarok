package monitor

import "lib:draw"
import "lib:fmt"
import "lib:ui"
import "lib:ui/theme"

// What was measured in the last minutes, and how it looks: a line through one point for each second, the last one at the
// right, over a ground that fades.

HISTORY_SECONDS :: 600 // our choice
STEP            :: 4 // pixels for a second, so what is kept is wider than most screens
WHOLE           :: 10_000 // of a History: all there is
WARN_PERCENT    :: 60
ERR_PERCENT     :: 85
GRAPHS_MOST     :: CORES_MOST + 2 // in one picture

History :: [HISTORY_SECONDS]u16 // of WHOLE, going round

g_load_history: History
g_memory_history: History
g_core_histories: [CORES_MOST]History
g_thread_histories: [ENTRIES_MOST]History
@(private = "file")
g_history_next: int // the same for all of them
@(private = "file")
g_history_count: int

// Where there are graphs in the last picture, to read them with the pointer
@(private = "file")
g_graphs: [GRAPHS_MOST]draw.Rect
@(private = "file")
g_graph_count: int
@(private = "file")
g_graph_was: [2]int // the graph under the pointer, and the second there

history_put :: proc "contextless" (h: ^History, part, whole: u64) {
	h[g_history_next] = u16(min(part, whole) * WHOLE / max(whole, 1))
}

// After all have got their value for this second
history_step :: proc "contextless" () {
	g_history_next = (g_history_next + 1) % HISTORY_SECONDS
	g_history_count = min(g_history_count + 1, HISTORY_SECONDS)
}

@(private = "file")
history_get :: proc "contextless" (h: ^History, age: int) -> f32 {
	return f32(h[(g_history_next - 1 - clamp(age, 0, max(g_history_count - 1, 0)) + 2 * HISTORY_SECONDS) % HISTORY_SECONDS]) / WHOLE
}

graphs_begin :: proc "contextless" () {
	g_graph_count = 0
	g_graph_was = graph_at(g_ui.pointer)
}

@(private = "file")
graph_at :: proc "contextless" (at: [2]int) -> [2]int {
	for r, i in g_graphs[:g_graph_count] {
		if draw.contains(r, at) {
			return {i, (r.x + r.w - 1 - at.x + STEP / 2) / STEP}
		}
	}
	return -1
}

// True if the pointer is at another second than in the last picture.
graph_touched :: proc "contextless" () -> bool {
	at := graph_at(g_ui.pointer)
	defer g_graph_was = at
	return at != g_graph_was
}

load_color :: proc "contextless" (percent: int) -> u32 {
	return theme.ERR if percent >= ERR_PERCENT else theme.WARN if percent >= WARN_PERCENT else theme.OK
}

// The color goes from one to the next around the same limits.
@(private = "file")
load_color_smooth :: proc "contextless" (part: f32) -> u32 {
	NEAR :: 10
	between :: proc "contextless" (percent: f32, limit: f32, a, b: u32) -> u32 {
		return draw.blend(a, b, u32(clamp((percent - limit + NEAR) / (2 * NEAR), 0, 1) * 255))
	}
	percent := part * 100
	middle := f32(WARN_PERCENT + ERR_PERCENT) / 2
	return between(percent, WARN_PERCENT, theme.OK, theme.WARN) if percent < middle else between(percent, ERR_PERCENT, theme.WARN, theme.ERR)
}

/*
How steep the line is in a point, so that it is smooth and still never goes above or below its two neighbors: the harmonic
mean of the steps at both sides, or level where they go different ways. That is the monotone cubic of Fritsch and Butland.
*/
@(private = "file")
slope_at :: proc "contextless" (h: ^History, age: int) -> f32 {
	if age == 0 || age >= g_history_count - 1 {
		return 0
	}
	here := history_get(h, age)
	a, b := here - history_get(h, age - 1), history_get(h, age + 1) - here
	return 2 * a * b / (a + b) if a * b > 0 else 0
}

// `color` 0 stands for one that says how high the line is.
graph_draw :: proc "contextless" (r: draw.Rect, h: ^History, color: u32 = 0, with_lines := true) {
	@(static) rows: [2048]u32
	to := g_ui.surface
	if r.w < 2 || r.h < 4 || r.h > len(rows) {
		return
	}
	for &row, y in rows[:r.h] {
		row = color if color != 0 else load_color_smooth(1 - f32(y) / f32(r.h))
	}
	if with_lines && r.h >= 40 {
		for i in 0 ..= 4 {
			draw.hline(to, r.x, r.y + (r.h - 1) * i / 4, r.w, theme.SURFACE if i % 4 != 0 else theme.BORDER)
		}
	}
	THICK :: 1.6 // pixels
	high := f32(r.h) - THICK
	below := f32(-1) // where the line was in the column to the right
	from, to_, from_slope, to_slope: f32
	columns := min(r.w, max(g_history_count - 1, 0) * STEP + 1)
	part := draw.intersect(r, to.clip)
	for column in 0 ..< columns { // from the right
		age, rest := column / STEP, f32(column % STEP) / STEP
		if column % STEP == 0 {
			from, to_ = history_get(h, age), history_get(h, age + 1)
			from_slope, to_slope = slope_at(h, age), slope_at(h, age + 1)
		}
		// Cubic Hermite
		t2, t3 := rest * rest, rest * rest * rest
		value := (2 * t3 - 3 * t2 + 1) * from + (t3 - 2 * t2 + rest) * from_slope + (3 * t2 - 2 * t3) * to_ + (t3 - t2) * to_slope
		y := THICK / 2 + (1 - clamp(value, 0, 1)) * high
		was := y if below < 0 else below
		below = y
		x := r.x + r.w - 1 - column
		if x < part.x || x >= part.x + part.w {
			continue
		}
		top, end := min(y, was) - THICK / 2, max(y, was) + THICK / 2
		for row in max(int(top), part.y - r.y) ..< part.y + part.h - r.y {
			pixel := &to.pixels[(r.y + row) * to.pitch + x]
			line := clamp(min(end, f32(row + 1)) - max(top, f32(row)), 0, 1)
			if inside := f32(row) + 0.5 - y; inside > 0 {
				pixel^ = draw.blend_plain(pixel^, rows[row], u32(90 - 70 * row / r.h))
			}
			if line > 0 {
				pixel^ = draw.blend(pixel^, rows[row], u32(line * 255))
			}
		}
	}
	if g_graph_count < len(g_graphs) {
		g_graphs[g_graph_count] = r
		g_graph_count += 1
	}
}

// What was there at the second under the pointer. Call it after graph_draw, with what the line above has room for.
graph_read :: proc "contextless" (r: draw.Rect, h: ^History) -> (text: ui.Phrase, ok: bool) {
	if !draw.contains(r, g_ui.pointer) {
		return
	}
	age := (r.x + r.w - 1 - g_ui.pointer.x + STEP / 2) / STEP
	if age >= g_history_count {
		return
	}
	value := history_get(h, age)
	x, y := r.x + r.w - 1 - age * STEP, r.y + int((1 - value) * f32(r.h - 1))
	draw.fill(g_ui.surface, {x, r.y, 1, r.h}, theme.MUTED)
	draw.circle(draw.clipped(g_ui.surface, r), {x, y}, 3, theme.FG_HI)
	tenths := int(value * 1000 + 0.5)
	buffer: [64]u8
	if age == 0 {
		ui.phrase_add(&text, fmt.bprintf(buffer[:], "%i.%i%% now", tenths / 10, tenths % 10))
	} else {
		ui.phrase_add(&text, fmt.bprintf(buffer[:], "%i.%i%% %i s ago", tenths / 10, tenths % 10, age))
	}
	return text, true
}

// The last seconds of a thread, as small bars. The highest one is as high as the row, as what matters is when it ran.
spark_draw :: proc "contextless" (r: draw.Rect, h: ^History) {
	BAR :: 3
	count := min(r.w / BAR, g_history_count)
	most := f32(0.02) // of a core: less than that stays low
	for age in 0 ..< count {
		most = max(most, history_get(h, age))
	}
	for age in 0 ..< count {
		value := history_get(h, age)
		high := int(value / most * f32(r.h) + 0.99)
		draw.fill(g_ui.surface, {r.x + r.w - (age + 1) * BAR, r.y + r.h - min(high, r.h), BAR - 1, min(high, r.h)}, load_color(int(value * 100)))
	}
}