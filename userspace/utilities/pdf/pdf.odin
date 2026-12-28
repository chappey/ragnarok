/*
What is in a PDF, for the prompt, a pipe, and the bridge, and new ones from its pages. Services 55

  search.odin  the lines that match a pattern
  images.odin  its pictures as files
  write.odin   a new PDF
*/
package pdf

import "lib:document/pdf"
import "lib:draw"
import "lib:draw/image"
import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:system/utility"
import "lib:text/utf8"

FILE_BYTES_MOST :: 72 << 20 // our choice. The rest of our 128 MiB is for the tables of such a file, and the text
CHARS_MOST      :: 1 << 18 // our choice, of one page

BAND_BYTES      :: 12 << 20 // our choice, of a picture. A4 at 150 dpi is less
DPI             :: 150
DPI_MOST        :: 1200

g_document: pdf.Document
g_file_bytes: int
g_file, g_file_memory: []u8 // what file_close gives back
g_name: string
g_buffer: [4096]u8 // for one line

@(export, link_name = "program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	_, verb, words := utility.open(start)
	if verb == "merge" { // which opens one after the other
		merge(words)
		utility.finish()
	}
	file_open(words[0])
	switch verb {
	case "info": info_put()
	case "toc":  outline_put()
	case "text": text_put(words[1].text if len(words) > 1 else "")
	case "render": page_save(words[1].text)
	case "search": search_put(words[1].text)
	case "images": images_save()
	case "split":  split(words[1].text)
	}
	utility.finish()
}

file_open :: proc "contextless" (word: utility.Word) {
	g_name = word.text
	if error := ipc.fs_call(word.files, .Open); error != .None {
		utility.fail(g_name, ": ", ipc.fs_error_text(error))
	}
	size := word.files.channel.size
	if size > FILE_BYTES_MOST {
		utility.fail(g_name, ": ", pdf.error_text(.Too_Large))
	}
	bytes := ipc.memory_new(max(int(size), 1))[:size]
	g_file, g_file_bytes = bytes, int(size)
	count, error := ipc.fs_load(word.files, bytes)
	if error != .None {
		utility.fail(g_name, ": ", ipc.fs_error_text(error))
	}
	memory := ipc.memory_new(pdf.MEMORY_BYTES_GOOD)[:pdf.MEMORY_BYTES_GOOD]
	g_file_memory = memory
	if error := pdf.open(&g_document, bytes[:count], memory); error != .None {
		utility.fail(g_name, ": ", pdf.error_text(error))
	}
}

file_close :: proc "contextless" () {
	ipc.memory_free(raw_data(g_file), max(len(g_file), 1))
	ipc.memory_free(raw_data(g_file_memory), len(g_file_memory))
	g_document = {}
}

// -- info --

@(rodata)
INFO_NAMES := [pdf.Info]string {
	.Title             = "title",
	.Author            = "author",
	.Subject           = "subject",
	.Keywords          = "keywords",
	.Creator           = "made with",
	.Producer          = "written by",
	.Creation_Date     = "created",
	.Modification_Date = "changed",
}

COLUMN :: 12

line_put :: proc "contextless" (name, text: string) {
	utility.put(name)
	for _ in len(name) ..< COLUMN {
		utility.put(" ")
	}
	tidy_put(text)
	utility.put("\n")
}

// Some titles are laid out with many blanks. One is enough.
tidy_put :: proc "contextless" (text: string) {
	from := 0
	for i in 0 ..< len(text) {
		if text[i] == ' ' && (i == 0 || text[i - 1] == ' ') {
			utility.put(text[from:i])
			from = i + 1
		}
	}
	utility.put(text[from:])
}

info_put :: proc "contextless" () {
	for name, which in INFO_NAMES {
		text := pdf.info(&g_document, which, g_buffer[:])
		if text == "" {
			continue
		}
		date: [32]u8
		line_put(name, date_text(text, &date) if which >= .Creation_Date else text)
	}
	version: [3]u8
	line_put("version", pdf.version_text(&g_document, &version))
	digits: [20]u8
	line_put("pages", strconv.format_u64(&digits, u64(pdf.page_count(&g_document))))
	// The size of the first, as nearly all have the same
	first := pdf.page_size(&g_document, 0)
	others := 0
	for i in 1 ..< pdf.page_count(&g_document) {
		size := pdf.page_size(&g_document, i)
		others += int(abs(size.x - first.x) > 1 || abs(size.y - first.y) > 1)
	}
	MM :: 25.4 / 72
	line_put("page size", fmt.bprintf(g_buffer[:], "%i x %i mm (%i x %i points)", int(first.x * MM + 0.5), int(first.y * MM + 0.5), int(first.x + 0.5), int(first.y + 0.5)))
	if others > 0 {
		line_put("", fmt.bprintf(g_buffer[:], "%i %s of another size", others, "page is" if others == 1 else "pages are"))
	}
}

// "D:20081231235959+01'00'" as people write it, or whatever else is there as it is. ISO 32000-1, 7.9.4
date_text :: proc "contextless" (text: string, buffer: ^[32]u8) -> string {
	digits := text[2:] if len(text) > 2 && text[:2] == "D:" else text
	count := 0
	for count < len(digits) && digits[count] >= '0' && digits[count] <= '9' {
		count += 1
	}
	if count != 14 && count != 12 && count != 8 {
		return text
	}
	at := 0
	for i in 0 ..< min(count, 12) {
		switch i {
		case 4, 6: buffer[at] = '-'; at += 1
		case 8:    buffer[at] = ' '; at += 1
		case 10:   buffer[at] = ':'; at += 1
		}
		buffer[at] = digits[i]
		at += 1
	}
	return string(buffer[:at])
}

// -- toc --

// The page comes first, so that the rest of a line can be of any length.
outline_put :: proc "contextless" () {
	outline := pdf.outline_begin(&g_document)
	for entry in pdf.outline_next(&g_document, &outline, g_buffer[:]) {
		if entry.target.kind == .Page {
			utility.put_number(u64(entry.target.page + 1), 5)
		} else {
			utility.put("    -")
		}
		for _ in 0 ..< entry.level + 1 {
			utility.put("  ")
		}
		tidy_put(entry.title)
		utility.put("\n")
	}
}

// -- text --

text_put :: proc "contextless" (range: string) {
	first, last := pages_read(range)
	chars := ([^]pdf.Char)(ipc.memory_new(CHARS_MOST * size_of(pdf.Char)))[:CHARS_MOST]
	digits: [20]u8
	for page in first ..= last {
		count, error := pdf.page_text(&g_document, page, chars)
		if page > first {
			utility.put("\n")
		}
		for c in chars[:count] {
			bytes, length := utf8.encode_rune(c.letter)
			utility.put(bytes[:length])
		}
		if count > 0 && chars[count - 1].letter != '\n' {
			utility.put("\n")
		}
		if error != .None {
			utility.fail(g_name, ": page ", strconv.format_u64(&digits, u64(page + 1)), ": ", pdf.error_text(error))
		}
	}
}

// -- render --

// A page of any size, in bands that are drawn one after the other, so that the picture is never in memory as a whole.
page_save :: proc "contextless" (word: string) {
	out, _ := utility.option("o")
	if !strings.ends_fold(out.text, ".png") {
		utility.fail(out.text, ": the name has to end in .png")
	}
	dpi := u64(DPI)
	if value, given := utility.option("dpi"); given {
		digits: int
		dpi, digits = strconv.read_u64(value.text)
		if digits != len(value.text) || dpi < 1 || dpi > DPI_MOST {
			utility.fail("--dpi goes from 1 to 1200, not to ", value.text)
		}
	}
	_, digits := strconv.read_u64(word)
	if digits != len(word) {
		utility.fail("no page: ", word)
	}
	page, _ := pages_read(word)

	scale := f32(dpi) / 72
	size := pdf.page_size(&g_document, page) * scale
	if size.x > image.SIDE_MOST || size.y > image.SIDE_MOST {
		utility.fail(g_name, ": the picture would be too large, so take a lower --dpi")
	}
	width, height := max(int(size.x + 0.5), 1), max(int(size.y + 0.5), 1)
	rows := min(BAND_BYTES / (width * size_of(u32)), height)
	pixels := ([^]u32)(ipc.memory_new(rows * width * size_of(u32)))
	bytes := pdf.RENDER_BYTES_GOOD if g_file_bytes < FILE_BYTES_MOST / 2 else pdf.RENDER_BYTES_LEAST
	memory := ipc.memory_new(bytes)[:bytes]
	encoder := (^image.Encoder)(ipc.memory_new(size_of(image.Encoder)))
	fonts := pdf.Fonts{ipc.font_request(.Sans), ipc.font_request(.Serif), ipc.font_request(.Mono)}
	put :: proc "contextless" (_: rawptr, bytes: []u8) -> bool {
		utility.save_put(bytes) // which ends the program if it fails
		return true
	}
	utility.save_begin(out.files, "", out.text)
	image.png_begin(encoder, width, height, put)
	for from := 0; from < height; from += rows {
		count := min(rows, height - from)
		if error := pdf.page_render(&g_document, page, draw.surface(pixels, width, width, count), {0, -from}, scale, &fonts, memory); error != .None {
			utility.save_forget()
			utility.fail(g_name, ": page ", word, ": ", pdf.error_text(error))
		}
		for y in 0 ..< count {
			image.png_row(encoder, pixels[y * width:][:width])
		}
	}
	if !image.png_end(encoder) {
		utility.save_forget()
		utility.fail(out.text, ": it could not be written")
	}
	utility.save_keep()
}

// "3", "2-5", "7-" or nothing for all, from 1 on.
pages_read :: proc "contextless" (range: string) -> (first, last: int) {
	count := pdf.page_count(&g_document)
	if range == "" {
		return 0, count - 1
	}
	from, to := range, range
	for i in 0 ..< len(range) {
		if range[i] == '-' {
			from, to = range[:i], range[i + 1:]
			break
		}
	}
	a, a_digits := strconv.read_u64(from)
	b, b_digits := strconv.read_u64(to)
	if len(to) == 0 && len(from) < len(range) {
		b = u64(count)
	}
	if a_digits != len(from) || b_digits != len(to) || a == 0 || (b < a && a <= u64(count)) {
		utility.fail("no range of pages: ", range)
	}
	if a > u64(count) {
		digits: [20]u8
		utility.fail(g_name, ": it only has ", strconv.format_u64(&digits, u64(count)), " page" if count == 1 else " pages")
	}
	return int(a) - 1, int(min(b, u64(count))) - 1
}