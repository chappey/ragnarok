#+vet !unused-procedures
package image

import "base:intrinsics"

/*
One key frame of VP8, which is what a lossy WebP picture has in it. vp8_tables.odin has its tables.
https://www.rfc-editor.org/rfc/rfc6386.html (RFC 6386, November 2011), whose section numbers stand at each part.

Left out: all other frames, which build on those before them, the scale that a header may ask for, and the three
versions of the format with simpler filters for motion, which only those frames need.
*/

@(private)
Vp8_Chances :: [4][8][3][11]u8

@(private)
Vp8_Mode :: enum u8 { // of blocks of 16x16 and 8x8
	Dc,
	V,
	H,
	Tm,
	Small, // each 4x4 has its own
}

@(private)
Vp8_Small :: enum u8 { // in the order of the tables. 11.2
	Dc, Tm, Ve, He, Ld, Rd, Vr, Vl, Hd, Hu,
}

@(private)
Vp8_Steps :: struct { // for the first factor and the others
	y, y2, uv: [2]i32,
}

@(private)
Vp8_Filter :: struct {
	level: u8, // 0: none
	inner: bool, // also between the blocks inside
}

@(private)
Vp8_Plane :: struct {
	pixels: []u8, // with a row above and VP8_EDGE columns on both sides
	stride: int,
}

@(private)
VP8_EDGE :: 16

Vp8_Decoder :: struct {
	head:            Vp8_Bits,
	parts:           [8]Vp8_Bits,
	part_count:      int,
	chances:         Vp8_Chances,
	has_map:         bool,
	segment_chances: [3]u8,
	steps:           [4]Vp8_Steps,
	levels:          [4]int, // of the filter in each segment, for a block with one mode
	small_more:      int, // and what small modes add
	is_simple:       bool,
	sharpness:       int,
	can_skip:        bool,
	skip_chance:     u8,
	across, down:    int, // in blocks of 16x16
	planes:          [3]Vp8_Plane,
	filters:         []Vp8_Filter,
	above_modes:     []Vp8_Small, // four for each block
	left_modes:      [4]Vp8_Small,
	above_full:      [][9]u8, // whether a small block had factors: four of y, two of u and v, and y2
	left_full:       [9]u8,
	factors:         [25][16]i16,
	ends:            [25]u8, // behind the last factor
}

@(private)
vp8_size :: proc "contextless" (b: []u8) -> (width, height: int, error: Error) { // 9.1
	if len(b) < 10 {
		return 0, 0, .Truncated
	}
	if b[0] & 1 != 0 || b[3] != 0x9D || b[4] != 0x01 || b[5] != 0x2A {
		return 0, 0, .Bad_Header
	}
	width, height = u16_le(b[6:]) & 0x3FFF, u16_le(b[8:]) & 0x3FFF
	if width == 0 || height == 0 {
		error = .Bad_Header
	}
	return
}

@(private)
vp8_bytes :: proc "contextless" (width, height: int) -> int {
	across, down := (width + 15) / 16, (height + 15) / 16
	y := (across * 16 + 2 * VP8_EDGE) * (down * 16 + 1)
	uv := (across * 8 + 2 * VP8_EDGE) * (down * 8 + 1)
	return y + 2 * uv + across * down * size_of(Vp8_Filter) + across * (4 + 9)
}

// -- Bits, each with its own chance (7) --

@(private)
Vp8_Bits :: struct {
	data:  []u8,
	at:    int,
	value: u64, // the next bits, highest first
	have:  int,
	range: u32,
	over:  int, // bytes behind the end that were asked for. They are 0
	is_cut: bool, // the file has less of them than it says
}

@(private)
vp8_begin :: proc "contextless" (b: ^Vp8_Bits, data: []u8, is_cut := false) {
	b^ = {data = data, range = 255, is_cut = is_cut}
}

// Whether something came from bits that are not in the file. An encoder may leave out zeroes at the end, so those count
// only once they are used up. But if there was more, they may not be zeroes, and each bit is told from the next eight.
@(private)
vp8_is_over :: proc "contextless" (b: ^Vp8_Bits) -> bool {
	left := b.have + (len(b.data) - b.at - b.over) * 8
	return left < (8 if b.is_cut else 0)
}

@(private)
vp8_bit :: #force_inline proc "contextless" (b: ^Vp8_Bits, chance: u8) -> int {
	if b.have < 8 {
		if len(b.data) - b.at >= 8 { // those below `have` may be there already, and come again as they are
			b.value |= u64(intrinsics.unaligned_load((^u64be)(&b.data[b.at]))) >> uint(b.have)
			whole := (64 - b.have) / 8
			b.at += whole
			b.have += whole * 8
		}
		for b.have <= 56 {
			if b.at < len(b.data) {
				b.value |= u64(b.data[b.at]) << uint(56 - b.have)
				b.at += 1
			} else {
				b.over += 1
			}
			b.have += 8
		}
	}
	split := 1 + (b.range - 1) * u32(chance) >> 8
	bit := 0
	if whole := u64(split) << 56; b.value >= whole {
		b.value -= whole
		b.range -= split
		bit = 1
	} else {
		b.range = split
	}
	if b.range < 128 {
		shift := vp8_shift(b.range)
		b.range <<= shift
		b.value <<= shift
		b.have -= int(shift)
	}
	return bit
}

@(private)
vp8_shift :: #force_inline proc "contextless" (range: u32) -> uint {
	return uint(intrinsics.count_leading_zeros(range)) - 24
}

@(private)
vp8_number :: proc "contextless" (b: ^Vp8_Bits, bits: int) -> (value: int) { // 8
	for _ in 0 ..< bits {
		value = value * 2 + vp8_bit(b, 128)
	}
	return
}

@(private)
vp8_flag :: proc "contextless" (b: ^Vp8_Bits) -> bool {
	return vp8_bit(b, 128) == 1
}

// A number that may be missing, with its sign behind it
@(private)
vp8_signed :: proc "contextless" (b: ^Vp8_Bits, bits: int) -> int {
	if !vp8_flag(b) {
		return 0
	}
	value := vp8_number(b, bits)
	return -value if vp8_flag(b) else value
}

// -- The header (9) --

@(private)
vp8_open :: proc "contextless" (d: ^Vp8_Decoder, data: []u8, is_cut: bool) -> Error {
	first := (int(data[0]) | int(data[1]) << 8 | int(data[2]) << 16) >> 5
	rest := data[10:]
	if first > len(rest) {
		return .Truncated
	}
	b := &d.head
	vp8_begin(b, rest[:first])
	_ = vp8_number(b, 2) // 9.2: how colors are meant, and that values need no clamping. We clamp all

	d.has_map = false // 9.3
	d.segment_chances = 255
	has_segments := vp8_flag(b)
	is_whole := false // the numbers of the segments, or a change
	steps, levels: [4]int
	if has_segments {
		d.has_map = vp8_flag(b)
		if vp8_flag(b) {
			is_whole = vp8_flag(b)
			for &s in steps {
				s = vp8_signed(b, 7)
			}
			for &l in levels {
				l = vp8_signed(b, 6)
			}
		}
		if d.has_map {
			for &c in d.segment_chances {
				if vp8_flag(b) {
					c = u8(vp8_number(b, 8))
				}
			}
		}
	}

	d.is_simple = vp8_flag(b) // 9.4
	level := vp8_number(b, 6)
	d.sharpness = vp8_number(b, 3)
	more, small := 0, 0
	if vp8_flag(b) && vp8_flag(b) {
		for i in 0 ..< 8 {
			value := vp8_signed(b, 6)
			switch i {
			case 0: more = value // for all blocks of a key frame
			case 4: small = value
			}
		}
	}
	d.small_more = small

	d.part_count = 1 << uint(vp8_number(b, 2)) // 9.5
	rest = rest[first:]
	sizes := 3 * (d.part_count - 1)
	if len(rest) < sizes {
		return .Truncated
	}
	from := rest[sizes:]
	for i in 0 ..< d.part_count {
		size, part_is_cut := len(from), is_cut
		if i < d.part_count - 1 {
			size = u16_le(rest[i * 3:]) | int(rest[i * 3 + 2]) << 16
			part_is_cut = size > len(from)
			size = min(size, len(from))
		}
		vp8_begin(&d.parts[i], from[:size], part_is_cut)
		from = from[size:]
	}

	base := vp8_number(b, 7) // 9.6
	deltas: [5]int // y first, y2 first, y2 others, uv first, uv others
	for &x in deltas {
		x = vp8_signed(b, 4)
	}
	for &s, i in d.steps { // 14.1
		q := base
		l := level
		if has_segments {
			q = steps[i] if is_whole else q + steps[i]
			l = levels[i] if is_whole else l + levels[i]
		}
		q = clamp(q, 0, 127)
		at := [5]int{}
		for x, k in deltas {
			at[k] = clamp(q + x, 0, 127)
		}
		s.y = {VP8_DC_STEPS[at[0]], VP8_AC_STEPS[q]}
		s.y2 = {VP8_DC_STEPS[at[1]] * 2, max(VP8_AC_STEPS[at[2]] * 155 / 100, 8)}
		s.uv = {min(VP8_DC_STEPS[at[3]], 132), VP8_AC_STEPS[at[4]]}
		d.levels[i] = clamp(l, 0, 63) + more
	}
	if level == 0 { // then there is no filter at all. 9.6
		d.levels, d.small_more = {}, 0
	}

	_ = vp8_flag(b) // whether the chances stay for the next frame
	d.chances = VP8_CHANCES
	for &kind, i in d.chances { // 13.4
		for &band, j in kind {
			for &around, k in band {
				for &chance, l in around {
					if vp8_bit(b, VP8_CHANGES[i][j][k][l]) == 1 {
						chance = u8(vp8_number(b, 8))
					}
				}
			}
		}
	}
	d.can_skip = vp8_flag(b) // 9.11
	d.skip_chance = u8(vp8_number(b, 8)) if d.can_skip else 0
	return .Truncated if vp8_is_over(b) else .None
}

// -- Modes (10, 11) --

@(private)
Vp8_Block :: struct {
	segment: int,
	skips:   bool,
	y, uv:   Vp8_Mode,
	small:   [16]Vp8_Small,
}

@(private)
vp8_block_read :: proc "contextless" (d: ^Vp8_Decoder, x: int) -> (m: Vp8_Block) {
	b := &d.head
	if d.has_map { // 10
		if vp8_bit(b, d.segment_chances[0]) == 0 {
			m.segment = vp8_bit(b, d.segment_chances[1])
		} else {
			m.segment = 2 + vp8_bit(b, d.segment_chances[2])
		}
	}
	if d.can_skip { // 11.1
		m.skips = vp8_bit(b, d.skip_chance) == 1
	}
	above := d.above_modes[x * 4:][:4]
	if vp8_bit(b, 145) == 0 { // 11.2
		m.y = .Small
		for i in 0 ..< 16 { // 11.3
			chances := &VP8_SMALL_MODES[above[i & 3]][d.left_modes[i >> 2]]
			mode := vp8_small_read(b, chances)
			m.small[i], above[i & 3], d.left_modes[i >> 2] = mode, mode, mode
		}
	} else {
		same: Vp8_Small
		if vp8_bit(b, 156) == 0 {
			m.y, same = .Dc, .Dc
			if vp8_bit(b, 163) == 1 {
				m.y, same = .V, .Ve
			}
		} else {
			m.y, same = .H, .He
			if vp8_bit(b, 128) == 1 {
				m.y, same = .Tm, .Tm
			}
		}
		for i in 0 ..< 4 {
			above[i], d.left_modes[i] = same, same
		}
	}
	if vp8_bit(b, 142) == 1 { // 11.4
		m.uv = .V
		if vp8_bit(b, 114) == 1 {
			m.uv = .Tm if vp8_bit(b, 183) == 1 else .H
		}
	}
	return
}

@(private)
vp8_small_read :: proc "contextless" (b: ^Vp8_Bits, p: ^[9]u8) -> Vp8_Small { // 11.2
	if vp8_bit(b, p[0]) == 0 {
		return .Dc
	}
	if vp8_bit(b, p[1]) == 0 {
		return .Tm
	}
	if vp8_bit(b, p[2]) == 0 {
		return .Ve
	}
	if vp8_bit(b, p[3]) == 0 {
		if vp8_bit(b, p[4]) == 0 {
			return .He
		}
		return .Vr if vp8_bit(b, p[5]) == 1 else .Rd
	}
	if vp8_bit(b, p[6]) == 0 {
		return .Ld
	}
	if vp8_bit(b, p[7]) == 0 {
		return .Vl
	}
	return .Hu if vp8_bit(b, p[8]) == 1 else .Hd
}

// -- Factors (13) --

@(rodata)
@(private)
VP8_BANDS := [16]u8{0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7} // 13.3
@(rodata)
@(private)
VP8_ORDER := [16]u8{0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15} // 13

// Reads one small block from factor `first` on, and returns the place behind the last one. 13.2
@(private)
vp8_factors_read :: proc "contextless" (b: ^Vp8_Bits, chances: ^[8][3][11]u8, around, first: int, steps: [2]i32, out: ^[16]i16) -> int {
	i := first
	p := &chances[VP8_BANDS[i]][around]
	if vp8_bit(b, p[0]) == 0 {
		return first
	}
	for {
		for vp8_bit(b, p[1]) == 0 { // a zero, behind which the end cannot come
			i += 1
			if i == 16 {
				return 16
			}
			p = &chances[VP8_BANDS[i]][0]
		}
		value := 1
		next := 2
		if vp8_bit(b, p[2]) == 0 {
			next = 1
		} else if vp8_bit(b, p[3]) == 0 {
			value = 2
			if vp8_bit(b, p[4]) == 1 {
				value = 3 + vp8_bit(b, p[5])
			}
		} else if vp8_bit(b, p[6]) == 0 {
			if vp8_bit(b, p[7]) == 0 {
				value = 5 + vp8_bit(b, 159)
			} else {
				value = 7 + 2 * vp8_bit(b, 165)
				value += vp8_bit(b, 145)
			}
		} else {
			high := vp8_bit(b, p[8])
			kind := 2 * high + vp8_bit(b, p[9 + high])
			value = 0
			for c in VP8_MORE[kind] {
				if c == 0 {
					break
				}
				value = value * 2 + vp8_bit(b, c)
			}
			value += 3 + 8 << uint(kind)
		}
		if vp8_bit(b, 128) == 1 {
			value = -value
		}
		out[VP8_ORDER[i]] = i16(i32(value) * steps[1 if i > 0 else 0])
		i += 1
		if i == 16 {
			return 16
		}
		p = &chances[VP8_BANDS[i]][next]
		if vp8_bit(b, p[0]) == 0 {
			return i
		}
	}
}

@(rodata)
@(private)
VP8_MORE := [4][12]u8 { // chances of the bits behind the four largest kinds of token, up to a 0. 13.2
	{173, 148, 140, 0, 0, 0, 0, 0, 0, 0, 0, 0},
	{176, 155, 140, 135, 0, 0, 0, 0, 0, 0, 0, 0},
	{180, 157, 141, 134, 130, 0, 0, 0, 0, 0, 0, 0},
	{254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129, 0},
}

// All of a block of 16x16. True if there was any factor.
@(private)
vp8_rest_read :: proc "contextless" (d: ^Vp8_Decoder, b: ^Vp8_Bits, m: ^Vp8_Block, x: int) -> (any: bool) {
	above, left := &d.above_full[x], &d.left_full
	steps := &d.steps[m.segment]
	d.factors = {}
	d.ends = {}
	first, kind := 0, 3
	if m.y != .Small {
		end := vp8_factors_read(b, &d.chances[1], int(above[8] + left[8]), 0, steps.y2, &d.factors[24])
		above[8], left[8] = u8(end > 0), u8(end > 0)
		any = end > 0
		first, kind = 1, 0
		vp8_walsh(d)
	}
	for i in 0 ..< 24 {
		column, row := i & 3, i >> 2
		by, which := steps.y, kind
		from := first
		if i >= 16 {
			column, row = 4 + (i - 16) >> 2 * 2 + i & 1, 4 + (i - 16) >> 2 * 2 + i >> 1 & 1
			by, which, from = steps.uv, 2, 0
		}
		end := vp8_factors_read(b, &d.chances[which], int(above[column] + left[row]), from, by, &d.factors[i])
		full := u8(end > from)
		above[column], left[row] = full, full
		any |= end > from
		d.ends[i] = u8(end) if end > from else 0
	}
	return
}

// The first factors of the sixteen small blocks have gone through one more transform. 14.3
@(private)
vp8_walsh :: proc "contextless" (d: ^Vp8_Decoder) {
	t: [16]i32
	f := &d.factors[24]
	for i in 0 ..< 4 {
		a, b := i32(f[i]) + i32(f[12 + i]), i32(f[4 + i]) + i32(f[8 + i])
		c, e := i32(f[4 + i]) - i32(f[8 + i]), i32(f[i]) - i32(f[12 + i])
		t[i], t[4 + i], t[8 + i], t[12 + i] = a + b, c + e, a - b, e - c
	}
	for i in 0 ..< 4 {
		r := t[i * 4:][:4]
		a, b := r[0] + r[3], r[1] + r[2]
		c, e := r[1] - r[2], r[0] - r[3]
		for v, k in ([4]i32{a + b, c + e, a - b, e - c}) {
			d.factors[i * 4 + k][0] = i16((v + 3) >> 3)
		}
	}
}

// Adds what a small block differs by from its prediction. 14.4, 14.5
@(private)
vp8_cosine_add :: proc "contextless" (f: ^[16]i16, end: u8, to: []u8, stride: int) {
	Lane :: #simd[4]i32
	COS :: 20091 // of an eighth turn times the root of two, less one
	SIN :: 35468
	shift :: #force_inline proc "contextless" (v: Lane, $BY: u32) -> Lane {
		return intrinsics.simd_shr(v, (#simd[4]u32)(BY))
	}
	rows_turn :: #force_inline proc "contextless" (v: [4]Lane) -> [4]Lane {
		a, b := intrinsics.simd_shuffle(v[0], v[1], 0, 4, 1, 5), intrinsics.simd_shuffle(v[0], v[1], 2, 6, 3, 7)
		c, d := intrinsics.simd_shuffle(v[2], v[3], 0, 4, 1, 5), intrinsics.simd_shuffle(v[2], v[3], 2, 6, 3, 7)
		return {
			intrinsics.simd_shuffle(a, c, 0, 1, 4, 5), intrinsics.simd_shuffle(a, c, 2, 3, 6, 7),
			intrinsics.simd_shuffle(b, d, 0, 1, 4, 5), intrinsics.simd_shuffle(b, d, 2, 3, 6, 7),
		}
	}
	v: [4]Lane
	if end <= 1 {
		if f[0] == 0 {
			return
		}
		v = Lane((i32(f[0]) + 4) >> 3)
	} else {
		#unroll for i in 0 ..< 4 {
			v[i] = cast(Lane)intrinsics.unaligned_load((^#simd[4]i16)(&f[i * 4]))
		}
		for _ in 0 ..< 2 { // the columns, and then the rows as such
			a, b := v[0] + v[2], v[0] - v[2]
			c := shift(v[1] * Lane(SIN), 16) - v[3] - shift(v[3] * Lane(COS), 16)
			e := v[1] + shift(v[1] * Lane(COS), 16) + shift(v[3] * Lane(SIN), 16)
			v = rows_turn({a + e, b + c, b - c, a - e})
		}
		#unroll for i in 0 ..< 4 {
			v[i] = shift(v[i] + Lane(4), 3)
		}
	}
	pixels := to[:3 * stride + 4]
	#unroll for y in 0 ..< 4 {
		row := (^#simd[4]u8)(&pixels[y * stride])
		sum := cast(Lane)intrinsics.unaligned_load(row) + v[y]
		intrinsics.unaligned_store(row, cast(#simd[4]u8)intrinsics.simd_clamp(sum, Lane(0), Lane(255)))
	}
}

// -- Prediction (12) --

@(private)
vp8_place :: #force_inline proc "contextless" (p: ^Vp8_Plane, x, y: int) -> int {
	return (y + 1) * p.stride + VP8_EDGE + x
}

@(private)
vp8_predict :: proc "contextless" (p: ^Vp8_Plane, mode: Vp8_Mode, x, y, size: int) { // 12.2
	at := vp8_place(p, x, y)
	above := p.pixels[at - p.stride:][:size]
	#partial switch mode {
	case .Dc:
		sum, count := 0, 0
		if y > 0 {
			for a in above {
				sum += int(a)
			}
			count += size
		}
		if x > 0 {
			for i in 0 ..< size {
				sum += int(p.pixels[at + i * p.stride - 1])
			}
			count += size
		}
		value := u8((sum + count / 2) / count) if count > 0 else 128
		for i in 0 ..< size {
			for &c in p.pixels[at + i * p.stride:][:size] {
				c = value
			}
		}
	case .V:
		for i in 0 ..< size {
			copy(p.pixels[at + i * p.stride:][:size], above)
		}
	case .H:
		for i in 0 ..< size {
			row := p.pixels[at + i * p.stride - 1:][:size + 1]
			for &c in row[1:] {
				c = row[0]
			}
		}
	case .Tm:
		corner := int(p.pixels[at - p.stride - 1])
		for i in 0 ..< size {
			row := p.pixels[at + i * p.stride - 1:][:size + 1]
			more := int(row[0]) - corner
			for a, k in above {
				row[k + 1] = u8(clamp(int(a) + more, 0, 255))
			}
		}
	}
}

// One of 4x4. `right` are the four pixels above and to the right of it. 12.3
@(private)
vp8_small_predict :: proc "contextless" (pixels: []u8, at, stride: int, mode: Vp8_Small, right: [4]u8) {
	two :: #force_inline proc "contextless" (e: ^[13]int, i: int) -> u8 { // between it and the next
		return u8((e[i] + e[i + 1] + 1) >> 1)
	}
	three :: #force_inline proc "contextless" (e: ^[13]int, i: int) -> u8 { // around it
		return u8((e[i - 1] + 2 * e[i] + e[i + 1] + 2) >> 2)
	}
	e: [13]int // the edge, from the lowest pixel at the left to the corner, and on to the right
	for i in 0 ..< 4 {
		e[3 - i] = int(pixels[at + i * stride - 1])
		e[5 + i] = int(pixels[at - stride + i])
		e[9 + i] = int(right[i])
	}
	e[4] = int(pixels[at - stride - 1])
	b: [4][4]u8
	switch mode {
	case .Dc:
		sum := 4
		for i in 0 ..< 4 {
			sum += e[i] + e[5 + i]
		}
		b = u8(sum >> 3)
	case .Tm:
		for &row, y in b {
			for &c, x in row {
				c = u8(clamp(e[3 - y] + e[5 + x] - e[4], 0, 255))
			}
		}
	case .Ve:
		for &row in b {
			row = {three(&e, 5), three(&e, 6), three(&e, 7), three(&e, 8)}
		}
	case .He:
		b[0], b[1], b[2] = three(&e, 3), three(&e, 2), three(&e, 1)
		b[3] = u8((e[1] + 3 * e[0] + 2) >> 2)
	case .Ld:
		for &row, y in b {
			for &c, x in row {
				c = three(&e, 6 + x + y) if x + y < 6 else u8((e[11] + 3 * e[12] + 2) >> 2)
			}
		}
	case .Rd:
		for &row, y in b {
			for &c, x in row {
				c = three(&e, 4 - y + x)
			}
		}
	case .Vr:
		b[3][0] = three(&e, 2)
		b[2][0] = three(&e, 3)
		b[3][1], b[1][0] = three(&e, 4), three(&e, 4)
		b[2][1], b[0][0] = two(&e, 4), two(&e, 4)
		b[3][2], b[1][1] = three(&e, 5), three(&e, 5)
		b[2][2], b[0][1] = two(&e, 5), two(&e, 5)
		b[3][3], b[1][2] = three(&e, 6), three(&e, 6)
		b[2][3], b[0][2] = two(&e, 6), two(&e, 6)
		b[1][3] = three(&e, 7)
		b[0][3] = two(&e, 7)
	case .Vl:
		b[0][0] = two(&e, 5)
		b[1][0] = three(&e, 6)
		b[2][0], b[0][1] = two(&e, 6), two(&e, 6)
		b[1][1], b[3][0] = three(&e, 7), three(&e, 7)
		b[2][1], b[0][2] = two(&e, 7), two(&e, 7)
		b[3][1], b[1][2] = three(&e, 8), three(&e, 8)
		b[2][2], b[0][3] = two(&e, 8), two(&e, 8)
		b[3][2], b[1][3] = three(&e, 9), three(&e, 9)
		b[2][3] = three(&e, 10)
		b[3][3] = three(&e, 11)
	case .Hd:
		b[3][0] = two(&e, 0)
		b[3][1] = three(&e, 1)
		b[2][0], b[3][2] = two(&e, 1), two(&e, 1)
		b[2][1], b[3][3] = three(&e, 2), three(&e, 2)
		b[2][2], b[1][0] = two(&e, 2), two(&e, 2)
		b[2][3], b[1][1] = three(&e, 3), three(&e, 3)
		b[1][2], b[0][0] = two(&e, 3), two(&e, 3)
		b[1][3], b[0][1] = three(&e, 4), three(&e, 4)
		b[0][2] = three(&e, 5)
		b[0][3] = three(&e, 6)
	case .Hu:
		b = u8(e[0])
		b[0][0] = two(&e, 2)
		b[0][1] = three(&e, 2)
		b[0][2], b[1][0] = two(&e, 1), two(&e, 1)
		b[0][3], b[1][1] = three(&e, 1), three(&e, 1)
		b[1][2], b[2][0] = two(&e, 0), two(&e, 0)
		b[1][3], b[2][1] = u8((e[1] + 3 * e[0] + 2) >> 2), u8((e[1] + 3 * e[0] + 2) >> 2)
	}
	for &row, y in b {
		copy(pixels[at + y * stride:][:4], row[:])
	}
}

@(private)
vp8_block_show :: proc "contextless" (d: ^Vp8_Decoder, m: ^Vp8_Block, x, y: int) {
	p := &d.planes[0]
	at := vp8_place(p, x * 16, y * 16)
	if m.y != .Small {
		vp8_predict(p, m.y, x * 16, y * 16, 16)
		for i in 0 ..< 16 {
			vp8_cosine_add(&d.factors[i], d.ends[i], p.pixels[at + i >> 2 * 4 * p.stride + i & 3 * 4:], p.stride)
		}
	} else {
		// The last column has the same pixels above and to the right in all of its rows.
		right: [4]u8 = 127
		if y > 0 {
			right = p.pixels[at - p.stride + 15]
			if x < d.across - 1 {
				copy(right[:], p.pixels[at - p.stride + 16:][:4])
			}
		}
		for i in 0 ..< 16 {
			to := at + i >> 2 * 4 * p.stride + i & 3 * 4
			beside := right
			if i & 3 < 3 {
				copy(beside[:], p.pixels[to - p.stride + 4:][:4])
			}
			vp8_small_predict(p.pixels, to, p.stride, m.small[i], beside)
			vp8_cosine_add(&d.factors[i], d.ends[i], p.pixels[to:], p.stride)
		}
	}
	for k in 0 ..< 2 {
		uv := &d.planes[1 + k]
		vp8_predict(uv, m.uv, x * 8, y * 8, 8)
		to := vp8_place(uv, x * 8, y * 8)
		for i in 0 ..< 4 {
			which := 16 + k * 4 + i
			vp8_cosine_add(&d.factors[which], d.ends[which], uv.pixels[to + i >> 1 * 4 * uv.stride + i & 1 * 4:], uv.stride)
		}
	}
}

// -- The filter that smooths the edges of blocks (15) --

// One edge of COUNT pixels, all at the same time. `step` leads across it, and `along` to the next pixel.
@(private)
vp8_edge :: proc "contextless" ($COUNT: int, pixels: []u8, from, step, along: int, edge, inside, sharp: int, is_simple, is_large: bool) {
	Lane :: #simd[COUNT]i16
	Bytes :: #simd[COUNT]u8
	near :: #force_inline proc "contextless" (v: Lane) -> Lane {
		return intrinsics.simd_clamp(v, Lane(-128), Lane(127))
	}
	apart :: #force_inline proc "contextless" (a, b: Lane) -> Lane {
		return intrinsics.simd_abs(a - b)
	}
	shift :: #force_inline proc "contextless" (v: Lane, $BY: u16) -> Lane {
		return intrinsics.simd_shr(v, (#simd[COUNT]u16)(BY))
	}

	// Four pixels on each side: p3, p2, p1, p0, q0, q1, q2, q3
	all := pixels[from - 4 * step:][:7 * step + (COUNT - 1) * along + 1]
	bytes: [8][COUNT]u8
	if along == 1 {
		for &row, k in bytes {
			row = intrinsics.unaligned_load((^[COUNT]u8)(&all[k * step]))
		}
	} else {
		for i in 0 ..< COUNT {
			line := intrinsics.unaligned_load((^[8]u8)(&all[i * along]))
			#unroll for k in 0 ..< 8 {
				bytes[k][i] = line[k]
			}
		}
	}
	v: [8]Lane
	#unroll for k in 0 ..< 8 {
		v[k] = cast(Lane)transmute(Bytes)bytes[k]
	}
	p1, p0, q0, q1 := v[2], v[3], v[4], v[5]

	Mask :: #simd[COUNT]u16
	some := transmute(Mask)intrinsics.simd_lanes_le(apart(p0, q0) * Lane(2) + shift(apart(p1, q1), 1), Lane(i16(edge)))
	varies := Mask(max(u16))
	if !is_simple { // 15.3
		most := apart(v[0], v[1])
		for pair in ([5][2]int{{1, 2}, {2, 3}, {5, 4}, {6, 5}, {7, 6}}) {
			most = intrinsics.simd_max(most, apart(v[pair[0]], v[pair[1]]))
		}
		some &= transmute(Mask)intrinsics.simd_lanes_le(most, Lane(i16(inside)))
		varies = transmute(Mask)intrinsics.simd_lanes_gt(intrinsics.simd_max(apart(p1, p0), apart(q1, q0)), Lane(i16(sharp)))
	}
	if intrinsics.simd_reduce_or(some) == 0 {
		return
	}

	// Moves the pixels at the edge towards each other. 15.2
	outer := near(p1 - q1)
	if !is_simple && !is_large {
		outer = transmute(Lane)(transmute(Mask)outer & varies)
	}
	a := near(outer + Lane(3) * (q0 - p0))
	narrow := some
	if is_large {
		narrow &= varies
	}
	f := transmute(Lane)(transmute(Mask)shift(near(a + Lane(4)), 3) & narrow)
	v[4] -= f
	v[3] += transmute(Lane)(transmute(Mask)shift(near(a + Lane(3)), 3) & narrow)
	first, last := 3, 4
	if !is_simple && !is_large {
		more := transmute(Lane)(transmute(Mask)shift(f + Lane(1), 1) & some &~ varies)
		v[5] -= more
		v[2] += more
		first, last = 2, 5
	} else if !is_simple {
		wide := some &~ varies
		#unroll for i in 0 ..< 3 {
			by := transmute(Lane)(transmute(Mask)shift(Lane(i16(27 - 9 * i)) * a + Lane(63), 7) & wide)
			v[4 + i] -= by
			v[3 - i] += by
		}
		first, last = 1, 6
	}

	for k in first ..= last {
		bytes[k] = transmute([COUNT]u8)cast(Bytes)intrinsics.simd_clamp(v[k], Lane(0), Lane(255))
		if along == 1 {
			intrinsics.unaligned_store((^[COUNT]u8)(&all[k * step]), bytes[k])
		}
	}
	if along != 1 {
		for i in 0 ..< COUNT {
			line: [8]u8
			#unroll for k in 0 ..< 8 {
				line[k] = bytes[k][i]
			}
			intrinsics.unaligned_store((^[8]u8)(&all[i * along]), line)
		}
	}
}

// All edges, from the first block to the last, as each builds on what those before it left. 15.1
@(private)
vp8_smooth :: proc "contextless" (d: ^Vp8_Decoder, rows: int, check: Check, user_ptr: rawptr) {
	for y in 0 ..< rows {
		if check != nil {
			check(user_ptr)
		}
		for x in 0 ..< d.across {
			f := d.filters[y * d.across + x]
			if f.level == 0 {
				continue
			}
			level := int(f.level) // 15.4
			inside := level >> uint(2 if d.sharpness > 4 else 1 if d.sharpness > 0 else 0)
			if d.sharpness > 0 {
				inside = min(inside, 9 - d.sharpness)
			}
			inside = max(inside, 1)
			sharp := 2 if level >= 40 else 1 if level >= 15 else 0
			large, small := (level + 2) * 2 + inside, level * 2 + inside
			for &p, k in d.planes[:1 if d.is_simple else 3] {
				if k == 0 {
					vp8_block_smooth(16, &p, x, y, large, small, inside, sharp, d.is_simple, f.inner)
				} else {
					vp8_block_smooth(8, &p, x, y, large, small, inside, sharp, d.is_simple, f.inner)
				}
			}
		}
	}
}

@(private)
vp8_block_smooth :: proc "contextless" ($SIZE: int, p: ^Vp8_Plane, x, y, large, small, inside, sharp: int, is_simple, inner: bool) {
	at := vp8_place(p, x * SIZE, y * SIZE)
	if x > 0 {
		vp8_edge(SIZE, p.pixels, at, 1, p.stride, large, inside, sharp, is_simple, true)
	}
	for i := 4; inner && i < SIZE; i += 4 {
		vp8_edge(SIZE, p.pixels, at + i, 1, p.stride, small, inside, sharp, is_simple, false)
	}
	if y > 0 {
		vp8_edge(SIZE, p.pixels, at, p.stride, 1, large, inside, sharp, is_simple, true)
	}
	for i := 4; inner && i < SIZE; i += 4 {
		vp8_edge(SIZE, p.pixels, at + i * p.stride, p.stride, 1, small, inside, sharp, is_simple, false)
	}
}

// -- All together --

/*
What a missing row of blocks would still have changed above it: the filter reaches three samples over an edge (15.3),
which for the colors are six rows of the picture, and one more has its color from both sides (vp8_colors).
*/
@(private)
VP8_REACH :: 7

@(private)
vp8_decode :: proc "contextless" (d: ^Vp8_Decoder, p: ^Picture, data: []u8, is_cut: bool, work: []u8, check: Check, user_ptr: rawptr) -> Error {
	vp8_open(d, data, is_cut) or_return
	d.across, d.down = (p.width + 15) / 16, (p.height + 15) / 16
	if len(work) < vp8_bytes(p.width, p.height) {
		return .Too_Large
	}
	left := work
	take :: proc "contextless" (left: ^[]u8, bytes: int) -> []u8 {
		taken := left[:bytes]
		left^ = left[bytes:]
		return taken
	}
	d.filters = ([^]Vp8_Filter)(raw_data(take(&left, d.across * d.down * size_of(Vp8_Filter))))[:d.across * d.down]
	for &plane, k in d.planes {
		size := 16 if k == 0 else 8
		plane.stride = d.across * size + 2 * VP8_EDGE
		plane.pixels = take(&left, plane.stride * (d.down * size + 1))
		for &c in plane.pixels[:plane.stride] { // 12.2: outside of the picture it is 127 above, and 129 at the left
			c = 127
		}
		for y in 0 ..< d.down * size {
			plane.pixels[vp8_place(&plane, -1, y)] = 129
		}
	}
	d.above_modes = ([^]Vp8_Small)(raw_data(take(&left, d.across * 4)))[:d.across * 4]
	d.above_full = ([^][9]u8)(raw_data(take(&left, d.across * 9)))[:d.across]
	for &m in d.above_modes {
		m = .Dc
	}
	for &f in d.above_full {
		f = {}
	}

	rows := d.down
	for y in 0 ..< d.down {
		if check != nil {
			check(user_ptr)
		}
		part := &d.parts[y & (d.part_count - 1)]
		d.left_modes, d.left_full = {}, {}
		for x in 0 ..< d.across {
			m := vp8_block_read(d, x)
			any := false
			if !m.skips {
				any = vp8_rest_read(d, part, &m, x)
			} else {
				d.factors, d.ends = {}, {}
				keeps := [2]u8{d.above_full[x][8], d.left_full[8]} // of y2, if this one has none. 13.3
				d.above_full[x], d.left_full = {}, {}
				if m.y == .Small {
					d.above_full[x][8], d.left_full[8] = keeps[0], keeps[1]
				}
			}
			vp8_block_show(d, &m, x, y)
			level := d.levels[m.segment] + (d.small_more if m.y == .Small else 0)
			d.filters[y * d.across + x] = {u8(clamp(level, 0, 63)), any || m.y == .Small}
		}
		if vp8_is_over(part) || vp8_is_over(&d.head) {
			rows = y
			break
		}
	}
	vp8_smooth(d, rows, check, user_ptr)
	p.rows = p.height if rows == d.down else max(rows * 16 - VP8_REACH, 0)
	vp8_colors(d, p)
	return .None if rows == d.down else .Truncated
}

// 9.2: colors as television has them, with one of each kind for four pixels. Between those they go over smoothly.
@(private)
vp8_colors :: proc "contextless" (d: ^Vp8_Decoder, p: ^Picture) {
	COUNT :: 16
	Lane :: #simd[COUNT]i32
	last := [2]int{(p.width + 1) / 2 - 1, (p.height + 1) / 2 - 1}
	for y in 0 ..< p.rows {
		light := d.planes[0].pixels[vp8_place(&d.planes[0], 0, y):][:p.width]
		near := y / 2
		far := clamp(near + (1 if y & 1 == 1 else -1), 0, last.y)
		rows: [2][2][]u8
		for &row, k in rows {
			plane := &d.planes[1 + k]
			row = {plane.pixels[vp8_place(plane, 0, near):][:last.x + 1], plane.pixels[vp8_place(plane, 0, far):][:last.x + 1]}
		}
		out := p.pixels[y * p.width * 3:][:p.width * 3]
		for x := 0; x < p.width; x += COUNT {
			// Each kind three parts of the near row and one of the far one, from the column before to the one behind
			sums: [2][COUNT / 2 + 2]i32
			for &sum, k in sums {
				from := x / 2 - 1
				near, far := raw_data(rows[k][0]), raw_data(rows[k][1])
				if from >= 0 && from + len(sum) <= last.x + 1 {
					for &s, i in sum {
						s = 3 * i32(near[from + i]) + i32(far[from + i])
					}
				} else {
					for &s, i in sum {
						at := clamp(from + i, 0, last.x)
						s = 3 * i32(near[at]) + i32(far[at])
					}
				}
			}
			colors: [2][COUNT]i32
			for &color, k in colors {
				for i in 0 ..< COUNT / 2 {
					middle := 3 * sums[k][i + 1] + 8 - 128 << 4
					color[i * 2] = (middle + sums[k][i]) >> 4
					color[i * 2 + 1] = (middle + sums[k][i + 2]) >> 4
				}
			}
			count := min(COUNT, p.width - x)
			levels: [COUNT]u8
			copy(levels[:], light[x:][:count])
			u, v := transmute(Lane)colors[0], transmute(Lane)colors[1]
			c := (cast(Lane)transmute(#simd[COUNT]u8)levels - Lane(16)) * Lane(76309) + Lane(32768) // 255/219, and the others of BT.601, in 1/65536
			byte :: #force_inline proc "contextless" (v: Lane) -> [COUNT]u8 {
				return transmute([COUNT]u8)cast(#simd[COUNT]u8)intrinsics.simd_clamp(intrinsics.simd_shr(v, (#simd[COUNT]u32)(16)), Lane(0), Lane(255))
			}
			red, green, blue := byte(c + Lane(104597) * v), byte(c - Lane(25675) * u - Lane(53279) * v), byte(c + Lane(132201) * u)
			to := out[x * 3:][:count * 3]
			for i in 0 ..< count {
				to[i * 3], to[i * 3 + 1], to[i * 3 + 2] = red[i], green[i], blue[i]
			}
		}
	}
}
