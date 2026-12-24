package read

import "lib:fmt"
import "lib:ipc"
import "lib:pattern"
import "lib:ui"
import "lib:xml"

/*
The search, and what is selected. Pages are looked through one at a time between two looks at the keys, as a long PDF
takes a while. A match lies on one page, or in one paragraph of a book.
*/

SEARCH_US  :: u64(2_000_000) // our choice: in a book
MARKS_US   :: u64(30_000) // our choice: of a picture, for marking matches
MARK_REACH :: 1024 // our choice: bytes of a block around a line in which matches are looked for

// Between two letters: a page and a letter on it, or 0 and a byte of the text
Caret :: struct {
	unit, at: int,
}

g_pattern: pattern.Pattern
g_machine: pattern.Machine
g_pattern_number: u32 // each has its own
g_marking: bool // what the pattern matches is marked
g_found: Caret // the match that was gone to. The unit is -1 if there is none
g_seeking: struct { // in the pages
	is_on:   bool,
	forward: bool,
	page:    int,
	from:    int, // the letter behind which it goes on, or before which
	left:    int, // pages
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
	if error := pattern.compile(&g_pattern, text, any_case = !exact); error != .None {
		g_message = pattern.error_text(error)
		return false
	}
	g_pattern_number += 1
	g_marking = true
	search(true, from)
	return true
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
	page, from := start.unit, -1
	if g_found.unit >= 0 && is_in_sight(g_found) {
		page, from = g_found.unit, g_found.at
	} else {
		for c, i in page_chars(d, page) {
			if c.box.y0 >= start.part {
				from = i - 1
				break
			}
		}
	}
	g_seeking = {true, forward, page, from, p.count + 1}
}

// Looks through one page. False if there is nothing to do.
search_step :: proc "contextless" () -> bool {
	s, d := &g_seeking, document()
	if !s.is_on || d.form != .Pages {
		return false
	}
	matches := page_matches(d, s.page)
	chosen := -1
	for m, i in matches {
		if s.forward && m[0] > s.from {
			chosen = i
			break
		} else if !s.forward && m[0] < s.from {
			chosen = i
		}
	}
	if chosen >= 0 {
		s.is_on = false
		g_found = {s.page, matches[chosen][0]}
		if !is_in_sight(g_found) {
			box := page_chars(d, s.page)[g_found.at].box
			place_show({s.page, 0, box.y0})
		}
		return true
	}
	s.left -= 1
	if s.left <= 0 {
		s.is_on = false
		g_message = "Not found"
		return true
	}
	s.page = (s.page + (1 if s.forward else d.paged.count - 1)) % d.paged.count
	s.from = -1 if s.forward else max(int)
	return true
}

@(private = "file")
is_in_sight :: proc "contextless" (c: Caret) -> bool {
	d := document()
	y, high := 0, 0
	if d.form == .Pages {
		chars := page_chars(d, c.unit)
		if c.at >= len(chars) {
			return false
		}
		y = d.paged.tops[c.unit] + int(chars[c.at].box.y0 * d.paged.scales[c.unit])
	} else {
		y = flow_find(&d.flow, block_of(&d.flow, c.at), c.at).y
		high = line_height(.Body)
	}
	return y >= view_top() && y + high <= view_top() + g_area.h
}

@(private = "file")
lines_search :: proc "contextless" (d: ^Document, forward: bool, start: Place) {
	b := &d.flow
	block, from := start.unit, start.at
	if g_found.unit >= 0 && is_in_sight(g_found) {
		block, from = block_of(b, g_found.at), g_found.at + (1 if forward else 0)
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
		found := -1
		for next := low - first; ipc.now_us() <= until; {
			match := pattern.find(&g_pattern, &g_machine, text, next) or_break
			if first + int(match[0]) > high {
				break
			}
			next = pattern.after(text, match)
			if match[1] > match[0] { // an empty one shows nothing
				found = first + int(match[0])
				if forward {
					break
				}
			}
		}
		if found >= 0 {
			g_found = {0, found}
			if !is_in_sight(g_found) {
				place_show({at, found, 0})
			}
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
marks_seek :: proc "contextless" (f: ^Flow, block: ^Block, line: Line) -> (mark: [2]int) {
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

mark_next :: proc "contextless" (f: ^Flow, block: ^Block, line: Line, from: int) -> [2]int {
	first := int(block.first)
	text := f.text[first:min(line.end + MARK_REACH, int(block.end))]
	for next := from - first; ipc.now_us() < g_marks_until; {
		match := pattern.find(&g_pattern, &g_machine, text, next) or_break
		if match[1] > match[0] {
			return {first + int(match[0]), first + int(match[1])}
		}
		next = pattern.after(text, match)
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
	return {0, flow_hit(&d.flow, at.x - book_x(), at.y - g_area.y + view_top())}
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
				bytes, length := fmt.utf8_put(c.letter)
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
		for i in block_of(b, first.at) ..< b.block_count {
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