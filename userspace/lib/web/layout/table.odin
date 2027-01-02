package layout

import "lib:web/css"

// Tables. https://www.w3.org/TR/CSS22/tables.html
// Borders that collapse belong to both cells beside them. Each has a half of them in its box, and draws all of them.

COLUMNS_MOST :: 128 // our choice

// What is known about each column. They stand one after another in Layout.columns.
@(private)
Column :: enum u8 {
	Least,
	Most,
	Percent,
	Fixed, // a width was asked for
	Width,
	Spanned, // rows that a cell from above still takes
}

@(private)
Grid :: struct {
	all:     []f32,
	columns: int,
	space_x, space_y: f32,
	is_fixed: bool, // what is in the cells does not count
}

@(private)
col :: #force_inline proc "contextless" (g: ^Grid, what: Column, column: int) -> ^f32 {
	return &g.all[int(what) * COLUMNS_MOST + column]
}

@(private)
grid_open :: proc "contextless" (l: ^Layout, box: u32) -> (g: Grid, ok: bool) {
	SIZE :: COLUMNS_MOST * len(Column)
	if l.column_count + SIZE > len(l.columns) {
		l.cut = true
		return
	}
	g.all = l.columns[l.column_count:][:SIZE]
	l.column_count += SIZE
	for &v in g.all {
		v = 0
	}
	s := style(l, box)
	kind := s.length[.Width].kind
	g.is_fixed = s.word[.Table_Layout] == .Fixed && (kind == .Length || kind == .Stretch || kind == .Stretch_To)
	if s.word[.Border_Collapse] != .Collapse {
		g.space_x, g.space_y = s.length[.Spacing_X].px, s.length[.Spacing_Y].px
	}
	return g, true
}

@(private)
grid_close :: proc "contextless" (l: ^Layout) {
	l.column_count -= COLUMNS_MOST * len(Column)
}

// The rows of a table: the head first, the foot last, and all others between. Only the first group of its kind is that, and more of
// them are like any other. https://www.w3.org/TR/CSS22/tables.html#table-display
@(private)
Rows :: struct {
	table: u32,
	ends:  [2]u32, // the head and the foot, once `known`
	known: bool,
	pass:  int,
	group: u32,
	row:   u32,
}

@(private)
row_next :: proc "contextless" (l: ^Layout, r: ^Rows) -> u32 {
	if r.row != 0 && r.group != 0 {
		r.row = l.boxes[r.row].next
		if r.row != 0 {
			return r.row
		}
	}
	if !r.known {
		r.known = true
		for at := l.boxes[r.table].first; at != 0; at = l.boxes[at].next {
			#partial switch style(l, at).word[.Display] {
			case .Table_Header_Group: r.ends[0] = r.ends[0] if r.ends[0] != 0 else at
			case .Table_Footer_Group: r.ends[1] = r.ends[1] if r.ends[1] != 0 else at
			}
		}
	}
	for {
		at := r.group if r.group != 0 else r.row
		at = l.boxes[at].next if at != 0 else l.boxes[r.table].first
		r.group, r.row = 0, 0
		for ; at != 0; at = l.boxes[at].next {
			b := &l.boxes[at]
			pass := 0 if at == r.ends[0] else 2 if at == r.ends[1] else 1
			if pass != r.pass {
				continue
			}
			if b.kind == .Row {
				r.row = at
				return at
			}
			if b.kind == .Group && b.first != 0 {
				r.group, r.row = at, b.first
				if l.boxes[r.row].kind == .Row {
					return r.row
				}
			}
		}
		if r.pass == 2 {
			return 0
		}
		r.pass += 1
	}
}

// -- Borders that collapse --

// The border of an element that wants to be at an edge
@(private)
Edge :: struct {
	style: u32, // 0 is none
	side:  css.Side,
	width: f32,
	rank:  int, // of its style, the higher the better
}

EDGE_HIDDEN :: 9 // the rank before all others

// Takes the border of a box if it goes before the one that is there.
// https://www.w3.org/TR/CSS22/tables.html#border-conflict-resolution
@(private)
edge_take :: proc "contextless" (l: ^Layout, e: ^Edge, box: u32, side: css.Side) {
	if box == 0 {
		return
	}
	s := style(l, box)
	width, rank := s.length[css.Lengths(int(css.Lengths.Border_Top_Width) + int(side))].px, 0
	#partial switch s.word[css.Words(int(css.Words.Border_Top_Style) + int(side))] {
	case .None: return
	case .Hidden: width, rank = 1e6, EDGE_HIDDEN
	case .Double: rank = 8
	case .Solid: rank = 7
	case .Dashed: rank = 6
	case .Dotted: rank = 5
	case .Ridge: rank = 4
	case .Outset: rank = 3
	case .Groove: rank = 2
	case .Inset: rank = 1
	}
	if e.style == 0 || width > e.width || width == e.width && rank > e.rank {
		e^ = {l.boxes[box].style, side, width, rank}
	}
}

// Gives a cell the border that won. If others share the same side with it, they draw their parts over it themselves.
@(private)
edge_give :: proc "contextless" (l: ^Layout, e: Edge, cell: u32, side: css.Side, alone: bool) {
	if cell == 0 {
		return
	}
	k := &l.boxes[cell]
	width := e.width if e.rank != EDGE_HIDDEN else 0
	k.edges[side] = max(k.edges[side], u8(clamp(width, 0, 255)))
	if !alone {
		return
	}
	to := style(l, cell)
	at := int(side)
	if e.style == 0 {
		to.length[css.Lengths(int(css.Lengths.Border_Top_Width) + at)] = {}
		return
	}
	from := l.c.styles[e.style].word[css.Words(int(css.Words.Border_Top_Style) + int(e.side))]
	ink := l.c.styles[e.style].color[css.Colors(int(css.Colors.Border_Top_Color) + int(e.side))]
	to.length[css.Lengths(int(css.Lengths.Border_Top_Width) + at)] = {px = width}
	to.word[css.Words(int(css.Words.Border_Top_Style) + at)] = from
	to.color[css.Colors(int(css.Colors.Border_Top_Color) + at)] = ink
}

// The table that a part of it is in, or a cell or a caption
@(private)
table_of :: proc "contextless" (l: ^Layout, box: u32) -> u32 {
	at := l.boxes[box].parent
	for is_table_part(&l.boxes[at]) {
		at = l.boxes[at].parent
	}
	return at
}

// The group that a column is in, or 0
@(private)
column_group :: proc "contextless" (l: ^Layout, table, column: u32) -> u32 {
	parent := l.boxes[column].parent if column != 0 else 0
	return parent if parent != table else 0
}

// The box of a column, or 0
@(private)
column_at :: proc "contextless" (l: ^Layout, table: u32, column: int) -> u32 {
	left := column
	for child := l.boxes[table].first; child != 0; child = l.boxes[child].next {
		if l.boxes[child].kind != .Column {
			continue
		}
		in_group := l.boxes[child].first != 0
		for at := l.boxes[child].first if in_group else child; at != 0; at = l.boxes[at].next if in_group else 0 {
			left -= int(l.boxes[at].columns)
			if left < 0 {
				return at
			}
		}
	}
	return 0
}

// Gives the columns their places, for their backgrounds.
@(private)
columns_place :: proc "contextless" (l: ^Layout, table: u32, g: ^Grid, top, h: f32) {
	turned := from_right(style(l, table)) // https://www.w3.org/TR/CSS22/tables.html#model: the first column is at the right
	x := l.boxes[table].pad[.Right if turned else .Left] + g.space_x
	column := 0
	for child := l.boxes[table].first; child != 0; child = l.boxes[child].next {
		if l.boxes[child].kind != .Column {
			continue
		}
		in_group := l.boxes[child].first != 0
		first := x
		for at := l.boxes[child].first if in_group else child; at != 0; at = l.boxes[at].next if in_group else 0 {
			b := &l.boxes[at]
			b.x, b.y, b.h = x - first if in_group else x, 0 if in_group else top, h
			before := x
			for _ in 0 ..< int(b.columns) {
				if column < g.columns {
					x += col(g, .Width, column)^ + g.space_x
				}
				column += 1
			}
			b.w = max(x - before - g.space_x, 0)
			if turned && !in_group {
				b.x = l.boxes[table].w - b.x - b.w
			}
		}
		if in_group {
			b := &l.boxes[child]
			b.x, b.y, b.w, b.h = first, top, max(x - first - g.space_x, 0), h
			if turned {
				b.x = l.boxes[table].w - b.x - b.w
				for at := b.first; at != 0; at = l.boxes[at].next {
					l.boxes[at].x = b.w - l.boxes[at].x - l.boxes[at].w
				}
			}
		}
	}
}

// Finds the border at every edge between cells, before anything asks how wide a cell is, and while the table is not turned: what wins is a side on the page.
// https://www.w3.org/TR/CSS22/tables.html#collapsing-borders
@(private)
edges_share :: #force_no_inline proc "contextless" (l: ^Layout, table: u32) {
	Place :: struct {
		cell:    u32, // the last one in this column, or 0 if nothing is above
		column:  u32, // its box, or 0
		spanned: u16, // rows that the cell still takes
	}
	places: [COLUMNS_MOST]Place
	column_count, row_count := 0, 0
	for child := l.boxes[table].first; child != 0; child = l.boxes[child].next {
		if l.boxes[child].kind != .Column {
			continue
		}
		in_group := l.boxes[child].first != 0
		for at := l.boxes[child].first if in_group else child; at != 0; at = l.boxes[at].next if in_group else 0 {
			for _ in 0 ..< int(l.boxes[at].columns) {
				if column_count < COLUMNS_MOST {
					places[column_count].column = at
					column_count += 1
				}
			}
		}
	}
	rows := Rows{table = table}
	for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) {
		column := 0
		for cell := l.boxes[row].first; cell != 0; cell = l.boxes[cell].next {
			k := &l.boxes[cell]
			if k.kind != .Cell {
				continue
			}
			for column < COLUMNS_MOST && places[column].spanned > 0 {
				column += 1
			}
			k.column = u16(column)
			for i in column ..< min(column + int(k.columns), COLUMNS_MOST) {
				places[i].spanned = k.rows
			}
			column = min(column + int(k.columns), COLUMNS_MOST)
			column_count = max(column_count, column)
		}
		for &p in places {
			p.spanned -= 1 if p.spanned > 0 else 0
		}
		row_count += 1
	}
	t := &l.boxes[table]
	if column_count == 0 || row_count == 0 { // then its borders are its own
		s := style(l, table)
		for side in css.Side {
			t.edges[side] = u8(clamp(2 * s.length[css.Lengths(int(css.Lengths.Border_Top_Width) + int(side))].px, 0, 255))
		}
		return
	}
	t.shared, t.edges = true, {}
	sides := sides_of(l, table) if t.axes.down else css.SIDES_SAME
	top, bottom, start, stop := sides[.Top], sides[.Bottom], sides[.Left], sides[.Right]
	if from_right(style(l, table)) {
		start, stop = stop, start
	}
	for &p in places {
		p.spanned = 0
	}
	rows = {table = table}
	number := 0
	row_above, group_above := u32(0), u32(0)
	for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) {
		group := rows.group
		for cell := l.boxes[row].first; cell != 0; cell = l.boxes[cell].next {
			k := &l.boxes[cell]
			from := int(k.column)
			if k.kind != .Cell || from >= column_count {
				continue
			}
			k.shared = true
			end := min(from + int(k.columns), column_count)
			first := places[from].column
			// The top. Of two elements of the same kind the one that comes first in the row or the table is taken first.
			e: Edge
			for i in from ..< end {
				edge_take(l, &e, places[i].cell, bottom)
			}
			edge_take(l, &e, cell, top)
			edge_take(l, &e, row_above, bottom)
			edge_take(l, &e, row, top)
			if number == 0 || group != group_above {
				edge_take(l, &e, group_above, bottom)
				edge_take(l, &e, group, top)
			}
			if number == 0 {
				edge_take(l, &e, first, top)
				edge_take(l, &e, column_group(l, table, first), top)
				edge_take(l, &e, table, top)
			}
			edge_give(l, e, cell, top, true)
			for i in from ..< end {
				if above := places[i].cell; above != 0 {
					edge_give(l, e, above, bottom, l.boxes[above].columns == 1)
				}
			}
			if number == 0 {
				t.edges[top] = max(t.edges[top], k.edges[top])
			}
			// The side where the row begins
			before := places[from - 1] if from > 0 else {}
			e = {}
			edge_take(l, &e, before.cell, stop)
			edge_take(l, &e, cell, start)
			if from == 0 {
				edge_take(l, &e, row, start)
				edge_take(l, &e, group, start)
			}
			edge_take(l, &e, before.column, stop)
			edge_take(l, &e, first, start)
			if one, other := column_group(l, table, before.column), column_group(l, table, first); one != other || from == 0 {
				edge_take(l, &e, one, stop)
				edge_take(l, &e, other, start)
			}
			if from == 0 {
				edge_take(l, &e, table, start)
			}
			edge_give(l, e, cell, start, true)
			if before.cell != 0 {
				edge_give(l, e, before.cell, stop, l.boxes[before.cell].rows == 1)
			}
			if from == 0 && number == 0 {
				t.edges[start] = k.edges[start]
			}
			// The other side, at the end of the table or at a cell that began further up
			if end == column_count || places[end].spanned > 0 {
				e = {}
				after := places[end].cell if end < column_count else 0
				edge_take(l, &e, cell, stop)
				edge_take(l, &e, after, start)
				if end == column_count {
					last := places[end - 1].column
					edge_take(l, &e, row, stop)
					edge_take(l, &e, group, stop)
					edge_take(l, &e, last, stop)
					edge_take(l, &e, column_group(l, table, last), stop)
					edge_take(l, &e, table, stop)
				}
				edge_give(l, e, cell, stop, true)
				edge_give(l, e, after, start, false)
				if end == column_count && number == 0 {
					t.edges[stop] = k.edges[stop]
				}
			}
			if number + int(k.rows) >= row_count {
				e = {}
				edge_take(l, &e, cell, bottom)
				edge_take(l, &e, row, bottom)
				edge_take(l, &e, group, bottom)
				edge_take(l, &e, first, bottom)
				edge_take(l, &e, column_group(l, table, first), bottom)
				edge_take(l, &e, table, bottom)
				edge_give(l, e, cell, bottom, true)
				t.edges[bottom] = max(t.edges[bottom], k.edges[bottom])
			}
			for i in from ..< end {
				places[i].cell, places[i].spanned = cell, k.rows
			}
		}
		for &p in places {
			if p.spanned == 0 { // nothing is there in this row
				p.cell = 0
			} else {
				p.spanned -= 1
			}
		}
		row_above, group_above = row, group
		number += 1
	}
	rows = {table = table}
	for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) { // what the cells got is for their other style, too
		for cell := l.boxes[row].first; cell != 0; cell = l.boxes[cell].next {
			if k := &l.boxes[cell]; k.twin != 0 {
				css.style_turn_again(l.c, k.style, k.twin, sides_of(l, cell))
			}
		}
	}
}

// -- Widths --

// Those of a table that does not look into its cells. https://www.w3.org/TR/CSS22/tables.html#fixed-table-layout
@(private)
fixed_measure :: proc "contextless" (l: ^Layout, g: ^Grid, table: u32) {
	rows := Rows{table = table}
	is_first := true
	for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) {
		column := 0
		for cell := l.boxes[row].first; cell != 0; cell = l.boxes[cell].next {
			k := &l.boxes[cell]
			if k.kind != .Cell {
				continue
			}
			for column < COLUMNS_MOST && col(g, .Spanned, column)^ > 0 {
				column += 1
			}
			k.column = u16(column)
			if column >= COLUMNS_MOST {
				l.cut = true
				continue
			}
			span := min(int(k.columns), COLUMNS_MOST - column)
			for i in column ..< column + span {
				col(g, .Spanned, i)^ = f32(k.rows)
			}
			if is_first {
				edges_make(l, cell, 0)
				w, ok := width_from(l, cell, .Width, 0)
				part := f32(style(l, cell).length[.Width].part) / 10000
				for i in column ..< column + span {
					if !ok || col(g, .Fixed, i)^ != 0 || col(g, .Percent, i)^ != 0 {
						continue
					}
					if part != 0 {
						col(g, .Percent, i)^ = part / f32(span)
						if style(l, cell).word[.Box_Sizing] != .Border_Box {
							col(g, .Least, i)^ = across(k.pad) / f32(span)
						}
					} else {
						col(g, .Fixed, i)^ = max(w - g.space_x * f32(span - 1), 0) / f32(span)
					}
				}
			}
			column += span
			g.columns = max(g.columns, column)
		}
		for i in 0 ..< COLUMNS_MOST {
			v := col(g, .Spanned, i)
			v^ = max(v^ - 1, 0)
		}
		is_first = false
	}
	for i in 0 ..< g.columns {
		col(g, .Least, i)^ = max(col(g, .Least, i)^, col(g, .Fixed, i)^)
		col(g, .Most, i)^ = col(g, .Least, i)^
	}
}

@(private)
fixed_share :: proc "contextless" (g: ^Grid, room: f32) {
	used, free := f32(0), 0
	for i in 0 ..< g.columns {
		w := col(g, .Least, i)^ + col(g, .Percent, i)^ * room
		col(g, .Width, i)^ = w
		used += w
		free += 1 if w == 0 else 0
	}
	spare := max(room - used, 0)
	for i in 0 ..< g.columns {
		w := col(g, .Width, i)
		if free > 0 {
			w^ += spare / f32(free) if w^ == 0 else 0
		} else {
			w^ += spare * w^ / used
		}
	}
}

// Finds the column of each cell, and what the cells want. https://www.w3.org/TR/CSS22/tables.html#auto-table-layout
@(private)
grid_measure :: proc "contextless" (l: ^Layout, g: ^Grid, table: u32) {
	at := 0
	for child := l.boxes[table].first; child != 0; child = l.boxes[child].next {
		if l.boxes[child].kind != .Column {
			continue
		}
		columns_take(l, g, child, &at)
	}
	if g.is_fixed {
		g.columns = at
		fixed_measure(l, g, table)
		return
	}
	rows := Rows{table = table}
	for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) {
		column := 0
		for cell := l.boxes[row].first; cell != 0; cell = l.boxes[cell].next {
			k := &l.boxes[cell]
			if k.kind != .Cell {
				continue
			}
			for column < COLUMNS_MOST && col(g, .Spanned, column)^ > 0 {
				column += 1
			}
			if column >= COLUMNS_MOST { // no other pass looks at a cell that is behind all columns
				l.cut = true
				k.column = COLUMNS_MOST
				continue
			}
			span := min(int(k.columns), COLUMNS_MOST - column)
			k.column = u16(column)
			for i in 0 ..< span {
				col(g, .Spanned, column + i)^ = f32(k.rows)
			}
			edges_make(l, cell, 0)
			widths_find(l, cell)
			g.columns = max(g.columns, column + span)
			if span == 1 {
				s := style(l, cell)
				col(g, .Least, column)^ = max(col(g, .Least, column)^, k.least)
				v := s.length[.Width]
				if v.kind == .Length && v.part != 0 {
					col(g, .Percent, column)^ = max(col(g, .Percent, column)^, f32(v.part) / 10000)
					col(g, .Most, column)^ = max(col(g, .Most, column)^, k.most)
				} else if v.kind == .Length {
					col(g, .Fixed, column)^ = max(col(g, .Fixed, column)^, k.most)
					col(g, .Most, column)^ = max(col(g, .Most, column)^, k.most)
				} else {
					col(g, .Most, column)^ = max(col(g, .Most, column)^, k.most)
				}
			}
			column += span
		}
		for i in 0 ..< COLUMNS_MOST {
			v := col(g, .Spanned, i)
			v^ = max(v^ - 1, 0)
		}
	}
	// Cells over several columns share out what they want more.
	rows = Rows{table = table}
	for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) {
		for cell := l.boxes[row].first; cell != 0; cell = l.boxes[cell].next {
			k := &l.boxes[cell]
			if k.kind != .Cell || k.columns < 2 || int(k.column) >= g.columns {
				continue
			}
			from := int(k.column)
			span := min(int(k.columns), g.columns - from)
			between := g.space_x * f32(span - 1)
			for what in ([2]Column{.Least, .Most}) {
				want := (k.least if what == .Least else k.most) - between
				have, weight, free := f32(0), f32(0), 0
				for i in from ..< from + span {
					have += col(g, what, i)^
					weight += col(g, .Most, i)^
					free += 1 if col(g, .Fixed, i)^ == 0 && col(g, .Percent, i)^ == 0 else 0
				}
				if want <= have {
					continue
				}
				for i in from ..< from + span {
					if free > 0 && (col(g, .Fixed, i)^ != 0 || col(g, .Percent, i)^ != 0) {
						continue
					}
					part := col(g, .Most, i)^ / weight if weight > 0 && free == 0 else 1 / f32(free if free > 0 else span)
					col(g, what, i)^ += (want - have) * part
				}
			}
		}
	}
	for i in 0 ..< g.columns {
		most := col(g, .Most, i)
		most^ = max(most^, col(g, .Least, i)^)
		if fixed := col(g, .Fixed, i); fixed^ > 0 {
			fixed^ = max(fixed^, col(g, .Least, i)^)
			most^ = fixed^
		}
	}
}

// Widths from <col>
@(private)
columns_take :: proc "contextless" (l: ^Layout, g: ^Grid, box: u32, at: ^int) {
	if l.boxes[box].first != 0 {
		for child := l.boxes[box].first; child != 0; child = l.boxes[child].next {
			if l.boxes[child].kind == .Column {
				columns_take(l, g, child, at)
			}
		}
		return
	}
	s := style(l, box)
	v, least, most := s.length[.Width], s.length[.Min_Width], s.length[.Max_Width]
	for _ in 0 ..< int(l.boxes[box].columns) {
		if at^ == COLUMNS_MOST {
			return
		}
		if least.kind == .Length && least.part == 0 {
			col(g, .Least, at^)^ = max(least.px, 0)
		}
		if v.kind == .Length && v.part != 0 {
			col(g, .Percent, at^)^ = f32(v.part) / 10000
		} else if v.kind == .Length {
			col(g, .Fixed, at^)^ = min(v.px, most.px) if most.kind == .Length && most.part == 0 else v.px
		}
		at^ += 1
	}
}

@(private)
table_widths :: proc "contextless" (l: ^Layout, box: u32) -> (least, most: f32) {
	g, ok := grid_open(l, box)
	if !ok {
		return
	}
	defer grid_close(l)
	grid_measure(l, &g, box)
	wide := f32(0)
	percents := f32(0)
	for i in 0 ..< g.columns {
		least += col(&g, .Least, i)^
		most += col(&g, .Most, i)^
		if p := col(&g, .Percent, i)^; p > 0 && p < 1 {
			wide = max(wide, col(&g, .Most, i)^ / p)
			percents += p
		}
	}
	_ = percents
	most = max(most, min(wide, 4000))
	extra := g.space_x * f32(g.columns + 1) if g.columns > 0 else 0
	pad := across(l.boxes[box].pad)
	for child := l.boxes[box].first; child != 0; child = l.boxes[child].next {
		if l.boxes[child].kind == .Caption {
			edges_make(l, child, 0)
			widths_find(l, child)
			least = max(least, l.boxes[child].least - extra)
		}
	}
	return least + extra + pad, max(most, least) + extra + pad
}

// Shares a width out among the columns.
@(private)
columns_share :: proc "contextless" (g: ^Grid, room: f32) {
	if g.is_fixed {
		fixed_share(g, room)
		return
	}
	least, most, set_: f32
	free := 0
	for i in 0 ..< g.columns {
		w := col(g, .Least, i)^
		if p := col(g, .Percent, i)^; p > 0 {
			w = max(w, p * room)
		}
		least += w
		if col(g, .Percent, i)^ > 0 {
			most += w
			set_ += w
		} else {
			most += col(g, .Most, i)^
			if col(g, .Fixed, i)^ == 0 {
				free += 1
			}
		}
	}
	if least > room { // the percentages have to give in
		over := least - room
		loose := f32(0)
		for i in 0 ..< g.columns {
			if p := col(g, .Percent, i)^; p > 0 {
				loose += max(p * room - col(g, .Least, i)^, 0)
			}
		}
		for i in 0 ..< g.columns {
			w := col(g, .Least, i)^
			if p := col(g, .Percent, i)^; p > 0 && p * room > w && loose > 0 {
				w += (p * room - w) * max(1 - over / loose, 0)
			}
			col(g, .Width, i)^ = w
		}
		return
	}
	if most <= room { // more than all want: those that said nothing take it
		spare := room - most
		weight := f32(0)
		percent := f32(0)
		for i in 0 ..< g.columns {
			percent += col(g, .Percent, i)^
			if col(g, .Percent, i)^ == 0 && (free == 0 || col(g, .Fixed, i)^ == 0) {
				weight += max(col(g, .Most, i)^, 0.01)
			}
		}
		for i in 0 ..< g.columns {
			w := col(g, .Most, i)^
			if p := col(g, .Percent, i)^; p > 0 {
				w = max(p * room, col(g, .Least, i)^)
				if weight == 0 {
					w += spare * p / percent
				}
			} else if free == 0 || col(g, .Fixed, i)^ == 0 {
				w += spare * max(w, 0.01) / weight
			}
			col(g, .Width, i)^ = w
		}
		return
	}
	// Between: first the columns with a width get it, then the others by what they want more
	spare := room - least
	for fixed in ([2]bool{true, false}) {
		want := f32(0)
		for i in 0 ..< g.columns {
			if col(g, .Percent, i)^ == 0 && (col(g, .Fixed, i)^ > 0) == fixed {
				want += col(g, .Most, i)^ - col(g, .Least, i)^
			}
		}
		part := min(spare / want, 1) if want > 0 else 0
		for i in 0 ..< g.columns {
			if p := col(g, .Percent, i)^; p > 0 {
				col(g, .Width, i)^ = max(p * room, col(g, .Least, i)^)
			} else if (col(g, .Fixed, i)^ > 0) == fixed {
				w := col(g, .Least, i)^
				col(g, .Width, i)^ = w + (col(g, .Most, i)^ - w) * part
			}
		}
		spare -= want * part
	}
}

@(private)
table_lay :: proc "contextless" (l: ^Layout, box: u32, h: f32) {
	b := &l.boxes[box]
	g, ok := grid_open(l, box)
	if !ok {
		return
	}
	defer grid_close(l)
	b.baseline, b.last_line = -1, -1
	grid_measure(l, &g, box)
	between := g.space_x * f32(g.columns + 1) if g.columns > 0 else 0
	least := f32(0)
	for i in 0 ..< g.columns {
		least += col(&g, .Least, i)^
	}
	b.w = max(b.w, least + between + across(b.pad))
	columns_share(&g, b.w - between - across(b.pad))
	s := style(l, box)
	y := f32(0)
	for child := b.first; child != 0; child = l.boxes[child].next { // captions stand over the table, or under it
		k := &l.boxes[child]
		if k.kind == .Caption && l.c.styles[k.style].word[.Caption_Side] == .Top {
			lay_alone(l, child, b.w, b.w)
			k.x, k.y = 0, y + k.margin[.Top]
			y += k.h + upright(k.margin)
		}
	}
	above := y
	under := f32(0) // the captions there
	for child := b.first; child != 0 && h >= 0; child = l.boxes[child].next {
		if k := &l.boxes[child]; k.kind == .Caption && l.c.styles[k.style].word[.Caption_Side] == .Bottom {
			lay_alone(l, child, b.w, b.w)
			under += k.h + upright(k.margin)
		}
	}
	rows := Rows{table = box}
	row_count := 0
	for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) {
		row_count += 1
	}
	if row_count == 0 { // https://www.w3.org/TR/css-tables-3/#total-vertical-border-spacing
		g.space_y = 0
	}
	y += b.pad[.Top] + g.space_y
	for i in 0 ..< COLUMNS_MOST {
		col(&g, .Spanned, i)^ = 0
	}
	left := b.pad[.Left] + g.space_x
	first_row, group := true, u32(0)
	asked, _ := height_from(l, box, .Height, -1)
	known := height_limit(l, box, asked, -1)
	rows = {table = box}
	for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) {
		r := &l.boxes[row]
		if rows.group != group {
			if group != 0 {
				l.boxes[group].h = y - g.space_y - l.boxes[group].y
			}
			group = rows.group
			if group != 0 {
				l.boxes[group].x, l.boxes[group].y, l.boxes[group].w = left, y, b.w - b.pad[.Left] - b.pad[.Right] - 2 * g.space_x
			}
		}
		edges_make(l, row, b.w)
		height, _ := height_of(style(l, row).length[.Height], -1)
		baseline := f32(-1)
		x := f32(0)
		column := 0
		for cell := r.first; cell != 0; cell = l.boxes[cell].next {
			k := &l.boxes[cell]
			if k.kind != .Cell || int(k.column) >= g.columns {
				continue
			}
			span := min(int(k.columns), g.columns - int(k.column))
			for column < int(k.column) {
				x += col(&g, .Width, column)^ + g.space_x
				column += 1
			}
			w := g.space_x * f32(span - 1)
			for i in column ..< column + span {
				w += col(&g, .Width, i)^
			}
			ks := style(l, cell)
			vague := l.vague
			lay_alone(l, cell, w, w)
			// What is in it makes it higher than it asks to be, but not if that is a part of this height, or would stand in columns, which are not
			// made in cells. https://www.w3.org/TR/CSS22/tables.html#height-layout
			if l.vague == vague && !css.has_columns(l.c, ks) {
				k.h = max(k.h, l.content_h)
			}
			own, _ := height_from(l, cell, .Height, -1)
			k.h = max(k.h, own)
			k.x, k.y = x if !from_right(s) else b.w - across(b.pad) - 2 * g.space_x - x - w, 0 // or the first one is at the right
			if k.rows == 1 {
				height = max(height, k.h)
			}
			if ks.word[.Vertical_Align] == .Baseline && k.baseline >= 0 {
				baseline = max(baseline, k.baseline)
			}
			for i in column ..< column + span {
				col(&g, .Spanned, i)^ = f32(k.rows)
			}
			x += w + g.space_x
			column += span
		}
		if baseline >= 0 { // https://www.w3.org/TR/CSS22/tables.html#height-layout
			for cell := r.first; cell != 0; cell = l.boxes[cell].next {
				k := &l.boxes[cell]
				if k.kind == .Cell && k.baseline >= 0 && k.rows == 1 && style(l, cell).word[.Vertical_Align] == .Baseline {
					height = max(height, k.h + baseline - k.baseline)
				}
			}
		}
		is_gone := style(l, row).word[.Visibility] == .Collapse // https://www.w3.org/TR/CSS22/tables.html#dynamic-effects
		if is_gone {
			height, baseline = 0, -1
		}
		r.x, r.w, r.h = left, b.w - across(b.pad) - 2 * g.space_x, height
		r.y = y
		if group != 0 {
			r.x, r.y = 0, y - l.boxes[group].y
		}
		r.baseline = baseline
		if first_row && baseline >= 0 {
			b.baseline = y + baseline
			b.last_line = b.baseline
		}
		y += height + (g.space_y if !is_gone else 0)
		first_row &= is_gone
	}
	if group != 0 {
		l.boxes[group].h = y - g.space_y - l.boxes[group].y
	}
	if more := groups_raise(l, box, &g); more > 0 {
		y += more
		groups_fix(l, box, left, above + b.pad[.Top] + g.space_y, g.space_y)
	}
	bottom := y + b.pad[.Bottom]
	natural := bottom
	free := max(asked, bottom - above) + above
	if h >= 0 { // that of all, with the captions
		known = max(h - above - under, 0)
	}
	if spare := known - (bottom - above); spare > 0 && row_count == 0 {
		bottom += spare
	} else if spare > 0 { // the rows share the rest: those without a height, or else all. https://www.w3.org/TR/css-tables-3/#height-distribution-algorithm
		open := 0
		highs: [2]f32 // of those, and of all
		rows = {table = box}
		for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) {
			is_open := !is_row_sized(l, row)
			open += int(is_open)
			highs += {l.boxes[row].h if is_open else 0, l.boxes[row].h}
		}
		high, among := highs[0] if open > 0 else highs[1], open if open > 0 else row_count
		moved := f32(0)
		rows = {table = box}
		group = 0
		for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) {
			more := f32(0)
			if open == 0 || !is_row_sized(l, row) { // the higher ones get more
				more = spare * l.boxes[row].h / high if high > 0 else spare / f32(among)
			}
			if rows.group != group {
				group = rows.group
				if group != 0 {
					l.boxes[group].y += moved
				}
			}
			if group == 0 {
				l.boxes[row].y += moved
			} else {
				own := &l.boxes[row]
				own.y += moved
				l.boxes[group].h += more
				for other := l.boxes[row].next; other == 0; { // the next group begins its own count
					break
				}
			}
			l.boxes[row].h += more
			moved += more
		}
		groups_fix(l, box, left, above + b.pad[.Top] + g.space_y, g.space_y)
		bottom += spare
	}
	cells_place(l, box, &g)
	if b.has_columns {
		columns_place(l, box, &g, above + b.pad[.Top] + g.space_y, bottom - above - upright(b.pad) - 2 * g.space_y)
	}
	b.h = bottom
	for child := b.first; child != 0; child = l.boxes[child].next {
		k := &l.boxes[child]
		if k.kind == .Caption && l.c.styles[k.style].word[.Caption_Side] == .Bottom {
			lay_alone(l, child, b.w, b.w)
			k.x, k.y = 0, bottom + k.margin[.Top]
			bottom += k.h + upright(k.margin)
		}
	}
	b.outside[.Top], b.outside[.Bottom] = above, bottom - b.h
	l.content_h, l.free_h = natural + b.outside[.Bottom], free + b.outside[.Bottom]
	b.h = bottom
}

// Whether a row, or a cell that is only in it, says how high it is
@(private)
is_row_sized :: proc "contextless" (l: ^Layout, row: u32) -> bool {
	is_sized :: proc "contextless" (s: ^css.Style) -> bool {
		h := s.length[.Height]
		return h.kind == .Length && h.part == 0 && h.px > 0 || s.word[.Visibility] == .Collapse
	}
	if is_sized(style(l, row)) {
		return true
	}
	for cell := l.boxes[row].first; cell != 0; cell = l.boxes[cell].next {
		if k := &l.boxes[cell]; k.kind == .Cell && k.rows == 1 && is_sized(style(l, cell)) {
			return true
		}
	}
	return false
}

// Makes the rows of groups higher that have a height of their own, and says how much higher the table is then.
// https://www.w3.org/TR/css-tables-3/#row-layout
@(private)
groups_raise :: proc "contextless" (l: ^Layout, table: u32, g: ^Grid) -> (all: f32) {
	for group := l.boxes[table].first; group != 0; group = l.boxes[group].next {
		if l.boxes[group].kind != .Group {
			continue
		}
		asked, ok := height_of(style(l, group).length[.Height], -1)
		if !ok || asked <= 0 {
			continue
		}
		count, high := 0, f32(0)
		for row := l.boxes[group].first; row != 0; row = l.boxes[row].next {
			if l.boxes[row].kind == .Row {
				count += 1
				high += l.boxes[row].h
			}
		}
		spare := asked - high - g.space_y * f32(max(count - 1, 0))
		if count == 0 || spare <= 0 {
			continue
		}
		for row := l.boxes[group].first; row != 0; row = l.boxes[row].next {
			if r := &l.boxes[row]; r.kind == .Row {
				r.h += spare * r.h / high if high > 0 else spare / f32(count)
			}
		}
		all += spare
	}
	return
}

// Puts rows and groups one under the other again.
@(private)
groups_fix :: proc "contextless" (l: ^Layout, table: u32, left, top, space: f32) {
	y := top
	rows := Rows{table = table}
	group := u32(0)
	for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) {
		r := &l.boxes[row]
		if rows.group != group {
			group = rows.group
			if group != 0 {
				l.boxes[group].y = y
			}
		}
		if group == 0 {
			r.y = y
		} else {
			r.y = y - l.boxes[group].y
			l.boxes[group].h = r.y + r.h
		}
		y += r.h + space
	}
	_ = left
}

// Gives the cells the heights of their rows, and moves what is in them.
// https://www.w3.org/TR/CSS22/tables.html#height-layout
@(private)
cells_place :: proc "contextless" (l: ^Layout, table: u32, g: ^Grid) {
	rows := Rows{table = table}
	for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) {
		r := &l.boxes[row]
		for cell := r.first; cell != 0; cell = l.boxes[cell].next {
			k := &l.boxes[cell]
			if k.kind != .Cell {
				continue
			}
			height := r.h
			below := r.next
			for _ in 1 ..< int(k.rows) {
				if below == 0 {
					break
				}
				height += l.boxes[below].h + g.space_y
				below = l.boxes[below].next
			}
			if is_crossing(k) {
				crossing_place(l, cell, height)
				continue
			}
			spare := height - k.h
			moved := f32(0)
			#partial switch l.c.styles[k.style].word[.Vertical_Align] {
			case .Middle: moved = spare / 2
			case .Bottom: moved = spare
			case .Baseline:
				if r.baseline >= 0 && k.baseline >= 0 {
					moved = max(r.baseline - k.baseline, 0)
				}
			}
			k.h = max(height, k.h)
			if moved > 0 {
				for child := k.first; child != 0; child = l.boxes[child].next {
					l.boxes[child].y += moved
				}
			}
		}
	}
}

// Lays out a cell whose lines cross those of the table once more, as these are as long as its rows are high, and moves what is in it in its own
// flow. https://www.w3.org/TR/css-writing-modes-4/#orthogonal-flows
@(private = "file")
crossing_place :: proc "contextless" (l: ^Layout, cell: u32, height: f32) {
	k := &l.boxes[cell]
	if !may_repeat(l) {
		k.h = max(height, k.h)
		return
	}
	w := k.w
	spare := w - crossing_lay(l, cell, w, w, max(height, k.h), -1)
	by := f32(0)
	#partial switch style(l, cell).word[.Vertical_Align] {
	case .Middle: by = max(spare, 0) / 2
	case .Bottom: by = max(spare, 0)
	}
	// All that is in it is on the axes of the page now
	by_x := k.axes.down
	if k.axes.back.x && by_x {
		by = -by
	}
	for child := k.first; child != 0 && by != 0; child = l.boxes[child].next {
		if by_x {
			l.boxes[child].x += by
		} else {
			l.boxes[child].y += by
		}
	}
}
