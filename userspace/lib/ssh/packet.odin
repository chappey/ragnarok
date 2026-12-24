package lib_ssh

import "lib:crypto/cipher"
import "lib:crypto/secret"

/*
Packets: a length, padding, and what keeps them secret and whole.
https://www.rfc-editor.org/rfc/rfc4253.html#section-6
https://datatracker.ietf.org/doc/html/draft-ietf-sshm-chacha20-poly1305-04#section-6
https://www.rfc-editor.org/rfc/rfc5647.html#section-7
*/

PACKET_MOST :: 35000 // https://www.rfc-editor.org/rfc/rfc4253.html#section-6.1
TAG_BYTES   :: 16

Cipher :: enum u8 {
	None,
	Chacha,
	Aes_256,
	Aes_128,
}

// One way of the connection.
Direction :: struct {
	kind:     Cipher,
	key:      cipher.Key,
	length:   [8]u32, // the key for the length alone, of ChaCha20
	nonce:    [12]u8, // of AES
	sequence: u32, // https://www.rfc-editor.org/rfc/rfc4253.html#section-6.4
	bytes:    u64, // under this key
}

// The key bytes that a cipher takes from the exchange.
@(private)
key_bytes :: proc "contextless" (kind: Cipher) -> int {
	switch kind {
	case .None:
	case .Chacha:  return 64
	case .Aes_256: return 32
	case .Aes_128: return 16
	}
	return 0
}

@(private)
direction_set :: proc "contextless" (d: ^Direction, kind: Cipher, key, nonce: []u8) {
	secrets_forget(d) // of another cipher, perhaps
	d.kind, d.bytes = kind, 0
	switch kind {
	case .None:
	case .Chacha:
		cipher.key_set(&d.key, .Chacha20_Poly1305, key[:32])
		for &word, i in d.length {
			b := key[32 + 4 * i:]
			word = u32(b[0]) | u32(b[1]) << 8 | u32(b[2]) << 16 | u32(b[3]) << 24
		}
	case .Aes_256, .Aes_128:
		cipher.key_set(&d.key, .Aes_256_Gcm if kind == .Aes_256 else .Aes_128_Gcm, key)
		copy(d.nonce[:], nonce)
	}
}

// Nothing can be sent or read with it from then on.
@(private)
secrets_forget :: proc "contextless" (d: ^Direction) {
	secret.wipe(&d.key)
	secret.wipe(&d.length)
	secret.wipe(&d.nonce)
}

// ChaCha20 as SSH has it counts blocks in 64 bits, whose upper half is zero, before a nonce of 8 bytes.
@(private)
chacha_nonce :: proc "contextless" (d: ^Direction) -> (nonce: [12]u8) {
	u32_store(nonce[8:], d.sequence)
	return
}

// https://www.rfc-editor.org/rfc/rfc5647.html#section-7.1
@(private)
nonce_next :: proc "contextless" (nonce: ^[12]u8) {
	for i := 11; i >= 4; i -= 1 {
		nonce[i] += 1
		if nonce[i] != 0 {
			return
		}
	}
}

@(private)
direction_step :: proc "contextless" (d: ^Direction, bytes: int) {
	d.sequence += 1
	d.bytes += u64(bytes)
	if d.kind == .Aes_128 || d.kind == .Aes_256 {
		nonce_next(&d.nonce)
	}
}

// The next packet at the start of `data`, decrypted in place. 0 bytes: there is not all of it yet.
@(private)
packet_open :: proc "contextless" (d: ^Direction, data: []u8) -> (payload: []u8, bytes: int, error: Error) {
	if len(data) < 4 {
		return
	}
	head: [4]u8
	copy(head[:], data)
	if d.kind == .Chacha {
		cipher.chacha_xor(&d.length, 0, chacha_nonce(d), head[:])
	}
	length := int(u32_load(head[:]))
	tag := 0 if d.kind == .None else TAG_BYTES
	// The length itself counts for the padding only where it is encrypted along with the rest.
	padded := length + 4 if d.kind == .None else length
	block := 16 if d.kind == .Aes_128 || d.kind == .Aes_256 else 8
	if length > PACKET_MOST || length < 8 || padded % block != 0 {
		return nil, 0, .Tampered if d.kind != .None else .Malformed
	}
	bytes = 4 + length + tag
	if len(data) < bytes {
		return nil, 0, .None
	}
	body := data[4:][:length]
	expected: [16]u8
	copy(expected[:], data[4 + length:bytes])
	switch d.kind {
	case .None:
	case .Chacha:
		nonce := chacha_nonce(d)
		made := cipher.poly_tag_plain(&d.key.chacha, nonce, data[:4 + length])
		if !secret.equal(made, expected) {
			return nil, 0, .Tampered
		}
		cipher.chacha_xor(&d.key.chacha, 1, nonce, body)
	case .Aes_256, .Aes_128:
		if !cipher.open(&d.key, d.nonce, data[:4], body, expected) {
			return nil, 0, .Tampered
		}
	}
	direction_step(d, bytes)
	padding := int(body[0])
	if padding < 4 || padding > length - 2 { // there is always a number of a message
		return nil, 0, .Malformed
	}
	return body[1:length - padding], bytes, .None
}

// Puts a packet around the payload that is at into[5:] already. Returns its size, or 0 if it does not fit.
@(private)
packet_seal :: proc "contextless" (d: ^Direction, into: []u8, payload: int, random: Random, user_ptr: rawptr) -> int {
	block := 16 if d.kind == .Aes_128 || d.kind == .Aes_256 else 8
	front := 5 if d.kind == .None else 1 // of the bytes before the payload, those that count for the padding
	padding := block - (front + payload) % block
	if padding < 4 {
		padding += block
	}
	length := 1 + payload + padding
	tag := 0 if d.kind == .None else TAG_BYTES
	if 4 + length + tag > len(into) {
		return 0
	}
	u32_store(into, u32(length))
	into[4] = u8(padding)
	random(user_ptr, into[5 + payload:][:padding])
	body := into[4:][:length]
	made: [16]u8
	switch d.kind {
	case .None:
	case .Chacha:
		nonce := chacha_nonce(d)
		cipher.chacha_xor(&d.length, 0, nonce, into[:4])
		cipher.chacha_xor(&d.key.chacha, 1, nonce, body)
		made = cipher.poly_tag_plain(&d.key.chacha, nonce, into[:4 + length])
	case .Aes_256, .Aes_128:
		made = cipher.seal(&d.key, d.nonce, into[:4], body)
	}
	copy(into[4 + length:][:tag], made[:])
	direction_step(d, 4 + length + tag)
	return 4 + length + tag
}
