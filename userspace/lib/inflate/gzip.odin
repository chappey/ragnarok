#+vet !unused-procedures
package inflate

// gzip, RFC 1952: one or more members, each of them a DEFLATE stream with a header, a CRC-32 and a length.

@(private)
GZIP_NAME :: "\x1f\x8b\x08" // the only method there is. RFC 1952, 2.3.1

GZIP_HEADER := [10]u8{0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 255} // for writing: no name, no time, no system

// Unpacks all members, one behind the other, and hands on at most `limit` bytes. Returns what is wrong, or "".
// What has been handed on by then is no good if anything was.
gzip_inflate :: proc "contextless" (more: More, limit: int, take: Take) -> string {
	g_stream = {more = more, limit = limit, take = take, check = .Crc_32, over = "it unpacks to too much"}
	s := &g_stream
	for {
		gzip_header(s)
		s.start, s.crc = s.written, 0
		blocks_inflate(s)
		hand_on(s)
		bits_read(s, s.bit_count % 8)
		if number_read(s, 4) != s.crc {
			note(s, "a wrong CRC-32")
		}
		if number_read(s, 4) != u32(s.written - s.start) {
			note(s, "a wrong length")
		}
		if s.trouble != "" || s.bit_count == 0 && !input_left(s) {
			return s.trouble
		}
	}
}

// Whether there is anything behind what was read
@(private)
input_left :: proc "contextless" (s: ^Stream) -> bool {
	bits_read(s, 0)
	return s.bit_count > 0
}

// The least significant byte comes first. RFC 1952, 2.1
@(private)
number_read :: proc "contextless" (s: ^Stream, bytes: uint) -> (value: u32) {
	for i in 0 ..< bytes {
		value |= bits_read(s, 8) << (8 * i)
	}
	return
}

// RFC 1952, 2.3 and 2.3.1
@(private)
gzip_header :: proc "contextless" (s: ^Stream) {
	header_byte :: proc "contextless" (s: ^Stream) -> u8 {
		b := [1]u8{u8(bits_read(s, 8))}
		s.crc = crc_32(b[:], s.crc)
		return b[0]
	}
	s.crc = 0
	fixed: [10]u8
	for &b in fixed {
		b = header_byte(s)
	}
	if string(fixed[:3]) != GZIP_NAME {
		note(s, "not a gzip file" if s.written == 0 else "something else behind the end of the gzip file")
	}
	flags := fixed[3]
	if flags & 0xE0 != 0 {
		note(s, "a gzip header that we do not know")
	}
	if flags & 4 != 0 { // extra fields
		length := int(header_byte(s))
		length |= int(header_byte(s)) << 8
		for i := 0; i < length && s.trouble == ""; i += 1 {
			header_byte(s)
		}
	}
	for flag in ([2]u8{8, 16}) { // a name and a comment, each with a 0 behind it
		for flags & flag != 0 && s.trouble == "" && header_byte(s) != 0 {}
	}
	if flags & 2 != 0 {
		sum := s.crc & 0xFFFF
		if number_read(s, 2) != sum {
			note(s, "a wrong CRC in the gzip header")
		}
	}
}

// What was packed, by itself, as in a ZIP file. Returns its CRC-32 and its length, the length of the input
// that it needed, and what is wrong, or "".
raw_inflate :: proc "contextless" (more: More, limit: int, take: Take) -> (crc: u32, written, taken: int, trouble: string) {
	g_stream = {more = more, limit = limit, take = take, check = .Crc_32, over = "more data than there should be"}
	s := &g_stream
	blocks_inflate(s)
	hand_on(s)
	return s.crc, s.written, s.taken - int(s.bit_count / 8), s.trouble
}
