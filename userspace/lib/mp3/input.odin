package mp3

import "base:intrinsics"

// The file, through a window that moves over it, and bits from the highest down.

// Fills `into` with what is in the file from `offset` on, and returns how much that was: less than there is
// room for if it likes, and nothing only at the end or if the file cannot be read.
Read :: #type proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> int

@(private)
INPUT_BYTES :: 128 * 1024 // our choice: twice what a program can read at once, as each read takes about as long
@(private)
CHUNK_LEAST :: 8 * 1024 // our choice: whoever looks at a few places does not need more. Doubles as long as it goes on

@(private)
SECTOR :: 4096 // our choice: from a multiple of it a disk is read in one go, and from elsewhere each sector by itself

@(private)
Input :: struct {
	read:     Read,
	user_ptr: rawptr,
	base:     u64, // where `bytes` begins in the file
	count:    int, // of them
	chunk:    int, // what the next read asks for, or 0 before the first
	bytes:    [INPUT_BYTES]u8,
}

// The bytes from there on, or fewer at the end of the file. They stay only until the next call.
@(private)
input_look :: proc "contextless" (f: ^Input, place: u64, count: int) -> []u8 {
	if end := f.base + u64(f.count); place < f.base || place > end || f.chunk == 0 {
		if f.chunk == 0 || place < end || place - end > CHUNK_LEAST { // it goes on somewhere else, and not only behind a frame
			f.chunk = CHUNK_LEAST
		}
		f.base, f.count = place / SECTOR * SECTOR, 0
	}
	at := int(place - f.base)
	for f.count - at < count {
		if len(f.bytes) - f.count < f.chunk && at > 0 {
			copy(f.bytes[:], f.bytes[at:f.count])
			f.base += u64(at)
			f.count -= at
			at = 0
		}
		room := f.bytes[f.count:]
		got := clamp(f.read(f.user_ptr, f.base + u64(f.count), room[:min(len(room), f.chunk)]), 0, len(room))
		if got == 0 {
			break
		}
		f.count += got
		f.chunk = min(2 * f.chunk, INPUT_BYTES / 2)
	}
	end := min(at + count, f.count)
	return f.bytes[min(at, end):end]
}

@(private)
Bits :: struct {
	bytes: []u8,
	at:    int, // in bits
}

// Takes up to 24 bits. Behind the end they are all 0.
@(private)
bits_take :: proc "contextless" (b: ^Bits, count: int) -> int {
	word: u32
	first := b.at / 8
	for i in 0 ..< 4 {
		word = word << 8 | (u32(b.bytes[first + i]) if first + i < len(b.bytes) else 0)
	}
	value := word << uint(b.at % 8) >> uint(32 - count) if count > 0 else 0
	b.at += count
	return int(value)
}

@(private)
load_u32be :: #force_inline proc "contextless" (bytes: []u8) -> u32 {
	return u32(intrinsics.unaligned_load((^u32be)(raw_data(bytes[:4]))))
}