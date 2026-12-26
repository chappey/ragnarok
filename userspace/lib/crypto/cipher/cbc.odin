#+vet !unused-procedures
// AES-128 and AES-256 in CBC and CTR mode, for file formats and for scripts that ask for them. Neither tells anybody whether
// the data was changed, so no protocol here uses them. ISO 32000-1, 7.6.2 has CBC for PDF. Services 12.5
package cipher

import "base:intrinsics"
import "../secret"

Cbc :: struct {
	rounds: [ROUND_KEYS_MOST]Block, // of the equivalent inverse cipher
	last:   int, // of them that is used
	before: Block, // what the next block is mixed with
}

// The secret has 16 or 32 bytes, and `first`, the initialization vector, 16.
cbc_begin :: proc "contextless" (c: ^Cbc, secret_key, first: []u8) {
	k: Key
	defer secret.wipe(&k)
	aes_expand(&k, secret_key)
	key_inverse(&k, &c.rounds)
	c.last = k.last
	c.before = intrinsics.unaligned_load((^Block)(&first[:16][0]))
}

// Whole blocks only. `from` and `into` can be the same bytes.
cbc_open :: proc "contextless" (c: ^Cbc, from, into: []u8) {
	for at := 0; at + 16 <= len(from); at += 16 {
		given := intrinsics.unaligned_load((^Block)(&from[at]))
		intrinsics.unaligned_store((^Block)(&into[at:][:16][0]), aes_decrypt(&c.rounds, c.last, given) ~ c.before)
		c.before = given
	}
}

// Whole blocks only, in place. `before` is the initialization vector, and afterwards what the next blocks go on with.
// SP 800-38A, 6.2
cbc_seal :: proc "contextless" (k: ^Key, before: ^[16]u8, data: []u8) {
	block := [1]Block{intrinsics.unaligned_load((^Block)(before))}
	for at := 0; at + 16 <= len(data); at += 16 {
		place := (^Block)(&data[at])
		block[0] ~= intrinsics.unaligned_load(place)
		aes_encrypt(k, &block)
		intrinsics.unaligned_store(place, block[0])
	}
	intrinsics.unaligned_store((^Block)(before), block[0])
}

/*
Encrypts and decrypts, in place. The last `bits` bits of `first` count the blocks and begin at 0 again after the highest number,
and those before them stay. A block of the counter must never be used twice with one key. SP 800-38A, 6.5 and B.1
*/
ctr_xor :: proc "contextless" (k: ^Key, first: [16]u8, bits: uint, data: []u8) {
	data := data
	counter := u128(transmute(u128be)first)
	mask := max(u128) >> (128 - bits)
	stream: [4]Block
	defer secret.wipe(&stream)
	for number := counter; len(data) > 0; {
		for &block in stream {
			block = transmute(Block)u128be(counter &~ mask | number & mask)
			number += 1
		}
		aes_encrypt(k, &stream)
		data = stream_xor(data, ([^]u8)(&stream)[:size_of(stream)])
	}
}
