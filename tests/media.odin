package tests

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:testing"
import "lib:flac"
import "lib:mkv"
import "lib:wave"

@(private = "file")
file_read :: proc "contextless" (file: rawptr, offset: u64, into: []u8) -> int {
	bytes := (^[]u8)(file)^
	return copy(into, bytes[min(offset, u64(len(bytes))):])
}

// -- FLAC. An encoder that takes every way there is, and not the best one --

@(private = "file")
Bits :: struct {
	bytes: [dynamic]u8,
	count: uint, // of bits
}

@(private = "file")
put_bits :: proc(b: ^Bits, count: uint, value: i64) {
	for i := int(count) - 1; i >= 0; i -= 1 {
		if b.count % 8 == 0 {
			append(&b.bytes, 0)
		}
		b.bytes[b.count / 8] |= u8(value >> uint(i) & 1) << (7 - b.count % 8)
		b.count += 1
	}
}

// The sum of RFC 9639, 9.1.8 or 9.3, bit by bit
@(private = "file")
crc_of :: proc(bytes: []u8, width: uint, polynomial: int) -> (crc: int) {
	for b in bytes {
		crc ~= int(b) << (width - 8)
		for _ in 0 ..< 8 {
			crc = (crc << 1 ~ (polynomial if crc >> (width - 1) & 1 != 0 else 0)) & (1 << width - 1)
		}
	}
	return
}

@(private = "file")
Sound :: struct {
	rate, channels, depth: int,
	block_most:            int,
	varies:                bool, // the size of its blocks
	samples:               [][]i64, // of each channel
	blocks:                [][2]int, // where each begins, and how long it is
	places:                []int, // of the frames in the file
	file:                  []u8,
}

@(private = "file")
residual_put :: proc(b: ^Bits, d: ^Dice, residual: []i64, size, order: int) {
	parts := uint(roll(d, 4))
	for size % (1 << parts) != 0 || size >> parts < order || size >> parts == 0 {
		parts -= 1
	}
	wide := roll(d, 2)
	put_bits(b, 2, i64(wide))
	put_bits(b, 4, i64(parts))
	at := 0
	for part in 0 ..< 1 << parts {
		count := size >> parts - (order if part == 0 else 0)
		most := i64(0)
		for r in residual[at:][:count] {
			most = max(most, abs(r))
		}
		bits := uint(0) // of the largest, with its sign
		for most >> bits != 0 {
			bits += 1
		}
		escape := 15 if wide == 0 else 31
		// Close to the best for noise, and at times more bits than it needs
		k := min(max(int(bits) - 2 + roll(d, 3), 0), escape - 1)
		if roll(d, 4) == 0 && bits < 31 || int(bits) - k > 12 {
			put_bits(b, uint(4 + wide), i64(escape))
			put_bits(b, 5, i64(bits + 1) if bits > 0 else 0)
			for r in residual[at:][:count] {
				put_bits(b, bits + 1 if bits > 0 else 0, r)
			}
		} else {
			put_bits(b, uint(4 + wide), i64(k))
			for r in residual[at:][:count] {
				folded := r << 1 ~ r >> 63
				put_bits(b, uint(folded >> uint(k)), 0)
				put_bits(b, 1, 1)
				put_bits(b, uint(k), folded)
			}
		}
		at += count
	}
}

// RFC 9639, 9.2
@(private = "file")
subframe_put :: proc(b: ^Bits, d: ^Dice, samples: []i64, depth: int) {
	wasted, all := uint(0), i64(0)
	for s in samples {
		all |= s
	}
	for all != 0 && all >> wasted & 1 == 0 {
		wasted += 1
	}
	if int(wasted) >= depth || roll(d, 3) == 0 {
		wasted = 0
	}
	s := slice.clone(samples, context.temp_allocator)
	for &v in s {
		v >>= wasted
	}
	depth := uint(depth) - wasted
	head :: proc(b: ^Bits, type: int, wasted: uint) {
		put_bits(b, 7, i64(type))
		put_bits(b, 1, 1 if wasted > 0 else 0)
		if wasted > 0 {
			put_bits(b, wasted, 1)
		}
	}
	is_same := true
	for v in s {
		is_same &&= v == s[0]
	}
	kind := roll(d, 8)
	fixed := [5][4]i64{{}, {1, 0, 0, 0}, {2, -1, 0, 0}, {3, -3, 1, 0}, {4, -6, 4, -1}}
	order, precision, shift := 0, uint(0), uint(0)
	factors: [32]i64
	switch {
	case is_same && kind != 0:
		head(b, 0, wasted)
		put_bits(b, depth, s[0])
		return
	case kind == 1 || depth > 31: // the difference of two could need more than 32 bits
		head(b, 1, wasted)
		for v in s {
			put_bits(b, depth, v)
		}
		return
	case kind < 5:
		order = min(roll(d, 5 if depth < 28 else 2), len(s))
		copy(factors[:], fixed[order][:])
	case: // 9.2.6: the first order of the fixed ones, and a little of older ones
		order = min(1 + roll(d, 32), len(s))
		precision, shift = uint(5 + roll(d, 11)), uint(roll(d, 15))
		shift = min(shift, precision - 2)
		factors[0] = 1 << shift
		for &factor in factors[1:order] {
			factor = i64(roll(d, 3)) - 1
		}
	}
	head(b, 8 + order if precision == 0 else 31 + order, wasted)
	for v in s[:order] {
		put_bits(b, depth, v)
	}
	if precision > 0 {
		put_bits(b, 4, i64(precision) - 1)
		put_bits(b, 5, i64(shift))
		for factor in factors[:order] {
			put_bits(b, precision, factor)
		}
	}
	residual := make([]i64, len(s) - order, context.temp_allocator)
	for &r, i in residual {
		sum := i64(0)
		for factor, j in factors[:order] {
			sum += factor * s[order + i - 1 - j]
		}
		r = s[order + i] - sum >> shift
	}
	residual_put(b, d, residual, len(s), order)
}

// RFC 9639, 9
@(private = "file")
frame_put :: proc(file: ^[dynamic]u8, d: ^Dice, s: ^Sound, number, from, size: int) {
	b := Bits{bytes = make([dynamic]u8, context.temp_allocator)}
	put_bits(&b, 15, 0x7FFC)
	put_bits(&b, 1, 1 if s.varies else 0)
	size_code := 6 if size <= 256 else 7
	if roll(d, 4) != 0 {
		for known, i in ([16]int{1 = 192, 2 = 576, 3 = 1152, 4 = 2304, 5 = 4608, 8 = 256, 9 = 512, 10 = 1024, 11 = 2048, 12 = 4096}) {
			size_code = i if known == size else size_code
		}
	}
	rate_code := 0
	for known, i in ([12]int{0, 88200, 176400, 192000, 8000, 16000, 22050, 24000, 32000, 44100, 48000, 96000}) {
		rate_code = i if known == s.rate else rate_code
	}
	if rate_code == 0 && roll(d, 2) == 0 {
		rate_code = 12 if s.rate % 1000 == 0 && s.rate < 256000 else 13 if s.rate < 65536 else 14 if s.rate % 10 == 0 && s.rate < 655360 else 0
	}
	put_bits(&b, 4, i64(size_code))
	put_bits(&b, 4, i64(rate_code))
	pairing := roll(d, 4) if s.channels == 2 else 0
	put_bits(&b, 4, i64(7 + pairing if pairing > 0 else s.channels - 1))
	depth_code := 0
	for known, i in ([8]int{0, 8, 12, -1, 16, 20, 24, 32}) {
		depth_code = i if known == s.depth && roll(d, 4) != 0 else depth_code
	}
	put_bits(&b, 4, i64(depth_code) << 1)
	value := from if s.varies else number
	if value < 128 { // 9.1.5
		put_bits(&b, 8, i64(value))
	} else {
		more := uint(1)
		for value >> (6 * more + 6 - more) != 0 {
			more += 1
		}
		put_bits(&b, 8, i64(0xFF00 >> (more + 1) & 0xFF) | i64(value >> (6 * more)))
		for i := int(more) - 1; i >= 0; i -= 1 {
			put_bits(&b, 8, i64(0x80 | value >> uint(6 * i) & 0x3F))
		}
	}
	switch size_code {
	case 6: put_bits(&b, 8, i64(size) - 1)
	case 7: put_bits(&b, 16, i64(size) - 1)
	}
	switch rate_code {
	case 12: put_bits(&b, 8, i64(s.rate) / 1000)
	case 13: put_bits(&b, 16, i64(s.rate))
	case 14: put_bits(&b, 16, i64(s.rate) / 10)
	}
	put_bits(&b, 8, i64(crc_of(b.bytes[:], 8, 0x07)))
	if pairing == 0 {
		for channel in s.samples {
			subframe_put(&b, d, channel[from:][:size], s.depth)
		}
	} else { // 4.2
		left, right := s.samples[0][from:][:size], s.samples[1][from:][:size]
		middle, side := make([]i64, size, context.temp_allocator), make([]i64, size, context.temp_allocator)
		for l, i in left {
			middle[i], side[i] = (l + right[i]) >> 1, l - right[i]
		}
		switch pairing {
		case 1:
			subframe_put(&b, d, left, s.depth)
			subframe_put(&b, d, side, s.depth + 1)
		case 2:
			subframe_put(&b, d, side, s.depth + 1)
			subframe_put(&b, d, right, s.depth)
		case 3:
			subframe_put(&b, d, middle, s.depth)
			subframe_put(&b, d, side, s.depth + 1)
		}
	}
	put_bits(&b, -b.count % 8, 0)
	put_bits(&b, 16, i64(crc_of(b.bytes[:], 16, 0x8005)))
	append(file, ..b.bytes[:])
}

@(private = "file")
sound_make :: proc(d: ^Dice, rate, channels, depth, block, blocks: int, varies: bool) -> (s: Sound) {
	s = {rate = rate, channels = channels, depth = depth, block_most = block, varies = varies}
	s.blocks, s.places = make([][2]int, blocks, context.temp_allocator), make([]int, blocks, context.temp_allocator)
	total := 0
	for &b, i in s.blocks {
		b = {total, block if !varies && i + 1 < blocks else 1 + roll(d, block)}
		total += b[1]
	}
	s.samples = make([][]i64, channels, context.temp_allocator)
	limit := i64(1) << uint(depth - 1)
	for &channel, c in s.samples {
		channel = make([]i64, total, context.temp_allocator)
		for b in s.blocks { // silence, one value, the largest and smallest, waves, or with zeroes below
			kind, wasted := roll(d, 6), uint(roll(d, depth - 1))
			pitch, loud := f64(2 + roll(d, 60)), f64(limit) * f64(roll(d, 100)) / 100
			for &v, i in channel[b[0]:][:b[1]] {
				switch kind {
				case 0: v = 0
				case 1: v = -limit + i64(c)
				case 2: v = limit - 1 if roll(d, 2) == 0 else -limit
				case 3: v = i64(roll(d, int(2 * limit))) - limit
				case:
					v = i64(math.sin(f64(i) / pitch) * loud) + i64(roll(d, 3))
					v = clamp(v, -limit, limit - 1)
					v = v >> wasted << wasted if kind == 4 else v
				}
			}
		}
	}

	file := make([dynamic]u8, context.temp_allocator)
	append(&file, "fLaC")
	block_put :: proc(file: ^[dynamic]u8, type: u8, bytes: []u8) {
		append(file, type, u8(len(bytes) >> 16), u8(len(bytes) >> 8), u8(len(bytes)))
		append(file, ..bytes)
	}
	info := Bits{bytes = make([dynamic]u8, context.temp_allocator)} // 8.2
	put_bits(&info, 16, 16 if varies else i64(block))
	put_bits(&info, 16, i64(block))
	put_bits(&info, 48, 0)
	put_bits(&info, 20, i64(rate))
	put_bits(&info, 3, i64(channels) - 1)
	put_bits(&info, 5, i64(depth) - 1)
	put_bits(&info, 36, i64(total))
	for _ in 0 ..< 4 {
		put_bits(&info, 32, 0)
	}
	block_put(&file, 0, info.bytes[:])
	frames := make([dynamic]u8, context.temp_allocator)
	points := make([dynamic]u8, context.temp_allocator)
	for b, i in s.blocks {
		s.places[i] = len(frames)
		if i % 3 == 0 { // 8.5.1
			point := Bits{bytes = make([dynamic]u8, context.temp_allocator)}
			put_bits(&point, 64, i64(b[0]))
			put_bits(&point, 64, i64(len(frames)))
			put_bits(&point, 16, i64(b[1]))
			append(&points, ..point.bytes[:])
		}
		frame_put(&frames, d, &s, i, b[0], b[1])
	}
	if roll(d, 2) == 0 {
		block_put(&file, 3, points[:])
	}
	block_put(&file, 4, transmute([]u8)string("\x02\x00\x00\x00me\x03\x00\x00\x00\x06\x00\x00\x00ALBUM=\x09\x00\x00\x00title=Odr\x0D\x00\x00\x00TITLE=ignored"))
	block_put(&file, 0x81, {0, 0, 0})
	for &place in s.places {
		place += len(file)
	}
	append(&file, ..frames[:])
	s.file = file[:]
	return
}

@(private = "file")
block_is :: proc(d: ^flac.Decoder, s: ^Sound, from, count: int) -> bool {
	for channel, c in s.samples {
		if from + count > len(channel) || !slice.equal(flac.channel_samples(d, c)[:count], channel[from:][:count]) {
			return false
		}
	}
	return true
}

@(private = "file")
Flac_Room :: struct {
	decoder: flac.Decoder,
	samples: [flac.SAMPLES_MOST]i64,
}

// All that is encoded comes back, from the start and from any sample. A frame that was changed is left out, and what
// comes after it is at its right place.
@(test)
flac_gives_the_samples_back :: proc(t: ^testing.T) {
	room := new(Flac_Room)
	defer free(room)
	d := &room.decoder
	dice: Dice
	Case :: struct {
		rate, channels, depth, block, blocks: int,
		varies:                               bool,
	}
	cases := []Case {
		{44100, 2, 16, 576, 6, false},
		{48000, 2, 24, 192, 9, false},
		{8000, 1, 8, 4096, 2, false},
		{96000, 2, 32, 256, 6, false},
		{11000, 3, 12, 100, 9, true},
		{37800, 8, 20, 77, 6, true},
		{352800, 2, 4, 1000, 4, true},
		{44100, 6, 15, 64, 8, false},
		{1, 2, 7, 16, 160, false},
		{22050, 5, 28, 300, 5, true},
		{655350, 1, 31, 512, 4, true},
		{192000, 2, 17, 32, 80, true},
	}
	for c, i in cases {
		s := sound_make(&dice, c.rate, c.channels, c.depth, c.block, c.blocks, c.varies)
		testing.expect_value(t, flac.open(d, file_read, &s.file, u64(len(s.file)), &room.samples), flac.Error.None)
		testing.expect(t, d.rate == s.rate && d.channels == s.channels && d.depth == s.depth && int(d.total) == len(s.samples[0]))
		testing.expect_value(t, string(d.title.bytes[:d.title.count]), "Odr")
		for b, k in s.blocks {
			count, status := flac.next(d)
			testing.expectf(t, status == .Ok && count == b[1] && int(d.sample) == b[0] + b[1] && block_is(d, &s, b[0], b[1]), "case %d, block %d: %v, %d of %d", i, k, status, count, b[1])
			if status != .Ok {
				return
			}
		}
		_, status := flac.next(d)
		testing.expect_value(t, status, flac.Status.End)
		for k in 0 ..< 12 { // two thirds of them the first of a block, or the one in front of it
			sample := roll(&dice, len(s.samples[0])) if k % 3 == 0 else max(s.blocks[roll(&dice, len(s.blocks))][0] - k % 3 + 1, 0)
			at, count, found := flac.seek(d, u64(sample))
			testing.expectf(t, found == .Ok && at < count && block_is(d, &s, sample - at, count), "case %d, sample %d: %v", i, sample, found)
		}
		_, _, status = flac.seek(d, d.total)
		testing.expect_value(t, status, flac.Status.End)

		clean := s.file
		// Blocks larger than the start of the file promised
		s.file = slice.clone(clean, context.temp_allocator)
		s.file[10], s.file[11] = 0, 16
		flac.open(d, file_read, &s.file, u64(len(s.file)), &room.samples)
		for status = .Ok; status != .End; {
			count: int
			count, status = flac.next(d)
			testing.expect(t, count <= 16)
		}
		// Bytes that are no frame, up to where the next header is cut by what is looked at in one go
		for junk in 4080 ..= 4100 {
			s.file = slice.concatenate([][]u8{clean[:s.places[1]], make([]u8, junk, context.temp_allocator), clean[s.places[1]:]}, context.temp_allocator)
			flac.open(d, file_read, &s.file, u64(len(s.file)), &room.samples)
			flac.next(d)
			_, status = flac.next(d)
			testing.expect_value(t, status, flac.Status.Damaged)
			count: int
			count, status = flac.next(d)
			testing.expectf(t, status == .Ok && count == s.blocks[1][1] && block_is(d, &s, s.blocks[1][0], count), "case %d: %v behind %d bytes", i, status, junk)
		}
		for round in 0 ..< 12 {
			s.file = slice.clone(clean, context.temp_allocator)
			bad := roll(&dice, len(s.places))
			end := s.places[bad + 1] if bad + 1 < len(s.places) else len(clean)
			s.file[s.places[bad] + roll(&dice, end - s.places[bad])] ~= u8(1 + roll(&dice, 255))
			testing.expect_value(t, flac.open(d, file_read, &s.file, u64(len(clean)), &room.samples), flac.Error.None)
			seen := 0
			for _ in 0 ..< 1000 {
				count: int
				count, status = flac.next(d)
				if status == .End {
					break
				}
				if status == .Ok {
					testing.expectf(t, block_is(d, &s, int(d.sample) - count, count), "case %d, round %d: wrong samples at %d", i, round, d.sample)
					seen += count
				}
			}
			testing.expect_value(t, status, flac.Status.End)
			// At the end nothing follows by which the place could be known, and that is no harm.
			testing.expect_value(t, seen, len(s.samples[0]) - s.blocks[bad][1])
			flac.seek(d, u64(roll(&dice, len(s.samples[0]))))
		}
		for _ in 0 ..< 20 { // anywhere, and cut off
			s.file = slice.clone(clean, context.temp_allocator)
			damage(&dice, s.file[:min(len(s.file), 150)])
			s.file = s.file[:1 + roll(&dice, len(s.file))]
			if flac.open(d, file_read, &s.file, u64(len(s.file)), &room.samples) == .None {
				for _ in 0 ..< 20 {
					flac.next(d)
				}
				flac.seek(d, u64(roll(&dice, 1000)))
			}
		}
		free_all(context.temp_allocator)
	}
}

// -- WAV --

@(test)
wave_of_every_depth :: proc(t: ^testing.T) {
	samples := new([flac.SAMPLES_MOST]i64)
	defer free(samples)
	dice: Dice
	w: wave.Wave
	FRAMES :: 50
	four :: proc(value: int) -> []u8 {
		return slice.clone([]u8{u8(value), u8(value >> 8), u8(value >> 16), u8(value >> 24)}, context.temp_allocator)
	}
	for bytes in 1 ..= 4 {
		for channels in 1 ..= 8 {
			for extended in ([2]bool{false, true}) {
				wanted := make([]i64, FRAMES * channels, context.temp_allocator)
				data := make([dynamic]u8, context.temp_allocator)
				limit := 1 << uint(8 * bytes - 1)
				for &v in wanted {
					v = i64(roll(&dice, 2 * limit) - limit)
					append(&data, ..four(int(v) + (128 if bytes == 1 else 0))[:bytes])
				}
				format := slice.concatenate([][]u8{{0xFE if extended else 1, 0xFF if extended else 0, u8(channels), 0}, four(44100), four(44100 * bytes * channels), {u8(bytes * channels), 0, u8(8 * bytes), 0}}, context.temp_allocator)
				if extended {
					format = slice.concatenate([][]u8{format, {22, 0, u8(8 * bytes), 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0x10, 0, 0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71}}, context.temp_allocator)
				}
				// A chunk of an odd length in between has a byte behind it that does not count.
				file := slice.concatenate([][]u8{transmute([]u8)string("RIFF"), four(0), transmute([]u8)string("WAVELIST"), four(3), {1, 2, 3, 0}, transmute([]u8)string("fmt "), four(len(format)), format, transmute([]u8)string("data"), four(len(data)), data[:]}, context.temp_allocator)
				for cut in ([]int{len(file), len(file) - 1, len(file) - len(data) + bytes * channels, len(file) - len(data), roll(&dice, len(file)), roll(&dice, len(file))}) {
					part := file[:cut]
					wrong := wave.open(&w, file_read, &part, u64(cut), samples)
					frames := max(cut - (len(file) - len(data)), 0) / (bytes * channels)
					testing.expectf(t, (wrong == "") == (frames > 0), "%d bytes, %d channels, cut at %d of %d: %s", bytes, channels, cut, len(file), wrong)
					if wrong != "" {
						continue
					}
					testing.expect(t, w.rate == 44100 && w.channels == channels && w.depth == 8 * bytes && int(w.total) == frames)
					testing.expect_value(t, wave.next(&w), frames)
					for v, i in wanted[:frames * channels] {
						if samples[i % channels * wave.BLOCK + i / channels] != v {
							testing.expectf(t, false, "%d bytes, %d channels: sample %d", bytes, channels, i)
							break
						}
					}
					testing.expect_value(t, wave.next(&w), 0)
				}
				damage(&dice, file[:60])
				if wave.open(&w, file_read, &file, u64(len(file)), samples) == "" {
					wave.next(&w)
				}
			}
		}
	}

	head: [wave.HEAD_BYTES]u8
	wave.head_make(&head, 48000, 2, 20000)
	file := slice.concatenate([][]u8{head[:], roll_bytes(&dice, 80000)}, context.temp_allocator)
	testing.expect_value(t, wave.open(&w, file_read, &file, u64(len(file)), samples), "")
	testing.expect(t, w.rate == 48000 && w.channels == 2 && w.depth == 16 && w.total == 20000 && w.place == wave.HEAD_BYTES)
	sum := 0
	for count := wave.next(&w); count > 0; count = wave.next(&w) {
		for i in 0 ..< count {
			at := wave.HEAD_BYTES + 4 * (sum + i) + 2
			testing.expect_value(t, samples[wave.BLOCK + i], i64(i16(u16(file[at]) | u16(file[at + 1]) << 8)))
		}
		sum += count
	}
	testing.expect_value(t, sum, 20000)
}

// -- Matroska --

@(private = "file")
Sent :: struct {
	track, ms: int,
	bytes:     []u8,
	keyframe:  bool,
}

@(private = "file")
Target :: struct {
	bytes: [dynamic]u8,
}

@(private = "file")
g_target: ^Target
@(private = "file")
g_media_context: runtime.Context

@(private = "file")
target_write :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
	context = g_media_context
	append(&g_target.bytes, ..bytes)
	return true
}

@(private = "file")
target_patch :: proc "contextless" (user_ptr: rawptr, offset: u64, bytes: []u8) -> bool {
	copy(g_target.bytes[offset:], bytes)
	return true
}

@(private = "file")
Mkv_Room :: struct {
	muxer:   mkv.Muxer,
	demuxer: mkv.Demuxer,
	cut:     mkv.Cut,
	buffer:  [mkv.MUX_BYTES_LEAST]u8,
	packet:  [1 << 20]u8,
}

@(private = "file")
Way :: enum {
	Measured,
	Patched,
	As_It_Comes,
}

// With `end_ms` 0 it never comes to mux_end.
@(private = "file")
file_make :: proc(t: ^testing.T, m: ^mkv.Muxer, buffer: []u8, way: Way, sent: []Sent, end_ms: u64, private: []u8) -> []u8 {
	target := Target{make([dynamic]u8, context.temp_allocator)}
	g_target = &target
	defer g_target = nil
	mkv.mux_open(m, buffer)
	mkv.mux_track_add(m, {codec = .Pcm, rate = 8000, channels = 2, depth = 16})
	mkv.mux_track_add(m, {codec = .Mjpeg, width = 640, height = 480, shown_w = 16, shown_h = 9, frame_ns = 40_000_000})
	mkv.mux_track_add(m, {codec = .Flac, rate = 44100, channels = 1, depth = 24}, private)
	if way == .Measured {
		mkv.mux_begin(m)
		for p in sent {
			mkv.mux_measure(m, p.track, u64(p.ms), len(p.bytes), p.keyframe)
		}
		testing.expect_value(t, mkv.mux_end(m, end_ms), mkv.Mux_Error.None)
	}
	mkv.mux_begin(m, target_write, nil, target_patch if way == .Patched else nil)
	for p in sent {
		mkv.mux_packet(m, p.track, u64(p.ms), p.bytes, p.keyframe)
	}
	if end_ms == 0 {
		return target.bytes[:]
	}
	testing.expect_value(t, mkv.mux_end(m, end_ms), mkv.Mux_Error.None)
	return target.bytes[:]
}

// Reads all packets from where the demuxer is. What it says has to be what was sent, from the packet `from` on.
@(private = "file")
packets_are :: proc(t: ^testing.T, d: ^mkv.Demuxer, file: []u8, sent: []Sent, from: int, loc := #caller_location) -> (count: int, damaged: bool) {
	for {
		p, status := mkv.next_packet(d)
		if status == .End {
			return
		}
		if status == .Damaged {
			damaged = true
			continue
		}
		if from + count >= len(sent) {
			testing.expect(t, false, "more packets than there were", loc = loc)
			return
		}
		s := sent[from + count]
		same := status == .Ok && p.track == s.track && int(p.pts_us) == s.ms * 1000 && p.keyframe == s.keyframe && slice.equal(file[p.file_offset:][:p.size], s.bytes)
		testing.expectf(t, same, "packet %d: %v %v and not %d at %d ms", from + count, status, p, s.track, s.ms, loc = loc)
		if !same {
			return
		}
		count += 1
	}
}

// What is written comes back, with its times, in each of the three ways. Sent are eight seconds of picture and sound, a
// second without anything, and one picture that is larger than the buffer.
@(test)
mkv_gives_back_what_it_wrote :: proc(t: ^testing.T) {
	g_media_context = context
	room := new(Mkv_Room)
	defer free(room)
	d := &room.demuxer
	dice: Dice
	sent := make([dynamic]Sent, context.temp_allocator)
	big := roll_bytes(&dice, mkv.MUX_BYTES_LEAST + 1000)
	for i in 0 ..< 200 {
		ms := i * 40 + (1000 if i >= 100 else 0)
		append(&sent, Sent{0, max(ms - 10, 0), roll_bytes(&dice, 1 + roll(&dice, 200)), true})
		append(&sent, Sent{1, ms, big if i == 120 else roll_bytes(&dice, 1 + roll(&dice, 500)), i % 5 == 0})
		if i % 3 == 0 {
			append(&sent, Sent{2, ms, roll_bytes(&dice, 126 + roll(&dice, 3)), true})
		}
	}
	s := sound_make(&dice, 44100, 1, 24, 64, 1, false)
	private := s.file[:s.places[0]]
	END :: 9040
	for way in Way {
		file := file_make(t, &room.muxer, room.buffer[:], way, sent[:], END, private)
		testing.expect_value(t, mkv.open(d, file_read, rawptr(&file), u64(len(file))), mkv.Error.None)
		testing.expect_value(t, d.track_count, 3)
		a, v, f := d.tracks[0], d.tracks[1], d.tracks[2]
		testing.expect(t, a.codec == .Pcm && a.kind == .Audio && a.rate == 8000 && a.channels == 2 && a.depth == 16)
		testing.expect(t, v.codec == .Mjpeg && v.kind == .Video && v.width == 640 && v.height == 480 && v.shown_w == 16 && v.shown_h == 9 && v.frame_ns == 40_000_000)
		testing.expect(t, f.codec == .Flac && f.rate == 44100 && slice.equal(file[f.private_at:][:f.private_size], private))
		testing.expectf(t, abs(int(d.duration_ns / 1_000_000) - END) <= 40, "%v: %d ms", way, d.duration_ns / 1_000_000)
		testing.expect_value(t, d.cue_count, 10 if way != .As_It_Comes else d.cue_count)
		testing.expect(t, d.cue_count >= 7)
		count, damaged := packets_are(t, d, file, sent[:], 0)
		testing.expect(t, count == len(sent) && !damaged)

		// From the start of the last cluster that is not later than the time
		STARTS := [][2]int{{0, 0}, {1, 0}, {999, 0}, {1000, 1000}, {1001, 1000}, {3500, 3000}, {4999, 3000}, {5000, 5000}, {6000, 5800}, {9000, 8800}, {100_000, 8800}}
		for k in 0 ..< 2 * len(STARTS) {
			if k == len(STARTS) { // and from cluster to cluster
				d.cue_count = 0
			}
			target, start := STARTS[k % len(STARTS)][0], STARTS[k % len(STARTS)][1]
			testing.expect(t, mkv.seek(d, u64(target) * 1000))
			again := d^
			p, status := mkv.next_packet(d)
			d^ = again
			from := 0
			for from < len(sent) && !(sent[from].track == p.track && sent[from].ms * 1000 == int(p.pts_us)) {
				from += 1
			}
			testing.expectf(t, status == .Ok && from < len(sent) && sent[from].ms == start, "%v, to %d ms: at %d", way, target, p.pts_us / 1000)
			count, damaged = packets_are(t, d, file, sent[:], from)
			testing.expect(t, from + count == len(sent) && !damaged)
		}
	}

	// A part of it: the packets of the sound from there on, and the picture that was there at the start.
	file := file_make(t, &room.muxer, room.buffer[:], .Patched, sent[:], END, private)
	part := Target{make([dynamic]u8, context.temp_allocator)}
	g_target = &part
	defer g_target = nil
	FROM, TO :: 1015, 3000
	c := &room.cut
	testing.expect(t, mkv.cut_begin(c, FROM * 1000, TO * 1000, u64(len(file)), room.buffer[:], room.packet[:], &file, file_read, target_write, target_patch))
	for mkv.cut_next(c) {}
	testing.expect_value(t, c.error, mkv.Cut_Error.None)
	wanted := make([dynamic]Sent, context.temp_allocator)
	for p in sent {
		// The first of each kind of track is taken, so the FLAC is left out. A picture is not said to be no keyframe.
		if p.track != 2 && p.ms >= FROM && p.ms < TO {
			append(&wanted, Sent{p.track ~ 1, p.ms - FROM, p.bytes, true})
		} else if p.track == 1 && p.ms == 1000 {
			append(&wanted, Sent{0, 0, p.bytes, true})
		}
	}
	bytes := part.bytes[:]
	testing.expect_value(t, mkv.open(d, file_read, &bytes, u64(len(bytes))), mkv.Error.None)
	testing.expect_value(t, d.duration_ns / 1_000_000, TO - FROM)
	seen := make([]bool, len(wanted), context.temp_allocator)
	for {
		p, status := mkv.next_packet(d)
		if status == .End {
			break
		}
		found := false
		for w, i in wanted {
			if !seen[i] && status == .Ok && w.track == p.track && w.ms * 1000 == int(p.pts_us) && slice.equal(w.bytes, bytes[p.file_offset:][:p.size]) {
				seen[i], found = true, true
				break
			}
		}
		testing.expectf(t, found, "%v %v is not in that part", status, p)
	}
	testing.expect(t, slice.all_of(seen, true))
}

@(private = "file")
element :: proc(id: string, parts: ..[]u8) -> []u8 {
	body := slice.concatenate(parts, context.temp_allocator)
	return slice.concatenate([][]u8{transmute([]u8)id, {0x40 | u8(len(body) >> 8), u8(len(body))}, body}, context.temp_allocator)
}

@(private = "file")
laced :: proc(tracks: []u8, clusters: ..[]u8) -> []u8 {
	head := element("\x1A\x45\xDF\xA3", element("\x42\x82", transmute([]u8)string("webm")))
	inner := slice.concatenate(clusters, context.temp_allocator)
	return slice.concatenate([][]u8{head, element("\x18\x53\x80\x67", element("\x16\x54\xAE\x6B", tracks), inner)}, context.temp_allocator)
}

// What only other programs write: several frames in one block, in the three ways of RFC 9559, 10.3, groups, and clusters
// that do not say where they end.
@(test)
mkv_reads_laced_blocks :: proc(t: ^testing.T) {
	d := new(mkv.Demuxer)
	defer free(d)
	// Number 5, sound, PCM, 1 ms for each frame, 8000 Hz as a float, 16 bits
	track := element("\xAE", element("\xD7", {5}), element("\x83", {2}), element("\x86", transmute([]u8)string("A_PCM/INT/LIT")), element("\x23\xE3\x83", {0x0F, 0x42, 0x40}), element("\xE1", element("\xB5", {0x45, 0xFA, 0, 0}), element("\x62\x64", {16})))
	dice: Dice
	SIZES := [4]int{300, 255, 500, 20}
	frames: [4][]u8
	for &f, i in frames {
		f = roll_bytes(&dice, SIZES[i])
	}
	all := slice.concatenate(frames[:], context.temp_allocator)
	// 300 = 255 + 45, 255 = 255 + 0, 500 = 255 + 245; and 300, then 45 less, then 245 more, in two bytes each
	xiph := slice.concatenate([][]u8{{0x85, 0, 7, 0x02, 3, 255, 45, 255, 0, 255, 245}, all}, context.temp_allocator)
	ebml := slice.concatenate([][]u8{{0x85, 0xFF, 0xFE, 0x86, 3, 0x41, 0x2C, 0x5F, 0xD2, 0x60, 0xF4}, all}, context.temp_allocator)
	even := slice.concatenate([][]u8{{0x85, 0, 0, 0x04, 2}, all[:900]}, context.temp_allocator)
	other := []u8{0x86, 0, 0, 0x80, 1, 2, 3} // of a track that is not there
	first := slice.concatenate([][]u8{element("\xE7", {100}), element("\xA0", element("\xA1", xiph)), element("\xA3", other), element("\xA3", ebml)}, context.temp_allocator)
	second := slice.concatenate([][]u8{element("\xE7", {200}), element("\xA0", element("\xA1", even), element("\xFB", {1}))}, context.temp_allocator)
	open_end := []u8{0x1F, 0x43, 0xB6, 0x75, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF}
	for file in ([2][]u8{laced(track, element("\x1F\x43\xB6\x75", first), element("\x1F\x43\xB6\x75", second)), laced(track, open_end, first, open_end, second)}) {
		file := file
		testing.expect_value(t, mkv.open(d, file_read, rawptr(&file), u64(len(file))), mkv.Error.None)
		testing.expect(t, d.track_count == 1 && d.tracks[0].rate == 8000 && d.tracks[0].channels == 1)
		Wanted :: struct {
			ms:       int,
			bytes:    []u8,
			keyframe: bool,
		}
		wanted := []Wanted{{107, frames[0], true}, {108, frames[1], true}, {109, frames[2], true}, {110, frames[3], true}, {98, frames[0], true}, {99, frames[1], true}, {100, frames[2], true}, {101, frames[3], true}, {200, all[:300], false}, {201, all[300:600], false}, {202, all[600:900], false}}
		for w, i in wanted {
			p, status := mkv.next_packet(d)
			testing.expectf(t, status == .Ok && int(p.pts_us) == w.ms * 1000 && p.keyframe == w.keyframe && slice.equal(file[p.file_offset:][:p.size], w.bytes), "frame %d: %v %v", i, status, p)
		}
		_, status := mkv.next_packet(d)
		testing.expect_value(t, status, mkv.Status.End)
		damage_all(t, d, &dice, file, 1500)
	}
}

// A file without cues gets one for each cluster that has a keyframe. One without gets none, and not that of the next one
// with its own place.
@(test)
mkv_finds_cues_in_clusters :: proc(t: ^testing.T) {
	d := new(mkv.Demuxer)
	defer free(d)
	track := element("\xAE", element("\xD7", {1}), element("\x83", {2}), element("\x86", transmute([]u8)string("A_PCM/INT/LIT")), element("\xE1", element("\xB5", {0x45, 0xFA, 0, 0}), element("\x62\x64", {16})))
	cluster :: proc(time: u8, flags: ..u8) -> []u8 { // in 1.024 s
		body := element("\xE7", {time * 4, 0})
		for flag, i in flags {
			body = slice.concatenate([][]u8{body, element("\xA3", {0x81, 0, u8(i * 10), flag, 1, 2})}, context.temp_allocator)
		}
		return element("\x1F\x43\xB6\x75", body)
	}
	last := cluster(2, 0, 0x80)
	file := laced(track, cluster(0, 0x80), cluster(1, 0, 0), last)
	testing.expect_value(t, mkv.open(d, file_read, &file, u64(len(file))), mkv.Error.None)
	testing.expect_value(t, d.cue_count, 2)
	testing.expect_value(t, d.cues[0], mkv.Cue{0, d.first})
	testing.expect_value(t, d.cues[1], mkv.Cue{(2 * 1024 + 10) * 1_000_000, u64(len(file) - len(last))})
}

// Whatever comes, a packet lies in the file, and there is an end.
@(private = "file")
damage_all :: proc(t: ^testing.T, d: ^mkv.Demuxer, dice: ^Dice, clean: []u8, rounds: int) {
	for round in 0 ..< rounds {
		file := slice.clone(clean, context.temp_allocator)
		damage(dice, file[:min(len(file), 200)] if round % 2 == 0 else file)
		file = file[:len(file) if round % 3 != 0 else roll(dice, len(file))]
		if mkv.open(d, file_read, rawptr(&file), u64(len(file))) != .None {
			continue
		}
		mkv.seek(d, u64(roll(dice, 5_000_000)))
		status := mkv.Status.Ok
		for i := 0; i < 5000 && status != .End; i += 1 {
			p: mkv.Packet
			p, status = mkv.next_packet(d)
			testing.expect(t, status != .Ok || p.file_offset + p.size <= u64(len(file)))
		}
		testing.expect_value(t, status, mkv.Status.End)
	}
}

// Cut anywhere, a file gives the packets that are still whole, and no others.
@(test)
mkv_that_was_cut_off :: proc(t: ^testing.T) {
	g_media_context = context
	room := new(Mkv_Room)
	defer free(room)
	d := &room.demuxer
	dice: Dice
	sent := make([dynamic]Sent, context.temp_allocator)
	for i in 0 ..< 12 {
		append(&sent, Sent{1, i * 400, roll_bytes(&dice, 1 + roll(&dice, 60)), true})
		append(&sent, Sent{0, i * 400, roll_bytes(&dice, 1 + roll(&dice, 60)), true})
	}
	s := sound_make(&dice, 44100, 1, 24, 64, 1, false)
	for way in Way {
		whole := file_make(t, &room.muxer, room.buffer[:], way, sent[:], 4800, s.file[:s.places[0]])
		testing.expect_value(t, mkv.open(d, file_read, &whole, u64(len(whole))), mkv.Error.None)
		ends := make([dynamic]int, context.temp_allocator)
		first := int(d.first)
		for {
			p, status := mkv.next_packet(d)
			if status != .Ok {
				break
			}
			append(&ends, int(p.file_offset + p.size))
		}
		testing.expect_value(t, len(ends), len(sent))
		for cut in 0 ..= len(whole) {
			file := whole[:cut]
			error := mkv.open(d, file_read, rawptr(&file), u64(cut))
			testing.expectf(t, error == .None || cut < first + 8, "%v, cut at %d: %v", way, cut, error)
			if error != .None {
				continue
			}
			count, _ := packets_are(t, d, file, sent[:], 0)
			wanted := 0
			for end in ends {
				wanted += int(end <= cut)
			}
			testing.expectf(t, count == wanted, "%v, cut at %d: %d packets and not %d", way, cut, count, wanted)
		}
		damage_all(t, d, &dice, whole, 1000)
	}
	// The power went before the end: only the last cluster is missing.
	file := file_make(t, &room.muxer, room.buffer[:], .Patched, sent[:], 0, s.file[:s.places[0]])
	testing.expect_value(t, mkv.open(d, file_read, &file, u64(len(file))), mkv.Error.None)
	count, damaged := packets_are(t, d, file, sent[:], 0)
	testing.expect(t, count >= len(sent) - 6 && count < len(sent) && !damaged)
	testing.expect(t, d.duration_ns > 3_000_000_000 && d.cue_count >= 3)
}

@(test)
mkv_refuses_to_write_nonsense :: proc(t: ^testing.T) {
	g_media_context = context
	room := new(Mkv_Room)
	defer free(room)
	target := Target{make([dynamic]u8, context.temp_allocator)}
	g_target = &target
	defer g_target = nil
	m := &room.muxer
	for wrong, i in ([]mkv.Mux_Error{.Too_Little_Memory, .Bad_Track, .Bad_Track, .Bad_Packet, .Bad_Packet, .Bad_Time, .No_Packets, .Not_As_Measured}) {
		mkv.mux_open(m, room.buffer[:len(room.buffer) - 1] if i == 0 else room.buffer[:])
		if i != 1 {
			mkv.mux_track_add(m, {codec = .Pcm, rate = 0 if i == 2 else 8000, channels = 1, depth = 8})
		}
		if i == 7 {
			mkv.mux_begin(m)
			mkv.mux_measure(m, 0, 0, 5)
			mkv.mux_end(m, 10)
		}
		mkv.mux_begin(m, target_write)
		switch i {
		case 3: mkv.mux_packet(m, 1, 0, {1})
		case 4: mkv.mux_packet(m, 0, 0, nil)
		case 5: mkv.mux_packet(m, 0, 1 << 60, {1})
		case 6:
		case:   mkv.mux_packet(m, 0, 0, {1})
		}
		testing.expect_value(t, mkv.mux_end(m, 10), wrong)
		testing.expect(t, wrong == .None || mkv.mux_error_text(wrong) != "", fmt.tprint(wrong))
	}
}
