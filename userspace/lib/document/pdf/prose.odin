#+vet !unused-procedures
package lib_pdf

import "lib:draw/font"
import "lib:encoding/xml"
import "lib:ui/theme"

/*
Text that flows over the pages of a Paper: headings, paragraphs, lists, quotes, code, tables and pictures. The program says
what each block is and how its letters look, and here they get their lines and pages. No heading stands alone at the end of
a page, and no first or last line of a paragraph without the one beside it. It is always light, whatever the window looks
like. All sizes are points, and our choice. Services 55.25

	pages := prose_pages(t, p, source, PAPER_A4, fonts)              // only counts them
	prose_write(t, p, source, PAPER_A4, fonts, "Title", pages)

A long text takes seconds. For a program that has something else to do meanwhile there are steps, with the same result:

	prose_begin(t, p, PAPER_A4, fonts, "Title", pages)
	for !prose_step(t, source, 10_000) {...}
*/

PROSE_EDGE   :: 68 // 24 mm
PROSE_BODY   :: 10.5
PROSE_SMALL  :: 8
PROSE_LEAD   :: 1.4 // from line to line, in sizes of the letters
PROSE_GAP    :: 0.6 // of a line of the body, for each empty line
PROSE_COLUMN :: 0.55 * PROSE_BODY // by which a block is moved in, as a letter is about as wide
PROSE_PAD    :: 5 // beside a line between two columns, and around code
PROSE_TALL   :: 0.7 // the most of a page that a picture takes, so that a heading has room above it
PROSE_CELLS  :: 16 // a table with more columns is no table here, but lines of text
PROSE_CELL   :: '│' // stands between two cells of a row

// Markers of tasks
PROSE_TASK :: "□"
PROSE_DONE :: "✓"

@(private = "file")
KEPT_MOST :: 8 // headings one below the other that go to another page together
@(private = "file")
KNOWN :: 0x250 // letters whose width is looked up only once: those of Europe
@(private = "file")
BLOCK_LETTERS :: 16 // our choice: a block takes as long as so many letters, even with none

Prose_Kind :: enum u8 {
	Paragraph,
	Heading,
	Code, // its blanks stay
	Row, // of a table
	Rule, // a line across
	Picture,
}

Prose_Block :: struct {
	kind:       Prose_Kind,
	level:      int, // of a heading, from 1 on
	text:       string, // UTF-8. A '\n' ends a line
	marker:     string, // stands in front of the first line, as of a list
	left:       int, // columns that it is moved in
	bars:       u32, // those that have a bar, for what is quoted
	gap:        int, // empty lines in front
	opens_page: bool,
	is_entry:   bool, // it is in the table of contents
	table:      int, // the rows of a table have the same number, which is not 0
	picture:    u32, // of paper_picture_new
	size:       [2]f64, // of it, in points. It gets smaller if there is no room
}

Prose_Style :: bit_set[enum u8 {
	Strong,
	Emphasis,
	Code,
	Struck,
	Muted,
	Hidden, // only a sign for something else
}; u8]

// How letters look, up to a place of the text of their block
Prose_Look :: struct {
	style: Prose_Style,
	end:   int, // behind the place that was asked for
	uri:   string, // where they lead, or nothing
}

// What the program has. It is asked for the same things several times and has to say the same each time, and a text stays as
// it is until the next question of its kind.
Prose_Source :: struct {
	user_ptr: rawptr,
	count:    int, // of blocks
	block:    proc "contextless" (user_ptr: rawptr, index: int) -> Prose_Block,
	look:     proc "contextless" (user_ptr: rawptr, index, at: int) -> Prose_Look,
}

// Of paper_font
Prose_Fonts :: struct {
	sans, strong, mono: int,
}

@(private = "file")
Face :: enum u8 {
	Sans,
	Strong,
	Mono,
}

// How the letters of a block are, before what each of them has of its own
@(private = "file")
Base :: struct {
	face:   Face,
	size:   f64,
	line:   f64, // from one to the next
	blanks: bool, // they stay
}

// Needs no zeroes
Prose :: struct {
	p:       ^Paper,
	source:  Prose_Source,
	next:    int, // the block to go on with
	at:      int, // where in its text, or -1 if nothing of it is there yet
	credit:  int, // letters to look at before this step ends
	size:    [2]f64,
	fonts:   [Face]int,
	title:   string,
	pages:   int, // that there will be. 0: they are only counted
	page:    int, // the one that is open, from 1 on
	is_open: bool,
	y:       f64, // of what comes next
	bars:    u32, // of the block above
	// The table that was measured last
	table:       int, // its first block, or -1
	table_end:   int, // behind those of its rows that are measured
	is_measured: bool, // all of them are
	is_wide:     bool, // it has too many columns
	columns:     int,
	widths:      [PROSE_CELLS]f64,
	least:       [PROSE_CELLS]f64, // the longest word of each
	letters: [Face][KNOWN]f32, // their widths for a size of 1, or -1
}

// How many pages it takes. The Paper has its fonts already, and nothing comes into it.
prose_pages :: proc "contextless" (t: ^Prose, p: ^Paper, source: Prose_Source, size: [2]f64, fonts: Prose_Fonts) -> int {
	prose_begin(t, p, size, fonts, "", 0)
	for !prose_step(t, source, max(int)) {}
	return t.page
}

// Puts all of it into a document. `pages` is what prose_pages has said, for the numbers.
prose_write :: proc "contextless" (t: ^Prose, p: ^Paper, source: Prose_Source, size: [2]f64, fonts: Prose_Fonts, title: string, pages: int) {
	prose_begin(t, p, size, fonts, title, max(pages, 1))
	for !prose_step(t, source, max(int)) {}
}

// With 0 `pages` they are only counted, and are in t.page at the end. The title has to stay until then.
prose_begin :: proc "contextless" (t: ^Prose, p: ^Paper, size: [2]f64, fonts: Prose_Fonts, title: string, pages: int) {
	t.p, t.size, t.title, t.pages = p, size, title, pages
	t.next, t.at = 0, -1
	t.fonts = {.Sans = fonts.sans, .Strong = fonts.strong, .Mono = fonts.mono}
	t.page, t.is_open, t.y, t.bars, t.table = 0, false, 0, 0, -1
	for &face in t.letters {
		for &width in face {
			width = -1
		}
	}
}

// Goes on for about so many letters, but always for some. True once all is done, or after an error of the Paper. The source
// has to say the same in each step.
prose_step :: proc "contextless" (t: ^Prose, source: Prose_Source, letters: int) -> bool {
	t.source, t.credit = source, letters
	for t.next < source.count {
		if t.p.error != .None || t.page > PAPER_PAGES_MOST {
			return true
		}
		if t.credit <= 0 || !table_ready(t, t.next) {
			return false
		}
		t.credit -= BLOCK_LETTERS
		block := block_get(t, t.next)
		if t.at >= 0 {
			lines_put(t, t.next, &block)
		} else {
			block_put(t, t.next, &block)
		}
		if t.at < 0 {
			t.next += 1
		}
	}
	page_close(t)
	return true
}

// -- Pages --

@(private = "file")
look_light :: proc "contextless" () -> ^theme.Palette {
	return &theme.palettes[.Light]
}

@(private = "file")
bottom_of :: proc "contextless" (t: ^Prose) -> f64 {
	return t.size.y - PROSE_EDGE
}

@(private = "file")
is_top :: proc "contextless" (t: ^Prose) -> bool {
	return !t.is_open || t.y == PROSE_EDGE
}

// Whether something is to be drawn, or only measured
@(private = "file")
draws :: proc "contextless" (t: ^Prose) -> bool {
	return t.pages > 0
}

@(private = "file")
page_open :: proc "contextless" (t: ^Prose) {
	if t.is_open {
		return
	}
	t.is_open, t.y = true, PROSE_EDGE
	t.page += 1
	if !draws(t) {
		return
	}
	paper_page(t.p, t.size.x, t.size.y)
	if t.pages == 1 { // the name and the number tell nothing then
		return
	}
	buffer: [48]u8
	count := number_put(buffer[:], 0, t.page)
	count += copy(buffer[count:], " / ")
	count = number_put(buffer[:], count, t.pages)
	text := string(buffer[:count])
	y := t.size.y - PROSE_EDGE / 2
	width := paper_text_width(t.p, t.fonts[.Sans], PROSE_SMALL, text)
	paper_text(t.p, t.fonts[.Sans], PROSE_SMALL, t.size.x - PROSE_EDGE - width, y, look_light().muted_hi, text)
	// As much of the title as has room
	end, room := 0, t.size.x - 2 * PROSE_EDGE - width - 2 * PROSE_BODY
	for at := 0; at < len(t.title); {
		room -= letter_width(t, .Sans, xml.char_next(t.title, &at)) * PROSE_SMALL
		if room < 0 {
			break
		}
		end = at
	}
	paper_text(t.p, t.fonts[.Sans], PROSE_SMALL, PROSE_EDGE, y, look_light().muted_hi, t.title[:end])
}

@(private = "file")
number_put :: proc "contextless" (into: []u8, from, value: int) -> int {
	digits: [20]u8
	at, rest := len(digits), value
	for {
		at -= 1
		digits[at] = '0' + u8(rest % 10)
		rest /= 10
		if rest == 0 {
			break
		}
	}
	return from + copy(into[from:], digits[at:])
}

@(private = "file")
page_close :: proc "contextless" (t: ^Prose) {
	if t.is_open && draws(t) {
		paper_page_end(t.p)
	}
	t.is_open, t.bars = false, 0
}

// -- Letters --

@(private = "file")
letter_width :: proc "contextless" (t: ^Prose, face: Face, letter: rune) -> f64 {
	known := letter >= 0 && letter < KNOWN
	if known && t.letters[face][letter] >= 0 {
		return f64(t.letters[face][letter])
	}
	if t.fonts[face] < 1 || t.fonts[face] > t.p.font_count { // after an error
		return 0
	}
	f := &t.p.fonts[letter_font(t.p, t.fonts[face], letter) - 1].font
	width := f64(font.advance_units(f, letter_glyph(f, letter))) / f64(f.units_per_em)
	if known {
		t.letters[face][letter] = f32(width)
	}
	return width
}

@(private = "file")
face_of :: proc "contextless" (base: ^Base, look: ^Prose_Look) -> (face: Face, size: f64) {
	switch {
	case base.face == .Mono:    return .Mono, base.size
	case .Code in look.style:   return .Mono, base.size * 0.9
	case .Strong in look.style: return .Strong, base.size
	}
	return base.face, base.size
}

@(private = "file")
base_of :: proc "contextless" (block: ^Prose_Block) -> (b: Base) {
	b = {.Sans, PROSE_BODY, PROSE_BODY * PROSE_LEAD, false}
	#partial switch block.kind {
	case .Heading:
		b.face = .Strong
		switch block.level {
		case 1: b.size = 20
		case 2: b.size = 15
		case 3: b.size = 12.5
		}
		b.line = b.size * 1.3
	case .Code: b = {.Mono, 8.5, 8.5 * 1.35, true}
	case .Row:  b.size, b.line = 9.5, 9.5 * 1.35
	}
	return
}

// Goes through letters along with their looks.
@(private = "file")
Pen :: struct {
	index: int,
	text:  string,
	base:  Base,
	look:  Prose_Look,
	at:    int, // of the next letter
	first: int, // of this one
	face:  Face,
	size:  f64,
}

@(private = "file")
letter_next :: proc "contextless" (t: ^Prose, pen: ^Pen) -> (letter: rune, width: f64) {
	if pen.at >= pen.look.end {
		pen.look = t.source.look(t.source.user_ptr, pen.index, pen.at)
		pen.look.end = max(pen.look.end, pen.at + 1)
		pen.face, pen.size = face_of(&pen.base, &pen.look)
	}
	pen.first = pen.at
	t.credit -= 1
	letter = xml.char_next(pen.text, &pen.at)
	switch {
	case .Hidden in pen.look.style, letter == '\n':
	case letter == '\t': width = 4 * letter_width(t, pen.face, ' ') * pen.size
	case:                width = letter_width(t, pen.face, letter) * pen.size
	}
	return
}

// How much of a text goes into one line, and where the next one begins. It ends behind a word, or a dash between two, and
// in one only if that is wider than the line. With no room at all it has one word. If there are only blanks up to the end or
// a '\n', and they do not stay, it is empty.
@(private = "file")
line_fit :: proc "contextless" (t: ^Prose, index: int, text: string, from, to: int, room: f64, base: Base) -> (end, next: int, width: f64) {
	pen := Pen{index = index, text = text[:to], base = base, at = from}
	good_end, good_next, good_width := from, -1, 0.0
	x := 0.0
	before, last: rune // letters
	has_letter := false
	for pen.at < to {
		letter, wide := letter_next(t, &pen)
		if .Hidden in pen.look.style {
			continue
		}
		if letter == '\n' {
			if last == ' ' && good_next == pen.first {
				return good_end, pen.at, good_width
			}
			return pen.first, pen.at, x
		}
		if letter == ' ' && !base.blanks {
			if last != ' ' && last != 0 {
				good_end, good_width = pen.first, x
			}
			good_next = pen.at
		} else {
			if base.blanks && last == ' ' && letter != ' ' && has_letter { // after them, as none may get lost
				good_end, good_next, good_width = pen.first, pen.first, x
			}
			has_letter ||= letter != ' '
			if last == '–' || last == '—' || last == '-' && before > '@' {
				good_end, good_next, good_width = pen.first, pen.first, x
			}
			if x + wide > room + 0.01 && last != 0 {
				if good_end > from {
					return good_end, good_next, good_width
				}
				if room > 0 {
					return pen.first, pen.first, x
				}
			}
		}
		x += wide
		before, last = last, letter
	}
	if last == ' ' && good_next == to {
		return good_end, to, good_width
	}
	return to, to, x
}

@(private = "file")
line_draw :: proc "contextless" (t: ^Prose, index: int, text: string, from, to: int, x, y: f64, base: Base) {
	if !draws(t) {
		return
	}
	light := look_light()
	stand := y + base.line / 2 + base.size * 0.36 // so the small letters are in the middle
	pen := Pen{index = index, text = text[:to], base = base, at = from}
	x := x
	for pen.at < to {
		letter, wide := letter_next(t, &pen)
		if .Hidden in pen.look.style || letter == '\t' {
			x += wide
			continue
		}
		first, look := pen.first, pen.look
		for pen.at < min(look.end, to) && text[pen.at] != '\t' {
			_, more := letter_next(t, &pen)
			wide += more
		}
		color := light.fg
		switch {
		case look.uri != "":       color = light.accent
		case .Muted in look.style: color = light.muted_hi
		case base.face == .Strong: color = light.fg_hi
		}
		if .Code in look.style && base.face != .Mono {
			paper_rect(t.p, x - 1, y + base.line * 0.12, wide + 2, base.line * 0.8, light.surface)
		}
		paper_text(t.p, t.fonts[pen.face], pen.size, x, stand, color, text[first:pen.at], .Emphasis in look.style)
		if .Struck in look.style {
			paper_line(t.p, x, stand - pen.size * 0.26, x + wide, stand - pen.size * 0.26, 0.6, color)
		}
		if look.uri != "" && t.p.link_count < PAPER_LINKS_MOST && t.p.uri_count + 3 * len(look.uri) <= PAPER_URIS_BYTES {
			paper_link(t.p, x, y, wide, base.line, look.uri)
		}
		x += wide
	}
}

// -- Blocks --

// A block without the blanks and empty lines at the end of its text. Only code keeps them.
@(private = "file")
block_get :: proc "contextless" (t: ^Prose, index: int) -> Prose_Block {
	block := t.source.block(t.source.user_ptr, index)
	for block.kind != .Code && block.text != "" && is_blank(block.text[len(block.text) - 1]) {
		block.text = block.text[:len(block.text) - 1]
	}
	return block
}

// Where its first line begins, in the same way
@(private = "file")
text_begin :: proc "contextless" (block: ^Prose_Block) -> (at: int) {
	for block.kind != .Code && at < len(block.text) && is_blank(block.text[at]) {
		at += 1
	}
	return
}

@(private = "file")
is_blank :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\n'
}

@(private = "file")
left_of :: proc "contextless" (t: ^Prose, block: ^Prose_Block) -> f64 {
	return min(f64(block.left) * PROSE_COLUMN, (t.size.x - 2 * PROSE_EDGE) / 3)
}

@(private = "file")
gap_of :: proc "contextless" (block: ^Prose_Block) -> f64 {
	lines := f64(block.gap)
	if block.kind == .Heading && block.gap > 0 { // it belongs to what is below it
		lines += 0.8
	}
	return lines * PROSE_BODY * PROSE_LEAD * PROSE_GAP
}

// The lines of a block, but no more than `most`
@(private = "file")
lines_count :: proc "contextless" (t: ^Prose, index: int, block: ^Prose_Block, from, most: int) -> (count: int) {
	base := base_of(block)
	room := t.size.x - 2 * PROSE_EDGE - left_of(t, block)
	for at := from; at < len(block.text) && count < most; count += 1 {
		_, at, _ = line_fit(t, index, block.text, at, len(block.text), room, base)
	}
	return
}

// How high the first part of a block is that may stand at the end of a page
@(private = "file")
least_of :: proc "contextless" (t: ^Prose, index: int, block: ^Prose_Block) -> f64 {
	base := base_of(block)
	switch block.kind {
	case .Heading: return f64(lines_count(t, index, block, text_begin(block), 64)) * base.line
	case .Rule:    return base.line
	case .Picture: return picture_size(t, block).y + PROSE_PAD
	case .Row:
		if table_find(t, index, block); t.columns > 0 {
			height := row_height(t, index, block)
			if index == t.table && index + 1 < t.table_end { // the names of the columns, most likely
				next := block_get(t, index + 1)
				height += row_height(t, index + 1, &next)
			}
			return height
		}
	case .Paragraph, .Code:
	}
	lines := lines_count(t, index, block, text_begin(block), 4)
	if lines == 0 && block.marker != "" {
		lines = 1
	}
	return f64(lines if lines <= 3 else 2) * base.line
}

@(private = "file")
block_put :: proc "contextless" (t: ^Prose, index: int, block: ^Prose_Block) {
	if block.opens_page && !is_top(t) {
		page_close(t)
	}
	gap := gap_of(block)
	if !is_top(t) {
		need := gap + least_of(t, index, block)
		if block.kind == .Heading { // and with it what it stands above
			for i in index + 1 ..< min(index + KEPT_MOST, t.source.count) {
				next := block_get(t, i)
				if next.opens_page {
					break
				}
				need += gap_of(&next) + least_of(t, i, &next)
				if next.kind != .Heading {
					break
				}
			}
			block^ = block_get(t, index) // its text may have gone
		}
		if t.y + need > bottom_of(t) + 0.01 {
			page_close(t)
		}
	}
	page_open(t)
	if !is_top(t) {
		bars_draw(t, block, block.bars & t.bars, t.y, gap)
		t.y += gap
	}
	t.bars = block.bars
	if block.is_entry && draws(t) && t.p.entry_count < PAPER_ENTRIES_MOST && t.p.title_count + len(block.text) <= PAPER_TITLES_BYTES {
		paper_entry(t.p, max(block.level - 1, 0), block.text, max(t.y - PROSE_BODY, 0))
	}
	switch block.kind {
	case .Rule:
		if line := base_of(block).line; draws(t) {
			room := t.size.x - 2 * PROSE_EDGE - left_of(t, block)
			x := PROSE_EDGE + left_of(t, block)
			bars_draw(t, block, block.bars, t.y, line)
			paper_line(t.p, x + room / 4, t.y + line / 2, x + room * 3 / 4, t.y + line / 2, 0.75, look_light().border_hi)
		}
		t.y += base_of(block).line
	case .Picture:
		size := picture_size(t, block)
		bars_draw(t, block, block.bars, t.y, size.y + PROSE_PAD)
		if draws(t) {
			paper_picture(t.p, block.picture, PROSE_EDGE + left_of(t, block), t.y, size.x, size.y)
		}
		t.y += size.y + PROSE_PAD
	case .Row:
		if table_find(t, index, block); t.columns > 0 {
			row_put(t, index, block)
			break
		}
		lines_put(t, index, block)
	case .Paragraph, .Heading, .Code: lines_put(t, index, block)
	}
}

@(private = "file")
lines_put :: proc "contextless" (t: ^Prose, index: int, block: ^Prose_Block) {
	base := base_of(block)
	left := left_of(t, block)
	x, room := PROSE_EDGE + left, t.size.x - 2 * PROSE_EDGE - left
	begin := text_begin(block)
	from := begin if t.at < 0 else t.at
	t.at = -1
	if begin >= len(block.text) && block.marker != "" { // an item with nothing in it
		bars_draw(t, block, block.bars, t.y, base.line)
		marker_draw(t, block, x, t.y, base)
		t.y += base.line
	}
	for at := from; at < len(block.text); {
		if t.credit <= 0 && at > from { // the rest is for the next step
			t.at = at
			return
		}
		fits := max(int((bottom_of(t) - t.y + 0.01) / base.line), 0)
		count := lines_count(t, index, block, at, fits + 2)
		if count > fits { // never one line alone, neither here nor on the next page
			if fits = min(fits, count - 2); fits < 2 {
				if !is_top(t) {
					page_close(t)
					page_open(t)
					t.bars = block.bars
					continue
				}
				fits = 1
			}
			count = fits
		}
		height := f64(count) * base.line
		bars_draw(t, block, block.bars, t.y, height)
		if block.kind == .Code && draws(t) {
			paper_rect(t.p, x - PROSE_PAD, t.y - PROSE_PAD / 2, room + 2 * PROSE_PAD, height + PROSE_PAD, look_light().surface)
		}
		if at == begin {
			marker_draw(t, block, x, t.y, base)
		}
		for _ in 0 ..< count {
			end, next, _ := line_fit(t, index, block.text, at, len(block.text), room, base)
			line_draw(t, index, block.text, at, end, x, t.y, base)
			at = next
			t.y += base.line
		}
	}
}

// The marker ends in front of the text, which begins at `x`.
@(private = "file")
marker_draw :: proc "contextless" (t: ^Prose, block: ^Prose_Block, x, y: f64, base: Base) {
	if block.marker == "" || !draws(t) {
		return
	}
	width := 0.0
	for i := 0; i < len(block.marker); {
		width += letter_width(t, .Sans, xml.char_next(block.marker, &i)) * PROSE_BODY
	}
	paper_text(t.p, t.fonts[.Sans], PROSE_BODY, max(x - width - PROSE_BODY * 0.5, 2), y + base.line / 2 + PROSE_BODY * 0.36, look_light().muted_hi, block.marker)
}

@(private = "file")
bars_draw :: proc "contextless" (t: ^Prose, block: ^Prose_Block, bars: u32, y, height: f64) {
	if bars == 0 || height <= 0 || !draws(t) {
		return
	}
	left := left_of(t, block)
	for column in 0 ..< min(block.left, 32) {
		if bars & (1 << uint(column)) != 0 {
			paper_rect(t.p, PROSE_EDGE + left * f64(column) / f64(block.left), y, 2, height, look_light().border_hi)
		}
	}
}

@(private = "file")
picture_size :: proc "contextless" (t: ^Prose, block: ^Prose_Block) -> [2]f64 {
	size := [2]f64{max(block.size.x, 1), max(block.size.y, 1)}
	by := min(1, (t.size.x - 2 * PROSE_EDGE - left_of(t, block)) / size.x, (t.size.y - 2 * PROSE_EDGE) * PROSE_TALL / size.y)
	return size * by
}

// -- Tables --

// The next cell of a row, without the blanks around it
@(private = "file")
cell_next :: proc "contextless" (text: string, at: ^int) -> (first, end: int, ok: bool) {
	if at^ > len(text) {
		return
	}
	first, end = at^, len(text)
	at^ = len(text) + 1
	for i := first; i < len(text); {
		from := i
		if xml.char_next(text, &i) == PROSE_CELL {
			end, at^ = from, i
			break
		}
	}
	for first < end && text[first] == ' ' {
		first += 1
	}
	for end > first && text[end - 1] == ' ' {
		end -= 1
	}
	return first, end, true
}

@(private = "file")
table_has :: proc "contextless" (t: ^Prose, index: int) -> bool {
	return t.table >= 0 && t.is_measured && index >= t.table && index < t.table_end
}

// Measures the table that a block is of, or that a heading stands above, as block_put will ask for it. A long one takes
// several steps: false until then.
@(private = "file")
table_ready :: proc "contextless" (t: ^Prose, index: int) -> bool {
	if t.table >= 0 && !t.is_measured {
		return table_measure(t)
	}
	for i in index ..< min(index + KEPT_MOST, t.source.count) {
		block := block_get(t, i)
		if block.kind == .Row {
			if table_has(t, i) {
				return true
			}
			table_begin(t, i)
			return table_measure(t)
		}
		if block.kind != .Heading {
			break
		}
	}
	return true
}

// Finds the table of a row, as `block` is.
@(private = "file")
table_find :: proc "contextless" (t: ^Prose, index: int, block: ^Prose_Block) {
	if table_has(t, index) {
		return
	}
	table_begin(t, index)
	for !table_measure(t) {
		t.credit = max(int)
	}
	block^ = block_get(t, index)
}

@(private = "file")
table_begin :: proc "contextless" (t: ^Prose, index: int) {
	t.table, t.table_end, t.columns = index, index, 0
	t.is_measured, t.is_wide = false, false
	t.widths, t.least = {}, {}
}

// Settles the widths of a table: as wide as its texts are, or, if that is too much, each at least as wide as its longest
// word and more for those with more text. No columns if it has too many of them. False if the step ends before that.
@(private = "file")
table_measure :: proc "contextless" (t: ^Prose) -> bool {
	head := block_get(t, t.table)
	table, base := head.table, base_of(&head)
	room := t.size.x - 2 * PROSE_EDGE - left_of(t, &head)
	for i := t.table_end; i < t.source.count; i += 1 {
		if t.credit <= 0 {
			return false
		}
		t.credit -= BLOCK_LETTERS
		row := block_get(t, i)
		if i > t.table && (row.kind != .Row || row.table != table || row.table == 0) {
			break
		}
		t.table_end = i + 1
		column := 0
		for at := 0; !t.is_wide; column += 1 {
			first, end := cell_next(row.text, &at) or_break
			if column == PROSE_CELLS {
				t.is_wide = true
				break
			}
			for from := first; from < end; {
				width: f64
				_, from, width = line_fit(t, i, row.text, from, end, 1e9, base)
				t.widths[column] = max(t.widths[column], width)
			}
			for from := first; from < end; {
				width: f64
				_, from, width = line_fit(t, i, row.text, from, end, 0, base)
				t.least[column] = max(t.least[column], width)
			}
		}
		t.columns = max(t.columns, column)
	}
	t.is_measured = true
	if t.is_wide {
		t.columns = 0
		return true
	}
	room -= f64(2 * PROSE_PAD * (t.columns - 1))
	sum, sum_least := 0.0, 0.0
	for i in 0 ..< t.columns {
		t.least[i] = min(t.least[i], room / 3) // our choice: a longer word is broken
		sum += t.widths[i]
		sum_least += t.least[i]
	}
	switch {
	case sum <= room:
	case sum_least >= room:
		for i in 0 ..< t.columns {
			t.widths[i] = max(t.least[i] * room / sum_least, 1)
		}
	case:
		for i in 0 ..< t.columns {
			t.widths[i] = t.least[i] + (room - sum_least) * (t.widths[i] - t.least[i]) / (sum - sum_least)
		}
	}
	return true
}

@(private = "file")
ROW_PAD :: 1.5

@(private = "file")
row_lines :: proc "contextless" (t: ^Prose, index: int, block: ^Prose_Block) -> (lines: int) {
	base := base_of(block)
	column := 0
	for at := 0; column < t.columns; column += 1 {
		first, end := cell_next(block.text, &at) or_break
		count := 0
		for from := first; from < end; count += 1 {
			_, from, _ = line_fit(t, index, block.text, from, end, t.widths[column], base)
		}
		lines = max(lines, count)
	}
	return max(lines, 1)
}

@(private = "file")
row_height :: proc "contextless" (t: ^Prose, index: int, block: ^Prose_Block) -> f64 {
	height := f64(row_lines(t, index, block)) * base_of(block).line + 2 * ROW_PAD
	return min(height, t.size.y - 2 * PROSE_EDGE) // or it is on several pages
}

@(private = "file")
row_put :: proc "contextless" (t: ^Prose, index: int, block: ^Prose_Block) {
	base := base_of(block)
	firsts, ends: [PROSE_CELLS]int
	cells := 0
	for at := 0; cells < t.columns; cells += 1 {
		firsts[cells], ends[cells] = cell_next(block.text, &at) or_break
	}
	is_head := index == t.table && index + 1 < t.table_end
	for column in 0 ..< cells {
		if is_head && firsts[column] < ends[column] {
			look := t.source.look(t.source.user_ptr, index, firsts[column])
			if .Hidden in look.style && look.end < ends[column] {
				look = t.source.look(t.source.user_ptr, index, look.end)
			}
			is_head = .Strong in look.style
		}
	}
	for left := row_lines(t, index, block); left > 0; {
		fits := max(int((bottom_of(t) - t.y - 2 * ROW_PAD + 0.01) / base.line), 0)
		has_room := left <= int((t.size.y - 2 * PROSE_EDGE - 2 * ROW_PAD) / base.line) // on a page of its own
		if fits < left && !is_top(t) && (has_room || fits < 2) {
			page_close(t)
			page_open(t)
			continue
		}
		count := min(max(fits, 1), left)
		left -= count
		height := f64(count) * base.line + 2 * ROW_PAD
		bars_draw(t, block, block.bars, t.y, height)
		x := PROSE_EDGE + left_of(t, block)
		for column in 0 ..< t.columns {
			for line in 0 ..< count {
				if column < cells && firsts[column] < ends[column] {
					end, next, _ := line_fit(t, index, block.text, firsts[column], ends[column], t.widths[column], base)
					line_draw(t, index, block.text, firsts[column], end, x, t.y + ROW_PAD + f64(line) * base.line, base)
					firsts[column] = next
				}
			}
			x += t.widths[column] + PROSE_PAD
			if column + 1 < t.columns && draws(t) {
				paper_line(t.p, x, t.y, x, t.y + height, 0.5, look_light().border_hi)
			}
			x += PROSE_PAD
		}
		t.y += height
		if is_head && left == 0 && draws(t) {
			from := PROSE_EDGE + left_of(t, block)
			paper_line(t.p, from, t.y, x - 2 * PROSE_PAD, t.y, 0.75, look_light().border_hi)
		}
	}
}