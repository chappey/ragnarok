// The window: the board, and beside or around it whatever else there is room for.
package chess

import "lib:draw"
import "lib:fmt"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/theme"

LIGHT_SQUARE :: 0xB4BFD0
DARK_SQUARE  :: 0x647C9F
SIDE_COLUMNS :: 24 // our choice: characters beside the board, at least
SIDE_MOST    :: 34 // our choice
MOVE_ROWS    :: 4 // our choice: of the list of moves below the board
CELL_LEAST   :: 24 // our choice: pixels of a square. If they become fewer, the board gets the window for itself
LABEL_CELL   :: 60 // our choice: pixels of a square that has room for a letter beside the piece

@(rodata)
COLORS := [Side]Colors {
	.White = {outline = 0x22262E, light = 0xFFFFFF, dark = 0xC9CEDA, line = 0x3A404C},
	.Black = {outline = 0x14161A, light = 0x5A6272, dark = 0x282C35, line = 0xC3C9D6},
}
@(rodata)
TRAY_COLORS := [Side]Colors { // on the ground of the window, by an outline that shows in every theme
	.White = {outline = 0x8A8F9A, light = 0xFFFFFF, dark = 0xC9CEDA, line = 0x3A404C},
	.Black = {outline = 0x8A8F9A, light = 0x5A6272, dark = 0x282C35, line = 0xC3C9D6},
}

g_is_flipped: bool // Black is below
g_board: draw.Rect // as it was drawn last
g_cell: int
g_list := ui.List{plain = true} // of the moves
g_sprites, g_tray: Sprites

window_draw :: proc "contextless" () {
	for {
		if !app.frame_begin(&g_ui) {
			return
		}
		action := view_draw(&g_ui)
		app.frame_end(&g_ui)
		if action == .None {
			return
		}
		action_do(action)
	}
}

view_draw :: proc "contextless" (c: ^ui.Context) -> (action: Action) {
	if g_asks {
		ui.dialog_begin(c)
	}
	area := draw.inset(c.surface.clip, theme.PADDING)
	line := ui.line_height(c)
	button := line + theme.GAP_IN
	moves := MOVE_ROWS * line + 2 * theme.PADDING + theme.GAP_OUT if area.h > 24 * line else 0
	beside := min(area.h, area.w - theme.GAP_OUT - ui.columns(c, SIDE_COLUMNS))
	above := min(area.w, area.h - line - button - 2 * theme.GAP_OUT - moves)
	is_tiny := max(beside, above) < 8 * CELL_LEAST
	g_cell = clamp((min(area.w, area.h) if is_tiny else max(beside, above)) / 8, 4, SIZE_MOST)
	side := 8 * g_cell
	sprites_make(&g_sprites, g_cell, &COLORS)
	sprites_make(&g_tray, line, &TRAY_COLORS)
	if is_tiny {
		board := draw.split_left(&area, side)
		board_draw(c, {board.x, board.y + (board.h - side) / 2, side, side})
		draw.split_left(&area, theme.GAP_OUT)
		tiny_draw(c, area)
	} else if beside >= above {
		width := min(area.w - side - theme.GAP_OUT, ui.columns(c, SIDE_MOST))
		area = {area.x + (area.w - side - theme.GAP_OUT - width) / 2, area.y + (area.h - side) / 2, side + theme.GAP_OUT + width, side}
		board_draw(c, draw.split_left(&area, side))
		draw.split_left(&area, theme.GAP_OUT)
		action = side_draw(c, area)
	} else {
		if moves == 0 { // nothing would fill the rest
			spare := max(area.h - side - line - button - 2 * theme.GAP_OUT, 0)
			area.y, area.h = area.y + spare / 2, area.h - spare
		}
		status := draw.split_top(&area, line)
		status_draw(c, &status)
		if !c.asks {
			ui.label(c, status, g_note if g_note != "" else last_text(), theme.MUTED_HI, .Right)
		}
		draw.split_top(&area, theme.GAP_OUT)
		board := draw.split_top(&area, side)
		board_draw(c, {board.x + (board.w - side) / 2, board.y, side, side})
		draw.split_top(&area, theme.GAP_OUT)
		row := draw.split_bottom(&area, button)
		action = buttons_draw(c, row, 8, is_all = row.w >= 8 * (ui.columns(c, 8) + theme.GAP_IN))
		if moves > 0 {
			draw.split_bottom(&area, theme.GAP_OUT)
			right := area
			moves_draw(c, draw.split_left(&right, ui.columns(c, SIDE_COLUMNS) + 2 * theme.PADDING))
			draw.split_left(&right, 2 * theme.GAP_OUT)
			about_draw(c, &right)
			trays_draw(c, &right)
		}
	}
	if g_asks {
		#partial switch ui.dialog(c, "Begin a new game?", "The one on the board is lost.", "New game (y)") {
		case .Yes: action = .New_Yes
		case .No:  action = .New_No
		}
	}
	return
}

last_text :: proc "contextless" () -> string {
	if g_game.count == 0 {
		return ""
	}
	played := &g_game.played[g_game.count - 1]
	return string(played.text[:played.text_count])
}

// -- Beside the board --

// In a window with room for little more than the board: whose turn it is, or how it ended, and the last move
tiny_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	area := area
	turn := g_game.turn if g_game.outcome != .Checkmate else other(g_game.turn)
	mark := ui.line_take(c, &area)
	sprite_draw(draw.clipped(c.surface, mark), &g_tray, {.King, turn}, mark.x, mark.y)
	text, color := "moves", theme.MUTED_HI
	#partial switch g_game.outcome {
	case .Playing:   text = "thinks" if is_computer_turn() else text
	case .Checkmate: text, color = "has won", theme.ACCENT
	case:            text, color = "Draw", theme.WARN
	}
	ui.label(c, ui.line_take(c, &area), text, color)
	ui.label(c, ui.line_take(c, &area), last_text(), theme.FG_HI)
}

side_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) -> Action {
	area := area
	rows := 1 if area.h < 12 * ui.line_height(c) else 3
	height := ui.line_height(c) + 2 * theme.GAP_IN // with the gap below it
	action := buttons_draw(c, draw.split_bottom(&area, rows * height - theme.GAP_IN), 3, is_all = rows > 1)
	draw.split_bottom(&area, theme.GAP_OUT)
	status := ui.line_take(c, &area)
	status_draw(c, &status)
	about_draw(c, &area)
	draw.split_top(&area, theme.GAP_OUT)
	trays_draw(c, &area)
	draw.split_top(&area, theme.GAP_OUT)
	if area.h > 2 * ui.line_height(c) {
		moves_draw(c, area)
	}
	return action
}

status_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	turn := g_game.turn if g_game.outcome != .Checkmate else other(g_game.turn)
	mark := draw.split_left(area, g_tray.size + theme.GAP_IN)
	sprite_draw(c.surface, &g_tray, {.King, turn}, mark.x, mark.y)
	text, color := status_text()
	ui.label_next(c, area, text, color)
}

// Who plays, and how long the computer took
about_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	@(static, rodata) MODES := [Mode]string{.White = "You play White", .Both = "Two players", .Black = "You play Black"}
	buffer: [64]u8
	level := LEVELS[g_level].name if g_mode != .Both else ""
	ui.label(c, ui.line_take(c, area), fmt.bprintf(buffer[:], "%s%s%s", MODES[g_mode], ", " if level != "" else "", level), theme.MUTED_HI)
	r := ui.line_take(c, area)
	if g_note != "" {
		ui.label(c, r, g_note, theme.ACCENT)
	} else if g_mode != .Both && g_think_us > 0 {
		ms := (g_think_us + 999) / 1000
		ui.label(c, r, fmt.bprintf(buffer[:], "%i.%i s, %i moves ahead", ms / 1000, ms / 100 % 10, g_search.depth), theme.MUTED)
	}
}

// What each side has taken, and who has more left
trays_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) {
	@(static, rodata) POINTS := [Kind]int{.None = 0, .Pawn = 1, .Knight = 3, .Bishop = 3, .Rook = 5, .Queen = 9, .King = 0}
	taken: [Side][Kind]int
	for played in g_game.played[:g_game.count] {
		taken[played.undo.taken.side][played.undo.taken.kind] += 1
	}
	points: [Side]int
	for piece in g_game.board {
		points[piece.side] += POINTS[piece.kind]
	}
	for side in Side {
		r := ui.line_take(c, area)
		x := r.x
		to := draw.clipped(c.surface, r)
		for kind in Kind.Pawn ..< Kind.King {
			for _ in 0 ..< taken[other(side)][kind] {
				sprite_draw(to, &g_tray, {kind, other(side)}, x, r.y)
				x += g_tray.size * 2 / 5
			}
			x += g_tray.size * 2 / 5 if taken[other(side)][kind] > 0 else 0
		}
		if more := points[side] - points[other(side)]; more > 0 {
			buffer: [16]u8
			ui.label(c, {x + theme.GAP_OUT, r.y, max(r.x + r.w - x - theme.GAP_OUT, 0), r.h}, fmt.bprintf(buffer[:], "+%i", more), theme.MUTED_HI)
		}
	}
}

moves_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	is_at_end := g_list.top + g_list.rows >= g_list.count // and stays there in a window of another size
	g_list.count = (g_game.count + 1) / 2
	g_list.top = g_list.count if is_at_end else g_list.top
	rows, _ := ui.list(c, ui.panel(c, area), &g_list)
	for row, index in ui.list_row(&rows) {
		row := row
		number := draw.split_left(&row, ui.columns(c, 4))
		buffer: [16]u8
		ui.label(c, number, fmt.bprintf(buffer[:], "%i.", index + 1), theme.MUTED, .Right)
		draw.split_left(&row, ui.columns(c, 1))
		for i in 2 * index ..< min(2 * index + 2, g_game.count) {
			played := &g_game.played[i]
			text := string(played.text[:played.text_count])
			ui.label(c, draw.split_left(&row, ui.columns(c, 8)), text, theme.FG_HI if i == g_game.count - 1 else theme.FG)
		}
	}
	if g_game.count == 0 {
		ui.label(c, draw.inset(area, theme.PADDING), "No moves yet", theme.MUTED, .Center)
	}
}

// is_all: also what has room only in a larger window. The keys do that anywhere.
buttons_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect, columns: int, is_all: bool) -> (action: Action) {
	Button :: struct {
		text:   string,
		action: Action,
	}
	@(static, rodata)
	ALL := [8]Button{{"n New", .New}, {"u Undo", .Undo}, {"f Flip", .Flip}, {"m Mode", .Mode}, {"d Level", .Level}, {"c Copy", .Copy}, {"s Sound", .Sound}, {"q Quit", .Quit}}
	@(static, rodata)
	SOME := [5]Button{{"n New", .New}, {"u Undo", .Undo}, {"f Flip", .Flip}, {"m Mode", .Mode}, {"q Quit", .Quit}}
	buttons := ALL[:] if is_all else SOME[:]
	columns := columns if is_all else len(SOME)
	height := ui.line_height(c) + theme.GAP_IN
	for button, i in buttons {
		row, column := i / columns, i % columns
		count := min(columns, len(buttons) - row * columns) // the last row is as wide as the others
		left, right := (area.w + theme.GAP_IN) * column / count, (area.w + theme.GAP_IN) * (column + 1) / count - theme.GAP_IN
		r := draw.Rect{area.x + left, area.y + row * (height + theme.GAP_IN), right - left, height}
		draw.rounded_rect(c.surface, r, theme.RADIUS, theme.SURFACE)
		if ui.button(c, r, button.text if r.w >= ui.columns(c, len(button.text) + 1) else button.text[2:]) {
			action = button.action
		}
	}
	return
}

// -- The board --

square_place :: proc "contextless" (square: u8) -> draw.Rect {
	file, rank := int(square & 7), int(square >> 4)
	if g_is_flipped {
		file, rank = 7 - file, 7 - rank
	}
	return {g_board.x + file * g_cell, g_board.y + (7 - rank) * g_cell, g_cell, g_cell}
}

square_at :: proc "contextless" (at: [2]int) -> u8 {
	if g_cell == 0 || !draw.contains(g_board, at) {
		return NOWHERE
	}
	file, rank := (at.x - g_board.x) / g_cell, 7 - (at.y - g_board.y) / g_cell
	if g_is_flipped {
		file, rank = 7 - file, 7 - rank
	}
	return u8(rank << 4 | file)
}

board_draw :: proc "contextless" (c: ^ui.Context, area: draw.Rect) {
	g_board = area
	for rank in u8(0) ..< 8 {
		for file in u8(0) ..< 8 {
			square_draw(c, rank << 4 | file)
		}
	}
	if g_cursor != NOWHERE {
		draw.stroke(c.surface, square_place(g_cursor), max(g_cell / 20, 2), theme.WHITE)
	}
	if g_promotion.from != g_promotion.to {
		promotion_draw(c)
	}
	if g_is_dragging && g_picked != NOWHERE {
		sprite_draw(c.surface, &g_sprites, g_game.board[g_picked], c.pointer.x - g_cell / 2, c.pointer.y - g_cell / 2)
	}
}

square_draw :: proc "contextless" (c: ^ui.Context, square: u8) {
	r := square_place(square)
	is_light := (square >> 4 + square) & 1 != 0
	ground := u32(LIGHT_SQUARE if is_light else DARK_SQUARE)
	letters := u32(DARK_SQUARE if is_light else LIGHT_SQUARE)
	piece := g_game.board[square]
	if g_game.count > 0 {
		if last := g_game.played[g_game.count - 1].move; square == last.from || square == last.to {
			ground = draw.blend(ground, theme.WARN, 130)
		}
	}
	if square == g_picked {
		ground = draw.blend(ground, theme.OK, 170)
	} else if g_game.is_checked && piece == {.King, g_game.turn} {
		ground = draw.blend(ground, theme.ERR, 200)
	}
	draw.fill(c.surface, r, ground)
	if is_target(square) {
		mark := draw.blend(ground, theme.OK, 200)
		if piece.kind == .None {
			dot := min(g_cell / 3, 2 * draw.RADIUS_MOST)
			draw.rounded_rect(c.surface, {r.x + (g_cell - dot) / 2, r.y + (g_cell - dot) / 2, dot, dot}, dot / 2, mark)
		} else {
			draw.fill(c.surface, r, mark)
			draw.rounded_rect(c.surface, draw.inset(r, max(g_cell / 14, 2)), g_cell / 5, ground)
		}
	}
	if g_cell >= LABEL_CELL {
		file, rank := [1]u8{'a' + square & 7}, [1]u8{'1' + square >> 4}
		if r.y + r.h == g_board.y + g_board.h {
			ui.label(c, {r.x + theme.GAP_IN / 2, r.y + r.h - c.text.height, r.w, c.text.height}, string(file[:]), letters)
		}
		if r.x == g_board.x {
			ui.label(c, {r.x + theme.GAP_IN / 2, r.y, r.w, c.text.height}, string(rank[:]), letters)
		}
	}
	if piece.kind != .None {
		sprite_draw(c.surface, &g_sprites, piece, r.x, r.y, 80 if square == g_picked && g_is_dragging else 255)
	}
}

// The picked piece can go there.
is_target :: proc "contextless" (square: u8) -> bool {
	if g_picked == NOWHERE {
		return false
	}
	for m in g_game.legal.items[:g_game.legal.count] {
		if m.from == g_picked && m.to == square {
			return true
		}
	}
	return false
}

// The place of a piece to choose: from the last rank into the board
promotion_place :: proc "contextless" (at: int) -> draw.Rect {
	r := square_place(g_promotion.to)
	r.y += at * g_cell * (1 if r.y == g_board.y else -1)
	return r
}

promotion_at :: proc "contextless" (point: [2]int) -> (at: int, ok: bool) {
	if g_promotion.from != g_promotion.to {
		for i in 0 ..< len(PROMOTIONS) {
			if draw.contains(promotion_place(i), point) {
				return i, true
			}
		}
	}
	return
}

promotion_draw :: proc "contextless" (c: ^ui.Context) {
	first, last := promotion_place(0), promotion_place(len(PROMOTIONS) - 1)
	whole := draw.Rect{first.x, min(first.y, last.y), g_cell, len(PROMOTIONS) * g_cell}
	draw.fill(c.surface, draw.inset(whole, -theme.BORDER_SIZE), theme.ACCENT)
	for kind, i in PROMOTIONS {
		r := promotion_place(i)
		draw.fill(c.surface, r, theme.MUTED if i == g_promotion_at else theme.BORDER_HI)
		sprite_draw(c.surface, &g_sprites, {kind, g_game.turn}, r.x, r.y)
		if g_cell >= LABEL_CELL {
			text := [1]u8{LETTERS[kind] | 0x20} // its key
			ui.label(c, {r.x + theme.GAP_IN, r.y, r.w, c.text.height}, string(text[:]), theme.FG)
		}
	}
}
