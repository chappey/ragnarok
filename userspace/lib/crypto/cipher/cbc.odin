#+vet !unused-procedures
// AES-128 and AES-256 in CBC mode, only to decrypt, for file formats that have it. It tells nobody whether the data was
// changed, so no protocol here uses it. ISO 32000-1, 7.6.2 has it for PDF. Services 12.5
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
