#+vet !unused-procedures
package flac

// From 16-bit stereo to a file, for programs that make sound. Of all that the format can do this takes what is cheap and still
// saves a lot: the five fixed predictors, and how alike both sides are. The caller owns the memory and writes what it gets.

WRITE_BLOCK      :: 4096 // our choice: samples of each side in a frame. Only the last may have fewer
WRITE_BYTES_MOST :: 2 * (WRITE_BLOCK * 17 / 8 + 8) + 32 // of a frame, if nothing can be saved
WRITE_HEAD_BYTES :: 42 // "fLaC", the header of a block, and that block. [spec:rfc-9639#8.1] and [spec:rfc-9639#8.2]

@(private="file")
PARTS_MOST :: 32 // our choice, a power of 2: each with a Rice parameter of its own

@(private="file")
Way :: enum { // each needs one of the others and one more
	Left,
	Right,
	Middle,
	Side, // has a bit more
}

@(private="file")
Plan :: struct {
	kind:  enum {
		Constant,
		Verbatim,
		Fixed,
	},
	order:      int, // of the predictor
	part_order: int, // there are 1 << that parts
	rice:       [PARTS_MOST]u8,
	bits:       int, // it takes, or fewer
}

Encoder :: struct {
	rate:   int, // set this first
	total:  u64, // samples of each side that are written
	number: u32, // of the next frame
	least, most: int, // bytes of a frame
	samples: [Way][WRITE_BLOCK]i32,
	folded:  [Way][WRITE_BLOCK]u32, // what the predictor leaves
}

@(private="file")
Output :: struct {
	into: []u8,
	at:   int,
	word: u64,
	bits: uint, // of it that are not in `into` yet, below 8
}

// Up to 32 bits
@(private="file")
put :: #force_inline proc "contextless" (o: ^Output, value: u64, count: uint) {
	o.word = o.word << count | value & (1 << count - 1)
	o.bits += count
	for o.bits >= 8 {
		o.bits -= 8
		o.into[o.at] = u8(o.word >> o.bits)
		o.at += 1
	}
}

// What the file begins with. Write it again at the end, as it says how long all is.
head_write :: proc "contextless" (e: ^Encoder, into: ^[WRITE_HEAD_BYTES]u8) {
	into^ = {}
	copy(into[:], "fLaC")
	o := Output{into = into[:], at = 4}
	put(&o, 0x80, 8) // the last block, and it is the streaminfo
	put(&o, WRITE_HEAD_BYTES - 8, 24)
	put(&o, WRITE_BLOCK, 16)
	put(&o, WRITE_BLOCK, 16)
	put(&o, u64(e.least), 24)
	put(&o, u64(e.most), 24)
	put(&o, u64(e.rate), 20)
	put(&o, 2 - 1, 3)
	put(&o, 16 - 1, 5)
	put(&o, e.total >> 32, 4)
	put(&o, e.total, 32)
	// The sum behind it stays 0: it is not known.
}

// The next frame, of WRITE_BLOCK samples or, if it is the last, fewer. `into` needs room for WRITE_BYTES_MOST.
frame_write :: proc "contextless" (e: ^Encoder, frames: [][2]i16, into: []u8) -> (bytes: int) {
	count := min(len(frames), WRITE_BLOCK)
	if count == 0 || len(into) < WRITE_BYTES_MOST {
		return 0
	}
	if g_crc_8[1] == 0 {
		crc_begin()
	}
	for f, i in frames[:count] {
		left, right := i32(f.x), i32(f.y)
		e.samples[.Left][i], e.samples[.Right][i] = left, right
		e.samples[.Middle][i], e.samples[.Side][i] = (left + right) >> 1, left - right
	}
	plans: [Way]Plan
	for way in Way {
		plans[way] = plan_make(e.samples[way][:count], e.folded[way][:count], 17 if way == .Side else 16)
	}
	// As they stand in the channels bits. [spec:rfc-9639#9.1.3]
	Pair :: struct {
		code: u64,
		ways: [2]Way,
	}
	pairs := [4]Pair{{1, {.Left, .Right}}, {8, {.Left, .Side}}, {9, {.Side, .Right}}, {10, {.Middle, .Side}}}
	best := pairs[0]
	for pair in pairs[1:] {
		if plans[pair.ways[0]].bits + plans[pair.ways[1]].bits < plans[best.ways[0]].bits + plans[best.ways[1]].bits {
			best = pair
		}
	}

	o := Output{into = into}
	put(&o, 0xFFF8, 16) // all blocks have the same size
	put(&o, 12 if count == WRITE_BLOCK else 7, 4)
	put(&o, 0, 4) // the rate is the one at the start
	put(&o, best.code, 4)
	put(&o, 4, 3) // 16 bits
	put(&o, 0, 1)
	number_put(&o, e.number)
	if count != WRITE_BLOCK {
		put(&o, u64(count - 1), 16)
	}
	crc_8 := u8(0)
	for byte in into[:o.at] {
		crc_8 = g_crc_8[crc_8 ~ byte]
	}
	put(&o, u64(crc_8), 8)
	for way in best.ways {
		subframe_write(&o, &plans[way], e.samples[way][:count], e.folded[way][:count], 17 if way == .Side else 16)
	}
	put(&o, 0, (8 - o.bits) % 8)
	crc_16 := u16(0)
	for byte in into[:o.at] {
		crc_16 = crc_16 << 8 ~ g_crc_16[0][u8(crc_16 >> 8) ~ byte]
	}
	put(&o, u64(crc_16), 16)

	e.number += 1
	e.total += u64(count)
	e.least = o.at if e.least == 0 else min(e.least, o.at)
	e.most = max(e.most, o.at)
	return o.at
}

// As UTF-8 writes a character, but with up to 31 bits. [spec:rfc-9639#9.1.5]
@(private="file")
number_put :: proc "contextless" (o: ^Output, number: u32) {
	if number < 0x80 {
		put(o, u64(number), 8)
		return
	}
	more := uint(1) // bytes, with 6 bits each. The first one has as many ones as there are bytes, a zero, and the rest
	for more < 5 && number >> (6 * more + 6 - more) != 0 {
		more += 1
	}
	put(o, u64(0xFF00 >> (more + 1)) & 0xFF | u64(number >> (6 * more)), 8)
	for i := more; i > 0; i -= 1 {
		put(o, 0x80 | u64(number >> (6 * (i - 1)) & 0x3F), 8)
	}
}

// How to write these with the fewest bits. [spec:rfc-9639#9.2.5] and [spec:rfc-9639#9.2.7]
@(private="file")
plan_make :: proc "contextless" (samples: []i32, folded: []u32, depth: int) -> (p: Plan) {
	p = {kind = .Verbatim, bits = 8 + len(samples) * depth}
	is_constant := true
	sums: [5]u64
	a, b, c, d: i32 // the last sample, how much that had changed, and so on
	for x, i in samples {
		is_constant &&= x == samples[0]
		e1 := x - a
		e2 := e1 - b
		e3 := e2 - c
		e4 := e3 - d
		a, b, c, d = x, e1, e2, e3
		if i >= 4 {
			sums[0] += u64(abs(x))
			sums[1] += u64(abs(e1))
			sums[2] += u64(abs(e2))
			sums[3] += u64(abs(e3))
			sums[4] += u64(abs(e4))
		}
	}
	if is_constant {
		return {kind = .Constant, bits = 8 + depth}
	}
	order := 0
	if len(samples) > 4 {
		for sum, i in sums {
			order = i if sum < sums[order] else order
		}
	}
	for i in order ..< len(samples) {
		left: i32
		switch order {
		case 0: left = samples[i]
		case 1: left = samples[i] - samples[i - 1]
		case 2: left = samples[i] - 2 * samples[i - 1] + samples[i - 2]
		case 3: left = samples[i] - 3 * (samples[i - 1] - samples[i - 2]) - samples[i - 3]
		case 4: left = samples[i] - 4 * (samples[i - 1] + samples[i - 3]) + 6 * samples[i - 2] + samples[i - 4]
		}
		folded[i] = u32(left << 1 ~ left >> 31)
	}

	// The parts as small as they can be, and then two of them together again and again
	part_order := 0
	for 2 << uint(part_order) <= PARTS_MOST && len(samples) % (2 << uint(part_order)) == 0 && len(samples) >> uint(part_order + 1) > order {
		part_order += 1
	}
	parts: [PARTS_MOST]u64
	size := len(samples) >> uint(part_order)
	for i in order ..< len(samples) {
		parts[i / size] += u64(folded[i])
	}
	for ; part_order >= 0; part_order -= 1 {
		now := Plan{kind = .Fixed, order = order, part_order = part_order, bits = 8 + order * depth + 2 + 4}
		for part in 0 ..< 1 << uint(part_order) {
			count := len(samples) >> uint(part_order) - (order if part == 0 else 0)
			rice, bits := 0, max(int)
			for k in 0 ..= 14 {
				all := count * (k + 1) + int(parts[part] >> uint(k)) // or a little less
				if all >= bits {
					break
				}
				rice, bits = k, all
			}
			now.rice[part] = u8(rice)
			now.bits += 4 + bits
		}
		if now.bits < p.bits {
			p = now
		}
		for part in 0 ..< PARTS_MOST / 2 {
			parts[part] = parts[2 * part] + parts[2 * part + 1]
		}
	}
	return
}

// [spec:rfc-9639#9.2.1] and [spec:rfc-9639#9.2.3] to [spec:rfc-9639#9.2.5]
@(private="file")
subframe_write :: proc "contextless" (o: ^Output, p: ^Plan, samples: []i32, folded: []u32, depth: uint) {
	switch p.kind {
	case .Constant:
		put(o, 0, 8)
		put(o, u64(samples[0]), depth)
		return
	case .Verbatim:
		put(o, 1 << 1, 8)
		for x in samples {
			put(o, u64(x), depth)
		}
		return
	case .Fixed:
	}
	put(o, u64(8 + p.order) << 1, 8)
	for x in samples[:p.order] {
		put(o, u64(x), depth)
	}
	put(o, 0, 2) // parameters of 4 bits
	put(o, u64(p.part_order), 4)
	size := len(samples) >> uint(p.part_order)
	for part in 0 ..< 1 << uint(p.part_order) {
		rice := uint(p.rice[part])
		put(o, u64(rice), 4)
		for x in folded[max(part * size, p.order):(part + 1) * size] { // [spec:rfc-9639#9.2.7.2]
			high := x >> rice
			for ; high >= 32; high -= 32 {
				put(o, 0, 32)
			}
			put(o, 0, uint(high))
			put(o, 1 << rice | u64(x) & (1 << rice - 1), rice + 1)
		}
	}
}
