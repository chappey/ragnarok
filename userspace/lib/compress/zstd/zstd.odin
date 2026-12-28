#+vet !unused-procedures
/*
Decompresses Zstandard, RFC 8878, which some sites and many archives are packed with. As lib:compress/brotli: the caller owns the
state and the ring, pulls the output in chunks, and gives the input piece by piece or at once.
*/
package zstd

import "base:intrinsics"

CHUNK_BYTES :: 32768 // our choice: of the output at a time
RING_LEAST  :: 2 * CHUNK_BYTES
RING_MOST   :: 1 << 23 // https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.1.2 recommends to take 8 MiB
BLOCK_MOST  :: 128 << 10 // https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.2.4

Error :: enum u8 {
	None,
	Bad_Data,
	Truncated,
	Too_Long, // more than the limit
	No_Memory, // the ring did not grow, or would have to be larger than RING_MOST
	Dictionary, // it needs one, which we do not have
}

error_text :: proc "contextless" (error: Error) -> string {
	switch error {
	case .None:       return ""
	case .Bad_Data:   return "the compressed data is damaged"
	case .Truncated:  return "the compressed data breaks off"
	case .Too_Long:   return "it unpacks to too much"
	case .No_Memory:  return "it takes too much memory to unpack"
	case .Dictionary: return "it needs a dictionary to unpack"
	}
	return "an unknown error"
}

// Gives the next piece of the input, which is valid until the next call. An empty one is the end.
Read :: proc "contextless" (user_ptr: rawptr) -> []u8

// Gives a ring of that many bytes that begins with all of the old one, or nil.
Grow :: proc "contextless" (user_ptr: rawptr, ring: []u8, bytes: int) -> []u8

// One stream that is being read. Some 270 KiB: never on the stack.
Decoder :: struct {
	// For the caller, once there are no more chunks
	error:        Error, // the first thing found wrong; it ends all loops
	written:      int, // bytes of the output
	taken:        int, // bytes of the input

	stage:        enum u8 {Frame, Block, Raw, Rle, Sequence, Literals, Copy, Frame_End, Ended},
	limit:        int, // of the output
	hash:         Hash, // of this frame
	hashed:       int, // so much of the output is in it

	// Of the frame
	has_frame:    bool, // there was one
	has_checksum: bool,
	size:         int, // of its output, or -1 if it does not say
	start:        int, // where its output begins, which is always at the front of the ring
	window:       int, // how far back a distance reaches
	repeats:      [3]int, // distances, the most recent one first
	has_huffman:  bool, // there was a block with one, and of the others with one too
	has_codes:    bit_set[Code_Kind],

	// Of the block
	is_last:      bool,
	left:         int, // bytes to come of a raw one or of one byte again and again, or that one of sequences may still give
	value:        u8,
	sequences:    int, // to come
	states:       [Code_Kind]u32,
	stream:       Bits,
	literals:     []u8, // that are left
	inserts:      int, // of them to come, before
	copies:       int, // bytes from further back
	distance:     int,

	input:        []u8, // the piece that is being read
	at:           int, // in it
	read:         Read, // for the next one, or nil if that was all
	grow:         Grow,
	user_ptr:     rawptr,
	ring:         []u8,

	huffman:      [1 << HUFFMAN_BITS_MOST]Huffman_Cell,
	huffman_bits: uint,
	codes:        [Code_Kind]Code,
	block:        [BLOCK_MOST + PAD]u8, // as it came, as most of it is read backwards
	unpacked:     [BLOCK_MOST]u8, // literals
}

/*
Unpacks `input`, and then what `read` gives, to at most `limit` bytes. Whatever `d` was used for before is forgotten.
The ring has a power of two of bytes, and RING_LEAST or more. It grows up to the window of the stream.

	zstd.decode_begin(&g_decoder, nil, ring, limit, read, grow)
	for chunk in zstd.decode_next(&g_decoder) {}
	if g_decoder.error != .None {} // and then the chunks were no good
*/
decode_begin :: proc "contextless" (d: ^Decoder, input, ring: []u8, limit: int, read: Read = nil, grow: Grow = nil, user_ptr: rawptr = nil) {
	d.error, d.stage, d.has_frame = .None, .Frame, false
	d.written, d.taken, d.start, d.hashed, d.limit = 0, 0, 0, 0, limit
	d.input, d.at, d.read, d.grow, d.user_ptr = input, 0, read, grow, user_ptr
	d.window = 0
	d.ring = ring
	if len(ring) < RING_LEAST || len(ring) & (len(ring) - 1) != 0 {
		note(d, .No_Memory)
	}
}

// The next chunk of the output, valid until the next call. False once there are no more: look at `d.error` then.
// All but the last of a frame have CHUNK_BYTES, and what was good before an error still comes.
decode_next :: proc "contextless" (d: ^Decoder) -> (chunk: []u8, ok: bool) {
	from := d.written
	// All is still at its own place in a ring that was never full, so it can become larger.
	if d.error == .None && d.stage != .Ended && from - d.start == len(d.ring) && len(d.ring) < d.window {
		ring: []u8
		if d.grow != nil {
			ring = d.grow(d.user_ptr, d.ring, 2 * len(d.ring))
		}
		if len(ring) != 2 * len(d.ring) {
			note(d, .No_Memory)
			return
		}
		d.ring = ring
	}
	end := min(from + CHUNK_BYTES, d.limit)
	for d.error == .None && d.stage != .Ended && d.written < from + CHUNK_BYTES {
		#partial switch d.stage {
		case .Raw, .Rle, .Literals, .Copy: // all of these have something to write
			if d.written == d.limit {
				note(d, .Too_Long)
				continue
			}
		}
		switch d.stage {
		case .Frame:
			if d.written > from { // the next one begins at the front of the ring
				at := (from - d.start) & (len(d.ring) - 1)
				return d.ring[at:][:d.written - from], true
			}
			frame_begin(d)
			from = d.written
		case .Block:     block_begin(d)
		case .Raw:       raw_read(d, end)
		case .Rle:       rle_write(d, end)
		case .Sequence:  sequence_read(d)
		case .Literals:  literals_write(d, end)
		case .Copy:      copy_write(d, end)
		case .Frame_End: frame_end(d)
		case .Ended:
		}
	}
	output_hash(d)
	at := (from - d.start) & (len(d.ring) - 1)
	return d.ring[at:][:d.written - from], d.written > from
}

// Only the first thing found wrong is kept, as the rest tends to follow from it.
@(private)
note :: proc "contextless" (d: ^Decoder, error: Error) {
	if d.error == .None {
		d.error = error
	}
}

// Takes up to `count` bytes that came, and none only if there will be no more.
@(private)
input_take :: proc "contextless" (d: ^Decoder, count: int) -> []u8 {
	if d.at == len(d.input) && d.read != nil {
		d.input, d.at = d.read(d.user_ptr), 0
		if len(d.input) == 0 {
			d.read = nil
		}
	}
	part := d.input[d.at:][:min(count, len(d.input) - d.at)]
	d.at += len(part)
	d.taken += len(part)
	return part
}

@(private)
input_read :: proc "contextless" (d: ^Decoder, into: []u8) -> bool {
	for got := 0; got < len(into); {
		part := input_take(d, len(into) - got)
		if len(part) == 0 {
			note(d, .Truncated)
			return false
		}
		got += copy(into[got:], part)
	}
	return true
}

// At most 8 bytes, the least first
@(private)
number_read :: proc "contextless" (d: ^Decoder, bytes: int) -> u64 {
	data: [8]u8
	input_read(d, data[:bytes])
	return u64(transmute(u64le)data)
}

// https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.1, or a frame to skip, or the end
@(private)
frame_begin :: proc "contextless" (d: ^Decoder) {
	first := input_take(d, 1)
	if len(first) == 0 {
		if d.has_frame {
			d.stage = .Ended
		} else {
			note(d, .Truncated)
		}
		return
	}
	magic := u32(first[0])
	magic |= u32(number_read(d, 3)) << 8
	if d.error != .None {
		return
	}
	if magic & 0xFFFF_FFF0 == 0x184D_2A50 { // https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.2
		for left := int(number_read(d, 4)); left > 0 && d.error == .None; {
			part := input_take(d, left)
			if len(part) == 0 {
				note(d, .Truncated)
			}
			left -= len(part)
		}
		d.has_frame = true
		return
	}
	if magic != 0xFD2F_B528 {
		note(d, .Bad_Data)
		return
	}
	flags := u8(number_read(d, 1))
	is_single := flags & 0x20 != 0
	if flags & 0x08 != 0 { // reserved
		note(d, .Bad_Data)
		return
	}
	window := u64(0)
	if !is_single {
		about := number_read(d, 1)
		base := u64(1) << (10 + about >> 3)
		window = base + base / 8 * (about & 7)
	}
	@(static, rodata)
	ID_BYTES := [4]int{0, 1, 2, 4}
	@(static, rodata)
	SIZE_BYTES := [4]int{0, 2, 4, 8}
	if number_read(d, ID_BYTES[flags & 3]) != 0 {
		note(d, .Dictionary)
		return
	}
	size := u64(0)
	if bytes := SIZE_BYTES[flags >> 6]; bytes > 0 || is_single {
		size = number_read(d, max(bytes, 1)) + (256 if bytes == 2 else 0)
		if is_single {
			window = size
		}
		if size > u64(d.limit - d.written) {
			note(d, .Too_Long)
			return
		}
		d.size = int(size)
	} else {
		d.size = -1
	}
	if window > RING_MOST {
		note(d, .No_Memory)
		return
	}
	d.window = int(window)
	d.has_frame, d.has_checksum = true, flags & 0x04 != 0
	d.start, d.hashed = d.written, d.written
	d.hash = hash_begin()
	d.repeats = {1, 4, 8} // https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.5
	d.has_huffman, d.has_codes = false, {}
	d.stage = .Block
}

// https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1
@(private)
frame_end :: proc "contextless" (d: ^Decoder) {
	output_hash(d)
	if d.size >= 0 && d.written - d.start != d.size {
		note(d, .Bad_Data)
	}
	if d.has_checksum && u32(number_read(d, 4)) != u32(hash_end(&d.hash)) {
		note(d, .Bad_Data)
	}
	d.stage = .Frame
}

// Only the end of a frame may leave something that is not a multiple of 32 bytes, and chunks begin at one.
@(private)
output_hash :: proc "contextless" (d: ^Decoder) {
	if d.has_checksum && d.written > d.hashed {
		at := (d.hashed - d.start) & (len(d.ring) - 1)
		hash_put(&d.hash, d.ring[at:][:d.written - d.hashed])
		d.hashed = d.written
	}
}

// https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.2
@(private)
block_begin :: proc "contextless" (d: ^Decoder) {
	header := int(number_read(d, 3))
	d.is_last = header & 1 != 0
	size := header >> 3
	if d.error != .None {
		return
	}
	if size > min(d.window, BLOCK_MOST) {
		note(d, .Bad_Data)
		return
	}
	switch header >> 1 & 3 {
	case 0:
		d.left, d.stage = size, .Raw
	case 1:
		d.value = u8(number_read(d, 1))
		d.left, d.stage = size, .Rle
	case 2:
		if input_read(d, d.block[:size]) {
			d.left = min(d.window, BLOCK_MOST)
			sequences_begin(d, literals_begin(d, size), size)
		}
		return
	case 3:
		note(d, .Bad_Data)
	}
	if size == 0 {
		block_end(d)
	}
}

@(private)
block_end :: proc "contextless" (d: ^Decoder) {
	d.stage = .Frame_End if d.is_last else .Block
}

@(private)
raw_read :: proc "contextless" (d: ^Decoder, end: int) {
	part := input_take(d, min(d.left, end - d.written))
	if len(part) == 0 {
		note(d, .Truncated)
		return
	}
	copy(d.ring[(d.written - d.start) & (len(d.ring) - 1):], part)
	d.written += len(part)
	d.left -= len(part)
	if d.left == 0 {
		block_end(d)
	}
}

@(private)
rle_write :: proc "contextless" (d: ^Decoder, end: int) {
	count := min(d.left, end - d.written)
	into := d.ring[(d.written - d.start) & (len(d.ring) - 1):][:count]
	intrinsics.mem_zero(raw_data(into), count)
	if d.value != 0 {
		for &b in into {
			b = d.value
		}
	}
	d.written += count
	d.left -= count
	if d.left == 0 {
		block_end(d)
	}
}

// The literals of a sequence, or what is left behind the last one
@(private)
literals_write :: proc "contextless" (d: ^Decoder, end: int) {
	count := min(d.inserts, end - d.written)
	copy(d.ring[(d.written - d.start) & (len(d.ring) - 1):][:count], d.literals)
	d.literals = d.literals[count:]
	d.written += count
	d.inserts -= count
	if d.inserts == 0 {
		insert_end(d)
	}
}

@(private)
insert_end :: #force_inline proc "contextless" (d: ^Decoder) {
	if d.copies > 0 {
		if d.distance > min(d.window, d.written - d.start) {
			note(d, .Bad_Data)
			return
		}
		d.stage = .Copy
	} else {
		block_end(d) // every sequence copies something
	}
}

// https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.4. The bytes can overlap: a distance of 1 repeats one.
@(private)
copy_write :: proc "contextless" (d: ^Decoder, end: int) {
	mask := len(d.ring) - 1
	to := (d.written - d.start) & mask
	from := (to - d.distance) & mask
	count := min(d.copies, end - d.written)
	d.copies -= count
	d.written += count
	done := 0
	if d.distance >= 8 && from + count <= len(d.ring) {
		target, source := raw_data(d.ring[to:]), raw_data(d.ring[from:])
		for ; done + 8 <= count; done += 8 {
			intrinsics.unaligned_store((^u64)(target[done:]), intrinsics.unaligned_load((^u64)(source[done:])))
		}
	}
	for ; done < count; done += 1 {
		d.ring[to + done] = d.ring[(from + done) & mask]
	}
	if d.copies == 0 {
		d.stage = .Sequence
	}
}
