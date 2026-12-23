// Chess against the computer, or for two at one machine: what the user does, and when the computer thinks.
// rules.odin and search.odin know nothing of this. Services 37
package chess

import "lib:app"
import "lib:ipc"
import "lib:keys"
import "lib:math"
import "lib:theme"
import "lib:ui"

THINK_US_MOST :: 2_000_000 // our choice: for one move
EVENTS_US     :: 10_000 // our choice: between two looks at the events while it thinks

// Who plays. A new game keeps it.
Mode :: enum {
	White, // the user is White, the computer Black
	Both, // two people
	Black,
}

Action :: enum {
	None,
	New,
	New_Yes, // the user is sure
	New_No,
	Undo,
	Flip,
	Mode,
	Quit,
}

g_ui: ui.Context
g_game: Game
g_search: Search
g_random: math.Random
g_mode: Mode
g_changes: int // of the game or the mode: the computer has to think anew
g_think_us: u64 // for its last move
g_asks: bool // if the game that is not over shall be given up
g_picked: u8 = NOWHERE // the piece that will be moved
g_was_picked: bool // before the button went down on it
g_is_dragging: bool // it follows the pointer
g_cursor: u8 = NOWHERE // of the keyboard, once it is used
g_promotion: Move // it lacks only the piece, if from != to
g_promotion_at: int // in PROMOTIONS

@(rodata)
PROMOTIONS := [4]Kind{.Queen, .Rook, .Bishop, .Knight}

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "chess")
	g_random = {ipc.now_us()}
	game_start(&g_game)
	window_draw()
	for {
		if is_computer_turn() {
			think()
			window_draw()
			continue
		}
		stale, idle := events_take()
		if stale || idle { // waking without an event may mean a new size
			window_draw()
		}
		if !is_computer_turn() {
			app.wait()
		}
	}
}

is_computer_turn :: proc "contextless" () -> bool {
	return g_game.outcome == .Playing && g_mode != .Both && (g_mode == .White) != (g_game.turn == .White)
}

// -- The computer --

Thinking :: struct {
	changes:     int, // as of its start
	deadline_us: u64,
	next_us:     u64, // when to look at the events
}

think :: proc "contextless" () {
	window_draw()
	began_us := ipc.now_us()
	t := Thinking{g_changes, began_us + THINK_US_MOST, began_us + EVENTS_US}
	move := search_run(&g_search, &g_game, &g_random, think_poll, rawptr(&t))
	if t.changes == g_changes { // or it is an answer to something that is gone
		g_think_us = ipc.now_us() - began_us
		move_play(move)
	}
}

// The window goes on while the computer thinks: the search has a copy of all that it needs from the game.
think_poll :: proc "contextless" (user_ptr: rawptr) -> (stop: bool) {
	t := (^Thinking)(user_ptr)
	now_us := ipc.now_us()
	if now_us >= t.next_us {
		if stale, _ := events_take(); stale {
			window_draw()
		}
		t.next_us = ipc.now_us() + EVENTS_US
	}
	return now_us >= t.deadline_us || t.changes != g_changes
}

// -- The user --

// Says if there is something new to draw, and if there was no event at all.
events_take :: proc "contextless" () -> (stale, idle: bool) {
	idle = true
	for event, key in app.next() {
		idle = false
		stale |= ui.event(&g_ui, event)
		if key != 0 {
			key_take(key)
			stale = true
		}
		#partial switch event.kind {
		case .Motion:
			stale |= g_is_dragging
			if at, ok := promotion_at(g_ui.pointer); ok && at != g_promotion_at {
				g_promotion_at, stale = at, true
			}
		case .Blur: g_is_dragging = false
		case .Button:
			if event.code == 1 && !g_asks {
				button_take(event.down)
			}
			window_draw() // each click is for the picture of its own time
			stale = false
		}
	}
	return
}

button_take :: proc "contextless" (is_down: bool) {
	square := square_at(g_ui.pointer)
	if is_down {
		g_cursor = NOWHERE
		if g_promotion.from != g_promotion.to {
			at, ok := promotion_at(g_ui.pointer)
			promotion_end(PROMOTIONS[at] if ok else .None)
			return
		}
		g_was_picked = g_picked == square
		square_pick(square)
		g_is_dragging = g_picked != NOWHERE
	} else if g_is_dragging {
		g_is_dragging = false
		if square == g_picked && g_was_picked {
			g_picked = NOWHERE
		} else if square != g_picked {
			move_try(g_picked, square)
		}
	}
}

// Moves the picked piece there, or picks the one that is there.
square_pick :: proc "contextless" (square: u8) {
	if g_picked != NOWHERE && move_try(g_picked, square) {
		return
	}
	g_picked = NOWHERE
	if square != NOWHERE && g_game.outcome == .Playing && !is_computer_turn() {
		if piece := g_game.board[square]; piece.kind != .None && piece.side == g_game.turn {
			g_picked = square
		}
	}
}

// False if there is no such move.
move_try :: proc "contextless" (from, to: u8) -> bool {
	if g_game.outcome != .Playing || is_computer_turn() {
		return false
	}
	for m in g_game.legal.items[:g_game.legal.count] {
		if m.from == from && m.to == to {
			if m.promotes != .None {
				g_promotion, g_promotion_at = {from = from, to = to}, 0
			} else {
				move_play(m)
			}
			return true
		}
	}
	return false
}

// With no piece the pawn stays where it was.
promotion_end :: proc "contextless" (kind: Kind) {
	m := g_promotion
	m.promotes = kind
	g_promotion, g_picked = {}, NOWHERE
	if kind != .None {
		move_play(m)
	}
}

move_play :: proc "contextless" (m: Move) {
	game_play(&g_game, m)
	game_changed()
}

// Whatever the user was about to do was for the position before.
game_changed :: proc "contextless" () {
	g_changes += 1
	g_picked, g_is_dragging, g_promotion, g_asks = NOWHERE, false, {}, false
	g_list.top = len(g_game.played) // the list brings it back to its last row
}

key_take :: proc "contextless" (key: keys.Key) {
	if g_asks {
		#partial switch ui.dialog_key(key) {
		case .Yes: action_do(.New_Yes)
		case .No:  action_do(.New_No)
		}
		return
	}
	if g_promotion.from != g_promotion.to {
		switch key {
		case 'q':                                        promotion_end(.Queen)
		case 'r':                                        promotion_end(.Rook)
		case 'b':                                        promotion_end(.Bishop)
		case 'n':                                        promotion_end(.Knight)
		case keys.UP, keys.LEFT, 'k', 'h':               g_promotion_at = (g_promotion_at + 3) % 4
		case keys.DOWN, keys.RIGHT, keys.TAB, 'j', 'l':  g_promotion_at = (g_promotion_at + 1) % 4
		case keys.ENTER, ' ':                            promotion_end(PROMOTIONS[g_promotion_at])
		case keys.ESCAPE:                                promotion_end(.None)
		}
		return
	}
	switch key {
	case keys.LEFT, 'h':     cursor_move(-1, 0)
	case keys.RIGHT, 'l':    cursor_move(1, 0)
	case keys.UP, 'k':       cursor_move(0, 1)
	case keys.DOWN, 'j':     cursor_move(0, -1)
	case keys.PAGE_UP:       ui.list_move(&g_list, -max(g_list.rows, 1))
	case keys.PAGE_DOWN:     ui.list_move(&g_list, max(g_list.rows, 1))
	case 'n':                action_do(.New)
	case 'u':                action_do(.Undo)
	case 'f':                action_do(.Flip)
	case 'm':                action_do(.Mode)
	case 'q':                action_do(.Quit)
	case keys.ENTER, ' ':
		if g_cursor == NOWHERE {
			cursor_move(0, 0)
		} else if g_cursor == g_picked {
			g_picked = NOWHERE
		} else {
			square_pick(g_cursor)
		}
	case keys.ESCAPE:
		if g_picked == NOWHERE {
			action_do(.Quit)
		}
		g_picked, g_is_dragging = NOWHERE, false
	}
}

// To the right and up as the board is seen. It begins at the king.
cursor_move :: proc "contextless" (right, up: int) {
	if g_cursor == NOWHERE {
		g_cursor = g_game.kings[g_game.turn]
		return
	}
	way := -1 if g_is_flipped else 1
	file, rank := int(g_cursor & 7) + right * way, int(g_cursor >> 4) + up * way
	g_cursor = u8(clamp(rank, 0, 7) << 4 | clamp(file, 0, 7))
}

action_do :: proc "contextless" (action: Action) {
	switch action {
	case .None:
	case .Quit:   ipc.exit()
	case .Flip:   g_is_flipped = !g_is_flipped
	case .New_No: g_asks = false
	case .New:
		if g_game.count > 0 && g_game.outcome == .Playing {
			g_asks, g_is_dragging = true, false
		} else {
			action_do(.New_Yes)
		}
	case .New_Yes:
		game_start(&g_game)
		g_think_us = 0
		game_changed()
	case .Undo:
		// Back to where the user can do something else, so the answer of the computer goes too.
		count := g_game.count - 1
		if g_mode != .Both && (count % 2 == 0) != (g_mode == .White) {
			count -= 1
		}
		if count >= 0 {
			for g_game.count > count {
				game_undo(&g_game)
			}
			game_changed()
		}
	case .Mode:
		g_mode = Mode((int(g_mode) + 1) % len(Mode))
		g_is_flipped = g_mode == .Black
		game_changed()
	}
}

// What is said of the game, and in which color
status_text :: proc "contextless" () -> (text: string, color: u32) {
	is_white := g_game.turn == .White
	switch g_game.outcome {
	case .Playing:
		switch {
		case is_computer_turn():  return "Thinking", theme.MUTED_HI
		case g_game.is_checked:   return "White is in check" if is_white else "Black is in check", theme.ERR
		}
		return "White to move" if is_white else "Black to move", theme.FG_HI
	case .Checkmate:     return "Checkmate, Black wins" if is_white else "Checkmate, White wins", theme.ACCENT
	case .Stalemate:     return "Draw by stalemate", theme.WARN
	case .Repetition:    return "Draw by repetition", theme.WARN
	case .Fifty_Moves:   return "Draw by 50-move rule", theme.WARN
	case .Dead_Position: return "Draw, no mate is left", theme.WARN
	}
	return
}
