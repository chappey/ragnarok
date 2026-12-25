package tests

import "core:crypto/aes"
import core_ed25519 "core:crypto/ed25519"
import core_hash "core:crypto/hash"
import core_hkdf "core:crypto/hkdf"
import core_x25519 "core:crypto/x25519"
import "core:slice"
import "core:testing"
import "lib:crypto/cipher"
import "lib:crypto/curve"
import "lib:crypto/hash"
import "lib:crypto/lms"
import "lib:crypto/random"

// Lengths around the ends of blocks, where such code goes wrong
LENGTHS := []int{0, 1, 15, 16, 17, 55, 56, 63, 64, 65, 111, 112, 127, 128, 129, 255, 256, 257, 1000, 4099}

@(test)
sha256_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	for length in LENGTHS {
		data := roll_bytes(&dice, length)
		cut := roll(&dice, length + 1) // in two parts
		h: hash.Sha256
		hash.sha256_begin(&h)
		hash.sha256_add(&h, data[:cut])
		hash.sha256_add(&h, data[cut:])
		ours := hash.sha256_end(&h)
		theirs: [32]u8
		core_hash.hash_bytes_to_buffer(.SHA256, data, theirs[:])
		testing.expectf(t, ours == theirs, "SHA-256 of %d bytes", length)
	}
}

// https://www.rfc-editor.org/rfc/rfc5869.html#appendix-A.1
@(test)
hkdf_example :: proc(t: ^testing.T) {
	key := hash.hkdf_extract(.Sha256, unhex("000102030405060708090a0b0c"), unhex("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"))
	testing.expect(t, slice.equal(key[:32], unhex("077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5")))
	out: [42]u8
	testing.expect(t, hash.hkdf_expand(.Sha256, key[:32], unhex("f0f1f2f3f4f5f6f7f8f9"), out[:]))
	testing.expect(t, slice.equal(out[:], unhex("3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")))
}

@(test)
hkdf_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	for kind in hash.Kind {
		theirs_kinds := [hash.Kind]core_hash.Algorithm{.Sha256 = .SHA256, .Sha384 = .SHA384, .Sha512 = .SHA512}
		theirs_kind := theirs_kinds[kind]
		size := hash.digest_bytes(kind)
		for length in ([]int{1, 31, 32, 33, 48, 64, 200}) {
			salt, secret, info := roll_bytes(&dice, length), roll_bytes(&dice, 32), roll_bytes(&dice, length / 2)
			ours, theirs := make([]u8, length, context.temp_allocator), make([]u8, length, context.temp_allocator)
			key := hash.hkdf_extract(kind, salt, secret)
			testing.expect(t, hash.hkdf_expand(kind, key[:size], info, ours))
			core_hkdf.extract_and_expand(theirs_kind, salt, secret, info, theirs)
			testing.expectf(t, slice.equal(ours, theirs), "HKDF, %v, %d bytes", kind, length)
		}
	}
}

// https://www.rfc-editor.org/rfc/rfc8439.html#section-2.8.2
@(test)
chacha20_poly1305_example :: proc(t: ^testing.T) {
	TEXT :: "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."
	k: cipher.Key
	testing.expect(t, cipher.key_set(&k, .Chacha20_Poly1305, unhex("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f")))
	nonce: [12]u8
	copy(nonce[:], unhex("070000004041424344454647"))
	data := slice.clone(transmute([]u8)string(TEXT), context.temp_allocator)
	extra := unhex("50515253c0c1c2c3c4c5c6c7")
	tag := cipher.seal(&k, nonce, extra, data)
	testing.expect(t, slice.equal(data, unhex(`
		d31a8d34648e60db7b86afbc53ef7ec2 a4aded51296e08fea9e2b5a736ee62d6
		3dbea45e8ca9671282fafb69da92728b 1a71de0a9e060b2905d6a5b67ecd3b36
		92ddbd7f2d778b8c9803aee328091b58 fab324e4fad675945585808b4831d7bc
		3ff4def08e4b7a9de576d26586cec64b 6116`)))
	testing.expect(t, cipher.open(&k, nonce, extra, data, tag))
	testing.expect_value(t, string(data), TEXT)
}

@(test)
aes_gcm_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	for kind in ([]cipher.Kind{.Aes_128_Gcm, .Aes_256_Gcm}) {
		for length in LENGTHS {
			secret, extra, data := roll_bytes(&dice, cipher.secret_bytes(kind)), roll_bytes(&dice, length % 40), roll_bytes(&dice, length)
			nonce: [12]u8
			copy(nonce[:], roll_bytes(&dice, 12))
			theirs := make([]u8, length, context.temp_allocator)
			their_tag: [16]u8
			c: aes.Context_GCM
			aes.init_gcm(&c, secret)
			aes.seal_gcm(&c, theirs, their_tag[:], nonce[:], extra, data)

			k: cipher.Key
			testing.expect(t, cipher.key_set(&k, kind, secret))
			ours := slice.clone(data, context.temp_allocator)
			tag := cipher.seal(&k, nonce, extra, ours)
			testing.expectf(t, slice.equal(ours, theirs) && tag == their_tag, "%v, %d bytes", kind, length)
			testing.expect(t, cipher.open(&k, nonce, extra, ours, tag) && slice.equal(ours, data))
		}
	}
}

// Nothing that somebody changed on the way is taken.
@(test)
ciphers_refuse_changes :: proc(t: ^testing.T) {
	dice: Dice
	for kind in cipher.Kind {
		k: cipher.Key
		testing.expect(t, cipher.key_set(&k, kind, roll_bytes(&dice, cipher.secret_bytes(kind))))
		testing.expect(t, !cipher.key_set(&k, kind, roll_bytes(&dice, 5)))
		testing.expect(t, cipher.key_set(&k, kind, roll_bytes(&dice, cipher.secret_bytes(kind))))
		nonce: [12]u8
		extra, data := roll_bytes(&dice, 20), roll_bytes(&dice, 100)
		tag := cipher.seal(&k, nonce, extra, data)
		for bit in 0 ..< 8 * (len(extra) + len(data) + len(tag)) {
			bad_extra, bad_data, bad_tag := slice.clone(extra, context.temp_allocator), slice.clone(data, context.temp_allocator), tag
			at, mask := bit / 8, u8(1) << uint(bit % 8)
			switch {
			case at < 20:  bad_extra[at] ~= mask
			case at < 120: bad_data[at - 20] ~= mask
			case:          bad_tag[at - 120] ~= mask
			}
			testing.expectf(t, !cipher.open(&k, nonce, bad_extra, bad_data, bad_tag), "%v takes a change of bit %d", kind, bit)
		}
	}
}

// Encrypted here with single blocks of core.
@(test)
aes_cbc_opens :: proc(t: ^testing.T) {
	dice: Dice
	for size in ([]int{16, 32}) {
		secret, first, data := roll_bytes(&dice, size), roll_bytes(&dice, 16), roll_bytes(&dice, 160)
		c: aes.Context_ECB
		aes.init_ecb(&c, secret)
		sealed := make([]u8, len(data), context.temp_allocator)
		before := first
		for at := 0; at < len(data); at += 16 {
			block: [16]u8
			for &b, i in block {
				b = data[at + i] ~ before[i]
			}
			aes.encrypt_ecb(&c, sealed[at:][:16], block[:])
			before = sealed[at:][:16]
		}
		k: cipher.Cbc
		cipher.cbc_begin(&k, secret, first)
		cipher.cbc_open(&k, sealed[:48], sealed[:48])
		cipher.cbc_open(&k, sealed[48:], sealed[48:])
		testing.expectf(t, slice.equal(sealed, data), "a secret of %d bytes", size)
	}
}

// https://www.rfc-editor.org/rfc/rfc7748.html#section-6.1
@(test)
x25519_example :: proc(t: ^testing.T) {
	a := unhex_32("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
	b := unhex_32("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")
	testing.expect(t, curve.x25519_public(a) == unhex_32("8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"))
	testing.expect(t, curve.x25519_public(b) == unhex_32("de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"))
	shared, ok := curve.x25519(a, curve.x25519_public(b))
	testing.expect(t, ok && shared == unhex_32("4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"))
	_, ok = curve.x25519(a, {}) // the shared secret would be zero, whatever the scalar is
	testing.expect(t, !ok)
}

@(test)
x25519_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	for _ in 0 ..< 50 {
		scalar, point, theirs: [32]u8
		copy(scalar[:], roll_bytes(&dice, 32))
		copy(point[:], roll_bytes(&dice, 32))
		core_x25519.scalarmult(theirs[:], scalar[:], point[:])
		ours, ok := curve.x25519(scalar, point)
		testing.expect(t, ok && ours == theirs)
	}
}

// https://www.rfc-editor.org/rfc/rfc8032.html#section-7.1, test 2
@(test)
ed25519_example :: proc(t: ^testing.T) {
	seed := unhex_32("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb")
	public := curve.ed25519_public(seed)
	testing.expect(t, public == unhex_32("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"))
	signature := curve.ed25519_sign(seed, {0x72})
	testing.expect(t, slice.equal(signature[:], unhex(`
		92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da
		085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00`)))
	testing.expect(t, curve.ed25519_verify(public, signature, {0x72}))
	testing.expect(t, !curve.ed25519_verify(public, signature, {0x73}))
}

@(test)
ed25519_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	for round in 0 ..< 30 {
		seed, public: [32]u8
		theirs: [64]u8
		copy(seed[:], roll_bytes(&dice, 32))
		message := roll_bytes(&dice, round * 7)
		key: core_ed25519.Private_Key
		testing.expect(t, core_ed25519.private_key_set_bytes(&key, seed[:]))
		core_ed25519.private_key_public_bytes(&key, public[:])
		core_ed25519.sign(&key, message, theirs[:])
		testing.expect(t, curve.ed25519_public(seed) == public)
		testing.expect(t, curve.ed25519_sign(seed, message[:round], message[round:]) == theirs)
		testing.expect(t, curve.ed25519_verify(public, theirs, message))
		theirs[roll(&dice, 64)] ~= 1 << uint(roll(&dice, 8))
		testing.expect(t, !curve.ed25519_verify(public, theirs, message))
	}
}

// Signs with a small tree that is made here, on the SHA-256 of core.
// https://www.rfc-editor.org/rfc/rfc8554.html#section-4.5 and #section-5.4.1
Lms_Signer :: struct {
	id:   [16]u8,
	tree: [64][32]u8, // 1 is the root, and the leaves are from 32 on
}

LMS_CHAINS :: 67 // of LMOTS_SHA256_N32_W4. #section-4.1

lms_hash :: proc(parts: ..[]u8) -> (digest: [32]u8) {
	c: core_hash.Context
	core_hash.init(&c, .SHA256)
	for part in parts {
		core_hash.update(&c, part)
	}
	core_hash.final(&c, digest[:])
	return
}

lms_number :: proc(value: $T) -> []u8 {
	bytes := make([]u8, size_of(T), context.temp_allocator)
	for &b, i in bytes {
		b = u8(value >> uint(8 * (size_of(T) - 1 - i)))
	}
	return bytes
}

lms_chain :: proc(s: ^Lms_Signer, leaf: u32, chain, steps: int) -> [32]u8 {
	value := lms_hash(s.id[:], lms_number(leaf), lms_number(u16(chain)), {0xFF}, {42}) // a secret, as good as any
	for step in 0 ..< steps {
		value = lms_hash(s.id[:], lms_number(leaf), lms_number(u16(chain)), {u8(step)}, value[:])
	}
	return value
}

lms_tree_make :: proc(s: ^Lms_Signer) -> lms.Public_Key {
	for leaf in u32(0) ..< 32 {
		ends: [LMS_CHAINS][32]u8
		for &end, chain in ends {
			end = lms_chain(s, leaf, chain, 15)
		}
		key := lms_hash(s.id[:], lms_number(leaf), {0x80, 0x80}, slice.to_bytes(ends[:]))
		s.tree[32 + leaf] = lms_hash(s.id[:], lms_number(32 + leaf), {0x82, 0x82}, key[:])
	}
	for node := u32(31); node > 0; node -= 1 {
		s.tree[node] = lms_hash(s.id[:], lms_number(node), {0x83, 0x83}, s.tree[2 * node][:], s.tree[2 * node + 1][:])
	}
	return {tree_type = 5, ots_type = 3, id = s.id, root = s.tree[1]}
}

lms_sign :: proc(s: ^Lms_Signer, leaf: u32, message: []u8) -> []u8 {
	randomizer := lms_hash(message)
	digest := lms_hash(s.id[:], lms_number(leaf), {0x81, 0x81}, randomizer[:], message)
	digits: [LMS_CHAINS]int
	sum := 0
	for i in 0 ..< 64 {
		digits[i] = int(digest[i / 2] >> (4 if i % 2 == 0 else 0) & 15)
		sum += 15 - digits[i]
	}
	digits[64], digits[65], digits[66] = sum >> 8, sum >> 4 & 15, sum & 15
	signature := make([dynamic]u8, context.temp_allocator)
	append(&signature, ..lms_number(leaf))
	append(&signature, ..lms_number(u32(3)))
	append(&signature, ..randomizer[:])
	for digit, chain in digits {
		value := lms_chain(s, leaf, chain, digit)
		append(&signature, ..value[:])
	}
	append(&signature, ..lms_number(u32(5)))
	for node := 32 + leaf; node > 1; node /= 2 {
		append(&signature, ..s.tree[node ~ 1][:])
	}
	return signature[:]
}

@(test)
lms_takes_only_what_was_signed :: proc(t: ^testing.T) {
	dice: Dice
	s: Lms_Signer
	copy(s.id[:], roll_bytes(&dice, 16))
	key := lms_tree_make(&s)
	size, known := lms.signature_bytes(&key)
	testing.expect(t, known)
	message := roll_bytes(&dice, 300)
	for leaf in ([]u32{0, 1, 30, 31}) {
		signature := lms_sign(&s, leaf, message)
		testing.expect_value(t, len(signature), size)
		testing.expectf(t, lms.verify(&key, message, signature), "leaf %d", leaf)
	}
	signature := lms_sign(&s, 7, message)
	testing.expect(t, !lms.verify(&key, message[1:], signature))
	for length in ([]int{0, 3, 4, 100, size - 1}) {
		testing.expect(t, !lms.verify(&key, message, signature[:length]))
	}
	for at := 0; at < size; at += 7 {
		signature[at] ~= 0x10
		testing.expectf(t, !lms.verify(&key, message, signature), "byte %d was changed", at)
		signature[at] ~= 0x10
	}
	key.root[5] ~= 1
	testing.expect(t, !lms.verify(&key, message, signature))
}

@(test)
random_is_not_the_same_twice :: proc(t: ^testing.T) {
	a, b: [64]u8
	if !random.fill(a[:]) {
		return // this processor has nothing to begin with
	}
	testing.expect(t, random.fill(b[:]))
	testing.expect(t, a != b && a != {} && b != {})
}
