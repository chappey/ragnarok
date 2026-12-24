/*
The rules: positions, the legal moves in them, and what ends a game. Nothing here knows of a window. After the
FIDE Laws of Chess of 1 January 2023, https://handbook.fide.com/chapter/E012023, cited by article.
*/
package chess

import "base:intrinsics"
import "lib:math"

Side :: enum u8 {
	White,
	Black,
}

Kind :: enum u8 {
	None,
	Pawn,
	Knight,
	Bishop,
	Rook,
	Queen,
	King,
}

Piece :: struct {
	kind: Kind,
	side: Side,
}

// Who may still castle, and to which end
Right :: enum u8 {
	White_Short,
	White_Long,
	Black_Short,
	Black_Long,
}
Rights :: bit_set[Right;u8]

// Squares are rank * 16 + file, so that a step over any edge of the board sets a bit of OUTSIDE.
OUTSIDE :: 0x88
NOWHERE :: 0xFF

Position :: struct {
	board:  [128]Piece,
	kings:  [Side]u8, // their squares
	turn:   Side,
	rights: Rights,
	passed: u8, // the square a pawn has passed over, if one can legally be taken there now, or NOWHERE
	clock:  int, // moves of either side since a pawn was moved or something was taken
	hash:   u64, // of the pieces alone
	// The same pieces once more, so that nobody has to look at all squares: a bit for each, a1 the lowest and h8 the
	// highest, and what they are worth together
	bits:   [Side][Kind]u64,
	worth:  [Side]Worth,
}

Move_Type :: enum u8 {
	Normal,
	Double, // a pawn, two squares
	En_Passant,
	Castling,
}

Move :: struct {
	from, to: u8,
	promotes: Kind,
	type:     Move_Type,
}

// What a move destroys
Undo :: struct {
	taken:  Piece,
	rights: Rights,
	passed: u8,
	clock:  int,
	hash:   u64,
}

Moves :: struct {
	items: [256]Move, // no position has more than 218 legal ones
	count: int,
}

@(rodata)
KNIGHT_STEPS := [8]int{-33, -31, -18, -14, 14, 18, 31, 33}
@(rodata)
LINE_STEPS := [8]int{-16, -1, 1, 16, -17, -15, 15, 17} // of the rook, then of the bishop
@(rodata)
BACK_RANK := [8]Kind{.Rook, .Knight, .Bishop, .Queen, .King, .Bishop, .Knight, .Rook}

other :: proc "contextless" (side: Side) -> Side {
	return .Black if side == .White else .White
}

position_start :: proc "contextless" (p: ^Position) {
	p^ = {rights = ~{}, passed = NOWHERE}
	for kind, file in BACK_RANK {
		square_set(p, file, {kind, .White})
		square_set(p, 0x10 + file, {.Pawn, .White})
		square_set(p, 0x60 + file, {.Pawn, .Black})
		square_set(p, 0x70 + file, {kind, .Black})
	}
}

square_set :: proc "contextless" (p: ^Position, square: int, piece: Piece) {
	bit := u64(1) << bit_of(square)
	if old := p.board[square]; old.kind != .None {
		p.hash ~= piece_hash(old, square)
		p.bits[old.side][old.kind] ~= bit
		p.bits[old.side][.None] ~= bit
		p.worth[old.side] -= piece_worth(old, square)
	}
	if piece.kind != .None {
		p.hash ~= piece_hash(piece, square)
		p.bits[piece.side][piece.kind] ~= bit
		p.bits[piece.side][.None] ~= bit // all of that side
		p.worth[piece.side] += piece_worth(piece, square)
	}
	p.board[square] = piece
	if piece.kind == .King {
		p.kings[piece.side] = u8(square)
	}
}

bit_of :: proc "contextless" (square: int) -> uint {
	return uint(square + square & 7) >> 1
}

// Takes the lowest square out of the set.
square_next :: proc "contextless" (bits: ^u64) -> (square: int, ok: bool) {
	if bits^ == 0 {
		return
	}
	at := int(intrinsics.count_trailing_zeros(bits^))
	bits^ &= bits^ - 1
	return at + at & ~int(7), true
}

hash_of :: proc "contextless" (number: u64) -> u64 {
	r := math.Random{number}
	return math.random_next(&r)
}

piece_hash :: proc "contextless" (piece: Piece, square: int) -> u64 {
	return hash_of(u64(piece.kind) << 8 | u64(piece.side) << 7 | u64(square))
}

// The same for two positions that are the same by 9.2.3: the same moves are possible too.
position_key :: proc "contextless" (p: ^Position) -> u64 {
	return p.hash ~ hash_of(1 << 32 | u64(p.turn) << 16 | u64(transmute(u8)p.rights) << 8 | u64(p.passed))
}

is_attacked :: proc "contextless" (p: ^Position, square: int, by: Side) -> bool {
	forward := 16 if by == .White else -16
	for side in ([2]int{-1, 1}) {
		if from := square - forward + side; from & OUTSIDE == 0 && p.board[from] == {.Pawn, by} {
			return true
		}
	}
	for step in KNIGHT_STEPS {
		if from := square + step; from & OUTSIDE == 0 && p.board[from] == {.Knight, by} {
			return true
		}
	}
	for step, i in LINE_STEPS {
		slider := Kind.Rook if i < 4 else .Bishop
		for from := square + step; from & OUTSIDE == 0; from += step {
			piece := p.board[from]
			if piece.kind == .None {
				continue
			}
			if piece.side == by && (piece.kind == slider || piece.kind == .Queen || piece.kind == .King && from == square + step) {
				return true
			}
			break
		}
	}
	return false
}

// Whose turn it is has to answer a check.
is_check :: proc "contextless" (p: ^Position) -> bool {
	return is_attacked(p, int(p.kings[p.turn]), other(p.turn))
}

move_add :: proc "contextless" (list: ^Moves, from, to: int, promotes := Kind.None, type := Move_Type.Normal) {
	if list.count < len(list.items) {
		list.items[list.count] = {u8(from), u8(to), promotes, type}
		list.count += 1
	}
}

// All moves that the pieces can make, if the king could be left in check. With `loud`, only those that take
// something or make a queen.
moves_list :: proc "contextless" (p: ^Position, list: ^Moves, loud := false) {
	list.count = 0
	left := p.bits[p.turn][.None]
	for from in square_next(&left) {
		piece := p.board[from]
		switch piece.kind {
		case .None:
		case .Pawn: pawn_moves_list(p, list, from, loud)
		case .Knight:
			for step in KNIGHT_STEPS {
				line_moves_list(p, list, from, step, false, loud)
			}
		case .Bishop, .Rook, .Queen, .King:
			for step, i in LINE_STEPS {
				if piece.kind != .Rook && i >= 4 || piece.kind != .Bishop && i < 4 {
					line_moves_list(p, list, from, step, piece.kind != .King, loud)
				}
			}
		}
	}
	if !loud {
		castling_list(p, list)
	}
}

line_moves_list :: proc "contextless" (p: ^Position, list: ^Moves, from, step: int, slides, loud: bool) {
	for to := from + step; to & OUTSIDE == 0; to += step {
		there := p.board[to]
		if there.kind == .None && !loud || there.kind != .None && there.side != p.turn {
			move_add(list, from, to)
		}
		if there.kind != .None || !slides {
			return
		}
	}
}

// 3.7
pawn_moves_list :: proc "contextless" (p: ^Position, list: ^Moves, from: int, loud: bool) {
	add :: proc "contextless" (list: ^Moves, from, to: int, loud: bool) {
		if rank := to >> 4; rank != 0 && rank != 7 {
			move_add(list, from, to)
			return
		}
		for kind := Kind.Queen; kind >= .Knight; kind -= Kind(1) {
			move_add(list, from, to, kind)
			if loud {
				return
			}
		}
	}
	forward := 16 if p.turn == .White else -16
	to := from + forward // never outside: on the last rank it is no pawn any more
	if p.board[to].kind == .None {
		if rank := to >> 4; !loud || rank == 0 || rank == 7 {
			add(list, from, to, loud)
		}
		if !loud && from >> 4 == (1 if p.turn == .White else 6) && p.board[to + forward].kind == .None {
			move_add(list, from, to + forward, type = .Double)
		}
	}
	for side in ([2]int{-1, 1}) {
		at := to + side
		if at & OUTSIDE != 0 {
			continue
		}
		if there := p.board[at]; there.kind != .None && there.side != p.turn {
			add(list, from, at, loud)
		} else if at == int(p.passed) {
			move_add(list, from, at, type = .En_Passant)
		}
	}
}

// 3.8.2: not out of a check, nor over an attacked square. Whether the last one is attacked is seen as for any move.
castling_list :: proc "contextless" (p: ^Position, list: ^Moves) {
	short, long := Right.White_Short, Right.White_Long
	if p.turn == .Black {
		short, long = .Black_Short, .Black_Long
	}
	king, enemy := int(p.kings[p.turn]), other(p.turn)
	if p.rights & {short, long} == {} || is_attacked(p, king, enemy) {
		return
	}
	is_free :: proc "contextless" (p: ^Position, square: int) -> bool {
		return p.board[square].kind == .None
	}
	if short in p.rights && is_free(p, king + 1) && is_free(p, king + 2) && !is_attacked(p, king + 1, enemy) {
		move_add(list, king, king + 2, type = .Castling)
	}
	if long in p.rights && is_free(p, king - 1) && is_free(p, king - 2) && is_free(p, king - 3) && !is_attacked(p, king - 1, enemy) {
		move_add(list, king, king - 2, type = .Castling)
	}
}

// The rights that are lost once something leaves this square or comes to it
rights_of :: proc "contextless" (square: u8) -> Rights {
	switch square {
	case 0x00: return {.White_Long}
	case 0x04: return {.White_Long, .White_Short}
	case 0x07: return {.White_Short}
	case 0x70: return {.Black_Long}
	case 0x74: return {.Black_Long, .Black_Short}
	case 0x77: return {.Black_Short}
	}
	return {}
}

// Where the rook goes when the king castles to this square
rook_move :: proc "contextless" (king_to: int) -> (from, to: int) {
	if king_to & 7 == 6 {
		return king_to + 1, king_to - 1
	}
	return king_to - 2, king_to + 1
}

move_make :: proc "contextless" (p: ^Position, m: Move) -> (u: Undo) {
	from, to, side := int(m.from), int(m.to), p.turn
	piece := p.board[from]
	u = {p.board[to], p.rights, p.passed, p.clock, p.hash}
	square_set(p, from, {})
	square_set(p, to, {m.promotes, side} if m.promotes != .None else piece)
	forward := 16 if side == .White else -16
	#partial switch m.type {
	case .En_Passant:
		u.taken = p.board[to - forward]
		square_set(p, to - forward, {})
	case .Castling:
		rook_from, rook_to := rook_move(to)
		square_set(p, rook_from, {})
		square_set(p, rook_to, {.Rook, side})
	}
	p.rights -= rights_of(m.from) + rights_of(m.to)
	p.clock = 0 if piece.kind == .Pawn || u.taken.kind != .None else p.clock + 1
	p.turn = other(side)
	p.passed = u8(to - forward) if m.type == .Double && can_take_passing(p, to) else NOWHERE
	return
}

move_unmake :: proc "contextless" (p: ^Position, m: Move, u: Undo) {
	from, to, side := int(m.from), int(m.to), other(p.turn)
	p.turn = side
	square_set(p, from, {.Pawn, side} if m.promotes != .None else p.board[to])
	square_set(p, to, u.taken if m.type != .En_Passant else {})
	#partial switch m.type {
	case .En_Passant: square_set(p, to - (16 if side == .White else -16), u.taken)
	case .Castling:
		rook_from, rook_to := rook_move(to)
		square_set(p, rook_to, {})
		square_set(p, rook_from, {.Rook, side})
	}
	p.rights, p.passed, p.clock, p.hash = u.rights, u.passed, u.clock, u.hash
}

// True if the pawn that just went two squares can legally be taken in passing. Two positions are only the same if
// this is (9.2.3), so a king that would be left in check counts.
can_take_passing :: proc "contextless" (p: ^Position, square: int) -> (can: bool) {
	passed := square - 16 if p.turn == .Black else square + 16
	pawn := p.board[square]
	for side in ([2]int{-1, 1}) {
		from := square + side
		if from & OUTSIDE != 0 || p.board[from] != {.Pawn, p.turn} {
			continue
		}
		p.board[passed], p.board[from], p.board[square] = p.board[from], {}, {}
		can |= !is_check(p)
		p.board[from], p.board[square], p.board[passed] = p.board[passed], pawn, {}
	}
	return
}

legal_list :: proc "contextless" (p: ^Position, list: ^Moves) {
	moves_list(p, list)
	kept := 0
	for m in list.items[:list.count] {
		u := move_make(p, m)
		if !is_attacked(p, int(p.kings[other(p.turn)]), p.turn) {
			list.items[kept] = m
			kept += 1
		}
		move_unmake(p, m, u)
	}
	list.count = kept
}

// 5.2.2, as far as the pieces alone tell: a king with one knight, or any with bishops that are all on one color
is_dead :: proc "contextless" (p: ^Position) -> bool {
	white, black := &p.bits[.White], &p.bits[.Black]
	if white[.Pawn] | white[.Rook] | white[.Queen] | black[.Pawn] | black[.Rook] | black[.Queen] != 0 {
		return false
	}
	LIGHT :: 0x55AA55AA55AA55AA
	knights, bishops := white[.Knight] | black[.Knight], white[.Bishop] | black[.Bishop]
	if knights == 0 {
		return bishops & LIGHT == 0 || bishops & ~u64(LIGHT) == 0
	}
	return bishops == 0 && knights & (knights - 1) == 0
}

// -- A game --

// The 50-move rule bounds a game: at most 30 pieces are taken and 16 pawns make 6 moves each, and no more than 100
// moves lie before, between and after those.
MOVES_MOST :: (30 + 16 * 6 + 1) * 100

Outcome :: enum u8 {
	Playing,
	Checkmate, // whose turn it is has lost
	Stalemate,
	Repetition, // 9.2: three times the same position. A draw at once here, not only when claimed
	Fifty_Moves, // 9.3, in the same way
	Dead_Position,
}

Played :: struct {
	move:       Move,
	undo:       Undo,
	key:        u64, // of the position before it
	text:       [7]u8,
	text_count: u8,
}

Game :: struct {
	using position: Position,
	played:         [MOVES_MOST]Played,
	count:          int,
	legal:          Moves, // in this position
	is_checked:     bool,
	outcome:        Outcome,
}

game_start :: proc "contextless" (g: ^Game) {
	position_start(&g.position)
	g.count = 0
	game_settle(g)
}

// The move has to be one of g.legal.
game_play :: proc "contextless" (g: ^Game, m: Move) {
	if g.outcome != .Playing || g.count == len(g.played) {
		return
	}
	played := &g.played[g.count]
	played^ = {move = m, key = position_key(&g.position)}
	count := move_text(g, m, &played.text)
	played.undo = move_make(&g.position, m)
	g.count += 1
	game_settle(g)
	if g.is_checked {
		played.text[count] = '#' if g.outcome == .Checkmate else '+'
		count += 1
	}
	played.text_count = u8(count)
}

game_undo :: proc "contextless" (g: ^Game) {
	if g.count > 0 {
		g.count -= 1
		move_unmake(&g.position, g.played[g.count].move, g.played[g.count].undo)
		game_settle(g)
	}
}

game_settle :: proc "contextless" (g: ^Game) {
	legal_list(&g.position, &g.legal)
	g.is_checked = is_check(&g.position)
	key, times := position_key(&g.position), 1
	for i := g.count - 4; i >= g.count - g.clock && i >= 0; i -= 2 { // nothing older can come back
		times += 1 if g.played[i].key == key else 0
	}
	switch {
	case g.legal.count == 0:   g.outcome = .Checkmate if g.is_checked else .Stalemate
	case is_dead(&g.position): g.outcome = .Dead_Position
	case times >= 3:           g.outcome = .Repetition
	case g.clock >= 100:       g.outcome = .Fifty_Moves
	case:                      g.outcome = .Playing
	}
}

@(rodata)
LETTERS := [Kind]u8{.None = ' ', .Pawn = 'P', .Knight = 'N', .Bishop = 'B', .Rook = 'R', .Queen = 'Q', .King = 'K'}

// The move as people write it, without the mark of a check: Portable Game Notation, 8.2.3,
// https://www.saremba.de/chessgml/standards/pgn/pgn-complete.htm
move_text :: proc "contextless" (g: ^Game, m: Move, text: ^[7]u8) -> (count: int) {
	put :: proc "contextless" (text: ^[7]u8, count: ^int, letters: ..u8) {
		for letter in letters {
			text[count^] = letter
			count^ += 1
		}
	}
	if m.type == .Castling {
		return copy(text[:], "O-O" if m.to & 7 == 6 else "O-O-O")
	}
	kind := g.board[m.from].kind
	file, rank := 'a' + m.from & 7, '1' + m.from >> 4
	takes := g.board[m.to].kind != .None || m.type == .En_Passant
	if kind == .Pawn {
		if takes {
			put(text, &count, file)
		}
	} else {
		put(text, &count, LETTERS[kind])
		// Another one that could go there: the file tells them apart, or else the rank, or both do
		rival, same_file, same_rank: bool
		for l in g.legal.items[:g.legal.count] {
			if l.to == m.to && l.from != m.from && g.board[l.from].kind == kind {
				rival = true
				same_file |= l.from & 7 == m.from & 7
				same_rank |= l.from >> 4 == m.from >> 4
			}
		}
		if rival && (!same_file || same_rank) {
			put(text, &count, file)
		}
		if same_file {
			put(text, &count, rank)
		}
	}
	if takes {
		put(text, &count, 'x')
	}
	put(text, &count, 'a' + m.to & 7, '1' + m.to >> 4)
	if m.promotes != .None {
		put(text, &count, '=', LETTERS[m.promotes])
	}
	return
}
