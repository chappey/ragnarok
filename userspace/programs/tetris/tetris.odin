// Tetris, and the larger example of lib:game in docs/program.md: the loop and the keys are here, what is heard in
// sound.odin, what is seen in view.odin, and the game itself in rules.odin. Services 35
package tetris

import "lib:game"
import "lib:ipc"

REPEAT_AFTER :: 10 // ticks that Left or Right is down, as in the Guideline
REPEAT_EVERY :: 2
STICK_COUNTS :: 0.6 // of the way to a side, as a direction

g_game: Game
g_paused: bool // by the player. Without the keys, lib:game pauses by itself
g_stale := true // the picture is no longer right
g_way: int // -1 or 1 while the piece is pushed to a side
g_way_ticks: int // for how long

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	game.open(start, "tetris", {rate = RATE}) // the canvas is as large as the window
	sounds_make()
	game_begin(&g_game, ipc.now_us())
	for game.next() {
		for game.tick() {
			tick()
		}
		if canvas, ok := game.draw_begin(); ok {
			view_draw(canvas)
		}
	}
	ipc.exit()
}

tick :: proc "contextless" () {
	switch {
	case game.was_pressed(.Escape), game.was_pressed(.Q):
		game.quit()
	case game.was_pressed(.R), g_game.over && game.was_pressed(game.Pad.Start):
		game_begin(&g_game, ipc.now_us())
		g_paused, g_stale = false, true
	case (game.was_pressed(.P) || game.was_pressed(game.Pad.Start)) && !g_game.over:
		g_paused, g_stale = !g_paused, true
	}
	input := input_read()
	if g_paused {
		return
	}
	effects := game_step(&g_game, input)
	for effect in effects {
		game.sound_play(g_sounds[effect], VOLUME)
	}
	g_stale |= effects != {}
}

input_read :: proc "contextless" () -> Input {
	return {
		shift = shift_read(),
		turn  = int(game.was_pressed(.Up) || game.was_pressed(.X) || game.was_pressed(game.Pad.South)) -
		        int(game.was_pressed(.Z) || game.was_pressed(game.Pad.East)),
		soft  = game.is_down(.Down) || game.is_down(game.Pad.Pad_Down) || game.stick(.Left).y > STICK_COUNTS,
		hard  = game.was_pressed(.Space) || game.was_pressed(game.Pad.Pad_Up),
		hold  = game.was_pressed(.C) || game.was_pressed(game.Pad.Shoulder_Left) || game.was_pressed(game.Pad.Shoulder_Right),
	}
}

// One column at once, and more after a while if the key stays down. Of both keys the later one counts.
shift_read :: proc "contextless" () -> int {
	x := game.stick(.Left).x
	left := game.key_is_down(.Left) || game.is_down(game.Pad.Pad_Left) || x < -STICK_COUNTS
	right := game.key_is_down(.Right) || game.is_down(game.Pad.Pad_Right) || x > STICK_COUNTS
	way := int(right) - int(left)
	if left && right {
		way = g_way
	}
	pressed := int(game.key_was_pressed(.Right) || game.was_pressed(game.Pad.Pad_Right)) -
	           int(game.key_was_pressed(.Left) || game.was_pressed(game.Pad.Pad_Left))
	if pressed != 0 {
		way = pressed
	}
	if pressed != 0 || way != g_way {
		g_way, g_way_ticks = way, 0
	}
	ticks := g_way_ticks
	g_way_ticks += 1
	repeats := ticks >= REPEAT_AFTER && (ticks - REPEAT_AFTER) % REPEAT_EVERY == 0
	return way if ticks == 0 || repeats else 0
}
