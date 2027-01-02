package dom

import "base:intrinsics"
import "lib:crypto/curve"
import "lib:crypto/hash"
import "lib:crypto/secret"
import "lib:web/js"

/*
What `crypto.subtle` does with keys of RSA: OAEP, PSS and the signatures of PKCS #1 v1.5, after RFC 8017. lib:crypto/curve has the
arithmetic, and a padding of its own for certificates, which takes no SHA-1 and no other salts.
https://w3c.github.io/webcrypto/#rsa-oaep, #rsa-pss and #rsassa-pkcs1
*/

// As CURVE_COST, for the private key. The public one costs as much as a curve for each 64 bits of its exponent.
@(private="file")
RSA_COST :: 25 * CURVE_COST

@(private="file")
SHA1_INFO := [?]u8{0x30, 0x21, 0x30, 0x09, 0x06, 0x05, 0x2B, 0x0E, 0x03, 0x02, 0x1A, 0x05, 0x00, 0x04, 0x14} // [spec:rfc-8017#9.2], note 1

@(private="file")
Rsa_Block :: [curve.RSA_BYTES_MOST]u8

@(private="file")
hash_bytes :: proc "contextless" (which: Algorithm) -> int {
	kind, is_there := hash_kind(which)
	return hash.digest_bytes(kind) if is_there else hash.SHA1_BYTES
}

// into = given^e mod n. False if `given` is not below n.
@(private="file")
rsa_forward :: proc "contextless" (d: ^Dom, parts: [Rsa_Part][]u8, given, into: []u8) -> (fits, ok: bool) {
	e: curve.Limbs
	count := (len(parts[.Exponent]) + 7) / 8
	js.burn(&d.vm, count * CURVE_COST) or_return
	curve.big_load(e[:count], parts[.Exponent])
	return curve.rsa_public(into, parts[.Modulus], e[:count], given), true
}

// into = given^d mod n
@(private="file")
rsa_back :: proc "contextless" (d: ^Dom, parts: [Rsa_Part][]u8, given, into: []u8) -> (fits, ok: bool) {
	js.burn(&d.vm, RSA_COST + len(parts[.Exponent]) / 8 * CURVE_COST) or_return
	key := curve.Rsa_Private {
		modulus = parts[.Modulus], exponent = parts[.Exponent], prime_1 = parts[.Prime_1], prime_2 = parts[.Prime_2],
		exponent_1 = parts[.Exponent_1], exponent_2 = parts[.Exponent_2], coefficient = parts[.Coefficient],
	}
	return curve.rsa_private(into, key, given), true
}

// MGF1: into ^= Hash(seed || 0) || Hash(seed || 1) || ... [spec:rfc-8017#B.2.1]
@(private="file")
mask_add :: proc "contextless" (which: Algorithm, seed, into: []u8) {
	given: [curve.RSA_BYTES_MOST + 4]u8
	block: [hash.DIGEST_BYTES_MOST]u8
	defer secret.wipe(&given)
	defer secret.wipe(&block)
	count := copy(given[:curve.RSA_BYTES_MOST], seed)
	into := into
	for number := u32(0); len(into) > 0; number += 1 {
		given[count], given[count + 1], given[count + 2], given[count + 3] = u8(number >> 24), u8(number >> 16), u8(number >> 8), u8(number)
		made := digest_make(which, given[:count + 4], &block)
		size := min(len(made), len(into))
		for i in 0 ..< size {
			into[i] ~= made[i]
		}
		into = into[size:]
	}
}

// -- OAEP --

// [spec:rfc-8017#7.1.1]
@(private)
oaep_seal :: proc "contextless" (d: ^Dom, key: ^js.Host, label: Value, given: Value) -> (result: Value, ok: bool) {
	parts, _ := rsa_read(bytes_of(slot(key, K_BYTES)^), key_type(key))
	which := key_hash(key)
	k, size, data := len(parts[.Modulus]), hash_bytes(which), bytes_of(given)
	if len(data) > k - 2 * size - 2 {
		return js.UNDEFINED, throw_dom(d, .Operation, "The data is too long for the key")
	}
	room: Rsa_Block
	defer secret.wipe(&room)
	seed, db := room[1:][:size], room[1 + size:k]
	js.random_fill(&d.vm, seed) or_return
	into: [hash.DIGEST_BYTES_MOST]u8
	copy(db, digest_make(which, bytes_of(label), &into))
	db[len(db) - len(data) - 1] = 1
	copy(db[len(db) - len(data):], data)
	mask_add(which, seed, db)
	mask_add(which, db, seed)
	shown: []u8
	result, shown = room_new(d, k) or_return
	fits := rsa_forward(d, parts, room[:k], shown) or_return
	return result, fits || throw_dom(d, .Operation, "The key cannot encrypt")
}

// [spec:rfc-8017#7.1.2]. What is wrong is not told, not even by the time it takes, as that is enough to decrypt without the key
// (Manger, "A Chosen Ciphertext Attack on RSA Optimal Asymmetric Encryption Padding").
@(private)
oaep_open :: proc "contextless" (d: ^Dom, key: ^js.Host, label: Value, given: Value) -> (result: Value, ok: bool) {
	parts, _ := rsa_read(bytes_of(slot(key, K_BYTES)^), key_type(key))
	which := key_hash(key)
	k, size, data := len(parts[.Modulus]), hash_bytes(which), bytes_of(given)
	if len(data) != k || k < 2 * size + 2 {
		return js.UNDEFINED, decrypt_refuse(d)
	}
	room: Rsa_Block
	defer secret.wipe(&room)
	if !(rsa_back(d, parts, data, room[:k]) or_return) {
		return js.UNDEFINED, decrypt_refuse(d)
	}
	seed, db := room[1:][:size], room[1 + size:k]
	mask_add(which, db, seed)
	mask_add(which, seed, db)
	into: [hash.DIGEST_BYTES_MOST]u8
	wrong := u64(room[0])
	for b, i in digest_make(which, bytes_of(label), &into) {
		wrong |= u64(b ~ db[i])
	}
	// Zeroes, then 01, then the data
	start, looking := u64(0), ~u64(0)
	for b, i in db[size:] {
		is_zero, is_one := secret.mask((u64(b) - 1) >> 63), secret.mask((u64(b ~ 1) - 1) >> 63)
		start |= u64(size + i + 1) & looking & is_one
		wrong |= looking &~ (is_zero | is_one)
		looking &= is_zero
	}
	if wrong | looking != 0 {
		return js.UNDEFINED, decrypt_refuse(d)
	}
	return buffer_from(d, db[start:])
}

// -- Signatures --

// EMSA-PKCS1-v1_5-ENCODE, false if the key is too short. [spec:rfc-8017#9.2]
@(private="file")
pkcs1_pad :: proc "contextless" (which: Algorithm, data, em: []u8) -> bool {
	info := SHA1_INFO[:]
	if kind, is_there := hash_kind(which); is_there {
		info = curve.DIGEST_INFOS[kind][:]
	}
	into: [hash.DIGEST_BYTES_MOST]u8
	digest := digest_make(which, data, &into)
	at := len(em) - len(info) - len(digest)
	if at < 11 {
		return false
	}
	em[0], em[1], em[at - 1] = 0, 1, 0
	for &b in em[2:at - 1] {
		b = 0xFF
	}
	copy(em[at:], info)
	copy(em[at + len(info):], digest)
	return true
}

// Hash(00 00 00 00 00 00 00 00 || Hash(data) || salt), which is what PSS signs. [spec:rfc-8017#9.1.1]
@(private="file")
pss_digest :: proc "contextless" (which: Algorithm, data, salt: []u8, into: ^[hash.DIGEST_BYTES_MOST]u8) -> []u8 {
	given: [8 + hash.DIGEST_BYTES_MOST + curve.RSA_BYTES_MOST]u8
	count := 8 + copy(given[8:], digest_make(which, data, into))
	count += copy(given[count:], salt)
	return digest_make(which, given[:count], into)
}

// The part of the block that PSS fills, and how many bits at its top have to be 0: it has one bit less than the modulus.
@(private="file")
pss_block :: proc "contextless" (modulus, room: []u8) -> (em: []u8, spare: uint) {
	zeroes := uint(intrinsics.count_leading_zeros(modulus[0]))
	if zeroes == 7 {
		return room[1:len(modulus)], 0
	}
	return room[:len(modulus)], zeroes + 1
}

@(private)
rsa_sign :: proc "contextless" (d: ^Dom, p: Crypto_Params, key: ^js.Host, data: []u8) -> (result: Value, ok: bool) {
	parts, _ := rsa_read(bytes_of(slot(key, K_BYTES)^), key_type(key))
	which, k := key_hash(key), len(parts[.Modulus])
	room: Rsa_Block
	if p.algorithm == .Rsa_Pkcs1 {
		if !pkcs1_pad(which, data, room[:k]) {
			return js.UNDEFINED, throw_dom(d, .Operation, "The key is too short for the hash")
		}
	} else { // [spec:rfc-8017#9.1.1]
		em, spare := pss_block(parts[.Modulus], room[:])
		size := hash_bytes(which)
		if len(em) < size + p.length + 2 {
			return js.UNDEFINED, throw_dom(d, .Operation, "The key is too short for the hash and the salt")
		}
		db := em[:len(em) - size - 1]
		salt := db[len(db) - p.length:]
		js.random_fill(&d.vm, salt) or_return
		db[len(db) - p.length - 1] = 1
		into: [hash.DIGEST_BYTES_MOST]u8
		digest := pss_digest(which, data, salt, &into)
		mask_add(which, digest, db)
		db[0] &= 0xFF >> spare
		copy(em[len(db):], digest)
		em[len(em) - 1] = 0xBC
	}
	shown: []u8
	result, shown = room_new(d, k) or_return
	fits := rsa_back(d, parts, room[:k], shown) or_return
	return result, fits || throw_dom(d, .Operation, "The key cannot sign")
}

@(private)
rsa_verify :: proc "contextless" (d: ^Dom, p: Crypto_Params, key: ^js.Host, signature, data: []u8) -> (is_good, ok: bool) {
	parts, _ := rsa_read(bytes_of(slot(key, K_BYTES)^), key_type(key))
	which, k := key_hash(key), len(parts[.Modulus])
	if len(signature) != k {
		return false, true
	}
	room, wanted: Rsa_Block
	if !(rsa_forward(d, parts, signature, room[:k]) or_return) {
		return false, true
	}
	if p.algorithm == .Rsa_Pkcs1 {
		return pkcs1_pad(which, data, wanted[:k]) && string(room[:k]) == string(wanted[:k]), true
	}
	// [spec:rfc-8017#9.1.2]
	em, spare := pss_block(parts[.Modulus], room[:])
	size := hash_bytes(which)
	if len(em) < size + p.length + 2 || len(em) < k && room[0] != 0 || em[len(em) - 1] != 0xBC {
		return false, true
	}
	db := em[:len(em) - size - 1]
	digest := em[len(db):][:size]
	if db[0] &~ (0xFF >> spare) != 0 {
		return false, true
	}
	mask_add(which, digest, db)
	db[0] &= 0xFF >> spare
	zeroes := len(db) - p.length - 1
	for b in db[:zeroes] {
		if b != 0 {
			return false, true
		}
	}
	into: [hash.DIGEST_BYTES_MOST]u8
	return db[zeroes] == 1 && string(pss_digest(which, data, db[zeroes + 1:], &into)) == string(digest), true
}
