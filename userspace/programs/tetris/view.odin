package tetris

import "lib:draw"
import "lib:fmt"
import "lib:game"
import "lib:theme"

// All is measured in cells of the board, so it is the same picture in a window of any size.

SIDE :: 6 // cells that the panels are wide

kind_color :: proc "contextless" (kind: Kind) -> u32 {
	switch kind {
	case .None:
	case .I: return theme.CODE_NUMBER
	case .J: return theme.ACCENT
	case .L: return theme.CODE_KEYWORD
	case .O: return theme.CODE_DIRECTIVE
	case .S: return theme.CODE_STRING
	case .T: return theme.CODE_CONSTANT
	case .Z: return theme.ERR
	}
	return theme.BG
}

g_drawn: struct { // what the last picture was drawn for
	width, height: int,
	paused:        bool,
	theme:         theme.Name,
}

view_draw :: proc "contextless" (canvas: draw.Surface) {
	paused := (g_paused || game.is_paused()) && !g_game.over
	if !g_stale && g_drawn == {canvas.width, canvas.height, paused, theme.g_name} {
		return // the canvas still has it
	}
	g_stale, g_drawn = false, {canvas.width, canvas.height, paused, theme.g_name}

	draw.fill(canvas, canvas.clip, theme.BG)
	room := draw.inset(canvas.clip, theme.PADDING)
	gap := theme.PADDING
	cell := max(min((room.w - gap) / (COLUMNS + SIDE), room.h / (ROWS - ROWS_HIDDEN)), 1)
	board := draw.Rect{0, 0, COLUMNS * cell, (ROWS - ROWS_HIDDEN) * cell}
	board.x = (canvas.width - board.w - gap - SIDE * cell) / 2
	board.y = (canvas.height - board.h) / 2
	board_draw(canvas, board, cell)
	side_draw(canvas, {board.x + board.w + gap, board.y, SIDE * cell, board.h}, cell)
	if g_game.over {
		message_draw(canvas, board, cell, "Game over", {{"r", "new game"}, {"q", "quit"}})
	} else if paused {
		message_draw(canvas, board, cell, "Paused", {
			{"Left Right", "move"},
			{"Up x", "turn right"},
			{"z", "turn left"},
			{"Down", "go down"},
			{"Space", "drop"},
			{"c", "hold"},
			{"p", "pause"},
			{"r", "new game"},
			{"q", "quit"},
		})
	}
}

board_draw :: proc "contextless" (canvas: draw.Surface, board: draw.Rect, cell: int) {
	draw.stroke(canvas, draw.inset(board, -1), 1, theme.BORDER)
	white := draw.blend(theme.BG, theme.WHITE, u32(g_game.clear_ticks * 255 / CLEAR_TICKS))
	for &row, y in g_game.board[ROWS_HIDDEN:] {
		fades := g_game.clear_ticks > 0 && row_is_full(&row)
		for kind, x in row {
			at := [2]int{board.x + x * cell, board.y + y * cell}
			switch {
			case fades:         block_draw(canvas, at, cell, white)
			case kind == .None: draw.stroke(canvas, {at.x, at.y, cell, cell}, 1, theme.HOVER)
			case:               block_draw(canvas, at, cell, kind_color(kind))
			}
		}
	}
	if g_game.piece.kind == .None {
		return
	}
	color := kind_color(g_game.piece.kind)
	inside := draw.clipped(canvas, board) // not above it
	origin := [2]int{board.x, board.y - ROWS_HIDDEN * cell}
	for place in piece_cells(piece_drop(&g_game)) {
		at := origin + place * cell
		draw.stroke(inside, draw.inset({at.x, at.y, cell, cell}, 1), max(cell / 12, 1), draw.blend(theme.BG, color, 110))
	}
	for place in piece_cells(g_game.piece) {
		block_draw(inside, origin + place * cell, cell, color)
	}
}

block_draw :: proc "contextless" (canvas: draw.Surface, at: [2]int, cell: int, color: u32) {
	r := draw.inset({at.x, at.y, cell, cell}, 1)
	radius := cell / 8
	draw.rounded_rect(canvas, r, radius, draw.blend(color, 0, 80)) // the lower edge, in the shade
	r.h -= cell / 8
	draw.rounded_rect(canvas, r, radius, color)
}

// What comes next, what is held, and the score
side_draw :: proc "contextless" (canvas: draw.Surface, side: draw.Rect, cell: int) {
	left := side
	line := cell * 5 / 4
	next := panel_draw(canvas, draw.split_top(&left, cell * 19 / 2), cell)
	line_draw(canvas, draw.split_top(&next, line), cell, "Next")
	for kind in g_game.queue[:NEXT_SHOWN] {
		piece_draw(canvas, draw.split_top(&next, cell * 5 / 2), cell, kind, kind_color(kind))
	}
	draw.split_top(&left, theme.PADDING)
	hold := panel_draw(canvas, draw.split_top(&left, cell * 9 / 2), cell)
	line_draw(canvas, draw.split_top(&hold, line), cell, "Hold")
	color := theme.BORDER_HI if g_game.has_held else kind_color(g_game.hold) // gray: not for this piece
	piece_draw(canvas, hold, cell, g_game.hold, color)
	draw.split_top(&left, theme.PADDING)
	score := panel_draw(canvas, left, cell)
	line = score.h / 4
	digits: [20]u8
	line_draw(canvas, draw.split_top(&score, line), cell, "Score", fmt.format_u64(&digits, u64(g_game.score)))
	line_draw(canvas, draw.split_top(&score, line), cell, "Lines", fmt.format_u64(&digits, u64(g_game.lines)))
	line_draw(canvas, draw.split_top(&score, line), cell, "Level", fmt.format_u64(&digits, u64(g_game.level)))
	line_draw(canvas, draw.split_top(&score, line), cell, "Pause", "p")
}

// Returns the room inside
panel_draw :: proc "contextless" (canvas: draw.Surface, r: draw.Rect, cell: int) -> draw.Rect {
	draw.rounded_rect(canvas, r, theme.RADIUS, theme.SURFACE)
	return draw.inset(r, cell / 2)
}

// A name at the left, and what it is at the right
line_draw :: proc "contextless" (canvas: draw.Surface, r: draw.Rect, cell: int, name: string, value := "") {
	inside := draw.clipped(canvas, r)
	size := text_height(cell)
	if size < 9 { // our choice: nobody could read it
		return
	}
	width, _ := game.text_size(size, value)
	game.text_draw(inside, r.x, r.y, size, name, theme.MUTED_HI)
	game.text_draw(inside, r.x + r.w - width, r.y, size, value, theme.FG_HI)
}
// In the middle of `r`, whatever room it takes in its box
piece_draw :: proc "contextless" (canvas: draw.Surface, r: draw.Rect, cell: int, kind: Kind, color: u32) {
	if kind == .None {
		return
	}
	cells := piece_cells({kind = kind})
	low, high := cells[0], cells[0]
	for place in cells {
		low = {min(low.x, place.x), min(low.y, place.y)}
		high = {max(high.x, place.x + 1), max(high.y, place.y + 1)}
	}
	size := cell * 9 / 10
	origin := [2]int{r.x, r.y} + ([2]int{r.w, r.h} - (low + high) * size) / 2
	for place in cells {
		block_draw(canvas, origin + place * size, size, color)
	}
}

// Over the board: a title, and what each key does
message_draw :: proc "contextless" (to: draw.Surface, board: draw.Rect, cell: int, title: string, keys: [][2]string) {
	size := text_height(cell)
	pitch := cell * 5 / 4
	box := draw.Rect{board.x + cell / 2, 0, board.w - cell / 2 * 2, pitch * len(keys) + cell * 23 / 8}
	box.y = board.y + (board.h - box.h) / 2
	draw.rounded_rect(to, box, theme.RADIUS, theme.BORDER_HI)
	draw.rounded_rect(to, draw.inset(box, 1), theme.RADIUS - 1, theme.SURFACE)
	inside := draw.clipped(to, box)
	width, _ := game.text_size(size, title)
	y := box.y + cell / 2
	game.text_draw(inside, box.x + (box.w - width) / 2, y, size, title, theme.FG_HI)
	for key, i in keys {
		y = box.y + cell / 2 + pitch * (i + 1) + pitch / 2
		game.text_draw(inside, box.x + cell / 2, y, size, key[0], theme.ACCENT)
		game.text_draw(inside, box.x + cell * 5, y, size, key[1], theme.FG)
	}
}

text_height :: proc "contextless" (cell: int) -> int {
	return clamp(cell * 5 / 8, 8, 48)
}
