// Snake, and the example of lib:game in docs/program.md
package snake

import "lib:draw"
import "lib:fmt"
import "lib:game"
import "lib:ipc"
import "lib:math"
import "lib:theme"

COLUMNS :: 24
ROWS    :: 16
CELL    :: 10 // pixels
TEXT    :: 12
LENGTH  :: 3 // at the start

Cell      :: [2]int // column and row
Direction :: [2]int // to the next cell

g_body: [COLUMNS * ROWS]Cell // the head first
g_length: int
g_way, g_turn: Direction // where it goes, and where it will go
g_food: Cell
g_over: bool
g_random: math.Random

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	game.open(start, "snake", {width = COLUMNS * CELL, height = ROWS * CELL, rate = 60})
	g_random = {ipc.now_us()}
	begin()
	for game.next() {
		for game.tick() {
			turn()
			if game.ticks() % 8 == 0 && !g_over {
				step()
			}
		}
		if canvas, ok := game.draw_begin(); ok {
			view_draw(canvas)
		}
	}
	ipc.exit()
}

begin :: proc "contextless" () {
	g_length, g_over = LENGTH, false
	g_way, g_turn = {1, 0}, {1, 0}
	for i in 0 ..< g_length {
		g_body[i] = {COLUMNS / 2 - i, ROWS / 2}
	}
	food_put()
}

turn :: proc "contextless" () {
	@(static, rodata) KEYS := [4]game.Key{.Left, .Right, .Up, .Down}
	@(static, rodata) WAYS := [4]Direction{{-1, 0}, {1, 0}, {0, -1}, {0, 1}}
	for key, i in KEYS {
		if game.was_pressed(key) && WAYS[i] != -g_way {
			g_turn = WAYS[i]
		}
	}
	if g_over && game.was_pressed(.Space) {
		begin()
	}
}

step :: proc "contextless" () {
	g_way = g_turn
	head := g_body[0] + g_way
	if head.x < 0 || head.y < 0 || head.x >= COLUMNS || head.y >= ROWS || is_snake(head) {
		g_over = true
		return
	}
	if head == g_food {
		g_length += 1
	}
	for i := g_length - 1; i > 0; i -= 1 {
		g_body[i] = g_body[i - 1]
	}
	g_body[0] = head
	if head == g_food {
		food_put()
	}
}

is_snake :: proc "contextless" (cell: Cell) -> bool {
	for part in g_body[:g_length] {
		if part == cell {
			return true
		}
	}
	return false
}

food_put :: proc "contextless" () {
	if g_length == len(g_body) {
		g_over = true
		return
	}
	for g_food = g_body[0]; is_snake(g_food); {
		g_food = {math.random_int(&g_random, 0, COLUMNS), math.random_int(&g_random, 0, ROWS)}
	}
}

view_draw :: proc "contextless" (canvas: draw.Surface) {
	draw.fill(canvas, canvas.clip, theme.BG)
	for part, i in g_body[:g_length] {
		cell_draw(canvas, part, theme.OK if i > 0 else theme.ACCENT)
	}
	cell_draw(canvas, g_food, theme.ERR)
	digits: [20]u8
	game.text_draw(canvas, 4, 2, TEXT, fmt.format_u64(&digits, u64(g_length - LENGTH)), theme.MUTED_HI)
	if game.is_paused() {
		message_draw(canvas, "Paused")
	} else if g_over {
		message_draw(canvas, "Space to play again")
	}
}

// In the middle
message_draw :: proc "contextless" (canvas: draw.Surface, text: string) {
	width, height := game.text_size(TEXT, text)
	game.text_draw(canvas, (canvas.width - width) / 2, (canvas.height - height) / 2, TEXT, text, theme.FG_HI)
}

cell_draw :: proc "contextless" (canvas: draw.Surface, cell: Cell, color: u32) {
	draw.fill(canvas, {cell.x * CELL + 1, cell.y * CELL + 1, CELL - 2, CELL - 2}, color)
}
