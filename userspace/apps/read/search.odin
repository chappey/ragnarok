package read

import "lib:document/model"
import "lib:encoding/xml"
import "lib:ipc"
import "lib:text/regex"
import "lib:text/utf8"
import "lib:ui"

/*
The search, and what is selected. Counting all matches is in tally.odin. Pages are looked through one at a time between
two looks at the keys, as a long PDF takes a while. A match lies on one page, or in one paragraph of a book.
*/

SEARCH_US  :: u64(2_000_000) // our choice: in a book
MARKS_US   :: u64(30_000) // our choice: of a picture, for marking matches
MARK_REACH :: 1024 // our choice: bytes of a block around a line in which matches are looked for

// Between two letters: a page and a letter on it, or 0 and a byte of the text
Caret :: struct {
	unit, at: int,
}

g_pattern: regex.Pattern
g_machine: regex.Machine
g_pattern_number: u32 // each has its own
g_marking: bool // what the pattern matches is marked
g_found: Caret // the match that was gone to. The unit is -1 if there is none
g_found_end: int // behind it, in a text
g_found_index: int // of all matches on its page
g_seeking: struct { // in the pages
	is_on:   bool,
	forward: bool,
	page:    int,
	is_new:  bool, // `from` is still to be found: it is the first letter below `part`
	part:    f32, // of the page, as in Place
	from:    int, // the letter behind which it goes on, or before which
	left:    int, // pages
	more:    int, // times that it goes on from what it finds, for keys that came meanwhile
}
g_anchor, g_caret: Caret // what is selected is between them
g_selecting: bool // the button is down

// Without a capital letter in it, all letters are alike. False if that is no pattern.
search_begin :: proc "contextless" (from: Place) -> bool {
	text := ui.field_text(&g_field)
	g_marking, g_seeking.is_on = false, false
	g_found.unit = -1
	if text == "" {
		return false
	}
	exact, escaped := false, false
	for i in 0 ..< len(text) {
		exact ||= !escaped && text[i] >= 'A' && text[i] <= 'Z'
		escaped = !escaped && text[i] == '\\'
	}
	if error := regex.compile(&g_pattern, text, any_case = !exact); error != .None {
		g_message = regex.error_text(error)
		return false
	}
	g_pattern_number += 1
	g_marking = true
	tally_begin()
	search(true, from)
	return true
}

// Does what `/`, the words that we were started with, and Enter would do, once there is a text and a window for it. The
// number of a section is looked for from its heading on, as others may name it before that.
words_find :: proc "contextless" () {
	if g_words == "" || g_area.h <= 0 {
		return
	}
	d := document()
	start := Place{}
	if is_section(g_words) {
		start = section_find(d, g_words)
		g_field = {}
		for i in 0 ..< len(g_words) {
			ui.field_put(&g_field, `\.` if g_words[i] == '.' else g_words[i:i + 1])
		}
	} else {
		ui.field_set(&g_field, g_words)
	}
	g_words, g_note = "", ""
	height_set(0) // and not where it was left
	past_add({})
	search_begin(start)
}

// Whether it is a number such as 22 or 22.13
@(private = "file")
is_section :: proc "contextless" (words: string) -> bool {
	was_digit := false
	for i in 0 ..< len(words) {
		is_digit := words[i] >= '0' && words[i] <= '9'
		if !is_digit && (words[i] != '.' || !was_digit) {
			return false
		}
		was_digit = is_digit
	}
	return was_digit
}

// Where the section with a number begins: a heading or an entry of the contents, or else a text with it in strong letters
// at its start. Without one it is the start of the document.
section_find :: proc "contextless" (d: ^Document, number: string) -> Place {
	for e, i in d.outline[:d.outline_count] {
		if e.place.unit >= 0 && has_number(title_text(d, i), number) {
			return e.place
		}
	}
	b := &d.flow
	for block, i in b.blocks[:b.block_count if d.form == .Lines else 0] {
		if has_number(string(b.text[block.first:block.end]), number) {
			first := int(block.first)
			if span := model.span_find(b, first); span < b.span_count && int(b.spans[span].first) <= first && .Strong in b.spans[span].style {
				return {i, first, 0}
			}
		}
	}
	return {}
}

@(private = "file")
has_number :: proc "contextless" (text, number: string) -> bool {
	if !xml.begins(text, number) {
		return false
	}
	rest := text[len(number):]
	for len(rest) > 0 && rest[0] == '.' { // 2. is 2, and 2.1 is not
		rest = rest[1:]
	}
	return rest == "" || rest[0] < '0' || rest[0] > '9'
}

// Goes to the next match behind the last one, if that is in sight, or else from the top of the window. Then on from
// the other end.
search :: proc "contextless" (forward: bool, start: Place) {
	if !g_marking {
		g_message = "There is nothing to look for: / begins a search"
		return
	}
	d := document()
	if d.form == .Lines {
		lines_search(d, forward, start)
		return
	}
	p := &d.paged
	if g_seeking.is_on && g_seeking.forward == forward {
		g_seeking.more += 1
		return
	}
	page, from, is_new := start.unit, -1, false
	if found_is_in_sight() {
		page, from = g_found.unit, g_found.at
	} else {
		is_new = true // reading the letters can take long, so not here
	}
	g_seeking = {true, forward, page, is_new, start.part, from, p.count + 1, 0}
}

// Looks through some pages. False if there is nothing to do.
search_step :: proc "contextless" () -> bool {
	if !g_seeking.is_on || document().form != .Pages {
		return false
	}
	for until := ipc.now_us() + SLICE_US; g_seeking.is_on && !g_letters_stopped && ipc.now_us() < until; {
		page_search()
	}
	return true
}

@(private = "file")
page_search :: proc "contextless" () {
	s, d := &g_seeking, document()
	if s.is_new {
		chars := page_chars(d, s.page)
		if g_letters_stopped {
			return
		}
		s.is_new = false
		for c, i in chars {
			if c.box.y0 >= s.part {
				s.from = i - 1
				break
			}
		}
	}
	matches, ok := page_matches(d, s.page)
	if !ok {
		return
	}
	chosen := -1
	for m, i in matches {
		if s.forward && m[0] > s.from {
			chosen = i
			break
		} else if !s.forward && m[0] < s.from {
			chosen = i
		}
	}
	if chosen >= 0 && s.more > 0 {
		s.more -= 1
		s.from, s.left = matches[chosen][0], d.paged.count + 1
		return
	}
	if chosen >= 0 {
		s.is_on = false
		g_found, g_found_index = {s.page, matches[chosen][0]}, chosen
		box, scale := page_chars(d, s.page)[g_found.at].box, d.paged.scales[s.page]
		pan_show(s.page, int(box.x0 * scale), int(box.x1 * scale))
		found_show()
		return
	}
	s.left -= 1
	if s.left <= 0 {
		s.is_on = false
		g_message = "Not found"
		return
	}
	s.page = (s.page + (1 if s.forward else d.paged.count - 1)) % d.paged.count
	s.from = -1 if s.forward else max(int)
}

// Where the match is that was gone to, in pixels from the start of the document. It asks lib:document/pdf for the letters.
found_height :: proc "contextless" () -> (y, high: int, ok: bool) {
	d := document()
	if g_found.unit < 0 {
		return
	}
	if d.form == .Pages {
		chars := page_chars(d, g_found.unit)
		if g_found.at >= len(chars) {
			return
		}
		box, scale := chars[g_found.at].box, d.paged.scales[g_found.unit]
		return d.paged.tops[g_found.unit] + int(box.y0 * scale), int((box.y1 - box.y0) * scale), true
	}
	return flow_find(&d.flow, model.block_find(&d.flow, g_found.at), g_found.at).y, line_height(.Body), true
}

// Whether it can be seen, or will be once the window does not move any more.
@(private = "file")
found_is_in_sight :: proc "contextless" () -> bool {
	y, high := found_height() or_return
	return y + high > int(g_goal) && y < int(g_goal) + g_area.h
}

@(private = "file")
lines_search :: proc "contextless" (d: ^Document, forward: bool, start: Place) {
	b := &d.flow
	block, from := start.unit, start.at
	if found_is_in_sight() {
		block, from = model.block_find(b, g_found.at), g_found_end if forward else g_found.at
	}
	until := ipc.now_us() + SEARCH_US
	for step in 0 ..= b.block_count { // the first block twice: for what is on its other side
		if ipc.now_us() > until {
			g_message = "That takes too long"
			return
		}
		at := (block + step if forward else block - step + b.block_count) % b.block_count
		first, end := int(b.blocks[at].first), int(b.blocks[at].end)
		low, high := first, end // where a match may begin
		if step == 0 && forward {
			low = clamp(from, first, end)
			for low < end && b.text[low] & 0xC0 == 0x80 {
				low += 1
			}
		} else if step == 0 {
			high = from - 1
		}
		text := b.text[first:end]
		found, found_end := -1, 0
		for next := low - first; ipc.now_us() <= until; {
			match := regex.find(&g_pattern, &g_machine, text, next) or_break
			if first + int(match[0]) > high {
				break
			}
			next = regex.after(text, match)
			if match[1] > match[0] { // an empty one shows nothing
				found, found_end = first + int(match[0]), first + int(match[1])
				if forward {
					break
				}
			}
		}
		if found >= 0 {
			g_found, g_found_end = {0, found}, found_end
			found_show()
			return
		}
	}
	g_message = "Not found"
}

// -- Marking the lines of a book --

@(private = "file")
g_marks_until: u64

marks_begin :: proc "contextless" () {
	g_marks_until = ipc.now_us() + MARKS_US
}

// Finds the first match that reaches into a line. Only that much is looked through, so it does not take long in a
// block of any length, but a match that is longer can be missed.
marks_seek :: proc "contextless" (f: ^Flow, block: ^model.Block, line: Line) -> (mark: [2]int) {
	if !g_marking {
		return -1
	}
	from := max(line.first - MARK_REACH, int(block.first))
	for from > int(block.first) && f.text[from] & 0xC0 == 0x80 {
		from -= 1
	}
	mark = mark_next(f, block, line, from)
	for mark[0] >= 0 && mark[1] <= line.first {
		mark = mark_next(f, block, line, mark[1])
	}
	return
}

mark_next :: proc "contextless" (f: ^Flow, block: ^model.Block, line: Line, from: int) -> [2]int {
	first := int(block.first)
	text := f.text[first:min(line.end + MARK_REACH, int(block.end))]
	for next := from - first; ipc.now_us() < g_marks_until; {
		match := regex.find(&g_pattern, &g_machine, text, next) or_break
		if match[1] > match[0] {
			return {first + int(match[0]), first + int(match[1])}
		}
		next = regex.after(text, match)
	}
	return -1
}

// -- What is selected --

@(private = "file")
is_before :: proc "contextless" (a, b: Caret) -> bool {
	return a.unit < b.unit || a.unit == b.unit && a.at < b.at
}

@(private = "file")
selection_ends :: proc "contextless" () -> (first, end: Caret) {
	return (g_anchor if is_before(g_anchor, g_caret) else g_caret), (g_caret if is_before(g_anchor, g_caret) else g_anchor)
}

// What is selected of a page with so many letters
selection_range :: proc "contextless" (unit, count: int) -> (from, until: int) {
	first, end := selection_ends()
	if unit < first.unit || unit > end.unit {
		return
	}
	return (first.at if unit == first.unit else 0), (min(end.at, count) if unit == end.unit else count)
}

selection_has :: proc "contextless" (unit, at: int) -> bool {
	first, end := selection_range(unit, max(int))
	return at >= first && at < end
}

selection_clear :: proc "contextless" () {
	g_anchor, g_caret, g_selecting = {}, {}, false
}

caret_at :: proc "contextless" (at: [2]int) -> Caret {
	d := document()
	if d.form == .Pages {
		return pages_hit(at)
	}
	return {0, flow_hit(&d.flow, at.x - book_x(), height_at(at.y))}
}

selection_copy :: proc "contextless" () {
	d := document()
	first, end := selection_ends()
	if first == end {
		g_message = "Nothing is selected: pull the mouse over a text"
		return
	}
	@(static) clip: [ipc.CLIP_BYTES_MOST]u8
	count, is_cut := 0, false
	put :: proc "contextless" (count: ^int, is_cut: ^bool, bytes: []u8) {
		if is_cut^ || count^ + len(bytes) > len(clip) {
			is_cut^ = true
			return
		}
		count^ += copy(clip[count^:], bytes)
	}
	if d.form == .Pages {
		for page in first.unit ..= end.unit {
			chars := page_chars(d, page)
			from, until := selection_range(page, len(chars))
			for c in chars[min(from, len(chars)):max(until, min(from, len(chars)))] {
				bytes, length := utf8.encode_rune(c.letter)
				put(&count, &is_cut, bytes[:length])
			}
			if page < end.unit {
				put(&count, &is_cut, {'\n'})
			}
			if is_cut {
				break
			}
		}
	} else {
		b := &d.flow
		for i in model.block_find(b, first.at) ..< b.block_count {
			block := &b.blocks[i]
			if int(block.first) >= end.at {
				break
			}
			from, until := max(int(block.first), first.at), min(int(block.end), end.at)
			if count > 0 {
				put(&count, &is_cut, {'\n', '\n'} if block.gap > 0 else {'\n'})
			}
			for at := from; at < until && !is_cut; {
				start := at
				xml.char_next(string(b.text[:until]), &at)
				put(&count, &is_cut, b.text[start:at])
			}
		}
	}
	ipc.clip_copy(clip[:count])
	g_message = "Copied, but not all: that is too long" if is_cut else ""
	if !is_cut {
		note_set("copied")
	}
}