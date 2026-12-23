// Klondike, with the mouse or the keys. The rules are in rules.odin, the look of a card in cards.odin. Services 36
package solitaire

import "lib:app"
import "lib:draw"
import "lib:ipc"
import "lib:keys"
import "lib:math"
import "lib:theme"
import "lib:ui"

DOUBLE_US  :: 400_000 // our choice: a second click within this time sends the card home
DRAG_LEAST :: 4 // pixels, our choice: a click moves the pointer by less
PARTY_US   :: 25_000 // our choice: between two pictures of the flying cards
PARTY_NEXT :: 9 // our choice: pictures from one card that takes off to the next

// A card on the table. An empty pile has index 0.
Spot :: struct {
	pile, index: int,
}

NOWHERE :: Spot{-1, -1}

Flyer :: struct {
	card:      Card,
	at, speed: [2]f32, // pixels, and pixels in one picture
}

g_table: Table
g_history: History
g_random: math.Random
g_ui: ui.Context
g_draw := 1 // cards that the stock deals, 1 or 3

g_chosen := NOWHERE // waits for a place to go to
g_cursor := Spot{STOCK, 0} // of the keys
g_cursor_on: bool // the keys were used last

g_pressed := NOWHERE // where the button went down, until it is up
g_pressed_at, g_pointer: [2]int
g_dragging: bool // the cards from g_pressed on hang on the pointer
g_clicked := NOWHERE // the last click, for a double one
g_clicked_us: u64

g_area: draw.Rect // of the table
g_left, g_gap: int // the first column, and what is between two

g_flyers: [CARDS]Flyer
g_launched: int // of them
g_party_step: int // pictures so far
g_party_us: u64 // when the next is due; 0: none is
g_banner: draw.Rect // no card flies over this

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "solitaire")
	g_random = {ipc.now_us()}
	game_begin()
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			seen := ui.event(&g_ui, event)
			#partial switch event.kind {
			case .Motion:
				g_pointer = {int(event.x), int(event.y)}
				stale |= seen && !is_won(&g_table) || pointer_drag()
			case .Button:
				if event.code == 1 {
					g_pointer = {int(event.x), int(event.y)}
					pointer_press(event.down)
					view_draw() // before a second click can replace this one
				}
			case .Blur: g_pressed, g_dragging, stale = NOWHERE, false, g_dragging
			}
			if key != 0 {
				key_take(key)
				stale = true
			}
		}
		if g_party_us != 0 || is_won(&g_table) {
			if stale {
				view_draw()
			}
			party_draw()
		} else if stale || idle { // nothing to read may mean another size
			view_draw()
		}
		app.wait(g_party_us)
	}
}

// -- What the user does --

game_begin :: proc "contextless" () {
	table_deal(&g_table, &g_random)
	g_history.count = 0
	table_changed()
}

table_changed :: proc "contextless" () {
	g_chosen, g_clicked, g_pressed, g_dragging = NOWHERE, NOWHERE, NOWHERE, false
	g_party_us = 0
	if is_won(&g_table) {
		g_launched, g_party_step, g_party_us = 0, 0, ipc.now_us()
	}
}

// Keeps how it was before a move, if it was one.
move_done :: proc "contextless" (before: ^Table, moved: bool) -> bool {
	if moved {
		history_add(&g_history, before)
		table_changed()
	}
	return moved
}

key_take :: proc "contextless" (key: keys.Key) {
	before := g_table
	g_pressed, g_dragging = NOWHERE, false
	switch key {
	case 'q', keys.ESCAPE: ipc.exit()
	case 'r':              game_begin()
	case 'd':              g_draw = 4 - g_draw
	case 'a':              move_done(&before, all_send_home(&g_table))
	case ' ':              move_done(&before, stock_deal(&g_table, g_draw))
	case 'u', keys.CONTROL | 'z':
		if history_undo(&g_history, &g_table) {
			table_changed()
		}
	case keys.ENTER, 'f', 'h', 'j', 'k', 'l', keys.LEFT, keys.DOWN, keys.UP, keys.RIGHT:
		if is_won(&g_table) {
			if key == keys.ENTER {
				game_begin()
			}
		} else if !g_cursor_on {
			g_cursor_on = true // the first key only shows it
		} else {
			cursor_key(key)
		}
	}
}

cursor_key :: proc "contextless" (key: keys.Key) {
	before := g_table
	at := &g_cursor
	place := column_of(at.pile)
	switch key {
	case keys.ENTER: spot_click(at^)
	case 'f':        move_done(&before, card_send_home(&g_table, at.pile))
	case 'h', keys.LEFT:
		if at.pile != STOCK && at.pile != COLUMNS {
			at^ = top_of(at.pile - 1)
		}
	case 'l', keys.RIGHT:
		if at.pile != COLUMNS - 1 && at.pile != PILES - 1 {
			at^ = top_of(at.pile + 1)
		}
	case 'k', keys.UP:
		if at.pile >= COLUMNS && at.index > g_table.piles[at.pile].hidden {
			at.index -= 1
		} else if at.pile >= COLUMNS {
			at^ = top_of(place if place < 2 else max(place - 1, WASTE))
		}
	case 'j', keys.DOWN:
		if at.pile < COLUMNS {
			at^ = top_of(COLUMNS + place)
		} else {
			at.index += 1 // cursor_settle keeps it on a card
		}
	}
}

// Deals, chooses, or moves what is chosen to there.
spot_click :: proc "contextless" (spot: Spot) {
	before := g_table
	chosen := g_chosen
	g_chosen = NOWHERE
	if spot.pile == STOCK {
		move_done(&before, stock_deal(&g_table, g_draw))
	} else if spot == chosen {
		return
	} else if chosen == NOWHERE || !move_done(&before, cards_move(&g_table, chosen.pile, chosen.index, spot.pile)) {
		if can_take(&g_table, spot.pile, spot.index) {
			g_chosen = spot
		}
	}
}

pointer_press :: proc "contextless" (down: bool) {
	if is_won(&g_table) {
		return // only the buttons are left
	}
	if down {
		g_cursor_on = false
		g_pressed, g_pressed_at = spot_at(g_pointer), g_pointer
		return
	}
	spot, dragged := g_pressed, g_dragging
	g_pressed, g_dragging = NOWHERE, false
	before := g_table
	if dragged {
		to := drop_target(spot)
		g_chosen = NOWHERE
		move_done(&before, to >= 0 && cards_move(&g_table, spot.pile, spot.index, to))
		return
	}
	if spot == NOWHERE || spot_at(g_pointer) != spot {
		g_chosen = NOWHERE
		return
	}
	now := ipc.now_us()
	again := spot == g_clicked && now - g_clicked_us < DOUBLE_US
	g_clicked, g_clicked_us = spot, now
	on_top := spot.index == g_table.piles[spot.pile].count - 1
	if again && on_top && move_done(&before, card_send_home(&g_table, spot.pile)) {
		return
	}
	spot_click(spot)
}

// True if there is something new to draw.
pointer_drag :: proc "contextless" () -> bool {
	if g_pressed == NOWHERE {
		return false
	}
	way := g_pointer - g_pressed_at
	if !g_dragging && max(abs(way.x), abs(way.y)) >= DRAG_LEAST {
		g_dragging = can_take(&g_table, g_pressed.pile, g_pressed.index)
	}
	return g_dragging
}

// Of the piles that would take the cards, the one that they cover most of, or -1.
drop_target :: proc "contextless" (spot: Spot) -> int {
	card := spot_rect(spot)
	card.x += g_pointer.x - g_pressed_at.x
	card.y += g_pointer.y - g_pressed_at.y
	best, most := -1, 0
	for pile in FOUNDATIONS ..< PILES {
		if !can_move(&g_table, spot.pile, spot.index, pile) {
			continue
		}
		r := spot_rect(top_of(pile))
		if pile >= COLUMNS {
			r.h = max(g_area.y + g_area.h - r.y, r.h) // also below the last card
		}
		common := draw.intersect(r, card)
		if common.w * common.h > most {
			best, most = pile, common.w * common.h
		}
	}
	return best
}

// -- Where things are --

top_of :: proc "contextless" (pile: int) -> Spot {
	return {pile, max(g_table.piles[pile].count - 1, 0)}
}

// Of the seven columns, the one that a pile stands in or above.
column_of :: proc "contextless" (pile: int) -> int {
	return pile - COLUMNS if pile >= COLUMNS else pile + 1 if pile >= FOUNDATIONS else pile
}

table_layout :: proc "contextless" (area: draw.Rect) {
	g_area = area
	w := min(area.w * 10 / 76, area.h / 7) // so that a card takes a fifth of the height
	face_resize(max(w, 12))
	g_gap = clamp((area.w - 7 * g_face.w) / 6, 0, g_face.w / 4)
	g_left = area.x + max(area.w - 7 * g_face.w - 6 * g_gap, 0) / 2
}

// How far a card in a column is above the next one. Those face down give way first.
column_steps :: proc "contextless" (pile: ^Pile) -> (down, up: int) {
	down, up = max(g_face.h / 12, 3), g_face.strip
	room := max(g_area.h - 2 * g_face.h - row_gap(), 0)
	ups := max(pile.count - pile.hidden - 1, 0)
	if pile.hidden > 0 {
		down = clamp((room - ups * up) / pile.hidden, min(2, down), down)
	}
	if ups > 0 {
		up = clamp((room - pile.hidden * down) / ups, 1, up)
	}
	return
}

// Between the upper row and the columns
row_gap :: proc "contextless" () -> int {
	return max(g_face.h / 8, theme.GAP_IN)
}

// How many cards of the waste lie side by side
waste_seen :: proc "contextless" () -> int {
	return clamp(g_table.piles[WASTE].count, 1, g_draw)
}

spot_rect :: proc "contextless" (spot: Spot) -> draw.Rect {
	pile := &g_table.piles[spot.pile]
	r := draw.Rect{g_left + column_of(spot.pile) * (g_face.w + g_gap), g_area.y, g_face.w, g_face.h}
	if spot.pile == WASTE && pile.count > 0 {
		r.x += max(spot.index - pile.count + waste_seen(), 0) * g_face.w * 2 / 5
	} else if spot.pile >= COLUMNS {
		down, up := column_steps(pile)
		r.y += g_face.h + row_gap() + min(spot.index, pile.hidden) * down + max(spot.index - pile.hidden, 0) * up
	}
	return r
}

// The card at a point, or the empty pile.
spot_at :: proc "contextless" (p: [2]int) -> Spot {
	for &pile, number in g_table.piles {
		first := 0 if number >= COLUMNS else pile.count - 1 // of the others only the last one can be used
		for index := max(pile.count - 1, 0); index >= max(first, 0); index -= 1 {
			if draw.contains(spot_rect({number, index}), p) {
				return {number, index}
			}
		}
	}
	return NOWHERE
}

// -- The picture --

view_draw :: proc "contextless" () {
	if !app.frame_begin(&g_ui) {
		return
	}
	area := draw.inset(g_ui.surface.clip, theme.PADDING)
	status := ui.status_bar(&g_ui, &area)
	table_layout(area)
	at := &g_cursor
	pile := &g_table.piles[at.pile]
	at.index = clamp(at.index, min(pile.hidden, max(pile.count - 1, 0)), max(pile.count - 1, 0))
	if at.pile < COLUMNS {
		at^ = top_of(at.pile)
	}
	key := status_draw(status)
	for number in 0 ..< PILES {
		pile_draw(g_ui.surface, number)
	}
	if g_dragging {
		way := g_pointer - g_pressed_at
		for index in g_pressed.index ..< g_table.piles[g_pressed.pile].count {
			r := spot_rect({g_pressed.pile, index})
			card := g_table.piles[g_pressed.pile].cards[index]
			card_draw(g_ui.surface, r.x + way.x, r.y + way.y, card, true, r.h, theme.ACCENT, 2)
		}
	}
	if is_won(&g_table) && banner_draw(area) {
		key = 'r'
	}
	app.frame_end(&g_ui)
	if key != 0 {
		key_take(key)
		view_draw()
	}
}

pile_draw :: proc "contextless" (to: draw.Surface, number: int) {
	pile := &g_table.piles[number]
	count := g_pressed.index if g_dragging && g_pressed.pile == number else pile.count
	first := 0
	switch {
	case number == STOCK: first = count - 1
	case number == WASTE: first = min(count, pile.count - waste_seen()) - 1 // one more may be under the first
	case number < COLUMNS:
		if is_won(&g_table) { // the others are in the air
			count = RANKS - (g_launched + COLUMNS - 1 - number) / 4
		}
		first = count - 1
	}
	is_cursor := g_cursor_on && g_cursor.pile == number
	if count <= 0 {
		text := "" if number >= COLUMNS || number == WASTE else "A"
		if number == STOCK {
			text = "O" if g_table.piles[WASTE].count > 0 else "" // it can be turned over again
		}
		r := spot_rect({number, 0})
		slot_draw(to, r.x, r.y, theme.WARN if is_cursor else theme.BORDER, text)
		return
	}
	for index in max(first, 0) ..< count {
		r := spot_rect({number, index})
		seen := r.h
		if number >= COLUMNS && index + 1 < count {
			seen = spot_rect({number, index + 1}).y - r.y + g_face.radius
		}
		edge, thick := EDGE, 1
		if is_cursor && index >= g_cursor.index {
			edge, thick = theme.WARN, 3
		} else if g_chosen.pile == number && index >= g_chosen.index {
			edge, thick = theme.ACCENT, 3
		}
		card_draw(to, r.x, r.y, pile.cards[index], number != STOCK && index >= pile.hidden, seen, edge, thick)
	}
}

// Returns the key that a button stands for, if one was clicked.
status_draw :: proc "contextless" (area: draw.Rect) -> (key: keys.Key) {
	Button :: struct {
		text: string,
		key:  keys.Key,
	}
	buttons := [?]Button{{"New", 'r'}, {"Undo", 'u'}, {"Draw 1" if g_draw == 1 else "Draw 3", 'd'}, {"All home", 'a'}}
	area := area
	moves: ui.Phrase
	ui.phrase_number(&moves, u64(g_table.moves))
	ui.phrase_add(&moves, " move" if g_table.moves == 1 else " moves")
	ui.label_next(&g_ui, &area, ui.phrase_text(&moves), theme.MUTED_HI)
	for b in buttons {
		width := ui.columns(&g_ui, len(b.text) + 2)
		if area.w < width {
			break
		}
		if ui.button(&g_ui, draw.split_right(&area, width), b.text) {
			key = b.key
		}
	}
	return
}

// -- After the last card: they all jump off, and each leaves its trail --

banner_draw :: proc "contextless" (area: draw.Rect) -> (again: bool) {
	text: ui.Phrase
	ui.phrase_add(&text, "You won in ")
	ui.phrase_number(&text, u64(g_table.moves))
	ui.phrase_add(&text, " moves")
	line := ui.line_height(&g_ui)
	w, h := min(ui.columns(&g_ui, 28), area.w), 3 * line + 2 * theme.PADDING
	g_banner = {area.x + (area.w - w) / 2, area.y + (area.h - h) / 2, w, h}
	inside := ui.panel(&g_ui, g_banner, theme.SURFACE, theme.BORDER_HI)
	ui.label(&g_ui, draw.split_top(&inside, line), ui.phrase_text(&text), theme.FG_HI, .Center)
	button := draw.split_bottom(&inside, line + theme.GAP_IN)
	w = min(ui.columns(&g_ui, 12), button.w)
	return ui.button(&g_ui, {button.x + (button.w - w) / 2, button.y, w, button.h}, "New game", true)
}

// Draws right into the window, over what is there already.
party_draw :: proc "contextless" () {
	new, ok := app.picture_begin()
	if !ok {
		return
	}
	if new {
		view_draw()
		app.picture_show(0, app.g_target.height)
	}
	now := ipc.now_us()
	if g_party_us == 0 || now < g_party_us {
		return
	}
	g_party_us = now + PARTY_US
	top, end := app.g_target.height, 0
	if g_party_step % PARTY_NEXT == 0 && g_launched < CARDS {
		flyer_launch()
		top, end = g_area.y, g_area.y + g_face.h
	}
	g_party_step += 1
	flying := g_launched < CARDS
	for &f in g_flyers[:g_launched] {
		if f.card == 0 {
			continue
		}
		flying = true
		f.speed.y += f32(g_face.h) * 0.02
		f.at += f.speed
		if floor := f32(g_area.y + g_area.h - g_face.h); f.at.y > floor {
			f.at.y, f.speed.y = floor, -f.speed.y * 0.8
		}
		x, y := int(f.at.x), int(f.at.y)
		if x + g_face.w < 0 || x > app.g_target.width {
			f.card = 0
			continue
		}
		table_put(x, y, f.card)
		top, end = min(top, max(y, 0)), max(end, y + g_face.h)
	}
	app.picture_show(top, min(end, app.g_target.height))
	if !flying {
		g_party_us = 0
	}
}

flyer_launch :: proc "contextless" () {
	pile := FOUNDATIONS + g_launched % 4
	r := spot_rect({pile, 0})
	speed := math.random_float(&g_random, 0.04, 0.13) * f32(g_face.w)
	g_flyers[g_launched] = {
		card  = g_table.piles[pile].cards[RANKS - 1 - g_launched / 4],
		at    = {f32(r.x), f32(r.y)},
		speed = {-speed if math.random_chance(&g_random, 0.7) else speed, -math.random_float(&g_random, 0, 0.1) * f32(r.h)},
	}
	g_launched += 1
	pile_draw(app.g_target, pile)
}

// A card anywhere but on the banner and the line below the table
table_put :: proc "contextless" (x, y: int, card: Card) {
	b, width := g_banner, app.g_target.width
	bottom := g_area.y + g_area.h
	parts := [4]draw.Rect{
		{0, 0, width, b.y}, {0, b.y + b.h, width, bottom - b.y - b.h},
		{0, b.y, b.x, b.h}, {b.x + b.w, b.y, width - b.x - b.w, b.h},
	}
	for part in parts {
		card_draw(draw.clipped(app.g_target, part), x, y, card, true, g_face.h)
	}
}
