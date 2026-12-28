package inflate

import "base:intrinsics"

@(private)
g_crc_table: [8][256]u32 // of a byte, and of one with so many zeroes behind it

/*
The CRC-32 of PNG, gzip and ZIP: RFC 1952, 8, and RFC 2083, 15. `before` is that of the bytes in front. Eight bytes at a
time: the sum is linear, so that of all eight is made of that of each by itself, with as many zeroes behind it as there
are other bytes.
*/
crc_32 :: proc "contextless" (bytes: []u8, before: u32 = 0) -> u32 {
	if g_crc_table[7][255] == 0 { // which is the last to be made
		for &entry, n in g_crc_table[0] {
			c := u32(n)
			for _ in 0 ..< 8 {
				c = 0xEDB88320 ~ (c >> 1) if c & 1 != 0 else c >> 1
			}
			entry = c
		}
		for i in 1 ..< 8 {
			for n in 0 ..< 256 {
				c := g_crc_table[i - 1][n]
				g_crc_table[i][n] = g_crc_table[0][u8(c)] ~ c >> 8
			}
		}
	}
	c := ~before
	rest := bytes
	for ; len(rest) >= 8; rest = rest[8:] {
		x := u64(intrinsics.unaligned_load((^u64le)(raw_data(rest)))) ~ u64(c)
		c = 0
		for i in 0 ..< uint(8) {
			c ~= g_crc_table[7 - i][u8(x >> (i * 8))]
		}
	}
	for b in rest {
		c = g_crc_table[0][u8(c) ~ b] ~ (c >> 8)
	}
	return ~c
}

// The Adler-32 of zlib: RFC 1950, 2.2. `before` is that of the bytes in front. 64 bits hold the sums of up to
// 256 MiB, so one modulo for all of `bytes` is enough.
adler_32 :: proc "contextless" (bytes: []u8, before: u32 = 1) -> u32 {
	a, b := u64(before & 0xFFFF), u64(before >> 16)
	for x in bytes {
		a += u64(x)
		b += a
	}
	return u32(b % 65521) << 16 | u32(a % 65521)
}
