#+vet !unused-procedures
package image

import "../inflate"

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
g_adler: u32
@(private)
g_encoder: inflate.Encoder
@(private)
g_width: int

png_begin :: proc "contextless" (width, height: int, put: Put) {
	g_put, g_failed, g_width = put, false, width
	g_chunk_count, g_adler = 0, 1
	send(transmute([]u8)string(SIGNATURE))
	number_put(u32(width)) // RFC 2083, 4.1.1
	number_put(u32(height))
	for b in ([5]u8{8, 2, 0, 0, 0}) {
		byte_put(b)
	}
	chunk_send("IHDR")
	byte_put(0x78) // RFC 1950, 2.2: deflate with a window of 32 KiB
	byte_put(0x01)
	inflate.encode_begin(&g_encoder, proc "contextless" (_: rawptr, bytes: []u8) -> bool {
		for b in bytes {
			byte_put(b)
		}
		return !g_failed
	})
}

// `row` has a pixel in each word, as 0x00RRGGBB.
png_row :: proc "contextless" (row: []u32) {
	plain: [3 * 1024 + 1]u8 // its first byte is for no filter. RFC 2083, 6.1
	count := 1
	for pixel in row[:g_width] {
		if count + 3 > len(plain) {
			plain_put(plain[:count])
			count = 0
		}
		plain[count], plain[count + 1], plain[count + 2] = u8(pixel >> 16), u8(pixel >> 8), u8(pixel)
		count += 3
	}
	plain_put(plain[:count])
}

@(private)
plain_put :: proc "contextless" (bytes: []u8) {
	g_adler = inflate.adler_32(bytes, g_adler)
	inflate.encode_put(&g_encoder, bytes)
}

// False if any of it could not be written.
png_end :: proc "contextless" () -> bool {
	inflate.encode_end(&g_encoder)
	number_put(g_adler)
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
