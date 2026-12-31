package wm

import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:sys"
import "lib:system/settings"
import "lib:ui/theme"

// Tiles: each workspace is a tree whose leaves are windows. A node splits its place along the longer
// side it has when it is made, so a new window takes half of the one that had the focus.

Rect :: draw.Rect

Node :: struct {
	parent:  int,
	child:   [2]int, // 0 in a leaf
	window:  int, // of a leaf
	used:    bool,
	stacked: bool, // the second child is below the first, and not beside it
	share:   int, // of the first child, in thousandths
	rect:    Rect,
}

Full :: enum {
	None,
	Fullscreen,
	Maximized, // the bar stays
}

// Our choice: a list with a date and a size, or a card with a few words, can still be read
LEAST_COLUMNS :: 20
LEAST_ROWS    :: 6
LEAST_WIDTH   :: 240
LEAST_HEIGHT  :: 160

GAP        :: theme.GAP_IN
BORDER     :: theme.BORDER_SIZE
WORKSPACES :: 10
SCRATCH    :: WORKSPACES // these two come up above the others, and only when they are asked for
MINIMIZED  :: WORKSPACES + 1
SPACES     :: WORKSPACES + 2

g_nodes: [2 * WINDOWS]Node // 0 is no node
g_root:  [SPACES]int
g_focus: [SPACES]int // a window, if the workspace has any
g_full:  [SPACES]Full // the focused window has all the room
g_workspace: int // the one with the keys
g_workspace_under: int // the same, or the one below it if that is one of the two above
g_workspace_before: int // on show before g_workspace_under
g_leaf:  [WINDOWS]int // 0 if it has no tile
g_where: [WINDOWS]int // its workspace
g_rect:  [WINDOWS]Rect // of its picture on the screen; empty if it is not shown

// The window with the keys, or -1.
focused :: proc "contextless" () -> int {
	return g_focus[g_workspace] if workspace_used(g_workspace) else -1
}

node_new :: proc "contextless" (node: Node) -> int {
	for i in 1 ..< len(g_nodes) {
		if !g_nodes[i].used {
			g_nodes[i] = node
			g_nodes[i].used = true
			return i
		}
	}
	return 0 // cannot be: n leaves have n - 1 nodes above them
}

// Puts `to` where `from` is in its tree.
node_replace :: proc "contextless" (from, to, workspace: int) {
	parent := g_nodes[from].parent
	g_nodes[to].parent = parent
	if parent == 0 {
		g_root[workspace] = to
	} else {
		g_nodes[parent].child[0 if g_nodes[parent].child[0] == from else 1] = to
	}
}

// The size below which the picture of no window goes, if the screen allows. [doc:services/05-wm#5] (5.3)
window_least :: proc "contextless" () -> [2]int {
	return {max(LEAST_COLUMNS * g_text.width, LEAST_WIDTH), max(LEAST_ROWS * g_text.height, LEAST_HEIGHT)}
}

// If both halves of a place are still large enough for a window.
can_split :: proc "contextless" (r: Rect) -> bool {
	r, least := r, window_least() + 2 * BORDER
	if r.w < r.h {
		r.h = (r.h - GAP) / 2
	} else {
		r.w = (r.w - GAP) / 2
	}
	return r.w >= least.x && r.h >= least.y
}

// The tile that a new window splits: the one with the focus, or else the largest that can be split; 0 if
// there is none. The caller arranges the windows afterwards, as this asks for places that are not on show.
tile_to_split :: proc "contextless" (workspace: int) -> int {
	node_arrange(g_root[workspace], area(workspace))
	if w := g_focus[workspace]; w >= 0 && g_leaf[w] != 0 && can_split(g_nodes[g_leaf[w]].rect) {
		return g_leaf[w]
	}
	best, most := 0, 0
	for leaf, w in g_leaf {
		if leaf == 0 || g_where[w] != workspace {
			continue
		}
		if r := g_nodes[leaf].rect; r.w * r.h > most && can_split(r) {
			best, most = leaf, r.w * r.h
		}
	}
	return best
}

has_room :: proc "contextless" (workspace: int) -> bool {
	return g_root[workspace] == 0 || tile_to_split(workspace) != 0
}

// Where a new tile goes: there, or on the next workspace that has room. If none has, it stays, and floats.
workspace_with_room :: proc "contextless" (workspace: int) -> int {
	if workspace < WORKSPACES {
		for step in 0 ..< WORKSPACES {
			if at := (workspace + step) % WORKSPACES; has_room(at) {
				return at
			}
		}
	}
	return workspace
}

// Splits a tile there, and takes half of it. One that floats only comes up above the others, and so does one
// that finds no room.
tile_add :: proc "contextless" (w, workspace: int) {
	if workspace == g_workspace {
		focus_leave()
	}
	if !g_floats[w] && !has_room(workspace) {
		g_floats[w], g_crowded[w] = true, true
		if draw.is_empty(g_place[w]) {
			g_place[w] = place_first(workspace)
		}
	}
	leaf := 0 if g_floats[w] else node_new({window = w})
	if leaf == 0 {
		g_uses += 1
		g_level[w] = g_uses
	} else if g_root[workspace] == 0 {
		g_root[workspace] = leaf
	} else {
		old := tile_to_split(workspace)
		r := g_nodes[old].rect
		above := node_new({stacked = r.w < r.h, share = 500})
		node_replace(old, above, workspace)
		g_nodes[above].child = {old, leaf}
		g_nodes[old].parent, g_nodes[leaf].parent = above, above
	}
	g_leaf[w] = leaf
	g_where[w] = workspace
	stack_make()
	g_focus[workspace] = w
	use_know(w)
	g_full[workspace] = .None
	send(w, {kind = .Blur}) // it may remember keys from before we started again
	if workspace == g_workspace {
		focus_enter()
	}
}

leaf_first :: proc "contextless" (node: int) -> int {
	node := node
	for g_nodes[node].child[0] != 0 {
		node = g_nodes[node].child[0]
	}
	return node
}

// Its neighbor in the tree gets the place, and the focus if it had that.
tile_remove :: proc "contextless" (w: int) {
	leaf, workspace := g_leaf[w], g_where[w]
	if leaf == 0 && !g_floats[w] {
		return // it was the overlay
	}
	had := g_focus[workspace] == w
	if had && workspace == g_workspace {
		focus_leave()
	}
	if had {
		g_focus[workspace] = window_recent(workspace, w) // -1 if there is none, and then nobody asks
	}
	if above := g_nodes[leaf].parent; leaf == 0 {
		dirty_add(float_around(g_rect[w]))
	} else if above == 0 {
		g_root[workspace] = 0
	} else {
		child := g_nodes[above].child
		other := child[1] if child[0] == leaf else child[0]
		node_replace(above, other, workspace)
		g_nodes[above] = {}
		if had {
			g_focus[workspace] = g_nodes[leaf_first(other)].window
		}
	}
	if leaf != 0 {
		g_nodes[leaf] = {}
	}
	g_leaf[w], g_rect[w] = 0, {}
	if had {
		g_full[workspace] = .None
		if workspace == g_workspace {
			focus_enter()
		}
	}
}

tiles_swap :: proc "contextless" (a, b: int) {
	g_nodes[g_leaf[a]].window, g_nodes[g_leaf[b]].window = b, a
	g_leaf[a], g_leaf[b] = g_leaf[b], g_leaf[a]
}

// Moves the edge of a tile that has another one behind it on that axis.
tile_resize :: proc "contextless" (w: int, direction: [2]int) {
	if w < 0 {
		return
	}
	for node := g_nodes[g_leaf[w]].parent; node != 0; node = g_nodes[node].parent {
		if n := &g_nodes[node]; n.stacked == (direction.y != 0) {
			n.share = clamp(n.share + 25 * (direction.x + direction.y), 100, 900) // our choice
			arrange()
			return
		}
	}
}

// Where the tiles go. What is below the scratchpad stays in sight around it.
area :: proc "contextless" (workspace: int) -> Rect {
	above := 0 if g_settings.bar_bottom else bar_rows() + theme.GAP_OUT
	m := monitor_for(workspace).rect
	r := Rect{m.x + theme.GAP_OUT, m.y + theme.GAP_OUT + above, m.w - 2 * theme.GAP_OUT, m.h - bar_rows() - 3 * theme.GAP_OUT}
	if workspace < WORKSPACES {
		return r
	}
	x, y := r.w / 12, r.h / 12 // our choice
	return {r.x + x, r.y + y, r.w - 2 * x, r.h - 2 * y}
}

// Works out where everything is, and tells the windows their size.
arrange :: proc "contextless" () {
	if g_workspace >= WORKSPACES && !workspace_used(g_workspace) { // its last window has gone
		g_workspace = g_workspace_under
		focus_enter()
	}
	g_rect = {}
	for m, i in g_monitors[:g_monitor_count] {
		g_strips[i].rect.w = m.rect.w - 2 * theme.GAP_OUT
		workspace_arrange(m.workspace)
	}
	if g_workspace != g_workspace_under {
		workspace_arrange(g_workspace)
	}
	if g_overlay >= 0 {
		on := monitor_rect()
		columns, rows := MENU_COLUMNS, MENU_ROWS
		if is_chooser(&g_windows[g_overlay]) {
			columns, rows = CHOOSER_COLUMNS, CHOOSER_ROWS
		}
		width := min(columns * g_text.width, on.w * 9 / 10)
		height := min(rows * g_text.height, on.h * 8 / 10)
		g_rect[g_overlay] = {on.x + (on.w - width) / 2, on.y + (on.h - height) / 2, width, height}
	}
	for r, i in g_rect {
		t := g_windows[i].shared
		if t == nil || r.w <= 0 {
			continue
		}
		if wanted := settings.preferences(&g_settings); t.preferences != wanted {
			t.preferences = wanted
			sys.event_raise(g_windows[i].peer)
		}
		size_tell(i)
	}
	for &s in g_strips {
		s.shown = {}
	}
	corner_arrange()
	dirty_add(g_screen)
}

// Gives the windows of one workspace their places.
workspace_arrange :: proc "contextless" (workspace: int) {
	if !workspace_used(workspace) {
		return
	}
	w := g_focus[workspace]
	switch g_full[workspace] {
	case .None:
		if g_root[workspace] != 0 {
			node_arrange(g_root[workspace], area(workspace))
		}
		for float in g_stack[:g_stack_count] {
			if g_where[float] == workspace {
				g_rect[float] = place_fit(float)
			}
		}
	case .Fullscreen:
		g_rect[w] = monitor_for(workspace).rect
		g_strips[max(monitor_showing(workspace), 0)].rect.w = 0
	case .Maximized: g_rect[w] = draw.inset(area(workspace), BORDER)
	}
}

node_arrange :: proc "contextless" (node: int, r: Rect) {
	n := &g_nodes[node]
	n.rect = r
	if n.child[0] == 0 {
		g_rect[n.window] = draw.inset(r, BORDER)
		return
	}
	a, b := r, r
	if n.stacked {
		a.h = (r.h - GAP) * n.share / 1000
		b.y, b.h = r.y + a.h + GAP, r.h - a.h - GAP
	} else {
		a.w = (r.w - GAP) * n.share / 1000
		b.x, b.w = r.x + a.w + GAP, r.w - a.w - GAP
	}
	node_arrange(n.child[0], a)
	node_arrange(n.child[1], b)
}

workspace_switch :: proc "contextless" (workspace: int) {
	if workspace == g_workspace {
		return
	}
	deed_know(.Bar)
	if on := monitor_showing(workspace); workspace < WORKSPACES && on >= 0 && on != g_monitor { // it stays there
		monitor_go(on)
		pointer_follow()
		return
	}
	focus_leave()
	if workspace < WORKSPACES && workspace != g_workspace_under {
		g_workspace_before, g_workspace_under = g_workspace_under, workspace
		g_monitors[g_monitor].workspace = workspace
	}
	g_workspace = workspace
	focus_enter()
	arrange()
}

// Shows or hides one of the two above the others. An empty one stays hidden.
special_toggle :: proc "contextless" (workspace: int) {
	if g_workspace == workspace {
		workspace_switch(g_workspace_under)
	} else if workspace_used(workspace) {
		workspace_switch(workspace)
	}
}

// Puts a window at the end of another workspace, which does not come up.
window_send :: proc "contextless" (w, workspace: int) {
	if w < 0 || workspace == g_where[w] {
		return
	}
	tile_remove(w)
	if g_crowded[w] { // it may find room there
		g_floats[w], g_crowded[w] = false, false
	}
	tile_add(w, workspace)
	arrange()
	if g_crowded[w] && workspace < WORKSPACES {
		text: [64]u8
		tell(ipc.name_text(&g_windows[w].name), fmt.bprintf(text[:], "floats, as workspace %i has no room for a tile", workspace + 1), false)
	}
}

// The window next to `w` in a direction that shares most of that side, or -1.
neighbor :: proc "contextless" (w: int, direction: [2]int) -> int {
	best, most := -1, 0
	if w < 0 {
		return best
	}
	a := g_rect[w]
	for b, i in g_rect {
		if i == w || i == g_overlay || g_floats[i] || g_where[i] != g_where[w] || b.w <= 0 {
			continue
		}
		shared, gap: int
		if direction.x != 0 {
			shared = min(a.y + a.h, b.y + b.h) - max(a.y, b.y)
			gap = b.x - a.x - a.w if direction.x > 0 else a.x - b.x - b.w
		} else {
			shared = min(a.x + a.w, b.x + b.w) - max(a.x, b.x)
			gap = b.y - a.y - a.h if direction.y > 0 else a.y - b.y - b.h
		}
		if shared > most && gap >= 0 && gap <= GAP + 2 * BORDER {
			best, most = i, shared
		}
	}
	return best
}

window_at :: proc "contextless" (p: [2]int) -> int {
	if g_overlay >= 0 && draw.contains(g_rect[g_overlay], p) {
		return g_overlay
	}
	#reverse for w in g_stack[:g_stack_count] {
		if workspace_reached(g_where[w]) && draw.contains(draw.inset(g_rect[w], -BORDER if g_rect[w].w > 0 else 0), p) {
			return w
		}
	}
	for r, i in g_rect {
		if workspace_reached(g_where[i]) && i != g_overlay && draw.contains(r, p) {
			return i
		}
	}
	return -1
}
