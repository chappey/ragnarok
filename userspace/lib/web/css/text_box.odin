#+vet !unused-procedures
package css

// The space above and below a text that is left out. https://drafts.csswg.org/css-inline-3/#leading-trim

// Reads <text-box-edge>: one word, or what the upper and the lower edge go by, as the one word that means both.
// https://drafts.csswg.org/css-inline-3/#text-edges
@(private)
text_edge_read :: proc "contextless" (pieces: []Piece) -> (word: Word, ok: bool) {
	for piece in pieces {
		if piece.comma || piece.slash || piece.d.kind != .Word && piece.d.word != .Text { // that is the name of a color too
			return
		}
	}
	if len(pieces) == 1 {
		word = pieces[0].d.word
		#partial switch word {
		case .Auto, .Text, .Ideographic, .Ideographic_Ink, .Cap, .Ex, .Alphabetic: return word, true
		}
		return
	}
	if len(pieces) != 2 {
		return
	}
	under := pieces[1].d.word
	at: int
	#partial switch under {
	case .Text:            at = 0
	case .Alphabetic:      at = 1
	case .Ideographic:     at = 2
	case .Ideographic_Ink: at = 3
	case: return
	}
	words: [4]Word // for each of those
	#partial switch pieces[0].d.word {
	case .Text: words = {.Text, .Alphabetic, .Text_Ideographic, .Text_Ideographic_Ink}
	case .Cap: words = {.Cap, .Cap_Alphabetic, .Cap_Ideographic, .Cap_Ideographic_Ink}
	case .Ex: words = {.Ex, .Ex_Alphabetic, .Ex_Ideographic, .Ex_Ideographic_Ink}
	case .Ideographic: words = {.Ideographic_Text, .Ideographic_Alphabetic, .Ideographic, .Ideographic_Ideographic_Ink}
	case .Ideographic_Ink: words = {.Ideographic_Ink_Text, .Ideographic_Ink_Alphabetic, .Ideographic_Ink_Ideographic, .Ideographic_Ink}
	case: return
	}
	return words[at], true
}

// normal | <'text-box-trim'> || <'text-box-edge'>: https://drafts.csswg.org/css-inline-3/#propdef-text-box
@(private)
text_box_read :: proc "contextless" (c: ^Sheets, pieces: []Piece) -> bool {
	rest := pieces
	trim, edge := Word.Trim_Both, Word.Auto
	if first := pieces[0].d; len(pieces) == 1 && first.kind == .Word && first.word == .Normal {
		trim, rest = .None, nil
	} else if last := len(pieces) - 1; first.kind == .Word && word_fits(.Text_Box_Trim, first.word) {
		trim, rest = first.word, pieces[1:]
	} else if pieces[last].d.kind == .Word && word_fits(.Text_Box_Trim, pieces[last].d.word) {
		if pieces[last].comma || pieces[last].slash {
			return false
		}
		trim, rest = pieces[last].d.word, pieces[:last]
	}
	if len(rest) > 0 {
		edge = text_edge_read(rest) or_return
	}
	put(c, of_word(.Text_Box_Trim), {kind = .Word, word = trim})
	put(c, of_word(.Text_Box_Edge), {kind = .Word, word = edge})
	return true
}

// Whether what is above (or below) the text in a box is left out: where its lines begin, or where they end
trims :: proc "contextless" (s: ^Style, at_end: bool) -> bool {
	word := s.word[.Text_Box_Trim]
	return word == .Trim_Both || word == (.Trim_End if at_end else .Trim_Start)
}

// How far the edges of a text are from its baseline, for a font that goes so far up and down from the alphabetic one.
// Our choice: no font here says what is for signs of East Asia, so those fill the square that the font is large.
// https://drafts.csswg.org/css-inline-3/#baseline-metrics
text_edges :: proc "contextless" (c: ^Sheets, s: ^Style, ascent, descent: f32) -> (over, under: f32) {
	over, under = ascent, descent
	word := s.word[.Text_Box_Edge]
	#partial switch word {
	case .Cap, .Cap_Alphabetic, .Cap_Ideographic, .Cap_Ideographic_Ink: over = letter_size(c, .Cap, s.family, s.own, s.size)
	case .Ex, .Ex_Alphabetic, .Ex_Ideographic, .Ex_Ideographic_Ink: over = letter_size(c, .Ex, s.family, s.own, s.size)
	case .Ideographic, .Ideographic_Ink, .Ideographic_Text, .Ideographic_Alphabetic, .Ideographic_Ideographic_Ink,
	     .Ideographic_Ink_Text, .Ideographic_Ink_Alphabetic, .Ideographic_Ink_Ideographic:
		over = (ascent - descent + letters_size(s)) / 2
	}
	#partial switch word {
	case .Alphabetic, .Cap_Alphabetic, .Ex_Alphabetic, .Ideographic_Alphabetic, .Ideographic_Ink_Alphabetic: under = 0
	case .Ideographic, .Ideographic_Ink, .Text_Ideographic, .Text_Ideographic_Ink, .Cap_Ideographic, .Cap_Ideographic_Ink,
	     .Ex_Ideographic, .Ex_Ideographic_Ink, .Ideographic_Ideographic_Ink, .Ideographic_Ink_Ideographic:
		under = (descent - ascent + letters_size(s)) / 2
	}
	return
}
