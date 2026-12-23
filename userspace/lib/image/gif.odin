#+vet !unused-procedures
package image

/*
GIF pictures: the first frame of one that moves. Services 17.14
https://www.w3.org/Graphics/GIF/spec-gif89a.txt (version 89a, July 1990), whose sections have no anchors, so they are
given by number.

Left out: all frames but the first, the shape of pixels (section 18), Plain Text (section 25), and the order in which
colors matter. Comments and what applications add are skipped.
*/

@(private)
LZW_CODES :: 4096 // Appendix F: codes have 12 bits at most

// Some 16 KiB
Gif_Decoder :: struct {
	palette: [256][3]u8,
	prefix:  [LZW_CODES]u16, // a code stands for what this one does,
	suffix:  [LZW_CODES]u8, // and this pixel behind it
	stack:   [LZW_CODES]u8, // of one code, last pixel first
}

@(private)
Gif_Frame :: struct {
	at:                       int, // in the file, of its data
	left, top, width, height: int,
	interlaced:               bool,
	transparent:              int, // an index, or -1
	colors_at, colors:        int, // its palette in the file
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
	at := 13
	if data[10] & 0x80 != 0 { // section 19
		f.colors_at, f.colors = at, 2 << (data[10] & 7)
		at += f.colors * 3
	}
	f.transparent = -1
	for at < len(data) {
		switch data[at] {
		case 0x21: // section 23, and others that are skipped
			if at + 8 <= len(data) && data[at + 1] == 0xF9 && data[at + 2] >= 4 {
				f.transparent = int(data[at + 6]) if data[at + 3] & 1 != 0 else -1
			}
			at += 2
			for { // section 15
				if at >= len(data) {
					return {}, .Truncated
				}
				count := int(data[at])
				at += 1 + count
				if count == 0 {
					break
				}
			}
		case 0x2C: // section 20
			if at + 10 > len(data) {
				return {}, .Truncated
			}
			f.left, f.top = u16_le(data[at + 1:]), u16_le(data[at + 3:])
			f.width, f.height = u16_le(data[at + 5:]), u16_le(data[at + 7:])
			packed := data[at + 9]
			at += 10
			f.interlaced = packed & 0x40 != 0
			if packed & 0x80 != 0 { // section 21
				f.colors_at, f.colors = at, 2 << (packed & 7)
				at += f.colors * 3
			}
			f.at = at
			// It has to fit into the whole, but some do not, and others show all of it then.
			p.width, p.height = max(p.width, f.left + f.width), max(p.height, f.top + f.height)
			p.interlaced = f.interlaced
			switch {
			case at >= len(data): return {}, .Truncated
			case f.width == 0 || f.height == 0: return {}, .Bad_Header
			case f.colors == 0: return {}, .Bad_Palette
			case p.width > SIDE_MOST || p.height > SIDE_MOST || p.width * p.height > PIXELS_MOST: return {}, .Too_Large
			}
			return
		case: return {}, .Bad_Data // section 27, or nothing that is known
		}
	}
	return {}, .Truncated
}

@(private)
u16_le :: proc "contextless" (bytes: []u8) -> int {
	return int(bytes[0]) | int(bytes[1]) << 8
}

// The picture is as gif_header told, with memory for its pixels, and for its transparency if that is wanted.
gif_decode :: proc "contextless" (d: ^Gif_Decoder, p: ^Picture, data: []u8, ground: u32, check: Check = nil, user_ptr: rawptr = nil) -> Error {
	header: Picture
	f := frame_find(data, &header) or_return
	for i in 0 ..< f.colors { // one that the palette does not have is black, as in our PNG
		copy(d.palette[i][:], data[f.colors_at + i * 3:][:3])
	}
	back := [3]u8{u8(ground >> 16), u8(ground >> 8), u8(ground)}
	covers := f.transparent < 0 && f.width == p.width && f.height == p.height
	p.blended = p.alpha == nil && !covers
	for i in 0 ..< p.width * p.height {
		copy(p.pixels[i * 3:][:3], back[:])
	}
	if p.alpha != nil {
		for i in 0 ..< p.width * p.height {
			p.alpha[i] = 0
		}
	}

	bits := uint(data[f.at]) // section 22
	if bits < 1 || bits > 8 {
		return .Bad_Data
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
	x, y, pass, done := 0, 0, 0, 0
	all := f.width * f.height
	result := Error.None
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

		for i := count; i >= 0 && done < all; i -= 1 {
			index := d.stack[i] if i < count else first
			if int(index) != f.transparent {
				to := (f.top + y) * p.width + f.left + x
				copy(p.pixels[to * 3:][:3], d.palette[index][:])
				if p.alpha != nil {
					p.alpha[to] = 255
				}
			}
			done += 1
			x += 1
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
	p.rows = p.height if done == all || (f.interlaced && done > 0) else f.top + done / f.width
	return result
}
