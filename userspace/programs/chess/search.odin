/*
The computer's move: iterative deepening of a principal variation search, with a table of positions, and a quiescence
search at its end. It knows neither the time nor a window: a callback is asked every few nodes if it should stop.
https://www.chessprogramming.org/Principal_Variation_Search
*/
package chess

import "lib:math"

PLIES_MOST :: 48 // our choice. Nothing calls itself deeper than this
POLL_NODES :: 512 // our choice: positions between two calls of the callback
MATE       :: 30_000
MATE_NEAR  :: MATE - 1000 // a score beyond this is a mate
INFINITY   :: 32_000
OPENING    :: 16 // our choice: moves of either side in which the computer varies its play
WHIM       :: 12 // our choice: by so much at most then, in hundredths of a pawn

// `is_between`: all moves were looked at to some depth, and the next one would take longer than that did
Poll :: #type proc "contextless" (user_ptr: rawptr, is_between: bool) -> (stop: bool)

// How well it is to play
Skill :: struct {
	depth: int, // moves of either side that are looked at in full, but at least the checks and what is taken go on
	whim:  int, // by how much it misjudges a move at most, in hundredths of a pawn
}

// What is known of a position, 16 bytes
Entry :: struct {
	key:   u64,
	move:  Move, // the best one, or a guess at it. It may be of another position with this key
	score: i16, // mates count from here on, and not from the start of the search
	depth: i8,
	age:   u8, // of the search it comes from << 2, and the Bound
}
#assert(size_of(Entry) == 16)

Bound :: enum u8 {
	None,
	Exact,
	Least, // it is worth that much or more
	Most,
}

BUCKET :: 4 // entries that a position can be in: one line of the cache

// The moves of one ply. They lie here, as the stack is small.
Ply :: struct {
	moves:   Moves,
	scores:  [256]i32,
	killers: [2]Move, // quiet moves that refuted something at this ply
}

Search :: struct {
	position:   Position,
	keys:       [100 + PLIES_MOST + 1]u64, // of the positions that could come back, the oldest first
	key_count:  int,
	plies:      [PLIES_MOST + 1]Ply,
	history:    [Side][Kind][128]i32, // how often a quiet move has refuted something anywhere
	table:      []Entry, // of the caller, a power of 2. It lasts from one search to the next; empty: there is none
	age:        u8,
	poll:       Poll,
	user_ptr:   rawptr,
	nodes:      int,
	is_stopped: bool,
	depth:      int, // that was searched to the end
	score:      i32,
}

@(rodata)
VALUES := [Kind]i32{.None = 0, .Pawn = 100, .Knight = 315, .Bishop = 330, .Rook = 500, .Queen = 950, .King = 0}

// The best move found until it was told to stop, or a legal one if that was at once. The game must not be over.
search_run :: proc "contextless" (s: ^Search, g: ^Game, random: ^math.Random, skill: Skill, poll: Poll, user_ptr: rawptr) -> (best: Move) {
	s.position, s.poll, s.user_ptr = g.position, poll, user_ptr
	s.key_count, s.nodes, s.is_stopped, s.depth, s.score = 0, 0, false, 0, 0
	s.age += 4 // the bits below are the Bound
	for &ply in s.plies {
		ply.killers = {}
	}
	for &kinds in s.history {
		for &squares in kinds {
			for &count in squares {
				count /= 8 // what was good a move ago is a guess for now
			}
		}
	}
	for played in g.played[max(g.count - min(g.clock, 100), 0):g.count] {
		s.keys[s.key_count] = played.key
		s.key_count += 1
	}
	list := &s.plies[0]
	list.moves = g.legal
	whims: [len(list.moves.items)]i32
	whim := max(skill.whim, WHIM if g.count < OPENING else 0)
	known: Move
	if entry := table_find(s, position_key(&s.position)); entry != nil {
		known = entry.move
	}
	for m, i in list.moves.items[:list.moves.count] {
		list.scores[i] = move_order(s, m, 0, known)
		whims[i] = i32(math.random_int(random, 0, whim + 1))
	}
	best = list.moves.items[0]
	for depth in 1 ..= clamp(skill.depth, 1, PLIES_MOST - 1) {
		alpha := i32(-INFINITY)
		best_now := 0
		for i in 0 ..< list.moves.count {
			move_pick(list, i, &whims)
			m := list.moves.items[i]
			is_quiet := move_is_quiet(&s.position, m)
			u := search_make(s, m)
			gives_check := is_check(&s.position)
			score, above := i32(0), alpha - whims[i]
			if i == 0 {
				score = -search(s, depth - 1, 1, -INFINITY, INFINITY, gives_check, true)
			} else {
				less := int(i >= 4 && depth >= 3 && is_quiet && !gives_check)
				score = -search(s, depth - 1 - less, 1, -above - 1, -above, gives_check, true)
				if score > above {
					score = -search(s, depth - 1, 1, -INFINITY, -above, gives_check, true)
				}
			}
			search_unmake(s, m, u)
			if s.is_stopped {
				return
			}
			score += whims[i]
			list.scores[i] = -INFINITY - i32(i) // among those that are done, the order stays as it was
			if score > alpha {
				alpha, best_now = score, i
				best = m
			}
		}
		s.depth, s.score = depth, alpha
		if skill.whim == 0 {
			table_put(s, position_key(&s.position), best, clamp(alpha, -MATE, MATE), depth, 0, .Exact)
		}
		if list.moves.count == 1 || abs(alpha) > MATE_NEAR || s.poll(s.user_ptr, true) {
			return
		}
		list.scores[best_now] = INFINITY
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
		s.is_stopped = s.poll(s.user_ptr, false)
	}
	return s.is_stopped
}

is_repeated :: proc "contextless" (s: ^Search, key: u64) -> bool {
	for i := s.key_count - 4; i >= max(s.key_count - s.position.clock, 0); i -= 2 {
		if s.keys[i] == key {
			return true
		}
	}
	return false
}

// -- The table --

table_bucket :: proc "contextless" (s: ^Search, key: u64) -> []Entry {
	return s.table[int(key & u64(len(s.table) - 1)) & ~int(BUCKET - 1):][:BUCKET]
}

table_find :: proc "contextless" (s: ^Search, key: u64) -> ^Entry {
	if len(s.table) >= BUCKET {
		for &entry in table_bucket(s, key) {
			if entry.key == key && Bound(entry.age & 3) != .None {
				return &entry
			}
		}
	}
	return nil
}

// Takes the place of the same position, or else of the one that is the oldest and was searched the least.
table_put :: proc "contextless" (s: ^Search, key: u64, move: Move, score: i32, depth, ply: int, bound: Bound) {
	if len(s.table) < BUCKET {
		return
	}
	bucket := table_bucket(s, key)
	to, least := &bucket[0], max(int)
	for &entry in bucket {
		if entry.key == key {
			to = &entry
			break
		}
		if worth := int(entry.depth) - 8 * int((s.age - entry.age & ~u8(3)) >> 2); worth < least {
			to, least = &entry, worth
		}
	}
	move := move
	if move == {} && to.key == key {
		move = to.move
	}
	score := score
	if abs(score) > MATE_NEAR {
		score += i32(ply) if score > 0 else -i32(ply)
	}
	to^ = {key, move, i16(score), i8(depth), s.age | u8(bound)}
}

table_score :: proc "contextless" (entry: ^Entry, ply: int) -> i32 {
	score := i32(entry.score)
	if abs(score) > MATE_NEAR {
		score -= i32(ply) if score > 0 else -i32(ply)
	}
	return score
}

// -- The search --

/*
How good the position is for whose turn it is, exact if it lies between alpha and beta. A window of 1 only asks whether
it is better than alpha, and then much can be left out:
- https://www.chessprogramming.org/Null_Move_Pruning: whoever is that good even without moving
- https://www.chessprogramming.org/Reverse_Futility_Pruning: or is by far, with little left to look at
- https://www.chessprogramming.org/Late_Move_Reductions: moves that are likely no good are looked at less deeply first
- https://www.chessprogramming.org/Futility_Pruning: quiet moves near the end that cannot make up for what is missing
*/
search :: proc "contextless" (s: ^Search, depth, ply: int, alpha, beta: i32, is_checked, can_pass: bool) -> i32 {
	p := &s.position
	key := position_key(p)
	if is_stopping(s) || is_repeated(s, key) || is_dead(p) {
		return 0
	}
	if p.clock >= 100 && !is_checked {
		return 0
	}
	alpha, beta, depth := alpha, beta, depth
	depth += int(is_checked)
	if depth <= 0 || ply >= PLIES_MOST {
		return search_quiet(s, ply, alpha, beta)
	}
	// No mate from here can be sooner than one that is known.
	alpha, beta = max(alpha, i32(ply) - MATE), min(beta, MATE - i32(ply) - 1)
	if alpha >= beta {
		return alpha
	}
	is_exact := beta - alpha > 1
	known: Move
	if entry := table_find(s, key); entry != nil {
		known = entry.move
		score := table_score(entry, ply)
		if !is_exact && int(entry.depth) >= depth && p.clock < 80 { // near 100 the same position is worth less
			switch Bound(entry.age & 3) {
			case .None:
			case .Exact: return score
			case .Least:
				if score >= beta {
					return score
				}
			case .Most:
				if score <= alpha {
					return score
				}
			}
		}
	}

	standing := evaluate(p) if !is_checked else -INFINITY
	if !is_exact && !is_checked && abs(beta) < MATE_NEAR {
		if depth <= 4 && standing - 90 * i32(depth) >= beta {
			return standing
		}
		own := &p.bits[p.turn]
		if can_pass && depth >= 3 && standing >= beta && own[.Knight] | own[.Bishop] | own[.Rook] | own[.Queen] != 0 {
			u := pass_make(s)
			score := -search(s, depth - 3 - depth / 4, ply + 1, -beta, -beta + 1, false, false)
			pass_unmake(s, u)
			if s.is_stopped {
				return 0
			}
			if score >= beta {
				return beta if score > MATE_NEAR else score
			}
		}
	}

	list := &s.plies[ply]
	moves_list(p, &list.moves)
	for m, i in list.moves.items[:list.moves.count] {
		list.scores[i] = move_order(s, m, ply, known)
	}
	best, best_move := i32(-INFINITY), Move{}
	bound := Bound.Most
	tried := 0
	for i in 0 ..< list.moves.count {
		move_pick(list, i)
		m := list.moves.items[i]
		is_quiet := move_is_quiet(p, m)
		u := search_make(s, m)
		if is_attacked(p, int(p.kings[other(p.turn)]), p.turn) {
			search_unmake(s, m, u)
			continue
		}
		gives_check := is_check(p)
		tried += 1
		if is_quiet && !is_exact && !is_checked && !gives_check && tried > 1 && best > -MATE_NEAR {
			if depth <= 3 && (standing + 120 * i32(depth) <= alpha || tried > 4 + 4 * depth * depth) {
				search_unmake(s, m, u)
				continue
			}
		}
		score: i32
		if tried == 1 {
			score = -search(s, depth - 1, ply + 1, -beta, -alpha, gives_check, true)
		} else {
			less := 0
			if depth >= 3 && tried > 3 && is_quiet && !is_checked && !gives_check {
				less = 1 + int(tried > 8) + depth / 6 - int(is_exact)
				less = clamp(less, 0, depth - 2)
			}
			score = -search(s, depth - 1 - less, ply + 1, -alpha - 1, -alpha, gives_check, true)
			if score > alpha && (less > 0 || score < beta) {
				score = -search(s, depth - 1, ply + 1, -beta, -alpha, gives_check, true)
			}
		}
		search_unmake(s, m, u)
		if s.is_stopped {
			return 0
		}
		if score > best {
			best = score
			if score > alpha {
				alpha, best_move, bound = score, m, .Exact
			}
		}
		if alpha >= beta {
			bound = .Least
			if is_quiet {
				quiet_praise(s, list, i, depth)
			}
			break
		}
	}
	if tried == 0 {
		return i32(ply) - MATE if is_checked else 0 // the sooner the mate, the better
	}
	table_put(s, key, best_move, best, depth, ply, bound)
	return best
}

// Lets the other side move twice. Nothing before that can be repeated.
pass_make :: proc "contextless" (s: ^Search) -> (u: Undo) {
	p := &s.position
	s.keys[s.key_count] = position_key(p)
	s.key_count += 1
	u = {passed = p.passed, clock = p.clock}
	p.turn, p.passed, p.clock = other(p.turn), NOWHERE, 0
	return
}

pass_unmake :: proc "contextless" (s: ^Search, u: Undo) {
	p := &s.position
	p.turn, p.passed, p.clock = other(p.turn), u.passed, u.clock
	s.key_count -= 1
}

// The quiet move at `at` has refuted the one before it, and those in front of it have not.
quiet_praise :: proc "contextless" (s: ^Search, list: ^Ply, at, depth: int) {
	HISTORY_MOST :: 16_000 // our choice: below what a killer counts
	p := &s.position
	m := list.moves.items[at]
	if list.killers[0] != m {
		list.killers = {m, list.killers[0]}
	}
	bonus := i32(min(depth * depth, 400))
	for tried, i in list.moves.items[:at + 1] {
		if move_is_quiet(p, tried) {
			count := &s.history[p.turn][p.board[tried.from].kind][tried.to]
			count^ += (bonus if i == at else -bonus) - count^ * bonus / HISTORY_MOST
		}
	}
}

// Goes on with what takes something until nothing hangs, as long as either side wants to.
search_quiet :: proc "contextless" (s: ^Search, ply: int, alpha, beta: i32) -> i32 {
	p := &s.position
	if is_stopping(s) {
		return 0
	}
	standing := evaluate(p)
	best, alpha := standing, alpha
	alpha = max(alpha, standing)
	if alpha >= beta || ply >= PLIES_MOST {
		return best
	}
	list := &s.plies[ply]
	moves_list(p, &list.moves, true)
	for m, i in list.moves.items[:list.moves.count] {
		list.scores[i] = move_order(s, m, ply, {})
	}
	for i in 0 ..< list.moves.count {
		move_pick(list, i)
		m := list.moves.items[i]
		if m.promotes == .None {
			MARGIN :: 180 // our choice: what a better place can be worth
			taken := VALUES[p.board[m.to].kind]
			if standing + taken + MARGIN <= alpha {
				continue
			}
			// A piece for less than itself, where it is taken back
			if taken + 50 < VALUES[p.board[m.from].kind] && is_attacked(p, int(m.to), other(p.turn)) {
				continue
			}
		}
		u := move_make(p, m)
		score := i32(-INFINITY)
		if !is_attacked(p, int(p.kings[other(p.turn)]), p.turn) {
			score = -search_quiet(s, ply + 1, -beta, -alpha)
		}
		move_unmake(p, m, u)
		best = max(best, score)
		alpha = max(alpha, score)
		if alpha >= beta || s.is_stopped {
			break
		}
	}
	return best
}

move_is_quiet :: proc "contextless" (p: ^Position, m: Move) -> bool {
	return p.board[m.to].kind == .None && m.promotes == .None && m.type != .En_Passant
}

// The likely best first: what the table knows, what takes much with little, then what refuted a sibling, then what did
// so elsewhere or goes to a better place.
move_order :: proc "contextless" (s: ^Search, m: Move, ply: int, known: Move) -> i32 {
	p := &s.position
	if m == known {
		return 1_000_000
	}
	piece, taken := p.board[m.from], p.board[m.to].kind
	if m.type == .En_Passant {
		taken = .Pawn
	}
	if taken != .None || m.promotes != .None {
		return 100_000 + 16 * (VALUES[taken] + VALUES[m.promotes]) - i32(piece.kind)
	}
	if ply > 0 && (m == s.plies[ply].killers[0] || m == s.plies[ply].killers[1]) {
		return 50_000
	}
	return s.history[piece.side][piece.kind][m.to] + place_value(piece.kind, piece.side, int(m.to), false) - place_value(piece.kind, piece.side, int(m.from), false)
}

// Brings the best of those from `at` on to `at`.
move_pick :: proc "contextless" (list: ^Ply, at: int, whims: ^[256]i32 = nil) {
	best := at
	for i in at + 1 ..< list.moves.count {
		if list.scores[i] > list.scores[best] {
			best = i
		}
	}
	items, scores := &list.moves.items, &list.scores
	items[at], items[best] = items[best], items[at]
	scores[at], scores[best] = scores[best], scores[at]
	if whims != nil {
		whims[at], whims[best] = whims[best], whims[at]
	}
}
