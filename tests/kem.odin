package tests

import core_hash "core:crypto/hash"
import "core:crypto/mlkem"
import core_sha3 "core:crypto/sha3"
import "core:crypto/shake"
import "core:slice"
import "core:testing"
import "lib:crypto/kem"

// Every length across two blocks, and what goes in and comes out in pieces of any size
@(test)
sha3_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	sizes := [4]int{32, 64, 400, 400}
	for length in 0 ..= 300 {
		data := roll_bytes(&dice, length)
		for which in 0 ..< 4 {
			ours, theirs: [400]u8
			size := sizes[which]
			s: kem.Sponge
			switch which {
			case 0: kem.sha3_256_begin(&s)
			case 1: kem.sha3_512_begin(&s)
			case 2: kem.shake_128_begin(&s)
			case 3: kem.shake_256_begin(&s)
			}
			for rest := data; len(rest) > 0; {
				count := 1 + roll(&dice, len(rest))
				kem.sponge_add(&s, rest[:count])
				rest = rest[count:]
			}
			for rest := ours[:size]; len(rest) > 0; {
				count := 1 + roll(&dice, len(rest))
				kem.sponge_take(&s, rest[:count])
				rest = rest[count:]
			}
			if which < 2 {
				c: core_sha3.Context
				if which == 0 {
					core_sha3.init_256(&c)
				} else {
					core_sha3.init_512(&c)
				}
				core_sha3.update(&c, data)
				core_sha3.final(&c, theirs[:size])
			} else {
				c: shake.Context
				if which == 2 {
					shake.init_128(&c)
				} else {
					shake.init_256(&c)
				}
				shake.write(&c, data)
				shake.read(&c, theirs[:size])
			}
			testing.expectf(t, ours == theirs, "function %d of %d bytes", which, length)
		}
	}
}

// The first answer of NIST for ML-KEM-768, of which only the hashes are here: 1184 and 2400 bytes.
// https://github.com/usnistgov/ACVP-Server/tree/master/gen-val/json-files/ML-KEM-keyGen-FIPS203
@(test)
kem_example :: proc(t: ^testing.T) {
	public: kem.Public_Key
	private: kem.Private_Key
	kem.key_make(
		unhex_32("662f991d44c84d2580dd89393968ec2ddd33b905195c3596ec5293cd714f78cb"),
		unhex_32("c843f5583d31b7593c28859da3a127764d124352b6a7cc5b87d74ffc22894e05"),
		&public,
		&private,
	)
	digest: [32]u8
	core_hash.hash_bytes_to_buffer(.SHA256, public[:], digest[:])
	testing.expect_value(t, digest, unhex_32("1d36fae0368a910719b0a7f18524d0c4d4bad9f531a6b83d1b61ad2c37e1b165"))
	core_hash.hash_bytes_to_buffer(.SHA256, private[:], digest[:])
	testing.expect_value(t, digest, unhex_32("c9080ab64d442e821563837d4212f611ee0f7cdeca271e7f9623a4c7dd2c5a6a"))
}

// Core and we are the two sides, both ways, and a ciphertext that was changed gives both the same useless secret.
@(test)
kem_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	for round in 0 ..< 20 {
		seed := roll_bytes(&dice, 64)
		public: kem.Public_Key
		private: kem.Private_Key
		kem.key_make((^[32]u8)(raw_data(seed))^, (^[32]u8)(raw_data(seed[32:]))^, &public, &private)
		their_private: mlkem.Decapsulation_Key
		testing.expect(t, mlkem.decapsulation_key_set_bytes(&their_private, .ML_KEM_768, seed))
		expanded: kem.Private_Key
		mlkem.decapsulation_key_expanded_bytes(&their_private, expanded[:])
		testing.expectf(t, private == expanded, "the private key of round %d", round)
		their_public: kem.Public_Key
		mlkem.decapsulation_key_encaps_bytes(&their_private, their_public[:])
		testing.expectf(t, public == their_public, "the public key of round %d", round)

		ciphertext: kem.Ciphertext
		shared, ok := kem.encapsulate(public[:], (^[32]u8)(raw_data(roll_bytes(&dice, 32)))^, &ciphertext)
		theirs: [32]u8
		testing.expect(t, ok && mlkem.decaps(&their_private, ciphertext[:], theirs[:]))
		testing.expectf(t, shared == theirs, "what core opens in round %d", round)

		testing.expect(t, mlkem.encaps(.ML_KEM_768, public[:], theirs[:], ciphertext[:]))
		shared, ok = kem.decapsulate(&private, ciphertext[:])
		testing.expectf(t, ok && shared == theirs, "what we open in round %d", round)

		ciphertext[roll(&dice, len(ciphertext))] ~= 1 << uint(roll(&dice, 8))
		shared, ok = kem.decapsulate(&private, ciphertext[:])
		testing.expectf(t, ok && shared != theirs, "a changed ciphertext in round %d", round)
		testing.expect(t, mlkem.decaps(&their_private, ciphertext[:], theirs[:]))
		testing.expectf(t, shared == theirs, "the secret of a changed ciphertext in round %d", round)
	}
}

// FIPS 203, 7.2 and 7.3: what is no key, and what has another length
@(test)
kem_refuses :: proc(t: ^testing.T) {
	dice: Dice
	public: kem.Public_Key
	private: kem.Private_Key
	kem.key_make((^[32]u8)(raw_data(roll_bytes(&dice, 32)))^, (^[32]u8)(raw_data(roll_bytes(&dice, 32)))^, &public, &private)
	ciphertext: kem.Ciphertext
	seed: [32]u8
	takes :: proc(public: []u8, seed: [32]u8, ciphertext: ^kem.Ciphertext) -> bool {
		_, ok := kem.encapsulate(public, seed, ciphertext)
		return ok
	}
	testing.expect(t, takes(public[:], seed, &ciphertext))
	testing.expect(t, !takes(public[:len(public) - 1], seed, &ciphertext))
	testing.expect(t, !takes(slice.concatenate([][]u8{public[:], {0}}, context.temp_allocator), seed, &ciphertext))
	testing.expect(t, !takes(nil, seed, &ciphertext))
	for number in ([]u16{3328, 3329, 4095}) { // the first number of each third, of 12 bits, which has to be below 3329
		for third in 0 ..< 3 {
			changed := public
			changed[384 * third] = u8(number)
			changed[384 * third + 1] = changed[384 * third + 1] & 0xF0 | u8(number >> 8)
			testing.expectf(t, takes(changed[:], seed, &ciphertext) == (number < 3329), "a public key with %d", number)
		}
	}

	_, ok := kem.decapsulate(&private, ciphertext[:len(ciphertext) - 1])
	testing.expect(t, !ok, "a short ciphertext")
	_, ok = kem.decapsulate(&private, nil)
	testing.expect(t, !ok, "no ciphertext")
	for at in ([]int{1152, 1152 + 1183, 1152 + 1184, 1152 + 1184 + 31}) { // the public key in it, and the hash of that
		changed := private
		changed[at] ~= 1
		_, ok = kem.decapsulate(&changed, ciphertext[:])
		testing.expectf(t, !ok, "a private key with byte %d changed", at)
	}
}
