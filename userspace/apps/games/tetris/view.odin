package tetris

import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:ui/game"
import "lib:ui/theme"

// All is measured in cells of the board, so it is the same picture in a window of any size. Only the text stays large
// enough to read.

SIDE :: 6 // cells that the panels are wide at least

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

g_text: int // pixels of one em in this picture, as lib:ui/game keeps the characters of one size

view_draw :: proc "contextless" (canvas: draw.Surface) {
	paused := (g_paused || game.is_paused()) && !g_game.over
	if !g_stale && g_drawn == {canvas.width, canvas.height, paused, theme.g_name} {
		return // the canvas still has it
	}
	g_stale, g_drawn = false, {canvas.width, canvas.height, paused, theme.g_name}

	draw.fill(canvas, canvas.clip, theme.BG)
	room := draw.inset(canvas.clip, theme.PADDING)
	gap := theme.PADDING
	SHOWN :: ROWS - ROWS_HIDDEN
	// The panels are at both sides, unless that made the board smaller than one side does.
	cell := max(min((room.w - gap) / (COLUMNS + SIDE), room.h / SHOWN), 1)
	is_wide := (room.w - 2 * gap) / (COLUMNS + 2 * SIDE) >= cell
	g_text = clamp(cell * 5 / 8, 10, 48)
	board := draw.Rect{0, 0, COLUMNS * cell, SHOWN * cell}
	side := room.w - board.w
	side = clamp(side / 2 - gap if is_wide else side - gap, 0, max(SIDE * cell, text_wide(16)))
	board.x = (canvas.width - board.w - (0 if is_wide else gap + side)) / 2
	board.y = (canvas.height - board.h) / 2
	board_draw(canvas, board, cell)
	right := draw.Rect{board.x + board.w + gap, board.y, side, board.h}
	left := right
	if is_wide {
		left.x = board.x - gap - side
		hold_draw(canvas, &left, cell)
		next_draw(canvas, &right, cell)
		score_draw(canvas, &left, cell)
	} else {
		next_draw(canvas, &right, cell)
		hold_draw(canvas, &right, cell)
		score_draw(canvas, &right, cell)
		left = right
	}
	switch {
	case g_game.over || g_shows_best: best_draw(canvas, board)
	case paused:
		message_draw(canvas, board, "Paused", {
			{"Left Right", "move"},
			{"Up x", "turn right"},
			{"z", "turn left"},
			{"Down", "go down"},
			{"Space", "drop"},
			{"c", "hold"},
			{"s", "best games"},
			{"p", "pause"},
			{"r", "new game"},
			{"q", "quit"},
		})
	case g_told_ticks > 0: feat_draw(canvas, board, left, cell)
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

// -- Beside the board --

next_draw :: proc "contextless" (canvas: draw.Surface, side: ^draw.Rect, cell: int) {
	height := cell * 7 / 4 // of each, with some air
	next := panel_draw(canvas, side, line_height() + NEXT_SHOWN * height, cell)
	line_draw(canvas, draw.split_top(&next, line_height()), "Next")
	for kind in g_game.queue[:NEXT_SHOWN] {
		piece_draw(canvas, draw.split_top(&next, height), cell * 2 / 3, kind, kind_color(kind))
	}
}

hold_draw :: proc "contextless" (canvas: draw.Surface, side: ^draw.Rect, cell: int) {
	hold := panel_draw(canvas, side, line_height() + cell * 7 / 4, cell)
	line_draw(canvas, draw.split_top(&hold, line_height()), "Hold")
	color := theme.BORDER_HI if g_game.has_held else kind_color(g_game.hold) // gray: not for this piece
	piece_draw(canvas, hold, cell * 2 / 3, g_game.hold, color)
}

// As many lines as there is room for, the ones that matter most first. In a narrow panel each value is below its name.
score_draw :: proc "contextless" (canvas: draw.Surface, side: ^draw.Rect, cell: int) {
	Entry :: struct {
		name:  string,
		value: int,
	}
	entries := [?]Entry {
		{"Score", g_game.score},
		{"Level", g_game.level},
		{"Lines", g_game.lines},
		{"Best", max(g_results.list[0].score, g_game.score)},
		{"Combo", max(g_game.combo - 1, 0)},
	}
	is_narrow := side.w < text_wide(14) + 2 * air_of(cell)
	each := line_height() * (2 if is_narrow else 1)
	count := min((side.h - 2 * air_of(cell)) / each, len(entries))
	if count <= 0 {
		return
	}
	score := panel_draw(canvas, side, count * each, cell)
	for entry in entries[:count] {
		digits: [20]u8
		value := strconv.format_u64(&digits, u64(entry.value))
		if is_narrow {
			line_draw(canvas, draw.split_top(&score, line_height()), entry.name)
		}
		line_draw(canvas, draw.split_top(&score, line_height()), "" if is_narrow else entry.name, value)
	}
}

// Takes a panel for that much off the side, and returns the room inside.
panel_draw :: proc "contextless" (canvas: draw.Surface, side: ^draw.Rect, height, cell: int) -> draw.Rect {
	air := air_of(cell)
	r := draw.split_top(side, height + 2 * air)
	draw.split_top(side, theme.PADDING)
	draw.rounded_rect(canvas, r, theme.RADIUS, theme.SURFACE)
	return draw.inset(r, air)
}

air_of :: proc "contextless" (cell: int) -> int {
	return max(cell / 3, 3)
}

// A name at the left, and what it is at the right
line_draw :: proc "contextless" (canvas: draw.Surface, r: draw.Rect, name: string, value := "") {
	inside := draw.clipped(canvas, r)
	game.text_draw(inside, r.x, r.y, g_text, name, theme.MUTED_HI)
	game.text_draw(inside, r.x + r.w - text_wide(len(value)), r.y, g_text, value, theme.FG_HI)
}

// In the middle of `r`, whatever room it takes in its box
piece_draw :: proc "contextless" (canvas: draw.Surface, r: draw.Rect, size: int, kind: Kind, color: u32) {
	if kind == .None || size < 1 {
		return
	}
	cells := piece_cells({kind = kind})
	low, high := cells[0], cells[0]
	for place in cells {
		low = {min(low.x, place.x), min(low.y, place.y)}
		high = {max(high.x, place.x + 1), max(high.y, place.y + 1)}
	}
	origin := [2]int{r.x, r.y} + ([2]int{r.w, r.h} - (low + high) * size) / 2
	for place in cells {
		block_draw(draw.clipped(canvas, r), origin + place * size, size, color)
	}
}

// -- Over the board --

// What the last piece has earned: below the score, or if there is no room at the top of the board, where the pieces
// stay in sight behind it.
feat_draw :: proc "contextless" (canvas: draw.Surface, board, side: draw.Rect, cell: int) {
	@(static, rodata) ROWS_NAMES := [5]string{"", "Single", "Double", "Triple", "Tetris"}
	f := &g_told
	if f.spin == .None && f.rows == 1 && f.combo == 0 && !f.perfect {
		return // nothing special
	}
	combo, points: [32]u8
	names := [6]string {
		"T-spin mini" if f.spin == .Mini else "T-spin" if f.spin == .Full else "",
		ROWS_NAMES[f.rows],
		"Back-to-back" if f.back_to_back else "",
		fmt.bprintf(combo[:], "Combo %i", f.combo) if f.combo > 0 else "",
		"Perfect clear" if f.perfect else "",
		fmt.bprintf(points[:], "+%i", f.points),
	}
	count, wide := 0, 0
	for name in names {
		count += 1 if name != "" else 0
		wide = max(wide, len(name))
	}
	r := board
	draw.split_top(&r, board.h / 8)
	side := side
	if side.h >= count * line_height() + 2 * air_of(cell) && side.w >= text_wide(wide) + 2 * air_of(cell) {
		r = panel_draw(canvas, &side, count * line_height(), cell)
	}
	for name, i in names {
		if name != "" {
			line := draw.split_top(&r, line_height())
			text_center(draw.clipped(canvas, line), name, theme.ACCENT if i == len(names) - 1 else theme.FG_HI)
		}
	}
}
// The best games, and that the game is over if it is
best_draw :: proc "contextless" (canvas: draw.Surface, board: draw.Rect) {
	lines: [RESULTS_MOST + 4][2]string
	texts: [RESULTS_MOST][2][32]u8
	count, marked := 0, -1
	shown := min(g_results.count, RESULTS_MOST, max((canvas.height - 4 * theme.PADDING) / line_height() - 5, 1))
	for r, i in g_results.list[:shown] {
		marked = count if r.is_last && g_game.over else marked
		lines[count] = {
			fmt.bprintf(texts[i][0][:], "%s%i  %i", " " if i < 9 else "", i + 1, r.score),
			fmt.bprintf(texts[i][1][:], "level %i", r.level),
		}
		count += 1
	}
	if count == 0 {
		lines[0] = {"No game yet", ""}
		count = 1
	}
	if g_scores_file == nil || g_results_error != .None && g_results_error != .Busy {
		lines[count] = {"Not saved", "" if g_scores_file == nil else ipc.fs_error_text(g_results_error)}
		count += 1
	}
	lines[count] = {"r", "new game"}
	lines[count + 1] = {"q", "quit"} if g_game.over else {"s", "go on"}
	message_draw(canvas, board, "Game over" if g_game.over else "Best games", lines[:count + 2], marked)
}

// A title, and lines of two parts, in the middle of the board. It can be wider than that, but not than the window.
message_draw :: proc "contextless" (canvas: draw.Surface, board: draw.Rect, title: string, lines: [][2]string, marked := -1) {
	first, second := 0, 0
	for line in lines {
		first, second = max(first, len(line[0])), max(second, len(line[1]))
	}
	room := draw.inset(canvas.clip, theme.GAP_IN)
	pitch := min(line_height(), (room.h - 2 * theme.PADDING) / (len(lines) + 1))
	box := draw.Rect{0, 0, 0, pitch * (len(lines) + 1) + 2 * theme.PADDING}
	box.w = min(text_wide(max(first + second + 2, len(title))) + 4 * theme.PADDING, room.w)
	box.x = clamp(board.x + (board.w - box.w) / 2, room.x, max(room.x + room.w - box.w, room.x))
	box.y = max(board.y + (board.h - box.h) / 2, room.y)
	inside := box_draw(canvas, box)
	text_center(inside, title, theme.FG_HI)
	x, y := box.x + 2 * theme.PADDING, box.y + theme.PADDING
	for line, i in lines {
		y += pitch
		color := theme.OK if i == marked else theme.ACCENT
		game.text_draw(inside, x, y, g_text, line[0], color)
		game.text_draw(inside, x + text_wide(first + 2), y, g_text, line[1], theme.FG)
	}
}

// Something above all else, whose text cannot leave it
box_draw :: proc "contextless" (canvas: draw.Surface, box: draw.Rect) -> draw.Surface {
	draw.rounded_rect(canvas, box, theme.RADIUS, theme.BORDER_HI)
	draw.rounded_rect(canvas, draw.inset(box, 1), theme.RADIUS - 1, theme.SURFACE)
	return draw.clipped(canvas, draw.Rect{box.x + 1, box.y + theme.GAP_IN, max(box.w - 2, 0), max(box.h - 2 * theme.GAP_IN, 0)})
}

text_center :: proc "contextless" (to: draw.Surface, text: string, color: u32) {
	game.text_draw(to, to.clip.x + (to.clip.w - text_wide(len(text))) / 2, to.clip.y, g_text, text, color)
}

// The pixels of so many characters, each as wide as any other
text_wide :: proc "contextless" (count: int) -> int {
	width, _ := game.text_size(g_text, "0")
	return width * count
}

line_height :: proc "contextless" () -> int {
	_, height := game.text_size(g_text, "0")
	return height + height / 8
}