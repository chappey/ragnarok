#+vet !unused-procedures
package gpu

// Textures have sides that are powers of two, so that one AND makes them repeat, and no place in them can be outside.
// Each has all smaller copies of itself, down to one texel, which are known as mipmaps.

@(private)
LEVELS_MOST :: 11 // from TEXTURE_MOST down to 1

@(private)
Level :: struct {
	texels:        [^]u32, // 0xAARRGGBB
	width, height: u32,
}

@(private)
Texture_Slot :: struct {
	id:            Texture,
	filter:        Filter,
	wrap:          Wrap,
	width, height: int,
	levels:        [LEVELS_MOST]Level,
	level_count:   int,
	is_clear:      bool, // some of it is not opaque
	twin:          Twin,
}

// `pixels` are 0xAARRGGBB from the top left, row by row. They are copied, and stretched to the next power of two.
texture_make :: proc "contextless" (c: ^Context, width, height: int, pixels: []u32, filter := Filter.Bilinear, wrap := Wrap.Repeat) -> (id: Texture, error: Error) {
	if width < 1 || height < 1 || width > 1 << 15 || height > 1 << 15 || len(pixels) < width * height {
		return 0, .Bad_Size
	}
	if c.texture_count == TEXTURES_MOST {
		return 0, .Too_Many
	}
	was := c.arena.used
	slot := &c.textures[c.texture_count]
	slot^ = {filter = filter, wrap = wrap, width = side_of(width), height = side_of(height)}
	w, h := slot.width, slot.height
	for {
		texels := memory_make(c, u32, w * h)
		if texels == nil {
			c.arena.used = was
			return 0, .No_Memory
		}
		if slot.level_count == 0 {
			picture_scale(texels, w, h, pixels, width, height)
			for texel in texels {
				slot.is_clear |= texel >> 24 != 255
			}
		} else {
			before := slot.levels[slot.level_count - 1]
			picture_scale(texels, w, h, before.texels[:before.width * before.height], int(before.width), int(before.height))
		}
		slot.levels[slot.level_count] = {raw_data(texels), u32(w), u32(h)}
		slot.level_count += 1
		if w == 1 && h == 1 {
			break
		}
		w, h = max(w / 2, 1), max(h / 2, 1)
	}
	c.texture_count += 1
	slot.id = Texture(handle_make(c, c.texture_count))
	return slot.id, .None
}

// The next power of two, up to TEXTURE_MOST
@(private)
side_of :: proc "contextless" (side: int) -> int {
	power := 1
	for power < side && power < TEXTURE_MOST {
		power *= 2
	}
	return power
}

// Each new texel is the mean of those that it covers, or the nearest if it covers less than one.
@(private)
picture_scale :: proc "contextless" (to: []u32, width, height: int, from: []u32, from_width, from_height: int) {
	if width == from_width && height == from_height {
		copy(to, from)
		return
	}
	for y in 0 ..< height {
		top := y * from_height / height
		end := max((y + 1) * from_height / height, top + 1)
		for x in 0 ..< width {
			left := x * from_width / width
			right := max((x + 1) * from_width / width, left + 1)
			sum: [4]u64
			for row in top ..< end {
				for texel in from[row * from_width + left:][:right - left] {
					sum += {u64(texel >> 24), u64(texel >> 16 & 255), u64(texel >> 8 & 255), u64(texel & 255)}
				}
			}
			count := u64((end - top) * (right - left))
			sum = (sum + count / 2) / count
			to[y * width + x] = u32(sum[0] << 24 | sum[1] << 16 | sum[2] << 8 | sum[3])
		}
	}
}
