package edit

import "base:intrinsics"
import "lib:ui/app"
import "lib:ui/keys"

/*
The parts that the window is split into. Each shows a text, with selections and a place of its own, so the same text
can be in two of them. An edit in one moves what is selected in the others along.
*/

VIEWS_MOST    :: 6 // our choice
COLUMNS_LEAST :: 16 // our choice: with less for one of them, only the one with the keys is on show
ROWS_LEAST    :: 3

Rect :: struct {
	x, y, columns, rows: int, // in cells
}

View :: struct {
	using selections: Selections,
	b:       ^Buffer,
	top:     int, // where the first row on show begins
	left:    int, // the first column on show
	loose:   bool, // the wheel has moved it, so it does not follow the cursor
	is_used: bool,
	rect:    Rect, // of its text and gutter; the row below it has its name if there are several
}

// How the window is split: a tree, whose leaves are the views. Number 0 is the top of it.
Node :: struct {
	kind:   enum u8 {
		None,
		View,
		Beside, // the two below it are side by side
		Above, // one is above the other
	},
	view:   u8,
	below:  [2]u8,
	parent: u8,
}

g_views: [VIEWS_MOST]View
g_nodes: [2 * VIEWS_MOST]Node
v: ^View // the one with the keys
g_view_count: int
g_zoomed: bool // there is no room for the others

views_open :: proc "contextless" () {
	v = &g_views[0]
	v.is_used, v.count = true, 1
	v.ranges[0].column = -1
	g_nodes[0] = {kind = .View}
	g_view_count = 1
}

@(private="file")
node_of :: proc "contextless" (view: ^View) -> int {
	for n, i in g_nodes {
		if n.kind == .View && &g_views[n.view] == view {
			return i
		}
	}
	return 0
}

// A second view of the same text, which gets the keys.
view_split :: proc "contextless" (beside: bool) {
	places: [3]int // two nodes and a view
	found := 0
	for n, i in g_nodes {
		if n.kind == .None && i > 0 && found < 2 {
			places[found] = i
			found += 1
		}
	}
	for &view, i in g_views {
		if !view.is_used && found == 2 {
			places[2] = i
			found += 1
		}
	}
	if found < 3 {
		status_set("There are 6 views, and that is the most")
		return
	}
	at := node_of(v)
	new := &g_views[places[2]]
	new.is_used, new.b, new.top, new.left, new.loose = true, v.b, v.top, v.left, false
	selections_copy(&new.selections, &v.selections)
	g_nodes[places[0]] = {kind = .View, view = g_nodes[at].view, parent = u8(at)}
	g_nodes[places[1]] = {kind = .View, view = u8(places[2]), parent = u8(at)}
	g_nodes[at].kind = .Beside if beside else .Above
	g_nodes[at].below = {u8(places[0]), u8(places[1])}
	g_view_count += 1
	v = new
	views_place()
}

// Closes the view with the keys. False if it is the only one.
view_close :: proc "contextless" () -> bool {
	if g_view_count == 1 {
		return false
	}
	mode_rest()
	view_keep(v)
	at := node_of(v)
	above := int(g_nodes[at].parent)
	other := int(g_nodes[above].below[0])
	if other == at {
		other = int(g_nodes[above].below[1])
	}
	v.is_used, v.b = false, nil
	parent := g_nodes[above].parent
	g_nodes[above] = g_nodes[other]
	g_nodes[above].parent = parent
	if g_nodes[above].kind != .View {
		for below in g_nodes[above].below {
			g_nodes[below].parent = u8(above)
		}
	}
	g_nodes[at], g_nodes[other] = {}, {}
	g_view_count -= 1
	for g_nodes[above].kind != .View {
		above = int(g_nodes[above].below[0])
	}
	view_focus(&g_views[g_nodes[above].view])
	views_place()
	return true
}

view_focus :: proc "contextless" (view: ^View) {
	mode_set(.Normal)
	view_keep(v)
	v = view
	g = v.b
	for b, i in g_tabs[:g_tab_count] {
		if b == g {
			g_tab = i
		}
	}
	insert_when_classic()
	g_dirty = true
}

// To the view that is there, seen from the row of the cursor.
view_go :: proc "contextless" (key: keys.Key) {
	if g_zoomed { // the others have no place now, but this has to lead to them
		view_next()
		return
	}
	r := v.rect
	x, y := r.x + r.columns / 2, r.y + clamp(g_cursor_row, 0, max(r.rows - 1, 0))
	switch key {
	case 'h': x = r.x - 2
	case 'l': x = r.x + r.columns + 1
	case 'k': y = r.y - 2
	case 'j': y = r.y + r.rows + 1
	}
	if view := view_at(x, y); view != nil {
		view_focus(view)
	}
}

view_next :: proc "contextless" () {
	at := (intrinsics.ptr_sub(v, &g_views[0]) + 1) % VIEWS_MOST
	for !g_views[at].is_used {
		at = (at + 1) % VIEWS_MOST
	}
	view_focus(&g_views[at])
}

// The view that has a cell, or nil. The row with its name belongs to it.
view_at :: proc "contextless" (column, row: int) -> ^View {
	if g_zoomed {
		return nil
	}
	for &view in g_views {
		r := view.rect
		if view.is_used && column >= r.x && column < r.x + r.columns && row >= r.y && row < r.y + r.rows + names_rows() {
			return &view
		}
	}
	return nil
}

// Whether each view has its name below it
names_rows :: proc "contextless" () -> int {
	return 1 if g_view_count > 1 && !g_zoomed else 0
}

// Gives each view its part of the window.
views_place :: proc "contextless" () {
	all := Rect{0, bar_rows(), max(app.g_grid.columns, 1), max(app.g_grid.rows - 1 - bar_rows(), 1)}
	g_zoomed = false
	if g_view_count > 1 && !node_place(0, all, 0) {
		g_zoomed = true
	}
	if g_view_count == 1 || g_zoomed {
		v.rect = all
	}
}

@(private="file")
node_place :: proc "contextless" (at: int, r: Rect, depth: int) -> bool {
	n := g_nodes[at]
	a, b := r, r
	switch n.kind {
	case .None:
	case .View:
		g_views[n.view].rect = {r.x, r.y, r.columns, r.rows - 1}
		return r.columns >= COLUMNS_LEAST && r.rows > ROWS_LEAST
	case .Beside:
		a.columns = (r.columns - 1) / 2
		b.x, b.columns = r.x + a.columns + 1, r.columns - a.columns - 1
		return depth < VIEWS_MOST && node_place(int(n.below[0]), a, depth + 1) && node_place(int(n.below[1]), b, depth + 1)
	case .Above:
		a.rows = r.rows / 2
		b.y, b.rows = r.y + a.rows, r.rows - a.rows
		return depth < VIEWS_MOST && node_place(int(n.below[0]), a, depth + 1) && node_place(int(n.below[1]), b, depth + 1)
	}
	return false
}

// Remembers with the text what a view has selected in it, for when it is shown again.
view_keep :: proc "contextless" (view: ^View) {
	if b := view.b; b != nil {
		selections_copy(&b.kept, &view.selections)
		b.kept_top = view.top
	}
}

// Shows another text in the view with the keys.
view_show :: proc "contextless" (b: ^Buffer) {
	if v.b == b {
		return
	}
	view_keep(v)
	v.b, v.top, v.left, v.loose = b, b.kept_top, 0, false
	selections_copy(&v.selections, &b.kept)
}

// Moves all that is selected in the text to where it is after the edit in g_edit.
views_shift :: proc "contextless" () {
	shift :: proc "contextless" (s: ^Selections) {
		for &r in s.ranges[:s.count] {
			// A range of more than one character has what comes in right in front of it, if the edit wants that.
			stays := g_edit.starts_stay && r.anchor != r.head
			first := min(r.anchor, r.head)
			r = {place_after(r.anchor, stays && r.anchor == first), place_after(r.head, stays && r.head == first), -1}
		}
	}
	for &view in g_views {
		if view.is_used && view.b == g {
			shift(&view.selections)
			view.top = min(place_after(view.top), g.count)
			if &view != v {
				selections_fix(&view.selections)
			}
		}
	}
	if g.kept.count > 0 {
		shift(&g.kept)
		g.kept_top = place_after(g.kept_top)
		if v.b != g {
			selections_fix(&g.kept)
		}
	}
	for &j in g_jumps[:g_jump_count] {
		if j.b == g {
			j.at = place_after(j.at)
		}
	}
}

// -- Rows. A line is one, or several if long lines are wrapped --

g_wrap: bool

text_columns :: proc "contextless" () -> int {
	return max(v.rect.columns - gutter(), 1)
}

// Where the next row begins that is behind the one at `start`, and whether that is in the same line. If not, it is
// the place behind the line feed, which may be beyond the text.
row_end :: proc "contextless" (start: int) -> (end: int, in_line: bool) {
	if !g_wrap {
		return line_end(start) + 1, false
	}
	// The last column is for the cursor on the line feed.
	width := max(text_columns() - 1, 1)
	at, column, space := start, 0, start
	for {
		c, bytes := character(at)
		if bytes == 0 || c == '\n' {
			return at + 1, false
		}
		column = column_after(column, c)
		if column > width && at > start {
			return space if space > start else at, true
		}
		at += bytes
		if c == ' ' || c == '\t' {
			space = at
		}
	}
}

// The start of the row that a place is in
row_start :: proc "contextless" (at: int) -> int {
	start := line_start(at)
	for g_wrap {
		end, in_line := row_end(start)
		if !in_line || end > at {
			break
		}
		start = end
	}
	return start
}

// The start of the row that is so many further down, or up, as far as there are any.
row_move :: proc "contextless" (start, rows: int) -> int {
	if !g_wrap {
		return line_move(start, rows)
	}
	at := start
	for _ in 0 ..< rows {
		end, _ := row_end(at)
		if end > g.count {
			break
		}
		at = end
	}
	for _ in 0 ..< -rows {
		if at == 0 {
			break
		}
		at = row_start(at - 1)
	}
	return at
}

// How far a place is into its row.
row_column :: proc "contextless" (start, at: int) -> int {
	if !g_wrap {
		return column_of(at)
	}
	column := 0
	for i := start; i < at; {
		c, bytes := character(i)
		column = column_after(column, c)
		i += max(bytes, 1)
	}
	return column
}

// The place in a row that covers a column, or its last one.
row_find :: proc "contextless" (start, column: int) -> int {
	at := column_find(start, column)
	if g_wrap {
		if end, in_line := row_end(start); in_line && at >= end {
			at = previous(end)
		}
	}
	return at
}