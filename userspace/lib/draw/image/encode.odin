#+vet !unused-procedures
package image

import "../../checksum"
import "../../compress/inflate"

// Writes a PNG picture: 8 bit RGB, no filter, no interlace. It is compressed as a zlib stream,
// [spec:rfc-1950]. The picture is given row by row, so it need not be in memory twice.

@(private)
DATA_BYTES :: 32768 // our choice: in one IDAT

// One picture that is being written. Some 360 KiB: a global, or memory of its own, and never on the stack.
Encoder :: struct {
	write:       inflate.Write, // takes the next bytes of the file, valid until it returns. False ends the writing
	user_ptr:    rawptr,
	failed:      bool,
	width:       int,
	alpha:       bool,
	adler:       u32,
	chunk_count: int, // of the data
	chunk:       [DATA_BYTES + 12]u8, // length, name, data and CRC. [spec:rfc-2083#3.2]
	stream:      inflate.Encoder,
}

// `e` needs no zeroes, and whatever it was used for before is forgotten.
png_begin :: proc "contextless" (e: ^Encoder, width, height: int, write: inflate.Write, user_ptr: rawptr = nil, alpha := false) {
	e.write, e.user_ptr, e.failed = write, user_ptr, false
	e.width, e.alpha, e.adler, e.chunk_count = width, alpha, 1, 0
	send(e, transmute([]u8)string(SIGNATURE))
	number_put(e, u32(width)) // [spec:rfc-2083#4.1.1]
	number_put(e, u32(height))
	for b in ([5]u8{8, 6 if alpha else 2, 0, 0, 0}) {
		byte_put(e, b)
	}
	chunk_send(e, "IHDR")
	byte_put(e, 0x78) // [spec:rfc-1950#2.2]: deflate with a window of 32 KiB
	byte_put(e, 0x01)
	inflate.encode_begin(&e.stream, packed_put, e, .Fast)
}

@(private)
packed_put :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
	e := (^Encoder)(user_ptr)
	for b in bytes {
		byte_put(e, b)
	}
	return !e.failed
}

// `row` has a pixel in each word, as 0xAARRGGBB. Without `alpha` its first byte does not count.
png_row :: proc "contextless" (e: ^Encoder, row: []u32) {
	plain: [4 * 1024 + 1]u8 // its first byte is for no filter. [spec:rfc-2083#6.1]
	count := 1
	for pixel in row[:e.width] {
		if count + 4 > len(plain) {
			plain_put(e, plain[:count])
			count = 0
		}
		plain[count], plain[count + 1], plain[count + 2] = u8(pixel >> 16), u8(pixel >> 8), u8(pixel)
		count += 3
		if e.alpha {
			plain[count] = u8(pixel >> 24)
			count += 1
		}
	}
	plain_put(e, plain[:count])
}

@(private)
plain_put :: proc "contextless" (e: ^Encoder, bytes: []u8) {
	e.adler = checksum.adler32(bytes, e.adler)
	inflate.encode_put(&e.stream, bytes)
}

// False if any of it could not be written.
png_end :: proc "contextless" (e: ^Encoder) -> bool {
	inflate.encode_end(&e.stream)
	number_put(e, e.adler)
	if e.chunk_count > 0 {
		chunk_send(e, "IDAT")
	}
	chunk_send(e, "IEND")
	return !e.failed
}

@(private)
send :: proc "contextless" (e: ^Encoder, bytes: []u8) {
	e.failed = e.failed || !e.write(e.user_ptr, bytes)
}

@(private)
chunk_send :: proc "contextless" (e: ^Encoder, name: string) {
	count := e.chunk_count
	(^u32be)(raw_data(e.chunk[:4]))^ = u32be(count)
	copy(e.chunk[4:8], name)
	(^u32be)(raw_data(e.chunk[8 + count:][:4]))^ = u32be(checksum.crc32(e.chunk[4:8 + count]))
	send(e, e.chunk[:12 + count])
	e.chunk_count = 0
}

@(private)
byte_put :: proc "contextless" (e: ^Encoder, b: u8) {
	e.chunk[8 + e.chunk_count] = b
	e.chunk_count += 1
	if e.chunk_count == DATA_BYTES {
		chunk_send(e, "IDAT")
	}
}

@(private)
number_put :: proc "contextless" (e: ^Encoder, value: u32) {
	for shift := 24; shift >= 0; shift -= 8 {
		byte_put(e, u8(value >> uint(shift)))
	}
}
