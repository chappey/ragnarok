package tests

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strings"
import "core:testing"
import pdf "lib:pdf"

// Text that flows over pages, read back by the reader. In the texts * turns strong letters on and off, and _ leaning ones.

Prose_Test :: struct {
	prose:  pdf.Prose,
	paper:  pdf.Paper,
	reader: pdf.Document,
	file:   Paper_File,
	memory: []u8,
	blocks: []pdf.Prose_Block,
	pages:  int,
}

@(private = "file")
test_make :: proc() -> ^Prose_Test {
	r := new(Prose_Test)
	r.file.bytes = make([]u8, 16 << 20)
	r.memory = make([]u8, pdf.MEMORY_BYTES_GOOD)
	return r
}

@(private = "file")
test_free :: proc(r: ^Prose_Test) {
	delete(r.file.bytes)
	delete(r.memory)
	free(r)
}

@(private = "file")
block_get :: proc "contextless" (user_ptr: rawptr, index: int) -> pdf.Prose_Block {
	return (^Prose_Test)(user_ptr).blocks[index]
}

@(private = "file")
look_get :: proc "contextless" (user_ptr: rawptr, index, at: int) -> (look: pdf.Prose_Look) {
	text := (^Prose_Test)(user_ptr).blocks[index].text
	if text[at] == '*' || text[at] == '_' {
		return {{.Hidden}, at + 1, ""}
	}
	for c, i in transmute([]u8)text {
		if i >= at && (c == '*' || c == '_') {
			look.end = i
			break
		}
		if i < at && c == '*' {
			look.style ~= {.Strong}
		}
		if i < at && c == '_' {
			look.style ~= {.Emphasis}
			look.uri = "https://example.org/" if .Emphasis in look.style else ""
		}
	}
	look.end = len(text) if look.end == 0 else look.end
	return
}

@(private = "file")
fonts_begin :: proc(r: ^Prose_Test, title: string) -> pdf.Prose_Fonts {
	r.file.count = 0
	pdf.paper_begin(&r.paper, paper_file_put, &r.file, title, "")
	mono := pdf.paper_font(&r.paper, SUBSET_FONTS[0])
	sans := pdf.paper_font(&r.paper, SUBSET_FONTS[1], mono)
	return {sans, pdf.paper_font(&r.paper, SUBSET_FONTS[2], mono), mono}
}

// Makes the file once more, in steps of so few letters that they end everywhere, which has to give the same.
@(private = "file")
steps_check :: proc(t: ^testing.T, r: ^Prose_Test, source: pdf.Prose_Source, size: [2]f64, title: string) {
	whole := strings.clone(string(r.file.bytes[:r.file.count]), context.temp_allocator)
	for letters in ([]int{1, 500}) {
		steps := 0
		fonts := fonts_begin(r, title)
		pdf.prose_begin(&r.prose, &r.paper, size, fonts, "", 0)
		for !pdf.prose_step(&r.prose, source, letters) {}
		testing.expect_value(t, r.prose.page, r.pages)
		fonts = fonts_begin(r, title)
		pdf.prose_begin(&r.prose, &r.paper, size, fonts, title, r.pages)
		for !pdf.prose_step(&r.prose, source, letters) {
			steps += 1
		}
		testing.expect(t, letters > 1 || steps + 1 >= len(r.blocks))
		testing.expect_value(t, pdf.paper_end(&r.paper), pdf.Paper_Error.None)
		testing.expectf(t, string(r.file.bytes[:r.file.count]) == whole, "%s: other bytes in steps of %d", title, letters)
	}
}

// Counts the pages, makes them, and opens the file.
@(private = "file")
test_write :: proc(t: ^testing.T, r: ^Prose_Test, blocks: []pdf.Prose_Block, size: [2]f64, title: string) -> bool {
	r.blocks = blocks
	source := pdf.Prose_Source{r, len(blocks), block_get, look_get}
	fonts := fonts_begin(r, title)
	r.pages = pdf.prose_pages(&r.prose, &r.paper, source, size, fonts)
	fonts = fonts_begin(r, title)
	pdf.prose_write(&r.prose, &r.paper, source, size, fonts, title, r.pages)
	testing.expect_value(t, pdf.paper_end(&r.paper), pdf.Paper_Error.None)
	steps_check(t, r, source, size, title)
	file := r.file.bytes[:r.file.count]
	if folder := os.get_env("PROSE_OUT", context.temp_allocator); folder != "" { // for other readers
		_ = os.write_entire_file(fmt.tprintf("%s/%s.pdf", folder, title), file)
	}
	return testing.expect_value(t, pdf.open(&r.reader, file, r.memory), pdf.Error.None) && testing.expect_value(t, len(r.reader.pages), r.pages)
}

@(private = "file")
Seen :: struct {
	page: int,
	word: string,
	box:  [4]f32, // left, top, right, bottom
}

// All words, but not what is below the text
@(private = "file")
words_read :: proc(t: ^testing.T, r: ^Prose_Test, size: [2]f64) -> (words: [dynamic]Seen) {
	words.allocator = context.temp_allocator
	chars := make([]pdf.Char, 1 << 16, context.temp_allocator)
	for page in 0 ..< r.pages {
		count, error := pdf.page_text(&r.reader, page, chars)
		testing.expect_value(t, error, pdf.Error.None)
		b := strings.builder_make(context.temp_allocator)
		box: [4]f32
		for c, i in chars[:count + 1] {
			if i < count && c.letter != ' ' && c.letter != '\n' {
				if strings.builder_len(b) == 0 {
					box = {f32(c.box.x0), f32(c.box.y0), 0, 0}
				}
				box[2], box[3] = f32(c.box.x1), f32(c.box.y1)
				strings.write_rune(&b, c.letter)
			} else if strings.builder_len(b) > 0 {
				if box[1] < f32(size.y) - pdf.PROSE_EDGE {
					append(&words, Seen{page, strings.clone(strings.to_string(b), context.temp_allocator), box})
				}
				strings.builder_reset(&b)
			}
		}
	}
	return
}

// Random texts on pages of many sizes. Each word names its block, so what stands where can be told from what is read.
@(test)
prose_breaks_well :: proc(t: ^testing.T) {
	BLANKS := []string{" ", "   ", "\n", "\n  ", " \n", "\n  \n", "\n \n", "  \n   \n\n    "}
	r := test_make()
	defer test_free(r)
	state := rand.create(24)
	context.random_generator = rand.default_random_generator(&state)
	for round in 0 ..< 60 {
		size := [2]f64{300 + rand.float64() * 400, 350 + rand.float64() * 500}
		blocks := make([dynamic]pdf.Prose_Block, context.temp_allocator)
		wanted := make([dynamic]string, context.temp_allocator)
		blanks := make([dynamic]bool, context.temp_allocator) // it can have lines that are not seen
		for index in 0 ..< 40 + rand.int_max(60) {
			block := pdf.Prose_Block{gap = rand.int_max(3)}
			words := 1 + rand.int_max(120)
			has_blanks := rand.int_max(3) == 0
			switch rand.int_max(10) {
			case 0, 1:
				block.kind, block.level, block.gap = .Heading, 1 + rand.int_max(4), 1
				block.is_entry = true
				words = 1 + rand.int_max(6)
			case 2: block.kind, block.gap = .Code, 1
			case 3: block.left, block.marker, block.gap = 3 * (1 + rand.int_max(3)), "•", 0
			case 4: block.left, block.bars, block.gap = 2, 1, 1
			case 5, 6:
				block.kind, block.table, block.gap = .Row, 1 + index / 4, 0
				words = 1 + rand.int_max(12)
			}
			b := strings.builder_make(context.temp_allocator)
			if has_blanks {
				strings.write_string(&b, rand.choice(BLANKS))
			}
			for word in 0 ..< words {
				text := fmt.tprintf("%da%d", index, word)
				append(&wanted, text)
				between := "\n" if block.kind == .Code && word % 5 == 0 else " "
				if has_blanks && rand.int_max(4) == 0 {
					between = rand.choice(BLANKS)
				}
				if block.kind == .Row && word % 4 == 0 {
					between = fmt.tprintf("%s│%s", between, between)
				}
				// a part of a word that looks different does not end it
				fmt.sbprintf(&b, "%s%s%s", "" if word == 0 else between, "*" if rand.int_max(9) == 0 else "_" if rand.int_max(9) == 0 else "", text)
			}
			if has_blanks {
				strings.write_string(&b, rand.choice(BLANKS))
			}
			block.text = strings.to_string(b)
			append(&blocks, block)
			append(&blanks, has_blanks)
		}
		if !test_write(t, r, blocks[:], size, fmt.tprintf("round %d", round)) {
			return
		}
		found := words_read(t, r, size)
		at := 0
		lines := make([][dynamic][2]f32, len(blocks), context.temp_allocator) // the page and the place of each line
		for &line in lines {
			line.allocator = context.temp_allocator
		}
		last_block := -1
		for seen in found {
			if seen.word == "•" {
				continue
			}
			if !testing.expectf(t, at < len(wanted) && seen.word == wanted[at], "round %d: %q is not the next word", round, seen.word) {
				return
			}
			at += 1
			testing.expectf(t, seen.box[0] > pdf.PROSE_EDGE - 2 && seen.box[2] < f32(size.x) - pdf.PROSE_EDGE + 3 && seen.box[1] > pdf.PROSE_EDGE - 6 && seen.box[3] < f32(size.y) - pdf.PROSE_EDGE + 6, "round %d: %q is at %v of %v", round, seen.word, seen.box, size)
			index := 0
			for c in seen.word {
				if c == 'a' {
					break
				}
				index = index * 10 + int(c - '0')
			}
			here := [2]f32{f32(seen.page), seen.box[3]}
			if count := len(lines[index]); count == 0 || lines[index][count - 1].x != here.x || abs(lines[index][count - 1].y - here.y) > 6 {
				append(&lines[index], here)
			}
			last_block = index
		}
		testing.expect_value(t, at, len(wanted))
		testing.expect_value(t, last_block, len(blocks) - 1)
		for line, index in lines {
			first, last := line[0].x, line[len(line) - 1].x
			if blocks[index].kind == .Heading {
				testing.expectf(t, first == last, "round %d: heading %d is on two pages", round, index)
				if index + 1 < len(blocks) {
					testing.expectf(t, lines[index + 1][0].x == last, "round %d: heading %d stands alone at the end of page %v", round, index, last + 1)
				}
			}
			if first == last || blanks[index] {
				continue
			}
			at_start, at_end := 0, 0
			for place in line {
				at_start += 1 if place.x == first else 0
				at_end += 1 if place.x == last else 0
			}
			testing.expectf(t, at_start >= 2 && at_end >= 2, "round %d: block %d has %d lines on its first page and %d on its last", round, index, at_start, at_end)
		}
		free_all(context.temp_allocator)
	}
}

@(test)
prose_lays_out_tables :: proc(t: ^testing.T) {
	r := test_make()
	defer test_free(r)
	LONG :: "a long remark that goes over several lines of its cell and stays in it"
	blocks := make([dynamic]pdf.Prose_Block, context.temp_allocator)
	append(&blocks, pdf.Prose_Block{kind = .Heading, level = 1, text = "Stock", is_entry = true})
	append(&blocks, pdf.Prose_Block{kind = .Row, table = 1, gap = 1, text = "*Ware* │ *Price* │ *Remark*"})
	for i in 0 ..< 60 {
		append(&blocks, pdf.Prose_Block{kind = .Row, table = 1, text = fmt.tprintf("ware%d │ %d.50 │ %s", i, i, LONG if i % 3 == 0 else "none")})
	}
	append(&blocks, pdf.Prose_Block{kind = .Row, gap = 1, text = strings.repeat("x │ ", 20, context.temp_allocator)}) // too many cells
	append(&blocks, pdf.Prose_Block{kind = .Row, gap = 1, table = 2, text = fmt.tprintf("%s │ %s", strings.repeat("long", 100, context.temp_allocator), strings.repeat("w ", 4000, context.temp_allocator))}) // longer than a page
	size := [2]f64{330, 500}
	if !test_write(t, r, blocks[:], size, "tables") {
		return
	}
	column: [3]f32
	rows, remarks, letters, short := 0, 0, 0, 0
	for seen in words_read(t, r, size) {
		testing.expectf(t, seen.box[2] < f32(size.x) - pdf.PROSE_EDGE + 3 && seen.box[3] < f32(size.y) - pdf.PROSE_EDGE + 6, "%q is at %v", seen.word, seen.box)
		letters += len(seen.word) if strings.contains(seen.word, "long") && len(seen.word) > 4 else 0
		short += 1 if seen.word == "w" else 0
		switch {
		case seen.word == "Ware":   column[0] = seen.box[0]
		case seen.word == "Price":  column[1] = seen.box[0]
		case seen.word == "Remark": column[2] = seen.box[0]
		case strings.has_prefix(seen.word, "ware"):
			testing.expect(t, abs(seen.box[0] - column[0]) < 0.6)
			rows += 1
		case strings.has_suffix(seen.word, ".50"): testing.expect(t, abs(seen.box[0] - column[1]) < 0.6)
		case seen.word == "none", seen.word == "remark":
			testing.expect(t, seen.box[0] > column[2] - 0.6)
			remarks += 1
		}
	}
	testing.expect_value(t, rows, 60)
	testing.expect_value(t, remarks, 60)
	testing.expect_value(t, short, 4000)
	testing.expect(t, letters >= 390, "a part of the long word is missing")
}

// No step takes much longer than it was asked to, whatever the text is made of.
@(test)
prose_steps_are_short :: proc(t: ^testing.T) {
	r := test_make()
	defer test_free(r)
	LETTERS :: 10_000
	rows := make([]pdf.Prose_Block, 5000, context.temp_allocator)
	for &row, i in rows {
		row = {kind = .Row, table = 1, text = fmt.tprintf("%d │ a few words │ and some more", i)}
	}
	code := strings.repeat("if a { b() }\n", 20_000, context.temp_allocator)
	for blocks in ([][]pdf.Prose_Block{rows, {{kind = .Heading, level = 1, text = "Code"}, {kind = .Code, text = code}}, {{text = code}}}) {
		r.blocks = blocks
		source := pdf.Prose_Source{r, len(blocks), block_get, look_plain}
		fonts := fonts_begin(r, "")
		pdf.prose_begin(&r.prose, &r.paper, pdf.PAPER_A4, fonts, "", 0)
		steps := 0
		for !pdf.prose_step(&r.prose, source, LETTERS) {
			testing.expectf(t, r.prose.credit > -2 * LETTERS, "a step was %d letters too long", -r.prose.credit)
			steps += 1
		}
		testing.expect(t, steps > 10)
	}
}

@(private = "file")
look_plain :: proc "contextless" (user_ptr: rawptr, index, at: int) -> pdf.Prose_Look {
	return {{}, len((^Prose_Test)(user_ptr).blocks[index].text), ""}
}

// Lines that begin with blanks, or have nothing else, are lines like the others.
@(test)
prose_takes_lines_of_blanks :: proc(t: ^testing.T) {
	r := test_make()
	defer test_free(r)
	texts := []string{"a\n  \nb", "  \na\nb", "a\nb\n  ", "a\n \n   b  ", "  a\n\n  b", "a\nb", "\n\na b"}
	for text in texts {
		for kind in ([]pdf.Prose_Kind{.Paragraph, .Code, .Heading, .Row}) {
			row := fmt.tprintf("a │ %s", text)
			if !test_write(t, r, {{kind = kind, level = 1, table = 1, text = row if kind == .Row else text}}, pdf.PAPER_A4, "blanks") {
				return
			}
			words := words_read(t, r, pdf.PAPER_A4)
			testing.expectf(t, len(words) == (3 if kind == .Row else 2), "%v %q: %v", kind, text, words)
		}
	}
}

@(test)
prose_shows_the_marker_of_an_empty_item :: proc(t: ^testing.T) {
	r := test_make()
	defer test_free(r)
	if test_write(t, r, {{marker = "□", left = 3, text = "a"}, {marker = "□", left = 3, text = " "}, {marker = "✓", left = 3}, {text = "b"}}, pdf.PAPER_A4, "markers") {
		words := words_read(t, r, pdf.PAPER_A4)
		testing.expectf(t, len(words) == 5 && words[2].word == "□" && words[3].word == "✓" && words[3].box[1] > words[2].box[1] + 10, "%v", words)
	}
}

@(test)
prose_takes_anything :: proc(t: ^testing.T) {
	r := test_make()
	defer test_free(r)

	source := pdf.Prose_Source{r, 0, block_get, look_get}
	testing.expect_value(t, pdf.prose_pages(&r.prose, &r.paper, source, pdf.PAPER_A4, fonts_begin(r, "")), 0)
	state := rand.create(31)
	context.random_generator = rand.default_random_generator(&state)
	for _ in 0 ..< 40 {
		blocks := make([]pdf.Prose_Block, 30, context.temp_allocator)
		for &block in blocks {
			text := make([]u8, rand.int_max(400), context.temp_allocator)
			for &c in text {
				c = u8(rand.int_max(256))
			}
			block = {
				kind       = rand.choice_enum(pdf.Prose_Kind),
				level      = rand.int_max(9),
				text       = string(text),
				marker     = "漢.",
				left       = rand.int_max(300),
				bars       = rand.uint32(),
				gap        = rand.int_max(9),
				table      = rand.int_max(2),
				opens_page = rand.int_max(9) == 0,
				is_entry   = true,
				size       = {rand.float64() * 2000 - 10, rand.float64() * 2000 - 10},
			}
		}
		size := [2]f64{140 + rand.float64() * 300, 150 + rand.float64() * 300}
		if !test_write(t, r, blocks, size, "anything") {
			return
		}
		free_all(context.temp_allocator)
	}
}