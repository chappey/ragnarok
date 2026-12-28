package read

import "lib:document/model"
import "lib:draw"
import "lib:encoding/xml"
import "lib:strconv"
import "lib:strings"
import "lib:ui"
import "lib:ui/theme"

/*
The lines of a book: its blocks, wrapped to a width in pixels, each kind in a type of its own. They are made anew when
the width or the size of the letters changes. Only every INDEX_LINES-th is remembered, so there is no limit for them.
*/

INDEX_LINES  :: 64 // our choice
MEASURE      :: 36 // our choice: the longest line, in sizes of the body. That is some 76 letters
CODE_PAD     :: 6 // our choice, as those below
QUOTE_THICK  :: 3

// Where a line begins. In the order of the lines, each is above the one before it: by block, then gap, then at.
Walk :: struct {
	block, gap, at: u32,
}

Step :: struct {
	walk: Walk,
	y:    int,
}

Flow :: struct {
	using content: model.Document,
	index:       []Step,
	steps:       int, // of `index` that are used
	width:       int, // 0: there are no lines yet
	size:        int, // of the body, when they were made
	height:      int, // of all of them
	tables:      [TABLES_MOST]Table,
	table_count: int,
	pictures:    [PICTURES_MOST]Picture,
	picture_count: int,
	fitted:      Fitted,
}

Line :: struct {
	block:      int,
	first, end: int, // of the text
	height:     int,
	kind:       enum u8 {Text, Gap, Rule, Picture},
	is_first:   bool, // of its block
}

type_of :: proc "contextless" (block: ^model.Block) -> Type_Name {
	switch block.kind {
	case .Heading:              return .Title if block.level == 1 else .Section if block.level == 2 else .Part
	case .Code, .Row:           return .Code
	case .Paragraph, .Rule, .Picture:
	}
	return .Body
}

// Room between two lines of a type
leading_of :: proc "contextless" (name: Type_Name) -> int {
	return int(g_type[name].size) * (35 if name == .Body else 25) / 100
}

line_height :: proc "contextless" (name: Type_Name) -> int {
	return g_type[name].height + leading_of(name)
}

// The pixels in front of a block. In a very narrow window they give way to the text.
left_of :: proc "contextless" (block: ^model.Block, width: int) -> int {
	return min(int(block.left) * int(g_type[.Body].size) * 6 / 10, width / 3)
}

// By how much every line of a block but the first is moved in further
hang_of :: proc "contextless" (block: ^model.Block, width: int) -> int {
	size := int(g_type[.Body].size)
	return size if block.kind == .Row && width >= 16 * size else 0
}

// Letters as they are drawn: goes through the text of a block along with its spans.
Pen :: struct {
	f:     ^Flow,
	block: ^model.Block,
	base:  Type_Name,
	span:  int,
	style: model.Style,
	table: ^Table, // of a row that begins here, or nil
	sign:  int, // the next one of it
	x:     int, // so far, in 1/64 of a pixel
	skip:  int, // how much of the width of the letter is in front of it
}

pen_open :: proc "contextless" (f: ^Flow, block: ^model.Block, at: int) -> Pen {
	p := Pen{f = f, block = block, base = type_of(block), span = model.span_find(f, at)}
	if block.table > 0 && at == int(block.first) {
		p.table = &f.tables[block.table - 1]
	}
	return p
}

// The next letter, its type and its width.
pen_next :: proc "contextless" (p: ^Pen, at: ^int) -> (char: rune, name: Type_Name, width: int) {
	f, first := p.f, at^
	for p.span < f.span_count && int(f.spans[p.span].end) <= first {
		p.span += 1
	}
	p.style = f.spans[p.span].style if p.span < f.span_count && int(f.spans[p.span].first) <= first else {}
	char = rune(f.text[first])
	if char < 0x80 {
		at^ += 1
	} else {
		char = xml.char_next(string(f.text[:p.block.end]), at)
	}
	name = .Code if .Code in p.style && p.base == .Body else p.base
	width = char_width(name, char, .Strong in p.style || p.block.kind == .Heading)
	p.skip = 0
	if p.table != nil && char == model.CELL_SIGN && p.sign < p.table.count {
		p.skip = max(p.table.stops[p.sign] - p.x, 0)
		p.sign += 1
	}
	width += p.skip
	p.x += width
	return char, name, width
}

// Ends a line behind the last word that has room, and says where the next begins. Only spaces and a '\n' are ever
// between the two. A word that is longer than the line is broken.
@(private = "file")
line_wrap :: proc "contextless" (f: ^Flow, block: ^model.Block, from, room: int) -> (end, next: int) {
	pen := pen_open(f, block, from)
	whole_words, stop := block.kind != .Code, int(block.end)
	text := f.text
	most, x := room * 64, 0
	seen := false // something but spaces
	fit_end, fit_next := -1, -1
	for at := from; at < stop; {
		first := at
		if text[at] == '\n' {
			return at, at + 1
		}
		if text[at] == ' ' && whole_words {
			for at < stop && text[at] == ' ' {
				_, _, width := pen_next(&pen, &at)
				x += width
			}
			if seen {
				fit_end, fit_next = first, at
				if at < stop && text[at] == '\n' {
					return first, at + 1
				}
			}
			if x > most {
				return first, at
			}
			continue
		}
		_, _, width := pen_next(&pen, &at)
		x += width
		if x > most && seen {
			if fit_end > from {
				return fit_end, fit_next
			}
			return first, first
		}
		seen = true
		// Behind a dash between two words
		if whole_words && first > from && at < stop && text[at] != ' ' && text[at] != '\n' && dash_ends(text[from:at]) {
			fit_end, fit_next = at, at
		}
	}
	return stop, stop
}

@(private = "file")
dash_ends :: proc "contextless" (text: []u8) -> bool {
	n := len(text)
	if text[n - 1] == '-' {
		before := strings.lower(text[n - 2])
		return (before >= 'a' && before <= 'z') || before >= 0x80
	}
	return n > 3 && text[n - 3] == 0xE2 && text[n - 2] == 0x80 && (text[n - 1] == 0x93 || text[n - 1] == 0x94) // – and —
}

// Takes the next line, and moves on to the one behind it. False at the end of the book.
line_next :: proc "contextless" (f: ^Flow, w: ^Walk) -> (line: Line, ok: bool) {
	if int(w.block) >= f.block_count {
		return
	}
	block := &f.blocks[w.block]
	line = {block = int(w.block), kind = .Gap}
	if w.gap < u32(block.gap) {
		w.gap += 1
		w.at = block.first
		line.height = line_height(.Body) * 6 / 10
		return line, true
	}
	w.at = max(w.at, block.first)
	line.first, line.end, line.is_first = int(w.at), int(w.at), w.at == block.first
	line.height = line_height(type_of(block))
	next := int(block.end)
	#partial switch block.kind {
	case .Rule: line.kind = .Rule
	case .Picture:
		line.kind, line.end = .Picture, next
		line.height = picture_size(f, block).y + 2 * PICTURE_PAD
	case:
		line.kind = .Text
		room := f.width - left_of(block, f.width) - (0 if line.is_first else hang_of(block, f.width))
		line.end, next = line_wrap(f, block, int(w.at), room)
	}
	w.at = u32(next)
	if next >= int(block.end) {
		w^ = {block = w.block + 1}
	}
	return line, true
}

// Goes through all lines if they are not of that width and size.
flow_settle :: proc "contextless" (f: ^Flow, width, size: int) {
	types_size(size)
	if width == f.width && size == f.size {
		return
	}
	f.width, f.size, f.steps, f.height = width, size, 0, 0
	tables_settle(f)
	w: Walk
	for count := 0;; count += 1 {
		if count % INDEX_LINES == 0 && f.steps < len(f.index) {
			f.index[f.steps] = {w, f.height}
			f.steps += 1
		}
		line, ok := line_next(f, &w)
		if !ok {
			break
		}
		f.height += line.height
	}
}

// The line at a height, and where it begins.
flow_seek :: proc "contextless" (f: ^Flow, y: int) -> Step {
	low, high := 0, max(f.steps - 1, 0)
	for low < high {
		middle := (low + high + 1) / 2
		if f.index[middle].y > y {
			high = middle - 1
		} else {
			low = middle
		}
	}
	s := f.index[low]
	for {
		w := s.walk
		line, ok := line_next(f, &w)
		if !ok || s.y + line.height > y {
			return s
		}
		s = {w, s.y + line.height}
	}
}

@(private = "file")
walk_is_after :: proc "contextless" (a, b: Walk) -> bool {
	if a.block != b.block {
		return a.block > b.block
	}
	return a.gap > b.gap if a.gap != b.gap else a.at > b.at
}

// The line that a byte of the text is in.
flow_find :: proc "contextless" (f: ^Flow, block, at: int) -> Step {
	if block >= f.block_count {
		return {{}, 0}
	}
	place := Walk{u32(block), u32(f.blocks[block].gap), u32(at)}
	low, high := 0, max(f.steps - 1, 0) // the last one that is not behind the place
	for low < high {
		middle := (low + high + 1) / 2
		if walk_is_after(f.index[middle].walk, place) {
			high = middle - 1
		} else {
			low = middle
		}
	}
	s := f.index[low]
	for {
		w := s.walk
		line, ok := line_next(f, &w)
		if !ok || int(w.block) >= f.block_count || walk_is_after(w, place) {
			return s
		}
		s = {w, s.y + line.height}
	}
}

// The byte of the text nearest to a place of the page. If it has to be `exact`, the letter that is there, or -1.
flow_hit :: proc "contextless" (f: ^Flow, x, y: int, exact := false) -> int {
	s := flow_seek(f, clamp(y, 0, max(f.height - 1, 0)))
	line, ok := line_next(f, &s.walk)
	if !ok {
		return f.count
	}
	block := &f.blocks[line.block]
	if line.kind != .Text {
		return -1 if exact else int(block.first)
	}
	pen := pen_open(f, block, line.first)
	pen_x := (left_of(block, f.width) + (0 if line.is_first else hang_of(block, f.width))) * 64
	if exact && (x * 64 < pen_x || y < 0 || y >= f.height) {
		return -1
	}
	for at := line.first; at < line.end; {
		first := at
		_, _, width := pen_next(&pen, &at)
		if pen_x + (width if exact else width / 2) > x * 64 {
			return first
		}
		pen_x += width
	}
	return -1 if exact else line.end
}

// Draws the lines that are in sight. `x` and `y` are where the page has its corner.
flow_draw :: proc "contextless" (d: ^Document, to: draw.Surface, x, y: int) {
	f, clip := &d.flow, to.clip
	marks_begin()
	s := flow_seek(f, max(clip.y - y, 0))
	for at := y + s.y; at < clip.y + clip.h; {
		line := line_next(f, &s.walk) or_break
		line_draw(d, to, line, x, at)
		at += line.height
	}
}

@(private = "file")
line_draw :: proc "contextless" (d: ^Document, to: draw.Surface, line: Line, page_x, y: int) {
	f := &d.flow
	block := &f.blocks[line.block]
	left := left_of(block, f.width)
	bars := block.bars
	if line.kind == .Gap && line.block > 0 {
		bars &= f.blocks[line.block - 1].bars // it goes on between two paragraphs
	}
	for column in 0 ..< int(block.left) {
		if bars & (1 << uint(column)) != 0 {
			draw.fill(to, {page_x + left * column / int(block.left), y, QUOTE_THICK, line.height}, theme.BORDER_HI)
		}
	}
	x, room := page_x + left, f.width - left
	name := type_of(block)
	switch line.kind {
	case .Gap: return
	case .Rule:
		draw.fill(to, {x + room / 4, y + line.height / 2, room / 2, theme.BORDER_SIZE}, theme.BORDER_HI)
		return
	case .Picture:
		picture_draw(d, to, block, x, y + PICTURE_PAD, g_found.unit >= 0 && g_found.at >= line.first && g_found.at < line.end)
		return
	case .Text:
	}
	pen_y := y + leading_of(name) / 2 + g_type[name].ascent
	if line.is_first && (block.number != 0 || block.marker_count > 0) {
		marker_draw(to, block, x, pen_y)
	}
	base := theme.BG
	if block.kind == .Code {
		base = theme.SURFACE
		draw.fill(to, {x - CODE_PAD, y, room + 2 * CODE_PAD, line.height}, base)
	}
	if !line.is_first {
		x += hang_of(block, f.width)
	}
	mark := marks_seek(f, block, line)
	kept := mark
	for pass in 0 ..< 2 { // all grounds come before any ink, as a letter can reach out of its place
		pen := pen_open(f, block, line.first)
		mark = kept
		pen_x := x * 64
		for at := line.first; at < line.end; {
			first := at
			char, letter, width := pen_next(&pen, &at)
			for mark[0] >= 0 && first >= mark[1] {
				mark = mark_next(f, block, line, mark[1])
			}
			ground := theme.SURFACE if .Code in pen.style else base
			is_found := false // the one that the search went to
			if mark[0] >= 0 && first >= mark[0] {
				is_found = g_found.unit >= 0 && mark[0] == g_found.at
				ground = theme.ACCENT if is_found else theme.FOUND
			}
			if selection_has(0, first) {
				ground, is_found = theme.SELECTED, false
			}
			if pass == 0 {
				if ground != base {
					from := pen_x >> 6
					draw.fill(to, {from, y + 1, (pen_x + width) >> 6 - from, line.height - 2}, ground)
				}
			} else {
				char_put(to, letter, (pen_x + pen.skip + 32) >> 6, pen_y, char, theme.ON_ACCENT if is_found else color_of(block, pen.style, char), ground, .Strong in pen.style || block.kind == .Heading, .Emphasis in pen.style)
			}
			pen_x += width
		}
		if pass == 1 && block.number == model.DONE {
			draw.fill(to, {x, pen_y - g_type[name].ascent * 3 / 10, pen_x >> 6 - x, 1}, theme.MUTED_HI)
		}
	}
	if block.kind == .Heading && block.level <= 2 && line.end == int(block.end) {
		thick := theme.BORDER_SIZE if block.level == 1 else 1
		draw.fill(to, {x, y + line.height - thick, room, thick}, theme.BORDER_HI if block.level == 1 else theme.BORDER)
	}
}

@(private = "file")
marker_draw :: proc "contextless" (to: draw.Surface, block: ^model.Block, x, y: int) {
	digits: [20]u8
	text, has_dot := "•" if block.left <= 3 else "◦", false
	switch block.number {
	case 0: text = string(block.marker[:block.marker_count])
	case model.BULLET:
	case model.TASK, model.DONE:
		size := g_type[.Body].ascent * 7 / 8 // our choice, in the middle of the small letters
		ui.task_box(to, {x - size - (char_width(.Body, ' ', false) >> 6) - 2, y - g_type[.Body].ascent * 36 / 100 - size / 2, size, size}, block.number == model.DONE)
		return
	case:
		text, has_dot = strconv.format_u64(&digits, u64(block.number)), true
	}
	width := char_width(.Body, ' ', false)
	if has_dot {
		width += char_width(.Body, '.', false)
	}
	for at := 0; at < len(text); {
		width += char_width(.Body, xml.char_next(text, &at), false)
	}
	pen := x * 64 - width
	for at := 0; at < len(text); {
		char := xml.char_next(text, &at)
		char_put(to, .Body, pen >> 6, y, char, theme.ACCENT, theme.BG, false, false)
		pen += char_width(.Body, char, false)
	}
	if has_dot {
		char_put(to, .Body, pen >> 6, y, '.', theme.ACCENT, theme.BG, false, false)
	}
}

@(private = "file")
color_of :: proc "contextless" (block: ^model.Block, style: model.Style, char: rune) -> u32 {
	switch {
	case .Link in style:       return theme.ACCENT
	case block.number == model.DONE: return theme.MUTED_HI
	case .Code in style: return theme.CODE_STRING
	case block.kind == .Heading:
		return theme.FG_HI if block.level > 2 else theme.ACCENT
	case block.kind == .Row && char == model.CELL_SIGN: return theme.MUTED
	case .Strong in style:                        return theme.FG_HI
	}
	return theme.FG
}