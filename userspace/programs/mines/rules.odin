package mines

import "lib:math"

// The rules of Minesweeper, without a window. Cells are counted row after row. The zero value has no cells.

COLUMNS_MOST :: 60 // our choice, of a board of one's own
ROWS_MOST    :: 40
CELLS_MOST   :: COLUMNS_MOST * ROWS_MOST

Mark :: enum u8 {
	Closed,
	Flag,
	Open,
}

Cell :: struct {
	mark:   Mark,
	mine:   bool,
	around: u8, // mines in the cells that touch it
}

State :: enum u8 {
	Ready, // no mines yet: they are laid with the first cell that is opened
	Playing,
	Won,
	Lost,
}

Level :: struct {
	name:                 string,
	columns, rows, mines: int,
}

@(rodata)
LEVELS := [3]Level{{"Beginner", 9, 9, 10}, {"Intermediate", 16, 16, 40}, {"Expert", 30, 16, 99}}

CUSTOM :: len(LEVELS) // the number of a level whose size the player has chosen

Game :: struct {
	using level: Level,
	state:       State,
	flags:       int,
	opened:      int, // cells without a mine
	cells:       [CELLS_MOST]Cell,
}

is_over :: proc "contextless" (g: ^Game) -> bool {
	return g.state == .Won || g.state == .Lost
}

// The cells that touch this one: 3 in a corner, 8 in the middle
neighbors :: proc "contextless" (g: ^Game, at: int) -> (cells: [8]int, count: int) {
	column, row := at % g.columns, at / g.columns
	for y in max(row - 1, 0) ..= min(row + 1, g.rows - 1) {
		for x in max(column - 1, 0) ..= min(column + 1, g.columns - 1) {
			if x != column || y != row {
				cells[count] = y * g.columns + x
				count += 1
			}
		}
	}
	return
}

// Opens a cell without a flag. The first one of a game never touches a mine, so that it opens an area.
cell_open :: proc "contextless" (g: ^Game, at: int, random: ^math.Random) {
	if is_over(g) || g.cells[at].mark != .Closed {
		return
	}
	if g.state == .Ready {
		mines_lay(g, at, random)
		g.state = .Playing
	}
	area_open(g, at)
	end_check(g)
}

flag_toggle :: proc "contextless" (g: ^Game, at: int) {
	if is_over(g) {
		return
	}
	#partial switch g.cells[at].mark {
	case .Closed: g.cells[at].mark, g.flags = .Flag, g.flags + 1
	case .Flag:   g.cells[at].mark, g.flags = .Closed, g.flags - 1
	}
}

// With as many flags around an open cell as it has mines, opens all others around it. A wrong flag loses.
chord :: proc "contextless" (g: ^Game, at: int) {
	if g.state != .Playing || g.cells[at].mark != .Open {
		return
	}
	near, count := neighbors(g, at)
	flags := 0
	for other in near[:count] {
		flags += 1 if g.cells[other].mark == .Flag else 0
	}
	if flags != int(g.cells[at].around) {
		return
	}
	for other in near[:count] {
		if g.cells[other].mark == .Closed {
			area_open(g, other)
		}
	}
	end_check(g)
}

// Each choice of cells is as likely. Selection sampling, Knuth's Algorithm S: a cell gets a mine with the
// chance of the mines that are left among the cells that are left.
@(private)
mines_lay :: proc "contextless" (g: ^Game, first: int, random: ^math.Random) {
	near, count := neighbors(g, first)
	mines, cells := g.mines, g.columns * g.rows - count - 1
	laying: for at in 0 ..< g.columns * g.rows {
		if at == first {
			continue
		}
		for other in near[:count] {
			if other == at {
				continue laying
			}
		}
		if math.random_int(random, 0, cells) < mines {
			g.cells[at].mine = true
			mines -= 1
			around, around_count := neighbors(g, at)
			for other in around[:around_count] {
				g.cells[other].around += 1
			}
		}
		cells -= 1
	}
}

// Opens a closed cell, and from each one that touches no mine all those around it, but not flags.
@(private)
area_open :: proc "contextless" (g: ^Game, at: int) {
	if g.cells[at].mine {
		g.cells[at].mark, g.state = .Open, .Lost
		return
	}
	waiting: [CELLS_MOST]u16 // a cell is open once it is in here, so it comes only once
	waiting[0], g.cells[at].mark = u16(at), .Open
	for count := 1; count > 0; {
		count -= 1
		from := int(waiting[count])
		g.opened += 1
		if g.cells[from].around != 0 {
			continue
		}
		near, near_count := neighbors(g, from)
		for other in near[:near_count] {
			if g.cells[other].mark == .Closed {
				g.cells[other].mark = .Open
				waiting[count] = u16(other)
				count += 1
			}
		}
	}
}

// Won once only mines are closed. They all get their flag then.
@(private)
end_check :: proc "contextless" (g: ^Game) {
	if g.state != .Playing || g.opened < g.columns * g.rows - g.mines {
		return
	}
	g.state, g.flags = .Won, g.mines
	for &cell in g.cells[:g.columns * g.rows] {
		if cell.mine {
			cell.mark = .Flag
		}
	}
}
