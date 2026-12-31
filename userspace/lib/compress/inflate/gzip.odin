#+vet !unused-procedures
package inflate

import "../../checksum"

// The gzip format, [spec:rfc-1952]: one or more members, each a header, a DEFLATE stream, a CRC-32 and a length.

@(private)
GZIP_MAGIC :: "\x1f\x8b\x08" // with the compression method, as 8 is the only one. [spec:rfc-1952#2.3.1]

@(rodata)
GZIP_HEADER := [10]u8{0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 255} // for writing: without a name or time, and with an unknown system

// Reads a little-endian number. [spec:rfc-1952#2.1]
@(private)
number_read :: proc "contextless" (d: ^Decoder, bytes: uint) -> (value: u32) {
	for i in 0 ..< bytes {
		value |= bits_read(d, 8) << (8 * i)
	}
	return
}

// [spec:rfc-1952#2.3] and [spec:rfc-1952#2.3.1]
@(private)
gzip_header_read :: proc "contextless" (d: ^Decoder) {
	header_byte :: proc "contextless" (d: ^Decoder) -> u8 {
		b := [1]u8{u8(bits_read(d, 8))}
		d.checksum = checksum.crc32(b[:], d.checksum)
		return b[0]
	}
	d.checksum = 0
	fixed: [10]u8
	for &b in fixed {
		b = header_byte(d)
	}
	if string(fixed[:3]) != GZIP_MAGIC {
		note(d, .Trailing_Data if d.is_last else .Not_Gzip) // is_last is only set after a first member
	}
	flags := fixed[3]
	if flags & 0xE0 != 0 {
		note(d, .Bad_Header)
	}
	if flags & 4 != 0 { // extra fields
		length := int(header_byte(d))
		length |= int(header_byte(d)) << 8
		for i := 0; i < length && d.error == .None; i += 1 {
			header_byte(d)
		}
	}
	for flag in ([2]u8{8, 16}) { // skip the name and the comment, both 0-terminated
		for flags & flag != 0 && d.error == .None && header_byte(d) != 0 {}
	}
	if flags & 2 != 0 {
		sum := d.checksum & 0xFFFF
		if number_read(d, 2) != sum {
			note(d, .Bad_Header)
		}
	}
}
