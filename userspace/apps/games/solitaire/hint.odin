package solitaire

// What a good player would do next, as far as the cards that lie open tell. It never looks at those face down in a
// column, but at the stock, as anybody can go through that.

Hint :: struct {
	kind: enum u8 {
		None, // nothing helps any more: the game may be lost
		Move, // the cards from `from` on to the pile `to`
		Deal, // something in the stock can be used
	},
	from: Spot,
	to:   int,
}

hint_find :: proc "contextless" (t: ^Table, most: int) -> Hint {
	// An ace or a two never helps in a column.
	if h := hint_home(t, 2); h.kind != .None {
		return h
	}
	// What turns a card over. The column with the most of them first
	best := Hint{}
	most_hidden := 0
	for pile in COLUMNS ..< PILES {
		hidden := t.piles[pile].hidden
		if hidden <= most_hidden {
			continue
		}
		if to := column_for(t, pile, hidden); to >= 0 {
			best, most_hidden = {.Move, {pile, hidden}, to}, hidden
		}
	}
	if best.kind != .None {
		return best
	}
	if h := hint_home(t, RANKS); h.kind != .None {
		return h
	}
	waste := &t.piles[WASTE]
	if to := column_for(t, WASTE, waste.count - 1); to >= 0 {
		return {.Move, {WASTE, waste.count - 1}, to}
	}
	// Empties a column if there is a king for it
	if king_waits(t) {
		for pile in COLUMNS ..< PILES {
			p := &t.piles[pile]
			if p.count == 0 || p.hidden > 0 || card_rank(p.cards[0]) == RANKS {
				continue
			}
			if to := column_for(t, pile, 0); to >= 0 {
				return {.Move, {pile, 0}, to}
			}
		}
	}
	if stock_helps(t, most) {
		return {kind = .Deal, from = {STOCK, max(t.piles[STOCK].count - 1, 0)}}
	}
	// Takes a run apart if the card below it can go home then
	for pile in COLUMNS ..< PILES {
		p := &t.piles[pile]
		for index in p.hidden + 1 ..< p.count {
			if to := column_for(t, pile, index); to >= 0 && home_for(t, p.cards[index - 1]) >= 0 {
				return {.Move, {pile, index}, to}
			}
		}
	}
	return {}
}

// The foundation that would take this card, or -1
home_for :: proc "contextless" (t: ^Table, card: Card) -> int {
	for to in FOUNDATIONS ..< COLUMNS {
		target := &t.piles[to]
		if target.count == 0 && card_rank(card) == 1 || target.count > 0 && target.count < RANKS && card == target.cards[target.count - 1] + 1 {
			return to
		}
	}
	return -1
}

// The pile whose top card can go home, and where that is
home_find :: proc "contextless" (t: ^Table) -> (from, to: int, ok: bool) {
	h := hint_home(t, RANKS)
	return h.from.pile, h.to, h.kind != .None
}

@(private="file")
hint_home :: proc "contextless" (t: ^Table, rank_most: int) -> Hint {
	for pile in WASTE ..< PILES {
		p := &t.piles[pile]
		if is_foundation(pile) || p.count == 0 || card_rank(p.cards[p.count - 1]) > rank_most {
			continue
		}
		if to := home_for(t, p.cards[p.count - 1]); to >= 0 {
			return {.Move, {pile, p.count - 1}, to}
		}
	}
	return {}
}

// The column that would take the cards from there on, or -1. A king that is the lowest of its column stays there.
@(private="file")
column_for :: proc "contextless" (t: ^Table, pile, index: int) -> int {
	if index < 0 || index >= t.piles[pile].count || pile >= COLUMNS && index == 0 && card_rank(t.piles[pile].cards[0]) == RANKS {
		return -1
	}
	for to in COLUMNS ..< PILES {
		if can_move(t, pile, index, to) {
			return to
		}
	}
	return -1
}

@(private="file")
king_waits :: proc "contextless" (t: ^Table) -> bool {
	for pile in t.piles[COLUMNS:] {
		if pile.hidden > 0 && card_rank(pile.cards[pile.hidden]) == RANKS {
			return true
		}
	}
	waste := &t.piles[WASTE]
	return waste.count > 0 && card_rank(waste.cards[waste.count - 1]) == RANKS
}

// Goes through the stock and the waste once with a copy of the table.
@(private="file")
stock_helps :: proc "contextless" (t: ^Table, most: int) -> bool {
	copy_of := t^
	for _ in 0 ..< 2 * len(Pile{}.cards) + 2 { // from here to the end, and once more from the start
		if !stock_deal(&copy_of, most) {
			return false
		}
		waste := &copy_of.piles[WASTE]
		if waste.count > 0 && (home_for(&copy_of, waste.cards[waste.count - 1]) >= 0 || column_for(&copy_of, WASTE, waste.count - 1) >= 0) {
			return true
		}
	}
	return false
}

// From here on every game is won, since the lowest card that is left lies on top of its column, or can be dealt.
is_solved :: proc "contextless" (t: ^Table, most: int) -> bool {
	for pile in t.piles[COLUMNS:] {
		if pile.hidden > 0 {
			return false
		}
	}
	return most == 1 || t.piles[STOCK].count + t.piles[WASTE].count <= 1
}
