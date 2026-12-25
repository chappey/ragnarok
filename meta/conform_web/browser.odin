package conform_web

import "base:runtime"
import "core:fmt"
import "core:strings"
import "lib:charset"
import "lib:css"
import "lib:draw"
import "lib:html"
import "lib:image"
import "lib:page"
import "lib:svg"

// What the program `browse` does around lib:page, with files in place of a network: sheets, pictures and controls.

SHEETS_MOST  :: 96 // as in browse
IMPORT_DEPTH :: 4
ROOM_BYTES   :: 32 << 20 // for one drawing

Sheet :: struct {
	id, parent: int,
	depth:      int,
	node:       html.Id,
	path:       string, // "": it is in the page
	text:       string,
	layer:      string,
	layered:    bool,
	charset:    charset.Encoding,
}

Picture :: struct {
	picture: page.Picture,
	drawing: string, // the text of an SVG
	ok:      bool,
}

Source :: struct {
	text:     string, // as HTML
	has_ahem: bool,
}

g_page: ^page.Page // the one in use
g_pages: [2]^page.Page // the second has Ahem in place of the font with a fixed width
g_context: runtime.Context // of `main`, for what lib:page calls
g_path: string // of the page
g_sheets: [dynamic]Sheet
g_pictures: map[string]Picture
g_drawing: ^svg.Drawing
g_room: []u8

page_open :: proc(with_ahem: bool) {
	i := int(with_ahem)
	if g_pages[i] == nil {
		files := page.Font_Files {
			regular = #partial {
				.Mono  = #load("../../userspace/lib/font/JetBrainsMono-Regular.ttf"),
				.Sans  = #load("../../userspace/lib/font/LiberationSans-Regular.ttf"),
				.Serif = #load("../../userspace/lib/font/LiberationSerif-Regular.ttf"),
			},
			bold    = #partial {
				.Sans  = #load("../../userspace/lib/font/LiberationSans-Bold.ttf"),
				.Serif = #load("../../userspace/lib/font/LiberationSerif-Bold.ttf"),
			},
		}
		if with_ahem {
			ahem, found := file_read("fonts/Ahem.ttf", context.allocator)
			fmt.assertf(found, "the suite has no fonts/Ahem.ttf")
			files.regular[.Mono], files.bold[.Mono] = ahem, ahem
		}
		g_pages[i] = new(page.Page)
		is_open := page.open(g_pages[i], &files, sifts = true)
		assert(is_open, "a font cannot be read")
		g_pages[i].pictures, g_pages[i].values, g_pages[i].sends = picture_of, value_of, sent_of
	}
	g_page = g_pages[i]
}

page_load :: proc(text: string, with_ahem: bool) {
	page_open(with_ahem)
	page.load(g_page, transmute([]u8)text)
}

// Draws the top of a page. Without a path it is about:blank.
page_draw :: proc(path: string, into: ^Pixels, with_ahem: bool) {
	source, _ := source_read(path)
	g_path = path
	page_load(source.text, with_ahem)
	sheets_find()
	sheets_give()
	page.lay(g_page)
	page.paint(g_page, draw.surface(raw_data(into[:]), WIDTH, WIDTH, HEIGHT), 0, 0)
}

// -- Files --

is_xml :: proc(path: string) -> bool {
	return strings.has_suffix(path, ".xht") || strings.has_suffix(path, ".xhtml")
}

source_read :: proc(path: string) -> (s: Source, ok: bool) {
	if path == "" {
		return
	}
	data := file_read(path) or_return
	text := html_from_xml(string(data)) if is_xml(path) else string(data)
	s.text, s.has_ahem = ahem_rename(text)
	return s, true
}

uses_ahem :: proc(path: string) -> bool {
	source, _ := source_read(path)
	if source.has_ahem {
		return true
	}
	page_load(source.text, false)
	g_path = path
	sheets_find()
	for s in g_sheets {
		if s.path != "" && s.text != "" {
			if data, ok := file_read(s.path); ok {
				_, has := ahem_rename(string(data))
				if has {
					return true
				}
			}
		}
	}
	return false
}

/*
Ahem has square letters, so that a test can say where each edge is. lib:css knows no fonts by their names, only what
they come near, so here it goes by a name for the font with a fixed width, and takes its place.
*/
ahem_rename :: proc(text: string) -> (renamed: string, any_: bool) {
	b: strings.Builder
	last := 0
	for at := 0; at + 4 <= len(text); at += 1 {
		if !html.same(text[at:][:4], "ahem") {
			continue
		}
		before := text[at - 1] if at > 0 else ' '
		behind := text[at + 4] if at + 4 < len(text) else ' '
		if before == '/' || before == '_' || behind == '.' || behind == '_' || !in_font(text[:at]) {
			continue
		}
		if !any_ {
			b = strings.builder_make(0, len(text) + 64, context.temp_allocator)
			any_ = true
		}
		strings.write_string(&b, text[last:at])
		strings.write_string(&b, "Courier")
		last = at + 4
	}
	if !any_ {
		return text, false
	}
	strings.write_string(&b, text[last:])
	return strings.to_string(b), true
}

// Whether a declaration of a font ends here so far
in_font :: proc(text: string) -> bool {
	at := strings.last_index_any(text, ";{}<>")
	return strings.contains(strings.to_lower(text[at + 1:], context.temp_allocator), "font")
}

/*
XHTML as HTML, as neither lib:html nor browse reads XML: without its prolog and the marks of CDATA, with an end tag for
each element that ends itself, and with characters in place of entities in style sheets. Always without quirks. It is in
UTF-8 unless it says something else, which HTML has to be told: https://www.w3.org/TR/xml/#charencoding
*/
html_from_xml :: proc(text: string) -> string {
	MARK :: "\xEF\xBB\xBF"
	text := text
	text = strings.trim_prefix(text, MARK)
	b := strings.builder_make(0, len(text) + 256, context.temp_allocator)
	charset := "utf-8"
	if strings.has_prefix(text, "<?xml") {
		prolog := text[:max(strings.index(text, "?>"), 0)]
		if at := strings.index(prolog, "encoding="); at >= 0 {
			value := prolog[at + len("encoding="):]
			if end := strings.index_byte(value[min(1, len(value)):], value[0]) if value != "" else -1; end >= 0 {
				charset = value[1:][:end]
			}
		}
	}
	if strings.equal_fold(charset, "utf-8") {
		strings.write_string(&b, MARK + "<!DOCTYPE html>")
	} else {
		fmt.sbprintf(&b, "<!DOCTYPE html><meta charset=\"%s\">", charset)
	}
	raw := false // in a <style> or a <script>
	for at := 0; at < len(text); {
		rest := text[at:]
		skip :: proc(rest, mark: string) -> int {
			end := strings.index(rest, mark)
			return len(rest) if end < 0 else end + len(mark)
		}
		switch {
		case strings.has_prefix(rest, "<!--"):
			at += skip(rest, "-->")
		case strings.has_prefix(rest, "<?"):
			at += skip(rest, "?>")
		case strings.has_prefix(rest, "<!DOCTYPE"):
			end := strings.index_any(rest, "[>")
			at += skip(rest, "]>" if end >= 0 && rest[end] == '[' else ">")
		case strings.has_prefix(rest, "<![CDATA["):
			end := strings.index(rest, "]]>")
			inside := rest[len("<![CDATA["):end if end >= 0 else len(rest)]
			for i in 0 ..< len(inside) {
				if c := inside[i]; !raw && (c == '<' || c == '&') {
					strings.write_string(&b, "&lt;" if c == '<' else "&amp;")
				} else {
					strings.write_byte(&b, c)
				}
			}
			at += skip(rest, "]]>")
		case rest[0] == '<':
			end := 1
			quote := u8(0)
			for ; end < len(rest) && (quote != 0 || rest[end] != '>'); end += 1 {
				if c := rest[end]; quote != 0 {
					quote = 0 if c == quote else quote
				} else if c == '"' || c == '\'' {
					quote = c
				}
			}
			tag := rest[:min(end + 1, len(rest))]
			at += len(tag)
			for mark in ([]string{"<svg:", "</svg:"}) { // HTML knows SVG by its names, without a prefix
				if strings.has_prefix(tag, mark) {
					tag = strings.concatenate({mark[:len(mark) - len("svg:")], tag[len(mark):]}, context.temp_allocator)
				}
			}
			name_end := strings.index_any(tag[1:], " \t\r\n/>")
			name := tag[1:][:name_end if name_end >= 0 else len(tag) - 1]
			switch {
			case tag[min(1, len(tag) - 1)] == '/': raw = false
			case strings.has_suffix(tag, "/>"):
				strings.write_string(&b, tag[:len(tag) - 2])
				strings.write_string(&b, ">" if is_void(name) else fmt.tprintf("></%s>", name))
				continue
			case is_void(name): // its end tag would be one too many
				at += len("</>") + len(name) if strings.has_prefix(text[at:], fmt.tprintf("</%s>", name)) else 0
			case name == "style" || name == "script":
				raw = true
			}
			strings.write_string(&b, tag)
		case raw && rest[0] == '&':
			entity := false
			for pair in ([][2]string{{"&gt;", ">"}, {"&lt;", "<"}, {"&amp;", "&"}, {"&quot;", "\""}, {"&apos;", "'"}}) {
				if strings.has_prefix(rest, pair[0]) {
					strings.write_string(&b, pair[1])
					at += len(pair[0])
					entity = true
					break
				}
			}
			if !entity {
				strings.write_byte(&b, '&')
				at += 1
			}
		case:
			strings.write_byte(&b, rest[0])
			at += 1
		}
	}
	return strings.to_string(b)
}

// https://html.spec.whatwg.org/multipage/syntax.html#void-elements
is_void :: proc(name: string) -> bool {
	switch name {
	case "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr", "param":
		return true
	}
	return false
}

// -- Style sheets, as browse/parts.odin has them --

sheet_load :: proc(s: ^Sheet) {
	data, _ := file_read(s.path)
	s.text, _ = ahem_rename(string(data))
	// What the server of the tests would say: https://web-platform-tests.org/writing-tests/server-features.html#tests-requiring-special-headers
	if headers, ok := file_read(strings.concatenate({s.path, ".headers"}, context.temp_allocator)); ok {
		s.charset = html.charset_in(string(headers))
	}
}

sheets_find :: proc() {
	d := &g_page.d
	g_sheets = make([dynamic]Sheet, context.temp_allocator)
	for id := html.ROOT; id != 0; id = html.following(d, id) {
		n := &d.nodes[id]
		if n.kind != .Element || n.space != .None && !(n.space == .Svg && n.tag == .Style) || n.tag != .Style && n.tag != .Link {
			continue
		}
		s := Sheet{id = len(g_sheets) + 1, node = id}
		if n.tag == .Link {
			rel, _ := html.attr(d, id, "rel")
			href, there := html.attr(d, id, "href")
			is_sheet, is_other := false, false
			for word in strings.fields_iterator(&rel) {
				is_sheet |= html.same(word, "stylesheet")
				is_other |= html.same(word, "alternate")
			}
			if !there || !is_sheet || is_other {
				continue
			}
			s.path = path_from(g_path, href)
			if s.path == "" {
				continue
			}
			sheet_load(&s)
		}
		if len(g_sheets) < SHEETS_MOST {
			append(&g_sheets, s)
		}
	}
}

sheets_give :: proc() {
	d, c := &g_page.d, &g_page.c
	again: for _ in 0 ..< 16 {
		page.style_begin(g_page, WIDTH, HEIGHT)
		for s, i in g_sheets {
			media, limited := html.attr(d, s.node, "media")
			if s.parent == 0 && limited && media != "" && !css.sheet_fits(c, media) {
				continue
			}
			known := c.import_count
			if s.path == "" {
				for text := d.nodes[s.node].first; text != 0; text = d.nodes[text].next {
					css.sheet_add(c, html.text_of(d, d.nodes[text].text), i + 1)
				}
			} else {
				css.sheet_add(c, s.text, i + 1, s.layer, s.layered, s.charset)
			}
			for imported in c.imports[known:c.import_count] {
				if import_add(i, css.text_of(c, imported.url), css.text_of(c, imported.layer), imported.layered) {
					continue again
				}
			}
		}
		page.trees_give(g_page, adds = true)
		return
	}
}

import_add :: proc(by: int, reference, layer: string, layered: bool) -> bool {
	s := g_sheets[by]
	path := path_from(s.path if s.path != "" else g_path, reference)
	if path == "" || s.depth == IMPORT_DEPTH || len(g_sheets) == SHEETS_MOST {
		return false
	}
	for other in g_sheets {
		if other.path == path && other.parent == s.id {
			return false
		}
	}
	one := Sheet{id = len(g_sheets) + 1, parent = s.id, depth = s.depth + 1, node = s.node, path = path, layered = s.layered || layered}
	one.layer = s.layer
	if layer != "" {
		one.layer = fmt.tprintf("%s.%s", s.layer, layer) if s.layer != "" else strings.clone(layer, context.temp_allocator)
	}
	sheet_load(&one)
	inject_at(&g_sheets, by, one)
	return true
}

// -- Pictures --

picture_of :: proc "contextless" (_: rawptr, ask: page.Picture_Ask) -> (p: page.Picture, ok: bool) {
	context = g_context
	context.allocator = context.temp_allocator // the page asks for few
	if ask.node != 0 && g_page.d.nodes[ask.node].tag == .Svg {
		return inline_draw(ask)
	}
	reference, base := ask.url, g_path
	if ask.node != 0 {
		if tag := g_page.d.nodes[ask.node].tag; tag != .Img && tag != .Input {
			return
		}
		reference = html.attr(&g_page.d, ask.node, "src") or_return
	} else if ask.sheet > 0 && ask.sheet <= len(g_sheets) && g_sheets[ask.sheet - 1].path != "" {
		base = g_sheets[ask.sheet - 1].path
	}
	if reference == "" {
		return
	}
	name := reference if html.same(reference[:min(len(reference), 5)], "data:") else path_from(base, reference)
	found, is_known := g_pictures[name]
	if !is_known {
		found = picture_load(name)
		g_pictures[strings.clone(name, g_context.allocator)] = found
	}
	if !found.ok {
		return
	}
	if found.drawing != "" && ask.size != {} {
		return drawing_draw(found.drawing, found.picture, ask.size, 0xFF000000)
	}
	return found.picture, true
}


picture_load :: proc(name: string) -> (p: Picture) {
	data: []u8
	there: bool
	if html.same(name[:min(len(name), 5)], "data:") {
		data, there = data_read(name[5:])
	} else {
		data, there = file_read(name, g_context.allocator)
	}
	if !there {
		return
	}
	if svg.is_svg(data[:min(len(data), 512)]) {
		drawing_open()
		if svg.open(g_drawing, string(data)) == .None {
			p.drawing, p.ok = string(data), true
			p.picture.loose = g_drawing.loose
			p.picture.whole = {max(int(g_drawing.width + 0.5), 1), max(int(g_drawing.height + 0.5), 1)}
		}
		return
	}
	head: image.Picture
	error: image.Error
	switch {
	case image.is_png(data): head, error = image.png_header(data)
	case image.is_gif(data): head, error = image.gif_header(data)
	case: return
	}
	if error != .None || head.width * head.height > 16 << 20 {
		return
	}
	head.pixels = raw_data(make([]u8, head.width * head.height * 3))
	head.alpha = raw_data(make([]u8, head.width * head.height))
	if image.is_png(data) {
		image.png_decode(new(image.Decoder), &head, data, 0xFFFFFF)
	} else {
		image.gif_decode(new(image.Gif_Decoder), &head, data, 0xFFFFFF)
	}
	if head.rows == 0 {
		return
	}
	pixels := make([]u32, head.width * head.height, g_context.allocator)
	shape := image.shape_whole(&head)
	for y in 0 ..< head.height {
		image.shape_row(&head, shape, y, pixels[y * head.width:][:head.width])
	}
	p.picture = {surface = draw.surface(raw_data(pixels), head.width, head.width, head.height), whole = {head.width, head.height}}
	p.ok = true
	return
}

drawing_open :: proc() {
	if g_drawing == nil {
		g_drawing = new(svg.Drawing, g_context.allocator)
		g_room = make([]u8, ROOM_BYTES, g_context.allocator)
	}
}

inline_draw :: proc(ask: page.Picture_Ask) -> (p: page.Picture, ok: bool) {
	if ask.size == {} {
		return
	}
	text := page.svg_text(g_page, ask.node, ask.size, make([]u8, 512 << 10)) or_return
	return drawing_draw(text, {}, ask.size, ask.color)
}

drawing_draw :: proc(text: string, whole: page.Picture, size: [2]int, color: u32) -> (p: page.Picture, ok: bool) {
	drawing_open()
	p = whole
	if size.x * size.y > 4 << 20 || svg.open(g_drawing, text) != .None {
		return
	}
	g_drawing.color = color
	fonts := &g_page.type.fonts
	g_drawing.fonts = {.Sans = &fonts[.Sans], .Serif = &fonts[.Serif], .Mono = &fonts[.Mono]}
	if svg.render_bytes(g_drawing, size.x, size.y) > len(g_room) {
		return
	}
	black, white := make([]u32, size.x * size.y), make([]u32, size.x * size.y)
	work := 2 * svg.work_most(size.x, size.y)
	svg.render_through(g_drawing, black, white, size.x, size.y, g_room, 0, &work)
	p.surface = draw.surface(raw_data(black), size.x, size.x, size.y)
	return p, true
}

// https://www.rfc-editor.org/rfc/rfc2397.html#section-3
data_read :: proc(text: string) -> (data: []u8, ok: bool) {
	head, comma, body := strings.partition(text, ",")
	if comma == "" {
		return
	}
	plain := make([dynamic]u8, 0, len(body), g_context.allocator)
	for i := 0; i < len(body); i += 1 {
		if body[i] == '%' && i + 2 < len(body) {
			high, low := hex_digit(body[i + 1]), hex_digit(body[i + 2])
			if high >= 0 && low >= 0 {
				append(&plain, u8(high << 4 | low))
				i += 2
				continue
			}
		}
		append(&plain, body[i])
	}
	if !strings.has_suffix(head, ";base64") {
		return plain[:], true
	}
	count, bits, have := 0, u32(0), uint(0)
	for c in plain {
		value: u32
		switch c {
		case 'A' ..= 'Z': value = u32(c - 'A')
		case 'a' ..= 'z': value = u32(c - 'a') + 26
		case '0' ..= '9': value = u32(c - '0') + 52
		case '+': value = 62
		case '/': value = 63
		case: continue
		}
		bits, have = bits << 6 | value, have + 6
		if have >= 8 {
			have -= 8
			plain[count] = u8(bits >> have)
			count += 1
		}
	}
	return plain[:count], true
}

hex_digit :: proc(c: u8) -> int {
	switch c {
	case '0' ..= '9': return int(c - '0')
	case 'a' ..= 'f': return int(c - 'a') + 10
	case 'A' ..= 'F': return int(c - 'A') + 10
	}
	return -1
}

png_make :: proc(p: ^Pixels) -> []u8 {
	bytes := new([dynamic]u8, context.temp_allocator)
	bytes^ = make([dynamic]u8, context.temp_allocator)
	put :: proc "contextless" (user_ptr: rawptr, data: []u8) -> bool {
		context = g_context
		append((^[dynamic]u8)(user_ptr), ..data)
		return true
	}
	e := new(image.Encoder, context.temp_allocator)
	image.png_begin(e, WIDTH, HEIGHT, put, bytes)
	for y in 0 ..< HEIGHT {
		image.png_row(e, p[y * WIDTH:][:WIDTH])
	}
	image.png_end(e)
	return bytes[:]
}

// -- Controls, as they are before anybody has touched them --

// What it sends, where that is not what it shows
sent_of :: proc "contextless" (_: rawptr, node: html.Id) -> (value: string, on: bool) {
	d := &g_page.d
	if html.control_of(d, node) == .Select {
		if chosen := option_of(node); chosen != 0 {
			if sent, named := html.attr(d, chosen, "value"); named {
				return sent, true
			}
		}
	}
	return value_of(nil, node)
}

option_of :: proc "contextless" (list: html.Id) -> (chosen: html.Id) {
	d := &g_page.d
	first: html.Id
	for id := html.following(d, list, list); id != 0; id = html.following(d, id, list) {
		if d.nodes[id].tag == .Option {
			_, is_chosen := html.attr(d, id, "selected")
			first = id if first == 0 else first
			chosen = id if is_chosen else chosen
		}
	}
	return chosen if chosen != 0 else first
}

value_of :: proc "contextless" (_: rawptr, node: html.Id) -> (value: string, on: bool) {
	context = g_context
	d := &g_page.d
	switch html.control_of(d, node) {
	case .None, .Custom:
	case .Checkbox, .Radio:
		value, _ = html.attr(d, node, "value")
		_, on = html.attr(d, node, "checked")
	case .Area:
		if text := d.nodes[node].first; text != 0 {
			value = html.text_of(d, d.nodes[text].text)
		}
	case .Select:
		if chosen := option_of(node); chosen != 0 {
			on = true
			text := make([]u8, 256, context.temp_allocator)
			value = string(text[:html.text_collect(d, chosen, text)])
		}
	case .Text, .Password, .Hidden, .Submit, .Reset, .Button, .Image, .File:
		value, _ = html.attr(d, node, "value")
	}
	return
}
