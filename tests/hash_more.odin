package tests

import "core:crypto/aes"
import core_hash "core:crypto/hash"
import core_hmac "core:crypto/hmac"
import core_pbkdf2 "core:crypto/pbkdf2"
import "core:slice"
import "core:testing"
import "lib:crypto/cipher"
import "lib:crypto/hash"

// What Wi-Fi rests on, SHA-1 and AES-CCM, and the longer hashes of TLS

// Every length across two blocks, in pieces of any size
@(test)
hashes_are_those_of_core :: proc(t: ^testing.T) {
	dice: Dice
	for length in 0 ..= 300 {
		data := roll_bytes(&dice, length)
		one: hash.Sha1
		three: hash.Sha384
		five: hash.Sha512
		hash.sha1_begin(&one)
		hash.sha384_begin(&three)
		hash.sha512_begin(&five)
		for rest := data; len(rest) > 0; {
			count := 1 + roll(&dice, len(rest))
			hash.sha1_add(&one, rest[:count])
			hash.sha384_add(&three, rest[:count])
			hash.sha2_add(&five, rest[:count])
			rest = rest[count:]
		}
		their_one: [20]u8
		their_three: [48]u8
		their_five: [64]u8
		core_hash.hash_bytes_to_buffer(.Insecure_SHA1, data, their_one[:])
		core_hash.hash_bytes_to_buffer(.SHA384, data, their_three[:])
		core_hash.hash_bytes_to_buffer(.SHA512, data, their_five[:])
		testing.expectf(t, hash.sha1_end(&one) == their_one, "SHA-1 of %d bytes", length)
		testing.expectf(t, hash.sha384_end(&three) == their_three, "SHA-384 of %d bytes", length)
		testing.expectf(t, hash.sha512_end(&five) == their_five, "SHA-512 of %d bytes", length)
	}
}

// With keys below and above one block, which are 64 and 128 bytes
@(test)
hmac_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	for length in 0 ..= 300 {
		key, data := roll_bytes(&dice, length), roll_bytes(&dice, roll(&dice, 300))
		for kind in hash.Kind {
			theirs: [64]u8
			size := hash.digest_bytes(kind)
			core_hmac.sum(CORE_HASHES[kind], theirs[:size], data, key)
			ours := hash.hmac(kind, key, data)
			testing.expectf(t, slice.equal(ours[:size], theirs[:size]), "HMAC, %v, a key of %d bytes", kind, length)
		}
		theirs: [20]u8
		core_hmac.sum(.Insecure_SHA1, theirs[:], data, key)
		testing.expectf(t, hash.hmac_sha1(key, data) == theirs, "HMAC, SHA-1, a key of %d bytes", length)
	}
}

// How a passphrase and two nonces become the keys of Wi-Fi
@(test)
keys_from_sha1 :: proc(t: ^testing.T) {
	dice: Dice
	for size in ([]int{1, 19, 20, 21, 32, 40, 64}) {
		password, salt := roll_bytes(&dice, 3 * size), roll_bytes(&dice, size)
		ours, theirs := make([]u8, size, context.temp_allocator), make([]u8, size, context.temp_allocator)
		hash.pbkdf2_sha1(password, salt, size, ours)
		core_pbkdf2.derive(.Insecure_SHA1, password, salt, u32(size), theirs)
		testing.expectf(t, slice.equal(ours, theirs), "PBKDF2, %d bytes", size)

		// IEEE 802.11-2020, 12.7.1.2: one HMAC after another, over the label, a zero, the data and a counter
		hash.prf_sha1(password, "Pairwise key expansion", salt, ours)
		for i := 0; i * 20 < size; i += 1 {
			digest: [20]u8
			text := slice.concatenate([][]u8{transmute([]u8)string("Pairwise key expansion"), {0}, salt, {u8(i)}}, context.temp_allocator)
			core_hmac.sum(.Insecure_SHA1, digest[:], text, password)
			copy(theirs[i * 20:], digest[:])
		}
		testing.expectf(t, slice.equal(ours, theirs), "the PRF, %d bytes", size)
	}
}

// CCM as RFC 3610 describes it, with a tag of 8 bytes and a length of 2, from single blocks of core
ccm_of_core :: proc(secret: []u8, nonce: [13]u8, extra, data: []u8) -> (sealed: []u8, tag: [8]u8) {
	c: aes.Context_ECB
	aes.init_ecb(&c, secret)
	nonce := nonce
	block :: proc(flags: u8, nonce: []u8, number: int) -> []u8 {
		return slice.concatenate([][]u8{{flags}, nonce, {u8(number >> 8), u8(number)}}, context.temp_allocator)
	}
	filled :: proc(data: []u8) -> []u8 { // up to a whole block
		return slice.concatenate([][]u8{data, make([]u8, -len(data) & 15, context.temp_allocator)}, context.temp_allocator)
	}
	// 2.2: the flags, 8 bytes of tag as 3 << 3, 2 of length as 1, and whether there is more to authenticate
	head := filled(slice.concatenate([][]u8{{u8(len(extra) >> 8), u8(len(extra))}, extra}, context.temp_allocator)) if len(extra) > 0 else nil
	text := slice.concatenate([][]u8{block(0x59 if len(extra) > 0 else 0x19, nonce[:], len(data)), head, filled(data)}, context.temp_allocator)
	sum: [16]u8
	for i := 0; i < len(text); i += 16 {
		for &b, j in sum {
			b ~= text[i + j]
		}
		aes.encrypt_ecb(&c, sum[:], sum[:])
	}
	// 2.3: counter 0 for the tag, and from 1 on for the data
	stream: [16]u8
	aes.encrypt_ecb(&c, stream[:], block(1, nonce[:], 0))
	for &b, i in tag {
		b = sum[i] ~ stream[i]
	}
	sealed = slice.clone(data, context.temp_allocator)
	for &b, i in sealed {
		if i % 16 == 0 {
			aes.encrypt_ecb(&c, stream[:], block(1, nonce[:], i / 16 + 1))
		}
		b ~= stream[i % 16]
	}
	return
}

// https://www.rfc-editor.org/rfc/rfc3610.html#section-8, packet vector 1
@(test)
ccm_example :: proc(t: ^testing.T) {
	k: cipher.Key
	testing.expect(t, cipher.key_set(&k, .Aes_128_Gcm, unhex("c0c1c2c3c4c5c6c7c8c9cacbcccdcecf")))
	nonce: [13]u8
	copy(nonce[:], unhex("00000003020100a0a1a2a3a4a5"))
	data := unhex("08090a0b0c0d0e0f101112131415161718191a1b1c1d1e")
	tag := cipher.ccm_seal(&k, nonce, unhex("0001020304050607"), data)
	testing.expect(t, slice.equal(data, unhex("588c979a61c663d2f066d0c2c0f989806d5f6b61dac384")))
	testing.expect(t, slice.equal(tag[:], unhex("17e8d12cfdf926e0")))
}

@(test)
ccm_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	for length in 0 ..= 300 {
		secret, extra, data := roll_bytes(&dice, 16), roll_bytes(&dice, length % (cipher.CCM_EXTRA_MOST + 1)), roll_bytes(&dice, length)
		nonce := (^[13]u8)(raw_data(roll_bytes(&dice, 13)))^
		k: cipher.Key
		testing.expect(t, cipher.key_set(&k, .Aes_128_Gcm, secret))
		ours := slice.clone(data, context.temp_allocator)
		tag := cipher.ccm_seal(&k, nonce, extra, ours)
		theirs, their_tag := ccm_of_core(secret, nonce, extra, data)
		testing.expectf(t, slice.equal(ours, theirs) && tag == their_tag, "CCM of %d bytes", length)

		// What was changed is not taken, and nobody sees it.
		bad, bad_extra, bad_tag := slice.clone(ours, context.temp_allocator), slice.clone(extra, context.temp_allocator), tag
		at := roll(&dice, len(bad) + len(extra) + len(tag))
		switch {
		case at < len(bad):              bad[at] ~= 1
		case at < len(bad) + len(extra): bad_extra[at - len(bad)] ~= 1
		case:                            bad_tag[at - len(bad) - len(extra)] ~= 1
		}
		testing.expectf(t, !cipher.ccm_open(&k, nonce, bad_extra, bad, bad_tag), "CCM takes a change at %d of %d bytes", at, length)
		testing.expect(t, length == 0 || slice.all_of(bad, 0))
		testing.expect(t, cipher.ccm_open(&k, nonce, extra, ours, tag) && slice.equal(ours, data))
	}
}

// The AES key wrap, with single blocks of core. https://www.rfc-editor.org/rfc/rfc3394.html#section-2.2.1
key_wrap_of_core :: proc(secret, key: []u8) -> []u8 {
	c: aes.Context_ECB
	aes.init_ecb(&c, secret)
	out := slice.concatenate([][]u8{slice.repeat([]u8{0xA6}, 8, context.temp_allocator), key}, context.temp_allocator)
	n := len(key) / 8
	for j in 0 ..< 6 {
		for i in 1 ..= n {
			b: [16]u8
			copy(b[:], out[:8])
			copy(b[8:], out[8 * i:][:8])
			aes.encrypt_ecb(&c, b[:], b[:])
			b[7] ~= u8(n * j + i) // below 256 for these keys
			copy(out, b[:8])
			copy(out[8 * i:], b[8:])
		}
	}
	return out
}

@(test)
key_unwraps :: proc(t: ^testing.T) {
	// https://www.rfc-editor.org/rfc/rfc3394.html#section-4.1
	testing.expect(t, slice.equal(key_wrap_of_core(unhex("000102030405060708090a0b0c0d0e0f"), unhex("00112233445566778899aabbccddeeff")), unhex("1fa68b0a8112b447aef34bd8fb5a7b829d3e862371d2cfe5")))
	dice: Dice
	for size := 16; size <= 256; size += 8 {
		secret, key := roll_bytes(&dice, 16), roll_bytes(&dice, size)
		k: cipher.Key
		testing.expect(t, cipher.key_set(&k, .Aes_128_Gcm, secret))
		wrapped := key_wrap_of_core(secret, key)
		bad := slice.clone(wrapped, context.temp_allocator)
		bad[roll(&dice, len(bad))] ~= 1 << uint(roll(&dice, 8))
		_, ok := cipher.key_unwrap(&k, bad)
		testing.expectf(t, !ok && slice.all_of(bad, 0), "a wrapped key of %d bytes that was changed", size)
		ours: []u8
		ours, ok = cipher.key_unwrap(&k, wrapped)
		testing.expectf(t, ok && slice.equal(ours, key), "a wrapped key of %d bytes", size)
	}
	k: cipher.Key
	testing.expect(t, cipher.key_set(&k, .Aes_128_Gcm, roll_bytes(&dice, 16)))
	for size in ([]int{0, 8, 16, 23, 25}) {
		_, ok := cipher.key_unwrap(&k, roll_bytes(&dice, size))
		testing.expectf(t, !ok, "%d bytes are no wrapped key", size)
	}
}
