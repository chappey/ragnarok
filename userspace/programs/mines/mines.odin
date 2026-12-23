/*
Minesweeper. Services 34

  mines.odin  the window, the keys and the mouse
  rules.odin  the game
*/
package mines

import "lib:app"
import "lib:draw"
import "lib:font"
import "lib:ipc"
import "lib:keys"
import "lib:math"
import "lib:theme"
import "lib:ui"

CELL_MOST    :: 48 // pixels, our choice
CELL_LEAST   :: 5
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
		app.wait(g_begun_us + (seconds() + 1) * SECOND_US if g_game.state == .Playing && seconds() < SECONDS_MOST else 0)
	}
}

level_start :: proc "contextless" (level: int) {
	g_level = level
	g_game = {level = LEVELS[level]}
	g_cursor = {g_game.columns / 2, g_game.rows / 2}
	g_pressing = false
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
	}
}

// Only the cursor repeats. True if something may look different.
key_take :: proc "contextless" (key: keys.Key, repeats: bool) -> bool {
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
	for level := view_draw(); level >= 0; level = view_draw() {
		level_start(level)
	}
}

// Returns the level that a click has started, or -1.
view_draw :: proc "contextless" () -> (level: int) {
	level = -1
	if !app.frame_begin(&g_ui) {
		return
	}
	defer app.frame_end(&g_ui)
	c := &g_ui
	area := draw.inset(c.surface.clip, theme.PADDING)
	head := draw.split_top(&area, ui.line_height(c) + theme.GAP_IN)
	draw.split_top(&area, theme.GAP_OUT)
	foot := ui.status_bar(c, &area)
	if head_draw(head) {
		level = g_level
	}

	names := 0
	for l in LEVELS {
		names += ui.columns(c, len(l.name) + 2)
	}
	short, digits := names > foot.w, "123"
	for l, i in LEVELS {
		name := l.name if !short else digits[i:i + 1]
		if ui.button(c, draw.split_left(&foot, ui.columns(c, len(name) + 2)), name, on = i == g_level) {
			level = i
		}
	}
	HINT :: "Space open  f flag  c chord  q quit"
	if ui.columns(c, len(HINT) + 2) <= foot.w {
		ui.label(c, foot, HINT, theme.MUTED_HI, .Right)
	}
	board_draw(area)
	return
}

// The mines without a flag, the clock, and a button between them. True if that was clicked.
head_draw :: proc "contextless" (r: draw.Rect) -> bool {
	c, r := &g_ui, r
	SIDE :: 7 // columns
	left := draw.split_left(&r, ui.columns(c, SIDE))
	right := draw.split_right(&r, ui.columns(c, SIDE))
	flag_draw(c.surface, draw.split_left(&left, r.h), theme.ERR)
	count: ui.Phrase
	rest := g_game.mines - g_game.flags
	ui.phrase_add(&count, "-" if rest < 0 else "")
	ui.phrase_number(&count, u64(abs(rest)))
	ui.label(c, left, ui.phrase_text(&count), theme.FG_HI)
	clock: ui.Phrase
	ui.phrase_number(&clock, seconds())
	ui.phrase_add(&clock, " s")
	ui.label(c, right, ui.phrase_text(&clock), theme.FG_HI, .Right)

	text, color := "New game (r)", theme.FG
	#partial switch g_game.state {
	case .Won:  text, color = "You won! New game (r)", theme.CODE_STRING
	case .Lost: text, color = "You lost. New game (r)", theme.ERR
	}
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
			draw.line(to, {r.x + 1, r.y + 1}, {r.x + r.w - 2, r.y + r.h - 2}, theme.FG_HI)
			draw.line(to, {r.x + r.w - 2, r.y + 1}, {r.x + 1, r.y + r.h - 2}, theme.FG_HI)
		}
	case cell.mine && lost:
		mine_draw(to, r, theme.WHITE if cell.mark == .Open else theme.BG)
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

// A pole on a foot, and a triangle at its top. In the smallest cells only a block would be seen.
flag_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect, color: u32) {
	side := min(r.w, r.h)
	if side < FLAG_LEAST {
		draw.fill(to, draw.inset(r, side / 4), color)
		return
	}
	unit, high := max(side / 14, 1), side * 3 / 8
	x, top := r.x + r.w / 2 + high / 2, r.y + r.h / 2 - high // the left edge of the pole
	draw.fill(to, {x, top, unit, 2 * high}, theme.FG_HI)
	draw.fill(to, {x - unit, top + 2 * high, 3 * unit, unit}, theme.FG_HI)
	draw.triangle(to, {x, top}, {x, top + high * 5 / 4}, {x - high * 5 / 4, top + high * 5 / 8}, color)
}
mine_draw :: proc "contextless" (to: draw.Surface, r: draw.Rect, color: u32) {
	side := min(r.w, r.h)
	center := [2]int{r.x + r.w / 2, r.y + r.h / 2}
	long, short, thick := side * 3 / 8, side / 4, max(side / 16, 1)
	draw.circle(to, center, short, color)
	draw.fill(to, {center.x - thick / 2, center.y - long, thick, 2 * long + 1}, color)
	draw.fill(to, {center.x - long, center.y - thick / 2, 2 * long + 1, thick}, color)
	draw.line(to, center - short, center + short, color)
	draw.line(to, center + {-short, short}, center + {short, -short}, color)
}
