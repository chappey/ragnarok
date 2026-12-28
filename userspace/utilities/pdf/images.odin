package pdf

import "lib:document/pdf"
import "lib:draw/image"
import "lib:fmt"
import "lib:ipc"
import "lib:system/utility"

/*
The pictures that are in a PDF as they are there, and not as a page shows them: ISO 32000-1, 8.9.5. A JPEG goes into a
file as it is. All others become a PNG, a row at a time, so that a large one takes no more memory. Services 55.20
*/

SAMPLES_MOST :: 4 // in a pixel
FOUND_MOST   :: 1 << 16 // our choice, pictures and forms of one page

// The rows of one picture, or of the mask that belongs to it.
Picture :: struct {
	stream:        pdf.Stream,
	piece:         []u8, // what is left of the last one
	width, height: int,
	colors, bits:  int, // samples in a pixel, and bits in a sample
	is_indexed:    bool,
	palette:       [256]u32,
	levels:        [SAMPLES_MOST][256]u8, // what a sample means, by its upper 8 bits: 0 to 255, or the place in `palette`
	next:          int, // row
	row:           [image.SIDE_MOST * SAMPLES_MOST * 2]u8,
	is_cut:        bool, // rows are missing
}

g_picture, g_mask: Picture

images_save :: proc "contextless" () {
	d := &g_document
	out, _ := utility.option("o")
	encoder := (^image.Encoder)(ipc.memory_new(size_of(image.Encoder)))
	is_seen := ipc.memory_new(len(d.entries))[:len(d.entries)]
	found := ([^]u32)(ipc.memory_new(FOUND_MOST * size_of(u32)))[:FOUND_MOST]
	total := 0
	for &page, index in d.pages {
		// Only numbers are kept, as what they mean may not stay in memory.
		first, last := 0, 0
		work_begin()
		if page.resources != 0 {
			resources_look(pdf.get(d, pdf.object_load(d, page.resources), "Resources"), is_seen, found, &last)
		}
		number := 0
		for first < last {
			work_begin()
			v := pdf.object_load(d, found[first])
			first += 1
			if v.kind != .Stream {
				continue
			}
			if !pdf.name_is(pdf.get(d, v, "Subtype"), "Image") { // a form, 8.10, or a pattern, 8.7.3
				resources_look(pdf.get(d, v, "Resources"), is_seen, found, &last)
				continue
			}
			number += 1
			total += 1
			used := d.arena.used
			image_save(v, index + 1, number, out.files, encoder)
			d.arena.used = used
		}
	}
	if total == 0 {
		utility.fail(g_name, ": there are no pictures in it")
	}
}

// Notes all that resources name and that was not there before. 7.8.3
resources_look :: proc "contextless" (resources: pdf.Value, is_seen: []u8, found: []u32, count: ^int) {
	d := &g_document
	for kind in ([?]string{"XObject", "Pattern"}) {
		dict := pdf.get(d, resources, kind)
		at := 0
		for _, v in pdf.entry_next(d, dict, &at) {
			if v.kind != .Reference || v.number >= f64(len(is_seen)) || count^ == len(found) {
				continue
			}
			if seen := &is_seen[u32(v.number)]; seen^ == 0 {
				seen^ = 1
				found[count^] = u32(v.number)
				count^ += 1
			}
		}
	}
}

image_save :: proc "contextless" (v: pdf.Value, page, number: int, folder: ^ipc.Files, encoder: ^image.Encoder) {
	d := &g_document
	@(static) buffer: [48]u8 // the name is needed until the file is complete
	name :: proc "contextless" (page, number: int, ending: string) -> string {
		return fmt.bprintf(buffer[:], "p%s%i_%i%s", "00" if page < 10 else "0" if page < 100 else "", page, number, ending)
	}
	p := &g_picture
	if why := picture_open(p, v); why != "" {
		for text in ([?]string{name(page, number, ""), " is left out: ", why, "\n"}) {
			utility.put(text)
		}
		return
	}
	if p.stream.codec == .Dct {
		file := name(page, number, ".jpg")
		utility.save_begin(folder, file, file)
		for len(p.piece) > 0 {
			utility.save_put(p.piece)
			p.piece = pdf.stream_next(d, &p.stream)
		}
		utility.save_keep()
		saved_put(file, p)
		return
	}

	// What is not seen of it: a mask as shades, a mask of ones and zeros, or some of its colors. 11.6.5.3, 8.9.6.3, 8.9.6.4
	mask := &g_mask
	has_mask, is_stencil := false, false
	keys: [2 * SAMPLES_MOST]f64
	key_count := 0
	if soft := pdf.get(d, v, "SMask"); soft.kind == .Stream {
		has_mask = picture_open(mask, soft) == ""
	} else if other := pdf.get(d, v, "Mask"); other.kind == .Stream {
		has_mask = picture_open(mask, other) == ""
		is_stencil = true
	} else if pdf.numbers_get(d, other, keys[:]) >= 2 * p.colors {
		key_count = p.colors
	}
	has_mask &&= mask.stream.codec == .None && mask.colors == 1 && !mask.is_indexed

	file := name(page, number, ".png")
	utility.save_begin(folder, file, file)
	put_png :: proc "contextless" (_: rawptr, bytes: []u8) -> bool {
		utility.save_put(bytes)
		return true
	}
	image.png_begin(encoder, p.width, p.height, put_png, alpha = has_mask || key_count > 0)
	@(static) line: [image.SIDE_MOST]u32
	for y in 0 ..< p.height {
		picture_row(p)
		if has_mask {
			for mask.next <= y * mask.height / p.height {
				picture_row(mask)
			}
		}
		for &pixel, x in line[:p.width] {
			color: [SAMPLES_MOST]u32
			is_hidden := key_count > 0
			for i in 0 ..< p.colors {
				sample := sample_get(p, x * p.colors + i)
				if i < key_count {
					is_hidden &&= f64(sample) >= keys[2 * i] && f64(sample) <= keys[2 * i + 1]
				}
				color[i] = u32(p.levels[i][sample >> 8 if p.bits == 16 else sample])
			}
			pixel = p.palette[color[0]] if p.is_indexed else color_make(color, p.colors)
			alpha := u32(0 if is_hidden else 255)
			if has_mask {
				alpha = u32(mask.levels[0][sample_upper(mask, x * mask.width / p.width)])
				if is_stencil { // 1 is what is not painted
					alpha = 255 - alpha
				}
			}
			pixel |= alpha << 24
		}
		image.png_row(encoder, line[:p.width])
	}
	if d.work <= 0 || !image.png_end(encoder) {
		utility.save_forget()
		utility.fail(file, ": ", pdf.error_text(.Too_Complex) if d.work <= 0 else "it could not be written")
	}
	utility.save_keep()
	saved_put(file, p)
}

saved_put :: proc "contextless" (file: string, p: ^Picture) {
	utility.put(file)
	utility.put("  ")
	utility.put_number(u64(p.width))
	utility.put(" x ")
	utility.put_number(u64(p.height))
	utility.put(", but some of it is missing in the file\n" if p.is_cut else "\n")
}

// Says why it cannot be read, or nothing.
picture_open :: proc "contextless" (p: ^Picture, v: pdf.Value) -> string {
	d := &g_document
	d.work = pdf.WORK_OPEN // for each, as one can be large
	p.width, p.height = pdf.integer(pdf.get(d, v, "Width")), pdf.integer(pdf.get(d, v, "Height"))
	if p.width < 1 || p.height < 1 || p.width > image.SIDE_MOST || p.height > image.SIDE_MOST {
		return "it has no size, or is too large"
	}
	p.next, p.is_cut = 0, false
	ok: bool
	p.stream, ok = pdf.stream_open(d, v)
	#partial switch p.stream.codec {
	case .None, .Dct:
	case .Jpx:   return "it is JPEG 2000"
	case .Jbig2: return "it is JBIG2"
	case .Ccitt: return "it is a fax (CCITT)"
	case:        return "its filter is not known"
	}
	if ok {
		p.piece = pdf.stream_next(d, &p.stream)
	}
	if !ok || len(p.piece) == 0 {
		return "there is nothing in it"
	}
	if p.stream.codec == .Dct {
		return ""
	}
	p.bits = pdf.integer(pdf.get(d, v, "BitsPerComponent"), 8)
	is_mask := pdf.get(d, v, "ImageMask")
	p.colors, p.is_indexed = 1, false
	if is_mask.kind == .Bool && is_mask.number == 1 { // 0 is what gets ink, 8.9.6.2, so it becomes black
		p.bits = 1
	} else if !space_read(p, pdf.get(d, v, "ColorSpace")) {
		return "its colors are of a kind that is not read"
	}
	switch p.bits {
	case 1, 2, 4, 8, 16:
	case: return "its samples have an odd size"
	}
	// 8.9.5.2
	most := f64(int(1) << uint(min(p.bits, 8)) - 1)
	decode: [2 * SAMPLES_MOST]f64
	given := pdf.numbers_get(d, pdf.get(d, v, "Decode"), decode[:]) >= 2 * p.colors
	for i in 0 ..< p.colors {
		low, high := decode[2 * i], decode[2 * i + 1]
		if !given {
			low, high = 0, most if p.is_indexed else 1
		}
		for &level, sample in p.levels[i][:int(most) + 1] {
			value := low + f64(sample) * (high - low) / most
			level = u8(clamp(value if p.is_indexed else value * 255, 0, 255) + 0.5)
		}
	}
	return ""
}

// 8.6. What a file says about the exact colors of a device is not used, as in lib:document/pdf.
space_read :: proc "contextless" (p: ^Picture, given: pdf.Value) -> bool {
	d := &g_document
	if p.colors = space_colors(given); p.colors > 0 {
		return true
	}
	at := 0
	name, _ := pdf.item_get(d, given, &at)
	if !pdf.name_is(name, "Indexed") { // 8.6.6.3
		return false
	}
	under, _ := pdf.item_get(d, given, &at)
	count := space_colors(under)
	most, _ := pdf.item_get(d, given, &at)
	table, _ := pdf.item_get(d, given, &at)
	if count == 0 || (table.kind != .Stream && d.crypt.is_on) { // such a table would have to be decrypted
		return false
	}
	bytes: [256 * SAMPLES_MOST]u8
	if table.kind == .Stream {
		if stream, ok := pdf.stream_open(d, table); ok {
			pdf.stream_load(d, &stream, bytes[:])
		}
	} else {
		at = 0
		for &b in bytes {
			b = pdf.string_byte(table, &at) or_break
		}
	}
	last := clamp(pdf.integer(most), 0, 255)
	for &pixel, i in p.palette {
		color: [SAMPLES_MOST]u32
		for b, k in bytes[min(i, last) * count:][:count] {
			color[k] = u32(b)
		}
		pixel = color_make(color, count)
	}
	p.colors, p.is_indexed = 1, true
	return true
}

// How many numbers a color has in a space that is gray, RGB, or CMYK, and 0 for any other.
space_colors :: proc "contextless" (space: pdf.Value) -> int {
	d := &g_document
	name, profile := space, pdf.Value{}
	if space.kind == .Array {
		at := 0
		name, _ = pdf.item_get(d, space, &at)
		profile, _ = pdf.item_get(d, space, &at)
	}
	buffer: [16]u8
	switch pdf.name_text(name, buffer[:]) {
	case "DeviceGray", "CalGray": return 1
	case "DeviceRGB", "CalRGB":   return 3
	case "DeviceCMYK":            return 4
	case "ICCBased":
		switch count := pdf.integer(pdf.get(d, profile, "N")); count {
		case 1, 3, 4: return count
		}
	}
	return 0
}

// 0x00RRGGBB. For CMYK the plain rule of 10.3.5.
color_make :: proc "contextless" (c: [SAMPLES_MOST]u32, count: int) -> u32 {
	switch count {
	case 1: return c[0] * 0x010101
	case 4: return (255 - min(c[0] + c[3], 255)) << 16 | (255 - min(c[1] + c[3], 255)) << 8 | (255 - min(c[2] + c[3], 255))
	}
	return c[0] << 16 | c[1] << 8 | c[2]
}

// The next row. One that is missing has only zeros.
picture_row :: proc "contextless" (p: ^Picture) {
	row := p.row[:(p.width * p.colors * p.bits + 7) / 8]
	filled := 0
	for filled < len(row) && !p.is_cut {
		if len(p.piece) == 0 {
			p.piece = pdf.stream_next(&g_document, &p.stream)
			p.is_cut = len(p.piece) == 0
		}
		n := copy(row[filled:], p.piece)
		p.piece = p.piece[n:]
		filled += n
	}
	for &b in row[filled:] {
		b = 0
	}
	p.next += 1
}

sample_get :: #force_inline proc "contextless" (p: ^Picture, i: int) -> int {
	switch p.bits {
	case 8:  return int(p.row[i])
	case 16: return int(p.row[2 * i]) << 8 | int(p.row[2 * i + 1])
	}
	bits := uint(p.bits)
	at := uint(i) * bits
	return int(p.row[at / 8] >> (8 - bits - at % 8) & (1 << bits - 1))
}

sample_upper :: #force_inline proc "contextless" (p: ^Picture, i: int) -> int {
	return sample_get(p, i) >> uint(8 if p.bits == 16 else 0)
}
