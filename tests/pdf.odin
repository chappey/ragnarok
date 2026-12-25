package tests

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "lib:draw"
import pdf "lib:pdf"

// Two pages, the second one on its side. ISO 32000-1, 7.5
pdf_make :: proc() -> []u8 {
	b := strings.builder_make(context.temp_allocator)
	offsets: [dynamic]int
	offsets.allocator = context.temp_allocator
	object :: proc(b: ^strings.Builder, offsets: ^[dynamic]int, text: string) {
		append(offsets, strings.builder_len(b^))
		fmt.sbprintf(b, "%d 0 obj\n%s\nendobj\n", len(offsets), text)
	}
	contents :: proc(text: string) -> string {
		return fmt.tprintf("<< /Length %d >>\nstream\n%s\nendstream", len(text), text)
	}
	strings.write_string(&b, "%PDF-1.4\n")
	object(&b, &offsets, "<< /Type /Catalog /Pages 2 0 R >>")
	object(&b, &offsets, "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> >>")
	object(&b, &offsets, "<< /Type /Page /Parent 2 0 R /Contents 6 0 R >>")
	object(&b, &offsets, "<< /Type /Page /Parent 2 0 R /Rotate 90 /Contents 7 0 R >>")
	object(&b, &offsets, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
	object(&b, &offsets, contents("BT /F1 24 Tf 72 700 Td (Hello \\(World\\)) Tj 0 -40 Td <4F64696E> Tj ET"))
	object(&b, &offsets, contents("q 1 0 0 RG 10 10 m 100 100 l S Q BT /F1 12 Tf 72 700 Td [(T) 20 (wo)] TJ ET"))
	xref := strings.builder_len(b)
	fmt.sbprintf(&b, "xref\n0 %d\n0000000000 65535 f \n", len(offsets) + 1)
	for offset in offsets {
		fmt.sbprintf(&b, "%010d 00000 n \n", offset)
	}
	fmt.sbprintf(&b, "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(offsets) + 1, xref)
	return b.buf[:]
}

pdf_text :: proc(d: ^pdf.Document, page: int) -> (text: string, error: pdf.Error) {
	chars := make([]pdf.Char, 1000, context.temp_allocator)
	count: int
	count, error = pdf.page_text(d, page, chars)
	b := strings.builder_make(context.temp_allocator)
	for c in chars[:count] {
		strings.write_rune(&b, c.letter)
	}
	return strings.trim_space(strings.to_string(b)), error
}

@(test)
pdf_reads_pages :: proc(t: ^testing.T) {
	d := new(pdf.Document)
	memory := make([]u8, pdf.MEMORY_BYTES_LEAST)
	defer {
		free(d)
		delete(memory)
	}
	testing.expect_value(t, pdf.open(d, pdf_make(), memory), pdf.Error.None)
	testing.expect_value(t, len(d.pages), 2)
	testing.expect_value(t, pdf.page_size(d, 0), [2]f32{612, 792})
	testing.expect_value(t, pdf.page_size(d, 1), [2]f32{792, 612})
	for wanted, page in ([]string{"Hello (World)\nOdin", "Two"}) {
		text, error := pdf_text(d, page)
		testing.expect_value(t, error, pdf.Error.None)
		testing.expect_value(t, text, wanted)
	}
	_, error := pdf_text(d, 2)
	testing.expect_value(t, error, pdf.Error.No_Page)
	testing.expect_value(t, pdf.open(d, transmute([]u8)string("no such thing"), memory), pdf.Error.Not_Pdf)
	testing.expect_value(t, pdf.open(d, nil, memory), pdf.Error.Not_Pdf)
}

// A page can take seconds, so whoever reads its letters is asked meanwhile, and can end it.
@(test)
pdf_text_can_be_stopped :: proc(t: ^testing.T) {
	d := new(pdf.Document)
	memory := make([]u8, pdf.MEMORY_BYTES_LEAST)
	defer {
		free(d)
		delete(memory)
	}
	contents := strings.concatenate({"BT /F1 9 Tf (Odin) Tj ", strings.repeat(" ", 2 << 20, context.temp_allocator), "(Thor) Tj ET"}, context.temp_allocator)
	file := fmt.tprintf("%%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1/Resources<</Font<</F1 4 0 R>>>>>>endobj\n3 0 obj<</Type/Page/Parent 2 0 R/Contents 5 0 R>>endobj\n4 0 obj<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>endobj\n5 0 obj<</Length %d>>stream\n%s\nendstream endobj\ntrailer<</Size 6/Root 1 0 R>>\n", len(contents), contents)
	testing.expect_value(t, pdf.open(d, transmute([]u8)file, memory), pdf.Error.None)
	chars: [64]pdf.Char
	left := max(int)
	stop :: proc "contextless" (left: rawptr) -> bool {
		(^int)(left)^ -= 1
		return (^int)(left)^ <= 0
	}
	count, error := pdf.page_text(d, 0, chars[:], stop, &left)
	testing.expect(t, count >= 8 && left < max(int) - 2)
	testing.expect_value(t, error, pdf.Error.None)
	left = 1
	count, error = pdf.page_text(d, 0, chars[:], stop, &left)
	testing.expect_value(t, count, 4)
	testing.expect_value(t, error, pdf.Error.Stopped)
}

// The first links count, however many a page says that it has. The last case is a page in a stream of objects.
@(test)
pdf_links_in_order :: proc(t: ^testing.T) {
	d := new(pdf.Document)
	memory := make([]u8, pdf.MEMORY_BYTES_LEAST)
	defer {
		free(d)
		delete(memory)
	}
	links := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 200 {
		fmt.sbprintf(&links, "<</Subtype/Text>><</Subtype/Link/Rect[%d 0 %d 10]/A<</S/URI/URI(http://a/%d)>>>>", i, i + 5, i)
	}
	page := fmt.tprintf("<</Type/Page/Parent 2 0 R/Annots[%s]>>", strings.to_string(links))
	HEAD :: "%PDF-1.5\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 600 800]>>endobj\n"
	for file in ([]string {
			fmt.tprintf("%s3 0 obj%sendobj\ntrailer<</Size 4/Root 1 0 R>>\n", HEAD, page),
			fmt.tprintf("%s4 0 obj<</Type/ObjStm/N 1/First 4/Length %d>>stream\n3 0 %s\nendstream endobj\ntrailer<</Size 5/Root 1 0 R>>\n", HEAD, 4 + len(page), page),
		}) {
		testing.expect_value(t, pdf.open(d, transmute([]u8)file, memory), pdf.Error.None)
		buffer: [64]u8
		used := d.arena.used
		walk := pdf.links_begin(d, 0)
		count := 0
		for link in pdf.link_next(d, &walk, buffer[:]) {
			testing.expect_value(t, link.uri, fmt.tprintf("http://a/%d", count))
			testing.expect_value(t, int(link.box.x0), count)
			count += 1
		}
		pdf.links_end(&walk)
		testing.expect_value(t, count, 200)
		testing.expect_value(t, d.arena.used, used)
	}
}

// Without its table of objects a file is searched for them. What is left of a page is shown.
@(test)
pdf_survives_damage :: proc(t: ^testing.T) {
	d := new(pdf.Document)
	memory := make([]u8, pdf.MEMORY_BYTES_LEAST)
	good := slice.clone(pdf_make())
	defer {
		free(d)
		delete(memory)
		delete(good)
	}
	end := strings.index(string(good), "xref\n0")
	testing.expect_value(t, pdf.open(d, good[:end], memory), pdf.Error.None)
	text, _ := pdf_text(d, 0)
	testing.expect_value(t, text, "Hello (World)\nOdin")

	dice: Dice
	for round in 0 ..< 1000 {
		bytes := slice.clone(good, context.temp_allocator)
		if round % 4 == 0 {
			bytes = bytes[:roll(&dice, len(bytes))]
		} else {
			damage(&dice, bytes)
		}
		if pdf.open(d, bytes, memory) == .None {
			for page in 0 ..< min(len(d.pages), 4) {
				pdf_text(d, page)
			}
		}
		free_all(context.temp_allocator)
	}
}

// Files that make `open` pass over the same bytes again and again. All of that has to count, as the sum is what ends it.
@(test)
pdf_open_counts_its_work :: proc(t: ^testing.T) {
	d := new(pdf.Document)
	memory := make([]u8, pdf.MEMORY_BYTES_LEAST)
	defer {
		free(d)
		delete(memory)
	}
	START :: "%PDF-1.5\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\n"
	work_of :: proc(d: ^pdf.Document, text: string, memory: []u8) -> int {
		pdf.open(d, transmute([]u8)text, memory)
		return pdf.WORK_OPEN - d.work
	}

	// Entries of no bytes. 7.5.8.2
	text := fmt.tprintf("%s9 0 obj<</Type/XRef/Size 10/Root 1 0 R/W[0 0 0]/Index[0 4000000000000000]/Length 3>>stream\nabc\nendstream endobj\nstartxref\n%d\n%%%%EOF", START, len(START))
	testing.expect(t, work_of(d, text, memory) < 100_000)

	// Dictionaries that are never closed: each goes up to the end.
	COUNT :: 2000
	text = fmt.tprintf("%s%s", START, strings.repeat("trailer<<", COUNT, context.temp_allocator))
	testing.expect(t, work_of(d, text, memory) > COUNT * COUNT * len("trailer<<") / 2)

	// A table that names itself as the one before, 4096 times, with much in front of it or in its trailer
	LONG :: 2000
	long := strings.repeat(" ", LONG, context.temp_allocator)
	for parts in ([][2]string{{long, ""}, {"", long}}) {
		text = fmt.tprintf("%s%sxref\n0 1\n0000000000 65535 f \ntrailer<</Size 3/Root 1 0 R/Prev %d/A(%s)>>\nstartxref\n%d\n%%%%EOF", START, parts[0], len(START), parts[1], len(START))
		testing.expect(t, work_of(d, text, memory) > pdf.SECTIONS_MOST * LONG)
	}
}

// All pages in one list, as many programs write them: the work must grow with their number, and not with its square.
@(test)
pdf_opens_many_pages :: proc(t: ^testing.T) {
	PAGES :: 6000
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/MediaBox[0 0 100 200]/Kids[")
	for i in 0 ..< PAGES {
		fmt.sbprintf(&b, "%d 0 R ", i + 3)
	}
	strings.write_string(&b, "]>>endobj\n")
	for i in 0 ..< PAGES {
		fmt.sbprintf(&b, "%d 0 obj<</Type/Page/Rotate %d>>endobj\n", i + 3, i % 4 * 90)
	}
	strings.write_string(&b, "trailer<</Root 1 0 R>>")
	d := new(pdf.Document)
	memory := make([]u8, pdf.MEMORY_BYTES_LEAST)
	defer {
		free(d)
		delete(memory)
	}
	testing.expect_value(t, pdf.open(d, b.buf[:], memory), pdf.Error.None)
	testing.expect_value(t, pdf.page_count(d), PAGES)
	testing.expect_value(t, pdf.page_size(d, PAGES - 1), [2]f32{200, 100})
	testing.expect(t, pdf.WORK_OPEN - d.work < 20 * strings.builder_len(b))
}

// A font with 60000 names, of which a file wants to know one again and again. Each search has to count.
@(test)
pdf_names_of_glyphs_have_an_end :: proc(t: ^testing.T) {
	NAMES :: 60_000
	SEARCHES :: 100
	number :: proc(b: ^strings.Builder, value, count: int) { // the highest byte first
		for i := count - 1; i >= 0; i -= 1 {
			strings.write_byte(b, u8(value >> uint(8 * i)))
		}
	}
	// Adobe Technical Note #5176: one glyph, called ".notdef". In a DICT 29 begins a number of four bytes.
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "\x01\x00\x04\x01")
	strings.write_string(&b, "\x00\x01\x01\x01\x02A")
	strings.write_string(&b, "\x00\x01\x01\x01\x07\x1D")
	number(&b, 4 + 6 + 11 + 3 + (NAMES + 1) * 3 + NAMES + 2, 4) // where the charstrings are
	strings.write_string(&b, "\x11")
	number(&b, NAMES, 2)
	number(&b, 3, 1)
	for i in 0 ..= NAMES {
		number(&b, 1 + i, 3)
	}
	strings.write_string(&b, strings.repeat("y", NAMES, context.temp_allocator))
	strings.write_string(&b, "\x00\x00")
	strings.write_string(&b, "\x00\x01\x01\x01\x02\x0E")
	program := strings.to_string(b)
	wanted := strings.repeat("0/y ", SEARCHES, context.temp_allocator)
	file := fmt.tprintf(
		"%%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 100 100]/Resources<</Font<</F1 4 0 R>>>>>>endobj\n3 0 obj<</Type/Page/Parent 2 0 R/Contents 5 0 R>>endobj\n4 0 obj<</Type/Font/Subtype/Type1/BaseFont/Odd/Encoding<</Differences[%s]>>/FontDescriptor 6 0 R>>endobj\n5 0 obj<</Length 24>>stream\nBT /F1 9 Tf (Odin) Tj ET\nendstream endobj\n6 0 obj<</Type/FontDescriptor/FontFile3 7 0 R>>endobj\n7 0 obj<</Subtype/Type1C/Length %d>>stream\n%s\nendstream endobj\ntrailer<</Size 8/Root 1 0 R>>\n",
		wanted, len(program), program,
	)
	d := new(pdf.Document)
	memory, room := make([]u8, pdf.MEMORY_BYTES_LEAST), make([]u8, pdf.RENDER_BYTES_LEAST)
	defer {
		free(d)
		delete(memory)
		delete(room)
	}
	testing.expect_value(t, pdf.open(d, transmute([]u8)file, memory), pdf.Error.None)
	pixels: [16 * 16]u32
	to := draw.Surface{pixels = raw_data(pixels[:]), pitch = 16, width = 16, height = 16, clip = {0, 0, 16, 16}}
	fonts: pdf.Fonts
	testing.expect_value(t, pdf.page_render(d, 0, to, {0, 0}, 0.16, &fonts, room), pdf.Error.None)
	testing.expect(t, pdf.WORK_RENDER - d.work > SEARCHES * NAMES)
}