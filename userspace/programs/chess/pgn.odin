// The game as text that other chess programs can read: Portable Game Notation in its export format, cited by section.
// https://www.saremba.de/chessgml/standards/pgn/pgn-complete.htm
package chess

LINE_MOST :: 79 // 8.2.1

Pgn :: struct {
	into:   []u8,
	count:  int,
	column: int,
	is_full: bool,
}

// `white` and `black` are the names of the players, and `date` is as in 8.1.1.3. Not ok if there is no room for all.
pgn_write :: proc "contextless" (g: ^Game, into: []u8, white, black, date: string) -> (text: string, ok: bool) {
	p := Pgn{into = into}
	result := result_text(g)
	// 8.1.1: these seven, and in this order
	for tag in ([7][2]string{{"Event", "?"}, {"Site", "?"}, {"Date", date}, {"Round", "-"}, {"White", white}, {"Black", black}, {"Result", result}}) {
		pgn_put(&p, "[", tag[0], " \"", tag[1], "\"]\n")
	}
	pgn_put(&p, "\n")
	for &played, i in g.played[:g.count] {
		if i % 2 == 0 {
			digits: [6]u8
			at := len(digits) - 1
			digits[at] = '.'
			for number := i / 2 + 1; number > 0; number /= 10 {
				at -= 1
				digits[at] = u8('0' + number % 10)
			}
			token_put(&p, string(digits[at:]))
		}
		token_put(&p, string(played.text[:played.text_count]))
	}
	token_put(&p, result)
	pgn_put(&p, "\n")
	return string(into[:p.count]), !p.is_full
}

// 8.1.1.7. A draw ends the game here at once, so there is always one of these.
result_text :: proc "contextless" (g: ^Game) -> string {
	switch g.outcome {
	case .Playing:   return "*"
	case .Checkmate: return "0-1" if g.turn == .White else "1-0"
	case .Stalemate, .Repetition, .Fifty_Moves, .Dead_Position:
	}
	return "1/2-1/2"
}

@(private="file")
pgn_put :: proc "contextless" (p: ^Pgn, parts: ..string) {
	for part in parts {
		p.is_full |= len(part) > len(p.into) - p.count
		p.count += copy(p.into[p.count:], part)
	}
}

@(private="file")
token_put :: proc "contextless" (p: ^Pgn, token: string) {
	if p.column > 0 {
		is_long := p.column + 1 + len(token) > LINE_MOST
		pgn_put(p, "\n" if is_long else " ")
		p.column = 0 if is_long else p.column + 1
	}
	pgn_put(p, token)
	p.column += len(token)
}
