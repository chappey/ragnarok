#+vet !unused-procedures
/*
Decompresses Zstandard, RFC 8878, a common format of archives. As in lib:compress/inflate, input and output are streams, and
the caller provides all memory: the Decoder, and a ring buffer with the last output, which matches copy from. Dictionaries
are not supported.

  zstd.odin       frames and blocks, and writing the output
  sequences.odin  the content of a compressed block
  entropy.odin    Huffman and FSE codes
  hash.odin       the checksum
*/
package zstd

import "base:intrinsics"

CHUNK_BYTES :: 32768 // our choice: output per call of decode_next
RING_BYTES  :: 1 << 23 // the largest window that https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.1.2 recommends to support
BLOCK_MOST  :: 128 << 10 // the most output of a block. https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.2.4

Error :: enum u8 {
	None,
	Bad_Data,
	Truncated,
	Too_Long, // more than the limit
	No_Memory, // the window is larger than the ring
	Dictionary, // the stream needs one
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

// Returns the next piece of the input, which has to stay valid until the next call. An empty one means the end.
Read :: proc "contextless" (user_ptr: rawptr) -> []u8

// The state of decompressing one stream. About 270 KiB, so keep it in a global or allocate it: it is too large for the stack.
Decoder :: struct {
	// Results, valid once decode_next has returned false
	error:        Error, // the first error found
	written:      int, // bytes of output
	taken:        int, // bytes of input

	stage:        enum u8 {Frame, Block, Raw, Rle, Sequence, Literals, Copy, Frame_End, Ended},
	limit:        int, // the most bytes of output
	hash:         Hash, // of this frame's output
	hashed:       int, // bytes of output that `hash` covers so far

	// The current frame. A stream can have several, which are independent
	has_frame:    bool, // there was at least one frame
	has_checksum: bool,
	size:         int, // of its output, or -1 if unknown
	start:        int, // where its output begins. That is always written to the start of the ring
	window:       int, // the greatest distance of a match
	repeats:      [3]int, // recent distances, which have short codes
	has_huffman:  bool, // an earlier block had a Huffman code, so later ones can use it again
	has_codes:    bit_set[Code_Kind], // the same for `codes`

	// The current block
	is_last:      bool,
	left:         int, // bytes left of a Raw or Rle block. For a compressed one, how much more output is allowed
	value:        u8, // the byte that an Rle block repeats
	sequences:    int, // not yet read
	states:       [Code_Kind]u32, // of the FSE decoders: an index in Code.cells
	stream:       Bits, // the sequences
	literals:     []u8, // not yet written
	inserts:      int, // literals left of this sequence
	copies:       int, // bytes left to copy after them
	distance:     int,

	input:        []u8, // the current piece
	at:           int, // the next byte of it
	read:         Read, // returns the next piece. nil after the end
	user_ptr:     rawptr,
	ring:         []u8,

	huffman:      [1 << HUFFMAN_BITS_MOST]Huffman_Cell, // by the next bits
	huffman_bits: uint, // the longest code, and so the number of bits for `huffman`
	codes:        [Code_Kind]Code,
	block:        [BLOCK_MOST + PAD]u8, // a whole compressed block, as most of it is read backwards
	unpacked:     [BLOCK_MOST]u8, // its literals, if they are compressed
}

/*
Starts to decompress `input`, followed by all pieces that `read` returns. More than `limit` bytes of output are an error.
The size of the ring must be a power of two. With RING_BYTES it is large enough for all usual streams. A Decoder can be
reused at any time.

	zstd.decode_begin(&g_decoder, nil, ring, limit, read)
	for chunk in zstd.decode_next(&g_decoder) {}
	if g_decoder.error != .None {} // then the chunks before cannot be trusted either
*/
decode_begin :: proc "contextless" (d: ^Decoder, input, ring: []u8, limit: int, read: Read = nil, user_ptr: rawptr = nil) {
	d.error, d.stage, d.has_frame = .None, .Frame, false
	d.written, d.taken, d.start, d.hashed, d.limit = 0, 0, 0, 0, limit
	d.input, d.at, d.read, d.user_ptr = input, 0, read, user_ptr
	d.ring = ring
	if len(ring) < 2 * CHUNK_BYTES || len(ring) & (len(ring) - 1) != 0 {
		note(d, .No_Memory)
	}
}

// Returns the next chunk of output, valid until the next call. Not ok at the end or after an error: check `d.error` then.
// All chunks but the last of a frame have CHUNK_BYTES. Output from before an error is still returned.
decode_next :: proc "contextless" (d: ^Decoder) -> (chunk: []u8, ok: bool) {
	from := d.written
	end := min(from + CHUNK_BYTES, d.limit)
	for d.error == .None && d.stage != .Ended && d.written < from + CHUNK_BYTES {
		#partial switch d.stage {
		case .Raw, .Rle, .Literals, .Copy: // more output follows
			if d.written == d.limit {
				note(d, .Too_Long)
				continue
			}
		}
		switch d.stage {
		case .Frame:
			if d.written > from { // return this first, as the next frame starts at the beginning of the ring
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

// Keeps only the first error, as later ones are usually consequences of it.
@(private)
note :: proc "contextless" (d: ^Decoder, error: Error) {
	if d.error == .None {
		d.error = error
	}
}

// Returns up to `count` bytes of input, as many as the current piece has. Empty only at the end of the input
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

// Reads a little-endian number of up to 8 bytes.
@(private)
number_read :: proc "contextless" (d: ^Decoder, bytes: int) -> u64 {
	data: [8]u8
	input_read(d, data[:bytes])
	return u64(transmute(u64le)data)
}

// Reads the header of a frame, or skips a frame with user data, or notices the end of the stream.
// https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.1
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
	if window > u64(len(d.ring)) {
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

// Checks the size and checksum of a frame. https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1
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

// Adds the output since the last call to the checksum. That is a whole chunk, or less at the end of a frame, so hash_put always
// gets a multiple of 32 bytes before the last call.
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
	for &b in d.ring[(d.written - d.start) & (len(d.ring) - 1):][:count] {
		b = d.value
	}
	d.written += count
	d.left -= count
	if d.left == 0 {
		block_end(d)
	}
}

// Writes the literals of a sequence, or those after the last sequence.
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

// Goes on after the literals of a sequence, or after the last literals of a block.
@(private)
insert_end :: #force_inline proc "contextless" (d: ^Decoder) {
	if d.copies > 0 {
		if d.distance > min(d.window, d.written - d.start) {
			note(d, .Bad_Data)
			return
		}
		d.stage = .Copy
	} else {
		block_end(d) // a sequence always copies at least 3 bytes, so these were the last literals
	}
}

// Copies the match of a sequence. Its source can overlap the output, which then repeats: a distance of 1 repeats one byte.
// https://www.rfc-editor.org/rfc/rfc8878.html#section-3.1.1.4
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
