/*
The computer's move: iterative deepening of a negamax with alpha-beta, and a bounded quiescence search at its end.
It knows neither the time nor a window: a callback is asked every few nodes if it should stop.
https://www.chessprogramming.org/Alpha-Beta
*/
package chess

import "lib:math"

DEPTH_MOST  :: 4 // our choice: moves of either side that are looked at in full
CHECKS_MOST :: 2 // our choice: and so many more that answer a check at the end
PLIES_MOST  :: 14 // our choice: with those that only take something. Nothing calls itself deeper than this
POLL_NODES  :: 256 // our choice: positions between two calls of the callback
MATE        :: 30_000
INFINITY    :: 32_000
OPENING     :: 16 // our choice: moves of either side in which the computer varies its play

Poll :: #type proc "contextless" (user_ptr: rawptr) -> (stop: bool)

Search :: struct {
	position:    Position,
	keys:        [100 + PLIES_MOST + 1]u64, // of the positions that could come back, the oldest first
	key_count:   int,
	killers:     [PLIES_MOST + 1][2]Move, // quiet moves that refuted something at this ply
	poll:        Poll,
	user_ptr:    rawptr,
	nodes:       int,
	is_stopped:  bool,
	depth:       int, // that was searched to the end
}

@(rodata)
VALUES := [Kind]i32{.None = 0, .Pawn = 100, .Knight = 315, .Bishop = 330, .Rook = 500, .Queen = 950, .King = 0}

// The best move found until it was told to stop, or a legal one if that was at once. The game must not be over.
search_run :: proc "contextless" (s: ^Search, g: ^Game, random: ^math.Random, poll: Poll, user_ptr: rawptr) -> (best: Move) {
	s^ = {position = g.position, poll = poll, user_ptr = user_ptr}
	for played in g.played[max(g.count - min(g.clock, 100), 0):g.count] {
		s.keys[s.key_count] = played.key
		s.key_count += 1
	}
	moves := g.legal
	scores, whims: [len(moves.items)]i32
	for m, i in moves.items[:moves.count] {
		scores[i] = move_order(s, m, 0)
		if g.count < OPENING {
			whims[i] = i32(math.random_int(random, 0, 12)) // hundredths of a pawn
		}
	}
	best = moves.items[0]
	for depth in 1 ..= DEPTH_MOST {
		alpha := i32(-INFINITY)
		best_now := 0
		for i in 0 ..< moves.count {
			move_pick(&moves, &scores, i, &whims)
			u := search_make(s, moves.items[i])
			score := -search(s, depth - 1, 1, -INFINITY, whims[i] - alpha) + whims[i]
			search_unmake(s, moves.items[i], u)
			if s.is_stopped {
				break
			}
			scores[i] = -INFINITY // among those that are done, only the order of the best one matters
			if score > alpha {
				alpha, best_now = score, i
				best = moves.items[i]
			}
		}
		if s.is_stopped {
			return
		}
		s.depth = depth
		if moves.count == 1 || abs(alpha) > MATE - 100 {
			return
		}
		for m, i in moves.items[:moves.count] {
			scores[i] = INFINITY if i == best_now else move_order(s, m, 0)
		}
	}
	return
}

// Remembers the position for repetitions.
search_make :: proc "contextless" (s: ^Search, m: Move) -> Undo {
	s.keys[s.key_count] = position_key(&s.position)
	s.key_count += 1
	return move_make(&s.position, m)
}

search_unmake :: proc "contextless" (s: ^Search, m: Move, u: Undo) {
	move_unmake(&s.position, m, u)
	s.key_count -= 1
}

is_stopping :: proc "contextless" (s: ^Search) -> bool {
	s.nodes += 1
	if s.nodes % POLL_NODES == 0 && !s.is_stopped {
		s.is_stopped = s.poll(s.user_ptr)
	}
	return s.is_stopped
}

is_repeated :: proc "contextless" (s: ^Search) -> bool {
	key := position_key(&s.position)
	for i := s.key_count - 4; i >= max(s.key_count - s.position.clock, 0); i -= 2 {
		if s.keys[i] == key {
			return true
		}
	}
	return false
}

// How good the position is for whose turn it is, exact if it lies between alpha and beta.
search :: proc "contextless" (s: ^Search, depth, ply: int, alpha, beta: i32) -> i32 {
	p := &s.position
	if is_stopping(s) || is_repeated(s) || is_dead(p) {
		return 0
	}
	is_checked, depth := is_check(p), depth
	if p.clock >= 100 && !is_checked {
		return 0
	}
	if depth == 0 {
		if !is_checked || ply >= DEPTH_MOST + CHECKS_MOST {
			return search_quiet(s, ply, alpha, beta)
		}
		depth = 1
	}
	moves: Moves = ---
	scores: [len(moves.items)]i32 = ---
	moves_list(p, &moves)
	for m, i in moves.items[:moves.count] {
		scores[i] = move_order(s, m, ply)
	}
	alpha, any_legal := alpha, false
	for i in 0 ..< moves.count {
		move_pick(&moves, &scores, i)
		m := moves.items[i]
		is_quiet := p.board[m.to].kind == .None && m.promotes == .None
		u := search_make(s, m)
		if is_attacked(p, int(p.kings[other(p.turn)]), p.turn) {
			search_unmake(s, m, u)
			continue
		}
		any_legal = true
		score := -search(s, depth - 1, ply + 1, -beta, -alpha)
		search_unmake(s, m, u)
		if s.is_stopped {
			return 0
		}
		alpha = max(alpha, score)
		if alpha >= beta {
			if is_quiet && s.killers[ply][0] != m {
				s.killers[ply] = {m, s.killers[ply][0]}
			}
			break
		}
	}
	if !any_legal {
		return i32(ply) - MATE if is_checked else 0 // the sooner the mate, the better
	}
	return alpha
}

// Goes on with what takes something until nothing hangs, as long as either side wants to.
search_quiet :: proc "contextless" (s: ^Search, ply: int, alpha, beta: i32) -> i32 {
	p := &s.position
	if is_stopping(s) {
		return 0
	}
	standing := evaluate(p)
	alpha := alpha
	alpha = max(alpha, standing)
	if alpha >= beta || ply >= PLIES_MOST {
		return alpha
	}
	moves: Moves = ---
	scores: [len(moves.items)]i32 = ---
	moves_list(p, &moves, true)
	for m, i in moves.items[:moves.count] {
		scores[i] = move_order(s, m, ply)
	}
	for i in 0 ..< moves.count {
		move_pick(&moves, &scores, i)
		m := moves.items[i]
		MARGIN :: 200 // our choice: what a better place can be worth
		if m.promotes == .None && standing + VALUES[p.board[m.to].kind] + MARGIN <= alpha {
			continue
		}
		u := move_make(p, m)
		if !is_attacked(p, int(p.kings[other(p.turn)]), p.turn) {
			alpha = max(alpha, -search_quiet(s, ply + 1, -beta, -alpha))
		}
		move_unmake(p, m, u)
		if alpha >= beta || s.is_stopped {
			break
		}
	}
	return alpha
}

// The likely best first: what takes much with little, then what refuted a sibling, then what goes to a better place.
move_order :: proc "contextless" (s: ^Search, m: Move, ply: int) -> i32 {
	p := &s.position
	piece, taken := p.board[m.from], p.board[m.to].kind
	if m.type == .En_Passant {
		taken = .Pawn
	}
	if taken != .None || m.promotes != .None {
		return 100_000 + 16 * (VALUES[taken] + VALUES[m.promotes]) - i32(piece.kind)
	}
	if ply > 0 && (m == s.killers[ply][0] || m == s.killers[ply][1]) {
		return 50_000
	}
	return place_value(piece.kind, piece.side, int(m.to), false) - place_value(piece.kind, piece.side, int(m.from), false)
}

// Brings the best of those from `at` on to `at`.
move_pick :: proc "contextless" (moves: ^Moves, scores: ^[256]i32, at: int, whims: ^[256]i32 = nil) {
	best := at
	for i in at + 1 ..< moves.count {
		if scores[i] > scores[best] {
			best = i
		}
	}
	moves.items[at], moves.items[best] = moves.items[best], moves.items[at]
	scores[at], scores[best] = scores[best], scores[at]
	if whims != nil {
		whims[at], whims[best] = whims[best], whims[at]
	}
}

// -- What a position is worth --

// In hundredths of a pawn, for whose turn it is. The places count by how many pieces are left.
evaluate :: proc "contextless" (p: ^Position) -> i32 {
	early, late, pieces: [Side]i32
	phase: i32 // 24 at the start
	pawns: [Side]i32
	bishops: [Side]i32
	for square in 0 ..< len(p.board) {
		piece := p.board[square]
		if piece.kind == .None {
			continue
		}
		value := VALUES[piece.kind]
		early[piece.side] += value + place_value(piece.kind, piece.side, square, false)
		late[piece.side] += value + place_value(piece.kind, piece.side, square, true)
		#partial switch piece.kind {
		case .Pawn:            pawns[piece.side] += 1
		case .Knight, .Bishop: phase += 1
		case .Rook:            phase += 2
		case .Queen:           phase += 4
		}
		bishops[piece.side] += 1 if piece.kind == .Bishop else 0
		pieces[piece.side] += value
	}
	us, them := p.turn, other(p.turn)
	phase = min(phase, 24)
	score := ((early[us] - early[them]) * phase + (late[us] - late[them]) * (24 - phase)) / 24
	score += 30 * (i32(bishops[us] >= 2) - i32(bishops[them] >= 2))
	if pieces[them] == 0 && pieces[us] > 100 * pawns[us] {
		score += king_hunt(p, us)
	} else if pieces[us] == 0 && pieces[them] > 100 * pawns[them] {
		score -= king_hunt(p, them)
	}
	return score
}

// A bare king is mated at the edge, with the other king near it.
king_hunt :: proc "contextless" (p: ^Position, winner: Side) -> i32 {
	hunter, hunted := int(p.kings[winner]), int(p.kings[other(winner)])
	file, rank := hunted & 7, hunted >> 4
	from_edge := min(file, 7 - file) + min(rank, 7 - rank)
	apart := abs(file - hunter & 7) + abs(rank - hunter >> 4)
	return i32(20 * (6 - from_edge) + 8 * (14 - apart))
}

place_value :: proc "contextless" (kind: Kind, side: Side, square: int, is_late: bool) -> i32 {
	rank := 7 - square >> 4 if side == .White else square >> 4
	at := rank * 8 + square & 7
	#partial switch kind {
	case .None: return 0
	case .Pawn: return i32(PAWN_LATE[at] if is_late else PLACES[.Pawn][at])
	case .King: return i32(KING_LATE[at] if is_late else PLACES[.King][at])
	}
	return i32(PLACES[kind][at])
}

// Our own numbers, by what each piece wants. As White sees the board: a8 is the first and h1 the last.
@(rodata)
PLACES := [Kind][64]i8 {
	.None = {},
	.Pawn = { // the center, and those before a castled king stay
		0, 0, 0, 0, 0, 0, 0, 0,
		60, 65, 65, 70, 70, 65, 65, 60,
		18, 24, 32, 40, 40, 32, 24, 18,
		6, 10, 14, 28, 28, 12, 8, 4,
		0, 2, 10, 26, 26, 4, 0, -2,
		2, 4, 4, 10, 10, -6, 4, 2,
		4, 8, 4, -18, -18, 12, 10, 4,
		0, 0, 0, 0, 0, 0, 0, 0,
	},
	.Knight = { // it sees more from the middle
		-55, -35, -22, -18, -18, -22, -35, -55,
		-32, -12, 4, 8, 8, 4, -12, -32,
		-18, 8, 20, 24, 24, 20, 8, -18,
		-14, 8, 22, 28, 28, 22, 8, -14,
		-16, 4, 18, 24, 24, 18, 4, -16,
		-22, 2, 14, 16, 16, 14, 2, -22,
		-34, -16, 0, 6, 6, 0, -16, -34,
		-55, -30, -26, -22, -22, -26, -30, -55,
	},
	.Bishop = { // long diagonals, and not at home
		-18, -10, -10, -8, -8, -10, -10, -18,
		-10, 2, 4, 4, 4, 4, 2, -10,
		-6, 6, 10, 12, 12, 10, 6, -6,
		-4, 10, 12, 18, 18, 12, 10, -4,
		-4, 6, 16, 18, 18, 16, 6, -4,
		-2, 12, 12, 12, 12, 12, 12, -2,
		-6, 16, 6, 8, 8, 6, 16, -6,
		-18, -10, -16, -12, -12, -16, -10, -18,
	},
	.Rook = { // the seventh rank and the middle files
		6, 8, 10, 12, 12, 10, 8, 6,
		14, 20, 22, 22, 22, 22, 20, 14,
		-4, 2, 4, 6, 6, 4, 2, -4,
		-6, 0, 2, 4, 4, 2, 0, -6,
		-8, 0, 2, 4, 4, 2, 0, -8,
		-8, 0, 2, 4, 4, 2, 0, -8,
		-10, 0, 2, 6, 6, 2, 0, -10,
		-4, -2, 6, 12, 12, 8, -4, -6,
	},
	.Queen = { // not out too early
		-16, -8, -4, 0, 0, -4, -8, -16,
		-8, -2, 4, 4, 4, 4, -2, -8,
		-4, 4, 8, 10, 10, 8, 4, -4,
		-2, 4, 8, 12, 12, 8, 4, -2,
		-2, 4, 8, 10, 10, 8, 4, -2,
		-4, 4, 4, 4, 4, 4, 2, -4,
		-8, 0, 4, 4, 4, 2, 0, -8,
		-14, -8, -4, 4, -2, -8, -10, -16,
	},
	.King = { // behind its pawns in a corner
		-70, -75, -80, -85, -85, -80, -75, -70,
		-60, -65, -70, -80, -80, -70, -65, -60,
		-50, -55, -65, -75, -75, -65, -55, -50,
		-40, -50, -60, -70, -70, -60, -50, -40,
		-30, -35, -45, -55, -55, -45, -35, -30,
		-12, -18, -28, -35, -35, -28, -18, -12,
		14, 12, -6, -18, -18, -8, 14, 16,
		20, 32, 12, -8, 0, -4, 36, 22,
	},
}

@(rodata)
PAWN_LATE := [64]i8 { // on to the last rank
	0, 0, 0, 0, 0, 0, 0, 0,
	110, 110, 105, 100, 100, 105, 110, 110,
	66, 66, 62, 58, 58, 62, 66, 66,
	36, 34, 30, 28, 28, 30, 34, 36,
	18, 16, 12, 12, 12, 12, 16, 18,
	8, 8, 6, 8, 8, 6, 8, 8,
	6, 6, 6, 4, 4, 6, 6, 6,
	0, 0, 0, 0, 0, 0, 0, 0,
}

@(rodata)
KING_LATE := [64]i8 { // to the middle
	-48, -32, -22, -16, -16, -22, -32, -48,
	-28, -10, 4, 10, 10, 4, -10, -28,
	-18, 6, 22, 28, 28, 22, 6, -18,
	-14, 10, 28, 36, 36, 28, 10, -14,
	-16, 6, 26, 34, 34, 26, 6, -16,
	-20, 0, 14, 22, 22, 14, 0, -20,
	-30, -12, 2, 8, 8, 2, -12, -30,
	-50, -34, -22, -18, -18, -22, -34, -50,
}
