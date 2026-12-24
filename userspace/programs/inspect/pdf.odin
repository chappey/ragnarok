package inspect

import "lib:fmt"

// The frame of a PDF file: its header, the tables or streams that say where the objects are, and its trailers, from the
// last one back. Section numbers are those of ISO 32000-1:2008.

@(private="file")
DICTIONARY_MOST :: SCAN_BYTES // our choice: a longer one is cut off
@(private="file")
ENTRY_BYTES :: 20 // 7.5.4

@(private="file")
Phase :: enum {
	Start,
	Section, // at `next_at` begins a cross-reference table or stream
	Table, // at `next_at` begins one more part of the last table, or its trailer
}

@(private="file")
g_start: int // of the header, from which all offsets count

// 7.2.2
@(private="file")
is_space :: proc "contextless" (c: u8) -> bool {
	return c == 0 || c == '\t' || c == '\n' || c == '\f' || c == '\r' || c == ' '
}

@(private="file")
is_regular :: proc "contextless" (c: u8) -> bool {
	switch c {
	case '(', ')', '<', '>', '[', ']', '{', '}', '/', '%': return false
	}
	return !is_space(c)
}

@(private="file")
is_digit :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
}

// The next token from `at` on, without comments; both are the end if there is none. A whole string is one, and so is a
// name with its slash. 7.2 and 7.3
@(private="file")
token_next :: proc "contextless" (b: []u8, at: int) -> (from, end: int) {
	from = at
	for from < len(b) && (is_space(b[from]) || b[from] == '%') {
		if b[from] == '%' { // 7.2.3
			for from < len(b) && b[from] != '\n' && b[from] != '\r' {
				from += 1
			}
			continue
		}
		from += 1
	}
	if from >= len(b) {
		return len(b), len(b)
	}
	end = from + 1
	switch b[from] {
	case '(': // 7.3.4.2
		for depth := 1; end < len(b) && depth > 0; end += 1 {
			switch b[end] {
			case '\\': end += 1
			case '(':  depth += 1
			case ')':  depth -= 1
			}
		}
	case '<', '>':
		if end < len(b) && b[end] == b[from] {
			end += 1
		} else if b[from] == '<' { // 7.3.4.3
			for end < len(b) && b[end] != '>' {
				end += 1
			}
			end += 1
		}
	case '[', ']', '{', '}', ')':
	case: // and '/', 7.3.5
		for end < len(b) && is_regular(b[end]) {
			end += 1
		}
	}
	return from, min(end, len(b))
}

// Behind the object at `at`: a token, or all up to the bracket that belongs to it
@(private="file")
object_skip :: proc "contextless" (b: []u8, at: int) -> (end: int) {
	end = at
	depth := 0
	for {
		from: int
		from, end = token_next(b, end)
		if from >= len(b) {
			return
		}
		switch string(b[from:end]) {
		case "<<", "[": depth += 1
		case ">>", "]": depth -= 1
		}
		if depth <= 0 {
			return
		}
	}
}

// The next key and its value in a dictionary, from behind its "<<" on. 7.3.7
@(private="file")
pair_next :: proc "contextless" (b: []u8, at: int) -> (key: string, value, end: int, ok: bool) {
	from, behind := token_next(b, at)
	if from >= len(b) || b[from] != '/' {
		return
	}
	key = string(b[from:behind])
	value, _ = token_next(b, behind)
	end = object_skip(b, behind)
	for { // a reference is three tokens: 7.3.10
		next, next_end := token_next(b, end)
		if next >= len(b) || !is_regular(b[next]) {
			break
		}
		end = next_end
	}
	return key, value, end, value < len(b)
}

@(private="file")
number_of :: proc "contextless" (b: []u8, from: int) -> (value: int, ok: bool) {
	if from >= len(b) || !is_digit(b[from]) {
		return
	}
	whole, _ := fmt.read_u64(string(b[from:min(len(b), from + 19)]))
	return int(min(whole, u64(max(int) / 4))), true
}

pdf_step :: proc "contextless" (index: u32) {
	n := node_get(index)
	switch Phase(n.extra) {
	case .Start:
		b := g_scan[:bytes_get(0, g_scan[:1024])]
		g_start = max(bytes_find(b, "%PDF-"), 0) // 7.5.2
		end := g_start
		for end < len(b) && b[end] != '\n' && b[end] != '\r' {
			end += 1
		}
		if g_start > 0 {
			node_add(index, "In front of the file", 0, g_start, .Size)
		}
		node_add(index, "Header", g_start, end - g_start, .Characters)

		TAIL :: 1024 // our choice: as far as other readers go back for the last line
		from := max(g_size - TAIL, 0)
		b = g_scan[:bytes_get(from, g_scan[:min(TAIL, g_size)])]
		last := -1
		for i := len(b) - 9; i >= 0 && last < 0; i -= 1 {
			last = i if string(b[i:][:9]) == "startxref" else -1
		}
		if last < 0 { // 7.5.5
			n.problem, n.state = .Cut_Off, .Done
			return
		}
		number, number_end := token_next(b, last + 9)
		place, ok := number_of(b, number)
		node := node_add(index, "startxref", from + last, number_end - last, .Characters)
		node.head, node.target = number - last, place_add(g_start, place) + 1 if ok else 0
		if mark := bytes_find(b[number_end:], "%%EOF"); mark >= 0 {
			node_add(index, "End of file", from + number_end + mark, 5, .Characters)
		}
		if !ok {
			n.problem, n.state = .Damaged, .Done
			return
		}
		n.next_at, n.extra = place_add(g_start, place), int(Phase.Section)
	case .Section:
		n.state = .Done
		b := g_scan[:bytes_get(n.next_at, g_scan[:DICTIONARY_MOST])]
		from, end := token_next(b, 0)
		for child := n.first; child != 0; child = node_get(child).next { // /Prev can lead around in a circle
			if node_get(child).at == n.next_at + from && node_get(child).name != "Header" {
				return
			}
		}
		switch {
		case string(b[from:end]) == "xref": // 7.5.4
			node_add(index, "Cross-reference table", n.next_at + from, end - from)
			n.next_at, n.extra, n.state = n.next_at + end, int(Phase.Table), .Reading
		case from < len(b) && is_digit(b[from]): // 7.5.8, an object: two numbers, `obj`, and a dictionary
			_, end = token_next(b, end)
			_, end = token_next(b, end)
			dictionary_add(index, "Cross-reference stream", b, n.next_at, from, end)
		case:
			node_add(index, "No cross-reference table", n.next_at, min(ENTRY_BYTES, max(g_size - n.next_at, 0)), .Characters).problem = .Damaged
		}
	case .Table:
		b := g_scan[:bytes_get(n.next_at, g_scan[:DICTIONARY_MOST])]
		from, end := token_next(b, 0)
		if string(b[from:end]) == "trailer" { // 7.5.5
			dictionary_add(index, "Trailer", b, n.next_at, from, end)
			return
		}
		first, first_ok := number_of(b, from)
		count_from, count_end := token_next(b, end)
		count, count_ok := number_of(b, count_from)
		if !first_ok || !count_ok {
			node_add(index, "No trailer", n.next_at, min(ENTRY_BYTES, max(g_size - n.next_at, 0)), .Characters).problem = .Damaged
			n.state = .Done
			return
		}
		entries, _ := token_next(b, count_end)
		size := place_add(entries - from, min(count, max(int) / 64) * ENTRY_BYTES)
		node := node_add(index, "Objects from", n.next_at + from, size, .Size, .Pdf_Entries)
		node.number, node.extra, node.head = first + 1, first, entries - from
		n.next_at += from + max(node.size, 1)
	}
}

// What begins at `from` in `b`, with its dictionary behind `end`, and where the one before it is.
@(private="file")
dictionary_add :: proc "contextless" (index: u32, name: string, b: []u8, base, from, end: int) {
	n := node_get(index)
	n.state = .Done
	open, inner := token_next(b, end)
	if string(b[open:inner]) != "<<" {
		node_add(index, name, base + from, end - from).problem = .Damaged
		return
	}
	behind := object_skip(b, end)
	node := node_add(index, name, base + from, behind - from, .Size, .Pdf_Dictionary)
	node.head = inner - from
	length := 0
	at := inner
	for {
		key, value, next, ok := pair_next(b, at)
		if !ok {
			break
		}
		at = next
		if number, number_ok := number_of(b, value); number_ok {
			switch key {
			case "/Prev": // 7.5.6
				n.next_at, n.extra, n.state = place_add(g_start, number), int(Phase.Section), .Reading
			case "/Length": length = number
			}
		}
	}
	if word, word_end := token_next(b, behind); name != "Trailer" && string(b[word:word_end]) == "stream" { // 7.3.8
		word_end += 1 if word_end < len(b) && b[word_end] == '\r' else 0
		word_end += 1 if word_end < len(b) && b[word_end] == '\n' else 0
		node_add(index, "Entries, packed", base + word_end, length, .Size)
	}
}

pdf_part_step :: proc "contextless" (index: u32) {
	n := node_get(index)
	#partial switch n.kind {
	case .Pdf_Entries:
		AT_ONCE :: 256
		for _ in 0 ..< AT_ONCE {
			at := n.at + n.head + n.next_at * ENTRY_BYTES
			if at + ENTRY_BYTES > n.at + n.size || is_full(index) {
				break
			}
			node := node_add(index, "Object", at, ENTRY_BYTES, .Pdf_Entry)
			node.number = n.extra + n.next_at + 1
			b: [ENTRY_BYTES]u8
			if bytes_get(at, b[:]) == len(b) && b[17] == 'n' {
				place, _ := number_of(b[:10], 0)
				node.target = place_add(g_start, place) + 1
			}
			n.next_at += 1
			if n.next_at % AT_ONCE == 0 {
				return
			}
		}
	case .Pdf_Dictionary:
		b := g_scan[:bytes_get(n.at, g_scan[:min(n.size, DICTIONARY_MOST)])]
		for at := n.head; !is_full(index); {
			key, value, end, ok := pair_next(b, at)
			if !ok {
				break
			}
			at = end
			key_at := int(uintptr(raw_data(key)) - uintptr(raw_data(b)))
			node := node_add(index, "", n.at + key_at, end - key_at, .Characters)
			node.head = value - key_at
			node.label_at, node.label_count = n.at + key_at, len(key)
			if number, number_ok := number_of(b, value); number_ok && (key == "/Prev" || key == "/XRefStm") {
				node.target = place_add(g_start, number) + 1
			}
		}
	}
	n.state = .Done
}

// Ten digits, five more, and `n` or `f`. 7.5.4
pdf_entry_write :: proc "contextless" (bytes: []u8, buffer: []u8) -> string {
	if len(bytes) < ENTRY_BYTES || (bytes[17] != 'n' && bytes[17] != 'f') {
		return "damaged"
	}
	place, _ := number_of(bytes[:10], 0)
	return fmt.bprintf(buffer, "at %i", place) if bytes[17] == 'n' else "free"
}
