#+vet !unused-procedures
/*
Tables as text: cells between commas, rows between line ends. https://www.rfc-editor.org/rfc/rfc4180.html#section-2, but
the separator can be another byte, a line may end without a CR, and rows can differ in length. Nothing is copied: a cell
points into the text. Services 98.4
*/
package csv

// Later: lines that are comments (Go encoding/csv.Reader.Comment). When: somebody has such a file.

Error :: enum u8 {
	None,
	Quote_Open, // a quote that never ends
	Quote_Text, // text between a closing quote and the next cell
}

Reader :: struct {
	text:      string,
	separator: u8,
	at:        int,
	line:      int, // from 1. After an error, that of the open quote or of the text behind one
	error:     Error,
	in_row:    bool, // the text goes on behind a separator, even if with nothing
}

Cell :: struct {
	text:      string, // as it is written, without the quotes around it. unquote_next takes the ones within apart
	is_quoted: bool,
	ends_row:  bool,
	has_cr:    bool, // the line ends with a CRLF
	line:      int, // on which it ends
}

reader :: proc "contextless" (text: string, separator: u8 = ',') -> Reader {
	return {text = text, separator = separator, line = 1}
}

// The next cell. Not ok at the end or after an error. An empty line is a row of one empty cell without quotes.
next :: proc "contextless" (r: ^Reader) -> (cell: Cell, ok: bool) {
	if r.error != .None || r.at >= len(r.text) && !r.in_row {
		return
	}
	if r.at < len(r.text) && r.text[r.at] == '"' {
		first := r.line
		r.at += 1
		start := r.at
		for {
			if r.at == len(r.text) {
				r.line, r.error = first, .Quote_Open
				return
			}
			c := r.text[r.at]
			r.at += 1
			if c == '\n' {
				r.line += 1
			}
			if c == '"' {
				if r.at == len(r.text) || r.text[r.at] != '"' {
					break
				}
				r.at += 1
			}
		}
		cell.text, cell.is_quoted = r.text[start:r.at - 1], true
	} else {
		start := r.at
		for r.at < len(r.text) && r.text[r.at] != r.separator && line_end(r.text, r.at) == 0 {
			r.at += 1
		}
		cell.text = r.text[start:r.at]
	}
	cell.line = r.line
	r.in_row = r.at < len(r.text) && r.text[r.at] == r.separator
	if r.in_row {
		r.at += 1
		return cell, true
	}
	cell.ends_row = true
	if r.at < len(r.text) {
		size := line_end(r.text, r.at)
		if size == 0 {
			r.error = .Quote_Text
			return {}, false
		}
		cell.has_cr = r.text[r.at] == '\r'
		r.at += size
		r.line += 1
	}
	return cell, true
}

// How many bytes the line end at this place has, or 0 if there is none. A CR counts before an LF, or as the last byte.
@(private)
line_end :: proc "contextless" (text: string, at: int) -> int {
	if text[at] == '\n' || text[at] == '\r' && at + 1 == len(text) {
		return 1
	}
	return 2 if text[at] == '\r' && text[at + 1] == '\n' else 0
}

// Iterates over the parts of a quoted cell, which together are its text: `at := 0`, then
// `for part in csv.unquote_next(cell.text, &at)`.
unquote_next :: proc "contextless" (text: string, at: ^int) -> (part: string, ok: bool) {
	if at^ >= len(text) {
		return
	}
	start := at^
	for at^ < len(text) && text[at^] != '"' {
		at^ += 1
	}
	if at^ == len(text) {
		return text[start:], true
	}
	part = text[start:at^ + 1]
	at^ += 2
	return part, true
}

// -- Writing --

// Whether a cell has to be in quotes. One that is empty and alone in its row does, or it would be an empty line.
needs_quotes :: proc "contextless" (text: string, separator: u8 = ',', is_alone := false) -> bool {
	for i in 0 ..< len(text) {
		if text[i] == separator || text[i] == '"' || text[i] == '\r' || text[i] == '\n' {
			return true
		}
	}
	return is_alone && text == ""
}

// The parts of a text as they stand between quotes, where each quote comes twice. Used like unquote_next.
quote_next :: proc "contextless" (text: string, at: ^int) -> (part: string, ok: bool) {
	if at^ >= len(text) {
		return
	}
	start := at^
	if text[start] == '"' {
		at^ += 1
		return `""`, true
	}
	for at^ < len(text) && text[at^] != '"' {
		at^ += 1
	}
	return text[start:at^], true
}