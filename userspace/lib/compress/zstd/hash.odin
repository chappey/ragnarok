package zstd

import "base:intrinsics"

// XXH64 with the seed 0, of which the checksum of a frame is the low half.
// https://github.com/Cyan4973/xxHash/blob/dev/doc/xxhash_spec.md#xxh64-algorithm-description

@(private)
Hash :: struct {
	lanes: [4]u64,
	bytes: u64,
	rest:  [32]u8, // what did not fill all four lanes, which only the end may leave
}

@(private, rodata)
PRIMES := [5]u64{0x9E3779B185EBCA87, 0xC2B2AE3D27D4EB4F, 0x165667B19E3779F9, 0x85EBCA77C2B2AE63, 0x27D4EB2F165667C5}

@(private)
hash_begin :: proc "contextless" () -> Hash {
	return {lanes = {PRIMES[0] + PRIMES[1], PRIMES[1], 0, 0 - PRIMES[0]}}
}

@(private)
rotated :: #force_inline proc "contextless" (value: u64, bits: uint) -> u64 {
	return value << bits | value >> (64 - bits)
}

@(private)
hash_round :: #force_inline proc "contextless" (lane, value: u64) -> u64 {
	return rotated(lane + value * 0xC2B2AE3D27D4EB4F, 31) * 0x9E3779B185EBCA87
}

// All but the last call give a multiple of 32 bytes.
@(private)
hash_put :: proc "contextless" (h: ^Hash, data: []u8) {
	h.bytes += u64(len(data))
	rest := data
	lanes := h.lanes
	for ; len(rest) >= 32; rest = rest[32:] {
		words := intrinsics.unaligned_load((^[4]u64le)(raw_data(rest)))
		#unroll for i in 0 ..< 4 {
			lanes[i] = hash_round(lanes[i], u64(words[i]))
		}
	}
	h.lanes = lanes
	copy(h.rest[:], rest)
}

@(private)
hash_end :: proc "contextless" (h: ^Hash) -> u64 {
	l := h.lanes
	value := PRIMES[4]
	if h.bytes >= 32 {
		value = rotated(l[0], 1) + rotated(l[1], 7) + rotated(l[2], 12) + rotated(l[3], 18)
		for lane in l {
			value = (value ~ hash_round(0, lane)) * PRIMES[0] + PRIMES[3]
		}
	}
	value += h.bytes
	rest := h.rest[:h.bytes % 32]
	for ; len(rest) >= 8; rest = rest[8:] {
		word := u64(intrinsics.unaligned_load((^u64le)(raw_data(rest))))
		value = rotated(value ~ hash_round(0, word), 27) * PRIMES[0] + PRIMES[3]
	}
	if len(rest) >= 4 {
		word := u64(intrinsics.unaligned_load((^u32le)(raw_data(rest))))
		value = rotated(value ~ word * PRIMES[0], 23) * PRIMES[1] + PRIMES[2]
		rest = rest[4:]
	}
	for b in rest {
		value = rotated(value ~ u64(b) * PRIMES[4], 11) * PRIMES[0]
	}
	value = (value ~ value >> 33) * PRIMES[1]
	value = (value ~ value >> 29) * PRIMES[2]
	return value ~ value >> 32
}
