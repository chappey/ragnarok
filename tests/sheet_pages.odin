package tests

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "lib:calc"
import pdf "lib:pdf"
import "lib:sheet"

// What stands on which page when a sheet is made into a PDF, read back by the reader.

Sheet_Pages :: struct {
	plan:   sheet.Page_Plan,
	chart:  sheet.Chart_Data,
	paper:  pdf.Paper,
	reader: pdf.Document,
	file:   Paper_File,
	memory: []u8,
}

sheet_pages_make :: proc() -> ^Sheet_Pages {
	r := new(Sheet_Pages)
	r.file.bytes = make([]u8, 32 << 20)
	r.memory = make([]u8, pdf.MEMORY_BYTES_GOOD)
	return r
}

sheet_pages_free :: proc(r: ^Sheet_Pages) {
	delete(r.file.bytes)
	delete(r.memory)
	free(r)
}

// Makes the pages, and says whether they are there.
sheet_pages_write :: proc(t: ^testing.T, s: ^sheet.Sheet, r: ^Sheet_Pages, size: [2]f64, name: string) -> bool {
	r.file.count = 0
	sheet.compute_go(s, max(int))
	sheet.pages_plan(s, &r.plan, size)
	pdf.paper_begin(&r.paper, paper_file_put, &r.file, name, "")
	mono := pdf.paper_font(&r.paper, SUBSET_FONTS[0])
	sans := pdf.paper_font(&r.paper, SUBSET_FONTS[1], mono)
	strong := pdf.paper_font(&r.paper, SUBSET_FONTS[2], mono)
	for !sheet.pages_step(s, &r.plan, &r.chart, &r.paper, {sans, strong}, name, true) {
	}
	testing.expect_value(t, pdf.paper_end(&r.paper), pdf.Paper_Error.None)
	file := r.file.bytes[:r.file.count]
	if folder := os.get_env("SHEET_PAGES_OUT", context.temp_allocator); folder != "" {
		_ = os.write_entire_file(fmt.tprintf("%s/%s.pdf", folder, name), file)
	}
	return testing.expect_value(t, pdf.open(&r.reader, file, r.memory), pdf.Error.None) && testing.expect_value(t, len(r.reader.pages), r.plan.pages)
}

// The texts of a page with where each begins
sheet_pages_words :: proc(t: ^testing.T, r: ^Sheet_Pages, page: int) -> (words: [dynamic]string, places: [dynamic][2]f32) {
	words.allocator, places.allocator = context.temp_allocator, context.temp_allocator
	chars := make([]pdf.Char, 1 << 16, context.temp_allocator)
	count, error := pdf.page_text(&r.reader, page, chars)
	testing.expect_value(t, error, pdf.Error.None)
	b := strings.builder_make(context.temp_allocator)
	begun: [2]f32
	for c, i in chars[:count + 1] {
		// A blank that the reader has made up between two cells is wider than one within a text
		is_end := i == count || c.letter == '\n' || c.letter == ' ' && c.box.x1 - c.box.x0 > 3.5
		if !is_end {
			if strings.builder_len(b) == 0 {
				begun = {f32(c.box.x0), f32(c.box.y0)}
			}
			strings.write_rune(&b, c.letter)
		} else if text := strings.trim_space(strings.to_string(b)); text != "" {
			append(&words, strings.clone(text, context.temp_allocator))
			append(&places, begun)
			strings.builder_reset(&b)
		}
	}
	return
}

@(test)
sheet_pages_have_every_cell_once :: proc(t: ^testing.T) {
	s, r := sheet_make(), sheet_pages_make()
	defer sheet_free(s)
	defer sheet_pages_free(r)
	COLUMNS, ROWS :: 14, 130
	sheet.step_begin(s, {})
	for row in 0 ..< i32(ROWS) {
		for column in 0 ..< i32(COLUMNS) {
			text := fmt.tprintf("%c%d", rune('a' + column), row + 1) if row == 0 || column == 0 else fmt.tprint(row * 100 + column)
			sheet.source_set(s, {column, row}, text)
		}
	}
	sheet.settings_set(s, {frozen = {1, 1}})
	testing.expect(t, sheet.step_end(s))
	for size, which in ([][2]f64{pdf.PAPER_A4, pdf.PAPER_LETTER.yx}) {
		if !sheet_pages_write(t, s, r, size, "every_cell" if which == 0 else "every_cell_across") {
			return
		}
		testing.expect_value(t, r.plan.cut, 0)
		seen: [ROWS][COLUMNS]int
		for page in 0 ..< r.plan.pages {
			words, places := sheet_pages_words(t, r, page)
			testing.expect_value(t, words[0], "every_cell" if which == 0 else "every_cell_across")
			testing.expect_value(t, words[1], fmt.tprintf("%d / %d", page + 1, r.plan.pages))
			for word, i in words[2:] {
				at := places[i + 2]
				testing.expectf(t, at.x >= 42 && at.x < f32(size.x) - 42 && at.y > 50 && at.y < f32(size.y) - 50, "%q is at %v", word, at)
				row, column := 0, 0
				if word[0] >= 'a' {
					column = int(word[0] - 'a')
					for c in word[1:] {
						row = row * 10 + int(c - '0')
					}
					row -= 1
				} else {
					value := 0
					for c in word {
						value = value * 10 + int(c - '0')
					}
					row, column = value / 100, value % 100
				}
				seen[row][column] += 1
			}
			testing.expect_value(t, words[2], "a1")
			testing.expect(t, abs(places[2].x - 45.5) < 0.1)
			free_all(context.temp_allocator)
		}
		for line, row in seen {
			for count, column in line {
				wanted := 1
				if row == 0 {
					wanted *= r.plan.down
				}
				if column == 0 {
					wanted *= r.plan.parts
				}
				testing.expectf(t, count == wanted, "row %d, column %d is there %d times and not %d", row, column, count, wanted)
			}
		}
	}
}

@(test)
sheet_pages_show_what_the_window_does :: proc(t: ^testing.T) {
	s, r := sheet_make(), sheet_pages_make()
	defer sheet_free(s)
	defer sheet_pages_free(r)
	sheet.step_begin(s, {})
	rows := [][]string {
		{"Ware", "Preis", "Menge", "Summe", "Bemerkung"},
		{"Käse → Ж 漢", "4.5", "3", "=B2*C2", "a long remark that goes over the cells beside it until the paper ends, and that is somewhere here in the middle of it"},
		{"A name that is far too long for its cell", "1", "2", "=B3*C3", "first\nsecond"},
		{"Mead", "1234.5", "=1/0", "TRUE", "short"},
	}
	for row, y in rows {
		for text, x in row {
			sheet.source_set(s, {i32(x), i32(y)}, text)
		}
	}
	sheet.format_set(s, {{1, 1}, {1, 3}}, {.Euro, 2})
	sheet.width_set(s, 0, 16)
	sheet.settings_set(s, {frozen = {0, 1}, chart = .Bars, chart_range = {{0, 0}, {3, 2}}})
	testing.expect(t, sheet.step_end(s))
	if !sheet_pages_write(t, s, r, pdf.PAPER_A4, "looks") {
		return
	}
	testing.expect_value(t, r.plan.pages, 2)
	words, _ := sheet_pages_words(t, r, 0)
	wanted := []string{"looks", "1 / 2", "Ware", "Preis", "Menge", "Summe", "Bemerkung", "Käse → Ж 漢", "€4.50", "3", "13.5", "a long remark"}
	for text, i in wanted {
		testing.expectf(t, strings.has_prefix(words[i], text), "%q and not %q", words[i], text)
	}
	all := strings.join(words[:], "|", context.temp_allocator)
	testing.expect(t, strings.contains(all, "A name that"))
	testing.expect(t, strings.contains(all, "first…") && !strings.contains(all, "second"))
	testing.expect(t, strings.contains(all, "€1,234.50|#DIV/0!|TRUE|short"), all)
	testing.expect_value(t, r.plan.cut, 3)

	// Lines, with a hole in one and a point alone
	sheet.step_begin(s, {})
	for i in 0 ..< i32(40) {
		sheet.source_set(s, {6, i}, fmt.tprint(1990 + i))
		if i != 10 && i != 12 {
			sheet.source_set(s, {7, i}, fmt.tprint((i * i) % 37 - 12))
		}
		sheet.source_set(s, {8, i}, fmt.tprint(i))
	}
	sheet.settings_set(s, {chart = .Lines, chart_range = {{6, 0}, {8, 39}}})
	testing.expect(t, sheet.step_end(s))
	if sheet_pages_write(t, s, r, pdf.PAPER_A4.yx, "lines") {
		words, _ = sheet_pages_words(t, r, r.plan.pages - 1)
		all = strings.join(words[:], "|", context.temp_allocator)
		testing.expect(t, strings.contains(all, "1990") && strings.contains(all, "H") && strings.contains(all, "I"), all)
	}
}

@(test)
sheet_pages_are_of_all_sheets :: proc(t: ^testing.T) {
	s, r := sheet_make(), sheet_pages_make()
	defer sheet_free(s)
	defer sheet_pages_free(r)
	file := strings.builder_make(context.temp_allocator)
	strings.write_string(&file, "sheet 2\nshow Two\ntab blank\ntab One\nfreeze 0 1\nA1 name\n")
	for row in 2 ..= 60 {
		fmt.sbprintf(&file, "A%d %d\n", row, row)
	}
	strings.write_string(&file, "tab also blank\ntab Two\nchart bars A1:A2\nA1 =One!A2\nA2 5\ntab end\nchart lines A1:A3\nA1 1\nA2 =Two!A2\nA3 9\n")
	error, _ := sheet.file_read(s, transmute([]u8)strings.to_string(file))
	testing.expect_value(t, error, sheet.Read_Error.None)
	if sheet_pages_write(t, s, r, pdf.PAPER_A4, "all.sheet") && testing.expect_value(t, r.plan.pages, 6) {
		for wanted, page in ([6]string{"One|all.sheet|1 / 6|name|2|3|", "One|all.sheet|2 / 6|name|50|", "Two|all.sheet|3 / 6|2|5", "Two|all.sheet|4 / 6|", "end|all.sheet|5 / 6|1|5|9", "end|all.sheet|6 / 6|"}) {
			words, _ := sheet_pages_words(t, r, page)
			all := strings.join(words[:], "|", context.temp_allocator)
			testing.expectf(t, strings.has_prefix(all, wanted), "page %d: %s", page, all)
		}
		outline := pdf.outline_begin(&r.reader)
		for wanted in ([3]string{"One 0", "Two 2", "end 4"}) {
			buffer: [64]u8
			entry, _ := pdf.outline_next(&r.reader, &outline, buffer[:])
			testing.expect_value(t, fmt.tprintf("%s %d", entry.title, entry.target.page), wanted)
		}
	}
	testing.expect_value(t, sheet.tab_name(s.tab), "Two")
	sheet.pages_plan(s, &r.plan, pdf.PAPER_A4, s.tab)
	testing.expect_value(t, r.plan.pages, 2)
}

@(test)
sheet_pages_leave_out_what_is_blank :: proc(t: ^testing.T) {
	s, r := sheet_make(), sheet_pages_make()
	defer sheet_free(s)
	defer sheet_pages_free(r)
	sheet.pages_plan(s, &r.plan, pdf.PAPER_A4)
	testing.expect_value(t, r.plan.pages, 0)
	sheet.step_begin(s, {})
	sheet.source_set(s, {0, 0}, "first")
	sheet.source_set(s, {40, 3000}, "last")
	sheet.step_end(s)
	if sheet_pages_write(t, s, r, pdf.PAPER_A4, "blank") {
		testing.expect_value(t, r.plan.pages, 2)
		words, _ := sheet_pages_words(t, r, 1)
		testing.expect_value(t, words[2], "last")
	}
	// More frozen than a page has room for, and a column wider than a page
	sheet.step_begin(s, {})
	for column in 0 ..< i32(20) {
		sheet.source_set(s, {column, 5}, "x")
		sheet.width_set(s, int(column), 200)
	}
	sheet.settings_set(s, {frozen = {20, 20}})
	sheet.step_end(s)
	if sheet_pages_write(t, s, r, {200, 150}, "small") {
		testing.expect_value(t, r.plan.held, calc.Cell{})
		testing.expect_value(t, r.plan.pages, 22)
	}
	sheet.step_begin(s, {})
	sheet.source_set(s, {calc.COLUMNS_MOST - 1, calc.ROWS_MOST - 1}, "end")
	sheet.settings_set(s, {})
	sheet.step_end(s)
	sheet.pages_plan(s, &r.plan, {200, 150})
	testing.expect(t, r.plan.is_too_long && r.plan.pages == 0)
}