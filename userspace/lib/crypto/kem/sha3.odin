// SHA-3 and SHAKE. [spec:fips-202]. The caller owns the state. Services 25.1 [doc:services/25#25]
package kem

Sponge :: struct {
	lanes:     [25]u64, // lane x, y is at x + 5y. [spec:fips-202#3.1.2]
	rate:      int, // bytes that go in or come out between two permutations
	at:        int, // of those, so far
	suffix:    u8, // the bits that tell the functions apart, and the first one of the padding. [spec:fips-202#B.2]
	squeezing: bool, // nothing more goes in
}

// [spec:fips-202#6.1] and [spec:fips-202#6.2]
sha3_256_begin :: proc "contextless" (s: ^Sponge) {
	s^ = {rate = 136, suffix = 0x06}
}

sha3_512_begin :: proc "contextless" (s: ^Sponge) {
	s^ = {rate = 72, suffix = 0x06}
}

shake_128_begin :: proc "contextless" (s: ^Sponge) {
	s^ = {rate = 168, suffix = 0x1F}
}

shake_256_begin :: proc "contextless" (s: ^Sponge) {
	s^ = {rate = 136, suffix = 0x1F}
}

// [spec:fips-202#4]
sponge_add :: proc "contextless" (s: ^Sponge, data: []u8) {
	state := ([^]u8)(&s.lanes)
	for b in data {
		state[s.at] ~= b
		s.at += 1
		if s.at == s.rate {
			keccak(&s.lanes)
			s.at = 0
		}
	}
}

// The next bytes of the result. SHA-3 has 32 or 64 of them, and SHAKE as many as anybody wants.
sponge_take :: proc "contextless" (s: ^Sponge, out: []u8) {
	state := ([^]u8)(&s.lanes)
	if !s.squeezing {
		s.squeezing = true
		state[s.at] ~= s.suffix
		state[s.rate - 1] ~= 0x80 // [spec:fips-202#5.1]
		s.at = s.rate
	}
	for &b in out {
		if s.at == s.rate {
			keccak(&s.lanes)
			s.at = 0
		}
		b = state[s.at]
		s.at += 1
	}
}

@(private = "file")
rotate_left :: #force_inline proc "contextless" (x: u64, count: uint) -> u64 {
	return x << count | x >> (64 - count) // never by 0 here
}

// KECCAK-p[1600, 24]. [spec:fips-202#3.3]
@(private = "file")
keccak :: proc "contextless" (a: ^[25]u64) {
	for constant in ROUND_CONSTANTS {
		// Theta, 3.2.1
		c, d: [5]u64
		for x in 0 ..< 5 {
			c[x] = a[x] ~ a[x + 5] ~ a[x + 10] ~ a[x + 15] ~ a[x + 20]
		}
		for x in 0 ..< 5 {
			d[x] = c[(x + 4) % 5] ~ rotate_left(c[(x + 1) % 5], 1)
		}
		for &lane, i in a {
			lane ~= d[i % 5]
		}
		// Rho and pi, 3.2.2 and 3.2.3: each lane is turned and goes where the next one was.
		moving := a[1]
		for to, i in PI_LANES {
			moving, a[to] = a[to], rotate_left(moving, uint(i + 1) * uint(i + 2) / 2 % 64)
		}
		// Chi, 3.2.4
		for y := 0; y < 25; y += 5 {
			row := [5]u64{a[y], a[y + 1], a[y + 2], a[y + 3], a[y + 4]}
			for x in 0 ..< 5 {
				a[y + x] = row[x] ~ (~row[(x + 1) % 5] & row[(x + 2) % 5])
			}
		}
		a[0] ~= constant // Iota, 3.2.5
	}
}

@(private = "file", rodata)
PI_LANES := [24]u8{10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4, 15, 23, 19, 13, 12, 2, 20, 14, 22, 9, 6, 1}

@(private = "file", rodata)
ROUND_CONSTANTS := [24]u64{
	0x0000000000000001, 0x0000000000008082, 0x800000000000808a, 0x8000000080008000,
	0x000000000000808b, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
	0x000000000000008a, 0x0000000000000088, 0x0000000080008009, 0x000000008000000a,
	0x000000008000808b, 0x800000000000008b, 0x8000000000008089, 0x8000000000008003,
	0x8000000000008002, 0x8000000000000080, 0x000000000000800a, 0x800000008000000a,
	0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
}
