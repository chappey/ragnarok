#+vet !unused-procedures
// Checksums and hashes that are fast but keep nobody from forging them. For that there is lib:crypto/hash.
package checksum

import "base:intrinsics"
import "../strings"

@(private)
g_crc_table: [8][256]u32 // of a byte followed by 0 to 7 zero bytes

/*
The CRC-32 of PNG, gzip and ZIP: RFC 1952, 8, and RFC 2083, 15. `before` is the sum of the preceding bytes. Takes eight
bytes at a time (slicing-by-8): a CRC is linear, so each byte can be looked up by itself and the results combined.
*/
// [spec:rfc-1952#8] [spec:rfc-2083#15]
crc32 :: proc "contextless" (bytes: []u8, before: u32 = 0) -> u32 {
	if g_crc_table[7][255] == 0 { // the last entry to be filled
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

// The Adler-32 of zlib: [spec:rfc-1950#2.2]. `before` is the sum of the preceding bytes. 64 bits hold the sums of up to
// 256 MiB, so one modulo for all of `bytes` is enough.
adler32 :: proc "contextless" (bytes: []u8, before: u32 = 1) -> u32 {
	a, b := u64(before & 0xFFFF), u64(before >> 16)
	for x in bytes {
		a += u64(x)
		b += a
	}
	return u32(b % 65521) << 16 | u32(a % 65521)
}

// -- FNV-1a: http://www.isthe.com/chongo/tech/comp/fnv/. For tables whose names nobody chooses to collide --

FNV32 :: u32(0x811C9DC5) // the hash of no bytes
FNV64 :: u64(0xCBF29CE484222325)

FNV32_PRIME :: 0x01000193
FNV64_PRIME :: 0x100000001B3

// `before` is the hash of the preceding text.
fnv32a :: proc "contextless" (text: string, before := FNV32) -> u32 {
	hash := before
	for i in 0 ..< len(text) {
		hash = (hash ~ u32(text[i])) * FNV32_PRIME
	}
	return hash
}

fnv64a :: proc "contextless" (text: string, before := FNV64) -> u64 {
	hash := before
	for i in 0 ..< len(text) {
		hash = (hash ~ u64(text[i])) * FNV64_PRIME
	}
	return hash
}

// The same for all texts that strings.equal_fold calls equal
fnv32a_fold :: proc "contextless" (text: string) -> u32 {
	hash := FNV32
	for i in 0 ..< len(text) {
		hash = (hash ~ u32(strings.lower(text[i]))) * FNV32_PRIME
	}
	return hash
}

fnv64a_fold :: proc "contextless" (text: string, before := FNV64) -> u64 {
	hash := before
	for i in 0 ..< len(text) {
		hash = (hash ~ u64(strings.lower(text[i]))) * FNV64_PRIME
	}
	return hash
}
