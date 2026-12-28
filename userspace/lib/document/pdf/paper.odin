#+vet !unused-procedures
package lib_pdf

import "base:intrinsics"
import "lib:compress/inflate"
import "lib:draw"
import "lib:draw/font"
import "lib:fmt"
import "lib:math"

/*
A new document, made page by page: text that can be searched and copied, lines, shapes, pictures, links, and a table of
contents. What draws it says in points where something is, 1/72 inch, from the top left of the page and downward, as the
reader does. Each piece is written as soon as it is known, so there is no limit to a page. The same calls make the same
bytes: there is no date in it.

	paper_begin(p, write, user_ptr, "Title", "en")
	sans := paper_font(p, file)
	paper_page(p, PAPER_A4.x, PAPER_A4.y)
	paper_text(p, sans, 11, 72, 72, 0x000000, "Hello")
	paper_page_end(p)
	error := paper_end(p)

After an error all calls do nothing, and paper_end returns the first one. Then what was written has to be thrown away.
Services 55.22
*/

PAPER_A4     :: [2]f64{595.28, 841.89}
PAPER_LETTER :: [2]f64{612, 792}

// All of these are our choice.
PAPER_OBJECTS_MOST  :: 1 << 16
PAPER_PAGES_MOST    :: 1 << 14
PAPER_FONTS_MOST    :: 5
PAPER_LETTERS_MOST  :: 8192 // of one font that are different
PAPER_GLYPHS_MOST   :: 12288 // with those that they are put together from
PAPER_PICTURES_MOST :: 256 // on one page
PAPER_LINKS_MOST    :: 1024 // the same
PAPER_URIS_BYTES    :: 64 << 10 // the same
PAPER_ENTRIES_MOST  :: 4096 // of the contents
PAPER_TITLES_BYTES  :: 128 << 10
PAPER_LEVELS_MOST   :: 8
PAPER_SIDE_MOST     :: 14400 // Annex C.2

Paper_Error :: enum u8 {
	None,
	Not_Written,
	Too_Long,
	Too_Many_Letters,
	Bad_Font,
	Font_Forbidden,
	Bad_Page,
}

paper_error_text :: proc "contextless" (error: Paper_Error) -> string {
	switch error {
	case .None:             return ""
	case .Not_Written:      return "it could not be written"
	case .Too_Long:         return "that is too long for one document"
	case .Too_Many_Letters: return "there are too many different letters in it"
	case .Bad_Font:         return "a font cannot be read"
	case .Font_Forbidden:   return "a font may not be put into documents"
	case .Bad_Page:         return "a page has no size that can be used"
	}
	return "an unknown error"
}

@(private)
Paper_Object :: enum u32 { // the numbers that are known from the start
	None,
	Catalog,
	Pages,
	Info,
	Fonts,
	Outline,
}

@(private)
Paper_Font :: struct {
	file:    []u8,
	font:    font.Font,
	other:   int, // the font for letters that this one lacks, or 0
	count:   int, // of letters, with the missing one in front. The place of a letter is its code
	letters: [PAPER_LETTERS_MOST]rune,
	glyphs:  [PAPER_GLYPHS_MOST]u16, // of the font
	slots:   [2 * PAPER_LETTERS_MOST]u16, // codes, by a hash of the letter
}

@(private)
Paper_Link :: struct {
	box:       [4]f64, // as the file has it
	at, count: u32, // of its address
}

@(private)
Paper_Entry :: struct {
	page:      u32, // its object
	y:         f64,
	at, count: u32, // of its title
	level:     u32,
	up, before, after, first, last, below: u32, // from 1 on, by the place in the list. The last is how many are right below it
}

// One document. Some 2 MiB: a global, or memory of its own, and never on the stack. It needs no zeroes.
Paper :: struct {
	out:         Output,
	error:       Paper_Error,
	offsets:     [PAPER_OBJECTS_MOST]u32,
	pages:       [PAPER_PAGES_MOST]u32,
	page_count:  int,
	language:    [35]u8, // as long as RFC 5646, 4.4.1 wants it
	language_count: int,
	// The stream that is being written
	packer:      inflate.Encoder,
	adler:       u32,
	from:        u64,
	length:      u32, // the object that says how long it is
	// The page
	is_page:     bool,
	size:        [2]f64,
	contents:    u32,
	pen:         struct {
		font:         int, // 0: none is chosen
		size:         f64,
		fill, stroke: u32, // colors
		width:        f64,
	},
	pictures:    [PAPER_PICTURES_MOST]u32,
	picture_count: int,
	links:       [PAPER_LINKS_MOST]Paper_Link,
	link_count:  int,
	uris:        [PAPER_URIS_BYTES]u8,
	uri_count:   int,
	// The document
	fonts:       [PAPER_FONTS_MOST]Paper_Font,
	font_count:  int,
	places:      [1 << 16]u16,
	subset:      font.Subset,
	entries:     [PAPER_ENTRIES_MOST]Paper_Entry,
	entry_count: int,
	titles:      [PAPER_TITLES_BYTES]u8,
	title_count: int,
}

@(private)
paper_fail :: proc "contextless" (p: ^Paper, error: Paper_Error) {
	if p.error == .None {
		p.error = error
	}
	p.out.is_failed = true
}

// True if nothing can be written any more.
@(private)
paper_failed :: proc "contextless" (p: ^Paper) -> bool {
	if p.out.is_failed && p.error == .None {
		p.error = .Not_Written if p.out.at <= u64(max(u32)) else .Too_Long
	}
	return p.error != .None
}

@(private)
paper_object :: proc "contextless" (p: ^Paper) -> u32 {
	number := out_new(&p.out)
	if number == 0 {
		paper_fail(p, .Too_Long)
	}
	return number
}

// `language` is a tag such as en or de-CH, and may be empty as the title may.
paper_begin :: proc "contextless" (p: ^Paper, write: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool, user_ptr: rawptr, title, language: string) {
	p.out.write, p.out.user_ptr = write, user_ptr
	p.error, p.page_count, p.is_page, p.font_count, p.entry_count, p.title_count = .None, 0, false, 0, 0, 0
	p.language_count = 0
	if len(language) <= len(p.language) {
		p.language_count = copy(p.language[:], language)
	}
	out_begin(&p.out, p.offsets[:], "1.7", u32(max(Paper_Object)))
	out_object(&p.out, u32(Paper_Object.Info)) // 14.3.3
	out_text(&p.out, "<<")
	if title != "" {
		out_text(&p.out, "/Title")
		out_unicode(&p.out, title)
	}
	out_text(&p.out, "/Producer(Ragnarok)>>")
	out_object_end(&p.out)
}

// The error that there was, or that this ends with. The file is whole only if there is none.
paper_end :: proc "contextless" (p: ^Paper) -> Paper_Error {
	if p.page_count == 0 || p.is_page {
		paper_fail(p, .Bad_Page)
	}
	if paper_failed(p) {
		return p.error
	}
	o := &p.out
	names: [PAPER_FONTS_MOST]u32
	for i in 0 ..< p.font_count {
		if p.fonts[i].count > 1 {
			names[i] = font_embed(p, &p.fonts[i])
		}
	}
	out_object(o, u32(Paper_Object.Fonts))
	out_text(o, "<<")
	for number, i in names {
		if number != 0 {
			out_text(o, "/F")
			out_number(o, u64(i + 1))
			out_text(o, " ")
			out_reference(o, number)
		}
	}
	out_text(o, ">>")
	out_object_end(o)

	out_object(o, u32(Paper_Object.Pages)) // all are right below one node, 7.7.3
	out_text(o, "<</Type/Pages/Count ")
	out_number(o, u64(p.page_count))
	out_text(o, "/Kids[")
	for number, i in p.pages[:p.page_count] {
		out_text(o, "\n" if i % 8 == 0 else " ")
		out_reference(o, number)
	}
	out_text(o, "]>>")
	out_object_end(o)

	outline_write(p)
	out_object(o, u32(Paper_Object.Catalog)) // 7.7.2
	out_text(o, "<</Type/Catalog/Pages ")
	out_reference(o, u32(Paper_Object.Pages))
	if p.language_count > 0 { // 14.9.2
		out_text(o, "/Lang")
		out_hex(o, p.language[:p.language_count])
	}
	if p.entry_count > 0 {
		out_text(o, "/Outlines ")
		out_reference(o, u32(Paper_Object.Outline))
	}
	out_text(o, "/ViewerPreferences<</DisplayDocTitle true>>>>") // 12.2
	out_object_end(o)
	out_end(o, u32(Paper_Object.Catalog), u32(Paper_Object.Info))
	paper_failed(p)
	return p.error
}

// -- Pages --

paper_page :: proc "contextless" (p: ^Paper, width, height: f64) {
	if paper_failed(p) {
		return
	}
	if p.is_page || !(width >= 3 && width <= PAPER_SIDE_MOST && height >= 3 && height <= PAPER_SIDE_MOST) {
		paper_fail(p, .Bad_Page)
		return
	}
	if p.page_count == len(p.pages) {
		paper_fail(p, .Too_Long)
		return
	}
	p.pages[p.page_count] = paper_object(p)
	p.page_count += 1
	p.is_page, p.size = true, {width, height}
	p.pen, p.picture_count, p.link_count, p.uri_count = {width = 1}, 0, 0, 0 // black, 8.4.1
	p.contents = paper_object(p)
	stream_begin(p, p.contents)
	stream_close(p)
}

paper_page_end :: proc "contextless" (p: ^Paper) {
	if paper_failed(p) || !p.is_page {
		return
	}
	stream_end(p)
	p.is_page = false
	o := &p.out
	out_object(o, p.pages[p.page_count - 1]) // 7.7.3.3
	out_text(o, "<</Type/Page/Parent ")
	out_reference(o, u32(Paper_Object.Pages))
	out_text(o, "/MediaBox[0 0")
	out_real(o, p.size.x)
	out_real(o, p.size.y)
	out_text(o, "]/Contents ")
	out_reference(o, p.contents)
	out_text(o, "/Resources<</Font ")
	out_reference(o, u32(Paper_Object.Fonts))
	if p.picture_count > 0 {
		out_text(o, "/XObject<<")
		for number in p.pictures[:p.picture_count] {
			out_text(o, "/P")
			out_number(o, u64(number))
			out_text(o, " ")
			out_reference(o, number)
		}
		out_text(o, ">>")
	}
	out_text(o, ">>")
	if p.link_count > 0 { // 12.5.6.5
		out_text(o, "/Annots[")
		for link in p.links[:p.link_count] {
			out_text(o, "\n<</Type/Annot/Subtype/Link/Border[0 0 0]/Rect[")
			for x in link.box {
				out_real(o, x)
			}
			out_text(o, "]/A<</S/URI/URI")
			out_hex(o, p.uris[link.at:][:link.count])
			out_text(o, ">>>>")
		}
		out_text(o, "]")
	}
	out_text(o, ">>")
	out_object_end(o)
}

// The font for text, from an OpenType file with TrueType outlines, which has to stay where it is. What is in the document
// are only the glyphs that it uses. Letters that it lacks are taken from `other`, if that has them. 0 with an error.
paper_font :: proc "contextless" (p: ^Paper, file: []u8, other := 0) -> int {
	if paper_failed(p) {
		return 0
	}
	if p.font_count == len(p.fonts) {
		paper_fail(p, .Too_Long)
		return 0
	}
	f := &p.fonts[p.font_count]
	ok: bool
	f.font, ok = font.open(file)
	if !ok {
		paper_fail(p, .Bad_Font)
		return 0
	}
	if !font.subset_allowed(file) {
		paper_fail(p, .Font_Forbidden)
		return 0
	}
	f.file, f.count, f.other = file, 1, clamp(other, 0, p.font_count)
	f.letters[0], f.glyphs[0] = 0, 0
	intrinsics.mem_zero(&f.slots, size_of(f.slots))
	p.font_count += 1
	return p.font_count
}

// How wide a text is, in points.
paper_text_width :: proc "contextless" (p: ^Paper, font_: int, size: f64, text: string) -> (width: f64) {
	if font_ < 1 || font_ > p.font_count {
		return 0
	}
	for letter in text {
		f := &p.fonts[letter_font(p, font_, letter) - 1].font
		width += f64(font.advance_units(f, letter_glyph(f, letter))) * size / f64(f.units_per_em)
	}
	return
}

// The font that shows a letter
@(private)
letter_font :: proc "contextless" (p: ^Paper, font_: int, letter: rune) -> int {
	other := p.fonts[font_ - 1].other
	return other if other != 0 && !paper_has_letter(p, font_, letter) && paper_has_letter(p, other, letter) else font_
}

// Whether the font has a glyph for the letter. Without one it is seen as a box, and still copied as what it is.
paper_has_letter :: proc "contextless" (p: ^Paper, font_: int, letter: rune) -> bool {
	return font_ >= 1 && font_ <= p.font_count && letter_glyph(&p.fonts[font_ - 1].font, letter) != 0
}

// One line, from `x` on, with `y` where its letters stand. For a font without leaning letters they can be made to lean. 9.4
paper_text :: proc "contextless" (p: ^Paper, font_: int, size, x, y: f64, color: u32, text: string, leans := false) {
	if paper_failed(p) || !p.is_page || font_ < 1 || font_ > p.font_count || text == "" {
		return
	}
	fill_color(p, color)
	stream_text(p, "BT 1 0 .2 1" if leans else "BT") // our choice: a fifth of the height, as `read` does
	stream_point(p, x, y)
	stream_text(p, " Tm" if leans else " Td") // 9.4.2
	is_open := false
	for letter in text {
		which := letter_font(p, font_, letter)
		if p.pen.font != which || p.pen.size != size {
			stream_text(p, ")Tj/F" if is_open else "/F")
			stream_number(p, u64(which))
			stream_real(p, size)
			stream_text(p, " Tf")
			p.pen.font, p.pen.size, is_open = which, size, false
		}
		if !is_open {
			stream_text(p, "(")
			is_open = true
		}
		code := letter_code(p, &p.fonts[which - 1], letter)
		piece: [4]u8
		count := 0
		for b in ([2]u8{u8(code >> 8), u8(code)}) { // 7.3.4.2, which is half as long as hexadecimal digits
			if b == '(' || b == ')' || b == '\\' || b == '\r' {
				piece[count] = '\\'
				count += 1
			}
			piece[count] = b if b != '\r' else 'r'
			count += 1
		}
		stream_bytes_put(p, piece[:count])
	}
	stream_text(p, ")Tj ET\n")
}

paper_line :: proc "contextless" (p: ^Paper, x0, y0, x1, y1, width: f64, color: u32) {
	if paper_failed(p) || !p.is_page {
		return
	}
	stroke_set(p, width, color)
	stream_point(p, x0, y0)
	stream_text(p, " m")
	stream_point(p, x1, y1)
	stream_text(p, " l S\n")
}

paper_rect :: proc "contextless" (p: ^Paper, x, y, w, h: f64, color: u32) {
	if paper_failed(p) || !p.is_page {
		return
	}
	fill_color(p, color)
	stream_point(p, x, y + h)
	stream_real(p, w)
	stream_real(p, h)
	stream_text(p, " re f\n")
}

// Any shape, in points of the page. 8.5
paper_fill :: proc "contextless" (p: ^Paper, path: ^draw.Path, color: u32, rule := draw.Rule.Non_Zero) {
	if paper_failed(p) || !p.is_page || path.op_count == 0 {
		return
	}
	fill_color(p, color)
	path_write(p, path)
	stream_text(p, " f\n" if rule == .Non_Zero else " f*\n")
}

// The line along it, with round ends and corners
paper_stroke :: proc "contextless" (p: ^Paper, path: ^draw.Path, width: f64, color: u32) {
	if paper_failed(p) || !p.is_page || path.op_count == 0 {
		return
	}
	stroke_set(p, width, color)
	stream_text(p, "q 1 J 1 j")
	path_write(p, path)
	stream_text(p, " S Q\n")
}

/*
Puts a picture into the document, as pixels of 0xAARRGGBB, `stride` from row to row. This has to be between two pages, and
then it can be drawn on any page after it. 0 with an error.
*/
paper_picture_new :: proc "contextless" (p: ^Paper, pixels: []u32, width, height, stride: int, has_alpha: bool) -> u32 {
	if paper_failed(p) {
		return 0
	}
	if p.is_page || width < 1 || height < 1 || stride < width || (height - 1) * stride + width > len(pixels) {
		paper_fail(p, .Bad_Page)
		return 0
	}
	mask := paper_object(p) if has_alpha else 0
	number := paper_object(p)
	for part in ([2]u32{mask, number}) {
		if part == 0 {
			continue
		}
		stream_begin(p, part) // 8.9.5
		out_text(&p.out, "/Type/XObject/Subtype/Image/BitsPerComponent 8/Width ")
		out_number(&p.out, u64(width))
		out_text(&p.out, "/Height ")
		out_number(&p.out, u64(height))
		out_text(&p.out, "/ColorSpace/DeviceGray" if part == mask else "/ColorSpace/DeviceRGB")
		if mask != 0 && part == number { // 11.6.5.3
			out_text(&p.out, "/SMask ")
			out_reference(&p.out, mask)
		}
		stream_close(p)
		plain: [3 * 1024]u8
		count := 0
		for y in 0 ..< height {
			for pixel in pixels[y * stride:][:width] {
				if count + 3 > len(plain) {
					stream_bytes_put(p, plain[:count])
					count = 0
				}
				if part == mask {
					plain[count] = u8(pixel >> 24)
					count += 1
				} else {
					plain[count], plain[count + 1], plain[count + 2] = u8(pixel >> 16), u8(pixel >> 8), u8(pixel)
					count += 3
				}
			}
		}
		stream_bytes_put(p, plain[:count])
		stream_end(p)
	}
	return number
}

paper_picture :: proc "contextless" (p: ^Paper, picture: u32, x, y, w, h: f64) {
	if paper_failed(p) || !p.is_page || picture == 0 {
		return
	}
	is_new := true
	for number in p.pictures[:p.picture_count] {
		is_new &&= number != picture
	}
	if is_new {
		if p.picture_count == len(p.pictures) {
			paper_fail(p, .Too_Long)
			return
		}
		p.pictures[p.picture_count] = picture
		p.picture_count += 1
	}
	stream_text(p, "q") // from a square of 1, 8.9.5.1
	stream_real(p, w)
	stream_text(p, " 0 0")
	stream_real(p, h)
	stream_point(p, x, y + h)
	stream_text(p, " cm/P")
	stream_number(p, u64(picture))
	stream_text(p, " Do Q\n")
}

// A place of the page that leads out of the document
paper_link :: proc "contextless" (p: ^Paper, x, y, w, h: f64, uri: string) {
	if paper_failed(p) || !p.is_page || uri == "" {
		return
	}
	at := p.uri_count
	for i in 0 ..< len(uri) { // 7 bit ASCII, 12.6.4.7. All else is written as RFC 3986, 2.1 has it
		piece := [3]u8{uri[i], 0, 0}
		count := 1
		if uri[i] <= ' ' || uri[i] >= 0x7F {
			piece, count = {'%', hex_digit(uri[i] >> 4), hex_digit(uri[i] & 15)}, 3
		}
		if p.uri_count + count > len(p.uris) {
			paper_fail(p, .Too_Long)
			return
		}
		p.uri_count += copy(p.uris[p.uri_count:], piece[:count])
	}
	if p.link_count == len(p.links) {
		paper_fail(p, .Too_Long)
		return
	}
	p.links[p.link_count] = {{x, p.size.y - y - h, x + w, p.size.y - y}, u32(at), u32(p.uri_count - at)}
	p.link_count += 1
}

// A line of the table of contents, which leads to this place of this page. `level` is from 0 on, and only counts as one
// more than that of the line before it.
paper_entry :: proc "contextless" (p: ^Paper, level: int, title: string, y: f64) {
	if paper_failed(p) || !p.is_page {
		return
	}
	if p.entry_count == len(p.entries) || p.title_count + len(title) > len(p.titles) {
		paper_fail(p, .Too_Long)
		return
	}
	above := int(p.entries[p.entry_count - 1].level) + 1 if p.entry_count > 0 else 0
	p.entries[p.entry_count] = {
		page  = p.pages[p.page_count - 1],
		y     = p.size.y - y,
		at    = u32(p.title_count),
		count = u32(len(title)),
		level = u32(clamp(level, 0, min(above, PAPER_LEVELS_MOST - 1))),
	}
	p.entry_count += 1
	p.title_count += copy(p.titles[p.title_count:], title)
}

// 12.3.3. What is below another line is closed at first.
@(private)
outline_write :: proc "contextless" (p: ^Paper) {
	if p.entry_count == 0 {
		return
	}
	entries := p.entries[:p.entry_count]
	above: [PAPER_LEVELS_MOST + 1]u32 // the last line of each level, behind the root
	first, last, count: u32
	base := p.out.count
	for &e, i in entries {
		number := u32(i + 1)
		paper_object(p)
		e.up = above[e.level]
		before := &last
		if e.up != 0 {
			up := &entries[e.up - 1]
			before = &up.last
			if up.first == 0 {
				up.first = number
			}
			up.below += 1
		} else {
			first = number if first == 0 else first
			count += 1
		}
		e.before = before^
		if e.before != 0 {
			entries[e.before - 1].after = number
		}
		before^ = number
		above[e.level + 1] = number
	}
	o := &p.out
	reference :: proc "contextless" (o: ^Output, key: string, base, number: u32) {
		if number != 0 {
			out_text(o, key)
			out_reference(o, base + number)
		}
	}
	out_object(o, u32(Paper_Object.Outline))
	out_text(o, "<</Type/Outlines")
	reference(o, "/First ", base, first)
	reference(o, "/Last ", base, last)
	out_text(o, "/Count ")
	out_number(o, u64(count))
	out_text(o, ">>")
	out_object_end(o)
	for e, i in entries {
		if paper_failed(p) {
			return
		}
		out_object(o, base + u32(i + 1))
		out_text(o, "<</Title")
		out_unicode(o, string(p.titles[e.at:][:e.count]))
		out_text(o, "/Parent ")
		out_reference(o, base + e.up if e.up != 0 else u32(Paper_Object.Outline))
		reference(o, "/Prev ", base, e.before)
		reference(o, "/Next ", base, e.after)
		reference(o, "/First ", base, e.first)
		reference(o, "/Last ", base, e.last)
		if e.below > 0 {
			out_text(o, "/Count -")
			out_number(o, u64(e.below))
		}
		out_text(o, "/Dest[") // 12.3.2.2
		out_reference(o, e.page)
		out_text(o, "/XYZ null")
		out_real(o, e.y)
		out_text(o, " null]>>")
		out_object_end(o)
	}
}

// -- Fonts --

// Blanks and hyphens that hold a line together look like the others, if the font has none of their own.
@(private)
letter_glyph :: proc "contextless" (f: ^font.Font, letter: rune) -> u16 {
	glyph := font.glyph_find(f, letter)
	if glyph == 0 {
		switch letter {
		case 0x00A0, 0x2007, 0x202F: return font.glyph_find(f, ' ')
		case 0x2010, 0x2011:         return font.glyph_find(f, '-')
		}
	}
	return glyph
}

@(private)
letter_code :: proc "contextless" (p: ^Paper, f: ^Paper_Font, letter: rune) -> u16 {
	MASK :: 2 * PAPER_LETTERS_MOST - 1
	at := u32(letter) * 0x9E3779B1 >> 16 & MASK
	for f.slots[at] != 0 {
		if f.letters[f.slots[at]] == letter {
			return f.slots[at]
		}
		at = (at + 1) & MASK
	}
	if f.count == PAPER_LETTERS_MOST {
		paper_fail(p, .Too_Many_Letters)
		return 0
	}
	code := u16(f.count)
	f.letters[code], f.glyphs[code], f.slots[at] = letter, letter_glyph(&f.font, letter), code
	f.count += 1
	return code
}

// The font with all that it takes, 9.7 and 9.8. Its codes are its glyphs, as each letter has one of its own. So a text that
// is copied has the letters that were put in, also where two look the same.
@(private)
font_embed :: proc "contextless" (p: ^Paper, f: ^Paper_Font) -> u32 {
	o := &p.out
	if !font.subset_begin(&p.subset, &f.font, f.file, f.glyphs[:], f.count, &p.places) {
		paper_fail(p, .Too_Many_Letters)
		return 0
	}
	program, unicode, descriptor, below, whole := paper_object(p), paper_object(p), paper_object(p), paper_object(p), paper_object(p)
	if paper_failed(p) {
		return 0
	}
	stream_begin(p, program) // 9.9
	out_text(o, "/Length1 ")
	out_number(o, u64(p.subset.bytes))
	stream_close(p)
	font.subset_write(&p.subset, proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		stream_bytes_put((^Paper)(user_ptr), bytes)
		return true
	}, p)
	stream_end(p)
	stream_begin(p, unicode)
	stream_close(p)
	unicode_write(p, f)
	stream_end(p)

	name_buffer: [7 + 63]u8
	name := font_name(f, &name_buffer)
	per_em := f64(f.font.units_per_em)
	size :: proc "contextless" (o: ^Output, units: i32, per_em: f64) {
		out_real(o, math.round(f64(units) * 1000 / per_em))
	}
	head, post, os2 := font.table_find(f.file, "head"), font.table_find(f.file, "post"), font.table_find(f.file, "OS/2")
	out_object(o, descriptor)
	out_text(o, "<</Type/FontDescriptor/FontName/")
	out_text(o, name)
	out_text(o, "/Flags ")
	FIXED, SYMBOLIC :: 1, 4 // 9.8.2. The second says that there may be any letters
	out_number(o, SYMBOLIC | (FIXED if font.get_u32(post, 12) != 0 else 0))
	out_text(o, "/FontBBox[")
	for i in 0 ..< 4 {
		size(o, font.get_i16(head, 36 + 2 * i), per_em)
	}
	out_text(o, "]/ItalicAngle")
	out_real(o, f64(i32(font.get_u32(post, 4))) / 65536)
	out_text(o, "/Ascent")
	size(o, f.font.ascent, per_em)
	out_text(o, "/Descent")
	size(o, -f.font.descent, per_em)
	out_text(o, "/CapHeight")
	size(o, font.get_i16(os2, 88) if font.get_u16(os2, 0) >= 2 else f.font.ascent, per_em)
	out_text(o, "/StemV ")
	out_number(o, u64(clamp(font.get_u16(os2, 4), 100, 900) / 5)) // our choice: from the weight, as no table has it
	out_text(o, "/FontFile2 ")
	out_reference(o, program)
	out_text(o, ">>")
	out_object_end(o)

	out_object(o, below)
	out_text(o, "<</Type/Font/Subtype/CIDFontType2/BaseFont/")
	out_text(o, name)
	out_text(o, "/CIDSystemInfo<</Registry(Adobe)/Ordering(Identity)/Supplement 0>>/CIDToGIDMap/Identity/FontDescriptor ")
	out_reference(o, descriptor)
	out_text(o, "/W[0[") // 9.7.4.3
	for glyph, i in f.glyphs[:f.count] {
		if i % 16 == 15 {
			out_text(o, "\n")
		}
		out_real(o, thousandths(f64(font.advance_units(&f.font, glyph)) * 1000 / per_em))
	}
	out_text(o, "]]>>")
	out_object_end(o)

	out_object(o, whole)
	out_text(o, "<</Type/Font/Subtype/Type0/Encoding/Identity-H/BaseFont/")
	out_text(o, name)
	out_text(o, "/DescendantFonts[")
	out_reference(o, below)
	out_text(o, "]/ToUnicode ")
	out_reference(o, unicode)
	out_text(o, ">>")
	out_object_end(o)
	return whole
}

// Which letter each code is, 9.10.3
@(private)
unicode_write :: proc "contextless" (p: ^Paper, f: ^Paper_Font) {
	stream_text(p, "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n/CIDSystemInfo <</Registry (Adobe) /Ordering (UCS) /Supplement 0>> def\n")
	stream_text(p, "/CMapName /Adobe-Identity-UCS def\n/CMapType 2 def\n1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n")
	EACH :: 100 // our choice: other writers have no more in one list
	for from := 1; from < f.count; from += EACH {
		end := min(from + EACH, f.count)
		stream_number(p, u64(end - from))
		stream_text(p, " beginbfchar\n")
		for letter, i in f.letters[from:end] {
			stream_text(p, "<")
			stream_hex(p, u16(from + i))
			stream_text(p, "> <")
			units, count := utf_16(letter)
			for unit in units[:count] {
				stream_hex(p, unit)
			}
			stream_text(p, ">\n")
		}
		stream_text(p, "endbfchar\n")
	}
	stream_text(p, "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n")
}

// Six letters by what the subset has, 9.6.4, and the name that the font has for others.
@(private)
font_name :: proc "contextless" (f: ^Paper_Font, buffer: ^[70]u8) -> string {
	hash := inflate.crc_32(([^]u8)(&f.letters)[:f.count * size_of(rune)])
	for &letter in buffer[:6] {
		letter = 'A' + u8(hash % 26)
		hash /= 26
	}
	buffer[6] = '+'
	count := 7
	// https://learn.microsoft.com/en-us/typography/opentype/spec/name#naming-table-version-0
	names := font.table_find(f.file, "name")
	texts := int(font.get_u16(names, 4))
	for i in 0 ..< int(font.get_u16(names, 2)) {
		record := 6 + 12 * i
		POSTSCRIPT :: 6
		if record + 12 > len(names) {
			break
		}
		if font.get_u16(names, record) != 3 || font.get_u16(names, record + 6) != POSTSCRIPT {
			continue
		}
		size, at := int(font.get_u16(names, record + 8)), texts + int(font.get_u16(names, record + 10))
		for k := 0; k < size && count < len(buffer); k += 2 {
			c := font.get_u16(names, at + k)
			switch c {
			case '0' ..= '9', 'A' ..= 'Z', 'a' ..= 'z', '-':
				buffer[count] = u8(c)
				count += 1
			}
		}
		break
	}
	if count == 7 {
		count += copy(buffer[7:], "Font")
	}
	return string(buffer[:count])
}

// -- Streams, 7.3.8 --

// How long it is comes in an object of its own behind it, as nobody knows before.
@(private)
stream_begin :: proc "contextless" (p: ^Paper, number: u32) {
	p.length = paper_object(p)
	out_object(&p.out, number)
	out_text(&p.out, "<</Filter/FlateDecode/Length ")
	out_reference(&p.out, p.length)
}

// Behind what else its dictionary has
@(private)
stream_close :: proc "contextless" (p: ^Paper) {
	out_text(&p.out, ">>\nstream\n")
	p.from, p.adler = p.out.at, 1
	out_text(&p.out, "\x78\x01") // RFC 1950, 2.2: deflate with a window of 32 KiB
	inflate.encode_begin(&p.packer, proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
		o := (^Output)(user_ptr)
		out_bytes(o, bytes)
		return !o.is_failed
	}, &p.out)
}

@(private)
stream_end :: proc "contextless" (p: ^Paper) {
	inflate.encode_end(&p.packer)
	out_bytes(&p.out, {u8(p.adler >> 24), u8(p.adler >> 16), u8(p.adler >> 8), u8(p.adler)})
	size := p.out.at - p.from
	out_text(&p.out, "\nendstream")
	out_object_end(&p.out)
	out_object(&p.out, p.length)
	out_number(&p.out, size)
	out_object_end(&p.out)
}

@(private)
stream_bytes_put :: proc "contextless" (p: ^Paper, bytes: []u8) {
	if !p.out.is_failed {
		p.adler = inflate.adler_32(bytes, p.adler)
		inflate.encode_put(&p.packer, bytes)
	}
}

@(private)
stream_text :: proc "contextless" (p: ^Paper, text: string) {
	stream_bytes_put(p, transmute([]u8)text)
}

@(private)
stream_number :: proc "contextless" (p: ^Paper, value: u64) {
	digits: [20]u8
	stream_text(p, fmt.format_u64(&digits, value))
}

@(private)
stream_hex :: proc "contextless" (p: ^Paper, value: u16) {
	digits := hex_u16(value)
	stream_bytes_put(p, digits[:])
}

// With a blank in front of it, to 1/1000 point
@(private)
stream_real :: proc "contextless" (p: ^Paper, value: f64) {
	buffer: [REAL_BYTES]u8
	stream_text(p, real_write(&buffer, thousandths(value)))
}

@(private)
stream_point :: proc "contextless" (p: ^Paper, x, y: f64) {
	stream_real(p, x)
	stream_real(p, p.size.y - y)
}

@(private)
fill_color :: proc "contextless" (p: ^Paper, color: u32) {
	if solid := color & 0xFFFFFF; solid != p.pen.fill {
		p.pen.fill = solid
		color_write(p, solid, " rg\n")
	}
}

@(private)
stroke_set :: proc "contextless" (p: ^Paper, width: f64, color: u32) {
	if solid := color & 0xFFFFFF; solid != p.pen.stroke {
		p.pen.stroke = solid
		color_write(p, solid, " RG\n")
	}
	if width != p.pen.width {
		p.pen.width = width
		stream_real(p, width)
		stream_text(p, " w\n")
	}
}

// 8.6.8
@(private)
color_write :: proc "contextless" (p: ^Paper, color: u32, operator: string) {
	for shift in ([3]uint{16, 8, 0}) {
		stream_real(p, f64(color >> shift & 0xFF) / 255)
	}
	stream_text(p, operator)
}

// 8.5.2
@(private)
path_write :: proc "contextless" (p: ^Paper, path: ^draw.Path) {
	next := 0
	at: [2]f64
	for op in path.ops[:path.op_count] {
		points := path.points[next:]
		switch op {
		case .Move:
			stream_point(p, points[0].x, points[0].y)
			stream_text(p, " m")
			next += 1
		case .Line:
			stream_point(p, points[0].x, points[0].y)
			stream_text(p, " l")
			next += 1
		case .Quad: // there are only cubic ones: each middle point is two thirds of the way to the one of this
			for v in ([3][2]f64{at + (points[0] - at) * 2 / 3, points[1] + (points[0] - points[1]) * 2 / 3, points[1]}) {
				stream_point(p, v.x, v.y)
			}
			stream_text(p, " c")
			next += 2
		case .Cubic:
			for v in points[:3] {
				stream_point(p, v.x, v.y)
			}
			stream_text(p, " c")
			next += 3
		case .Close:
			stream_text(p, " h")
		}
		at = path.points[next - 1] if next > 0 else {}
	}
}

// -- Numbers and strings --

// To the nearest, and 0 for what is no number or on no page
@(private)
thousandths :: proc "contextless" (value: f64) -> f64 {
	if !(abs(value) < 1e6) {
		return 0
	}
	return math.round(value * 1000) / 1000
}

@(private)
hex_digit :: proc "contextless" (value: u8) -> u8 {
	return '0' + value if value < 10 else 'A' + value - 10
}

@(private)
hex_u16 :: proc "contextless" (value: u16) -> [4]u8 {
	return {hex_digit(u8(value >> 12)), hex_digit(u8(value >> 8 & 15)), hex_digit(u8(value >> 4 & 15)), hex_digit(u8(value & 15))}
}

@(private)
utf_16 :: proc "contextless" (letter: rune) -> (units: [2]u16, count: int) {
	c := u32(letter)
	if c < 0x10000 {
		return {u16(c), 0}, 1
	}
	return {u16(0xD800 + (c - 0x10000) >> 10), u16(0xDC00 + (c - 0x10000) & 0x3FF)}, 2
}

// 7.3.4.3
@(private)
out_hex :: proc "contextless" (o: ^Output, bytes: []u8) {
	out_text(o, "<")
	for b in bytes {
		out_bytes(o, {hex_digit(b >> 4), hex_digit(b & 15)})
	}
	out_text(o, ">")
}

// 7.9.2.2
@(private)
out_unicode :: proc "contextless" (o: ^Output, text: string) {
	out_text(o, "<FEFF")
	for letter in text {
		units, count := utf_16(letter)
		for unit in units[:count] {
			digits := hex_u16(unit)
			out_bytes(o, digits[:])
		}
	}
	out_text(o, ">")
}