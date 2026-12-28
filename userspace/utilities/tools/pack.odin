package tools

import "lib:checksum"
import "lib:compress/inflate"
import "lib:ipc"

// gzip: one file after another becomes a member of its own. Services 7.9

// Also for zip and unzip, as a task runs one utility
g_decoder: inflate.Decoder
g_encoder: inflate.Encoder

gzip :: proc "contextless" () {
	for file_next() {
		put(inflate.GZIP_HEADER[:])
		crc, count := pack_next()
		end: [8]u8
		number_store(end[0:], crc, 4)
		number_store(end[4:], u32(count), 4) // only its low bits. RFC 1952, 2.3.1
		put(end[:])
	}
}

gunzip :: proc "contextless" () {
	left := inflate.UNPACKED_BYTES_MOST
	for file_next() {
		inflate.decode_begin(&g_decoder, .Gzip, nil, left, more)
		for chunk in inflate.decode_next(&g_decoder) {
			put(chunk)
		}
		if g_decoder.error != .None {
			fail(file_title(), ": ", inflate.error_text(g_decoder.error))
		}
		left -= g_decoder.written
	}
}

more :: proc "contextless" (_: rawptr) -> []u8 {
	data, _ := chunk_next()
	return data
}

// Puts out the rest of the file, packed.
pack_next :: proc "contextless" () -> (crc: u32, count: int) {
	inflate.encode_begin(&g_encoder, put_packed)
	for data in chunk_next() {
		crc = checksum.crc32(data, crc)
		count += len(data)
		inflate.encode_put(&g_encoder, data)
	}
	inflate.encode_end(&g_encoder)
	return
}

put_packed :: proc "contextless" (_: rawptr, bytes: []u8) -> bool {
	put(bytes)
	return true
}

#assert(ipc.PIPE_BYTES <= WORK_BYTES - REST_AT)

number_store :: proc "contextless" (at: []u8, value: u32, bytes: uint) {
	for i in 0 ..< bytes {
		at[i] = u8(value >> (8 * i))
	}
}
