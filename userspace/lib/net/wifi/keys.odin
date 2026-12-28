#+vet !unused-procedures
// The keys of WPA2: from the passphrase to those of a connection, and the messages that settle them.
// IEEE 802.11-2020, 12.7
package wifi

import "lib:crypto/cipher"
import "lib:crypto/hash"
import "lib:crypto/secret"

KEY_BYTES :: 16

Master_Key :: [32]u8

@(private)
Pair_Keys :: struct {
	confirm: [KEY_BYTES]u8, // proves that a message is from someone who has the master key
	encrypt: [KEY_BYTES]u8, // wraps other keys
	traffic: [KEY_BYTES]u8,
}

@(private)
Keys :: struct {
	pair:   Traffic_Key,
	groups: [4]Traffic_Key, // for broadcasts, by the number each frame has
}

// 8 to 63 characters, or the key itself as 64 hexadecimal digits. J.4: PBKDF2 of RFC 8018,
// section 5.2 with the name of the network as the salt, and 4096 rounds.
master_key :: proc "contextless" (passphrase: string, name: string) -> (key: Master_Key, ok: bool) {
	if len(passphrase) == 64 {
		good := ~u32(0)
		for i in 0 ..< 32 {
			high, is_high := digit(passphrase[2 * i])
			low, is_low := digit(passphrase[2 * i + 1])
			key[i] = high << 4 | low
			good &= is_high & is_low
		}
		return key, good != 0
	}
	if len(passphrase) < 8 || len(passphrase) > 63 {
		return
	}
	for i in 0 ..< len(passphrase) {
		if passphrase[i] < 32 || passphrase[i] > 126 {
			return
		}
	}
	hash.pbkdf2_sha1(transmute([]u8)passphrase, transmute([]u8)name, 4096, key[:])
	return key, true

	// `good` is all ones, or 0 if it is no digit. No jump tells which one it was.
	digit :: proc "contextless" (letter: u8) -> (value: u8, good: u32) {
		c := u32(letter)
		small := c | 0x20
		number, above := secret.between(c, '0', '9'), secret.between(small, 'a', 'f')
		return u8(number & (c - '0') | above & (small - 'a' + 10)), number | above
	}
}

// 12.7.1.3: from both addresses and both nonces, the smaller one of each first
pair_keys :: proc "contextless" (master: ^Master_Key, a, b: [6]u8, nonce_a, nonce_b: [32]u8) -> (keys: Pair_Keys) {
	data: [2 * 6 + 2 * 32]u8
	addresses, nonces := [2][6]u8{a, b}, [2][32]u8{nonce_a, nonce_b}
	if less(b, a) {
		addresses = addresses.yx
	}
	if less(nonce_b, nonce_a) {
		nonces = nonces.yx
	}
	(^[2][6]u8)(&data[0])^ = addresses
	(^[2][32]u8)(&data[12])^ = nonces
	hash.prf_sha1(master[:], "Pairwise key expansion", data[:], ([^]u8)(&keys)[:size_of(keys)])
	return

	less :: proc "contextless" (a, b: [$N]u8) -> bool {
		for i in 0 ..< N {
			if a[i] != b[i] {
				return a[i] < b[i]
			}
		}
		return false
	}
}

// 12.7.2, behind the 4 bytes that IEEE Std 802.1X puts before every such message
Key_Message :: struct #packed {
	version:     u8,
	type:        u8,
	length:      u16be, // of all from `descriptor` on
	descriptor:  u8,
	info:        u16be,
	key_length:  u16be,
	replay:      u64be,
	nonce:       [32]u8,
	iv:          [16]u8,
	received:    [8]u8, // the counter of a group's key, low byte first
	reserved:    [8]u8,
	mic:         [16]u8,
	data_length: u16be,
}
#assert(size_of(Key_Message) == 99)

KEY_MESSAGE_TYPE :: 3
KEY_DESCRIPTOR   :: 2

// Of `info`
KEY_VERSION_MASK :: 7
KEY_VERSION      :: 2 // HMAC-SHA1-128 and the AES key wrap
KEY_PAIR         :: 1 << 3
KEY_INSTALL      :: 1 << 6
KEY_ACK          :: 1 << 7
KEY_MIC          :: 1 << 8
KEY_SECURE       :: 1 << 9
KEY_ERROR        :: 1 << 10
KEY_REQUEST      :: 1 << 11
KEY_ENCRYPTED    :: 1 << 12

// The message in what an EAPOL frame holds, and the data behind it
key_message_read :: proc "contextless" (text: []u8) -> (m: ^Key_Message, data: []u8, ok: bool) {
	if len(text) < size_of(Key_Message) {
		return
	}
	m = (^Key_Message)(raw_data(text))
	length := int(m.data_length)
	if m.type != KEY_MESSAGE_TYPE || m.descriptor != KEY_DESCRIPTOR || length > len(text) - size_of(Key_Message) ||
	   int(m.length) + 4 != size_of(Key_Message) + length {
		return
	}
	return m, text[size_of(Key_Message):][:length], true
}

// The MIC is over the message with zeroes in its place. 12.7.2
key_mic :: proc "contextless" (confirm: ^[KEY_BYTES]u8, text: []u8) -> (mic: [16]u8) {
	m := (^Key_Message)(raw_data(text))
	kept := m.mic
	m.mic = {}
	digest := hash.hmac_sha1(confirm[:], text)
	m.mic = kept
	copy(mic[:], digest[:])
	return
}

key_mic_is_right :: proc "contextless" (confirm: ^[KEY_BYTES]u8, text: []u8) -> bool {
	m := (^Key_Message)(raw_data(text))
	return secret.equal(key_mic(confirm, text), m.mic)
}

@(private)
Group_Key :: struct {
	id:     u8,
	secret: [KEY_BYTES]u8,
	found:  bool,
}

// Unwraps the data of a message in place, and looks for the key of the group and the element of the access point.
// 12.7.2: elements of the vendor 00-0F-AC, among others
@(private)
key_data_read :: proc "contextless" (keys: ^Pair_Keys, data: []u8) -> (group: Group_Key, rsn: []u8, ok: bool) {
	k: cipher.Key
	defer secret.wipe(&k)
	cipher.key_set(&k, .Aes_128_Gcm, keys.encrypt[:])
	rest := cipher.key_unwrap(&k, data) or_return
	for id, e in element_next(&rest) {
		switch id {
		case ELEMENT_RSN:
			if rsn == nil {
				rsn = e
			}
		case ELEMENT_VENDOR:
			GROUP_KEY :: [4]u8{0x00, 0x0F, 0xAC, 1}
			if len(e) == 6 + KEY_BYTES && (^[4]u8)(raw_data(e))^ == GROUP_KEY {
				group = {id = e[4] & 3, secret = (^[KEY_BYTES]u8)(&e[6])^, found = true}
			}
		}
	}
	return group, rsn, true
}