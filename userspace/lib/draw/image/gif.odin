#+vet !unused-procedures
package image

/*
GIF pictures: the first frame by itself, or all of one that moves, as they look one after the other. Services 17.14
https://www.w3.org/Graphics/GIF/spec-gif89a.txt (version 89a, July 1990), whose sections have no anchors, so they are
given by number.

	picture, error := image.gif_open(d, data)          the size. Then memory for the pixels, and
	for step in image.gif_next(d, &picture, ground) {} the frames, each over what is left of those before it
	if d.error != .None {}                             something was damaged, but what came is as good as it gets

Left out: the shape of pixels (section 18), Plain Text (section 25), waiting for the user (section 23), and the order in
which colors matter. Comments and what applications add are skipped, also how often it is to begin anew, of which the
specification says nothing: gif_open starts over.
*/
// [doc:services/17#17]

@(private)
LZW_CODES :: 4096 // Appendix F: codes have 12 bits at most
@(private)
UNSEEN_MOST :: 4 << 20 // our choice: pixels beside the picture that are unpacked, in all frames together

// Some 16 KiB
Gif_Decoder :: struct {
	palette: [256][3]u8,
	prefix:  [LZW_CODES]u16, // a code stands for what this one does,
	suffix:  [LZW_CODES]u8, // and this pixel behind it
	stack:   [LZW_CODES]u8, // of one code, last pixel first
	// Of a picture that moves
	error:   Error, // the first thing found wrong
	data:    []u8,
	at:      int, // the next block
	count:   int, // of the frames so far
	last:    Gif_Frame, // which has to go before the next one comes, as it says itself
	kept:    bool, // what was below it is in the memory of the caller
	unseen:  int, // pixels so far that were beside the picture
}

// What is to happen with a frame before the next one is drawn. Section 23
Gif_Disposal :: enum u8 {
	Unspecified, // the same as Keep
	Keep,
	Background, // its place is empty again, as in browsers, and does not get the background color of section 18
	Previous, // its place looks as it did before
}

Gif_Step :: struct {
	delay_ms:                 int, // how long it stays, or 0 if the file does not say
	left, top, width, height: int, // outside of this nothing differs from the step before
}

@(private)
Gif_Frame :: struct {
	at:                       int, // in the file, of its data
	left, top, width, height: int,
	interlaced:               bool,
	transparent:              int, // an index, or -1
	colors_at, colors:        int, // its palette in the file
	delay_ms:                 int,
	disposal:                 Gif_Disposal,
}

is_gif :: proc "contextless" (data: []u8) -> bool {
	return len(data) >= 6 && (string(data[:6]) == "GIF87a" || string(data[:6]) == "GIF89a") // section 17
}

// Reads all up to the data of the first frame. Its size is that of the whole picture, of which a frame can be a part.
gif_header :: proc "contextless" (data: []u8) -> (picture: Picture, error: Error) {
	_ = frame_find(data, &picture) or_return
	return
}

@(private)
frame_find :: proc "contextless" (data: []u8, p: ^Picture) -> (f: Gif_Frame, error: Error) {
	if !is_gif(data) {
		return {}, .Unknown_Kind
	}
	if len(data) < 13 {
		return {}, .Truncated
	}
	p.width, p.height, p.depth, p.color = u16_le(data[6:]), u16_le(data[8:]), 8, 3 // section 18
	at := 13 + gif_colors(data) * 3
	f = frame_next(data, &at) or_return
	// It has to fit into the whole, but some do not, and others show all of it then.
	p.width, p.height = max(p.width, f.left + f.width), max(p.height, f.top + f.height)
	p.interlaced = f.interlaced
	switch {
	case f.at == 0:         return {}, .Bad_Data // no picture at all
	case f.at >= len(data): return {}, .Truncated
	case f.width == 0 || f.height == 0: return {}, .Bad_Header
	case f.colors == 0: return {}, .Bad_Palette
	case p.width > SIDE_MOST || p.height > SIDE_MOST || p.width * p.height > PIXELS_MOST: return {}, .Too_Large
	}
	return
}

// How many the palette for all frames has. Section 19
@(private)
gif_colors :: proc "contextless" (data: []u8) -> int {
	return 2 << (data[10] & 7) if data[10] & 0x80 != 0 else 0
}

// Reads from block to block up to the data of the next frame, where `at` is then. An error of None without a frame,
// which is one at 0, is the end.
@(private)
frame_next :: proc "contextless" (data: []u8, at: ^int) -> (f: Gif_Frame, error: Error) {
	none := Gif_Frame{colors_at = 13, colors = gif_colors(data), transparent = -1}
	f = none
	for at^ < len(data) {
		block := data[at^:]
		switch block[0] {
		case 0x21: // section 23, and others that are skipped
			if len(block) >= 8 && block[1] == 0xF9 && block[2] >= 4 {
				f.transparent = int(block[6]) if block[3] & 1 != 0 else -1
				f.delay_ms = u16_le(block[4:]) * 10
				disposal := block[3] >> 2 & 7
				f.disposal = Gif_Disposal(disposal) if disposal <= 3 else .Unspecified
			}
			at^ += 2
			blocks_skip(data, at) or_return
		case 0x2C: // section 20
			if len(block) < 10 {
				return {}, .Truncated
			}
			f.left, f.top = u16_le(block[1:]), u16_le(block[3:])
			f.width, f.height = u16_le(block[5:]), u16_le(block[7:])
			at^ += 10
			f.interlaced = block[9] & 0x40 != 0
			if block[9] & 0x80 != 0 { // section 21
				f.colors_at, f.colors = at^, 2 << (block[9] & 7)
				at^ += f.colors * 3
			}
			f.at = at^
			return
		case 0x3B: return none, .None // section 27
		case: return {}, .Bad_Data
		}
	}
	return {}, .Truncated
}

// Section 15
@(private)
blocks_skip :: proc "contextless" (data: []u8, at: ^int) -> Error {
	for {
		if at^ >= len(data) {
			return .Truncated
		}
		count := int(data[at^])
		at^ += 1 + count
		if count == 0 {
			return .None
		}
	}
}

@(private)
u16_le :: proc "contextless" (bytes: []u8) -> int {
	return int(bytes[0]) | int(bytes[1]) << 8
}

// The picture is as gif_header told, with memory for its pixels, and for its transparency if that is wanted.
gif_decode :: proc "contextless" (d: ^Gif_Decoder, p: ^Picture, data: []u8, ground: u32, check: Check = nil, user_ptr: rawptr = nil) -> Error {
	header: Picture
	f := frame_find(data, &header) or_return
	covers := f.transparent < 0 && f.width == p.width && f.height == p.height
	p.blended = p.alpha == nil && !covers
	d.unseen = 0
	area_clear(p, {0, 0, p.width, p.height}, ground)
	done, error := frame_paint(d, p, data, &f, check, user_ptr)
	p.rows = p.height if done == f.width * f.height || (f.interlaced && done > 0) else f.top + done / f.width
	return error
}

// Begins with a picture that moves, or begins anew. Tells the same as gif_header. `data` has to stay where it is.
gif_open :: proc "contextless" (d: ^Gif_Decoder, data: []u8) -> (picture: Picture, error: Error) {
	d.data, d.error, d.count, d.last, d.kept, d.unseen = data, .None, 0, {}, false, 0
	d.at = len(data)
	_ = frame_find(data, &picture) or_return
	d.at = 13 + gif_colors(data) * 3
	return
}

/*
Draws the next frame into the picture, which has to be as the step before left it. False once there are no more: look at
`d.error` then. A damaged frame still comes, as far as it goes. Without memory for the transparency, `ground` is what
shows through. `saved` keeps what a frame covers that is to be gone again without a trace. Four bytes for each pixel of
the picture are always enough; if it does not fit, its place gets empty, as section 23 suggests.
*/
gif_next :: proc "contextless" (d: ^Gif_Decoder, p: ^Picture, ground: u32, saved: []u8 = nil, check: Check = nil, user_ptr: rawptr = nil) -> (step: Gif_Step, ok: bool) {
	f: Gif_Frame
	for {
		error: Error
		f, error = frame_next(d.data, &d.at)
		if error == .None && f.at >= len(d.data) {
			error = .Truncated
		}
		if error != .None {
			d.at = len(d.data)
			if d.error == .None && (d.count == 0 || error != .Truncated || f.at != 0) {
				d.error = error
			}
			return
		}
		if f.at == 0 {
			d.at = len(d.data)
			return
		}
		d.at += 1 // the size of the first codes. Section 22
		if error = blocks_skip(d.data, &d.at); error != .None && d.error == .None {
			d.error = error
		}
		if f.width > 0 && f.height > 0 && f.colors > 0 {
			break
		}
		if d.error == .None {
			d.error = .Bad_Header if f.colors > 0 else .Bad_Palette
		}
	}

	place := area_cut(p, f)
	changed := place
	if d.count == 0 {
		changed = {0, 0, p.width, p.height}
		area_clear(p, changed, ground)
		p.rows, p.blended = p.height, false
	} else if d.last.disposal >= .Background {
		gone := area_cut(p, d.last)
		if d.kept {
			area_copy(p, gone, saved, back = true)
		} else {
			area_clear(p, gone, ground)
		}
		if changed[2] <= changed[0] || changed[3] <= changed[1] {
			changed = gone
		} else if gone[2] > gone[0] && gone[3] > gone[1] {
			changed = {min(changed[0], gone[0]), min(changed[1], gone[1]), max(changed[2], gone[2]), max(changed[3], gone[3])}
		}
	}
	d.kept = f.disposal == .Previous && area_copy(p, place, saved, back = false)
	if p.alpha == nil && (f.transparent >= 0 || f.disposal == .Background || place != Area{0, 0, p.width, p.height}) {
		p.blended = true
	}
	if _, error := frame_paint(d, p, d.data, &f, check, user_ptr); d.error == .None {
		d.error = error
	}
	d.last = f
	d.count += 1
	return {f.delay_ms, changed[0], changed[1], max(changed[2] - changed[0], 0), max(changed[3] - changed[1], 0)}, true
}

@(private)
Area :: [4]int // left, top, and behind it at the right and below

// The part of a frame that is in the picture
@(private)
area_cut :: proc "contextless" (p: ^Picture, f: Gif_Frame) -> Area {
	return {min(f.left, p.width), min(f.top, p.height), min(f.left + f.width, p.width), min(f.top + f.height, p.height)}
}

@(private)
area_clear :: proc "contextless" (p: ^Picture, a: Area, ground: u32) {
	back := [3]u8{u8(ground >> 16), u8(ground >> 8), u8(ground)}
	for y in a[1] ..< a[3] {
		for x in a[0] ..< a[2] {
			copy(p.pixels[(y * p.width + x) * 3:][:3], back[:])
		}
		if p.alpha != nil {
			for &alpha in p.alpha[y * p.width + a[0]:][:a[2] - a[0]] {
				alpha = 0
			}
		}
	}
}

// Copies a part of the picture into `saved`, or back from there. False if it does not fit.
@(private)
area_copy :: proc "contextless" (p: ^Picture, a: Area, saved: []u8, back: bool) -> bool {
	width := a[2] - a[0]
	if width * (a[3] - a[1]) * (4 if p.alpha != nil else 3) > len(saved) {
		return false
	}
	left := saved
	for y in a[1] ..< a[3] {
		row := p.pixels[(y * p.width + a[0]) * 3:][:width * 3]
		if back {
			copy(row, left)
		} else {
			copy(left, row)
		}
		left = left[len(row):]
		if p.alpha != nil {
			alphas := p.alpha[y * p.width + a[0]:][:width]
			if back {
				copy(alphas, left)
			} else {
				copy(left, alphas)
			}
			left = left[width:]
		}
	}
	return true
}

// Draws the pixels of a frame that are not transparent, and tells how many it has.
@(private)
frame_paint :: proc "contextless" (d: ^Gif_Decoder, p: ^Picture, data: []u8, f: ^Gif_Frame, check: Check, user_ptr: rawptr) -> (done: int, result: Error) {
	d.palette = {} // a color that it does not have is black, as in our PNG
	for i in 0 ..< f.colors {
		copy(d.palette[i][:], data[f.colors_at + i * 3:][:3])
	}
	bits := uint(data[f.at]) // section 22
	if bits < 1 || bits > 8 {
		return 0, .Bad_Data
	}
	at := f.at + 1
	clear := 1 << bits // Appendix F
	for i in 0 ..< clear {
		d.suffix[i] = u8(i)
	}
	size, next, before := bits + 1, clear + 2, -1
	first := u8(0) // pixel of the last code
	word, have := u32(0), uint(0)
	left := 0 // bytes in this sub-block
	x, y, pass := 0, 0, 0
	all := f.width * f.height
	loop: for done < all {
		for have < size {
			if left == 0 {
				if at >= len(data) {
					result = .Truncated
					break loop
				}
				left = int(data[at])
				at += 1
				if left == 0 {
					result = .Too_Little_Data
					break loop
				}
			}
			if at >= len(data) {
				result = .Truncated
				break loop
			}
			word |= u32(data[at]) << have
			have += 8
			at += 1
			left -= 1
		}
		code := int(word & (1 << size - 1))
		word >>= size
		have -= size
		if code == clear {
			size, next, before = bits + 1, clear + 2, -1
			continue
		}
		if code == clear + 1 {
			result = .Too_Little_Data
			break
		}
		if code > next || (code == next && before < 0) || (before < 0 && code > clear) {
			result = .Bad_Data
			break
		}
		count := 0
		c := code
		if code == next { // it is the one that is about to be made: the last one, and its own first pixel
			d.stack[0] = first
			count, c = 1, before
		}
		for c >= clear {
			d.stack[count] = d.suffix[c]
			count += 1
			c = int(d.prefix[c])
		}
		first = d.suffix[c]
		if before >= 0 && next < LZW_CODES {
			d.prefix[next], d.suffix[next] = u16(before), first
			next += 1
			if next == 1 << size && size < 12 {
				size += 1
			}
		}
		before = code

		d.stack[count] = first
		for rest := count + 1; rest > 0 && done < all; { // as many at once as the row has room for
			run := min(rest, f.width - x)
			shown := max(min(run, p.width - f.left - x), 0) if f.top + y < p.height else 0
			if shown > 0 {
				to := (f.top + y) * p.width + f.left + x
				pixels := p.pixels[to * 3:][:shown * 3]
				indexes := d.stack[rest - shown:rest]
				for i in 0 ..< shown {
					index := indexes[shown - 1 - i]
					if int(index) == f.transparent {
						continue
					}
					color := d.palette[index]
					pixels[i * 3], pixels[i * 3 + 1], pixels[i * 3 + 2] = color[0], color[1], color[2]
					if p.alpha != nil {
						p.alpha[to + i] = 255
					}
				}
			}
			// A frame can claim to be far larger than the picture, and a few bytes stand for thousands of its pixels.
			d.unseen += run - shown
			if run > shown && d.unseen > UNSEEN_MOST {
				result = .Too_Large
				break loop
			}
			rest -= run
			done += run
			x += run
			if x == f.width {
				x = 0
				if check != nil && y & 63 == 0 {
					check(user_ptr)
				}
				if !f.interlaced {
					y += 1
				} else { // Appendix E
					@(static, rodata) starts := [4]int{0, 4, 2, 1}
					@(static, rodata) steps := [4]int{8, 8, 4, 2}
					y += steps[pass]
					for y >= f.height && pass < 3 {
						pass += 1
						y = starts[pass]
					}
				}
			}
		}
	}
	return
}
