package inspect

import "lib:draw"
import "lib:keys"
import "lib:theme"
import "lib:ui"

// The tree of what the file consists of, beside its bytes or, in a narrow window, in their place.

TREE_COLUMNS_LEAST :: 26 // our choice
TREE_COLUMNS_MOST  :: 52 // our choice
INDENT_MOST        :: 8 // our choice: deeper ones stand no further to the right
SOFT               :: 40 // of 255, our choice: how much color the ground of a byte has
STRONG             :: 96 // and if it belongs to the picked node

Focus :: enum u8 {
	Bytes,
	Tree,
}

g_focus: Focus // what gets the keys
g_tree_on := true
g_picked: u32 // a node, or 0
g_list: ui.List
@(private="file")
g_rows: [NODES_MOST]u32 // the nodes on show, from the top
@(private="file")
g_rows_version: int // of the tree that they are from

// The file is another one now, or where things are in it may be.
file_changed :: proc "contextless" () {
	move(g_at)
	tree_begin(keep = true)
	g_picked = 0
	g_list = {}
	if g_format == .None {
		g_focus = .Bytes
	}
}

// Whether there is a tree that the user wants to see.
tree_is_wanted :: proc "contextless" () -> bool {
	return g_format != .None && (g_tree_on || g_focus == .Tree)
}

// The deepest node that has this byte.
node_at :: proc "contextless" (at: int) -> u32 {
	one: [1]u32
	tree_cover(at, one[:])
	return one[0]
}

@(private="file")
rows_make :: proc "contextless" () {
	if g_rows_version == g_tree_version {
		return
	}
	g_rows_version = g_tree_version
	count := 0
	if g_format != .None {
		for at := ROOT; at != 0; {
			g_rows[count] = at
			count += 1
			n := node_get(at)
			if n.is_open && n.first != 0 {
				at = n.first
				continue
			}
			for at != 0 && node_get(at).next == 0 {
				at = node_get(at).parent
			}
			at = node_get(at).next // the first one has none
		}
	}
	g_list.count = count
	for index, row in g_rows[:count] {
		if index == g_picked {
			g_list.picked = row
		}
	}
}

// Opens all that is above a node, and picks it.
tree_show :: proc "contextless" (index: u32) {
	g_picked = index
	for above := node_get(index).parent; above != 0; above = node_get(above).parent {
		node_get(above).is_open = true
	}
	g_tree_version += 1
	rows_make()
}

// Picks a node, and takes the cursor to its first byte.
@(private="file")
tree_pick :: proc "contextless" (row: int) {
	if row < 0 || row >= g_list.count {
		return
	}
	g_picked = g_rows[row]
	g_list.picked = row
	if g_size > 0 {
		move(node_get(g_picked).at)
	}
}

@(private="file")
tree_open :: proc "contextless" (index: u32, open: bool) {
	n := node_get(index)
	if n.state != .Leaf && n.is_open != open {
		n.is_open = open
		if open {
			node_want(index)
		}
		g_tree_version += 1
		rows_make()
	}
}

// Goes where the node at the cursor points to, such as from an entry of a table to what it is about.
follow :: proc "contextless" () {
	index := g_picked if g_focus == .Tree else node_at(g_at)
	for index != 0 && node_get(index).target == 0 {
		index = node_get(index).parent
	}
	target := node_get(index).target - 1
	switch {
	case index == 0:       status_set("Nothing here points to a place in the file")
	case target >= g_size: status_set("That is behind the end of the file")
	case:
		jump(target)
		if g_focus == .Tree {
			if to := node_at(target); to != 0 {
				tree_show(to)
			}
		}
	}
}

// Shows the tree with what is at the cursor, or goes back to the bytes.
focus_change :: proc "contextless" () {
	if g_focus == .Tree {
		g_focus = .Bytes
		return
	}
	if g_format == .None {
		status_set("This is no kind of file that has a tree here")
		return
	}
	g_focus, g_tree_on = .Tree, true
	if index := node_at(g_at); index != 0 {
		tree_show(index)
	}
}

// False if it is no key of the tree.
tree_key :: proc "contextless" (key: keys.Key) -> bool {
	rows_make()
	index := g_picked if g_picked != 0 else ROOT
	n := node_get(index)
	switch key {
	case '\n', ' ':
		tree_open(index, !n.is_open)
	case 'l', keys.RIGHT:
		if n.is_open && n.first != 0 {
			tree_show(n.first)
			tree_pick(g_list.picked)
		} else {
			tree_open(index, true)
		}
	case 'h', keys.LEFT:
		if n.is_open && n.state != .Leaf && index != ROOT {
			tree_open(index, false)
		} else if n.parent != 0 {
			tree_show(n.parent)
			tree_pick(g_list.picked)
		}
	case 't', keys.TAB, keys.ESCAPE:
		g_focus = .Bytes
	case:
		if !ui.list_key(&g_list, key) {
			return false
		}
		tree_pick(g_list.picked)
	}
	return true
}

// The color of a node, with the ground mixed in: `part` of 255 of it.
node_color :: proc "contextless" (index: u32) -> u32 {
	colors := [COLORS]u32 {
		theme.CODE_NAME, theme.CODE_STRING, theme.CODE_KEYWORD, theme.CODE_CONSTANT, theme.CODE_NUMBER, theme.CODE_DIRECTIVE,
	}
	return colors[node_get(index).color % COLORS]
}

// draw.blend mixes light, which is right for edges, but a little of a color over a dark ground would be much.
tint :: proc "contextless" (color, part: u32) -> (mixed: u32) {
	for shift := u32(0); shift < 24; shift += 8 {
		mixed |= ((theme.BG >> shift & 0xFF) * (255 - part) + (color >> shift & 0xFF) * part + 127) / 255 << shift
	}
	return
}

tree_draw :: proc "contextless" (r: draw.Rect) {
	c := &g_ui
	if !c.pressed { // a press is for the rows that were there
		rows_make()
	}
	rows, click := ui.list(c, r, &g_list)
	if click != .None && g_list.picked < g_list.count {
		tree_pick(g_list.picked)
		g_mode, g_focus = .Move, .Tree
		n := node_get(g_picked)
		sign := r.x + theme.PADDING + ui.columns(c, 2 * indent(n) + 2)
		if click == .Again || c.pressed_at.x < sign {
			n.is_open = !n.is_open && n.state != .Leaf
			if n.is_open {
				node_want(g_picked)
			}
			g_tree_version += 1 // the next picture has the rows
			g_draw_again = true
		}
	}
	for row, i in ui.list_row(&rows) {
		index := g_rows[i]
		n := node_get(index)
		row := row
		draw.split_left(&row, ui.columns(c, 2 * indent(n)))
		sign := draw.split_left(&row, ui.columns(c, 2))
		if n.state != .Leaf {
			ui.label(c, sign, "-" if n.is_open else "+", theme.MUTED_HI)
		}
		if index != ROOT {
			dot := draw.split_left(&row, ui.columns(c, 1) + theme.GAP_IN)
			size := min(c.text.width, row.h)
			draw.rounded_rect(c.surface, {dot.x, dot.y + (dot.h - size) / 2, size, size}, 2, node_color(index))
		}
		name: ui.Phrase
		node_name(n, &name)
		ui.label_next(c, &row, ui.phrase_text(&name), theme.FG_HI if index == g_picked else theme.FG)
		draw.split_left(&row, c.text.width)
		if n.problem != .None {
			ui.label_next(c, &row, problem_text(n.problem), theme.WARN)
			draw.split_left(&row, c.text.width)
		}
		buffer: [160]u8
		ui.label(c, row, value_text(n, buffer[:]), theme.ERR if n.check == .Wrong else theme.MUTED_HI)
	}
}

@(private="file")
indent :: proc "contextless" (n: ^Node) -> int {
	return min(int(n.depth), INDENT_MOST)
}

@(private="file")
problem_text :: proc "contextless" (problem: Problem) -> string {
	switch problem {
	case .None:
	case .Cut_Off:  return "cut off"
	case .Damaged:  return "damaged"
	case .Too_Many: return "more than can be listed"
	}
	return ""
}

// Its name, what the file calls it, and its number
node_name :: proc "contextless" (n: ^Node, into: ^ui.Phrase) {
	ui.phrase_add(into, n.name)
	if n.label_count > 0 {
		b, text: [48]u8
		wanted := min(n.label_count, len(b))
		count := bytes_get(n.label_at, b[:wanted])
		ui.phrase_add(into, " " if n.name != "" else "", characters_write(b[:count], text[:], n.label_count > wanted))
	}
	if n.number > 0 {
		ui.phrase_add(into, " ")
		ui.phrase_number(into, u64(n.number - 1))
	}
}

// What is at the cursor, from the outside in.
place_draw :: proc "contextless" (r: draw.Rect) {
	c, rest := &g_ui, r
	index := node_at(g_at)
	path: [DEPTH_MOST + 1]u32
	count := 0
	for at := index; at != 0 && at != ROOT && count < len(path); at = node_get(at).parent {
		path[count] = at
		count += 1
	}
	if count == 0 {
		ui.label(c, rest, format_name(g_format), theme.MUTED_HI)
		return
	}
	buffer: [160]u8
	value := value_text(node_get(index), buffer[:])
	#reverse for at, i in path[:count] {
		name: ui.Phrase
		node_name(node_get(at), &name)
		ui.label_next(c, &rest, ui.phrase_text(&name), theme.FG_HI if i == 0 else theme.MUTED_HI)
		ui.label_next(c, &rest, " > " if i > 0 else " = " if value != "" else "", theme.MUTED)
	}
	ui.label(c, rest, value, theme.ACCENT)
}
