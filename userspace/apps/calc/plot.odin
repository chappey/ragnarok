package calc

import "lib:document/formulas"
import "lib:draw"
import "lib:ipc"
import "lib:math"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

// The mode with graphs: a line for the picked function, all of them as buttons, and the picture.
// [doc:services/43-calc#43]

// Our choices
DRAW_US      :: u64(12_000) // for working out columns between two pictures
GRID_X       :: 90 // pixels between two lines of the grid, at least
GRID_Y       :: 50
HOME_WIDTH   :: 20.0 // what the window shows of x at first
ZOOM_KEY     :: 1.5
ZOOM_WHEEL   :: 1.2
CHIP_COLUMNS :: 18
PATH_POINTS  :: 512 // that are drawn at once
GRAPH_EDGES  :: 16 * 1024
GRAPH_SIDE   :: 8192 // pixels

g_graph_on: bool
g_lines: [FUNCTIONS_MOST]ui.Field // as they are typed
g_functions: [FUNCTIONS_MOST]Function
g_function: int // the picked one
g_graph := Graph{scale = 1, zoom = 1}
g_plot: draw.Rect // where the picture is in the window
g_is_home: bool // nobody has moved the picture yet, so it fits itself to the window
g_drags: bool
g_drag_at: [2]int
g_unfinished: bool // columns are missing, so go on at once
g_late_us: u64
g_raster: draw.Raster

// Colors can change while we run, so they are not in a table.
function_color :: proc "contextless" (index: int) -> u32 {
	switch index {
	case 0: return theme.ACCENT
	case 1: return theme.WARN
	case 2: return theme.OK
	case 3: return theme.ERR
	case 4: return theme.CODE_CONSTANT
	}
	return theme.CODE_NUMBER
}

function_changed :: proc "contextless" () {
	function_set(&g_functions[g_function], ui.field_text(&g_lines[g_function]))
}

// The next or the previous function. One behind the last is a new one.
function_move :: proc "contextless" (by: int) {
	last := 0
	for &line, i in g_lines {
		last = i if line.count > 0 else last
	}
	g_function = clamp(g_function + by, 0, min(last + 1, FUNCTIONS_MOST - 1))
}

graph_key :: proc "contextless" (key: keys.Key, repeats: bool) {
	line := &g_lines[g_function]
	w, h := g_plot.w, g_plot.h
	switch key {
	case keys.TAB:
		if !repeats {
			screen_set(0)
		}
	case keys.ESCAPE:
		if repeats {
			return
		}
		if line.count == 0 {
			ipc.exit()
		}
		line.count = 0
		function_changed()
	case keys.ENTER, keys.DOWN: function_move(1)
	case keys.UP:               function_move(-1)
	case keys.LEFT:             plot_move(w / 10, 0)
	case keys.RIGHT:            plot_move(-w / 10, 0)
	case keys.SHIFT | keys.UP:   plot_move(0, h / 10)
	case keys.SHIFT | keys.DOWN: plot_move(0, -h / 10)
	case keys.PAGE_UP:   plot_zoom(1 / ZOOM_KEY, w / 2, h / 2)
	case keys.PAGE_DOWN: plot_zoom(ZOOM_KEY, w / 2, h / 2)
	case keys.HOME:      g_is_home, g_plot = true, {}
	case keys.CONTROL | 't': g_functions[g_function].is_hidden = !g_functions[g_function].is_hidden
	case keys.CONTROL | 'y': result_copy()
	case:
		if line.count == 0 && key == 'q' && !repeats {
			ipc.exit()
		}
		if ui.field_key(line, key) {
			function_changed()
		}
	}
}

plot_move :: proc "contextless" (x, y: int) {
	g_is_home = false
	graph_move(&g_graph, x, y)
}

plot_zoom :: proc "contextless" (factor: f64, x, y: int) {
	g_is_home = false
	graph_zoom(&g_graph, factor, x, y)
}

// Follows the mouse in the picture. True if it has to be drawn again.
graph_event :: proc "contextless" (e: ipc.Event) -> bool {
	at := [2]int{int(e.x), int(e.y)}
	#partial switch e.kind {
	case .Button:
		if e.code == 1 {
			g_drags, g_drag_at = e.down && draw.contains(g_plot, at), at
		}
	case .Blur: g_drags = false
	case .Motion:
		if g_drags && at != g_drag_at {
			plot_move(at.x - g_drag_at.x, at.y - g_drag_at.y)
			g_drag_at = at
			return true
		}
		was_in := g_traces
		g_traces = draw.contains(g_plot, at)
		return g_traces || was_in
	}
	return false
}

g_traces: bool // the pointer is on the picture

graph_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, click: ^Click) {
	area := r
	line := ui.line_height(c)
	head: draw.Rect
	if is_low := r.h < 7 * line; is_low {
		head = draw.split_top(&area, line)
		draw.split_top(&area, theme.GAP_IN)
	} else {
		head = ui.panel(c, draw.split_top(&area, 2 * line + 2 * theme.PADDING), border = theme.BORDER_HI)
		draw.split_top(&area, theme.GAP_OUT)
	}
	f := &g_functions[g_function]
	ui.text_input(c, ui.line_take(c, &head), GRAPH_PROMPT, &g_lines[g_function], function_color(g_function))
	note := ui.line_take(c, &head)

	if area.h >= 5 * line { // else only the picture
		chips := draw.split_top(&area, line)
		draw.split_top(&area, theme.GAP_OUT)
		chips_draw(c, chips, click)
	}
	plot := ui.panel(c, area)
	if plot.w >= 16 && plot.h >= 16 {
		plot_draw(c, plot)
	} else {
		g_plot = {}
	}

	switch {
	case f.error != .None && f.count + g_lines[g_function].count > 0:
		error_draw(c, note, formulas.error_text(f.error), f.error_at, &g_lines[g_function], len(GRAPH_PROMPT))
	case g_lines[g_function].count == 0:
		ui.label(c, note, ui.fitting(c, note.w, "Try sin(x) * x, and Enter for another one", "Try sin(x) * x"), theme.MUTED)
	case f.is_hidden: ui.label(c, note, ui.fitting(c, note.w, "Hidden: Ctrl+T shows it", "Hidden"), theme.MUTED)
	case g_traces && draw.contains(g_plot, c.pointer):
		x := column_x(&g_graph, c.pointer.x - g_plot.x - g_graph.x)
		number: [formulas.FORMAT_BYTES]u8
		text: ui.Phrase
		ui.phrase_add(&text, "x = ", number_short(&number, x))
		y := function_at(f, x)
		ui.phrase_add(&text, "   y = ", "none" if math.is_nan(y) else number_short(&number, y))
		ui.label(c, note, ui.phrase_text(&text), theme.FG_HI)
	}
}

GRAPH_PROMPT :: "y = "

// A button for each function, and one for a new one. The picked one again hides it.
chips_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, click: ^Click) {
	r := r
	count := 0
	for &line, i in g_lines {
		count = i + 1 if line.count > 0 || i == g_function else count
	}
	count = min(count + 1, FUNCTIONS_MOST)
	each := min((r.w + theme.GAP_IN) / count - theme.GAP_IN, ui.columns(c, CHIP_COLUMNS))
	room := each / max(c.text.width, 1) - 3
	for i in 0 ..< count {
		place := draw.split_left(&r, each)
		draw.split_left(&r, theme.GAP_IN)
		if i == g_function {
			draw.rounded_rect(c.surface, place, theme.RADIUS, theme.SURFACE)
		}
		if ui.button(c, place, "") {
			click^ = {kind = .Function, number = i}
		}
		f := &g_functions[i]
		color := theme.MUTED if f.is_hidden else function_color(i)
		text := ui.field_text(&g_lines[i])
		if text == "" {
			ui.label(c, place, "+", color, .Center)
			continue
		}
		size := min(c.text.width, place.h) * 2 / 3
		mark := draw.split_left(&place, 2 * c.text.width)
		draw.rounded_rect(draw.clipped(c.surface, mark), {mark.x + (mark.w - size) / 2, mark.y + (mark.h - size) / 2, size, size}, size / 2, color)
		if room > 0 {
			ui.label(c, place, text[:min(len(text), room)], theme.MUTED if f.is_hidden else theme.FG)
		}
	}
}

is_late :: proc "contextless" () -> bool {
	return ipc.now_us() > g_late_us
}

plot_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	g := &g_graph
	if r.w != g_plot.w || r.h != g_plot.h {
		if g_is_home || g_plot.w == 0 && g.zoom == 1 {
			g.scale, g.x, g.y = HOME_WIDTH / f64(r.w), r.w / 2, r.h / 2
			g.zoom += 1
			g_is_home = true
		} else if g_plot.w > 0 { // the middle stays there
			graph_move(g, (r.w - g_plot.w) / 2, (r.h - g_plot.h) / 2)
		}
	}
	g_plot = r
	if c.wheel != 0 && draw.contains(r, c.pointer) {
		factor := 1.0
		for _ in 0 ..< min(abs(c.wheel), 20) {
			factor *= 1 / ZOOM_WHEEL if c.wheel > 0 else ZOOM_WHEEL
		}
		plot_zoom(factor, c.pointer.x - r.x, c.pointer.y - r.y)
	}
	whole := c.surface
	c.surface = draw.clipped(whole, r)
	defer c.surface = whole
	grid_draw(c, r)

	if g_raster.edges == nil {
		bytes := draw.raster_bytes(GRAPH_SIDE, GRAPH_SIDE, GRAPH_EDGES)
		if !draw.raster_open(&g_raster, ipc.memory_new(bytes)[:bytes], GRAPH_SIDE, GRAPH_SIDE, GRAPH_EDGES) {
			return
		}
	}
	g_unfinished, g_late_us = false, ipc.now_us() + DRAW_US
	from := -g.x
	to := from + min(r.w, COLUMNS_MOST)
	for i in 0 ..< FUNCTIONS_MOST { // the picked one first, and on top of the others in the end
		f := &g_functions[(g_function + i) % FUNCTIONS_MOST]
		if function_shows(f) && !columns_fill(g, f, from, to, is_late) {
			g_unfinished = true
		}
	}
	for i in 1 ..= FUNCTIONS_MOST {
		index := (g_function + i) % FUNCTIONS_MOST
		if function_shows(&g_functions[index]) {
			curve_draw(c, r, &g_functions[index], from, to, function_color(index))
		}
	}
	f := &g_functions[g_function]
	if g_traces && !g_drags && draw.contains(r, c.pointer) && function_shows(f) {
		y := function_at(f, column_x(g, c.pointer.x - r.x - g.x))
		row := f64(g.y) - y / g.scale
		draw.fill(c.surface, {c.pointer.x, r.y, 1, r.h}, theme.BORDER_HI)
		if row >= 0 && row < f64(r.h) {
			DOT :: 4
			draw.rounded_rect(c.surface, {c.pointer.x - DOT, r.y + int(row) - DOT, 2 * DOT + 1, 2 * DOT + 1}, DOT, function_color(g_function))
		}
	}
}

grid_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) {
	g := &g_graph
	step_x, step_y := formulas.step_find(GRID_X * g.scale), formulas.step_find(GRID_Y * g.scale)
	buffer: [formulas.FORMAT_BYTES]u8
	// Lines first, so that no number is behind one
	for pass in 0 ..< 2 {
		first := int(math.ceil(f64(-g.x) * g.scale / step_x.size))
		for i in first ..= first + r.w / GRID_X + 1 {
			x := r.x + int(math.floor(f64(g.x) + f64(i) * step_x.size / g.scale))
			if pass == 0 {
				draw.fill(c.surface, {x, r.y, 1, r.h}, theme.MUTED if i == 0 else theme.BORDER)
			} else {
				y := r.y + clamp(g.y + 1, 0, max(r.h - c.text.height, 0))
				ui.label(c, {x + 3, y, GRID_X, c.text.height}, formulas.step_text(&buffer, step_x, i), theme.MUTED_HI)
			}
		}
		first = int(math.ceil(f64(g.y - r.h) * g.scale / step_y.size))
		for i in first ..= first + r.h / GRID_Y + 1 {
			y := r.y + int(math.floor(f64(g.y) - f64(i) * step_y.size / g.scale))
			if pass == 0 {
				draw.fill(c.surface, {r.x, y, r.w, 1}, theme.MUTED if i == 0 else theme.BORDER)
			} else if i != 0 {
				text := formulas.step_text(&buffer, step_y, i)
				x := r.x + clamp(g.x + 3, 0, max(r.w - ui.columns(c, len(text)), 0))
				ui.label(c, {x, y + 1, ui.columns(c, len(text)), c.text.height}, text, theme.MUTED_HI)
			}
		}
	}
}

@(private = "file")
Curve :: struct {
	path:  draw.Path,
	last:  [2]f64, // where the path is
	below: f64, // rows that are far enough outside
	pen:   draw.Stroke,
	paint: draw.Paint,
	clip:  draw.Clip,
	to:    draw.Surface,
}

curve_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, f: ^Function, from, to: int, color: u32) {
	ops: [PATH_POINTS + 4]draw.Path_Op
	points: [PATH_POINTS + 4][2]f64
	g := &g_graph
	k := Curve {
		path  = draw.path_open(ops[:], points[:]),
		last  = {-1, -1},
		below = 2 * f64(r.h),
		pen   = {width = 2, cap = .Round, join = .Round},
		paint = {color = color, alpha = 255, blend = .Light},
		clip  = draw.clip_open(draw.intersect(r, c.surface.clip), nil),
		to    = c.surface,
	}
	place :: proc "contextless" (g: ^Graph, x, y: f64) -> [2]f64 { // in pixels, from the corner of the picture
		return {f64(g.x) + x / g.scale, clamp(f64(g.y) - y / g.scale, -1e15, 1e15)}
	}
	was: [2]f64
	was_there, was_known := false, false // there is a point to go on from, and nothing unknown behind it
	for number in from ..< to {
		column := column_get(g, f, number)
		if column == nil {
			was_known = false
			continue
		}
		if math.is_nan(column.y) {
			was_there = column.link == .Begins
			was_known = true
			if was_there {
				was = place(g, column.edge.x, column.edge.y)
			}
			continue
		}
		at := place(g, column_x(g, number), column.y)
		if was_there && (was_known || abs(at.y - was.y) < f64(r.h) / 2) {
			curve_line(&k, r, was, at)
		}
		was, was_there, was_known = at, true, column.link != .Unknown
		#partial switch column.link {
		case .Broken: was_there = false
		case .Ends:
			curve_line(&k, r, at, place(g, column.edge.x, column.edge.y))
			was_there = false
		}
	}
	curve_show(&k)
}

// Adds a line, as far as it is not far above or below the picture.
@(private = "file")
curve_line :: proc "contextless" (k: ^Curve, r: draw.Rect, a, b: [2]f64) {
	a, b := a, b
	high, low := -k.below, k.below
	if (a.y < high && b.y < high) || (a.y > low && b.y > low) {
		return
	}
	cut :: proc "contextless" (p, q: [2]f64, high, low: f64) -> [2]f64 {
		if p.y >= high && p.y <= low {
			return p
		}
		edge := high if p.y < high else low
		return {p.x + (q.x - p.x) * (edge - p.y) / (q.y - p.y), edge}
	}
	from, until := cut(a, b, high, low), cut(b, a, high, low)
	corner := [2]f64{f64(r.x), f64(r.y)}
	from, until = from + corner, until + corner
	if k.path.point_count >= PATH_POINTS {
		curve_show(k)
	}
	if k.path.point_count == 0 || from != k.last {
		draw.move_to(&k.path, from.x, from.y)
	}
	draw.line_to(&k.path, until.x, until.y)
	k.last = until
}

@(private = "file")
curve_show :: proc "contextless" (k: ^Curve) {
	if k.path.point_count > 0 {
		draw.path_stroke(&g_raster, k.to, &k.clip, &k.path, draw.MAT2D_ONE, &k.pen, &k.paint)
	}
	draw.path_clear(&k.path)
}
