#+vet !unused-procedures
package image

import "lib:inflate"

// Writes a PNG picture: 8 bit RGB, no filter, no interlace. It is compressed as a zlib stream,
// RFC 1950. The picture is given row by row, so it need not be in memory twice.

@(private)
DATA_BYTES :: 32768 // our choice: in one IDAT

// Takes the next bytes of the file, which are valid until it returns. False ends the writing.
Put :: proc "contextless" (bytes: []u8) -> bool

@(private)
g_put: Put
@(private)
g_failed: bool
@(private)
g_chunk: [DATA_BYTES + 12]u8 // length, name, data and CRC. RFC 2083, 3.2
@(private)
g_chunk_count: int // of the data
@(private)
g_adler: [2]u32
@(private)
g_width: int

png_begin :: proc "contextless" (width, height: int, put: Put) {
	g_put, g_failed, g_width = put, false, width
	g_chunk_count, g_adler = 0, {1, 0}
	send(transmute([]u8)string(SIGNATURE))
	number_put(u32(width)) // RFC 2083, 4.1.1
	number_put(u32(height))
	for b in ([5]u8{8, 2, 0, 0, 0}) {
		byte_put(b)
	}
	chunk_send("IHDR")
	byte_put(0x78) // RFC 1950, 2.2: deflate with a window of 32 KiB
	byte_put(0x01)
	inflate.deflate_begin(proc "contextless" (bytes: []u8) -> bool {
		for b in bytes {
			byte_put(b)
		}
		return !g_failed
	})
}

// `row` has a pixel in each word, as 0x00RRGGBB.
png_row :: proc "contextless" (row: []u32) {
	plain_put({0}) // no filter. RFC 2083, 6.1
	for pixel in row[:g_width] {
		plain_put({u8(pixel >> 16), u8(pixel >> 8), u8(pixel)})
	}
}

@(private)
plain_put :: proc "contextless" (bytes: []u8) {
	for b in bytes {
		g_adler[0] = (g_adler[0] + u32(b)) % 65521
		g_adler[1] = (g_adler[1] + g_adler[0]) % 65521
	}
	inflate.deflate_put(bytes)
}

// False if any of it could not be written.
png_end :: proc "contextless" () -> bool {
	inflate.deflate_end()
	number_put(g_adler[1] << 16 | g_adler[0])
	if g_chunk_count > 0 {
		chunk_send("IDAT")
	}
	chunk_send("IEND")
	return !g_failed
}

@(private)
send :: proc "contextless" (bytes: []u8) {
	g_failed = g_failed || !g_put(bytes)
}

@(private)
chunk_send :: proc "contextless" (name: string) {
	count := g_chunk_count
	(^u32be)(raw_data(g_chunk[:4]))^ = u32be(count)
	copy(g_chunk[4:8], name)
	(^u32be)(raw_data(g_chunk[8 + count:][:4]))^ = u32be(inflate.crc_32(g_chunk[4:8 + count]))
	send(g_chunk[:12 + count])
	g_chunk_count = 0
}

@(private)
byte_put :: proc "contextless" (b: u8) {
	g_chunk[8 + g_chunk_count] = b
	g_chunk_count += 1
	if g_chunk_count == DATA_BYTES {
		chunk_send("IDAT")
	}
}

@(private)
number_put :: proc "contextless" (value: u32) {
	for shift := 24; shift >= 0; shift -= 8 {
		byte_put(u8(value >> uint(shift)))
	}
}
