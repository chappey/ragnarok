#+vet !unused-procedures
package font

// A grid of characters, of which only those that changed are drawn. Fill `wanted`, then show it.

CELLS_MOST :: 48 * 1024 // our choice: more than a screen has

Cursor :: enum u8 {
	None,
	Block,
	Bar,
	Underline,
}

Cell :: struct {
	character:     rune,
	color, ground: u32,
	cursor:        Cursor,
}

Grid :: struct {
	using renderer: Renderer,
	columns, rows:  int,
	padding:        int, // pixels around it
	wanted, shown:  [CELLS_MOST]Cell,
}

// For a new picture, which is cleared.
grid_resize :: proc "contextless" (g: ^Grid, to: Target, ground: u32) {
	g.columns = max((to.width - 2 * g.padding) / g.width, 1)
	g.rows = clamp((to.height - 2 * g.padding) / g.height, 1, CELLS_MOST / g.columns)
	fill(to, 0, 0, to.width, to.height, ground)
	for &cell in g.shown {
		cell = {}
	}
}

grid_clear :: proc "contextless" (g: ^Grid, color, ground: u32) {
	for &cell in g.wanted[:g.columns * g.rows] {
		cell = {' ', color, ground, .None}
	}
}

grid_row :: proc "contextless" (g: ^Grid, row: int) -> []Cell {
	return g.wanted[row * g.columns:][:g.columns] if row >= 0 && row < g.rows else nil
}

// Puts text into a row, over the ground that is there, and returns the column after it.
grid_put :: proc "contextless" (row: []Cell, column: int, text: string, color: u32) -> int {
	column := column
	for c in text {
		if column >= 0 && column < len(row) {
			row[column].character, row[column].color = c, color
		}
		column += 1
	}
	return column
}

// Draws what is new, and returns the rows of pixels it is in; none if `end` is 0.
grid_show :: proc "contextless" (g: ^Grid, to: Target) -> (top, end: int) {
	first, last := g.rows, -1
	for row in 0 ..< g.rows {
		wanted := g.wanted[row * g.columns:][:g.columns]
		shown := g.shown[row * g.columns:][:g.columns]
		// Runs of cells that have changed, and one more on each side, as characters reach into those
		from, until := 0, 0
		for column in 0 ..< g.columns {
			if wanted[column] == shown[column] {
				continue
			}
			if column > until + 1 || until == 0 {
				run_draw(g, to, row, from, until)
				from = max(column - 1, 0)
			}
			until = min(column + 2, g.columns)
			first, last = min(first, row), row
		}
		run_draw(g, to, row, from, until)
		copy(shown, wanted)
	}
	if last < 0 {
		return 0, 0
	}
	return g.padding + first * g.height, g.padding + (last + 1) * g.height
}

// Draws the cells of a row from `from` to before `until`, with what the ones beside them reach in.
@(private)
run_draw :: proc "contextless" (g: ^Grid, to: Target, row, from, until: int) {
	if from == until {
		return
	}
	// All is cut to the run, whose first pixel is at 0.
	left := g.padding + from * g.width
	run := Target{to.pixels[left:], to.pitch, min((until - from) * g.width, to.width - left), to.height}
	cells := g.wanted[row * g.columns:][:g.columns]
	y := g.padding + row * g.height
	for cell, i in cells[from:until] {
		ground := cell.color if cell.cursor == .Block else cell.ground
		fill(run, i * g.width, y, g.width, g.height, ground)
	}
	for column in max(from - 1, 0) ..< min(until + 1, g.columns) {
		cell := cells[column]
		x := (column - from) * g.width
		color, ground := cell.color, cell.ground
		if cell.cursor == .Block {
			color, ground = ground, color
		}
		ink_put(&g.renderer, run, x, y, cell.character, color, ground)
		thick := max(int(g.size) / 10, 2)
		#partial switch cell.cursor {
		case .Bar:       fill(run, x, y, thick, g.height, color)
		case .Underline: fill(run, x, y + g.height - thick, g.width, thick, color)
		}
	}
}

fill :: proc "contextless" (to: Target, x, y, width, height: int, color: u32) {
	for row in max(y, 0) ..< min(y + height, to.height) {
		for column in max(x, 0) ..< min(x + width, to.width) {
			to.pixels[row * to.pitch + column] = color
		}
	}
}
