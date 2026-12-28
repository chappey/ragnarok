#+vet !unused-procedures
// CCMP: how data frames are encrypted, with a number that never comes back. IEEE 802.11-2020, 12.5.3
package wifi

import "lib:crypto/cipher"
import "lib:crypto/secret"

@(private)
Traffic_Key :: struct {
	key:      cipher.Key,
	is_set:   bool,
	secret:   [16]u8, // to see whether another one is the same
	sent:     u64, // counters of the last frames, of 48 bits
	received: u64,
}

// A key that is there already must not come again: its counters would begin anew, and so would the key stream.
@(private)
traffic_key_set :: proc "contextless" (k: ^Traffic_Key, key: [16]u8, received: u64) {
	if k.is_set && secret.equal(k.secret, key) {
		return
	}
	secret.wipe(k)
	k.is_set, k.secret, k.received = true, key, received
	cipher.key_set(&k.key, .Aes_128_Gcm, k.secret[:])
}

// Encrypts a frame whose text begins behind the room for the CCMP header, and has room for the MIC behind it.
// 12.5.3.3
ccmp_seal :: proc "contextless" (k: ^Traffic_Key, id: u8, frame: []u8) {
	k.sent += 1
	(^Header)(raw_data(frame)).flags |= FLAG_PROTECTED
	n := k.sent
	// 12.5.3.2. The bit says that the counter has all six bytes.
	(^[CCMP_BYTES]u8)(&frame[HEADER_BYTES])^ = {u8(n), u8(n >> 8), 0, id << 6 | 1 << 5, u8(n >> 16), u8(n >> 24), u8(n >> 32), u8(n >> 40)}
	extra := ccmp_extra(frame)
	end := len(frame) - CCMP_BYTES
	(^[8]u8)(&frame[end])^ = cipher.ccm_seal(&k.key, ccmp_nonce(frame, n), extra[:], frame[HEADER_BYTES + CCMP_BYTES:end])
}

// The text, decrypted in place. 12.5.3.4
ccmp_open :: proc "contextless" (keys: ^Keys, frame: []u8) -> (text: []u8, ok: bool) {
	if len(frame) < HEADER_BYTES + 2 * CCMP_BYTES {
		return
	}
	c := (^[CCMP_BYTES]u8)(&frame[HEADER_BYTES])^
	if c[3] & (1 << 5) == 0 {
		return
	}
	k := &keys.groups[c[3] >> 6] if (^Header)(raw_data(frame)).to[0] & 1 != 0 else &keys.pair
	n := u64(c[0]) | u64(c[1]) << 8 | u64(c[4]) << 16 | u64(c[5]) << 24 | u64(c[6]) << 32 | u64(c[7]) << 40
	if !k.is_set || n <= k.received { // 12.5.3.4: seen before
		return
	}
	extra := ccmp_extra(frame)
	end := len(frame) - CCMP_BYTES
	text = frame[HEADER_BYTES + CCMP_BYTES:end]
	if !cipher.ccm_open(&k.key, ccmp_nonce(frame, n), extra[:], text, (^[8]u8)(&frame[end])^) {
		return nil, false
	}
	k.received = n
	return text, true
}

// The header without what a repetition may change. 12.5.3.3
@(private)
ccmp_extra :: proc "contextless" (frame: []u8) -> (extra: [22]u8) {
	extra[0] = frame[0] & 0x8F
	extra[1] = frame[1] & 0xC7
	copy(extra[2:20], frame[4:22])
	extra[20] = frame[22] & 0x0F
	return
}

// The priority, which is 0, the sender, and the counter with its high byte first. 12.5.3.3
@(private)
ccmp_nonce :: proc "contextless" (frame: []u8, n: u64) -> (nonce: [13]u8) {
	copy(nonce[1:7], frame[10:16])
	for i in 0 ..< 6 {
		nonce[7 + i] = u8(n >> (40 - 8 * uint(i)))
	}
	return
}