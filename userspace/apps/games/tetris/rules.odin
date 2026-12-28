package tetris

import "lib:math"

/*
The rules, without a window, keys or sound. Pieces turn by the Super Rotation System, and nearly all numbers are
those of the Guideline: https://tetris.wiki/Super_Rotation_System, https://tetris.wiki/Tetris_Guideline
*/

RATE            :: 60 // ticks in a second
COLUMNS         :: 10
ROWS            :: 24
ROWS_HIDDEN     :: 4 // of these, above what is shown. Our choice: nothing gets higher than a kick from the top
NEXT_SHOWN      :: 5 // our choice, of up to BAG
SOFT_DROP       :: 20 // times as fast
LOCK_TICKS      :: RATE / 2 // on the ground, until a piece stays there
LOCK_RESETS     :: 15 // so many moves begin that time anew
CLEAR_TICKS     :: 18 // our choice: full rows are shown for as long before they go
LINES_PER_LEVEL :: 10
LEVEL_FASTEST   :: 20 // from there on a piece is on the ground at once

Cell :: [2]int // column and row, down is positive
Kind :: enum u8 {None, I, J, L, O, S, T, Z}

Piece :: struct {
	kind: Kind,
	turn: int, // quarters clockwise, 0 to 3
	at:   Cell, // the top left of its box
}

Game :: struct {
	board:                     [ROWS][COLUMNS]Kind,
	piece:                     Piece, // of no kind while rows are cleared, and in the end
	hold:                      Kind,
	has_held:                  bool, // this piece came by a swap
	queue:                     [2 * BAG]Kind, // the next one first
	queued:                    int,
	random:                    math.Random,
	fall:                      f32, // of a row, since the last one
	lowest:                    int, // row that the piece was in
	lock_ticks, lock_resets:   int,
	has_turned:                bool, // that was the last thing it did, which makes a T-spin
	kick:                      int, // the number of the offset that it took
	clear_ticks:               int, // still to wait until the full rows go
	score, lines, level:       int,
	combo:                     int, // pieces in a row that have cleared something
	back_to_back:              bool, // the last rows were cleared by a tetris or a T-spin, so another one earns more
	feat:                      Feat, // of the last piece
	over:                      bool,
}

// A T that was turned into its place: https://tetris.wiki/T-Spin
Spin :: enum u8 {None, Mini, Full}

// What a piece has done that is worth telling
Feat :: struct {
	rows, points, combo:   int,
	spin:                  Spin,
	back_to_back, perfect: bool,
}

// What the player wants in one tick
Input :: struct {
	shift:            int, // columns, -1 to 1
	turn:             int, // 1 clockwise, -1 the other way
	soft, hard, hold: bool,
}

// What a tick did. In a tick without any, the picture stays the same.
Effect  :: enum u8 {Fell, Shifted, Turned, Held, Locked, Cleared, Cleared_Four, Spun, Perfect, Level_Up, Ended}
Effects :: bit_set[Effect]

game_begin :: proc "contextless" (g: ^Game, seed: u64) {
	g^ = {random = {seed}, level = 1}
	piece_spawn(g, queue_take(g))
}

game_step :: proc "contextless" (g: ^Game, input: Input) -> (effects: Effects) {
	if g.over {
		return
	}
	effects = piece_step(g, input) if g.clear_ticks == 0 else clear_step(g)
	if g.over {
		g.piece.kind = .None
		effects += {.Ended}
	}
	return
}

// The full rows are still there, and nothing falls.
clear_step :: proc "contextless" (g: ^Game) -> Effects {
	g.clear_ticks -= 1
	if g.clear_ticks == 0 {
		rows_clear(&g.board)
		piece_spawn(g, queue_take(g))
	}
	return {.Fell}
}

piece_step :: proc "contextless" (g: ^Game, input: Input) -> (effects: Effects) {
	if input.hold && !g.has_held {
		kind := g.piece.kind
		piece_spawn(g, g.hold if g.hold != .None else queue_take(g))
		g.hold, g.has_held = kind, true
		return {.Held}
	}
	if input.turn != 0 && piece_turn(g, input.turn) {
		effects += {.Turned}
	}
	if input.shift != 0 && piece_move(g, {input.shift, 0}) {
		effects += {.Shifted}
	}
	if effects != {} && g.lock_ticks > 0 && g.lock_resets < LOCK_RESETS {
		g.lock_ticks = 0
		g.lock_resets += 1
	}
	if input.hard {
		for piece_move(g, {0, 1}) {
			g.score += 2
		}
		return effects + piece_lock(g)
	}
	g.fall += fall_speed(g.level) * (SOFT_DROP if input.soft else 1)
	for ; g.fall >= 1; g.fall -= 1 {
		if !piece_move(g, {0, 1}) {
			g.fall = 0
			break
		}
		g.score += 1 if input.soft else 0
		effects += {.Fell}
	}
	if g.piece.at.y > g.lowest {
		g.lowest, g.lock_ticks, g.lock_resets = g.piece.at.y, 0, 0
	}
	if piece_drop(g).at.y == g.piece.at.y {
		g.lock_ticks += 1
		if g.lock_ticks >= LOCK_TICKS {
			effects += piece_lock(g)
		}
	}
	return
}

// Rows in a tick. https://tetris.wiki/Marathon has the formula, for the seconds that one row takes.
fall_speed :: proc "contextless" (level: int) -> f32 {
	above := f32(min(level, LEVEL_FASTEST) - 1)
	return 1 / (RATE * math.pow(0.8 - above * 0.007, above))
}

// -- Pieces --

@(private="file", rodata)
g_box := [Kind]int{.None = 1, .I = 4, .J = 3, .L = 3, .O = 2, .S = 3, .T = 3, .Z = 3} // cells each way

@(private="file", rodata)
g_shapes := [Kind][4]Cell { // in that box, as they come
	.None = {},
	.I    = {{0, 1}, {1, 1}, {2, 1}, {3, 1}},
	.J    = {{0, 0}, {0, 1}, {1, 1}, {2, 1}},
	.L    = {{2, 0}, {0, 1}, {1, 1}, {2, 1}},
	.O    = {{0, 0}, {1, 0}, {0, 1}, {1, 1}},
	.S    = {{1, 0}, {2, 0}, {0, 1}, {1, 1}},
	.T    = {{1, 0}, {0, 1}, {1, 1}, {2, 1}},
	.Z    = {{0, 0}, {1, 0}, {1, 1}, {2, 1}},
}

/*
Where a piece may go when it has no room to turn: the offset of the old turn less that of the new one, the first of
five that fits. As published, so up is positive. Those of I are for a box of 5 there: in its box of 4 the first one
is always 0, so it is taken off the other four.
*/
@(private="file", rodata)
g_offsets := [4][5]Cell {
	{},
	{{0, 0}, {1, 0}, {1, -1}, {0, 2}, {1, 2}},
	{},
	{{0, 0}, {-1, 0}, {-1, -1}, {0, 2}, {-1, 2}},
}
@(private="file", rodata)
g_offsets_i := [4][5]Cell {
	{{0, 0}, {-1, 0}, {2, 0}, {-1, 0}, {2, 0}},
	{{0, 0}, {1, 0}, {1, 0}, {1, 1}, {1, -2}},
	{{0, 0}, {2, 0}, {-1, 0}, {2, -1}, {-1, -1}},
	{{0, 0}, {0, 0}, {0, 0}, {0, -2}, {0, 1}},
}

piece_cells :: proc "contextless" (piece: Piece) -> (cells: [4]Cell) {
	cells = g_shapes[piece.kind]
	for &cell in cells {
		for _ in 0 ..< piece.turn {
			cell = {g_box[piece.kind] - 1 - cell.y, cell.x}
		}
		cell += piece.at
	}
	return
}

piece_fits :: proc "contextless" (board: ^[ROWS][COLUMNS]Kind, piece: Piece) -> bool {
	for cell in piece_cells(piece) {
		if cell.x < 0 || cell.x >= COLUMNS || cell.y < 0 || cell.y >= ROWS || board[cell.y][cell.x] != .None {
			return false
		}
	}
	return true
}

piece_move :: proc "contextless" (g: ^Game, by: Cell) -> bool {
	moved := g.piece
	moved.at += by
	if !piece_fits(&g.board, moved) {
		return false
	}
	g.piece, g.has_turned = moved, false
	return true
}

piece_turn :: proc "contextless" (g: ^Game, way: int) -> bool {
	if g.piece.kind == .O {
		return false // it looks the same
	}
	offsets := &g_offsets_i if g.piece.kind == .I else &g_offsets
	turned := g.piece
	turned.turn = (turned.turn + way) & 3
	for from, i in offsets[g.piece.turn] {
		kick := from - offsets[turned.turn][i]
		turned.at = g.piece.at + {kick.x, -kick.y}
		if piece_fits(&g.board, turned) {
			g.piece, g.has_turned, g.kick = turned, true, i
			return true
		}
	}
	return false
}

// The piece where it would land
piece_drop :: proc "contextless" (g: ^Game) -> Piece {
	piece := g.piece
	for piece_fits(&g.board, piece) {
		piece.at.y += 1
	}
	piece.at.y -= 1
	return piece
}

/*
Three of the four corners around the middle of a T are taken, by blocks, a wall or the floor, and it was turned last.
It is a full one with both corners beside its nose, or if only the last of the offsets had room, which takes it one
column and two rows away.
*/
piece_spin :: proc "contextless" (g: ^Game) -> Spin {
	CORNERS :: [4]Cell{{0, 0}, {2, 0}, {2, 2}, {0, 2}} // clockwise. The first two are beside the nose as it comes
	if g.piece.kind != .T || !g.has_turned {
		return .None
	}
	taken: [4]int
	for corner, i in CORNERS {
		at := g.piece.at + corner
		is_taken := at.x < 0 || at.x >= COLUMNS || at.y >= ROWS || at.y >= 0 && g.board[at.y][at.x] != .None
		taken[(i - g.piece.turn) & 3] = int(is_taken)
	}
	if taken[0] + taken[1] + taken[2] + taken[3] < 3 {
		return .None
	}
	return .Full if taken[0] + taken[1] == 2 || g.kick == 4 else .Mini
}

// In the middle, just above what is shown, and down by one if it can. Without room the game is over.
piece_spawn :: proc "contextless" (g: ^Game, kind: Kind) {
	g.piece = {kind = kind, at = {(COLUMNS - g_box[kind]) / 2, ROWS_HIDDEN - 2}}
	g.over = !piece_fits(&g.board, g.piece)
	if !g.over {
		piece_move(g, {0, 1})
	}
	g.lowest, g.fall, g.lock_ticks, g.lock_resets = g.piece.at.y, 0, 0, 0
}

// Makes the piece a part of the board, and brings the next one unless there are rows to clear first.
piece_lock :: proc "contextless" (g: ^Game) -> (effects: Effects) {
	spin := piece_spin(g)
	is_seen := false
	for cell in piece_cells(g.piece) {
		g.board[cell.y][cell.x] = g.piece.kind
		is_seen |= cell.y >= ROWS_HIDDEN
	}
	g.piece.kind, g.has_held = .None, false
	if !is_seen {
		g.over = true
		return {.Locked}
	}
	count, is_perfect := 0, true
	for &row in g.board {
		if row_is_full(&row) {
			count += 1
		} else {
			is_perfect &&= row == {}
		}
	}
	feat_score(g, count, spin, is_perfect && count > 0)
	if count == 0 {
		piece_spawn(g, queue_take(g))
		return {.Locked} if spin == .None else {.Locked, .Spun}
	}
	g.lines += count
	g.clear_ticks = CLEAR_TICKS
	effects = {.Perfect if is_perfect else .Cleared_Four if count == 4 else .Spun if spin != .None else .Cleared}
	if level := g.lines / LINES_PER_LEVEL + 1; level > g.level {
		g.level = level
		effects += {.Level_Up}
	}
	return
}

// https://tetris.wiki/Scoring, the table of the later games. The level is the one before these rows.
feat_score :: proc "contextless" (g: ^Game, count: int, spin: Spin, is_perfect: bool) {
	@(static, rodata) SCORES := [Spin][5]int {
		.None = {0, 100, 300, 500, 800},
		.Mini = {100, 200, 400, 0, 0}, // of three rows all four corners are taken
		.Full = {400, 800, 1200, 1600, 0},
	}
	@(static, rodata) PERFECT := [5]int{0, 800, 1200, 1800, 2000}
	PERFECT_AGAIN :: 3200 // for a tetris after another
	points := SCORES[spin][count]
	is_hard := count > 0 && (count == 4 || spin != .None)
	is_again := is_hard && g.back_to_back
	if is_again {
		points = points * 3 / 2
	}
	if count == 0 {
		g.combo = 0
	} else {
		g.back_to_back = is_hard
		points += 50 * g.combo // nothing for the first one
		g.combo += 1
	}
	if is_perfect {
		points += PERFECT_AGAIN if is_again && count == 4 else PERFECT[count]
	}
	points *= g.level
	g.score += points
	g.feat = {count, points, max(g.combo - 1, 0), spin, is_again, is_perfect}
}
// -- The board and the queue --

row_is_full :: proc "contextless" (row: ^[COLUMNS]Kind) -> bool {
	for kind in row {
		if kind == .None {
			return false
		}
	}
	return true
}

// Takes the full rows out, and what is above comes down.
rows_clear :: proc "contextless" (board: ^[ROWS][COLUMNS]Kind) {
	to := ROWS - 1
	for from := ROWS - 1; from >= 0; from -= 1 {
		if !row_is_full(&board[from]) {
			board[to] = board[from]
			to -= 1
		}
	}
	for &row in board[:to + 1] {
		row = {}
	}
}

BAG :: len(Kind) - 1 // one of each, in any order, and then the next bag

queue_take :: proc "contextless" (g: ^Game) -> Kind {
	if g.queued <= BAG { // so that as many are known behind the one that is taken
		bag := g.queue[g.queued:][:BAG]
		for &kind, i in bag {
			kind = Kind(i + 1)
		}
		math.random_shuffle(&g.random, bag)
		g.queued += BAG
	}
	kind := g.queue[0]
	copy(g.queue[:], g.queue[1:])
	g.queued -= 1
	return kind
}
