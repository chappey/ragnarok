package layout

// Tables. https://www.w3.org/TR/CSS22/tables.html
// Borders that collapse are drawn by one of the two cells that share them: the upper or the left one.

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
	Under, // the width of the border of the cell above
}

@(private)
Grid :: struct {
	all:     []f32,
	columns: int,
	space_x, space_y: f32,
	collapses: bool,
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
	g.collapses = s.word[.Border_Collapse] == .Collapse
	if !g.collapses {
		g.space_x, g.space_y = s.length[.Spacing_X].px, s.length[.Spacing_Y].px
	}
	return g, true
}

@(private)
grid_close :: proc "contextless" (l: ^Layout) {
	l.column_count -= COLUMNS_MOST * len(Column)
}

// The rows of a table: heads first, feet last, and all others between
@(private)
Rows :: struct {
	table: u32,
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
	for {
		at := r.group if r.group != 0 else r.row
		at = l.boxes[at].next if at != 0 else l.boxes[r.table].first
		r.group, r.row = 0, 0
		for ; at != 0; at = l.boxes[at].next {
			b := &l.boxes[at]
			pass := 1
			#partial switch l.c.styles[b.style].word[.Display] {
			case .Table_Header_Group: pass = 0
			case .Table_Footer_Group: pass = 2
			}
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
	v := style(l, box).length[.Width]
	for _ in 0 ..< int(l.boxes[box].columns) {
		if at^ == COLUMNS_MOST {
			return
		}
		if v.kind == .Length && v.part != 0 {
			col(g, .Percent, at^)^ = f32(v.part) / 10000
		} else if v.kind == .Length {
			col(g, .Fixed, at^)^ = v.px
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
			widths_find(l, child)
			least = max(least, l.boxes[child].least - extra)
		}
	}
	return least + extra + pad, max(most, least) + extra + pad
}

// Shares a width out among the columns.
@(private)
columns_share :: proc "contextless" (g: ^Grid, room: f32) {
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
	b.above = y
	y += b.pad[.Top] + g.space_y
	for i in 0 ..< COLUMNS_MOST {
		col(&g, .Spanned, i)^, col(&g, .Under, i)^ = 0, 0
	}
	left := b.pad[.Left] + g.space_x
	rows := Rows{table = box}
	first_row, group := true, u32(0)
	known, _ := height_from(l, box, .Height, -1)
	row_count := 0
	for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) {
		row_count += 1
	}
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
		before := f32(0) // the border of the cell to the left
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
				before = 0
			}
			w := g.space_x * f32(span - 1)
			for i in column ..< column + span {
				w += col(&g, .Width, i)^
			}
			ks := style(l, cell)
			if g.collapses {
				left_side, top_side := b.pad[.Left] if column == 0 else before, b.pad[.Top] if first_row else col(&g, .Under, column)^
				if left_side > 0 {
					ks.length[.Border_Left_Width] = {}
				}
				if top_side > 0 {
					ks.length[.Border_Top_Width] = {}
				}
				before = ks.length[.Border_Right_Width].px
				if column + span == g.columns && b.pad[.Right] > 0 {
					ks.length[.Border_Right_Width] = {}
				}
			}
			lay_alone(l, cell, w, w)
			own, _ := height_from(l, cell, .Height, -1)
			k.h = max(k.h, own)
			k.x, k.y = x, 0
			if k.rows == 1 {
				height = max(height, k.h)
			}
			if ks.word[.Vertical_Align] == .Baseline && k.baseline >= 0 {
				baseline = max(baseline, k.baseline)
			}
			for i in column ..< column + span {
				col(&g, .Under, i)^ = ks.length[.Border_Bottom_Width].px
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
		y += height + g.space_y
		first_row = false
	}
	if group != 0 {
		l.boxes[group].h = y - g.space_y - l.boxes[group].y
	}
	bottom := y + b.pad[.Bottom]
	known = max(known, h)
	if spare := known - (bottom - b.above); spare > 0 && row_count > 0 { // the rows share the rest
		more := spare / f32(row_count)
		moved := f32(0)
		rows = {table = box}
		group = 0
		for row := row_next(l, &rows); row != 0; row = row_next(l, &rows) {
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
		groups_fix(l, box, left, b.above + b.pad[.Top] + g.space_y, g.space_y)
		bottom += spare
	}
	cells_place(l, box, &g)
	b.h = bottom
	for child := b.first; child != 0; child = l.boxes[child].next {
		k := &l.boxes[child]
		if k.kind == .Caption && l.c.styles[k.style].word[.Caption_Side] == .Bottom {
			lay_alone(l, child, b.w, b.w)
			k.x, k.y = 0, bottom + k.margin[.Top]
			bottom += k.h + upright(k.margin)
		}
	}
	_ = s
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
