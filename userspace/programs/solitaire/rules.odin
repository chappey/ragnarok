package solitaire

import "lib:math"

// The rules of Klondike, and nothing of the window: what lies where, and what may go where.

RANKS :: 13
CARDS :: 4 * RANKS
UNDO_MOST :: 512 // our choice: a whole game is rarely 200 moves

Suit :: enum u8 {
	Spade,
	Heart,
	Club,
	Diamond,
}

// From 1 up, suit after suit, each from the ace to the king. 0 is no card.
Card :: distinct u8

// The piles of a table, by their number
STOCK       :: 0
WASTE       :: 1
FOUNDATIONS :: 2 // four
COLUMNS     :: 6 // seven
PILES       :: 13

Pile :: struct {
	cards:  [24]Card, // the lowest first; 0 above the last. No pile gets higher: a column has 6 + 13 at most
	count:  int,
	hidden: int, // so many of the lowest lie face down. Those of the stock all do
}

Table :: struct {
	piles: [PILES]Pile,
	moves: int,
}

// How the table was before each of the last moves. Whole tables, so nothing about a move has to be reversed.
History :: struct {
	tables: [UNDO_MOST]Table,
	next:   int,
	count:  int,
}

card_suit :: proc "contextless" (card: Card) -> Suit {
	return Suit((card - 1) / RANKS)
}

// 1 is the ace.
card_rank :: proc "contextless" (card: Card) -> int {
	return int(card - 1) % RANKS + 1
}

is_red :: proc "contextless" (card: Card) -> bool {
	return u8(card_suit(card)) & 1 != 0
}

is_foundation :: proc "contextless" (pile: int) -> bool {
	return pile >= FOUNDATIONS && pile < COLUMNS
}

table_deal :: proc "contextless" (t: ^Table, random: ^math.Random) {
	t^ = {}
	deck: [CARDS]Card
	for &card, i in deck {
		card = Card(i + 1)
	}
	math.random_shuffle(random, deck[:])
	rest := deck[:]
	for i in 0 ..< PILES - COLUMNS {
		column := &t.piles[COLUMNS + i]
		column.count, column.hidden = i + 1, i
		copy(column.cards[:], rest[:i + 1])
		rest = rest[i + 1:]
	}
	t.piles[STOCK].count = copy(t.piles[STOCK].cards[:], rest)
}

// If this card and all on top of it can be moved together.
can_take :: proc "contextless" (t: ^Table, pile, index: int) -> bool {
	from := &t.piles[pile]
	if pile == STOCK || index < from.hidden || index >= from.count {
		return false
	}
	if pile < COLUMNS {
		return index == from.count - 1
	}
	for i in index + 1 ..< from.count {
		if !follows(from.cards[i - 1], from.cards[i]) {
			return false
		}
	}
	return true
}

// In a column, `card` lies on one of the other color that is one higher.
follows :: proc "contextless" (below, card: Card) -> bool {
	return is_red(below) != is_red(card) && card_rank(below) == card_rank(card) + 1
}

// If the cards from `index` on can go to that pile. Between foundations there is nothing to gain.
can_move :: proc "contextless" (t: ^Table, pile, index, to: int) -> bool {
	if to < FOUNDATIONS || to == pile || !can_take(t, pile, index) {
		return false
	}
	from, target := &t.piles[pile], &t.piles[to]
	card, below := from.cards[index], Card(0)
	if target.count > 0 {
		below = target.cards[target.count - 1]
	}
	if is_foundation(to) {
		if is_foundation(pile) || index != from.count - 1 {
			return false
		}
		return card_rank(card) == 1 if below == 0 else card == below + 1 && card_suit(card) == card_suit(below)
	}
	return card_rank(card) == RANKS if below == 0 else follows(below, card)
}

// The card that comes to light in a column is turned over.
cards_move :: proc "contextless" (t: ^Table, pile, index, to: int) -> bool {
	if !can_move(t, pile, index, to) {
		return false
	}
	from, target := &t.piles[pile], &t.piles[to]
	for &card in from.cards[index:from.count] {
		target.cards[target.count] = card
		target.count += 1
		card = 0
	}
	from.count = index
	from.hidden = min(from.hidden, max(index - 1, 0))
	t.moves += 1
	return true
}

// Turns up to `most` cards of the stock over onto the waste, or all of the waste back if the stock is empty.
stock_deal :: proc "contextless" (t: ^Table, most: int) -> bool {
	from, to := &t.piles[STOCK], &t.piles[WASTE]
	count := min(from.count, most)
	if from.count == 0 {
		from, to = to, from
		count = from.count
	}
	for _ in 0 ..< count {
		from.count -= 1
		to.cards[to.count] = from.cards[from.count]
		from.cards[from.count] = 0
		to.count += 1
	}
	t.moves += 1 if count > 0 else 0
	return count > 0
}

// Sends the top card of a pile to its foundation.
card_send_home :: proc "contextless" (t: ^Table, pile: int) -> bool {
	for to in FOUNDATIONS ..< COLUMNS {
		cards_move(t, pile, t.piles[pile].count - 1, to) or_continue
		return true
	}
	return false
}

// Sends home whatever can go, also what that sets free.
all_send_home :: proc "contextless" (t: ^Table) -> (moved: bool) {
	for again := true; again; {
		again = false
		for pile in WASTE ..< PILES {
			if card_send_home(t, pile) {
				moved, again = true, true
			}
		}
	}
	return
}

is_won :: proc "contextless" (t: ^Table) -> bool {
	home := 0
	for pile in t.piles[FOUNDATIONS:COLUMNS] {
		home += pile.count
	}
	return home == CARDS
}

// Forgets the oldest if there is no room.
history_add :: proc "contextless" (h: ^History, before: ^Table) {
	h.tables[h.next] = before^
	h.next = (h.next + 1) % UNDO_MOST
	h.count = min(h.count + 1, UNDO_MOST)
}

history_undo :: proc "contextless" (h: ^History, t: ^Table) -> bool {
	if h.count == 0 {
		return false
	}
	h.next = (h.next + UNDO_MOST - 1) % UNDO_MOST
	h.count -= 1
	t^ = h.tables[h.next]
	return true
}
