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
	for y in 0 ..< to.height {
		for &pixel in to.pixels[y * to.pitch:][:to.width] {
			pixel = ground
		}
	}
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
	for cell, i in g.wanted[:g.columns * g.rows] {
		if cell == g.shown[i] {
			continue
		}
		g.shown[i] = cell
		row := i / g.columns
		x, y := g.padding + i % g.columns * g.width, g.padding + row * g.height
		color, ground := cell.color, cell.ground
		if cell.cursor == .Block {
			color, ground = ground, color
		}
		text_put(&g.renderer, to, x, y, cell.character, color, ground)
		thick := max(int(g.size) / 10, 2)
		#partial switch cell.cursor {
		case .Bar:       fill(to, x, y, thick, g.height, color)
		case .Underline: fill(to, x, y + g.height - thick, g.width, thick, color)
		}
		first, last = min(first, row), row
	}
	if last < 0 {
		return 0, 0
	}
	return g.padding + first * g.height, g.padding + (last + 1) * g.height
}

fill :: proc "contextless" (to: Target, x, y, width, height: int, color: u32) {
	for row in max(y, 0) ..< min(y + height, to.height) {
		for column in max(x, 0) ..< min(x + width, to.width) {
			to.pixels[row * to.pitch + column] = color
		}
	}
}
