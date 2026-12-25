package tests

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import draw "lib:draw"
import font "lib:font"
import pdf "lib:pdf"

PAPER_LINES :: [?]string {
	"Hello, world! (x) <y> \\ 100 % & more",
	"Ångström façade naïve Größe Łódź İstanbul",
	"Latin A, Cyrillic А, Greek Α; non-breaking‑hyphen and - and −",
	"Ελληνικά, Русский текст, €1.234,50 “quoted” … →",
	"No glyph: 漢字 😀 here",
}

// One of everything
paper_make :: proc(p: ^pdf.Paper, file: ^Paper_File) -> pdf.Paper_Error {
	pdf.paper_begin(p, paper_file_put, file, "A “title” with 😀", "de-CH")
	fonts: [len(SUBSET_FONTS)]int
	for bytes, i in SUBSET_FONTS {
		fonts[i] = pdf.paper_font(p, bytes)
	}
	pixels: [6 * 5]u32
	for &pixel, i in pixels {
		pixel = 0x40FF_0000 if i % 6 < 3 else 0xFF00_00FF
	}
	solid := pdf.paper_picture_new(p, pixels[:], 5, 5, 6, false)
	clear := pdf.paper_picture_new(p, pixels[:], 5, 5, 6, true)
	for page in 0 ..< 5 {
		pdf.paper_page(p, 612 if page % 2 == 0 else 792, 792 if page % 2 == 0 else 612)
		pdf.paper_entry(p, min(page, 3) if page != 4 else 1, fmt.tprintf("Part %d, größer", page + 1), 50 + 10 * f64(page))
		for line, i in PAPER_LINES {
			pdf.paper_text(p, fonts[(page + i) % len(fonts)], 10 + f64(i), 72, 100 + 20 * f64(i), 0x336699 if i == 1 else 0, line)
		}
		pdf.paper_link(p, 100, 200, 50, 12, "https://example.org/a b?ä=(1)")
		pdf.paper_link(p, 10, 20, 30, 40, "mailto:x")
		pdf.paper_rect(p, 72, 300, 100, 50, 0xFF8000)
		pdf.paper_line(p, 72, 400, 172, 400, 2, 0x00FF00)
		ops: [16]draw.Path_Op
		points: [32][2]f64
		path := draw.path_open(ops[:], points[:])
		draw.move_to(&path, 300, 300)
		draw.quad_to(&path, 400, 300, 400, 400)
		draw.cubic_to(&path, 380, 420, 320, 420, 300, 400)
		draw.path_close(&path)
		pdf.paper_fill(p, &path, 0x800080)
		pdf.paper_stroke(p, &path, 3, 0)
		pdf.paper_picture(p, solid, 72, 420, 50, 50)
		pdf.paper_picture(p, clear, 172, 420, 50, 50)
		pdf.paper_page_end(p)
	}
	return pdf.paper_end(p)
}

@(test)
paper_reads_back :: proc(t: ^testing.T) {
	p, d := new(pdf.Paper), new(pdf.Document)
	memory := make([]u8, pdf.MEMORY_BYTES_GOOD)
	files: [2]Paper_File
	defer {
		free(p)
		free(d)
		delete(memory)
		delete(files[0].bytes)
		delete(files[1].bytes)
	}
	for &file, i in files {
		slice.fill(slice.bytes_from_ptr(p, size_of(p^)), 0xAA if i == 0 else 0x55) // it needs no zeroes
		file.bytes = make([]u8, 4 << 20)
		testing.expect_value(t, paper_make(p, &file), pdf.Paper_Error.None)
	}
	file := files[0].bytes[:files[0].count]
	testing.expect(t, slice.equal(file, files[1].bytes[:files[1].count]), "the same calls made other bytes")
	if path := os.get_env("PAPER_OUT", context.temp_allocator); path != "" { // for other readers
		_ = os.write_entire_file(path, file)
	}

	testing.expect_value(t, pdf.open(d, file, memory), pdf.Error.None)
	testing.expect(t, !d.is_rebuilt)
	testing.expect_value(t, len(d.pages), 5)
	buffer: [256]u8
	testing.expect_value(t, pdf.info(d, .Title, buffer[:]), "A “title” with 😀")
	chars := make([]pdf.Char, 1000, context.temp_allocator)
	for page in 0 ..< 5 {
		testing.expect_value(t, pdf.page_size(d, page), [2]f32{612, 792} if page % 2 == 0 else [2]f32{792, 612})
		text, error := pdf_text(d, page)
		testing.expect_value(t, error, pdf.Error.None)
		lines := PAPER_LINES
		testing.expect_value(t, text, strings.join(lines[:], "\n", context.temp_allocator))
		count, _ := pdf.page_text(d, page, chars)
		line, at := 0, f64(72)
		for c in chars[:count] {
			if c.letter == '\n' {
				line, at = line + 1, 72
				continue
			}
			size := 10 + f64(line)
			width := pdf.paper_text_width(p, (page + line) % len(SUBSET_FONTS) + 1, size, fmt.tprint(c.letter))
			testing.expectf(t, abs(f64(c.box.x0) - at) < 0.05 && abs(f64(c.box.x1) - at - width) < 0.05, "%v is at %v and not %v", c.letter, c.box, at)
			testing.expect(t, f64(c.box.y0) < 100 + 20 * f64(line) && f64(c.box.y1) >= 100 + 20 * f64(line))
			at += width
		}
		walk := pdf.links_begin(d, page)
		link, ok := pdf.link_next(d, &walk, buffer[:])
		testing.expect(t, ok)
		testing.expect_value(t, link.uri, "https://example.org/a%20b?%C3%A4=(1)")
		testing.expect_value(t, [4]int{int(link.box.x0 + 0.5), int(link.box.y0 + 0.5), int(link.box.x1 + 0.5), int(link.box.y1 + 0.5)}, [4]int{100, 200, 150, 212})
		link, ok = pdf.link_next(d, &walk, buffer[:])
		testing.expect_value(t, link.uri, "mailto:x")
		pdf.links_end(&walk)
	}
	outline := pdf.outline_begin(d)
	for level, i in ([]int{0, 1, 2, 3, 1}) {
		entry, ok := pdf.outline_next(d, &outline, buffer[:])
		testing.expect(t, ok)
		testing.expect_value(t, entry.title, fmt.tprintf("Part %d, größer", i + 1))
		testing.expect_value(t, entry.level, level)
		testing.expect_value(t, entry.target.page, i)
		testing.expect(t, abs(entry.target.y - 50 - 10 * f32(i)) < 0.01)
	}
	_, more := pdf.outline_next(d, &outline, buffer[:])
	testing.expect(t, !more)
}

@(test)
paper_ends_in_an_error :: proc(t: ^testing.T) {
	p := new(pdf.Paper)
	bytes := make([]u8, 8 << 20)
	defer {
		free(p)
		delete(bytes)
	}
	file := Paper_File{bytes, 0}
	testing.expect_value(t, paper_make(p, &file), pdf.Paper_Error.None)
	whole := file.count
	for room := 0; room < whole; room += 997 {
		file = {bytes[:room], 0}
		testing.expect_value(t, paper_make(p, &file), pdf.Paper_Error.Not_Written)
	}
	begin :: proc(p: ^pdf.Paper, file: ^Paper_File, bytes: []u8) {
		file^ = {bytes, 0}
		pdf.paper_begin(p, paper_file_put, file, "", "")
	}
	begin(p, &file, bytes)
	testing.expect_value(t, pdf.paper_end(p), pdf.Paper_Error.Bad_Page)
	begin(p, &file, bytes)
	pdf.paper_page(p, 612, 792)
	testing.expect_value(t, pdf.paper_end(p), pdf.Paper_Error.Bad_Page)
	begin(p, &file, bytes)
	pdf.paper_page(p, transmute(f64)u64(0x7FF8_0000_0000_0000), 792)
	testing.expect_value(t, pdf.paper_end(p), pdf.Paper_Error.Bad_Page)
	begin(p, &file, bytes)
	testing.expect_value(t, pdf.paper_font(p, bytes[:100]), 0)
	testing.expect_value(t, pdf.paper_end(p), pdf.Paper_Error.Bad_Font)

	sealed := slice.clone(SUBSET_FONTS[1])
	defer delete(sealed)
	os2 := font.table_find(sealed, "OS/2")
	os2[9] = 2
	begin(p, &file, bytes)
	testing.expect_value(t, pdf.paper_font(p, sealed), 0)
	testing.expect_value(t, pdf.paper_end(p), pdf.Paper_Error.Font_Forbidden)

	begin(p, &file, bytes)
	sans := pdf.paper_font(p, SUBSET_FONTS[1])
	pdf.paper_page(p, 612, 792)
	for letter in rune(0x4E00) ..< 0x4E00 + 9000 {
		pdf.paper_text(p, sans, 9, 1, 9, 0, fmt.tprint(letter))
	}
	pdf.paper_page_end(p)
	testing.expect_value(t, pdf.paper_end(p), pdf.Paper_Error.Too_Many_Letters)

	begin(p, &file, bytes)
	for _ in 0 ..= pdf.PAPER_PAGES_MOST {
		pdf.paper_page(p, 612, 792)
		pdf.paper_page_end(p)
	}
	testing.expect_value(t, pdf.paper_end(p), pdf.Paper_Error.Too_Long)

	// Places that are nowhere do not make a file that nobody can read.
	begin(p, &file, bytes)
	sans = pdf.paper_font(p, SUBSET_FONTS[1])
	pdf.paper_page(p, 612, 792)
	nowhere := transmute(f64)u64(0x7FF0_0000_0000_0000)
	pdf.paper_text(p, sans, nowhere, -nowhere, nowhere - nowhere, 0, "x")
	pdf.paper_rect(p, 1e300, 1, -1e300, 1, 0)
	pdf.paper_page_end(p)
	testing.expect_value(t, pdf.paper_end(p), pdf.Paper_Error.None)
	d := new(pdf.Document)
	memory := make([]u8, pdf.MEMORY_BYTES_LEAST)
	defer {
		free(d)
		delete(memory)
	}
	testing.expect_value(t, pdf.open(d, bytes[:file.count], memory), pdf.Error.None)
	_, error := pdf_text(d, 0)
	testing.expect_value(t, error, pdf.Error.None)
}
// A letter that one font lacks comes from another, in the middle of a line, and counts with its own width.
@(test)
paper_takes_letters_from_another_font :: proc(t: ^testing.T) {
	p, d := new(pdf.Paper), new(pdf.Document)
	bytes, memory := make([]u8, 1 << 20), make([]u8, pdf.MEMORY_BYTES_LEAST)
	defer {
		free(p)
		free(d)
		delete(bytes)
		delete(memory)
	}
	file := Paper_File{bytes, 0}
	pdf.paper_begin(p, paper_file_put, &file, "", "")
	mono := pdf.paper_font(p, SUBSET_FONTS[0])
	sans := pdf.paper_font(p, SUBSET_FONTS[1], mono)
	TEXT :: "⟶ a ✓ b ⟶"
	testing.expect(t, !pdf.paper_has_letter(p, sans, '✓') && pdf.paper_has_letter(p, mono, '✓'))
	pdf.paper_page(p, 612, 792)
	pdf.paper_text(p, sans, 20, 50, 100, 0, TEXT)
	pdf.paper_text(p, sans, 20, 50, 130, 0, "c")
	pdf.paper_page_end(p)
	testing.expect_value(t, pdf.paper_end(p), pdf.Paper_Error.None)
	testing.expect_value(t, pdf.open(d, bytes[:file.count], memory), pdf.Error.None)
	text, _ := pdf_text(d, 0)
	testing.expect_value(t, text, TEXT + "\nc")
	chars: [32]pdf.Char
	_, _ = pdf.page_text(d, 0, chars[:])
	last := chars[strings.rune_count(TEXT) - 1]
	testing.expect_value(t, last.letter, '⟶')
	testing.expect(t, abs(f64(last.box.x1) - 50 - pdf.paper_text_width(p, sans, 20, TEXT)) < 0.05)
}
