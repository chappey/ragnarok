// What a position is worth to the computer, in hundredths of a pawn.
package chess

import "base:intrinsics"

// Of the pieces of one side, by what they are and where they stand. It changes with each of them, so it is never
// added up anew.
Worth :: [Count]i32
Count :: enum u8 {
	Early, // what they are worth at the start of a game
	Late, // and when few are left
	Phase, // how many are left: 12 at the start
}

piece_worth :: proc "contextless" (piece: Piece, square: int) -> Worth {
	@(static, rodata) PHASES := [Kind]i32{.None = 0, .Pawn = 0, .Knight = 1, .Bishop = 1, .Rook = 2, .Queen = 4, .King = 0}
	value := VALUES[piece.kind]
	return {
		.Early = value + place_value(piece.kind, piece.side, square, false),
		.Late  = value + place_value(piece.kind, piece.side, square, true),
		.Phase = PHASES[piece.kind],
	}
}

// For whose turn it is
evaluate :: proc "contextless" (p: ^Position) -> i32 {
	TURN :: 10 // our choice: what it is worth to move next
	us, them := p.turn, other(p.turn)
	ours, theirs := p.worth[us], p.worth[them]
	ours_more, theirs_more := structure_worth(p, us), structure_worth(p, them)
	early := ours[.Early] - theirs[.Early] + ours_more[.Early] - theirs_more[.Early]
	late := ours[.Late] - theirs[.Late] + ours_more[.Late] - theirs_more[.Late]
	phase := min(ours[.Phase] + theirs[.Phase], 24)
	score := (early * phase + late * (24 - phase)) / 24
	if is_bare(p, them) && can_mate(p, us) {
		score += king_hunt(p, us)
	} else if is_bare(p, us) && can_mate(p, them) {
		score -= king_hunt(p, them)
	}
	return score + TURN
}

FILE_A :: u64(0x0101010101010101)

// What no piece tells alone: pawns by their neighbors, rooks by the pawns before them, two bishops, and the pawns that
// stand before the king.
structure_worth :: proc "contextless" (p: ^Position, side: Side) -> (w: Worth) {
	@(static, rodata) PASSED := [8]i32{0, 4, 8, 20, 38, 62, 90, 0} // our choice, by how far it has come
	own, enemy := p.bits[side][.Pawn], p.bits[other(side)][.Pawn]
	ahead_of :: proc "contextless" (side: Side, rank: uint) -> u64 {
		return ~u64(0) << (8 * rank) << 8 if side == .White else u64(1) << (8 * rank) - 1
	}
	left := own
	for square in square_next(&left) {
		file, rank := uint(square & 7), uint(square >> 4)
		column := FILE_A << file
		beside := (column & ~FILE_A) >> 1 | (column & ~(FILE_A << 7)) << 1
		ahead := ahead_of(side, rank)
		if own & beside == 0 {
			w[.Early] -= 10
			w[.Late] -= 14
		}
		if own & column & ahead != 0 {
			w[.Early] -= 8
			w[.Late] -= 18
		} else if enemy & (column | beside) & ahead == 0 {
			bonus := PASSED[rank if side == .White else 7 - rank]
			w[.Early] += bonus / 3
			w[.Late] += bonus
		}
	}
	left = p.bits[side][.Rook]
	for square in square_next(&left) {
		if column := FILE_A << uint(square & 7); own & column == 0 {
			w[.Early] += 22 if enemy & column == 0 else 11
			w[.Late] += 8
		}
	}
	if bishops := p.bits[side][.Bishop]; bishops & (bishops - 1) != 0 {
		w[.Early] += 28
		w[.Late] += 42
	}
	king := p.kings[side]
	file, rank := uint(king & 7), uint(king >> 4)
	if file != 3 && file != 4 && (rank if side == .White else 7 - rank) <= 1 {
		column := FILE_A << file
		before := column | (column & ~FILE_A) >> 1 | (column & ~(FILE_A << 7)) << 1
		before &= u64(0xFFFF) << (8 * (rank + 1 if side == .White else rank - 2)) // the next two ranks
		w[.Early] += 9 * i32(intrinsics.count_ones(own & before))
	}
	return
}

// Nothing but the king
is_bare :: proc "contextless" (p: ^Position, side: Side) -> bool {
	return p.bits[side][.None] == p.bits[side][.King]
}

can_mate :: proc "contextless" (p: ^Position, side: Side) -> bool {
	b := &p.bits[side]
	return b[.Queen] | b[.Rook] != 0 || b[.Bishop] & (b[.Bishop] - 1) != 0 && b[.Bishop] != 0 || b[.Bishop] != 0 && b[.Knight] != 0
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
