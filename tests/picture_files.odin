package tests

import "core:hash"
import "core:slice"
import "core:testing"
import "lib:image"

/*
Files of each kind that lib:image reads, made here from pixels that are known, then cut at every length and damaged.
What it says about real files was compared with other decoders elsewhere, as core:image cannot be in one program with a
package of the same name. Only the JPEG and lossy WebP files come from elsewhere, though the pictures are ours:
core:image/jpeg and libwebp wrote them from picture_color.
*/

@(private = "file")
SPARE :: 64 // bytes around the memory that a decoder gets, which it must not touch
@(private = "file")
SPARE_BYTE :: 0xA5
@(private = "file")
GROUND :: 0x204060

@(private = "file")
Read :: struct {
	picture: image.Picture,
	error:   image.Error,
}

@(private = "file")
Decoders :: struct #raw_union {
	png:  image.Decoder,
	jpeg: image.Jpeg_Decoder,
	gif:  image.Gif_Decoder,
	webp: image.Webp_Decoder,
}

// Reads a file as `load` does. It is copied, as the PNG decoder writes over it.
@(private = "file")
file_read :: proc(t: ^testing.T, d: ^Decoders, file: []u8, has_alpha := true) -> (r: Read) {
	guarded :: proc(bytes: int) -> []u8 {
		all := make([]u64, (bytes + 7) / 8 + 2 * SPARE / 8, context.temp_allocator)
		slice.fill(slice.to_bytes(all), SPARE_BYTE)
		return slice.to_bytes(all)[SPARE:][:bytes]
	}
	is_whole :: proc(memory: []u8) -> bool {
		start := raw_data(memory)[-SPARE:]
		for i in 0 ..< SPARE {
			if start[i] != SPARE_BYTE || start[SPARE + len(memory) + i] != SPARE_BYTE {
				return false
			}
		}
		return true
	}
	data := guarded(len(file))
	copy(data, file)
	p := new(image.Picture, context.temp_allocator)
	part := data
	kind: enum {Png, Jpeg, Gif, Webp, Ico}
	switch {
	case image.is_png(data):  p^, r.error = image.png_header(data)
	case image.is_jpeg(data): kind = .Jpeg; p^, r.error = image.jpeg_header(data)
	case image.is_gif(data):  kind = .Gif; p^, r.error = image.gif_header(data)
	case image.is_webp(data): kind = .Webp; p^, r.error = image.webp_header(data)
	case image.is_ico(data):
		part, r.error = image.ico_part(data, 0)
		if r.error == .None && image.is_png(part) {
			p^, r.error = image.png_header(part)
		} else if r.error == .None {
			kind = .Ico
			p^, r.error = image.ico_header(part)
		}
	case: r.error = .Unknown_Kind
	}
	if r.error != .None {
		return
	}
	pixels := guarded(p.width * p.height * 3)
	alpha := guarded(p.width * p.height)
	work := guarded(p.work)
	p.pixels = raw_data(pixels)
	p.alpha = raw_data(alpha) if has_alpha && kind != .Jpeg else nil
	switch kind {
	case .Png:  r.error = image.png_decode(&d.png, p, part, GROUND)
	case .Jpeg: r.error = image.jpeg_decode(&d.jpeg, p, data)
	case .Gif:  r.error = image.gif_decode(&d.gif, p, data, GROUND)
	case .Webp: r.error = image.webp_decode(&d.webp, p, data, work, GROUND)
	case .Ico:  r.error = image.ico_decode(p, part, GROUND)
	}
	r.picture = p^
	testing.expect(t, is_whole(data) && is_whole(pixels) && is_whole(alpha) && is_whole(work), "wrote outside of its memory")
	testing.expect(t, p.rows >= 0 && p.rows <= p.height)
	return
}

// `want` has red, green, blue and alpha of each pixel.
@(private = "file")
pixels_check :: proc(t: ^testing.T, d: ^Decoders, file: []u8, width, height: int, want: [][4]u8, within := 0, loc := #caller_location) {
	for has_alpha in ([]bool{true, false}) {
		r := file_read(t, d, file, has_alpha)
		p := &r.picture
		testing.expect_value(t, r.error, image.Error.None, loc)
		testing.expect_value(t, [3]int{p.width, p.height, p.rows}, [3]int{width, height, height}, loc)
		if r.error != .None || p.width != width || p.height != height {
			return
		}
		ground := [3]int{GROUND >> 16 & 0xFF, GROUND >> 8 & 0xFF, GROUND & 0xFF}
		for w, i in want {
			a := int(w[3])
			for k in 0 ..< 3 {
				color := int(w[k])
				if p.alpha == nil {
					color = (color * a + ground[k] * (255 - a) + 127) / 255
				}
				if abs(int(p.pixels[i * 3 + k]) - color) > within {
					testing.expectf(t, false, "%d,%d color %d: %d, not %d", i % width, i / width, k, p.pixels[i * 3 + k], color, loc = loc)
					return
				}
			}
			if p.alpha != nil && p.alpha[i] != w[3] {
				testing.expectf(t, false, "%d,%d alpha: %d, not %d", i % width, i / width, p.alpha[i], w[3], loc = loc)
				return
			}
		}
	}
}

// A file that breaks off says so, unless only some of the last `spare` bytes are missing and nothing changes. The rows
// that it claims are those of the whole picture. With several scans they are only less sharp (17.6), so `is_sharp` is false.
@(private = "file")
cuts_check :: proc(t: ^testing.T, d: ^Decoders, file: []u8, spare := 0, is_sharp := true, loc := #caller_location) {
	whole := file_read(t, d, file).picture
	for cut in 0 ..< len(file) {
		r := file_read(t, d, file[:cut])
		p := &r.picture
		if r.error == .None && (cut < len(file) - spare || p.rows < whole.rows) {
			testing.expectf(t, false, "%d of %d bytes are no error", cut, len(file), loc = loc)
			return
		}
		if p.rows == 0 || r.error != .None && (!is_sharp || p.interlaced) {
			continue
		}
		count := p.rows * p.width
		if !slice.equal(p.pixels[:count * 3], whole.pixels[:count * 3]) || p.alpha != nil && !slice.equal(p.alpha[:count], whole.alpha[:count]) {
			testing.expectf(t, false, "%d of %d bytes: not all of %d rows are good", cut, len(file), p.rows, loc = loc)
			return
		}
	}
}

@(private = "file")
damage_check :: proc(t: ^testing.T, d: ^Decoders, dice: ^Dice, file: []u8) {
	bad := make([]u8, len(file), context.temp_allocator)
	for round in 0 ..< 100 {
		copy(bad, file)
		damage(dice, bad)
		file_read(t, d, bad, round & 1 == 0)
	}
}

@(private = "file")
Bits :: struct { // lowest first
	out:  [dynamic]u8,
	word: u64,
	have: uint,
}

@(private = "file")
bits_put :: proc(b: ^Bits, value: int, count: uint) {
	b.word |= u64(value) << b.have
	b.have += count
	for b.have >= 8 {
		append(&b.out, u8(b.word))
		b.word >>= 8
		b.have -= 8
	}
}

@(private = "file")
bits_end :: proc(b: ^Bits) {
	if b.have > 0 {
		bits_put(b, 0, 8 - b.have)
	}
}

@(private = "file")
u32_put :: proc(b: ^[dynamic]u8, value: u32) {
	append(b, u8(value), u8(value >> 8), u8(value >> 16), u8(value >> 24))
}

@(private = "file")
u16_put :: proc(b: ^[dynamic]u8, value: int) {
	append(b, u8(value), u8(value >> 8))
}

// -- PNG. RFC 2083 --

@(private = "file")
Png_Case :: struct {
	color, depth:   int,
	width, height:  int,
	is_interlaced:  bool,
	has_trns:       bool,
}

@(private = "file")
png_sample :: proc(c: Png_Case, x, y, part: int) -> int {
	return (x * 37 + y * 91 + x * y * 5 + part * 50 + x << 9 + y << 11) & (1 << uint(c.depth) - 1)
}

@(private = "file")
png_make :: proc(c: Png_Case) -> (file: []u8, want: [][4]u8) {
	number :: proc(b: ^[dynamic]u8, value: u32) {
		append(b, u8(value >> 24), u8(value >> 16), u8(value >> 8), u8(value))
	}
	chunk :: proc(b: ^[dynamic]u8, name: string, body: []u8) {
		number(b, u32(len(body)))
		start := len(b)
		append(b, name)
		append(b, ..body)
		number(b, hash.crc32(b[start:]))
	}
	parts_of := [7]int{1, 0, 3, 1, 2, 0, 4} // 2.4
	parts := parts_of[c.color]
	most := 1 << uint(c.depth) - 1

	palette := make([dynamic]u8, context.temp_allocator)
	trns := make([dynamic]u8, context.temp_allocator)
	key: [3]int
	if c.color == 3 {
		for i in 0 ..= most {
			append(&palette, u8(i * 3), u8(255 - i), u8(i * 7))
			if c.has_trns && i <= most / 2 { // the others are opaque
				append(&trns, u8(i * 11))
			}
		}
	} else if c.has_trns {
		for k in 0 ..< parts {
			key[k] = png_sample(c, c.width / 2, c.height / 2, k)
			append(&trns, u8(key[k] >> 8), u8(key[k]))
		}
	}

	want = make([][4]u8, c.width * c.height, context.temp_allocator)
	for &w, i in want {
		s: [4]int
		for k in 0 ..< parts {
			s[k] = png_sample(c, i % c.width, i / c.width, k)
		}
		of :: proc(sample, depth: int) -> u8 { // to the nearest. Third edition, 13.12
			most := 1 << uint(depth) - 1
			return u8((sample * 255 + most / 2) / most)
		}
		is_key := c.has_trns && s.rgb == key
		switch c.color {
		case 0, 4: w = {of(s[0], c.depth), of(s[0], c.depth), of(s[0], c.depth), of(s[1], c.depth) if c.color == 4 else 0 if is_key else 255}
		case 2, 6: w = {of(s[0], c.depth), of(s[1], c.depth), of(s[2], c.depth), of(s[3], c.depth) if c.color == 6 else 0 if is_key else 255}
		case 3:    w = {palette[s[0] * 3], palette[s[0] * 3 + 1], palette[s[0] * 3 + 2], trns[s[0]] if s[0] < len(trns) else 255}
		}
	}

	// 2.6: where the passes begin, and their steps
	passes := [][4]int{{0, 0, 8, 8}, {4, 0, 8, 8}, {0, 4, 4, 8}, {2, 0, 4, 4}, {0, 2, 2, 4}, {1, 0, 2, 2}, {0, 1, 1, 2}}
	if !c.is_interlaced {
		passes = {{0, 0, 1, 1}}
	}
	step := max(1, parts * c.depth / 8)
	raw := make([dynamic]u8, context.temp_allocator)
	for p in passes {
		above := make([]u8, (c.width * parts * c.depth + 7) / 8, context.temp_allocator)
		for y := p[1]; y < c.height && p[0] < c.width; y += p[3] {
			row := make([dynamic]u8, context.temp_allocator)
			word, have := 0, uint(0) // highest first
			for x := p[0]; x < c.width; x += p[2] {
				for k in 0 ..< parts {
					word = word << uint(c.depth) | png_sample(c, x, y, k)
					have += uint(c.depth)
					for have >= 8 {
						have -= 8
						append(&row, u8(word >> have))
					}
				}
			}
			if have > 0 {
				append(&row, u8(word << (8 - have)))
			}
			filter := (y / p[3] + 4) % 5 // 6: all of them, and the first row with one that looks above it
			append(&raw, u8(filter))
			for value, i in row {
				left := int(row[i - step]) if i >= step else 0
				up := int(above[i])
				corner := int(above[i - step]) if i >= step else 0
				guess := 0
				switch filter {
				case 1: guess = left
				case 2: guess = up
				case 3: guess = (left + up) / 2
				case 4: // 6.6
					q := left + up - corner
					a, b, e := abs(q - left), abs(q - up), abs(q - corner)
					guess = left if a <= b && a <= e else up if b <= e else corner
				}
				append(&raw, value - u8(guess))
			}
			copy(above, row[:])
		}
	}

	out := make([dynamic]u8, context.temp_allocator)
	append(&out, "\x89PNG\r\n\x1a\n")
	head := make([dynamic]u8, context.temp_allocator)
	number(&head, u32(c.width))
	number(&head, u32(c.height))
	append(&head, u8(c.depth), u8(c.color), 0, 0, 1 if c.is_interlaced else 0)
	chunk(&out, "IHDR", head[:])
	if len(palette) > 0 {
		chunk(&out, "PLTE", palette[:])
	}
	if len(trns) > 0 {
		chunk(&out, "tRNS", trns[:])
	}
	packed := make([dynamic]u8, context.temp_allocator) // RFC 1950 and 1951, 3.2.4: as it is
	append(&packed, 0x78, 0x01)
	for rest := raw[:]; len(rest) > 0; {
		n := min(len(rest), 1000)
		append(&packed, 1 if n == len(rest) else 0)
		u16_put(&packed, n)
		u16_put(&packed, ~n)
		append(&packed, ..rest[:n])
		rest = rest[n:]
	}
	number(&packed, hash.adler32(raw[:]))
	chunk(&out, "IDAT", packed[:len(packed) / 3])
	chunk(&out, "IDAT", packed[len(packed) / 3:])
	chunk(&out, "IEND", nil)
	return out[:], want
}

@(rodata, private = "file")
PNG_KINDS := [?][2]int{{0, 1}, {0, 2}, {0, 4}, {0, 8}, {0, 16}, {2, 8}, {2, 16}, {3, 1}, {3, 2}, {3, 4}, {3, 8}, {4, 8}, {4, 16}, {6, 8}, {6, 16}}

@(test)
png_reads_every_kind :: proc(t: ^testing.T) {
	d := new(Decoders)
	defer free(d)
	dice: Dice
	for kind in PNG_KINDS {
		for is_interlaced in ([]bool{false, true}) {
			for has_trns in ([]bool{false, true}) {
				if has_trns && kind[0] >= 4 {
					continue
				}
				for size in ([][2]int{{1, 1}, {3, 2}, {5, 9}, {33, 17}}) {
					defer free_all(context.temp_allocator)
					c := Png_Case{kind[0], kind[1], size[0], size[1], is_interlaced, has_trns}
					file, want := png_make(c)
					pixels_check(t, d, file, c.width, c.height, want)
					if testing.failed(t) {
						testing.expectf(t, false, "%v", c)
						return
					}
				}
				c := Png_Case{kind[0], kind[1], 9, 7, is_interlaced, has_trns}
				file, _ := png_make(c)
				cuts_check(t, d, file)
				damage_check(t, d, &dice, file)
				free_all(context.temp_allocator)
			}
		}
	}
}

// Where the encoders write to
@(private = "file")
Sink :: struct {
	bytes: [1 << 17]u8,
	count: int,
}

@(private = "file")
sink_put :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
	s := (^Sink)(user_ptr)
	if len(bytes) > len(s.bytes) - s.count {
		return false
	}
	s.count += copy(s.bytes[s.count:], bytes)
	return true
}

@(test)
png_comes_back_as_it_was :: proc(t: ^testing.T) {
	d, e, sink := new(Decoders), new(image.Encoder), new(Sink)
	defer { free(d); free(e); free(sink) }
	dice: Dice
	for size in ([][2]int{{1, 1}, {7, 5}, {64, 3}, {101, 77}}) {
		for has_alpha in ([]bool{false, true}) {
			defer free_all(context.temp_allocator)
			want := make([][4]u8, size[0] * size[1], context.temp_allocator)
			row := make([]u32, size[0], context.temp_allocator)
			sink.count = 0
			image.png_begin(e, size[0], size[1], sink_put, sink, has_alpha)
			for y in 0 ..< size[1] {
				for &pixel, x in row {
					w := &want[y * size[0] + x]
					w^ = {u8(x * 3), u8(y * 5), u8(roll(&dice, 256)), u8(roll(&dice, 256)) if has_alpha else 255}
					pixel = u32(w[3]) << 24 | u32(w[0]) << 16 | u32(w[1]) << 8 | u32(w[2])
				}
				image.png_row(e, row)
			}
			testing.expect(t, image.png_end(e))
			pixels_check(t, d, sink.bytes[:sink.count], size[0], size[1], want)
		}
	}
}

// -- JPEG --

@(private = "file")
JPEG_WIDTH :: 43
@(private = "file")
JPEG_HEIGHT :: 35

@(private = "file")
picture_color :: proc(x, y: int) -> [3]u8 {
	return {u8(20 + x * 5), u8(230 - y * 5), u8(60 + x * 2 + y * 2)}
}

@(private = "file")
picture_make :: proc(width, height: int) -> [][4]u8 {
	want := make([][4]u8, width * height, context.temp_allocator)
	for &w, i in want {
		w.rgb = picture_color(i % width, i / width)
		w.a = 255
	}
	return want
}

@(test)
jpeg_reads_what_others_wrote :: proc(t: ^testing.T) {
	Case :: struct {
		file:     []u8,
		within:   int, // the losses of the encoder, and colors that stand for several pixels
		is_sharp: bool,
	}
	cases := []Case {
		{#load("pictures/baseline_444.jpg"), 4, true},
		{#load("pictures/baseline_422.jpg"), 7, true},
		{#load("pictures/baseline_420.jpg"), 9, true},
		{#load("pictures/restart_420.jpg"), 9, true},
		{#load("pictures/extended_420.jpg"), 9, true}, // changed to quantizers of 16 bits, and to the last two tables of codes
		{#load("pictures/progressive_444.jpg"), 4, false},
		{#load("pictures/progressive_420.jpg"), 9, false},
	}
	d := new(Decoders)
	defer free(d)
	dice: Dice
	for c, i in cases {
		pixels_check(t, d, c.file, JPEG_WIDTH, JPEG_HEIGHT, picture_make(JPEG_WIDTH, JPEG_HEIGHT), c.within)
		cuts_check(t, d, c.file, 2, c.is_sharp) // the marker at the end
		damage_check(t, d, &dice, c.file)
		if testing.failed(t) {
			testing.expectf(t, false, "file %d", i)
			return
		}
		free_all(context.temp_allocator)
	}
}

@(test)
jpeg_comes_back_nearly_as_it_was :: proc(t: ^testing.T) {
	d, e, sink := new(Decoders), new(image.Jpeg_Encoder), new(Sink)
	defer { free(d); free(e); free(sink) }
	for size in ([][2]int{{1, 1}, {8, 8}, {17, 9}, {JPEG_WIDTH, JPEG_HEIGHT}}) {
		for sampling in image.Jpeg_Sampling {
			defer free_all(context.temp_allocator)
			want := picture_make(size[0], size[1])
			pixels := make([]u8, len(want) * 3, context.temp_allocator)
			for w, i in want {
				pixels[i * 3], pixels[i * 3 + 1], pixels[i * 3 + 2] = w.r, w.g, w.b
			}
			p := image.Picture{width = size[0], height = size[1], rows = size[1], pixels = raw_data(pixels)}
			sink.count = 0
			testing.expect(t, image.jpeg_encode(e, &p, 95, sink_put, sink, sampling))
			pixels_check(t, d, sink.bytes[:sink.count], size[0], size[1], want, 9 if sampling == .Half else 4)
		}
	}
}

// -- GIF. GIF89a, sections 18 to 23, and Appendix F --

@(private = "file")
gif_make :: proc(width, height, bits: int, is_interlaced, is_clear: bool, pixels: []u8) -> []u8 {
	b := make([dynamic]u8, context.temp_allocator)
	append(&b, "GIF89a")
	u16_put(&b, width)
	u16_put(&b, height)
	append(&b, 0x80 | u8(bits - 1), 0, 0)
	for i in 0 ..< 1 << uint(bits) {
		append(&b, u8(i * 80), u8(255 - i * 3), u8(i))
	}
	if is_clear {
		append(&b, 0x21, 0xF9, 4, 1, 0, 0, 1, 0) // color 1
	}
	append(&b, 0x2C, 0, 0, 0, 0)
	u16_put(&b, width)
	u16_put(&b, height)
	append(&b, 0x40 if is_interlaced else 0, u8(bits))

	ordered := make([dynamic]u8, context.temp_allocator)
	passes := [][2]int{{0, 8}, {4, 8}, {2, 4}, {1, 2}} if is_interlaced else [][2]int{{0, 1}} // Appendix E
	for p in passes {
		for y := p[0]; y < height; y += p[1] {
			append(&ordered, ..pixels[y * width:][:width])
		}
	}
	codes := Bits{out = make([dynamic]u8, context.temp_allocator)}
	known := make(map[[2]int]int, context.temp_allocator)
	clear_code := 1 << uint(bits)
	size, next := uint(bits + 1), clear_code + 2
	bits_put(&codes, clear_code, size)
	word := int(ordered[0])
	for pixel in ordered[1:] {
		longer := [2]int{word, int(pixel)}
		if code, ok := known[longer]; ok {
			word = code
			continue
		}
		bits_put(&codes, word, size)
		word = int(pixel)
		known[longer] = next
		next += 1
		if next > 1 << size {
			size += 1
		}
		if next == 4096 {
			bits_put(&codes, clear_code, size)
			clear(&known)
			size, next = uint(bits + 1), clear_code + 2
		}
	}
	bits_put(&codes, word, size)
	if next == 1 << size && size < 12 { // the decoder learns one more
		size += 1
	}
	bits_put(&codes, clear_code + 1, size)
	bits_end(&codes)
	for rest := codes.out[:]; len(rest) > 0; {
		n := min(len(rest), 255)
		append(&b, u8(n))
		append(&b, ..rest[:n])
		rest = rest[n:]
	}
	append(&b, 0, 0x3B)
	return b[:]
}

@(test)
gif_reads_every_kind :: proc(t: ^testing.T) {
	d := new(Decoders)
	defer free(d)
	dice: Dice
	for size in ([][2]int{{1, 1}, {13, 19}, {150, 120}}) { // the last fills the table of codes, and begins anew
		for bits in ([]int{2, 4, 8}) {
			for kind in 0 ..< 4 {
				defer free_all(context.temp_allocator)
				is_interlaced, is_clear := kind & 1 != 0, kind & 2 != 0
				pixels := make([]u8, size[0] * size[1], context.temp_allocator)
				want := make([][4]u8, len(pixels), context.temp_allocator)
				for &p, i in pixels {
					p = u8(roll(&dice, 1 << uint(bits)) if i % 5 != 0 else 1)
					want[i] = {p * 80, 255 - p * 3, p, 0 if is_clear && p == 1 else 255}
				}
				file := gif_make(size[0], size[1], bits, is_interlaced, is_clear, pixels)
				colors_ignore(t, d, file, want)
				pixels_check(t, d, file, size[0], size[1], want)
				if len(file) < 2000 {
					cuts_check(t, d, file, 4) // the code for the end, the empty block, and the end of the file
				}
				damage_check(t, d, &dice, file)
				if testing.failed(t) {
					testing.expectf(t, false, "%v, %d bits, kind %d", size, bits, kind)
					return
				}
			}
		}
	}
}

// What is transparent has any color.
@(private = "file")
colors_ignore :: proc(t: ^testing.T, d: ^Decoders, file: []u8, want: [][4]u8) {
	r := file_read(t, d, file)
	for &w, i in want {
		if w.a == 0 && r.picture.rows == r.picture.height && len(want) == r.picture.width * r.picture.height {
			w.rgb = {r.picture.pixels[i * 3], r.picture.pixels[i * 3 + 1], r.picture.pixels[i * 3 + 2]}
		}
	}
}

// -- ICO --

// A bitmap as in https://learn.microsoft.com/en-us/previous-versions/ms997538(v=msdn.10), with the mask behind it
@(private = "file")
ico_make :: proc(width, height, bits: int, dice: ^Dice) -> (file: []u8, want: [][4]u8, mask_bytes: int) {
	part := make([dynamic]u8, context.temp_allocator)
	u32_put(&part, 40)
	u32_put(&part, u32(width))
	u32_put(&part, u32(height * 2))
	u16_put(&part, 1)
	u16_put(&part, bits)
	for _ in 0 ..< 6 {
		u32_put(&part, 0)
	}
	if bits <= 8 {
		for i in 0 ..< 1 << uint(bits) {
			append(&part, u8(i * 3), u8(255 - i), u8(i * 80), 0)
		}
	}
	want = make([][4]u8, width * height, context.temp_allocator)
	for y := height - 1; y >= 0; y -= 1 {
		start, word, have := len(part), 0, uint(0)
		for x in 0 ..< width {
			w := &want[y * width + x]
			if bits > 8 {
				w^ = {u8(roll(dice, 256)), u8(roll(dice, 256)), u8(roll(dice, 256)), u8(roll(dice, 256)) if bits == 32 else 255}
				append(&part, w.b, w.g, w.r)
				if bits == 32 {
					append(&part, w.a)
				}
				continue
			}
			i := roll(dice, 1 << uint(bits))
			w^ = {u8(i * 80), u8(255 - i), u8(i * 3), 255}
			word, have = word << uint(bits) | i, have + uint(bits)
			if have == 8 {
				append(&part, u8(word))
				word, have = 0, 0
			}
		}
		if have > 0 {
			append(&part, u8(word << (8 - have)))
		}
		for (len(part) - start) % 4 != 0 {
			append(&part, 0)
		}
	}
	for y := height - 1; y >= 0; y -= 1 {
		row := make([]u8, (width + 31) / 32 * 4, context.temp_allocator)
		for x in 0 ..< width {
			if (x + y) % 3 == 0 {
				row[x / 8] |= 0x80 >> uint(x % 8)
				if bits < 32 { // which have no transparency of their own
					want[y * width + x].a = 0
				}
			}
		}
		append(&part, ..row)
		mask_bytes += len(row)
	}
	b := make([dynamic]u8, context.temp_allocator)
	append(&b, 0, 0, 1, 0, 1, 0, u8(width), u8(height), 0, 0, 1, 0, u8(bits), 0)
	u32_put(&b, u32(len(part)))
	u32_put(&b, 22)
	append(&b, ..part[:])
	return b[:], want, mask_bytes
}

@(test)
ico_reads_every_kind :: proc(t: ^testing.T) {
	d := new(Decoders)
	defer free(d)
	dice: Dice
	for bits in ([]int{1, 4, 8, 24, 32}) {
		for size in ([][2]int{{1, 1}, {9, 5}, {33, 12}}) {
			defer free_all(context.temp_allocator)
			file, want, mask_bytes := ico_make(size[0], size[1], bits, &dice)
			pixels_check(t, d, file, size[0], size[1], want)
			cuts_check(t, d, file, mask_bytes if bits == 32 else 0) // which have their own transparency
			damage_check(t, d, &dice, file)
			if testing.failed(t) {
				testing.expectf(t, false, "%v, %d bits", size, bits)
				return
			}
		}
	}
}

// -- WebP with loss. RFC 6386 --

@(test)
webp_reads_with_loss :: proc(t: ^testing.T) {
	d := new(Decoders)
	defer free(d)
	dice: Dice
	want := picture_make(JPEG_WIDTH, JPEG_HEIGHT)
	// 7.3: this one leaves out the zeroes at its end, as some encoders do
	pixels_check(t, d, #load("pictures/lossy.webp"), JPEG_WIDTH, JPEG_HEIGHT, want, 9)
	for &w, i in want {
		if x, y := i % JPEG_WIDTH, i / JPEG_WIDTH; x >= 20 && y >= 20 {
			w.a = 128
		}
	}
	clear_file: []u8 = #load("pictures/lossy_alpha.webp")
	pixels_check(t, d, clear_file, JPEG_WIDTH, JPEG_HEIGHT, want, 9)
	// The last has six rows of blocks at a low quality, so the filter changes much
	for file in ([][]u8{#load("pictures/lossy.webp"), clear_file, #load("pictures/lossy_rough.webp")}) {
		cuts_check(t, d, file, 4)
		damage_check(t, d, &dice, file)
		free_all(context.temp_allocator)
	}
}

// -- WebP without loss. RFC 9649, 3 --

// Two values for each of the colors and the transparency, so that all codes have one bit
@(private = "file")
webp_make :: proc(width, height: int, is_turned: bool, dice: ^Dice) -> (file: []u8, want: [][4]u8) {
	values := [4][2]int{{10, 200}, {30, 250}, {5, 90}, {128, 255}} // red, green, blue and alpha
	b := Bits{out = make([dynamic]u8, context.temp_allocator)}
	bits_put(&b, 0x2F, 8) // 3.4
	bits_put(&b, width - 1, 14)
	bits_put(&b, height - 1, 14)
	bits_put(&b, 1, 1)
	bits_put(&b, 0, 3)
	if is_turned { // 3.5.3: green is added to red and blue
		bits_put(&b, 1, 1)
		bits_put(&b, 2, 2)
		values[1] = {30, 30} // so that two values stay two
	}
	bits_put(&b, 0, 1) // no more of these
	bits_put(&b, 0, 1) // no cache. 3.6.2.3
	bits_put(&b, 0, 1) // one group of codes. 3.7.2.2
	stored := values
	if is_turned {
		for k in ([]int{0, 2}) {
			for &v in stored[k] {
				v = (v - 30) & 0xFF
			}
		}
	}
	for k in ([]int{1, 0, 2, 3}) { // 3.7.2.1.1
		lowest, highest := min(stored[k][0], stored[k][1]), max(stored[k][0], stored[k][1])
		bits_put(&b, 1, 1)
		bits_put(&b, 1 if lowest != highest else 0, 1)
		bits_put(&b, 1, 1)
		bits_put(&b, lowest, 8)
		if lowest != highest {
			bits_put(&b, highest, 8)
		}
	}
	bits_put(&b, 1, 4) // and one distance, which is 0
	want = make([][4]u8, width * height, context.temp_allocator)
	for &w in want {
		for k in ([]int{1, 0, 2, 3}) {
			which := roll(dice, 2)
			w[k] = u8(values[k][which])
			if stored[k][0] != stored[k][1] {
				bits_put(&b, 1 if stored[k][which] > stored[k][1 - which] else 0, 1)
			}
		}
	}
	bits_end(&b)
	size := len(b.out)
	if size & 1 == 1 {
		append(&b.out, 0)
	}
	out := make([dynamic]u8, context.temp_allocator)
	append(&out, "RIFF")
	u32_put(&out, u32(12 + len(b.out)))
	append(&out, "WEBPVP8L")
	u32_put(&out, u32(size))
	append(&out, ..b.out[:])
	return out[:], want
}

@(test)
webp_reads_without_loss :: proc(t: ^testing.T) {
	d := new(Decoders)
	defer free(d)
	dice: Dice
	for size in ([][2]int{{1, 1}, {7, 5}, {40, 30}}) {
		for is_turned in ([]bool{false, true}) {
			defer free_all(context.temp_allocator)
			file, want := webp_make(size[0], size[1], is_turned, &dice)
			pixels_check(t, d, file, size[0], size[1], want)
			cuts_check(t, d, file, 1) // which may be there only to make the size even
			damage_check(t, d, &dice, file)
			if testing.failed(t) {
				testing.expectf(t, false, "%v, %v", size, is_turned)
				return
			}
		}
	}
}
