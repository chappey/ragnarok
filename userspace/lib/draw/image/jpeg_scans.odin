#+vet !unused-procedures
package image

import "base:intrinsics"

/*
JPEG pictures with several scans: progressive ones, and baseline ones with a scan for each component. Section numbers
are those of ITU-T T.81 (https://www.w3.org/Graphics/JPEG/itu-t81.pdf).

A progressive scan has some bits of some coefficients of all blocks (G.1.1). G.1.1.1 suggests a buffer with those of the
whole picture, which would be 72 MiB for our largest. But what a scan says about a block only depends on what the scans
before it said about the same block. So each scan has a place of its own in the file here, and all of them go through
the picture side by side: one row of MCUs from each, and then its pixels. That is as much work, and takes the memory of
one row, so also a caller who wants a few rows at a time gets them.
*/

@(private)
SCANS_MOST :: 100 // our choice: usual files have some 10. Later ones are left out
@(private)
SCAN_BLOCKS_MOST :: SIDE_MOST / 8 * 3 // in a row of MCUs of the widest picture, in 4:4:4 or 4:2:0

@(private)
Jpeg_Scans :: struct {
	specs:        [2][4][]u8, // the Huffman tables of DC and AC as the file last had them
	list:         [SCANS_MOST]Jpeg_Scan,
	count:        int,
	error:        Error, // the first thing found wrong that is no reason to stop
	quantizers:   [3][64]i32, // of each component, in zigzag order
	seen:         bit_set[0 ..< 3], // components with a quantizer
	low:          [3][64]i8, // the lowest bit there is of each coefficient, or -1
	first_block:  [3]int, // of each component in `coefficients`
	stride:       [3]int, // blocks from one row of them to the next
	coefficients: [SCAN_BLOCKS_MOST][64]i16, // in zigzag order
}

@(private)
Jpeg_Scan :: struct {
	kind:        enum u8 {
		Sequential, // whole blocks
		Dc_First,
		Dc_Refine,
		Ac_First,
		Ac_Refine,
	},
	is_base:     bool, // without it there is nothing to see
	count:       int, // of components
	which:       [3]int,
	dc, ac:      [3][]u8, // how their tables are made
	from, to:    int, // coefficients. B.2.3, Ss and Se
	low:         uint, // the bit that it adds, or the lowest of those. B.2.3, Al
	restart:     int, // MCUs between two restart markers, or 0
	left:        int, // of those
	restarts:    int,
	ends:        int, // blocks to come that have nothing more in this scan. G.1.2.2
	predictions: [3]i32,
	error:       Error, // then it goes no further
	// Its place in the file, as in Jpeg_Decoder
	at:          int,
	word:        u64,
	bits:        int,
	padded:      int,
}

// Goes through the rest of the file for its scans and tables. `first` is the header of the first scan, whose data begins
// at `d.at`. What is wrong behind that scan does not keep it from being shown.
@(private)
scans_find :: proc "contextless" (d: ^Jpeg_Decoder, first: []u8) -> Error {
	f, s := &d.frame, &d.scans
	d.has_scans = true
	s.count, s.error, s.seen = 0, .None, {}
	s.low = -1
	across := (f.width + f.mcu_width - 1) / f.mcu_width
	blocks := 0
	for c, i in f.components[:f.count] {
		s.first_block[i], s.stride[i] = blocks, across * c.across
		blocks += s.stride[i] * c.down
	}
	if blocks > SCAN_BLOCKS_MOST {
		return .Too_Large
	}
	scan_add(d, first, d.at) or_return

	at := d.at
	walk: for {
		scan_skip(d.data, &at)
		for {
			marker, body, error := segment_next(d.data, &at)
			if error != .None {
				// Some files only lack the last marker.
				if error != .Truncated || !scans_are_whole(d) {
					s.error = error
				}
				break walk
			}
			switch marker {
			case 0xC4: error = huffmans_read(d, body)
			case 0xDB: error = quantizers_read(d, body)
			case 0xDD:
				if len(body) == 2 {
					d.restart = int(body[0]) << 8 | int(body[1])
				} else {
					error = .Bad_Chunk
				}
			case 0xDA:
				if s.count == SCANS_MOST {
					break walk
				}
				if error = scan_add(d, body, at); error == .None {
					continue walk
				}
			case 0xD9: break walk
			case 0xC0 ..= 0xC3, 0xC5 ..= 0xC7, 0xC9 ..= 0xCB, 0xCD ..= 0xCF, 0xD8: error = .Bad_Chunk
			}
			if error != .None {
				s.error = error
				break walk
			}
		}
	}
	for scan in s.list[:s.count] {
		if scan.is_base {
			return .None
		}
	}
	return .Too_Little_Data
}

@(private)
scans_are_whole :: proc "contextless" (d: ^Jpeg_Decoder) -> bool {
	for &low in d.scans.low[:d.frame.count] {
		for bit in low {
			if bit != 0 {
				return false
			}
		}
	}
	return true
}

// Goes to the next marker that does not belong to the data of a scan. B.1.1.2, B.1.1.5
@(private)
scan_skip :: proc "contextless" (data: []u8, at: ^int) {
	for at^ + 1 < len(data) {
		if len(data) - at^ >= 8 {
			next := intrinsics.unaligned_load((^u64)(&data[at^]))
			if (~next - 0x0101_0101_0101_0101) & next & 0x8080_8080_8080_8080 == 0 { // no 0xFF, as in bits_fill
				at^ += 8
				continue
			}
		}
		if data[at^] == 0xFF {
			switch data[at^ + 1] {
			case 0, 0xD0 ..= 0xD7:
				at^ += 2
				continue
			case 0xFF:
			case: return
			}
		}
		at^ += 1
	}
	at^ = len(data)
}

// B.2.3, G.1.1.1. A table that the file does not have is a typical one.
@(private)
scan_add :: proc "contextless" (d: ^Jpeg_Decoder, body: []u8, at: int) -> Error {
	f, s := &d.frame, &d.scans
	if len(body) < 1 || len(body) != 4 + 2 * int(body[0]) || body[0] < 1 || int(body[0]) > f.count {
		return .Bad_Chunk
	}
	scan := &s.list[s.count]
	scan^ = {count = int(body[0]), to = 63, restart = d.restart, left = d.restart, at = at}
	if f.is_progressive {
		last := body[len(body) - 3:]
		high := uint(last[2] >> 4)
		scan.from, scan.to, scan.low = int(last[0]), int(last[1]), uint(last[2] & 15)
		// The coefficients of DC come alone, and only they for several components at once.
		if scan.to > 63 || scan.from > scan.to || (scan.from == 0 && scan.to != 0) || (scan.from > 0 && scan.count > 1) ||
		   scan.low > 13 || (high != 0 && high != scan.low + 1) {
			return .Bad_Chunk
		}
		scan.kind = (.Dc_First if high == 0 else .Dc_Refine) if scan.from == 0 else (.Ac_First if high == 0 else .Ac_Refine)
	}
	next := 0 // they come in the order of the frame, and none twice
	for i in 0 ..< scan.count {
		for next < f.count && f.components[next].id != body[1 + i * 2] {
			next += 1
		}
		if next == f.count {
			return .Bad_Chunk
		}
		c := f.components[next]
		if next not_in s.seen { // what comes for it later does not count. B.2.4
			if c.quantizer not_in d.quantized {
				return .Bad_Chunk
			}
			s.quantizers[next] = d.quantizers[c.quantizer]
			s.seen += {next}
		}
		scan.which[i] = next
		scan.is_base ||= next == 0 && (scan.kind == .Sequential || scan.kind == .Dc_First)
		tables := [2]u8{body[2 + i * 2] >> 4, body[2 + i * 2] & 15}
		if scan.kind == .Sequential || scan.kind == .Dc_First {
			scan.dc[i] = scan_table(d, 0, tables[0]) or_return
		}
		if scan.kind != .Dc_First && scan.kind != .Dc_Refine {
			scan.ac[i] = scan_table(d, 1, tables[1]) or_return
		}
		for &low in s.low[next][scan.from:scan.to + 1] {
			low = i8(scan.low)
		}
		next += 1
	}
	s.count += 1
	return .None
}

@(private)
scan_table :: proc "contextless" (d: ^Jpeg_Decoder, class: int, number: u8) -> (spec: []u8, error: Error) {
	if number > 3 {
		return nil, .Bad_Chunk
	}
	spec = d.scans.specs[class][number]
	if spec == nil && number < 2 {
		spec = transmute([]u8)(TYPICAL_DC[number] if class == 0 else TYPICAL_AC[number])
	}
	return spec, .None if spec != nil else .Bad_Chunk
}

// As band_read, which calls this.
@(private)
scans_band_read :: proc "contextless" (d: ^Jpeg_Decoder, top, at: int, bytes: [^]u8, words: [^]u32, pitch: int) -> Error {
	f, s := &d.frame, &d.scans
	across := (f.width + f.mcu_width - 1) / f.mcu_width
	last := f.count - 1
	intrinsics.mem_zero(&s.coefficients, (s.first_block[last] + s.stride[last] * f.components[last].down) * size_of([64]i16))
	for &scan, i in s.list[:s.count] {
		if scan.error == .None {
			scan.error = scan_row_read(d, &scan, i, top / f.mcu_height, across)
			if s.error == .None {
				s.error = scan.error
			}
		}
		if scan.error != .None && scan.is_base {
			return scan.error
		}
	}
	d.done += across
	for left := 0; left < f.width; left += f.mcu_width {
		for c, i in f.components[:f.count] {
			from := s.coefficients[s.first_block[i] + left / f.mcu_width * c.across:]
			for down in 0 ..< c.down {
				for right in 0 ..< c.across {
					block_make(d, &from[down * s.stride[i] + right], &s.quantizers[i], &d.samples[i][(down * MCU_SIDE_MOST + right) * 8])
				}
			}
		}
		mcu_put(d, left, top, at, bytes, words, pitch)
	}
	return .None
}

// The samples of a block. F.2.1.4
@(private)
block_make :: proc "contextless" (d: ^Jpeg_Decoder, from: ^[64]i16, quantizer: ^[64]i32, to: [^]u8) {
	eights := (^[16]u64)(from)
	any := eights[0] &~ 0xFFFF // DC is in its lowest 16 bits
	for eight in eights[1:] {
		any |= eight
	}
	if any == 0 {
		block_fill(i32(from[0]) * quantizer[0], to)
		return
	}
	block := &d.coefficients
	block^ = {}
	for eight, i in eights {
		if eight == 0 {
			continue
		}
		for k in i * 4 ..< i * 4 + 4 {
			block[ZIGZAG[k]] = i32(from[k]) * quantizer[k]
		}
	}
	cosines_undo(block, to)
}

// Reads what a scan has about the blocks of row `row` of MCUs. A.2
@(private)
scan_row_read :: proc "contextless" (d: ^Jpeg_Decoder, scan: ^Jpeg_Scan, number, row, across: int) -> (error: Error) {
	f, s := &d.frame, &d.scans
	d.at, d.word, d.bits, d.padded = scan.at, scan.word, scan.bits, scan.padded
	defer scan.at, scan.word, scan.bits, scan.padded = d.at, d.word, d.bits, d.padded

	// A table is made anew for each row if another scan took its place, which costs less than room for all.
	for i in 0 ..< scan.count {
		dc, ac := &d.dc[i], &d.ac[(number + i) & 3]
		if scan.dc[i] != nil && dc.from != raw_data(scan.dc[i]) && huffman_make(dc, scan.dc[i]) == 0 ||
		   scan.ac[i] != nil && ac.from != raw_data(scan.ac[i]) && huffman_make(ac, scan.ac[i]) == 0 {
			return .Bad_Data
		}
	}

	if scan.count > 1 { // A.2.3
		for x in 0 ..< across {
			scan_restart(d, scan) or_return
			for i in 0 ..< scan.count {
				c := &f.components[scan.which[i]]
				from := s.coefficients[s.first_block[scan.which[i]] + x * c.across:]
				for down in 0 ..< c.down {
					for right in 0 ..< c.across {
						scan_block_read(d, scan, i, &d.dc[i], &d.ac[(number + i) & 3], &from[down * s.stride[scan.which[i]] + right]) or_return
					}
				}
			}
		}
		return
	}

	// One component has only the blocks that it needs, row by row. A.2.2, A.1.1
	which := scan.which[0]
	c := &f.components[which]
	width, height := f.width, f.height
	if which > 0 {
		width = (width + 1 << f.shift_x - 1) >> f.shift_x
		height = (height + 1 << f.shift_y - 1) >> f.shift_y
	}
	width, height = (width + 7) / 8, (height + 7) / 8
	for y in row * c.down ..< min((row + 1) * c.down, height) {
		blocks := s.coefficients[s.first_block[which] + y % c.down * s.stride[which]:][:width]
		for x := 0; x < width; {
			if scan.ends > 0 && scan.kind == .Ac_First { // none of these has anything here
				skipped := min(scan.ends, width - x)
				if scan.restart != 0 {
					skipped = min(skipped, scan.left)
					scan.left -= skipped
				}
				scan.ends -= skipped
				x += skipped
				if skipped > 0 {
					continue
				}
			}
			scan_restart(d, scan) or_return
			scan_block_read(d, scan, 0, &d.dc[0], &d.ac[number & 3], &blocks[x]) or_return
			x += 1
		}
	}
	return
}

// Counts an MCU, and goes behind the marker in front of it if there is one. E.2.4
@(private)
scan_restart :: #force_inline proc "contextless" (d: ^Jpeg_Decoder, scan: ^Jpeg_Scan) -> Error {
	if scan.restart == 0 {
		return .None
	}
	if scan.left == 0 {
		restart_take(d, scan.restarts) or_return
		scan.restarts += 1
		scan.left = scan.restart
		scan.ends, scan.predictions = 0, {}
	}
	scan.left -= 1
	return .None
}

@(private)
bit_take :: #force_inline proc "contextless" (d: ^Jpeg_Decoder) -> bool {
	if d.bits < 1 {
		bits_fill(d)
	}
	bit := d.word >> 63
	d.word <<= 1
	d.bits -= 1
	return bit == 1
}

// What a scan has about one block, whose coefficients are in zigzag order.
@(private)
scan_block_read :: #force_inline proc "contextless" (d: ^Jpeg_Decoder, scan: ^Jpeg_Scan, i: int, dc, ac: ^Huffman, block: ^[64]i16) -> Error {
	good := true
	switch scan.kind {
	case .Sequential: good = dc_first_read(d, scan, i, dc, block) && ac_first_read(d, scan, ac, block)
	case .Dc_First:   good = dc_first_read(d, scan, i, dc, block)
	case .Dc_Refine: // G.1.2.1
		if bit_take(d) {
			block[0] |= 1 << scan.low
		}
	case .Ac_First:  good = ac_first_read(d, scan, ac, block)
	case .Ac_Refine: good = ac_refine_read(d, scan, ac, block)
	}
	if d.bits < d.padded || !good { // some of that was not in the file, or makes no sense
		return .Truncated if d.bits < d.padded && d.at + 1 >= len(d.data) else .Bad_Data
	}
	return .None
}

// F.2.2.1, G.1.2.1
@(private)
dc_first_read :: #force_inline proc "contextless" (d: ^Jpeg_Decoder, scan: ^Jpeg_Scan, i: int, h: ^Huffman, block: ^[64]i16) -> bool {
	if d.bits < 32 {
		bits_fill(d)
	}
	size := code_take(d, h) or_return
	if size > 15 {
		return false
	}
	if size > 0 {
		scan.predictions[i] += number_take(d, uint(size))
	}
	block[0] = i16(scan.predictions[i] << scan.low)
	return true
}

// F.2.2.2, and with runs of blocks that are over G.1.2.2
@(private)
ac_first_read :: #force_inline proc "contextless" (d: ^Jpeg_Decoder, scan: ^Jpeg_Scan, h: ^Huffman, block: ^[64]i16) -> bool {
	for k := max(scan.from, 1); k <= scan.to; k += 1 {
		if d.bits < 32 { // the longest code and number together have 31
			bits_fill(d)
		}
		value := code_take(d, h) or_return
		run, size := int(value >> 4), uint(value & 15)
		if size == 0 {
			if run == 15 {
				k += 15
				continue
			}
			if scan.kind == .Ac_First {
				scan.ends = ends_take(d, uint(run)) - 1
			}
			break
		}
		k += run
		if k > scan.to {
			return false
		}
		block[k] = i16(number_take(d, size) << scan.low)
	}
	return true
}

// How many blocks are over, from this one on. Table G.1
@(private)
ends_take :: #force_inline proc "contextless" (d: ^Jpeg_Decoder, size: uint) -> int {
	if size == 0 {
		return 1
	}
	more := int(d.word >> (64 - size))
	d.word <<= size
	d.bits -= int(size)
	return 1 << size + more
}

// One more bit for each coefficient that is not 0 yet, and those that only become so with it. G.1.2.3, Figure G.7
@(private)
ac_refine_read :: proc "contextless" (d: ^Jpeg_Decoder, scan: ^Jpeg_Scan, h: ^Huffman, block: ^[64]i16) -> bool {
	refine :: #force_inline proc "contextless" (d: ^Jpeg_Decoder, value: ^i16, one: i16) {
		if bit_take(d) && value^ & one == 0 { // the test is for files that have a bit twice
			value^ += one if value^ > 0 else -one
		}
	}
	one := i16(1) << scan.low
	k := scan.from
	for scan.ends == 0 && k <= scan.to {
		if d.bits < 32 {
			bits_fill(d)
		}
		value := code_take(d, h) or_return
		run, size := int(value >> 4), value & 15
		new := i16(0)
		switch size {
		case 0:
			if run < 15 {
				scan.ends = ends_take(d, uint(run))
				continue
			}
		case 1:  new = one if bit_take(d) else -one
		case:    return false
		}
		// Goes over `run` zeroes, and to the one behind them. The others on the way get their bits.
		for ; k <= scan.to; k += 1 {
			if block[k] != 0 {
				refine(d, &block[k], one)
				continue
			}
			if run == 0 {
				break
			}
			run -= 1
		}
		if k > scan.to {
			if new != 0 {
				return false
			}
			break
		}
		block[k] = new
		k += 1
	}
	if scan.ends > 0 {
		for ; k <= scan.to; k += 1 {
			if block[k] != 0 {
				refine(d, &block[k], one)
			}
		}
		scan.ends -= 1
	}
	return true
}