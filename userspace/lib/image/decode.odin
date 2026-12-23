#+vet !unused-procedures
/*
PNG pictures, read in full and written in one form. Section numbers are those of RFC 2083, or of W3C's
third edition (https://www.w3.org/TR/png-3/) where that is named. The caller has all the memory.
*/
package image

import "base:intrinsics"
import "../inflate"

// Reads one picture at a time into three bytes per pixel, blended over a ground color, and keeps the rows
// that were good if the file is damaged.

FILE_BYTES_MOST :: 32 << 20
SIDE_MOST       :: 16384
PIXELS_MOST     :: 24_000_000
HEADER_BYTES    :: 33 // signature and IHDR
@(private)
SIGNATURE :: "\x89PNG\r\n\x1a\n"
@(private)
ROW_BYTES_MOST  :: SIDE_MOST * 8 + 1 // 16-bit RGBA and the filter type
@(private)
INPUT_BYTES     :: 65536 // our choice: read between two checks

Picture :: struct {
	width, height, depth, color: int,
	interlaced:                  bool,
	rows:                        int,    // from the top, that can be shown
	trouble:                     string, // what is wrong with the file, or ""
}

@(private)
g_decoder: inflate.Decoder
@(private)
g_target: ^Picture
@(private)
g_out: [^]u8 // three bytes per pixel
@(private)
g_palette: [256][4]u8
@(private)
g_palette_count: int
@(private)
g_ground: [3]u32 // the color behind
@(private)
g_key: [3]u32 // the transparent gray or color of tRNS
@(private)
g_has_key: bool
@(private)
g_pass, g_last_pass: int // in PASSES
@(private)
g_pass_width, g_pass_height: int
@(private)
g_pass_row: int // the one that is coming in
@(private)
g_row_bytes: int // it has, with its filter type
@(private)
g_fill: int // that are there already
@(private)
g_current: int // which of g_rows it is
@(private)
g_rows: [2][ROW_BYTES_MOST]u8
// Which pixels of the picture a pass has, and the block that each fills, so that a broken picture stays
// whole (10.9).
@(private)
Pass :: struct {
	x, y:                      int,
	step_x, step_y:            int,
	block_width, block_height: int,
}
// Adam7 (2.6) and, last, no interlace.
@(rodata)
@(private)
PASSES := [8]Pass{
	{0, 0, 8, 8, 8, 8}, {4, 0, 8, 8, 4, 8}, {0, 4, 4, 8, 4, 4}, {2, 0, 4, 4, 2, 4},
	{0, 2, 2, 4, 2, 2}, {1, 0, 2, 2, 1, 2}, {0, 1, 1, 2, 1, 1}, {0, 0, 1, 1, 1, 1},
}
@(rodata)
@(private)
SAMPLES := [7]int{1, 0, 3, 1, 2, 0, 4} // per pixel of each color type
@(rodata)
@(private)
DEPTHS := [7]int{1 | 2 | 4 | 8 | 16, 0, 8 | 16, 1 | 2 | 4 | 8, 8 | 16, 0, 8 | 16} // allowed for each

@(private)
number_read :: proc "contextless" (b: []u8) -> u32 {
	return u32((^u32be)(raw_data(b[:4]))^)
}

// Only the first thing found wrong is kept, as the rest tends to follow from it.
@(private)
note :: proc "contextless" (picture: ^Picture, what: string) {
	if picture.trouble == "" {
		picture.trouble = what
	}
}

// Checks the signature and IHDR (3.1, 4.1.1). `data` is the start of the file.
png_header :: proc "contextless" (data: []u8) -> (picture: Picture, error: string) {
	if len(data) == 0 {
		return picture, "The file is empty"
	}
	if len(data) < 8 || string(data[:8]) != SIGNATURE {
		return picture, "This is not a PNG file"
	}
	if len(data) < HEADER_BYTES {
		return picture, "The file breaks off in its header"
	}
	if number_read(data[8:]) != 13 || string(data[12:16]) != "IHDR" {
		return picture, "The first chunk is not a header"
	}
	if inflate.crc_32(data[12:29]) != number_read(data[29:]) {
		return picture, "The header has a wrong CRC"
	}
	width, height := number_read(data[16:]), number_read(data[20:])
	if width == 0 || height == 0 {
		return picture, "The picture has no pixels"
	}
	if width > SIDE_MOST || height > SIDE_MOST || u64(width) * u64(height) > PIXELS_MOST {
		return picture, "The picture is too large"
	}
	depth, color := int(data[24]), int(data[25])
	if color > 6 || depth & (depth - 1) != 0 || depth & DEPTHS[color] == 0 {
		return picture, "Unknown color type or bit depth"
	}
	if data[26] != 0 || data[27] != 0 || data[28] > 1 {
		return picture, "Unknown compression, filter or interlace method"
	}
	return {width = int(width), height = int(height), depth = depth, color = color, interlaced = data[28] == 1}, ""
}

// 4.1.2; for other color types than 3 it is only a suggestion.
@(private)
palette_read :: proc "contextless" (body: []u8) -> bool {
	picture, count := g_target, len(body) / 3
	if count < 1 || count > 256 || len(body) % 3 != 0 || g_palette_count != 0 {
		return false
	}
	if picture.color != 3 {
		return true
	}
	if count > 1 << uint(picture.depth) {
		return false
	}
	for i in 0 ..< count {
		g_palette[i] = {body[i * 3], body[i * 3 + 1], body[i * 3 + 2], 255}
	}
	g_palette_count = count
	return true
}

// 4.2.9; it comes after PLTE. Only for a palette it can be of any length, so there it must be `whole`.
@(private)
transparency_read :: proc "contextless" (body: []u8, whole: bool) -> bool {
	color := g_target.color
	switch {
	case color == 3 && whole && len(body) <= g_palette_count:
		for alpha, i in body {
			g_palette[i][3] = alpha
		}
		return true
	case color == 0 && len(body) == 2, color == 2 && len(body) == 6:
		for i in 0 ..< len(body) / 2 {
			// The bits above the depth do not count. Third edition, 11.3.1.1
			g_key[i] = (u32(body[i * 2]) << 8 | u32(body[i * 2 + 1])) & (1 << uint(g_target.depth) - 1)
		}
		g_has_key = true
		return true
	}
	return false
}

// Walks the chunks and joins the IDAT data at the start of `data` (4.1.3). Damage ends the walk.
@(private)
chunks_read :: proc "contextless" (data: []u8) -> (idat: []u8, error: string) {
	picture := g_target
	joined := 0
	seen_idat, after_idat, ended: bool
	for at := HEADER_BYTES; !ended && len(data) - at >= 8; {
		length := int(number_read(data[at:]))
		name := string(data[at + 4:at + 8])
		rest := len(data) - at - 8
		whole := length <= rest - 4
		body := data[at + 8:at + 8 + min(length, rest)]
		good := whole && inflate.crc_32(data[at + 4:at + 8 + length]) == number_read(data[at + 8 + length:])
		critical := data[at + 4] & 32 == 0 // 3.3
		if !whole {
			note(picture, "the file breaks off")
		} else if !good {
			note(picture, "wrong CRC in the picture data" if name == "IDAT" else "wrong CRC in a chunk")
		}
		after_idat |= seen_idat && name != "IDAT"
		switch name {
		case "IDAT":
			if after_idat {
				note(picture, "IDAT chunks are apart")
			} else {
				seen_idat = true
				// This writes over earlier chunks, and may write over `name`.
				intrinsics.mem_copy(raw_data(data[joined:]), raw_data(body), len(body))
				joined += len(body)
			}
			ended = after_idat || !good
		case "PLTE":
			if seen_idat || !palette_read(body) {
				note(picture, "a bad PLTE chunk")
			}
		case "tRNS":
			if seen_idat || !transparency_read(body, whole) {
				note(picture, "a bad tRNS chunk")
			}
		case "IEND": ended = whole
		case:
			// An unknown critical chunk with a wrong CRC is damage, not an extension.
			if critical && good {
				return nil, "The file needs an unknown critical chunk"
			}
			if critical {
				note(picture, "a damaged chunk")
			}
			ended = critical
		}
		if !whole {
			break
		}
		at += 12 + length
	}
	if !ended {
		note(picture, "the file breaks off")
	}
	return data[:joined], ""
}

// Passes without pixels are skipped (2.6).
@(private)
pass_begin :: proc "contextless" () {
	for ; g_pass <= g_last_pass; g_pass += 1 {
		p := PASSES[g_pass]
		g_pass_width = (g_target.width - p.x + p.step_x - 1) / p.step_x
		g_pass_height = (g_target.height - p.y + p.step_y - 1) / p.step_y
		if g_pass_width > 0 && g_pass_height > 0 {
			break
		}
	}
	g_pass_row = 0
	g_fill = 0
	g_row_bytes = (g_pass_width * SAMPLES[g_target.color] * g_target.depth + 7) / 8 + 1
	// The row before the first one of a pass counts as zeroes (6.1).
	intrinsics.mem_zero(&g_rows[1 - g_current], ROW_BYTES_MOST)
}

// 6.2 to 6.6, a loop for each type as it runs for every byte. `step` leads to the pixel before.
@(private)
row_unfilter :: proc "contextless" (row, prior: []u8, filter: u8, step: int) {
	switch filter {
	case 1:
		for i in step ..< len(row) {
			row[i] += row[i - step]
		}
	case 2:
		for &x, i in row {
			x += prior[i]
		}
	case 3:
		for &x, i in row {
			x += u8((int(row[i - step] if i >= step else 0) + int(prior[i])) / 2)
		}
	case 4:
		for &x, i in row {
			a, b, c := 0, int(prior[i]), 0
			if i >= step {
				a, c = int(row[i - step]), int(prior[i - step])
			}
			pa, pb, pc := abs(b - c), abs(a - c), abs(a + b - 2 * c)
			x += u8(a if pa <= pb && pa <= pc else b if pb <= pc else c)
		}
	}
}

// Turns an unfiltered row into pixels. False: a palette index is out of range.
@(private)
row_store :: proc "contextless" (row: []u8) -> bool {
	picture, depth, p := g_target, g_target.depth, PASSES[g_pass]
	y := p.y + g_pass_row * p.step_y
	bottom := min(y + p.block_height, picture.height)
	// The rows of a plain RGB picture are already what is kept.
	if picture.color == 2 && depth == 8 && !g_has_key && !picture.interlaced {
		intrinsics.mem_copy(&g_out[y * picture.width * 3], raw_data(row), len(row))
		picture.rows = bottom
		return true
	}
	samples, most := SAMPLES[picture.color], u32(1) << uint(depth) - 1
	for i in 0 ..< g_pass_width {
		raw: [4]u32
		for n in 0 ..< samples {
			// 2.3: below 8 bits the leftmost pixel is in the high bits.
			index := i * samples + n
			switch depth {
			case 8:  raw[n] = u32(row[index])
			case 16: raw[n] = u32(row[index * 2]) << 8 | u32(row[index * 2 + 1])
			case:    raw[n] = u32(row[index * depth >> 3] >> uint(8 - depth - index * depth & 7)) & most
			}
		}
		rgb, alpha := [3]u32{}, u32(255)
		if picture.color == 3 {
			if int(raw[0]) >= g_palette_count {
				return false
			}
			entry := g_palette[raw[0]]
			rgb = {u32(entry[0]), u32(entry[1]), u32(entry[2])}
			alpha = u32(entry[3])
		} else {
			// The key is compared before the depth is reduced (4.2.9).
			if g_has_key && raw[0] == g_key[0] && (picture.color == 0 || raw[1] == g_key[1] && raw[2] == g_key[2]) {
				alpha = 0
			}
			// Linear scaling to 8 bits (10.4)
			if depth != 8 {
				for &value in raw {
					value = (value * 255 + most / 2) / most
				}
			}
			rgb = {raw[0], raw[1], raw[2]} if picture.color & 2 != 0 else raw[0]
			if picture.color >= 4 {
				alpha = raw[samples - 1]
			}
		}
		// 10.8
		if alpha != 255 {
			rgb = (rgb * alpha + g_ground * (255 - alpha) + 127) / 255
		}
		x := p.x + i * p.step_x
		for by in y ..< bottom {
			for bx in x ..< min(x + p.block_width, picture.width) {
				out := g_out[(by * picture.width + bx) * 3:]
				out[0], out[1], out[2] = u8(rgb[0]), u8(rgb[1]), u8(rgb[2])
			}
		}
	}
	picture.rows = max(picture.rows, bottom)
	return true
}

// Takes the filtered rows as they are inflated, in chunks of any length.
@(private)
rows_take :: proc "contextless" (bytes: []u8) -> string {
	for left := bytes; len(left) > 0 && g_pass <= g_last_pass; {
		n := copy(g_rows[g_current][g_fill:g_row_bytes], left)
		g_fill += n
		left = left[n:]
		if g_fill < g_row_bytes {
			break
		}
		filter := g_rows[g_current][0]
		if filter > 4 {
			return "an unknown filter type"
		}
		row := g_rows[g_current][1:g_row_bytes]
		row_unfilter(row, g_rows[1 - g_current][1:g_row_bytes], filter, max(1, SAMPLES[g_target.color] * g_target.depth / 8))
		if !row_store(row) {
			return "a palette index out of range"
		}
		g_current = 1 - g_current
		g_fill = 0
		g_pass_row += 1
		if g_pass_row == g_pass_height {
			g_pass += 1
			pass_begin()
		}
	}
	return ""
}

// Decodes `data`, which is overwritten, into width * height * 3 bytes. Returns why nothing can be shown.
// `check` is called now and then meanwhile.
png_decode :: proc "contextless" (picture: ^Picture, data: []u8, pixels: [^]u8, ground: u32, check: proc "contextless" () = nil) -> string {
	g_target, g_out = picture, pixels
	g_ground = {ground >> 16 & 255, ground >> 8 & 255, ground & 255}
	g_palette_count, g_has_key, g_current = 0, false, 0
	idat, refused := chunks_read(data)
	if refused != "" {
		return refused
	}
	if picture.color == 3 && g_palette_count == 0 {
		return "The palette is missing or bad"
	}
	first := 0 if picture.interlaced else 7
	g_last_pass = 6 if picture.interlaced else 7
	total := 0
	g_pass = first
	for pass_begin(); g_pass <= g_last_pass; {
		total += g_row_bytes * g_pass_height
		g_pass += 1
		pass_begin()
	}
	g_pass = first
	pass_begin()
	if len(idat) == 0 {
		note(picture, "no picture data")
		return ""
	}
	// In pieces, as a file can have millions of blocks and no output, and `check` has to be called meanwhile.
	Input :: struct {
		left:  []u8,
		check: proc "contextless" (),
	}
	input := Input{idat, check}
	inflate.decode_begin(&g_decoder, .Zlib, nil, total, proc "contextless" (user_ptr: rawptr) -> []u8 {
		input := (^Input)(user_ptr)
		if input.check != nil {
			input.check()
		}
		piece := input.left[:min(len(input.left), INPUT_BYTES)]
		input.left = input.left[len(piece):]
		return piece
	}, rawptr(&input))
	for chunk in inflate.decode_next(&g_decoder) {
		if check != nil {
			check()
		}
		if wrong := rows_take(chunk); wrong != "" {
			note(picture, wrong)
			return ""
		}
	}
	switch {
	case g_decoder.error == .Too_Long: note(picture, "more data than the picture needs")
	case g_decoder.error != .None:     note(picture, inflate.error_text(g_decoder.error))
	case g_decoder.written < total:    note(picture, "too little data for the picture")
	}
	return ""
}
