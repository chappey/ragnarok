package inflate

@(private)
g_crc_table: [256]u32

// The CRC-32 of PNG, gzip and ZIP: RFC 1952, 8, and RFC 2083, 15. `before` is that of the bytes in front.
crc_32 :: proc "contextless" (bytes: []u8, before: u32 = 0) -> u32 {
	if g_crc_table[1] == 0 {
		for &entry, n in g_crc_table {
			entry = u32(n)
			for _ in 0 ..< 8 {
				entry = 0xEDB88320 ~ (entry >> 1) if entry & 1 != 0 else entry >> 1
			}
		}
	}
	c := ~before
	for b in bytes {
		c = g_crc_table[u8(c) ~ b] ~ (c >> 8)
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
