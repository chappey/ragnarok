#+vet !unused-procedures
package image

import "base:intrinsics"

/*
WebP pictures: the container, and the lossless kind of picture in it. vp8.odin has the lossy kind. Services 17.15
https://www.rfc-editor.org/rfc/rfc9649.html (RFC 9649, November 2024), whose section numbers stand at each part.

Left out: all frames of an animation but the first, which is shown by itself without its place on the canvas, color
profiles, and metadata.
*/
// [doc:services/17#17] [spec:rfc-9649]

Webp_Decoder :: struct {
	bits:     Webp_Bits,
	work:     []u8, // for all that depends on the size of the picture,
	used:     int, // of which that much is taken
	lengths:  [WEBP_SYMBOLS]u8,
	cache:    [1 << WEBP_CACHE_BITS]u32,
	changes:  [4]Webp_Change,
	changed:  int,
	vp8:      Vp8_Decoder,
}

@(private)
WEBP_CACHE_BITS :: 11 // 3.6.2.3
@(private)
WEBP_SYMBOLS    :: 256 + 24 + 1 << WEBP_CACHE_BITS // 3.7.2.1.3
@(private)
WEBP_GROUPS     :: 4 << 20 // our choice: bytes for the prefix codes of one picture

@(private)
Webp_Parts :: struct {
	picture, alpha: []u8, // chunks without their heads
	is_lossless:    bool,
	is_cut:         bool, // `picture` has less than the file says
}

is_webp :: proc "contextless" (data: []u8) -> bool {
	return len(data) >= 16 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP" // 2.4
}

// Finds the parts of the first frame. Chunks have even sizes, and unknown ones do not matter (2.3, 2.7.1.6).
@(private)
webp_parts :: proc "contextless" (data: []u8) -> (parts: Webp_Parts, error: Error) {
	if !is_webp(data) {
		return {}, .Unknown_Kind
	}
	for at := 12; at + 8 <= len(data); {
		size := u16_le(data[at + 4:]) | u16_le(data[at + 6:]) << 16
		body := data[at + 8:][:min(size, len(data) - at - 8)] // one that breaks off still shows its start
		switch string(data[at:][:4]) {
		case "ANMF": // 2.7.1.1: a frame has chunks of its own, behind where it belongs and how long it stays
			at += 8 + 16
			continue
		case "ALPH":
			parts.alpha = body
		case "VP8 ":
			parts.picture, parts.is_cut = body, len(body) < size
			return
		case "VP8L":
			parts.picture, parts.alpha, parts.is_lossless = body, nil, true
			return
		}
		at += 8 + size + size & 1
	}
	return {}, .Truncated
}

// The size of the picture, and in `work` how much memory webp_decode wants for it.
webp_header :: proc "contextless" (data: []u8) -> (p: Picture, error: Error) {
	parts := webp_parts(data) or_return
	b := parts.picture
	if parts.is_lossless { // 3.4
		if len(b) < 5 {
			return {}, .Truncated
		}
		n := u32(u16_le(b[1:])) | u32(u16_le(b[3:])) << 16
		if b[0] != 0x2F || n >> 29 != 0 {
			return {}, .Bad_Header
		}
		p.width, p.height = int(n & 0x3FFF) + 1, int(n >> 14 & 0x3FFF) + 1
	} else {
		p.width, p.height = vp8_size(b) or_return
	}
	if p.width * p.height > PIXELS_MOST {
		return {}, .Too_Large
	}
	p.depth, p.color = 8, 3
	if parts.is_lossless || len(parts.alpha) > 0 {
		blocks := ((p.width + 3) / 4) * ((p.height + 3) / 4)
		p.work = p.width * p.height * 5 + blocks * 3 * 4 + min(blocks * 8192, WEBP_GROUPS) + 65536
	}
	if !parts.is_lossless {
		p.work = max(p.work, vp8_bytes(p.width, p.height))
	}
	return
}

webp_is_clear :: proc "contextless" (data: []u8) -> bool {
	parts, error := webp_parts(data)
	return error == .None && (len(parts.alpha) > 0 || (parts.is_lossless && len(parts.picture) >= 5 && parts.picture[4] & 0x10 != 0))
}

// The picture is as webp_header told, with memory for its pixels, and for its transparency if that is wanted.
webp_decode :: proc "contextless" (d: ^Webp_Decoder, p: ^Picture, data, work: []u8, ground: u32, check: Check = nil, user_ptr: rawptr = nil) -> Error {
	parts := webp_parts(data) or_return
	d.work, d.used = work, 0
	size := p.width * p.height
	back := [3]u32{ground >> 16 & 0xFF, ground >> 8 & 0xFF, ground & 0xFF}
	if parts.is_lossless {
		pixels := webp_take(d, u32, size) or_return
		is_clear := webp_is_clear(data)
		p.blended = is_clear && p.alpha == nil
		error := webp_open(d, parts.picture[5:], pixels, p.width, p.height, check, user_ptr)
		if error != .None {
			return error
		}
		for c, i in pixels {
			a := c >> 24 if is_clear else 255
			pixel_put(p, i, {c >> 16 & 0xFF, c >> 8 & 0xFF, c & 0xFF}, a, back)
		}
		p.rows = p.height
		return .None
	}
	error := vp8_decode(&d.vp8, p, parts.picture, parts.is_cut, work, check, user_ptr)
	if len(parts.alpha) == 0 || p.rows == 0 {
		if p.alpha != nil {
			for i in 0 ..< size {
				p.alpha[i] = 255
			}
		}
		return error
	}
	p.blended = p.alpha == nil
	plane := p.alpha[:size] if p.alpha != nil else webp_take(d, u8, size) or_return
	if bad := webp_alpha(d, plane, parts.alpha, p.width, p.height, check, user_ptr); bad != .None { // then all is opaque
		for &a in plane {
			a = 255
		}
		return bad
	}
	if p.alpha == nil {
		for a, i in plane {
			q := p.pixels[i * 3:][:3]
			pixel_put(p, i, {u32(q[0]), u32(q[1]), u32(q[2])}, u32(a), back)
		}
	}
	return error
}

// One pixel, with its transparency apart or over the ground
@(private)
pixel_put :: #force_inline proc "contextless" (p: ^Picture, i: int, c: [3]u32, a: u32, back: [3]u32) {
	c := c
	if p.alpha != nil {
		p.alpha[i] = u8(a)
	} else if a != 255 {
		c = (c * a + back * (255 - a) + 127) / 255
	}
	p.pixels[i * 3], p.pixels[i * 3 + 1], p.pixels[i * 3 + 2] = u8(c.r), u8(c.g), u8(c.b)
}

// 2.7.1.2
@(private)
webp_alpha :: proc "contextless" (d: ^Webp_Decoder, plane, data: []u8, width, height: int, check: Check, user_ptr: rawptr) -> Error {
	kind, filter := data[0] & 3, data[0] >> 2 & 3
	switch kind {
	case 0:
		if len(data) - 1 < len(plane) {
			return .Truncated
		}
		copy(plane, data[1:])
	case 1: // the green of a lossless picture without its head
		pixels := webp_take(d, u32, len(plane)) or_return
		webp_open(d, data[1:], pixels, width, height, check, user_ptr) or_return
		for c, i in pixels {
			plane[i] = u8(c >> 8)
		}
	case: return .Bad_Data
	}
	if filter == 0 {
		return .None
	}
	for y in 0 ..< height {
		row := plane[y * width:][:width]
		above := plane[(y - 1) * width:][:width] if y > 0 else nil
		for &a, x in row {
			guess := 0
			switch {
			case x == 0 && y == 0:
			case y == 0: guess = int(row[x - 1])
			case x == 0: guess = int(above[0])
			case filter == 1: guess = int(row[x - 1])
			case filter == 2: guess = int(above[x])
			case: guess = clamp(int(row[x - 1]) + int(above[x]) - int(above[x - 1]), 0, 255)
			}
			a += u8(guess)
		}
	}
	return .None
}

@(private)
webp_take :: proc "contextless" (d: ^Webp_Decoder, $T: typeid, count: int) -> (items: []T, error: Error) {
	bytes := (count * size_of(T) + 7) &~ 7
	if bytes > len(d.work) - d.used {
		return nil, .Too_Large
	}
	items = ([^]T)(raw_data(d.work[d.used:]))[:count]
	d.used += bytes
	return
}

// -- Bits, lowest first (3.3) --

@(private)
Webp_Bits :: struct {
	data: []u8,
	at:   int,
	word: u64,
	have: uint,
	over: uint, // bytes behind the end that were asked for. They are 0
}

@(private)
webp_fill :: #force_inline proc "contextless" (b: ^Webp_Bits) {
	if len(b.data) - b.at >= 8 { // the bits above `have` may be there already, and come again as they are
		b.word |= u64(intrinsics.unaligned_load((^u64le)(&b.data[b.at]))) << b.have
		b.at += int(63 - b.have) / 8
		b.have |= 56
		return
	}
	for b.have <= 56 {
		if b.at < len(b.data) {
			b.word |= u64(b.data[b.at]) << b.have
			b.at += 1
		} else {
			b.over += 1
		}
		b.have += 8
	}
}

@(private)
webp_read :: proc "contextless" (b: ^Webp_Bits, count: uint) -> int { // 24 at most
	if b.have < count {
		webp_fill(b)
	}
	value := b.word & (1 << count - 1)
	b.word >>= count
	b.have -= count
	return int(value)
}

@(private)
webp_is_over :: #force_inline proc "contextless" (b: ^Webp_Bits) -> bool {
	return b.over * 8 > b.have
}

// -- Prefix codes (3.7) --

@(private)
WEBP_QUICK :: 8 // our choice: codes with up to that many bits are looked up at once

@(private)
Webp_Prefix :: struct {
	quick:     ^[1 << WEBP_QUICK]u16, // the length and then the symbol in twelve bits. 0: the code is longer
	symbols:   []u16, // by their codes
	counts:    [16]u16, // of the codes of each length
	single:    u16,
	is_single: bool, // which takes no bits
}

@(private)
Webp_Group :: [5]Webp_Prefix // green with lengths and the cache, red, blue, alpha, and distances

@(private)
webp_prefix_build :: proc "contextless" (d: ^Webp_Decoder, p: ^Webp_Prefix, lengths: []u8) -> Error {
	p^ = {}
	used, last := 0, 0
	for length, symbol in lengths {
		if length > 0 {
			p.counts[length] += 1
			used += 1
			last = symbol
		}
	}
	if used <= 1 { // 3.7.2.1
		p.single, p.is_single = u16(last), true
		return .None
	}
	next: [16]int // codes
	first: [16]int // places in `symbols`
	left := 1
	for i in 1 ..= 15 {
		left = left * 2 - int(p.counts[i])
		if left < 0 {
			return .Bad_Data
		}
		if i < 15 {
			next[i + 1] = (next[i] + int(p.counts[i])) * 2
			first[i + 1] = first[i] + int(p.counts[i])
		}
	}
	if left != 0 {
		return .Bad_Data
	}
	p.symbols = webp_take(d, u16, used) or_return
	quick := webp_take(d, u16, 1 << WEBP_QUICK) or_return
	p.quick = (^[1 << WEBP_QUICK]u16)(raw_data(quick))
	for &q in p.quick {
		q = 0
	}
	start := next
	for length, symbol in lengths {
		if length == 0 {
			continue
		}
		code := next[length]
		next[length] += 1
		p.symbols[first[length] + code - start[length]] = u16(symbol)
		if length <= WEBP_QUICK {
			turned := 0
			for i in 0 ..< uint(length) {
				turned |= code >> i & 1 << (uint(length) - 1 - i)
			}
			for i := turned; i < 1 << WEBP_QUICK; i += 1 << length {
				p.quick[i] = u16(length) << 12 | u16(symbol)
			}
		}
	}
	return .None
}

@(private)
webp_symbol :: #force_inline proc "contextless" (b: ^Webp_Bits, p: ^Webp_Prefix) -> int {
	if p.is_single {
		return int(p.single)
	}
	if b.have < 15 {
		webp_fill(b)
	}
	if q := p.quick[b.word & (1 << WEBP_QUICK - 1)]; q != 0 {
		b.word >>= q >> 12
		b.have -= uint(q >> 12)
		return int(q & 0xFFF)
	}
	return webp_symbol_long(b, p)
}

@(private)
webp_symbol_long :: proc "contextless" (b: ^Webp_Bits, p: ^Webp_Prefix) -> int {
	code, first, at := 0, 0, 0
	for length in 1 ..= uint(15) {
		code |= int(b.word >> (length - 1)) & 1
		count := int(p.counts[length])
		if code - first < count {
			b.word >>= length
			b.have -= length
			return int(p.symbols[at + code - first])
		}
		at += count
		first = (first + count) * 2
		code *= 2
	}
	return 0 // not with a code that is complete
}

// 3.7.2.1
@(private)
webp_prefix_read :: proc "contextless" (d: ^Webp_Decoder, p: ^Webp_Prefix, count: int) -> Error {
	b := &d.bits
	lengths := d.lengths[:count]
	for &l in lengths {
		l = 0
	}
	if webp_read(b, 1) == 1 { // one or two symbols
		two := webp_read(b, 1) == 1
		a := webp_read(b, 8 if webp_read(b, 1) == 1 else 1)
		c := webp_read(b, 8) if two else a
		if a >= count || c >= count {
			return .Bad_Data
		}
		lengths[a], lengths[c] = 1, 1
		return webp_prefix_build(d, p, lengths)
	}
	@(static, rodata) order := [19]u8{17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}
	of_lengths: [19]u8
	for symbol in order[:4 + webp_read(b, 4)] {
		of_lengths[symbol] = u8(webp_read(b, 3))
	}
	mark := d.used
	code: Webp_Prefix
	webp_prefix_build(d, &code, of_lengths[:]) or_return
	tokens := count
	if webp_read(b, 1) == 1 {
		tokens = 2 + webp_read(b, uint(2 + 2 * webp_read(b, 3)))
		if tokens > count {
			return .Bad_Data
		}
	}
	before := u8(8)
	for at := 0; at < count && tokens > 0; tokens -= 1 {
		symbol := webp_symbol(b, &code)
		if symbol < 16 {
			lengths[at] = u8(symbol)
			at += 1
			if symbol != 0 {
				before = u8(symbol)
			}
			continue
		}
		times, value := 0, u8(0)
		switch symbol {
		case 16: times, value = 3 + webp_read(b, 2), before
		case 17: times = 3 + webp_read(b, 3)
		case:    times = 11 + webp_read(b, 7)
		}
		if times > count - at {
			return .Bad_Data
		}
		for &l in lengths[at:][:times] {
			l = value
		}
		at += times
	}
	if webp_is_over(b) {
		return .Truncated
	}
	d.used = mark
	return webp_prefix_build(d, p, lengths)
}

@(private)
webp_group_read :: proc "contextless" (d: ^Webp_Decoder, g: ^Webp_Group, cache_bits: uint) -> Error {
	for &p, i in g {
		count := 256
		switch i {
		case 0: count = 256 + 24 + (1 << cache_bits if cache_bits > 0 else 0)
		case 4: count = 40
		}
		webp_prefix_read(d, &p, count) or_return
	}
	return .None
}

// -- Pixels (3.6) --

// The neighbors that short distances stand for, as steps to the left and up. 3.6.2.2.1
@(rodata)
@(private)
WEBP_NEAR := [120][2]i8{
	{0, 1}, {1, 0}, {1, 1}, {-1, 1}, {0, 2}, {2, 0}, {1, 2}, {-1, 2}, {2, 1}, {-2, 1}, {2, 2}, {-2, 2},
	{0, 3}, {3, 0}, {1, 3}, {-1, 3}, {3, 1}, {-3, 1}, {2, 3}, {-2, 3}, {3, 2}, {-3, 2}, {0, 4}, {4, 0},
	{1, 4}, {-1, 4}, {4, 1}, {-4, 1}, {3, 3}, {-3, 3}, {2, 4}, {-2, 4}, {4, 2}, {-4, 2}, {0, 5}, {3, 4},
	{-3, 4}, {4, 3}, {-4, 3}, {5, 0}, {1, 5}, {-1, 5}, {5, 1}, {-5, 1}, {2, 5}, {-2, 5}, {5, 2}, {-5, 2},
	{4, 4}, {-4, 4}, {3, 5}, {-3, 5}, {5, 3}, {-5, 3}, {0, 6}, {6, 0}, {1, 6}, {-1, 6}, {6, 1}, {-6, 1},
	{2, 6}, {-2, 6}, {6, 2}, {-6, 2}, {4, 5}, {-4, 5}, {5, 4}, {-5, 4}, {3, 6}, {-3, 6}, {6, 3}, {-6, 3},
	{0, 7}, {7, 0}, {1, 7}, {-1, 7}, {5, 5}, {-5, 5}, {7, 1}, {-7, 1}, {4, 6}, {-4, 6}, {6, 4}, {-6, 4},
	{2, 7}, {-2, 7}, {7, 2}, {-7, 2}, {3, 7}, {-3, 7}, {7, 3}, {-7, 3}, {5, 6}, {-5, 6}, {6, 5}, {-6, 5},
	{8, 0}, {4, 7}, {-4, 7}, {7, 4}, {-7, 4}, {8, 1}, {8, 2}, {6, 6}, {-6, 6}, {8, 3}, {5, 7}, {-5, 7},
	{7, 5}, {-7, 5}, {8, 4}, {6, 7}, {-6, 7}, {7, 6}, {-7, 6}, {8, 5}, {7, 7}, {-7, 7}, {8, 6}, {8, 7},
}

@(private)
webp_number :: #force_inline proc "contextless" (b: ^Webp_Bits, prefix: int) -> int { // 3.6.2.2
	if prefix < 4 {
		return prefix + 1
	}
	extra := uint(prefix - 2) >> 1
	return (2 + prefix & 1) << extra + webp_read(b, extra) + 1
}

// One picture: the main one, or a smaller one that tells something about it (3.6.1).
@(private)
webp_pixels :: proc "contextless" (d: ^Webp_Decoder, out: []u32, width: int, is_main: bool, check: Check = nil, user_ptr: rawptr = nil) -> Error {
	b := &d.bits
	cache_bits := uint(0)
	if webp_read(b, 1) == 1 { // 3.6.2.3
		cache_bits = uint(webp_read(b, 4))
		if cache_bits < 1 || cache_bits > WEBP_CACHE_BITS {
			return .Bad_Data
		}
	}
	which: []u32 // of the groups, for each block
	block_bits, across := uint(0), 0
	groups: []Webp_Group
	if is_main && webp_read(b, 1) == 1 { // 3.7.2.2
		block_bits = uint(webp_read(b, 3) + 2)
		across = webp_blocks(width, block_bits)
		which = webp_take(d, u32, across * webp_blocks(len(out) / width, block_bits)) or_return
		mark := d.used
		webp_pixels(d, which, across, false) or_return
		d.used = mark
		most := u32(0)
		for &w in which {
			w = w >> 8 & 0xFFFF
			most = max(most, w)
		}
		// Those that no block has are read, but not kept.
		names := webp_take(d, u32, int(most) + 1) or_return
		for &n in names {
			n = 0
		}
		count := u32(0)
		for &w in which {
			if names[w] == 0 {
				count += 1
				names[w] = count
			}
			w = names[w] - 1
		}
		groups = webp_take(d, Webp_Group, int(count)) or_return
		for n in names {
			kept := d.used
			unused: Webp_Group
			webp_group_read(d, &groups[n - 1] if n > 0 else &unused, cache_bits) or_return
			if n == 0 {
				d.used = kept
			}
		}
	} else {
		groups = webp_take(d, Webp_Group, 1) or_return
		webp_group_read(d, &groups[0], cache_bits) or_return
	}

	for &c in d.cache {
		c = 0
	}
	shift := 32 - cache_bits
	x, y := 0, 0
	g := &groups[0]
	mask := 1 << block_bits - 1
	fresh := true
	for at := 0; at < len(out); {
		if which != nil && (fresh || x & mask == 0) {
			g = &groups[which[y >> block_bits * across + x >> block_bits]]
			fresh = false
		}
		symbol := webp_symbol(b, &g[0])
		if symbol < 256 { // 3.6.2.1
			red := webp_symbol(b, &g[1])
			blue := webp_symbol(b, &g[2])
			alpha := webp_symbol(b, &g[3])
			c := u32(alpha) << 24 | u32(red) << 16 | u32(symbol) << 8 | u32(blue)
			out[at] = c
			if cache_bits > 0 {
				d.cache[c * 0x1E35_A7BD >> shift] = c
			}
			at += 1
			x += 1
		} else if symbol < 256 + 24 { // 3.6.2.2
			count := webp_number(b, symbol - 256)
			distance := webp_number(b, webp_symbol(b, &g[4]))
			if distance > 120 {
				distance -= 120
			} else {
				near := WEBP_NEAR[distance - 1]
				distance = max(int(near.x) + int(near.y) * width, 1)
			}
			if distance > at || count > len(out) - at {
				return .Truncated if webp_is_over(b) else .Bad_Data
			}
			to := out[at:][:count]
			for c, i in out[at - distance:][:count] { // these may overlap, so one by one
				to[i] = c
			}
			if cache_bits > 0 {
				for c in to {
					d.cache[c * 0x1E35_A7BD >> shift] = c
				}
			}
			at += count
			x += count
			fresh = true
		} else {
			c := d.cache[symbol - 256 - 24]
			out[at] = c
			at += 1
			x += 1
		}
		if x >= width {
			y += x / width
			x %= width
			fresh = true
			if webp_is_over(b) {
				return .Truncated
			}
			if check != nil && y & 15 == 0 {
				check(user_ptr)
			}
		}
	}
	return .Truncated if webp_is_over(b) else .None
}

@(private)
webp_blocks :: #force_inline proc "contextless" (size: int, bits: uint) -> int {
	return (size + 1 << bits - 1) >> bits
}

// -- Transforms (3.5) --

@(private)
Webp_Change_Kind :: enum u8 {
	Predictor,
	Color,
	Subtract_Green,
	Color_Indexing,
}

@(private)
Webp_Change :: struct {
	kind:  Webp_Change_Kind,
	bits:  uint, // of the size of its blocks, or how many pixels share one
	width: int, // of the picture that comes out
	data:  []u32,
}

// A picture from its transforms on. Later ones are undone first.
@(private)
webp_open :: proc "contextless" (d: ^Webp_Decoder, data: []u8, out: []u32, width, height: int, check: Check, user_ptr: rawptr) -> Error {
	b := &d.bits
	b^ = {data = data}
	d.changed = 0
	seen: bit_set[Webp_Change_Kind]
	stored := width // for a row
	for webp_read(b, 1) == 1 {
		c := Webp_Change{kind = Webp_Change_Kind(webp_read(b, 2)), width = stored}
		if c.kind in seen {
			return .Bad_Data
		}
		seen += {c.kind}
		switch c.kind {
		case .Predictor, .Color:
			c.bits = uint(webp_read(b, 3) + 2)
			across := webp_blocks(stored, c.bits)
			c.data = webp_take(d, u32, across * webp_blocks(height, c.bits)) or_return
			mark := d.used
			webp_pixels(d, c.data, across, false) or_return
			d.used = mark
		case .Subtract_Green:
		case .Color_Indexing: // 3.5.4
			count := webp_read(b, 8) + 1
			c.data = webp_take(d, u32, 256) or_return
			mark := d.used
			webp_pixels(d, c.data[:count], count, false) or_return
			d.used = mark
			for i in 1 ..< count {
				c.data[i] = webp_add(c.data[i], c.data[i - 1])
			}
			for &k in c.data[count:] {
				k = 0
			}
			c.bits = 3 if count <= 2 else 2 if count <= 4 else 1 if count <= 16 else 0
			stored = webp_blocks(stored, c.bits)
		}
		d.changes[d.changed] = c
		d.changed += 1
	}
	webp_pixels(d, out[:stored * height], stored, true, check, user_ptr) or_return
	for i := d.changed - 1; i >= 0; i -= 1 {
		c := &d.changes[i]
		pixels := out[:c.width * height]
		switch c.kind {
		case .Predictor: webp_predict(c, pixels)
		case .Color:     webp_color(c, pixels)
		case .Subtract_Green: // 3.5.3
			for &p in pixels {
				green := p >> 8 & 0xFF
				p = p & 0xFF00_FF00 | (p & 0xFF_00FF + green << 16 + green) & 0xFF_00FF
			}
		case .Color_Indexing: webp_index(c, out, height)
		}
	}
	return .None
}

// Each of the four channels by itself
@(private)
webp_add :: #force_inline proc "contextless" (a, b: u32) -> u32 {
	return (a & 0xFF00_FF00 + b & 0xFF00_FF00) & 0xFF00_FF00 | (a & 0xFF_00FF + b & 0xFF_00FF) & 0xFF_00FF
}

@(private)
webp_middle :: #force_inline proc "contextless" (a, b: u32) -> u32 {
	return (a ~ b) & 0xFEFE_FEFE >> 1 + a & b
}

// 3.5.1
@(private)
webp_predict :: proc "contextless" (t: ^Webp_Change, out: []u32) {
	width := t.width
	across := webp_blocks(width, t.bits)
	out[0] = webp_add(out[0], 0xFF00_0000)
	for i in 1 ..< width {
		out[i] = webp_add(out[i], out[i - 1])
	}
	for y in 1 ..< len(out) / width {
		at := y * width
		out[at] = webp_add(out[at], out[at - width])
		for block, i in t.data[y >> t.bits * across:][:across] {
			from, to := max(i << t.bits, 1), min((i + 1) << t.bits, width)
			row := out[at - width:][:width + to] // with the row above
			switch block >> 8 & 15 {
			case 1:  webp_guess(1, row, width, from, to)
			case 2:  webp_guess(2, row, width, from, to)
			case 3:  webp_guess(3, row, width, from, to)
			case 4:  webp_guess(4, row, width, from, to)
			case 5:  webp_guess(5, row, width, from, to)
			case 6:  webp_guess(6, row, width, from, to)
			case 7:  webp_guess(7, row, width, from, to)
			case 8:  webp_guess(8, row, width, from, to)
			case 9:  webp_guess(9, row, width, from, to)
			case 10: webp_guess(10, row, width, from, to)
			case 11: webp_guess(11, row, width, from, to)
			case 12: webp_guess(12, row, width, from, to)
			case 13: webp_guess(13, row, width, from, to)
			case:    webp_guess(0, row, width, from, to)
			}
		}
	}
}

@(private)
Webp_Lane :: #simd[4]i16 // the channels of a pixel

// The pixels from column `from` to `to` in one of the ways of 3.5.1.2. `row` begins with the row above.
@(private)
webp_guess :: proc "contextless" ($MODE: int, row: []u32, width, from, to: int) {
	wide :: #force_inline proc "contextless" (c: u32) -> Webp_Lane {
		return cast(Webp_Lane)transmute(#simd[4]u8)c
	}
	narrow :: #force_inline proc "contextless" (c: Webp_Lane) -> u32 {
		return transmute(u32)cast(#simd[4]u8)intrinsics.simd_clamp(c, Webp_Lane(0), Webp_Lane(255))
	}
	if from >= to {
		return
	}
	aboves, pixels := raw_data(row), raw_data(row[width:][:to])
	left, corner := pixels[from - 1], aboves[from - 1]
	// What is above and to the right is, in the last column, the first pixel of this row.
	for x in from ..< to {
		above := aboves[x]

		guess := u32(0xFF00_0000)
		when MODE == 1 {
			guess = left
		} else when MODE == 2 {
			guess = above
		} else when MODE == 3 {
			guess = aboves[x + 1]
		} else when MODE == 4 {
			guess = corner
		} else when MODE == 5 {
			guess = webp_middle(webp_middle(left, aboves[x + 1]), above)
		} else when MODE == 6 {
			guess = webp_middle(left, corner)
		} else when MODE == 7 {
			guess = webp_middle(left, above)
		} else when MODE == 8 {
			guess = webp_middle(corner, above)
		} else when MODE == 9 {
			guess = webp_middle(above, aboves[x + 1])
		} else when MODE == 10 {
			guess = webp_middle(webp_middle(left, corner), webp_middle(above, aboves[x + 1]))
		} else when MODE == 11 {
			c := wide(corner)
			to_left := intrinsics.simd_reduce_add_ordered(intrinsics.simd_abs(wide(above) - c))
			to_above := intrinsics.simd_reduce_add_ordered(intrinsics.simd_abs(wide(left) - c))
			guess = left if to_left < to_above else above
		} else when MODE == 12 {
			guess = narrow(wide(left) + wide(above) - wide(corner))
		} else when MODE == 13 {
			middle := wide(webp_middle(left, above))
			by := middle - wide(corner)
			by += intrinsics.simd_shr(by, (#simd[4]u16)(15)) & Webp_Lane(1) // a half goes towards 0
			guess = narrow(middle + intrinsics.simd_shr(by, (#simd[4]u16)(1)))
		}
		left = webp_add(pixels[x], guess)
		pixels[x] = left
		corner = above
	}
}

// 3.5.2
@(private)
webp_color :: proc "contextless" (t: ^Webp_Change, out: []u32) {
	part :: #force_inline proc "contextless" (by, color: u32) -> u32 {
		return u32(i32(i8(by)) * i32(i8(color)) >> 5)
	}
	across := webp_blocks(t.width, t.bits)
	for y in 0 ..< len(out) / t.width {
		row := out[y * t.width:][:t.width]
		for by, i in t.data[y >> t.bits * across:][:across] {
			for &c in row[i << t.bits:min((i + 1) << t.bits, t.width)] {
				green := c >> 8 & 0xFF
				red := (c >> 16 + part(by & 0xFF, green)) & 0xFF
				blue := (c + part(by >> 8 & 0xFF, green) + part(by >> 16 & 0xFF, red)) & 0xFF
				c = c & 0xFF00_FF00 | red << 16 | blue
			}
		}
	}
}

// Several pixels can share the green of one. Going back from the end, none is written over before it is read. 3.5.4
@(private)
webp_index :: proc "contextless" (t: ^Webp_Change, out: []u32, height: int) {
	stored := webp_blocks(t.width, t.bits)
	size := uint(8) >> t.bits
	for y := height - 1; y >= 0; y -= 1 {
		for x := t.width - 1; x >= 0; x -= 1 {
			green := out[y * stored + x >> t.bits] >> 8 & 0xFF
			which := green >> (uint(x) & (1 << t.bits - 1) * size) & (1 << size - 1)
			out[y * t.width + x] = t.data[which]
		}
	}
}
