/*
Checking Leighton-Micali signatures, which rest on SHA-256 alone: RFC 8554, 4 and 5, with the parameter
sets of NIST SP 800-208, 4.1. Nothing here is secret. The signer in meta/ takes the same steps. Services 20
*/
package lms

import "../hash"

N :: 32 // bytes of a hash
Digest :: [N]u8

// What is hashed says what it is for. https://www.rfc-editor.org/rfc/rfc8554.html#section-7.1
OTS_PUBLIC  :: u16(0x8080)
MESSAGE     :: u16(0x8181)
LEAF        :: u16(0x8282)
INNER       :: u16(0x8383)

// A way to sign once: digits of `width` bits, each with a chain of hashes.
Ots :: struct {
	width:  uint,
	chains: int,
	shift:  uint, // of the checksum
}

// By type code. https://www.rfc-editor.org/rfc/rfc8554.html#section-4.1, SP 800-208, table 1
@(rodata)
OTS_SETS := [5]Ots{1 = {1, 265, 7}, 2 = {2, 133, 6}, 3 = {4, 67, 4}, 4 = {8, 34, 0}}
OTS_W4 :: 3

// The height of the tree by type code. https://www.rfc-editor.org/rfc/rfc8554.html#section-5.1, SP 800-208, table 2
@(rodata)
TREE_HEIGHTS := [10]uint{5 = 5, 6 = 10, 7 = 15, 8 = 20, 9 = 25}
TREE_H5  :: 5
TREE_H10 :: 6

// https://www.rfc-editor.org/rfc/rfc8554.html#section-5.3
Public_Key :: struct #packed {
	tree_type, ots_type: u32be,
	id:                  [16]u8,
	root:                Digest,
}
#assert(size_of(Public_Key) == 56)

// How long a signature under this key is. Not ok if we do not know its types.
signature_bytes :: proc "contextless" (key: ^Public_Key) -> (bytes: int, ok: bool) {
	ots, height := parameters(key) or_return
	return 12 + N * (1 + ots.chains + int(height)), true
}

parameters :: proc "contextless" (key: ^Public_Key) -> (ots: Ots, height: uint, ok: bool) {
	if key.ots_type >= len(OTS_SETS) || key.tree_type >= len(TREE_HEIGHTS) {
		return
	}
	ots, height = OTS_SETS[key.ots_type], TREE_HEIGHTS[key.tree_type]
	return ots, height, ots.width != 0 && height != 0
}

// https://www.rfc-editor.org/rfc/rfc8554.html#section-5.4.2, algorithms 6 and 6a, with 4b of section 4.6
verify :: proc "contextless" (key: ^Public_Key, message, signature: []u8) -> bool {
	ots, height := parameters(key) or_return
	bytes := signature_bytes(key) or_return
	if len(signature) != bytes {
		return false
	}
	path := signature[len(signature) - N * int(height):]
	leaf := number_read(signature)
	if number_read(signature[4:]) != u32(key.ots_type) || number_read(signature[len(signature) - len(path) - 4:]) != u32(key.tree_type) || leaf >> height != 0 {
		return false
	}

	digits := message_digits(ots, &key.id, leaf, signature[8:][:N], message)
	ends: hash.Sha256
	hash_begin(&ends, &key.id, leaf, OTS_PUBLIC)
	for i in 0 ..< ots.chains {
		value: Digest
		copy(value[:], signature[8 + N * (1 + i):])
		value = chain(&key.id, leaf, i, digit(&digits, i, ots.width), 1 << ots.width - 1, value)
		hash.sha256_add(&ends, value[:])
	}
	return root(&key.id, leaf | 1 << height, hash.sha256_end(&ends), path) == key.root
}

// The top of the tree that has this one-time key at a leaf, and beside the way up the hashes in `path`.
@(private)
root :: proc "contextless" (id: ^[16]u8, node: u32, ots_public: Digest, path: []u8) -> Digest {
	node, value := node, ots_public
	value = hash_of(id, node, LEAF, value[:])
	for rest := path; node > 1; rest = rest[N:] {
		if node & 1 != 0 {
			value = hash_of(id, node / 2, INNER, rest[:N], value[:])
		} else {
			value = hash_of(id, node / 2, INNER, value[:], rest[:N])
		}
		node /= 2
	}
	return value
}

// The hash of a message and its checksum, to be read as digits.
// https://www.rfc-editor.org/rfc/rfc8554.html#section-4.4 and 4.5
message_digits :: proc "contextless" (ots: Ots, id: ^[16]u8, leaf: u32, randomizer, message: []u8) -> (digits: [N + 2]u8) {
	digest := hash_of(id, leaf, MESSAGE, randomizer, message)
	copy(digits[:], digest[:])
	sum := u16(0)
	for i in 0 ..< N * 8 / int(ots.width) {
		sum += u16(1 << ots.width - 1) - u16(digit(&digits, i, ots.width))
	}
	sum <<= ots.shift
	digits[N], digits[N + 1] = u8(sum >> 8), u8(sum)
	return
}

// https://www.rfc-editor.org/rfc/rfc8554.html#section-3.1.3
digit :: proc "contextless" (digits: ^[N + 2]u8, i: int, width: uint) -> int {
	at := uint(i) * width
	return int(digits[at / 8] >> (8 - width - at % 8)) & (1 << width - 1)
}

// Goes on with the hashes of one digit, from one step to another.
chain :: proc "contextless" (id: ^[16]u8, leaf: u32, number, from, to: int, value: Digest) -> Digest {
	value := value
	for step in from ..< to {
		at := [1]u8{u8(step)}
		value = hash_of(id, leaf, u16(number), at[:], value[:])
	}
	return value
}

hash_of :: proc "contextless" (id: ^[16]u8, number: u32, purpose: u16, parts: ..[]u8) -> Digest {
	h: hash.Sha256
	hash_begin(&h, id, number, purpose)
	for part in parts {
		hash.sha256_add(&h, part)
	}
	return hash.sha256_end(&h)
}

hash_begin :: proc "contextless" (h: ^hash.Sha256, id: ^[16]u8, number: u32, purpose: u16) {
	hash.sha256_begin(h)
	hash.sha256_add(h, id[:])
	numbers := [6]u8{u8(number >> 24), u8(number >> 16), u8(number >> 8), u8(number), u8(purpose >> 8), u8(purpose)}
	hash.sha256_add(h, numbers[:])
}

@(private)
number_read :: proc "contextless" (from: []u8) -> u32 {
	return u32(from[0]) << 24 | u32(from[1]) << 16 | u32(from[2]) << 8 | u32(from[3])
}
