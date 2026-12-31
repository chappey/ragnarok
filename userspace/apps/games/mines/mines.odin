/*
Minesweeper. [doc:services/34-mines#34]

  mines.odin   the window, the keys and the mouse
  rules.odin   the game
  custom.odin  asks how large a board of one's own is
  shapes.odin  flags and mines
  times.odin   the best times, in the file of scores.odin
*/
package mines

import "lib:draw"
import "lib:draw/font"
import "lib:ipc"
import "lib:math"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

CELL_MOST    :: 48 // pixels, our choice
CELL_LEAST   :: 5
LINES_LEAST  :: 10 // our choice: of text that the window is high, or there is only the board
FLAG_LEAST   :: 12 // pixels, our choice: from here on a flag looks like one
SECOND_US    :: u64(1_000_000)
SECONDS_MOST :: u64(999) // that the clock shows

number_color :: proc "contextless" (number: int) -> u32 {
	colors := [9]u32{
		0, theme.ACCENT, theme.CODE_STRING, theme.ERR, theme.CODE_CONSTANT, theme.WARN, theme.CODE_NUMBER, theme.FG_HI, theme.MUTED_HI,
	}
	return colors[number]
}

g_ui: ui.Context
g_digits: font.Renderer // the numbers are as large as the cells let them
g_game: Game
g_level: int
g_random: math.Random
g_cursor: [2]int // column and row that the keys act on. The pointer takes it along
g_board: draw.Rect // in the last picture
g_cell: int // pixels, or 0 if there was no room
g_begun_us: u64 // the first cell was opened
g_ended_us: u64
g_left, g_right: bool // buttons that are down
g_pressing: bool // the left one will open a cell when it goes up

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "mines")
	if !font.text_open(&g_digits, ipc.font_map(), ipc.window_text_size()) {
		ipc.exit("There is no font")
	}
	g_random = {ipc.now_us()}
	shapes_make()
	best_load()
	level_start(0)
	window_draw()
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			stale |= ui.event(&g_ui, event)
			#partial switch event.kind {
			case .Key, .None: stale |= key_take(key, event.kind == .None)
			case .Button:
				button_take(event)
				window_draw()
			case .Motion:
				before := g_cursor
				pointer_take(event)
				stale |= g_cursor != before
			case .Blur: g_left, g_right, g_pressing = false, false, false
			}
		}
		if stale || idle { // waking for nothing may mean the next second or a new size
			window_draw()
		}
		due := g_begun_us + (seconds() + 1) * SECOND_US if g_game.state == .Playing && seconds() < SECONDS_MOST else 0
		if g_best_us != 0 {
			if ipc.now_us() >= g_best_us {
				best_save()
			}
			due = min(due, g_best_us) if due != 0 && g_best_us != 0 else max(due, g_best_us)
		}
		app.wait(due)
	}
}

level_start :: proc "contextless" (level: int) {
	g_level = level
	g_game = {level = LEVELS[level] if level < CUSTOM else {"Custom", g_custom[0], g_custom[1], g_custom[2]}}
	g_cursor = {g_game.columns / 2, g_game.rows / 2}
	g_pressing, g_is_best = false, false
}

seconds :: proc "contextless" () -> u64 {
	#partial switch g_game.state {
	case .Playing:    return min((ipc.now_us() - g_begun_us) / SECOND_US, SECONDS_MOST)
	case .Won, .Lost: return min((g_ended_us - g_begun_us) / SECOND_US, SECONDS_MOST)
	}
	return 0
}

Action :: enum {
	Open,
	Flag,
	Chord,
}

// Does it to the cell under the cursor, and keeps the time.
act :: proc "contextless" (action: Action) {
	before := g_game.state
	at := g_cursor.y * g_game.columns + g_cursor.x
	switch action {
	case .Open:  cell_open(&g_game, at, &g_random)
	case .Flag:  flag_toggle(&g_game, at)
	case .Chord: chord(&g_game, at)
	}
	if before == .Ready && g_game.state != .Ready {
		g_begun_us = ipc.now_us()
	}
	if g_game.state != before && is_over(&g_game) {
		g_ended_us = ipc.now_us()
		if g_game.state == .Won {
			best_keep()
		}
	}
}

// Only the cursor repeats. True if something may look different.
key_take :: proc "contextless" (key: keys.Key, repeats: bool) -> bool {
	if g_asks {
		if key != 0 {
			custom_key(key)
		}
		return key != 0
	}
	move: [2]int
	switch key {
	case 'h', keys.LEFT:  move.x = -1
	case 'l', keys.RIGHT: move.x = 1
	case 'k', keys.UP:    move.y = -1
	case 'j', keys.DOWN:  move.y = 1
	}
	if move != 0 {
		g_cursor.x = clamp(g_cursor.x + move.x, 0, g_game.columns - 1)
		g_cursor.y = clamp(g_cursor.y + move.y, 0, g_game.rows - 1)
		return true
	}
	if repeats {
		return false
	}
	switch key {
	case ' ', keys.ENTER:  act(.Open)
	case 'f':              act(.Flag)
	case 'c':              act(.Chord)
	case 'r':              level_start(g_level)
	case '1' ..= '3':      level_start(int(key - '1'))
	case '4':              custom_ask()
	case 'q', keys.ESCAPE: ipc.exit()
	case:                  return false
	}
	return true
}

// Takes the cursor to the cell under the pointer. False if there is none.
pointer_take :: proc "contextless" (event: ipc.Event) -> bool {
	at := [2]int{int(event.x), int(event.y)}
	if g_cell == 0 || !draw.contains(g_board, at) {
		return false
	}
	cell := (at - {g_board.x, g_board.y}) / g_cell
	if cell.x >= g_game.columns || cell.y >= g_game.rows { // a key has changed the level since the last picture
		return false
	}
	g_cursor = cell
	return true
}

// The left button opens when it goes up, so that the right one can still make a chord of it.
button_take :: proc "contextless" (event: ipc.Event) {
	inside := pointer_take(event)
	switch event.code {
	case 1:
		if g_pressing && !event.down && inside {
			act(.Open)
		}
		g_left, g_pressing = event.down, event.down && inside && !g_right
		if event.down && inside && g_right {
			act(.Chord)
		}
	case 2:
		if event.down && inside {
			act(.Chord if g_left else .Flag)
		}
		if event.down {
			g_pressing = false
		}
		g_right = event.down
	case 3:
		if event.down && inside {
			act(.Chord)
		}
	}
}

// A click on a button in the picture changes what it should show.
window_draw :: proc "contextless" () {
	for view_draw() {
	}
}

// True if a click has changed something, so that all is to be drawn again.
view_draw :: proc "contextless" () -> (again: bool) {
	if !app.frame_begin(&g_ui) {
		return
	}
	defer app.frame_end(&g_ui)
	return parts_draw()
}

parts_draw :: proc "contextless" () -> (again: bool) {
	c := &g_ui
	area := draw.inset(c.surface.clip, theme.PADDING)
	if g_asks {
		g_board, g_cell = {}, 0
		before := g_custom
		custom_draw(area)
		return !g_asks || before != g_custom
	}
	if area.h < LINES_LEAST * ui.line_height(c) { // the board gets the window for itself, as its keys are all that it needs
		cell := min((area.w - 1) / g_game.columns, (area.h - 1) / g_game.rows)
		board_draw(draw.split_left(&area, area.w if cell < CELL_LEAST else cell * g_game.columns + 1))
		draw.split_left(&area, theme.GAP_OUT)
		beside_draw(area)
		return
	}
	head := draw.split_top(&area, ui.line_height(c) + theme.GAP_IN)
	draw.split_top(&area, theme.GAP_OUT)
	foot := ui.status_bar(c, &area)
	if head_draw(head) {
		level_start(g_level)
		again = true
	}

	names := ui.columns(c, len("Custom") + 2)
	for l in LEVELS {
		names += ui.columns(c, len(l.name) + 2)
	}
	short, digits := names > foot.w, "1234"
	for i in 0 ..= CUSTOM {
		name := digits[i:i + 1] if short else LEVELS[i].name if i < CUSTOM else "Custom"
		if ui.button(c, draw.split_left(&foot, ui.columns(c, len(name) + 2)), name, on = i == g_level) {
			again = true
			if i == CUSTOM {
				custom_ask()
			} else {
				level_start(i)
			}
		}
	}
	draw.split_left(&foot, theme.GAP_OUT)
	if g_level < CUSTOM && g_best[g_level] > 0 {
		best: ui.Phrase
		ui.phrase_add(&best, "Best ")
		time_add(&best, g_best[g_level])
		if g_best_lost {
			ui.phrase_add(&best, ", not saved")
		}
		if ui.columns(c, best.count) <= foot.w {
			ui.label_next(c, &foot, ui.phrase_text(&best), theme.FG)
			draw.split_left(&foot, 2 * theme.GAP_OUT)
		}
	}
	HINT :: "Space open  f flag  c chord  q quit"
	if ui.columns(c, len(HINT)) <= foot.w {
		ui.label(c, foot, HINT, theme.MUTED_HI)
	}
	board_draw(area)
	return
}

// Seconds and their hundredths, cut off and not rounded, so that it is never less than the clock says
time_add :: proc "contextless" (p: ^ui.Phrase, time: int) {
	ui.phrase_number(p, u64(time / 1000))
	ui.phrase_add(p, ".")
	ui.phrase_number(p, u64(time / 10 % 100), 2)
	ui.phrase_add(p, " s")
}

// The same as in the head, as far as there is room
beside_draw :: proc "contextless" (area: draw.Rect) {
	c, r := &g_ui, area
	if r.w < ui.columns(c, 4) {
		return
	}
	count: ui.Phrase
	mines_add(&count)
	ui.label(c, ui.line_take(c, &r), ui.phrase_text(&count), theme.ERR)
	ui.number(c, ui.line_take(c, &r), seconds(), theme.FG_HI, .Left)
	#partial switch g_game.state {
	case .Won:  ui.label(c, ui.line_take(c, &r), "Won", theme.OK)
	case .Lost: ui.label(c, ui.line_take(c, &r), "Lost", theme.ERR)
	}
}

// Those without a flag: fewer than none if there are too many flags
mines_add :: proc "contextless" (p: ^ui.Phrase) {
	rest := g_game.mines - g_game.flags
	ui.phrase_add(p, "-" if rest < 0 else "")
	ui.phrase_number(p, u64(abs(rest)))
}

// The mines without a flag, the clock, and a button between them. True if that was clicked.
head_draw :: proc "contextless" (r: draw.Rect) -> bool {
	c, r := &g_ui, r
	SIDE :: 7 // columns
	left := draw.split_left(&r, ui.columns(c, SIDE))
	right := draw.split_right(&r, ui.columns(c, SIDE))
	flag_draw(c.surface, draw.split_left(&left, r.h), theme.ERR)
	count: ui.Phrase
	mines_add(&count)
	ui.label(c, left, ui.phrase_text(&count), theme.FG_HI)
	clock: ui.Phrase
	ui.phrase_number(&clock, seconds())
	ui.phrase_add(&clock, " s")
	ui.label(c, right, ui.phrase_text(&clock), theme.FG_HI, .Right)

	said: ui.Phrase
	color := theme.FG
	#partial switch g_game.state {
	case .Won:
		color = theme.OK
		ui.phrase_add(&said, "Best time: " if g_is_best else "Won in ")
		time_add(&said, int((g_ended_us - g_begun_us) / 1000))
		ui.phrase_add(&said, ". ")
	case .Lost:
		color = theme.ERR
		ui.phrase_add(&said, "You lost. ")
	}
	ui.phrase_add(&said, "New game (r)")
	if ui.columns(c, said.count) > r.w { // the color says how it ended
		said = {}
		ui.phrase_add(&said, "New (r)")
	}
	text := ui.phrase_text(&said)
	w := min(ui.columns(c, len(text) + 2), r.w)
	place := draw.Rect{r.x + (r.w - w) / 2, r.y, w, r.h}
	draw.rounded_rect(c.surface, place, theme.RADIUS, theme.SURFACE)
	return ui.button(c, place, text, color = color)
}

// As large as fits, in the middle
board_draw :: proc "contextless" (area: draw.Rect) {
	g_cell = min((area.w - 1) / g_game.columns, (area.h - 1) / g_game.rows, CELL_MOST)
	if g_cell < CELL_LEAST {
		g_cell = 0
		ui.label(&g_ui, area, "Too small", theme.WARN, .Center)
		return
	}
	w, h := g_cell * g_game.columns, g_cell * g_game.rows
	g_board = {area.x + (area.w - w) / 2, area.y + (area.h - h) / 2, w, h}
	draw.fill(g_ui.surface, {g_board.x, g_board.y, w + 1, h + 1}, theme.BORDER) // the lines between the cells
	font.text_resize(&g_digits, clamp(g_cell * 2 / 3, 8, 32))
	for cell, i in g_game.cells[:g_game.columns * g_game.rows] {
		at := [2]int{i % g_game.columns, i / g_game.columns}
		cell_draw({g_board.x + at.x * g_cell + 1, g_board.y + at.y * g_cell + 1, g_cell - 1, g_cell - 1}, cell, at == g_cursor)
	}
}

cell_draw :: proc "contextless" (r: draw.Rect, cell: Cell, under_cursor: bool) {
	to := g_ui.surface
	lost := g_game.state == .Lost
	is_down := cell.mark == .Open || under_cursor && g_pressing && cell.mark == .Closed && !is_over(&g_game)
	ground := theme.BG if is_down else theme.BORDER_HI
	if cell.mark == .Open && cell.mine {
		ground = theme.ERR
	}
	draw.fill(to, r, ground)
	switch {
	case cell.mark == .Flag:
		flag_draw(to, r, theme.ERR)
		if lost && !cell.mine { // it was wrong
			cross_draw(to, r, theme.FG_HI)
		}
	case cell.mine && lost:
		mine_draw(to, r, theme.WHITE if cell.mark == .Open else theme.BG, ground)
	case cell.mark == .Open && cell.around > 0:
		// Digits are about 3/4 of the size high, and stand on the baseline.
		x := r.x + (r.w - g_digits.width + 1) / 2
		y := r.y + (r.h + int(g_digits.size) * 3 / 4 + 1) / 2 - g_digits.baseline
		font.ink_put(&g_digits, draw.clipped(to, r), x, y, '0' + rune(cell.around), number_color(int(cell.around)), ground)
	}
	if under_cursor {
		draw.stroke(to, r, 1 if r.w < 16 else 2, theme.ACCENT)
	}
}
