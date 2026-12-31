package mp3

import "base:intrinsics"

/*
From the bits of a frame to frequencies. A frame has two granules (one in MPEG-2 and 2.5), and each of these has 576 lines
for each channel: whole numbers in a Huffman code, times a factor for each band of them. The bits may begin in the frames
before, in what these had to spare. RFC 5219, 3
*/
// [spec:rfc-5219#3]

@(private)
LINES :: 576
@(private)
RESERVOIR :: 511 // bytes: as far as a frame can reach back
@(private)
FACTORS_MOST :: 39 // three windows in each of 13 bands

@(private)
Block :: enum u8 { // how the lines become samples
	Long,
	Start, // a long one in front of short ones
	Short, // three with a third of the lines each
	Stop, // a long one behind them
}

@(private)
Granule :: struct {
	bits:       int, // of factors and lines together
	pairs:      int, // of lines that can be larger than 1
	gain:       int,
	compress:   int, // which sizes the factors have
	block:      Block,
	mixed:      bool, // the lowest two of the 32 subbands are long all the same
	tables:     [3]int,
	ends:       [3]int, // of the lines that each table is for
	quieter:    [3]int, // each window of a short block
	raised:     bool, // the upper bands by a fixed table
	coarse:     bool, // factors count twice
	table_four: int,
	invalid:    bool,
	reused:     int, // a bit for each group of factors that are those of the granule before
	// What comes of it
	long_bands: int, // so many are long ones. If there are more, three windows each follow
	band_count: int,
	widths:     [FACTORS_MOST]u8,
	places:     [FACTORS_MOST]i8, // of a band between left and right, or -1
	used:       int, // the lines from there on are 0
}

@(private)
side_read :: proc "contextless" (d: ^Decoder, h: ^Header, bytes: []u8, granules: ^[2][2]Granule) -> (back: int) {
	b := Bits{bytes = bytes[h.side:h.contents]}
	reused: [2]int
	if d.low {
		back = bits_take(&b, 8)
		bits_take(&b, h.channels) // private
	} else {
		back = bits_take(&b, 9)
		bits_take(&b, 5 if h.channels == 1 else 3)
		for channel in 0 ..< h.channels {
			reused[channel] = bits_take(&b, 4)
		}
	}
	for number in 0 ..< (1 if d.low else 2) {
		for channel in 0 ..< h.channels {
			g := &granules[number][channel]
			g^ = {}
			g.bits = bits_take(&b, 12)
			g.pairs = bits_take(&b, 9)
			g.gain = bits_take(&b, 8)
			g.compress = bits_take(&b, 9 if d.low else 4)
			g.invalid = 2 * g.pairs > LINES
			g.reused = reused[channel] if number == 1 else 0
			if bits_take(&b, 1) != 0 {
				g.block = Block(bits_take(&b, 2))
				g.mixed = bits_take(&b, 1) != 0
				g.invalid |= g.block == .Long // this is for the others
				g.tables[0] = bits_take(&b, 5)
				g.tables[1] = bits_take(&b, 5)
				for &q in g.quieter {
					q = bits_take(&b, 3)
				}
				g.ends = {LINES, LINES, LINES}
				g.ends[0] = region_end(d, 8) if g.block != .Short else 72 if d.bands == BANDS_8000 else 36
			} else {
				for &t in g.tables {
					t = bits_take(&b, 5)
				}
				first := bits_take(&b, 4) + 1
				second := bits_take(&b, 3) + 1
				g.ends = {region_end(d, first), region_end(d, first + second), LINES}
			}
			g.raised = bits_take(&b, 1) != 0 if !d.low else false
			g.coarse = bits_take(&b, 1) != 0
			g.table_four = bits_take(&b, 1)
			bands_set(d, g)
		}
	}
	return
}

@(private)
region_end :: proc "contextless" (d: ^Decoder, bands: int) -> (line: int) {
	for width in BANDS_LONG[d.bands][:min(bands, 22)] {
		line += int(width)
	}
	return
}

@(private)
bands_set :: proc "contextless" (d: ^Decoder, g: ^Granule) {
	long, short := &BANDS_LONG[d.bands], &BANDS_SHORT[d.bands]
	if g.block != .Short {
		copy(g.widths[:], long[:])
		g.long_bands, g.band_count = 22, 22
		return
	}
	from := 0
	if g.mixed { // as many long ones as are as wide as the first three short ones
		g.long_bands, from = 6 if d.low else 8, 3
		copy(g.widths[:], long[:g.long_bands])
	}
	g.band_count = g.long_bands
	for width in short[from:] {
		for _ in 0 ..< 3 {
			g.widths[g.band_count] = width
			g.band_count += 1
		}
	}
}

// Without sound it only keeps what later frames can need.
@(private)
frame_decode :: proc "contextless" (d: ^Decoder, h: Header, place: u64, sound: bool) {
	h := h
	bytes := input_look(&d.input, place, h.size)
	if len(bytes) < h.size { // it cannot be read any more
		d.main_count = 0
		if sound {
			for &sample in d.samples {
				sample = 0
			}
		}
		return
	}
	granules := &d.granules
	back := side_read(d, &h, bytes, granules)
	count := d.main_count + copy(d.main[d.main_count:], bytes[h.contents:])
	if sound {
		at := (d.main_count - back) * 8
		for number in 0 ..< (1 if d.low else 2) {
			for channel in 0 ..< h.channels {
				g := &granules[number][channel]
				intrinsics.mem_zero(&d.lines[channel], size_of(d.lines[channel]))
				if !g.invalid && at >= 0 && at + g.bits <= count * 8 {
					granule_read(d, g, channel, at, h.intensity && channel == 1)
				}
				at += g.bits // if some of it is not there, it is silent
			}
			if h.channels == 2 {
				stereo_undo(d, &h, &granules[number][0], &granules[number][1])
			}
			for channel in 0 ..< h.channels {
				granule_synthesize(d, channel, &granules[number][channel], number * LINES)
			}
		}
		channels_fit(d, h.channels)
	}
	kept := min(count, RESERVOIR)
	copy(d.main[:], d.main[count - kept:count])
	d.main_count = kept
}

// A file can change between one and two channels, but what comes out has as many as the first frame.
@(private)
channels_fit :: proc "contextless" (d: ^Decoder, have: int) {
	if have == d.channels {
		return
	}
	left, right := channel_samples(d, 0), channel_samples(d, 1)
	if have == 1 {
		copy(right, left)
		return
	}
	for &sample, i in left {
		sample = (sample + right[i]) / 2
	}
}

@(private)
granule_read :: proc "contextless" (d: ^Decoder, g: ^Granule, channel, at: int, placed: bool) {
	b := Bits{bytes = d.main[:], at = at}
	limit := at + g.bits
	factors_read(d, g, &b, channel, placed)
	if b.at > limit {
		return
	}
	factors := &d.factors[channel]
	gains: [FACTORS_MOST + 1]f32
	shift := uint(2 if g.coarse else 1)
	for band in 0 ..< g.band_count {
		factor := int(factors[band])
		quieter := 0
		if band >= g.long_bands {
			quieter = 8 * g.quieter[(band - g.long_bands) % 3]
		} else if g.raised && g.block != .Short && band >= 11 && band < 21 {
			factor += int(RAISED[band - 11])
		}
		gains[band] = g_gains[g.gain - 210 - quieter - factor << shift + GAIN_ZERO]
	}
	lines_read(d, g, &d.lines[channel], &gains, b.at, limit)
}

/*
The factors of all bands but the last. In MPEG-1 they come in two sizes, and the second granule can reuse those of the
first. In MPEG-2 there are four groups with a size each, and the right channel of intensity stereo has its own: its factors
are places there, and the highest that has room in the bits means none.
*/
@(private)
factors_read :: proc "contextless" (d: ^Decoder, g: ^Granule, b: ^Bits, channel: int, placed: bool) {
	kind := 0 if g.block != .Short else 1 if g.mixed else 2
	sizes: [4]int
	groups: [4]u8
	if !d.low {
		both := SIZES_HIGH[g.compress]
		sizes = {int(both[0]), int(both[0]), int(both[1]), int(both[1])}
		groups = GROUPS_HIGH[kind]
	} else {
		n := g.compress
		row: int
		switch {
		case placed:
			n >>= 1
			switch {
			case n < 180: sizes, row = {n / 36, n % 36 / 6, n % 6, 0}, 3
			case n < 244:
				n -= 180
				sizes, row = {n >> 4, n >> 2 & 3, n & 3, 0}, 4
			case:
				n -= 244
				sizes, row = {n / 3, n % 3, 0, 0}, 5
			}
		case n < 400: sizes, row = {n >> 4 / 5, n >> 4 % 5, n >> 2 & 3, n & 3}, 0
		case n < 500:
			n -= 400
			sizes, row = {n >> 2 / 5, n >> 2 % 5, n & 3, 0}, 1
		case:
			n -= 500
			sizes, row = {n / 3, n % 3, 0, 0}, 2
			g.raised = true
		}
		groups = GROUPS_LOW[row][kind]
	}
	factors := &d.factors[channel]
	band := 0
	for size, group in sizes {
		count := int(groups[group])
		if g.reused >> uint(3 - group) & 1 != 0 && g.block != .Short {
			for i in band ..< band + count {
				g.places[i] = place_of(int(factors[i]), 7)
			}
			band += count
			continue
		}
		none := 1 << uint(size) - 1 if d.low else 7
		for _ in 0 ..< count {
			factors[band] = u8(bits_take(b, size))
			g.places[band] = place_of(int(factors[band]), none if size > 0 || !d.low else max(int))
			band += 1
		}
	}
	// The last band has no factor, and stands where the one below it does.
	windows := 1 if g.block != .Short else 3
	for ; band < g.band_count; band += 1 {
		factors[band] = 0
		g.places[band] = g.places[band - windows]
	}
}

@(private)
place_of :: proc "contextless" (factor, none: int) -> i8 {
	return -1 if factor >= none else i8(factor)
}

@(private)
bits_peek :: #force_inline proc "contextless" (d: ^Decoder, at: int) -> u64 { // 57 of them count
	return u64(intrinsics.unaligned_load((^u64be)(&d.main[at / 8]))) << uint(at % 8)
}

/*
Pairs of lines, and above them groups of four that are at most 1. No code is longer than 19 bits, and with all that can
follow it a pair has 45, so one look at the bits is enough for each. A pair that the granule has too few bits for is the
last, and a group of four is left out.
*/
@(private)
lines_read :: proc "contextless" (d: ^Decoder, g: ^Granule, lines: ^[LINES]f32, gains: ^[FACTORS_MOST + 1]f32, at, limit: int) {
	at := at
	line, band := 0, 0
	band_end := int(g.widths[0])
	gain := gains[0]
	large := 2 * g.pairs
	reading: for table, region in g.tables {
		end := min(g.ends[region], large)
		book := g_books[table]
		if book.first < 0 { // one of the two that do not exist, or that of all zeroes
			line = max(line, end)
			continue
		}
		extra := uint(book.extra)
		for line < end {
			for line >= band_end {
				band += 1
				band_end += int(g.widths[band])
				gain = gains[band]
			}
			if at >= limit {
				break reading
			}
			word := bits_peek(d, at)
			e := g_codes[book.first + int(word >> (64 - CODE_BITS))]
			if e.more > 0 {
				e = g_codes[int(e.value) + int(word << CODE_BITS >> (64 - uint(e.more)))]
			}
			word <<= uint(e.bits)
			used := int(e.bits)
			if e.value != 0 {
				x, y := int(e.value >> 4), int(e.value & 15)
				if x == 15 && extra > 0 {
					x += int(word >> (64 - extra))
					word <<= extra
					used += int(extra)
				}
				if x > 0 {
					lines[line] = transmute(f32)(transmute(u32)(g_powers[x] * gain) | u32(word >> 63) << 31)
					word <<= 1
					used += 1
				}
				if y == 15 && extra > 0 {
					y += int(word >> (64 - extra))
					word <<= extra
					used += int(extra)
				}
				if y > 0 {
					lines[line + 1] = transmute(f32)(transmute(u32)(g_powers[y] * gain) | u32(word >> 63) << 31)
					used += 1
				}
			}
			at += used
			if at > limit {
				line += 2
				break reading
			}
			line += 2
		}
	}
	g.used = line
	if line < large { // it was damaged
		return
	}
	book := g_books[TABLE_FOUR + g.table_four]
	for line <= LINES - 4 && at < limit {
		word := bits_peek(d, at)
		e := g_codes[book.first + int(word >> (64 - CODE_BITS))]
		word <<= uint(e.bits)
		used := int(e.bits) + int(intrinsics.count_ones(e.value))
		if at + used > limit {
			break
		}
		at += used
		for i in 0 ..< 4 {
			for line + i >= band_end {
				band += 1
				band_end += int(g.widths[band])
				gain = gains[band]
			}
			if e.value >> uint(3 - i) & 1 != 0 {
				lines[line + i] = -gain if word >> 63 != 0 else gain
				word <<= 1
			}
		}
		line += 4
	}
	g.used = line
}

HALF_ROOT :: 0.70710678118654752440

// Makes left and right of what a frame with joint stereo has.
@(private)
stereo_undo :: proc "contextless" (d: ^Decoder, h: ^Header, first, second: ^Granule) {
	left, right := &d.lines[0], &d.lines[1]
	if !h.intensity {
		if h.middle {
			used := max(first.used, second.used)
			middle_undo(left[:used], right[:used])
			first.used, second.used = used, used
		}
		return
	}
	// From the top down, as long as the right channel is silent, each band is one channel and a place. Short windows are
	// looked at one by one, and long ones below them count only if all three were silent.
	g := second
	heard: [3]bool
	end := LINES
	for band := g.band_count - 1; band >= 0; band -= 1 {
		from := end - int(g.widths[band])
		window := (band - g.long_bands) % 3 if band >= g.long_bands else 0
		if band == g.long_bands - 1 {
			heard[0] |= heard[1] | heard[2]
		}
		if !heard[window] {
			for x in right[from:end] {
				if x != 0 {
					heard[window] = true
					break
				}
			}
		}
		place := int(g.places[band])
		if !heard[window] && place >= 0 {
			a, b := place_gains(d, place, second.compress & 1)
			for i in from ..< end {
				x := left[i]
				left[i], right[i] = x * a, x * b
			}
		} else if h.middle {
			middle_undo(left[from:end], right[from:end])
		}
		end = from
	}
	first.used, second.used = LINES, LINES
}

@(private)
middle_undo :: proc "contextless" (left, right: []f32) {
	for &x, i in left {
		m, s := x * HALF_ROOT, right[i] * HALF_ROOT
		x, right[i] = m + s, m - s
	}
}

// MPEG-1 has seven places from the right to the left. MPEG-2 makes one side quieter by steps of 3 or 1.5 dB.
@(private)
place_gains :: proc "contextless" (d: ^Decoder, place, wide: int) -> (left, right: f32) {
	if !d.low {
		sides := &g_places[min(place, 6)]
		return sides[0], sides[1]
	}
	quieter := g_gains[GAIN_ZERO - (place + 1) / 2 << uint(wide)]
	return quieter if place % 2 != 0 else 1, 1 if place % 2 != 0 else quieter
}