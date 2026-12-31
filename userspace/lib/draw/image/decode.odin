#+vet !unused-procedures
/*
PNG pictures, read in full and written in one form. The other kinds have a file each. Section numbers are those of RFC 2083,
or of W3C's third edition (https://www.w3.org/TR/png-3/) where that is named. The caller has all the memory.
*/
// [spec:rfc-2083]
package image

import "base:intrinsics"
import "../../checksum"
import "../../compress/inflate"

// Reads a picture into three bytes per pixel, with its transparency apart or blended over a ground color, and
// keeps the rows that were good if the file is damaged.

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

Error :: enum u8 {
	None,
	Not_Png,
	Bad_Header,
	Too_Large,
	Unknown_Chunk,
	Bad_Palette,
	Truncated,
	Bad_Checksum,
	Bad_Chunk,
	Bad_Data,
	Too_Little_Data,
	Too_Much_Data, // but all rows are good
	Not_Jpeg,
	Not_Baseline, // a JPEG of another kind
	Unknown_Colors, // in a JPEG
	Unknown_Kind, // this and the next two only from load
	Folder,
	File_Too_Large,
}

error_text :: proc "contextless" (error: Error) -> string {
	@(static, rodata) texts := [Error]string {
		.None            = "",
		.Not_Png         = "This is not a PNG file",
		.Bad_Header      = "The header is damaged or unknown",
		.Too_Large       = "The picture is too large",
		.Unknown_Chunk   = "The file has a critical chunk that is unknown or misplaced",
		.Bad_Palette     = "The palette is missing or bad",
		.Truncated       = "The file breaks off",
		.Bad_Checksum    = "The file is damaged: a wrong checksum",
		.Bad_Chunk       = "The file is damaged: a bad chunk",
		.Bad_Data        = "The file is damaged: bad picture data",
		.Too_Little_Data = "The file has too little data for the picture",
		.Too_Much_Data   = "The file has more data than the picture needs",
		.Not_Jpeg        = "This is not a JPEG file",
		.Not_Baseline    = "JPEG files with 12 bits, without loss, or with arithmetic codes cannot be shown",
		.Unknown_Colors  = "The file stores its colors in an unknown way",
		.Unknown_Kind    = "Not a PNG, JPEG, GIF, WebP or ICO file",
		.Folder          = "This is a folder, not a picture",
		.File_Too_Large  = "The file is larger than 32 MiB",
	}
	return texts[error]
}

Picture :: struct {
	width, height, depth, color: int,
	interlaced:                  bool,
	rows:                        int, // from the top, that can be shown
	pixels:                      [^]u8, // three bytes each: red, green and blue
	alpha:                       [^]u8, // one each, 255 for opaque. nil: all are, or were blended over a ground
	blended:                     bool, // it has transparency that is not in `alpha`
	is_jpeg:                     bool,
	work:                        int, // bytes that its decoder wants besides, for a WebP
}

// So that a program can do something else during a long decode
Check :: proc "contextless" (user_ptr: rawptr)

// What reading one picture takes. Some 330 KiB: memory of its own, and never on the stack.
Decoder :: struct {
	picture:                 ^Picture,
	error:                   Error, // the first
	palette:                 [256][4]u8,
	palette_count:           int,
	ground:                  [3]u32, // the color behind
	key:                     [3]u32, // the transparent gray or color of tRNS
	has_key:                 bool,
	pass, last_pass:         int, // in PASSES
	pass_width, pass_height: int,
	pass_row:                int, // the one that is coming in
	row_bytes:               int, // it has, with its filter type
	fill:                    int, // that are there already
	current:                 int, // which of `rows` it is
	rows:                    [2][ROW_BYTES_MOST]u8,
	input:                   []u8, // the compressed data that `stream` has not read
	check:                   Check,
	user_ptr:                rawptr, // for `check`
	stream:                  inflate.Decoder,
}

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
note :: proc "contextless" (d: ^Decoder, error: Error) {
	if d.error == .None {
		d.error = error
	}
}

is_png :: proc "contextless" (data: []u8) -> bool {
	return len(data) >= len(SIGNATURE) && string(data[:len(SIGNATURE)]) == SIGNATURE
}

// Checks the signature and IHDR (3.1, 4.1.1). `data` is the start of the file.
png_header :: proc "contextless" (data: []u8) -> (picture: Picture, error: Error) {
	if !is_png(data) {
		return {}, .Not_Png
	}
	if len(data) < HEADER_BYTES {
		return {}, .Truncated
	}
	if number_read(data[8:]) != 13 || string(data[12:16]) != "IHDR" || checksum.crc32(data[12:29]) != number_read(data[29:]) {
		return {}, .Bad_Header
	}
	width, height := number_read(data[16:]), number_read(data[20:])
	depth, color := int(data[24]), int(data[25])
	if width == 0 || height == 0 || color > 6 || depth & (depth - 1) != 0 || depth & DEPTHS[color] == 0 ||
	   data[26] != 0 || data[27] != 0 || data[28] > 1 {
		return {}, .Bad_Header
	}
	if width > SIDE_MOST || height > SIDE_MOST || u64(width) * u64(height) > PIXELS_MOST {
		return {}, .Too_Large
	}
	return {width = int(width), height = int(height), depth = depth, color = color, interlaced = data[28] == 1}, .None
}

// 4.1.2; for other color types than 3 it is only a suggestion.
@(private)
palette_read :: proc "contextless" (d: ^Decoder, body: []u8) -> bool {
	picture, count := d.picture, len(body) / 3
	if count < 1 || count > 256 || len(body) % 3 != 0 || d.palette_count != 0 {
		return false
	}
	if picture.color != 3 {
		return true
	}
	if count > 1 << uint(picture.depth) {
		return false
	}
	d.palette = {0 ..< 256 = {3 = 255}} // black for an index out of range. Third edition, 13.1
	for i in 0 ..< count {
		d.palette[i] = {body[i * 3], body[i * 3 + 1], body[i * 3 + 2], 255}
	}
	d.palette_count = count
	return true
}

// 4.2.9; it comes after PLTE. Only for a palette it can be of any length, so there it must be `whole`.
@(private)
transparency_read :: proc "contextless" (d: ^Decoder, body: []u8, whole: bool) -> bool {
	color := d.picture.color
	switch {
	case color == 3 && whole && len(body) <= d.palette_count:
		for alpha, i in body {
			d.palette[i][3] = alpha
		}
		return true
	case color == 0 && len(body) == 2, color == 2 && len(body) == 6:
		for i in 0 ..< len(body) / 2 {
			// The bits above the depth do not count. Third edition, 11.3.1.1
			d.key[i] = (u32(body[i * 2]) << 8 | u32(body[i * 2 + 1])) & (1 << uint(d.picture.depth) - 1)
		}
		d.has_key = true
		return true
	}
	return false
}

// Walks the chunks and joins the IDAT data at the start of `data` (4.1.3). Damage ends the walk.
@(private)
chunks_read :: proc "contextless" (d: ^Decoder, data: []u8) -> (idat: []u8, error: Error) {
	joined := 0
	seen_idat, after_idat, ended: bool
	for at := HEADER_BYTES; !ended && len(data) - at >= 8; {
		length := int(number_read(data[at:]))
		name := string(data[at + 4:at + 8])
		rest := len(data) - at - 8
		whole := length <= rest - 4
		body := data[at + 8:at + 8 + min(length, rest)]
		good := whole && checksum.crc32(data[at + 4:at + 8 + length]) == number_read(data[at + 8 + length:])
		critical := data[at + 4] & 32 == 0 // 3.3
		if !whole {
			note(d, .Truncated)
		} else if !good {
			note(d, .Bad_Checksum)
		}
		after_idat |= seen_idat && name != "IDAT"
		switch name {
		case "IDAT":
			if after_idat {
				note(d, .Bad_Chunk)
			} else {
				seen_idat = true
				// This writes over earlier chunks, and may write over `name`.
				intrinsics.mem_copy(raw_data(data[joined:]), raw_data(body), len(body))
				joined += len(body)
			}
			ended = after_idat || !good
		case "PLTE":
			if seen_idat || !palette_read(d, body) {
				note(d, .Bad_Chunk)
			}
		case "tRNS":
			if seen_idat || !transparency_read(d, body, whole) {
				note(d, .Bad_Chunk)
			}
		case "IEND": ended = whole
		case:
			// An unknown critical chunk with a wrong CRC is damage, not an extension.
			if critical && good {
				return nil, .Unknown_Chunk
			}
			if critical {
				note(d, .Bad_Chunk)
			}
			ended = critical
		}
		if !whole {
			break
		}
		at += 12 + length
	}
	if !ended {
		note(d, .Truncated)
	}
	return data[:joined], .None
}

// Whether some of the picture may be transparent: by its color type, or a tRNS before its data (4.2.9).
png_is_clear :: proc "contextless" (data: []u8) -> bool {
	if len(data) < HEADER_BYTES || data[25] >= 4 {
		return len(data) >= HEADER_BYTES
	}
	for at := HEADER_BYTES; len(data) - at >= 8; {
		length := int(number_read(data[at:]))
		switch string(data[at + 4:at + 8]) {
		case "tRNS":         return true
		case "IDAT", "IEND": return false
		}
		if length > len(data) - at - 12 {
			return false
		}
		at += 12 + length
	}
	return false
}

// Passes without pixels are skipped (2.6).
@(private)
pass_begin :: proc "contextless" (d: ^Decoder) {
	for ; d.pass <= d.last_pass; d.pass += 1 {
		p := PASSES[d.pass]
		d.pass_width = (d.picture.width - p.x + p.step_x - 1) / p.step_x
		d.pass_height = (d.picture.height - p.y + p.step_y - 1) / p.step_y
		if d.pass_width > 0 && d.pass_height > 0 {
			break
		}
	}
	d.pass_row = 0
	d.fill = 0
	d.row_bytes = (d.pass_width * SAMPLES[d.picture.color] * d.picture.depth + 7) / 8 + 1
	// The row before the first one of a pass counts as zeroes (6.1).
	intrinsics.mem_zero(&d.rows[1 - d.current], ROW_BYTES_MOST)
}

// 6.2 to 6.6, a loop for each type as it runs for every byte. `step` leads to the pixel before. PDF has the same.
row_unfilter :: proc "contextless" (row, prior: []u8, filter: u8, step: int) {
	above := prior[:len(row)]
	if filter == 2 {
		for &x, i in row {
			x += above[i]
		}
		return
	}
	switch step if len(row) % step == 0 else 0 { // with a number that is known, most of a loop goes away
	case 1: pixels_unfilter(1, raw_data(row), raw_data(above), len(row), filter)
	case 2: pixels_unfilter(2, raw_data(row), raw_data(above), len(row), filter)
	case 3: pixels_unfilter(3, raw_data(row), raw_data(above), len(row), filter)
	case 4: pixels_unfilter(4, raw_data(row), raw_data(above), len(row), filter)
	case:
		for &x, i in row {
			a, b, c := i32(0), i32(above[i]), i32(0)
			if i >= step {
				a, c = i32(row[i - step]), i32(above[i - step])
			}
			x += u8(byte_guess(a, b, c, filter))
		}
	}
}

@(private)
byte_guess :: #force_inline proc "contextless" (a, b, c: i32, filter: u8) -> i32 {
	switch filter {
	case 1: return a
	case 3: return (a + b) / 2
	case 4:
		pa, pb, pc := abs(b - c), abs(a - c), abs(a + b - 2 * c)
		return a if pa <= pb && pa <= pc else b if pb <= pc else c
	}
	return 0
}

// The bytes of a pixel, of which there are STEP, at the same time
@(private)
pixels_unfilter :: proc "contextless" ($STEP: int, row, above: [^]u8, count: int, filter: u8) {
	Lane :: #simd[4]i32
	load :: #force_inline proc "contextless" (from: [^]u8) -> Lane {
		v: [4]u8
		#unroll for n in 0 ..< STEP {
			v[n] = from[n]
		}
		return cast(Lane)transmute(#simd[4]u8)v
	}
	store :: #force_inline proc "contextless" (to: [^]u8, x: Lane) {
		v := transmute([4]u8)cast(#simd[4]u8)x
		#unroll for n in 0 ..< STEP {
			to[n] = v[n]
		}
	}
	left, corner: Lane
	switch filter {
	case 1:
		for i := 0; i < count; i += STEP {
			left = (left + load(row[i:])) & Lane(255)
			store(row[i:], left)
		}
	case 3:
		for i := 0; i < count; i += STEP {
			left = (intrinsics.simd_shr(left + load(above[i:]), (#simd[4]u32)(1)) + load(row[i:])) & Lane(255)
			store(row[i:], left)
		}
	case 4:
		for i := 0; i < count; i += STEP {
			up := load(above[i:])
			by_left, by_up := up - corner, left - corner
			pa, pb, pc := intrinsics.simd_abs(by_left), intrinsics.simd_abs(by_up), intrinsics.simd_abs(by_left + by_up)
			guess := intrinsics.simd_select(intrinsics.simd_lanes_le(pb, pc), up, corner)
			guess = intrinsics.simd_select(intrinsics.simd_lanes_le(pa, pb) & intrinsics.simd_lanes_le(pa, pc), left, guess)
			left = (guess + load(row[i:])) & Lane(255)
			corner = up
			store(row[i:], left)
		}
	}
}

// Turns an unfiltered row into pixels.
@(private)
row_store :: proc "contextless" (d: ^Decoder, row: []u8) {
	picture, depth, p := d.picture, d.picture.depth, PASSES[d.pass]
	y := p.y + d.pass_row * p.step_y
	bottom := min(y + p.block_height, picture.height)
	// The rows of a plain RGB picture are already what is kept.
	if picture.color == 2 && depth == 8 && !d.has_key && !picture.interlaced {
		intrinsics.mem_copy(&picture.pixels[y * picture.width * 3], raw_data(row), len(row))
		if picture.alpha != nil {
			for &alpha in picture.alpha[y * picture.width:][:picture.width] {
				alpha = 255
			}
		}
		picture.rows = bottom
		return
	}
	if depth == 8 && !d.has_key && !picture.interlaced {
		switch picture.color {
		case 0: row_store_bytes(0, d, row, y)
		case 3: row_store_bytes(3, d, row, y)
		case 4: row_store_bytes(4, d, row, y)
		case 6: row_store_bytes(6, d, row, y)
		}
		picture.rows = bottom
		return
	}
	samples, most := SAMPLES[picture.color], u32(1) << uint(depth) - 1
	for i in 0 ..< d.pass_width {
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
			entry := d.palette[raw[0]]
			rgb = {u32(entry[0]), u32(entry[1]), u32(entry[2])}
			alpha = u32(entry[3])
		} else {
			// The key is compared before the depth is reduced (4.2.9).
			if d.has_key && raw[0] == d.key[0] && (picture.color == 0 || raw[1] == d.key[1] && raw[2] == d.key[2]) {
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
		if alpha != 255 && picture.alpha == nil {
			picture.blended = true
			rgb = (rgb * alpha + d.ground * (255 - alpha) + 127) / 255
		}
		x := p.x + i * p.step_x
		for by in y ..< bottom {
			for bx in x ..< min(x + p.block_width, picture.width) {
				out := picture.pixels[(by * picture.width + bx) * 3:]
				out[0], out[1], out[2] = u8(rgb[0]), u8(rgb[1]), u8(rgb[2])
				if picture.alpha != nil {
					picture.alpha[by * picture.width + bx] = u8(alpha)
				}
			}
		}
	}
	picture.rows = max(picture.rows, bottom)
}

// The same for what most pictures have: a byte for each sample, and nothing else to look at
@(private)
row_store_bytes :: proc "contextless" ($COLOR: int, d: ^Decoder, row: []u8, y: int) {
	SIZE :: 1 when COLOR == 0 || COLOR == 3 else 2 when COLOR == 4 else 4
	picture := d.picture
	width := picture.width
	from, to := raw_data(row[:width * SIZE]), picture.pixels[y * width * 3:]
	alphas := picture.alpha[y * width:] if picture.alpha != nil else nil
	for i in 0 ..< width {
		c := from[i * SIZE:]
		rgb: [3]u8
		alpha := u8(255)
		when COLOR == 3 {
			entry := d.palette[c[0]]
			rgb, alpha = entry.rgb, entry.a
		} else when COLOR == 6 {
			rgb, alpha = {c[0], c[1], c[2]}, c[3]
		} else {
			rgb = c[0]
			when COLOR == 4 {
				alpha = c[1]
			}
		}
		if alphas != nil {
			alphas[i] = alpha
		} else if alpha != 255 { // 10.8
			picture.blended = true
			a := u32(alpha)
			for &value, n in rgb {
				value = u8((u32(value) * a + d.ground[n] * (255 - a) + 127) / 255)
			}
		}
		to[i * 3], to[i * 3 + 1], to[i * 3 + 2] = rgb[0], rgb[1], rgb[2]
	}
}

// Takes the filtered rows as they are inflated, in chunks of any length. False: an unknown filter type.
@(private)
rows_take :: proc "contextless" (d: ^Decoder, bytes: []u8) -> bool {
	for left := bytes; len(left) > 0 && d.pass <= d.last_pass; {
		n := copy(d.rows[d.current][d.fill:d.row_bytes], left)
		d.fill += n
		left = left[n:]
		if d.fill < d.row_bytes {
			break
		}
		filter := d.rows[d.current][0]
		if filter > 4 {
			return false
		}
		row := d.rows[d.current][1:d.row_bytes]
		row_unfilter(row, d.rows[1 - d.current][1:d.row_bytes], filter, max(1, SAMPLES[d.picture.color] * d.picture.depth / 8))
		row_store(d, row)
		d.current = 1 - d.current
		d.fill = 0
		d.pass_row += 1
		if d.pass_row == d.pass_height {
			d.pass += 1
			pass_begin(d)
		}
	}
	return true
}

// In pieces, as a file can have millions of blocks and no output, and `check` has to be called meanwhile.
@(private)
input_read :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	d := (^Decoder)(user_ptr)
	if d.check != nil {
		d.check(d.user_ptr)
	}
	piece := d.input[:min(len(d.input), INPUT_BYTES)]
	d.input = d.input[len(piece):]
	return piece
}

/*
Decodes `data`, which is overwritten, into `picture`, which has what png_header found and `pixels` for all of it.
With `alpha` too, the transparency goes there and `ground` is not used.
Returns the first thing found wrong; `picture.rows` are good all the same. `d` needs no zeroes.
*/
png_decode :: proc "contextless" (d: ^Decoder, picture: ^Picture, data: []u8, ground: u32, check: Check = nil, user_ptr: rawptr = nil) -> Error {
	d.picture, d.error = picture, .None
	d.ground = {ground >> 16 & 255, ground >> 8 & 255, ground & 255}
	d.palette_count, d.has_key, d.current = 0, false, 0
	idat := chunks_read(d, data) or_return
	if picture.color == 3 && d.palette_count == 0 {
		return .Bad_Palette
	}
	first := 0 if picture.interlaced else 7
	d.last_pass = 6 if picture.interlaced else 7
	total := 0
	d.pass = first
	for pass_begin(d); d.pass <= d.last_pass; {
		total += d.row_bytes * d.pass_height
		d.pass += 1
		pass_begin(d)
	}
	d.pass = first
	pass_begin(d)
	if len(idat) == 0 {
		note(d, .Too_Little_Data)
		return d.error
	}
	d.input, d.check, d.user_ptr = idat, check, user_ptr
	inflate.decode_begin(&d.stream, .Zlib, nil, total, input_read, d)
	for chunk in inflate.decode_next(&d.stream) {
		if check != nil {
			check(user_ptr)
		}
		if !rows_take(d, chunk) {
			note(d, .Bad_Data)
			return d.error
		}
	}
	#partial switch d.stream.error {
	case .None, .Truncated:
		if d.stream.written < total || d.stream.error != .None {
			note(d, .Too_Little_Data)
		}
	case .Too_Long:     note(d, .Too_Much_Data)
	case .Bad_Checksum: note(d, .Bad_Checksum)
	case:               note(d, .Bad_Data)
	}
	return d.error
}
