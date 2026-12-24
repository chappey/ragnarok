package pdf

import "lib:fmt"
import "lib:ipc"
import "lib:pdf"
import "lib:tool"

/*
A new PDF from pages of others. An object is written as soon as it is found, with a number of its own, and all that it
refers to is written after it. So what no page needs stays behind, and only one file is in memory at a time. Streams are
copied as they are. ISO 32000-1, 7.5. Services 55.21
*/

CATALOG_NUMBER   :: 1 // our choice, as the next one
PAGES_NUMBER     :: 2 // all pages are right below one node. 7.7.3
OUT_PAGES_MOST   :: 1 << 17 // our choice
LAYERS_MOST      :: 1 << 16 // our choice
ORDERS_MOST      :: 16 // files at once, as many as a tool can have
LAYER_OFF        :: u32(1 << 31) // beside a number
DEEP_MOST        :: 64 // our choice, of arrays and dictionaries within each other, and of nodes above a page
UNSEEN           :: u32(0)
LEFT_OUT         :: max(u32) // a page that nobody wants. What refers to it refers to nothing

g_writer: struct {
	at:          u64, // bytes so far
	count:       u32, // numbers that are given away
	offsets:     []u32, // by new numbers
	numbers:     []u32, // of the file that is read: the new one for each old one
	queue:       []u32, // old numbers that are yet to be written
	first, last: int, // of it
	pages:       []u32,
	page_count:  int,
	info:        u32,
	is_merge:    bool,
	layers:      u32, // the object that says which of them are seen, 8.11.4
	layer_list:  []u32, // all of them, of a merge
	layer_count: int,
	orders:      [ORDERS_MOST]u32, // how each file lists them
	order_count: int,
	version:     [3]u8,
}

merge :: proc "contextless" (words: []tool.Word) {
	writer_begin()
	g_writer.is_merge = true
	g_writer.layer_list = ([^]u32)(ipc.memory_new(LAYERS_MOST * size_of(u32)))[:LAYERS_MOST]
	for word in words {
		file_open(word)
		sealed_refuse()
		pages_add(0, pdf.page_count(&g_document) - 1)
		file_close()
	}
	layers_put()
	writer_end()
}

split :: proc "contextless" (range: string) {
	first, last := pages_read(range)
	sealed_refuse()
	writer_begin()
	pages_add(first, last)
	writer_end()
}

// What is copied as it is would stay encrypted, in a file that does not say so. A new file is only kept at its end.
sealed_refuse :: proc "contextless" () {
	if g_document.crypt.is_on {
		tool.fail(g_name, ": it is encrypted, so its pages cannot be copied")
	}
}

writer_begin :: proc "contextless" () {
	w := &g_writer
	new_ :: proc "contextless" (count: int) -> []u32 {
		return ([^]u32)(ipc.memory_new(count * size_of(u32)))[:count]
	}
	w.offsets, w.numbers, w.queue, w.pages = new_(pdf.OBJECTS_MOST), new_(pdf.OBJECTS_MOST), new_(pdf.OBJECTS_MOST), new_(OUT_PAGES_MOST)
	w.count, w.version = PAGES_NUMBER, {'1', '.', '0'}
	out, _ := tool.option("o")
	tool.save_begin(out.files, "", out.text)
	put("%PDF-1.0\n%\xE2\xE3\xCF\xD3\n") // 7.5.2. The version comes at the end
}

// What the tables need, 7.5.4 and 7.5.5.
writer_end :: proc "contextless" () {
	w := &g_writer
	object_begin(PAGES_NUMBER)
	put("<</Type/Pages/Count ")
	put_number(u64(w.page_count))
	put("/Kids[")
	for number, i in w.pages[:w.page_count] {
		put("\n" if i % 8 == 0 else " ")
		reference_put(number)
	}
	put("]>>")
	object_end()
	object_begin(CATALOG_NUMBER)
	put("<</Type/Catalog/Pages ")
	reference_put(PAGES_NUMBER)
	if w.layers != 0 {
		put("/OCProperties ")
		reference_put(w.layers)
	}
	put(">>")
	object_end()

	table := w.at
	put("xref\n0 ")
	put_number(u64(w.count) + 1)
	put("\n0000000000 65535 f \n") // each line has 20 bytes
	for offset in w.offsets[1:][:w.count] {
		line := [20]u8{0 ..< 20 = '0'}
		n := offset
		for i := 9; n > 0; i -= 1 {
			line[i] = '0' + u8(n % 10)
			n /= 10
		}
		copy(line[10:], " 00000 n \n")
		put(string(line[:]))
	}
	put("trailer\n<</Size ")
	put_number(u64(w.count) + 1)
	put("/Root ")
	reference_put(CATALOG_NUMBER)
	if w.info != 0 {
		put("/Info ")
		reference_put(w.info)
	}
	put(">>\nstartxref\n")
	put_number(table)
	put("\n%%EOF\n")
	tool.save_patch(5, w.version[:])
	tool.save_keep()
}

// Adds pages of the file that is open, and all that belongs to them.
pages_add :: proc "contextless" (first, last: int) {
	w, d := &g_writer, &g_document
	version: [3]u8
	if text := pdf.version_text(d, &version); text > string(w.version[:]) {
		copy(w.version[:], text)
	}
	for &number in w.numbers {
		number = UNSEEN
	}
	for page in d.pages {
		w.numbers[page.object] = LEFT_OUT
	}
	base := w.page_count
	if base + last - first >= len(w.pages) {
		tool.save_forget()
		tool.fail("that is more than 131072 pages")
	}
	for page in d.pages[first:last + 1] {
		number := number_new()
		w.pages[w.page_count] = number
		w.page_count += 1
		if w.numbers[page.object] == LEFT_OUT { // one that is there twice is found by its first number
			w.numbers[page.object] = number
		}
	}
	w.first, w.last = 0, 0
	for page, i in first ..= last {
		page_put(&d.pages[page], w.pages[base + i])
	}
	work_begin()
	if about := pdf.find(d, d.trailer, "Info"); w.info == 0 && about.kind == .Reference && pdf.has_entries(pdf.resolve(d, about)) {
		w.info = number_of(about)
	}
	if layers := pdf.find(d, pdf.get(d, d.trailer, "Root"), "OCProperties"); is_there(layers) {
		if w.is_merge {
			layers_add(pdf.resolve(d, layers))
		} else if layers.kind == .Reference {
			w.layers = number_of(layers)
		} else if layers.kind == .Dict {
			w.layers = number_new()
			object_begin(w.layers)
			value_put(layers)
			object_end()
		}
	}
	for w.first < w.last {
		old := w.queue[w.first]
		w.first += 1
		work_begin()
		v := pdf.object_load(d, old)
		// These are written anew, or left out. Something always leads back to them.
		for type in ([?]string{"Page", "Pages", "Catalog", "ObjStm", "XRef"}) {
			if pdf.name_is(pdf.find(d, v, "Type"), type) {
				v = {}
				break
			}
		}
		object_begin(w.numbers[old])
		if v.kind == .Stream {
			bytes := pdf.stream_bytes(d, v)
			put("<<")
			entries_put(v, {"Length"})
			put("/Length ")
			put_number(u64(len(bytes)))
			put(">>\nstream\n")
			put(string(bytes))
			put("\nendstream")
		} else {
			value_put(v)
		}
		object_end()
	}
}

// A page with what it gets from the nodes above it, which stay behind. 7.7.3.4
page_put :: proc "contextless" (page: ^pdf.Page, number: u32) {
	d := &g_document
	work_begin()
	object_begin(number)
	put("<</Type/Page/Parent ")
	reference_put(PAGES_NUMBER)
	v := pdf.object_load(d, page.object)
	entries_put(v, {"Type", "Parent", "B"}) // the last are threads of articles, which are in the catalog
	parent := pdf.find(d, v, "Parent")
	keys := [?]string{"MediaBox", "CropBox", "Rotate"}
	has: [len(keys)]bool
	for key, i in keys {
		has[i] = is_there(pdf.find(d, v, key))
	}
	// All of the page is written now: what is loaded from here on can take the place of its text.
	if page.resources != page.object {
		put("/Resources")
		resources := pdf.find(d, pdf.object_load(d, page.resources), "Resources") if page.resources != 0 else {}
		if is_there(resources) {
			value_put(resources)
		} else {
			put("<<>>")
		}
	}
	for key, i in keys {
		above := parent
		for _ in 0 ..< DEEP_MOST {
			if has[i] || above.kind != .Reference {
				break
			}
			node := pdf.resolve(d, above)
			above = pdf.find(d, node, "Parent")
			if value := pdf.find(d, node, key); is_there(value) {
				put("/")
				put(key)
				value_put(value)
				has[i] = true
			}
		}
	}
	if !has[0] {
		put("/MediaBox[")
		for x in page.box {
			real_put(f64(x))
		}
		put("]")
	}
	put(">>")
	object_end()
}

is_there :: proc "contextless" (v: pdf.Value) -> bool {
	return v.kind != .None && v.kind != .Null
}

// Notes the layers of a file, and which are off, so that what was hidden stays so among those of others.
layers_add :: proc "contextless" (properties: pdf.Value) {
	w, d := &g_writer, &g_document
	in_list :: proc "contextless" (list, v: pdf.Value) -> bool {
		at := 0
		for item in pdf.item_next(&g_document, list, &at) {
			if item.kind == .Reference && item.number == v.number {
				return true
			}
		}
		return false
	}
	all, first := pdf.get(d, properties, "OCGs"), pdf.get(d, properties, "D")
	on, off := pdf.get(d, first, "ON"), pdf.get(d, first, "OFF")
	most_are_off := pdf.name_is(pdf.get(d, first, "BaseState"), "OFF")
	at := 0
	for layer in pdf.item_next(d, all, &at) {
		number := number_of(layer) if layer.kind == .Reference else 0
		if number == 0 {
			continue
		}
		if w.layer_count == len(w.layer_list) {
			tool.save_forget()
			tool.fail("that is more than 65536 layers")
		}
		is_off := !in_list(on, layer) if most_are_off else in_list(off, layer)
		w.layer_list[w.layer_count] = number | (LAYER_OFF if is_off else 0)
		w.layer_count += 1
	}
	if order := pdf.get(d, first, "Order"); order.kind == .Array && w.order_count < len(w.orders) {
		number := number_new()
		object_begin(number)
		value_put(order)
		object_end()
		w.orders[w.order_count] = number
		w.order_count += 1
	}
}

layers_put :: proc "contextless" () {
	w := &g_writer
	if w.layer_count == 0 {
		return
	}
	list_put :: proc "contextless" (numbers: []u32, only_off: bool) {
		for number in numbers {
			if number & LAYER_OFF != 0 || !only_off {
				put(" ")
				reference_put(number &~ LAYER_OFF)
			}
		}
		put("]")
	}
	w.layers = number_new()
	object_begin(w.layers)
	put("<</OCGs[")
	list_put(w.layer_list[:w.layer_count], false)
	put("/D<</OFF[")
	list_put(w.layer_list[:w.layer_count], true)
	put("/Order[")
	list_put(w.orders[:w.order_count], false)
	put(">>>>")
	object_end()
}

// -- Numbers of objects --

number_new :: proc "contextless" () -> u32 {
	w := &g_writer
	if w.count + 1 >= u32(len(w.offsets)) {
		tool.save_forget()
		tool.fail("that is more than a million objects")
	}
	w.count += 1
	return w.count
}

// The new number of what a reference means, or 0 if it is not there.
number_of :: proc "contextless" (v: pdf.Value) -> u32 {
	w := &g_writer
	if v.number < 1 || v.number >= f64(len(g_document.entries)) {
		return 0
	}
	number := &w.numbers[u32(v.number)]
	if number^ == LEFT_OUT {
		return 0
	}
	if number^ == UNSEEN {
		number^ = number_new()
		w.queue[w.last] = u32(v.number)
		w.last += 1
	}
	return number^
}

// Each object may take as much work as a page.
work_begin :: proc "contextless" () {
	g_document.work, g_document.nesting = pdf.WORK_PAGE, 0
}

object_begin :: proc "contextless" (number: u32) {
	g_writer.offsets[number] = u32(g_writer.at) // all files together are smaller than 4 GiB
	put_number(u64(number))
	put(" 0 obj\n")
}

object_end :: proc "contextless" () {
	put("\nendobj\n")
	if g_document.work <= 0 && g_document.bytes != nil { // then some of it may be missing
		tool.save_forget()
		tool.fail(g_name, ": ", pdf.error_text(.Too_Complex))
	}
}

// -- Values, 7.3 --

value_put :: proc "contextless" (v: pdf.Value, depth := 0) {
	d := &g_document
	switch v.kind {
	case .None, .Null, .Word, .Bytes: put(" null") // the last only comes from string_open
	case .Bool:               put(" true" if v.number == 1 else " false")
	case .Integer, .Real:     real_put(v.number)
	case .Name:
		put("/")
		put(string(v.data))
	case .String:
		put("(")
		if is_whole(v.data) {
			put(string(v.data))
		}
		put(")")
	case .Hex:
		put("<")
		put(string(v.data))
		put(">")
	case .Reference:
		number := number_of(v)
		put(" ")
		if number != 0 {
			reference_put(number)
		} else {
			put("null")
		}
	case .Array:
		put("[")
		for at := 0; depth < DEEP_MOST; {
			from := pdf.blanks_skip(v.data, at)
			item, next, _ := pdf.value_read(v.data, from)
			if item.kind == .None || !pdf.charge(d, next - at) {
				break
			}
			item_put(item, v.data[from:next], depth)
			at = next
		}
		put("]")
	case .Dict, .Stream:
		put("<<")
		entries_put(v, {}, depth)
		put(">>")
	}
}

// All entries of a dictionary but some.
entries_put :: proc "contextless" (dict: pdf.Value, without: []string, depth := 0) {
	d := &g_document
	if !pdf.has_entries(dict) || depth >= DEEP_MOST {
		return
	}
	next := 0
	entries: for at := 0; ; at = next {
		key, from, _ := pdf.value_read(dict.data, at)
		next = from
		if key.kind == .None {
			break
		}
		if key.kind != .Name {
			continue
		}
		from = pdf.blanks_skip(dict.data, from)
		v: pdf.Value
		v, next, _ = pdf.value_read(dict.data, from)
		if v.kind == .None || !pdf.charge(d, next - at) {
			break
		}
		for name in without {
			if pdf.name_is(key, name) {
				continue entries
			}
		}
		put("\n/")
		put(string(key.data))
		item_put(v, dict.data[from:next], depth)
	}
}

// One of a container, of which the text is there: a number stays as it was written.
item_put :: proc "contextless" (v: pdf.Value, text: []u8, depth: int) {
	if pdf.is_number(v) {
		put(" ")
		put(string(text))
	} else {
		value_put(v, depth + 1)
	}
}

// Whether a literal string ends where it should, 7.3.4.2. In a damaged file it may not.
is_whole :: proc "contextless" (data: []u8) -> bool {
	depth := 0
	for at := 0; at < len(data); at += 1 {
		switch data[at] {
		case '\\':
			at += 1
			if at == len(data) {
				return false
			}
		case '(': depth += 1
		case ')':
			if depth -= 1; depth < 0 {
				return false
			}
		}
	}
	return depth == 0
}

reference_put :: proc "contextless" (number: u32) {
	put_number(u64(number))
	put(" 0 R")
}

// Up to 6 digits behind the point, as no exponent is allowed. 7.3.3
real_put :: proc "contextless" (value: f64) {
	put(" -" if value < 0 else " ")
	millionths := u64(min(abs(value), 1e12) * 1e6 + 0.5)
	put_number(millionths / 1_000_000)
	if rest := millionths % 1_000_000; rest != 0 {
		text := [7]u8{0 = '.', 1 ..< 7 = '0'}
		for i := 6; rest > 0; i -= 1 {
			text[i] = '0' + u8(rest % 10)
			rest /= 10
		}
		put(string(text[:]))
	}
}

put_number :: proc "contextless" (value: u64) {
	digits: [20]u8
	put(fmt.format_u64(&digits, value))
}

put :: proc "contextless" (text: string) {
	tool.save_put(transmute([]u8)text) // which ends the program if it fails
	g_writer.at += u64(len(text))
}
