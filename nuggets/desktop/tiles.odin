package desktop

import "../../userspace/lib/sys"
import "../window"

// Tiles: each workspace is a tree whose leaves are windows. A node splits its place along the longer
// side, so a new window takes half of the one that had the focus.

Rect :: struct {
	x, y, w, h: int,
}

Node :: struct {
	parent: int,
	child:  [2]int, // 0 in a leaf
	window: int, // of a leaf
	used:   bool,
}

GAP    :: 6
BORDER :: 2

g_nodes: [2 * window.WINDOWS]Node // 0 is no node
g_root:  [SPACES]int
g_focus: [SPACES]int // a window, if the workspace has any
g_full:  [SPACES]bool // the focused window fills the screen
g_space: int // the workspace on show
g_leaf:  [window.WINDOWS]int // 0 if it has no tile
g_where: [window.WINDOWS]int // its workspace
g_rect:  [window.WINDOWS]Rect // of its picture on the screen; empty if it is not shown

// The window with the keys, or -1.
focused :: proc "contextless" () -> int {
	return g_focus[g_space] if g_root[g_space] != 0 else -1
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
node_replace :: proc "contextless" (from, to, space: int) {
	parent := g_nodes[from].parent
	g_nodes[to].parent = parent
	if parent == 0 {
		g_root[space] = to
	} else {
		g_nodes[parent].child[0 if g_nodes[parent].child[0] == from else 1] = to
	}
}

// Splits the tile that has the focus there, and takes it.
tile_add :: proc "contextless" (w, space: int) {
	if space == g_space {
		focus_leave()
	}
	leaf := node_new({window = w})
	if g_root[space] == 0 {
		g_root[space] = leaf
	} else {
		old := g_leaf[g_focus[space]]
		above := node_new({})
		node_replace(old, above, space)
		g_nodes[above].child = {old, leaf}
		g_nodes[old].parent, g_nodes[leaf].parent = above, above
	}
	g_leaf[w], g_where[w], g_focus[space], g_full[space] = leaf, space, w, false
	send(w, {kind = .Blur}) // it may remember keys from before the desktop started again
	if space == g_space {
		focus_enter()
	}
}

// Its neighbor in the tree gets the place, and the focus if it had that.
tile_remove :: proc "contextless" (w: int) {
	leaf, space := g_leaf[w], g_where[w]
	had := g_focus[space] == w
	if had && space == g_space {
		focus_leave()
	}
	above := g_nodes[leaf].parent
	if above == 0 {
		g_root[space] = 0
	} else {
		child := g_nodes[above].child
		other := child[1] if child[0] == leaf else child[0]
		node_replace(above, other, space)
		g_nodes[above] = {}
		for g_nodes[other].child[0] != 0 {
			other = g_nodes[other].child[0]
		}
		if had {
			g_focus[space] = g_nodes[other].window
		}
	}
	g_nodes[leaf] = {}
	g_leaf[w], g_rect[w] = 0, {}
	if had {
		g_full[space] = false
		if space == g_space {
			focus_enter()
		}
	}
}

tiles_swap :: proc "contextless" (a, b: int) {
	g_nodes[g_leaf[a]].window, g_nodes[g_leaf[b]].window = b, a
	g_leaf[a], g_leaf[b] = g_leaf[b], g_leaf[a]
}

// Works out where everything is, and tells the windows their size.
arrange :: proc "contextless" () {
	g_rect = {}
	g_bar = {0, 0, g_screen.w, g_bar.h}
	w := focused()
	if w >= 0 && g_full[g_space] {
		g_rect[w] = g_screen
		g_bar.w = 0
	} else if w >= 0 {
		node_arrange(g_root[g_space], {GAP, g_bar.h + GAP, g_screen.w - 2 * GAP, g_screen.h - g_bar.h - 2 * GAP})
	}
	for r, i in g_rect {
		if t := the_window(i); r.w > 0 && (t.width != u32(r.w) || t.height != u32(r.h)) {
			t.text_size, t.width, t.height = u32(g_text.size), u32(r.w), u32(r.h)
			sys.event_raise(sys.Handle(window.ASK + i))
			sys.event_raise(window.KERNEL)
		}
	}
	dirty_add(g_screen)
}

node_arrange :: proc "contextless" (node: int, r: Rect) {
	n := &g_nodes[node]
	if n.child[0] == 0 {
		g_rect[n.window] = {r.x + BORDER, r.y + BORDER, r.w - 2 * BORDER, r.h - 2 * BORDER}
		return
	}
	a, b := r, r
	if r.w >= r.h {
		a.w = (r.w - GAP) / 2
		b.x, b.w = r.x + a.w + GAP, r.w - a.w - GAP
	} else {
		a.h = (r.h - GAP) / 2
		b.y, b.h = r.y + a.h + GAP, r.h - a.h - GAP
	}
	node_arrange(n.child[0], a)
	node_arrange(n.child[1], b)
}

// The window next to `w` in a direction that shares most of that side, or -1.
neighbor :: proc "contextless" (w: int, direction: [2]int) -> int {
	best, most := -1, 0
	if w < 0 {
		return best
	}
	a := g_rect[w]
	for b, i in g_rect {
		if i == w || b.w <= 0 {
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
	for r, i in g_rect {
		if p.x >= r.x && p.x < r.x + r.w && p.y >= r.y && p.y < r.y + r.h {
			return i
		}
	}
	return -1
}

cut :: proc "contextless" (a, b: Rect) -> Rect {
	x, y := max(a.x, b.x), max(a.y, b.y)
	return {x, y, min(a.x + a.w, b.x + b.w) - x, min(a.y + a.h, b.y + b.h) - y}
}
