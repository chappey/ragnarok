package zstd

// The two parts of a compressed block: the literals, and the sequences. Each sequence is a number of literals to write, followed
// by a match to copy from earlier output. https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.3

// The three numbers of a sequence, each with an FSE code of its own: literals to write, distance and length of the match
// https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.3.2.1
@(private)
Code_Kind :: enum u8 {Literals, Distance, Copy}

@(private, rodata)
SYMBOLS := [Code_Kind]int{.Literals = 36, .Distance = 32, .Copy = 53} // the size of each alphabet

@(private, rodata)
CELL_BITS_MOST := [Code_Kind]uint{.Literals = 9, .Distance = 8, .Copy = 9} // the most for Code.bits

// A symbol for a range of lengths: `base` plus the value of `bits` extra bits
@(private)
Length :: struct {
	base: u32,
	bits: u32,
}

@(private, rodata)
LITERALS_LENGTHS := [36]Length {
	{0, 0}, {1, 0}, {2, 0}, {3, 0}, {4, 0}, {5, 0}, {6, 0}, {7, 0}, {8, 0}, {9, 0}, {10, 0}, {11, 0}, {12, 0}, {13, 0}, {14, 0}, {15, 0},
	{16, 1}, {18, 1}, {20, 1}, {22, 1}, {24, 2}, {28, 2}, {32, 3}, {40, 3}, {48, 4}, {64, 6}, {128, 7}, {256, 8}, {512, 9},
	{1024, 10}, {2048, 11}, {4096, 12}, {8192, 13}, {16384, 14}, {32768, 15}, {65536, 16},
}

@(private, rodata)
COPY_LENGTHS := [53]Length {
	{3, 0}, {4, 0}, {5, 0}, {6, 0}, {7, 0}, {8, 0}, {9, 0}, {10, 0}, {11, 0}, {12, 0}, {13, 0}, {14, 0}, {15, 0}, {16, 0}, {17, 0}, {18, 0},
	{19, 0}, {20, 0}, {21, 0}, {22, 0}, {23, 0}, {24, 0}, {25, 0}, {26, 0}, {27, 0}, {28, 0}, {29, 0}, {30, 0}, {31, 0}, {32, 0}, {33, 0}, {34, 0},
	{35, 1}, {37, 1}, {39, 1}, {41, 1}, {43, 2}, {47, 2}, {51, 3}, {59, 3}, {67, 4}, {83, 4}, {99, 5}, {131, 7}, {259, 8}, {515, 9},
	{1027, 10}, {2051, 11}, {4099, 12}, {8195, 13}, {16387, 14}, {32771, 15}, {65539, 16},
}

// The predefined codes, for blocks that do not bring their own. https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.3.2.2
@(private, rodata)
LITERALS_USUAL := [36]i16 {
	4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1, -1, -1, -1, -1,
}

@(private, rodata)
DISTANCES_USUAL := [29]i16{1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1}

@(private, rodata)
COPIES_USUAL := [53]i16 {
	1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
	1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1, -1, -1,
}

// Decompresses the literals of a block of `size` bytes. Returns the offset of the sequences, or `size` after an error.
// https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.3.1
@(private)
literals_begin :: proc "contextless" (d: ^Decoder, size: int) -> (at: int) {
	d.literals = nil
	bad :: proc "contextless" (d: ^Decoder, size: int) -> int {
		note(d, .Bad_Data)
		return size
	}
	if size < 1 {
		return bad(d, size)
	}
	head := u64(0)
	for i in 0 ..< min(size, 5) {
		head |= u64(d.block[i]) << (8 * uint(i))
	}
	type, format := head & 3, head >> 2 & 3
	if type < 2 {
		count: int
		switch format {
		case 0, 2: at, count = 1, int(head >> 3 & (1 << 5 - 1))
		case 1:    at, count = 2, int(head >> 4 & (1 << 12 - 1))
		case 3:    at, count = 3, int(head >> 4 & (1 << 20 - 1))
		}
		packed := count if type == 0 else 1
		if count > BLOCK_MOST || at + packed > size {
			return bad(d, size)
		}
		if type == 0 {
			d.literals = d.block[at:][:count]
		} else {
			d.literals = d.unpacked[:count]
			for &b in d.literals {
				b = d.block[at]
			}
		}
		return at + packed
	}
	bits: uint
	switch format {
	case 0, 1: at, bits = 3, 10
	case 2:    at, bits = 4, 14
	case 3:    at, bits = 5, 18
	}
	count, packed := int(head >> 4 & (1 << bits - 1)), int(head >> (4 + bits) & (1 << bits - 1))
	if count > BLOCK_MOST || at + packed > size {
		return bad(d, size)
	}
	end := at + packed
	if type == 2 {
		used := huffman_read(d, d.block[at:end])
		if used == 0 {
			return bad(d, size)
		}
		at += used
	} else if !d.has_huffman {
		return bad(d, size)
	}
	d.literals = d.unpacked[:count]
	if format == 0 {
		return end if huffman_unpack(d, at, end, d.literals) else bad(d, size)
	}
	// Four streams, each for a quarter of the literals. https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.3.1.6
	each := (count + 3) / 4
	if end - at < 6 || 3 * each > count {
		return bad(d, size)
	}
	first := at
	at += 6
	for i in 0 ..< 4 {
		next := end
		if i < 3 {
			next = at + int(d.block[first + 2 * i]) + int(d.block[first + 2 * i + 1]) << 8
		}
		if next > end || !huffman_unpack(d, at, next, d.literals[i * each:min((i + 1) * each, count)]) {
			return bad(d, size)
		}
		at = next
	}
	return end
}

// Reads the number of sequences and their codes. https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.3.2.1
@(private)
sequences_begin :: proc "contextless" (d: ^Decoder, from, size: int) {
	if d.error != .None {
		return
	}
	at := from
	d.sequences, d.stage = 0, .Sequence
	if at == size {
		note(d, .Bad_Data)
		return
	}
	first := int(d.block[at])
	bytes := 1 if first < 128 else 2 if first < 255 else 3
	if at + bytes > size {
		note(d, .Bad_Data)
		return
	}
	switch bytes {
	case 1: d.sequences = first
	case 2: d.sequences = (first - 128) << 8 + int(d.block[at + 1])
	case 3: d.sequences = int(d.block[at + 1]) + int(d.block[at + 2]) << 8 + 0x7F00
	}
	at += bytes
	if d.sequences == 0 {
		if at != size {
			note(d, .Bad_Data)
		}
		return
	}
	if at == size || d.block[at] & 3 != 0 {
		note(d, .Bad_Data)
		return
	}
	modes := d.block[at]
	at += 1
	for kind, i in ([?]Code_Kind{.Literals, .Distance, .Copy}) {
		code := &d.codes[kind]
		switch modes >> uint(6 - 2 * i) & 3 {
		case 0:
			switch kind {
			case .Literals: code_make(code, LITERALS_USUAL[:], 6)
			case .Distance: code_make(code, DISTANCES_USUAL[:], 5)
			case .Copy:     code_make(code, COPIES_USUAL[:], 6)
			}
		case 1:
			if at == size || int(d.block[at]) >= SYMBOLS[kind] {
				note(d, .Bad_Data)
				return
			}
			code.bits = 0
			code.cells[0] = {symbol = d.block[at]}
			at += 1
		case 2:
			used := code_read(code, d.block[at:size], SYMBOLS[kind], CELL_BITS_MOST[kind])
			if used == 0 {
				note(d, .Bad_Data)
				return
			}
			at += used
		case 3:
			if kind not_in d.has_codes {
				note(d, .Bad_Data)
				return
			}
		}
		d.has_codes += {kind}
	}
	if !bits_begin(&d.stream, d.block[:], at, size) {
		note(d, .Bad_Data)
		return
	}
	for kind in Code_Kind { // the enum has the order in which the states are stored
		d.states[kind] = u32(bits_read(&d.stream, d.codes[kind].bits))
	}
}

// Reads the next sequence. After the last one, the rest of the literals follows.
// https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.3.2.1.2
@(private)
sequence_read :: proc "contextless" (d: ^Decoder) {
	if d.sequences == 0 { // the rest of the literals
		d.inserts, d.copies = len(d.literals), 0
		if d.inserts > d.left {
			note(d, .Bad_Data)
		} else if d.inserts == 0 {
			block_end(d)
		} else {
			d.stage = .Literals
		}
		return
	}
	d.sequences -= 1
	s := &d.stream
	cells: [Code_Kind]Code_Cell
	for kind in Code_Kind {
		cells[kind] = d.codes[kind].cells[d.states[kind]]
	}
	bits := uint(cells[.Distance].symbol)
	distance := 1 << bits + int(bits_read(s, bits))
	copies := COPY_LENGTHS[cells[.Copy].symbol]
	d.copies = int(copies.base) + int(bits_read(s, uint(copies.bits)))
	inserts := LITERALS_LENGTHS[cells[.Literals].symbol]
	d.inserts = int(inserts.base) + int(bits_read(s, uint(inserts.bits)))
	if d.sequences > 0 {
		for kind in ([?]Code_Kind{.Literals, .Copy, .Distance}) {
			d.states[kind] = u32(cells[kind].base) + u32(bits_read(s, uint(cells[kind].bits)))
		}
	}
	d.left -= d.inserts + d.copies
	if s.left < 0 || d.sequences == 0 && s.left != 0 || d.left < 0 || d.inserts > len(d.literals) {
		note(d, .Bad_Data)
		return
	}
	// 1 to 3 stand for one of the recent distances: https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.5
	r := &d.repeats
	if distance > 3 {
		r^ = {distance - 3, r[0], r[1]}
	} else {
		if d.inserts == 0 {
			distance += 1
		}
		switch distance {
		case 2: r[0], r[1] = r[1], r[0]
		case 3: r^ = {r[2], r[0], r[1]}
		case 4: r^ = {r[0] - 1, r[0], r[1]}
		}
		if r[0] == 0 {
			note(d, .Bad_Data)
			return
		}
	}
	d.distance = r[0]
	if d.inserts > 0 {
		d.stage = .Literals
	} else {
		insert_end(d)
	}
}
