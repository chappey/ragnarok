package wm

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:math"
import "lib:sys"
import "lib:ui/theme"

// Windows above the tiles of their workspace, each where the user has put it. [doc:services/05-wm#5] (5.18)

// Our choices, in pixels
FLOAT_SHARE   :: 65 // of 100 of the screen, the first time
FLOAT_IN_SIGHT :: 64 // of each, so that it can be pulled back
FLOAT_STEP    :: 40 // of a key
SHADOW        :: 14
EDGE          :: 6 // around a window, where the left button pulls its sides without Super
EDGE_CORNER   :: 16 // from a corner on, where it pulls two of them
SNAP          :: 8 // from the edge of a monitor on, where a window that is let go takes a part of it

g_floats: [WINDOWS]bool
g_crowded: [WINDOWS]bool // it floats only because no tile had room for it
g_place:  [WINDOWS]Rect // of the picture, as wished, from the top left of its monitor. It stays while the window is a tile
g_used:   [WINDOWS]u64 // rises, for who had the keys last
g_level:  [WINDOWS]u64 // the same, for who is above whom
g_uses:   u64
g_stack:  [WINDOWS]int // all that float, the lowest first
g_stack_count: int
g_drag: struct {
	window:     int, // -1: none
	sides:      [2]int, // that move with the pointer: -1 left or top, 1 right or bottom, 0 none. Both 0: it moves
	from:       [2]int, // where the button went down
	place:      Rect, // before
	snap:       Snap, // what it gets if the button goes up now
}

Snap :: enum {
	None,
	Left,
	Right,
	Whole,
}

g_snapped: [WINDOWS]struct {
	at:     Rect, // where it was put. If it is still there, pulling it away gives it its size back
	before: Rect,
}

workspace_used :: proc "contextless" (workspace: int) -> bool {
	if g_root[workspace] != 0 {
		return true
	}
	for w in g_stack[:g_stack_count] {
		if g_where[w] == workspace {
			return true
		}
	}
	return false
}

// Who had the keys last in a workspace, but for one; or -1.
window_recent :: proc "contextless" (workspace, but: int) -> int {
	best := -1
	for w, i in g_windows {
		if w.shared != nil && i != but && i != g_overlay && g_where[i] == workspace && (best < 0 || g_used[i] > g_used[best]) {
			best = i
		}
	}
	return best
}

use_know :: proc "contextless" (w: int) {
	g_uses += 1
	g_used[w] = g_uses
}

stack_make :: proc "contextless" () {
	g_stack_count = 0
	for floats, w in g_floats {
		if !floats || g_windows[w].shared == nil {
			continue
		}
		at := g_stack_count
		for at > 0 && g_level[g_stack[at - 1]] > g_level[w] {
			g_stack[at] = g_stack[at - 1]
			at -= 1
		}
		g_stack[at] = w
		g_stack_count += 1
	}
}

// Puts a window above all others that float.
window_raise :: proc "contextless" (w: int) {
	if w < 0 || !g_floats[w] || (g_stack_count > 0 && g_stack[g_stack_count - 1] == w) {
		return
	}
	g_uses += 1
	g_level[w] = g_uses
	stack_make()
	dirty_add(float_around(g_rect[w]))
}

// Moves the keys to a window, and shows all of it.
focus_go :: proc "contextless" (w: int) {
	focus(w)
	window_raise(w)
}

float_around :: proc "contextless" (r: Rect) -> Rect {
	return {} if draw.is_empty(r) else draw.inset(r, -BORDER - SHADOW)
}

// Where that is on the screen.
place_of :: proc "contextless" (w: int) -> Rect {
	r, on := g_place[w], monitor_for(g_where[w]).rect
	return {r.x + on.x, r.y + on.y, r.w, r.h}
}

// In the middle, a little further each time.
place_middle :: proc "contextless" (w, h, workspace: int) -> Rect {
	a, on := area(workspace), monitor_for(workspace).rect
	away := (g_stack_count % 6) * 24 // our choice
	return {a.x - on.x + max(a.w - w, 0) / 2 + away, a.y - on.y + max(a.h - h, 0) / 2 + away, w, h}
}

// Where one goes that was only a tile so far.
place_first :: proc "contextless" (workspace: int) -> Rect {
	a := area(workspace)
	return place_middle(a.w * FLOAT_SHARE / 100, a.h * FLOAT_SHARE / 100, workspace)
}

// What a window gets of its wish on this screen.
place_fit :: proc "contextless" (w: int) -> Rect {
	r, a := place_of(w), draw.inset(area(g_where[w]), BORDER)
	least := window_least()
	r.w = clamp(r.w, min(least.x, a.w), a.w)
	r.h = clamp(r.h, min(least.y, a.h), a.h)
	r.x = clamp(r.x, a.x + FLOAT_IN_SIGHT - r.w, a.x + a.w - FLOAT_IN_SIGHT)
	r.y = clamp(r.y, a.y, a.y + a.h - FLOAT_IN_SIGHT)
	return r
}

// Shows it where it was put.
float_place :: proc "contextless" (w: int, r: Rect) {
	on := monitor_for(g_where[w]).rect
	g_place[w] = {r.x - on.x, r.y - on.y, r.w, r.h}
	fit := place_fit(w)
	g_place[w] = {fit.x - on.x, fit.y - on.y, fit.w, fit.h}
	if g_full[g_where[w]] != .None || draw.is_empty(g_rect[w]) || g_rect[w] == fit {
		return
	}
	dirty_add(float_around(g_rect[w]))
	g_rect[w] = fit
	dirty_add(float_around(g_rect[w]))
	size_tell(w)
}

float_toggle :: proc "contextless" (w: int) {
	if w < 0 {
		return
	}
	workspace := g_where[w]
	tile_remove(w)
	g_floats[w], g_crowded[w] = !g_floats[w], false
	if g_floats[w] {
		deed_know(.Float)
		if draw.is_empty(g_place[w]) {
			g_place[w] = place_first(workspace)
		}
	}
	tile_add(w, workspace)
	arrange()
	if g_crowded[w] {
		tell(ipc.name_text(&g_windows[w].name), "still floats, as there is no room for a tile here", false)
	}
}

// Tells a window its size.
size_tell :: proc "contextless" (w: int) {
	t := g_windows[w].shared
	width, height := u32(g_rect[w].w), u32(g_rect[w].h)
	if t.width != width || t.height != height || t.text_size != u32(g_text.size) {
		t.text_size, t.width, t.height = u32(g_text.size), width, height
		sys.event_raise(g_windows[w].peer)
	}
}

// -- With the mouse and Super --

// The window that floats whose border is there, or right beside it, and the sides that would move; or -1.
edge_at :: proc "contextless" (p: [2]int) -> (w: int, sides: [2]int) {
	if g_overlay >= 0 || g_menu != .None || g_typing.modifiers & SUPER != 0 || toast_at(p) >= 0 || corner_at(p) || captor() >= 0 {
		return -1, {}
	}
	#reverse for i in g_stack[:g_stack_count] {
		r := g_rect[i]
		if draw.is_empty(r) || !workspace_reached(g_where[i]) || !draw.contains(draw.inset(r, -EDGE), p) {
			continue
		}
		if draw.contains(r, p) || g_full[g_where[i]] != .None {
			break
		}
		x := -1 if p.x < r.x + EDGE_CORNER else 1 if p.x >= r.x + r.w - EDGE_CORNER else 0
		y := -1 if p.y < r.y + EDGE_CORNER else 1 if p.y >= r.y + r.h - EDGE_CORNER else 0
		return i, {x, y}
	}
	return -1, {}
}

// The left button moves, any other pulls the sides that are nearest, unless they are known.
drag_begin :: proc "contextless" (w: int, button: u8, sides := [2]int{}) {
	focus_go(w)
	r := g_rect[w]
	g_drag = {window = w, from = g_pointer, place = r, sides = sides}
	if button == 1 {
		return
	}
	at := [2]int{(g_pointer.x - r.x) * 3 / max(r.w, 1), (g_pointer.y - r.y) * 3 / max(r.h, 1)} // thirds
	g_drag.sides = {clamp(at.x - 1, -1, 1), clamp(at.y - 1, -1, 1)}
	if g_drag.sides == {} {
		g_drag.sides = {-1 if g_pointer.x < r.x + r.w / 2 else 1, -1 if g_pointer.y < r.y + r.h / 2 else 1}
	}
}

drag_move :: proc "contextless" () {
	d := &g_drag
	if g_windows[d.window].shared == nil || !g_floats[d.window] || g_where[d.window] != g_workspace {
		drag_end(drops = false)
		return
	}
	if on := monitor_at(g_pointer); d.sides == {} && on != g_monitor && g_workspace < WORKSPACES { // it goes along
		w := d.window
		window_send(w, g_monitors[on].workspace)
		monitor_go(on)
		focus_go(w)
	}
	by := g_pointer - d.from
	if s := &g_snapped[d.window]; d.sides == {} && s.at == d.place && s.at.w > 0 && max(abs(by.x), abs(by.y)) > SNAP {
		d.place.x = d.from.x - (d.from.x - s.at.x) * s.before.w / s.at.w // the pointer stays above the same part of it
		d.place.w, d.place.h = s.before.w, s.before.h
		s^ = {}
	}
	r := d.place
	if d.sides == {} {
		r.x, r.y = r.x + by.x, r.y + by.y
		drag_snap()
	}
	// The other side stays, also at the least size.
	least := window_least()
	switch d.sides.x {
	case 1: r.w = max(r.w + by.x, least.x)
	case -1:
		r.w = max(r.w - by.x, least.x)
		r.x = d.place.x + d.place.w - r.w
	}
	switch d.sides.y {
	case 1: r.h = max(r.h + by.y, least.y)
	case -1:
		r.h = max(r.h - by.y, least.y)
		r.y = d.place.y + d.place.h - r.h
	}
	float_place(d.window, r)
}

// Looks at which edge of the monitor the pointer is.
@(private = "file")
drag_snap :: proc "contextless" () {
	on, snap := g_monitors[monitor_at(g_pointer)].rect, Snap.None
	switch {
	case g_pointer.x < on.x + SNAP:         snap = .Left
	case g_pointer.x >= on.x + on.w - SNAP: snap = .Right
	case g_pointer.y < on.y + SNAP:         snap = .Whole
	}
	if snap != g_drag.snap {
		dirty_add(snap_rect())
		g_drag.snap = snap
		dirty_add(snap_rect())
	}
}

// What the window would get, with its border.
@(private = "file")
snap_rect :: proc "contextless" () -> Rect {
	a := area(g_workspace)
	half := (a.w - GAP) / 2
	switch g_drag.snap {
	case .None:
	case .Left:  return {a.x, a.y, half, a.h}
	case .Right: return {a.x + a.w - half, a.y, half, a.h}
	case .Whole: return a
	}
	return {}
}

// The button is up, or the user does not want to go on.
drag_end :: proc "contextless" (drops: bool) {
	d := &g_drag
	w, snap, at := d.window, d.snap, snap_rect()
	d.window, d.snap = -1, .None
	dirty_add(at)
	if w < 0 || !drops || snap == .None {
		return
	}
	if snap == .Whole { // and later back to where it was
		float_place(w, d.place)
		g_full[g_where[w]] = .Maximized
		arrange()
		return
	}
	float_place(w, draw.inset(at, BORDER))
	g_snapped[w] = {g_rect[w], d.place}
}

// The part of the screen that waits for the window.
snap_draw :: proc "contextless" (to: draw.Surface) {
	SHOWS :: 48 // our choice, of 255
	r := snap_rect()
	part := draw.intersect(r, to.clip)
	if draw.is_empty(part) {
		return
	}
	for y in part.y ..< part.y + part.h {
		down := f64(max(r.y + theme.RADIUS_HIGH - y, y - (r.y + r.h - theme.RADIUS_HIGH) + 1, 0)) // into a corner
		cut := theme.RADIUS_HIGH - int(math.sqrt(max(theme.RADIUS_HIGH * theme.RADIUS_HIGH - down * down, 0)))
		first, end := max(part.x, r.x + cut), min(part.x + part.w, r.x + r.w - cut)
		for &pixel in to.pixels[y * to.pitch + first:][:max(end - first, 0)] {
			pixel = draw.blend_plain(pixel, theme.ACCENT, SHOWS)
		}
	}
	draw.stroke_rounded(to, r, theme.RADIUS_HIGH, BORDER, theme.ACCENT)
}

// -- Without it --

// The nearest window whose middle is in a direction, or -1.
window_toward :: proc "contextless" (w: int, direction: [2]int) -> int {
	best, least := -1, max(int)
	if w < 0 {
		return best
	}
	middle :: proc "contextless" (r: Rect) -> [2]int {
		return {r.x + r.w / 2, r.y + r.h / 2}
	}
	for r, i in g_rect {
		if i == w || i == g_overlay || g_where[i] != g_where[w] || draw.is_empty(r) {
			continue
		}
		by := middle(r) - middle(g_rect[w])
		along := by.x * direction.x + by.y * direction.y
		across := abs(by.x * direction.y) + abs(by.y * direction.x)
		if along > 0 && along + 2 * across < least {
			best, least = i, along + 2 * across
		}
	}
	return best
}

// -- Drawing --

// Whether a window, or its shadow, is above another one in some part of the screen.
floats_cover :: proc "contextless" (below: int, r: Rect) -> bool {
	for w in g_stack[:g_stack_count] {
		if w != below && (!g_floats[below] || g_level[w] > g_level[below]) && !draw.is_empty(draw.intersect(float_around(g_rect[w]), r)) {
			return true
		}
	}
	return false
}

// Around something with round corners. It fades with the distance from them.
shadow_draw :: proc "contextless" (to: draw.Surface, around: Rect) {
	if draw.is_empty(around) { // there was no memory for it
		return
	}
	REACH :: theme.RADIUS_HIGH + SHADOW
	@(static) keeps: [REACH * REACH]u16 // of 256, by the square of the distance from the middle of the corner
	@(static) dark: u32 // for which they are
	if dark != theme.SHADOW {
		dark = theme.SHADOW
		for &keep, i in keeps {
			left := f64(SHADOW) - max(math.sqrt(f64(i)) - theme.RADIUS_HIGH, 0)
			keep = u16(256 - f64(dark) * left * left / (SHADOW * SHADOW))
		}
	}
	r := draw.intersect(to.clip, draw.inset(around, -SHADOW))
	inner := draw.inset(around, theme.RADIUS_HIGH)
	for y in r.y ..< r.y + r.h {
		down := max(inner.y - y, y - inner.y - inner.h + 1, 0)
		row := to.pixels[y * to.pitch:]
		for x := r.x; x < r.x + r.w; x += 1 {
			side := max(inner.x - x, x - inner.x - inner.w + 1, 0)
			if side < theme.RADIUS_HIGH && down == 0 || side == 0 && down < theme.RADIUS_HIGH {
				x = max(inner.x + inner.w - 1, x) // it hides that itself
				continue
			}
			if away := side * side + down * down; away < len(keeps) {
				keep, pixel := u32(keeps[away]), row[x]
				row[x] = (pixel & 0xFF00FF) * keep >> 8 & 0xFF00FF | (pixel & 0x00FF00) * keep >> 8 & 0x00FF00
			}
		}
	}
}

// With its shadow, for what we show above the windows.
card_dirty :: proc "contextless" (r: Rect) {
	if !draw.is_empty(r) {
		dirty_add(draw.inset(r, -SHADOW))
	}
}
// The picture of a window, as large as it has drawn it. Empty if what it says of that cannot be.
window_picture :: proc "contextless" (w: int) -> draw.Surface {
	t := g_windows[w].shared
	width := int(min(intrinsics.atomic_load_explicit(&t.drawn_width, .Acquire), u32(g_screen.w)))
	height := int(min(intrinsics.volatile_load(&t.drawn_height), u32(g_screen.h)))
	if width * height > g_windows[w].pixels {
		width = 0
	}
	return draw.surface(ipc.pixels(t), width, width, height)
}
