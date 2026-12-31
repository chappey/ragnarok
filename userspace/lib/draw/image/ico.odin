#+vet !unused-procedures
package image

/*
Icons: files that hold the same picture in several sizes. One of them is chosen, and is either a PNG or a bitmap.
Services 17.16
https://learn.microsoft.com/en-us/previous-versions/ms997538(v=msdn.10) (September 1995) has the file, and
https://learn.microsoft.com/en-us/windows/win32/api/wingdi/ns-wingdi-bitmapinfoheader the head of a bitmap.

Left out: cursors, and bitmaps that are packed or have 16 bits for a pixel.
*/
// [doc:services/17#17]

@(private)
ICO_SIDE_MOST :: 1024 // our choice: of a bitmap

is_ico :: proc "contextless" (data: []u8) -> bool {
	return len(data) >= 6 + 16 && u16_le(data) == 0 && u16_le(data[2:]) == 1 && u16_le(data[4:]) > 0
}

// The picture in the file that is the best to be shown `side` pixels wide: the smallest that is not smaller, or else
// the largest, and the largest for 0. Of two as large it is the one with more colors.
ico_part :: proc "contextless" (data: []u8, side: int) -> (part: []u8, error: Error) {
	best, best_bits := 0, 0
	for i in 0 ..< u16_le(data[4:]) {
		at := 6 + i * 16
		if at + 16 > len(data) {
			break
		}
		e := data[at:][:16]
		width := int(e[0]) if e[0] != 0 else 256
		bits := u16_le(e[6:])
		size := u16_le(e[8:]) | u16_le(e[10:]) << 16
		from := u16_le(e[12:]) | u16_le(e[14:]) << 16
		if from >= len(data) || size < 40 {
			continue
		}
		better := width > best
		if side > 0 && best >= side {
			better = width >= side && width < best
		}
		if better || width == best && bits > best_bits {
			best, best_bits = width, bits
			part = data[from:][:min(size, len(data) - from)]
		}
	}
	return part, .None if part != nil else .Truncated
}

@(private)
Ico_Bitmap :: struct {
	width, height, bits: int,
	colors, count:       int, // where the palette is
	pixels, mask:        int, // and the two bitmaps
	stride, mask_stride: int,
}

@(private)
ico_bitmap :: proc "contextless" (b: []u8) -> (m: Ico_Bitmap, error: Error) {
	if len(b) < 40 {
		return {}, .Truncated
	}
	size := u16_le(b) | u16_le(b[2:]) << 16
	m.width = u16_le(b[4:]) | u16_le(b[6:]) << 16
	m.height = (u16_le(b[8:]) | u16_le(b[10:]) << 16) / 2 // that of both bitmaps together
	m.bits = u16_le(b[14:])
	packing := u16_le(b[16:])
	m.count = u16_le(b[32:]) | u16_le(b[34:]) << 16
	switch m.bits {
	case 1, 4, 8:
		if m.count == 0 || m.count > 1 << uint(m.bits) {
			m.count = 1 << uint(m.bits)
		}
	case 24, 32:
		m.count = 0
	case: return {}, .Bad_Header
	}
	if size < 40 || size > 124 || packing != 0 {
		return {}, .Bad_Header
	}
	if m.width == 0 || m.height == 0 || m.width > ICO_SIDE_MOST || m.height > ICO_SIDE_MOST {
		return {}, .Too_Large
	}
	m.stride = (m.width * m.bits + 31) / 32 * 4
	m.mask_stride = (m.width + 31) / 32 * 4
	m.colors = size
	m.pixels = size + m.count * 4
	m.mask = m.pixels + m.stride * m.height
	if m.mask > len(b) {
		return {}, .Truncated
	}
	return
}

ico_header :: proc "contextless" (part: []u8) -> (p: Picture, error: Error) {
	m := ico_bitmap(part) or_return
	p.width, p.height, p.depth, p.color = m.width, m.height, 8, 3
	return
}

// `part` is a bitmap in the file. Rows come from the lowest up.
ico_decode :: proc "contextless" (p: ^Picture, part: []u8, ground: u32) -> Error {
	m := ico_bitmap(part) or_return
	has_mask := m.mask + m.mask_stride * m.height <= len(part)
	has_alpha := false // old ones with 32 bits have only zeros there
	if m.bits == 32 {
		for i in 0 ..< m.width * m.height {
			has_alpha ||= part[m.pixels + i * 4 + 3] != 0
		}
	}
	if !has_mask && !has_alpha { // nobody knows then what is transparent
		return .Truncated
	}
	back := [3]u32{ground >> 16 & 0xFF, ground >> 8 & 0xFF, ground & 0xFF}
	p.blended = p.alpha == nil
	for y in 0 ..< m.height {
		row := part[m.pixels + (m.height - 1 - y) * m.stride:][:m.stride]
		for x in 0 ..< m.width {
			at := x * m.bits / 8
			c: []u8
			if m.bits >= 24 {
				c = row[at:]
			} else {
				which := int(row[at] >> uint(8 - m.bits - x * m.bits % 8)) & (1 << uint(m.bits) - 1)
				c = part[m.colors + min(which, m.count - 1) * 4:]
			}
			alpha := u32(255)
			if has_alpha {
				alpha = u32(c[3])
			} else if part[m.mask + (m.height - 1 - y) * m.mask_stride + x / 8] >> uint(7 - x % 8) & 1 == 1 {
				alpha = 0
			}
			pixel_put(p, y * m.width + x, {u32(c[2]), u32(c[1]), u32(c[0])}, alpha, back)
		}
	}
	p.rows = m.height
	return .None
}
