package tools

import "lib:inflate"
import "lib:proto"

// gzip: one file after another becomes a member of its own. Services 7.9

gzip :: proc "contextless" () {
	for file_next() {
		header := inflate.GZIP_HEADER
		put(header[:])
		crc, count := pack_next()
		put_little(crc, 4)
		put_little(u32(count), 4) // only its low bits. RFC 1952, 2.3.1
	}
}

gunzip :: proc "contextless" () {
	left := inflate.UNPACKED_BYTES_MOST
	for file_next() {
		@(static) count: int
		count = 0
		trouble := inflate.gzip_inflate(more, left, proc "contextless" (chunk: []u8) -> string {
			put(chunk)
			count += len(chunk)
			return ""
		})
		if trouble != "" {
			fail(file_title(), ": ", trouble)
		}
		left -= count
	}
}

more :: proc "contextless" () -> []u8 {
	data, _ := chunk_next()
	return data
}

// Puts out the rest of the file, packed.
pack_next :: proc "contextless" () -> (crc: u32, count: int) {
	inflate.deflate_begin(put_packed)
	for data in chunk_next() {
		crc = inflate.crc_32(data, crc)
		count += len(data)
		inflate.deflate_put(data)
	}
	inflate.deflate_end()
	return
}

put_packed :: proc "contextless" (bytes: []u8) -> bool {
	put(bytes)
	return true
}

put_little :: proc "contextless" (value: u32, bytes: uint) {
	for i in 0 ..< bytes {
		put({u8(value >> (8 * i))})
	}
}
#assert(proto.PIPE_BYTES <= WORK_BYTES - REST_AT)
