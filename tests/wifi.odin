package tests

import "base:runtime"
import "core:crypto/hash"
import core_hmac "core:crypto/hmac"
import "core:slice"
import "core:testing"
import "lib:crypto/cipher"
import "lib:wifi"

// The examples of IEEE 802.11-2020, annex J
@(test)
wifi_master_keys :: proc(t: ^testing.T) {
	A, Z :: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "ZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZZ"
	for example in ([][3]string {
			{"password", "IEEE", "f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e"},
			{"ThisIsAPassword", "ThisIsASSID", "0dc0d6eb90555ed6419756b9a15ec3e3209b63df707dd508d14581f8982721af"},
			{A, Z, "becb93866bb8c3832cb777c2f559807c8c59afcb6eae734885001300a981cc62"},
		}) {
		key, ok := wifi.master_key(example[0], example[1])
		testing.expect(t, ok && key == unhex_32(example[2]))
		// The digits are the key itself, whatever the network is called.
		key, ok = wifi.master_key(example[2], "")
		testing.expect(t, ok && key == unhex_32(example[2]))
	}
	for bad in ([]string{"", "7 chars", "umlaut \xC3\xA4", "a tab\there", "0dc0d6eb90555ed6419756b9a15ec3e3209b63df707dd508d14581f8982721ag", A + A + "a"}) {
		_, ok := wifi.master_key(bad, "IEEE")
		testing.expectf(t, !ok, "%q is no passphrase", bad)
	}
}

// Those of annex J again, and the keys do not depend on whose address and nonce comes first.
@(test)
wifi_pair_keys_and_ccmp :: proc(t: ^testing.T) {
	master := unhex_32("0dc0d6eb90555ed6419756b9a15ec3e3209b63df707dd508d14581f8982721af")
	access, station := [6]u8{0xA0, 0xA1, 0xA1, 0xA3, 0xA4, 0xA5}, [6]u8{0xB0, 0xB1, 0xB2, 0xB3, 0xB4, 0xB5}
	theirs := unhex_32("e0e1e2e3e4e5e6e7e8e9f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff000102030405")
	ours := unhex_32("c0c1c2c3c4c5c6c7c8c9d0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5")
	keys := wifi.pair_keys(&master, access, station, theirs, ours)
	testing.expect(t, slice.equal(keys.confirm[:], unhex("379f9852d0199236b94e407ce4c00ec8")))
	testing.expect(t, slice.equal(keys.encrypt[:], unhex("47c9edc01c2c6e5b4910caddfb3e51a7")))
	testing.expect(t, slice.equal(keys.traffic[:], unhex("b2360c79e9710fdd58bea93deaf06599")))
	testing.expect(t, wifi.pair_keys(&master, station, access, ours, theirs) == keys)

	k: wifi.Station
	k.keys.pair.is_set, k.keys.pair.sent = true, 0xB5039776E70C - 1
	cipher.key_set(&k.keys.pair.key, .Aes_128_Gcm, unhex("c97c1f67ce371185514a8a19f2bdd52f"))
	header, text := unhex("0848c32c0fd2e128a57c5030f1844408abaea5b8fcba8033"), unhex("f8ba1a55d02f85ae967bb62fb6cda8eb7e78a050")
	sealed := unhex("0ce700207697 03b5 f3d0a2fe9a3dbf2342a643e43246e80c3c04d019 7845ce0b16f97623")
	frame := slice.concatenate([][]u8{header, make([]u8, 8, context.temp_allocator), text, make([]u8, 8, context.temp_allocator)}, context.temp_allocator)
	wifi.ccmp_seal(&k.keys.pair, 0, frame)
	testing.expect(t, slice.equal(frame[24:], sealed))
	k.keys.groups[0] = k.keys.pair // the address in the example is one of a group
	k.keys.groups[0].received = 0xB5039776E70C - 1
	out, ok := wifi.ccmp_open(&k.keys, frame)
	testing.expect(t, ok && slice.equal(out, text))
}

// -- An access point --

@(private = "file")
Access_Point :: struct {
	bssid, station:            [6]u8,
	master:                    [32]u8,
	nonce:                     [32]u8,
	confirm, encrypt, traffic: []u8,
	replay, sent:              int,
	rsn:                       []u8, // the element that it shows
	heard:                     [dynamic][]u8,
}

@(private = "file")
hmac :: proc(key: []u8, parts: ..[]u8) -> [20]u8 {
	c: core_hmac.Context
	core_hmac.init(&c, hash.Algorithm.Insecure_SHA1, key)
	for part in parts {
		core_hmac.update(&c, part)
	}
	digest: [20]u8
	core_hmac.final(&c, digest[:])
	return digest
}

@(private = "file")
frame_of :: proc(a: ^Access_Point, type, flags: u8, to, third: [6]u8, body: []u8) -> []u8 {
	to, from, third := to, a.bssid, third
	return slice.concatenate([][]u8{{type, flags, 0, 0}, to[:], from[:], third[:], {0, 0}, body}, context.temp_allocator)
}

@(private = "file")
SNAP :: []u8{0xAA, 0xAA, 3, 0, 0, 0}

// Encrypts as the other end would, with block by block of core. 12.5.3.3
@(private = "file")
sealed_of :: proc(frame, key: []u8, id: u8, n: int) -> []u8 {
	header := slice.clone(frame[:24], context.temp_allocator)
	header[1] |= 0x40
	n_bytes := [6]u8{u8(n), u8(n >> 8), u8(n >> 16), u8(n >> 24), u8(n >> 32), u8(n >> 40)}
	nonce: [13]u8
	copy(nonce[1:], header[10:16])
	for b, i in n_bytes {
		nonce[12 - i] = b
	}
	extra := slice.concatenate([][]u8{{header[0] & 0x8F, header[1] & 0xC7}, header[4:22], {header[22] & 15, 0}}, context.temp_allocator)
	text, tag := ccm_of_core(key, nonce, extra, frame[24:])
	return slice.concatenate([][]u8{header, {n_bytes[0], n_bytes[1], 0, id << 6 | 0x20}, n_bytes[2:], text, tag[:]}, context.temp_allocator)
}

@(private = "file")
data_of :: proc(a: ^Access_Point, to: [6]u8, type: int, payload: []u8, key: []u8 = nil, id: u8 = 0) -> []u8 {
	far := [6]u8{2, 0, 0, 0, 0, 77} if type != 0x888E else a.bssid
	frame := frame_of(a, 0x08, 2, to, far, slice.concatenate([][]u8{SNAP, {u8(type >> 8), u8(type)}, payload}, context.temp_allocator))
	if key == nil {
		return frame
	}
	a.sent += 1
	return sealed_of(frame, key, id, a.sent)
}

// One of the messages of the handshake, 12.7.2. The data is wrapped if the message says so.
@(private = "file")
key_message :: proc(a: ^Access_Point, info: int, data: []u8, received := 0) -> []u8 {
	a.replay += 1
	data := data
	if info & wifi.KEY_ENCRYPTED != 0 {
		data = slice.concatenate([][]u8{data, {0xDD}}, context.temp_allocator)
		data = slice.concatenate([][]u8{data, make([]u8, -len(data) & 7, context.temp_allocator)}, context.temp_allocator)
		data = key_wrap_of_core(a.encrypt, data)
	}
	b := make([dynamic]u8, context.temp_allocator)
	append(&b, 2, 3, u8((95 + len(data)) >> 8), u8(95 + len(data)), 2, u8(info >> 8), u8(info), 0, 16)
	for i in 0 ..< 8 {
		append(&b, u8(a.replay >> uint(56 - 8 * i)))
	}
	append(&b, ..a.nonce[:])
	append(&b, ..make([]u8, 16, context.temp_allocator))
	for i in 0 ..< 8 {
		append(&b, u8(received >> uint(8 * i)))
	}
	append(&b, ..make([]u8, 8 + 16, context.temp_allocator))
	append(&b, u8(len(data) >> 8), u8(len(data)))
	append(&b, ..data)
	if info & wifi.KEY_MIC != 0 {
		mic := hmac(a.confirm, b[:])
		copy(b[81:97], mic[:16])
	}
	return b[:]
}

@(private = "file")
MESSAGE_1 :: wifi.KEY_VERSION | wifi.KEY_PAIR | wifi.KEY_ACK
@(private = "file")
MESSAGE_3 :: MESSAGE_1 | wifi.KEY_MIC | wifi.KEY_SECURE | wifi.KEY_ENCRYPTED | wifi.KEY_INSTALL
@(private = "file")
GROUP_MESSAGE :: wifi.KEY_VERSION | wifi.KEY_ACK | wifi.KEY_MIC | wifi.KEY_SECURE | wifi.KEY_ENCRYPTED

@(private = "file")
group_element :: proc(id: u8, key: []u8) -> []u8 {
	return slice.concatenate([][]u8{{0xDD, 22, 0, 0x0F, 0xAC, 1, id, 0}, key}, context.temp_allocator)
}

// What an answer has: its MIC has to be right, and with it our nonce makes the keys of the other end. 12.7.1.3
@(private = "file")
answer_take :: proc(t: ^testing.T, a: ^Access_Point, frame: []u8, takes_keys: bool, loc := #caller_location) -> (info: int) {
	text := slice.clone(frame[32:], context.temp_allocator)
	testing.expect(t, len(text) >= 99 && text[1] == 3 && int(text[2]) << 8 + int(text[3]) + 4 == len(text), loc = loc)
	if takes_keys {
		ours, theirs := text[17:49], a.nonce[:]
		first, second := (a.bssid[:] if string(a.bssid[:]) < string(a.station[:]) else a.station[:]), (a.station[:] if string(a.bssid[:]) < string(a.station[:]) else a.bssid[:])
		low, high := (ours if string(ours) < string(theirs) else theirs), (theirs if string(ours) < string(theirs) else ours)
		keys := make([dynamic]u8, context.temp_allocator)
		for i in 0 ..< 3 {
			part := hmac(a.master[:], transmute([]u8)string("Pairwise key expansion\x00"), first, second, low, high, {u8(i)})
			append(&keys, ..part[:])
		}
		a.confirm, a.encrypt, a.traffic = keys[:16], keys[16:32], keys[32:48]
	}
	mic := slice.clone(text[81:97], context.temp_allocator)
	slice.zero(text[81:97])
	right := hmac(a.confirm, text)
	testing.expect(t, slice.equal(mic, right[:16]), "the MIC of the station is wrong", loc = loc)
	return int(text[5]) << 8 | int(text[6])
}

@(private = "file")
RSN := [?]u8{1, 0, 0, 0x0F, 0xAC, 4, 1, 0, 0, 0x0F, 0xAC, 4, 2, 0, 0, 0x0F, 0xAC, 2, 0, 0x0F, 0xAC, 8, 0x8C, 0}

@(private = "file")
beacon_of :: proc(a: ^Access_Point, elements: []u8, capability: u8 = 0x11) -> []u8 {
	return frame_of(a, 0x80, 0, 255, a.bssid, slice.concatenate([][]u8{make([]u8, 8, context.temp_allocator), {100, 0, capability, 4}, elements}, context.temp_allocator))
}

@(private = "file")
elements_of :: proc() -> []u8 {
	return slice.concatenate([][]u8{{0, 4, 'I', 'E', 'E', 'E'}, {1, 8, 0x82, 0x84, 0x8B, 0x96, 12, 18, 24, 36}, {3, 1, 6}, {5, 4, 0, 3, 0, 0}, {50, 4, 48, 72, 96, 108}, {48, len(RSN)}, RSN[:], {221, 3, 0, 0x50, 0xF2}}, context.temp_allocator)
}

@(private = "file")
hear :: proc "contextless" (user_ptr: rawptr, frame: []u8) {
	a := (^Access_Point)(user_ptr)
	context = g_context
	append(&a.heard, slice.clone(frame, context.temp_allocator))
}
@(private = "file")
g_context: runtime.Context

@(private = "file")
access_point :: proc() -> (a: Access_Point) {
	g_context = context
	a = {bssid = {2, 1, 1, 1, 1, 1}, station = {2, 0, 0, 0, 0, 9}, master = unhex_32("f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e")}
	a.nonce = unhex_32("80c1c2c3c4c5c6c7c8c9d0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5")
	a.rsn = slice.concatenate([][]u8{{48, len(RSN)}, RSN[:]}, context.temp_allocator)
	a.heard = make([dynamic][]u8, context.temp_allocator)
	return
}

// Up to where the keys are to be agreed on
@(private = "file")
joined :: proc(t: ^testing.T, a: ^Access_Point, s: ^wifi.Station, passphrase := "password") {
	n, ok := wifi.beacon_read(beacon_of(a, elements_of()), 6, -40)
	testing.expect(t, ok && n.security == .Wpa2)
	wifi.station_begin(s, a.station, &n, passphrase, unhex_32("0dc0d6eb90555ed6419756b9a15ec3e3209b63df707dd508d14581f8982721af"), 1000, hear, a)
	testing.expect_value(t, s.state, wifi.State.Authenticating)
	wifi.station_receive(s, frame_of(a, 0xB0, 0, a.station, a.bssid, {0, 0, 2, 0, 0, 0}), 2000)
	testing.expect_value(t, s.state, wifi.State.Associating)
	wifi.station_receive(s, frame_of(a, 0x10, 0, a.station, a.bssid, {0x11, 4, 0, 0, 1, 0xC0}), 3000)
	testing.expect_value(t, s.state, wifi.State.Agreeing)
	testing.expect_value(t, len(a.heard), 2)
	testing.expect(t, slice.equal(a.heard[0][:24], unhex("b0000000 020101010101 020000000009 020101010101 0000")))
	// 9.3.3.5: what we ask for has the name, all rates and CCMP with a passphrase.
	request := a.heard[1]
	testing.expect(t, request[0] == 0 && request[24] & 0x11 == 0x11 && s.id == 1)
	rest := request[28:]
	seen := 0
	for id, body in wifi.element_next(&rest) {
		switch id {
		case 0:  testing.expect_value(t, string(body), "IEEE")
		case 1:  testing.expect(t, slice.equal(body, []u8{0x82, 0x84, 0x8B, 0x96, 12, 18, 24, 36}))
		case 50: testing.expect(t, slice.equal(body, []u8{48, 72, 96, 108}))
		case 48: testing.expect(t, slice.equal(body, unhex("0100 000fac04 0100 000fac04 0100 000fac02 0000")))
		case:    continue
		}
		seen += 1
	}
	testing.expect(t, seen == 4 && len(rest) == 0)
	clear(&a.heard)
}

@(private = "file")
GROUP := [2][16]u8{0 ..< 2 = 7}

@(private = "file")
connected :: proc(t: ^testing.T, a: ^Access_Point, s: ^wifi.Station) {
	joined(t, a, s)
	wifi.station_receive(s, data_of(a, a.station, 0x888E, key_message(a, MESSAGE_1, nil)), 4000)
	answer_take(t, a, a.heard[0], true)
	wifi.station_receive(s, data_of(a, a.station, 0x888E, key_message(a, MESSAGE_3, slice.concatenate([][]u8{a.rsn, group_element(1, GROUP[0][:])}, context.temp_allocator), 40)), 5000)
	testing.expect_value(t, s.state, wifi.State.Connected)
	clear(&a.heard)
}

// 12.7.6, with the first message twice: the access point waited too short a time for the answer, and takes that to the
// first one when it comes. After that all frames are encrypted, and the third message again gets its answer but does not
// begin the counters anew, which would let the same key stream come twice.
@(test)
wifi_joins_and_stays :: proc(t: ^testing.T) {
	a := access_point()
	s := new(wifi.Station)
	defer free(s)
	joined(t, &a, s)
	first, second := key_message(&a, MESSAGE_1, nil), key_message(&a, MESSAGE_1, nil)
	wifi.station_receive(s, data_of(&a, a.station, 0x888E, first), 4000)
	wifi.station_receive(s, data_of(&a, a.station, 0x888E, second), 4100)
	testing.expect_value(t, len(a.heard), 2)
	testing.expect_value(t, answer_take(t, &a, a.heard[0], true), wifi.KEY_VERSION | wifi.KEY_PAIR | wifi.KEY_MIC)
	testing.expect(t, slice.equal(a.heard[0][32 + 99:], unhex("3014 0100 000fac04 0100 000fac04 0100 000fac02 0000")))
	third := slice.concatenate([][]u8{a.rsn, group_element(1, GROUP[0][:])}, context.temp_allocator)

	// With a wrong MIC, or a counter from before, nothing happens.
	bad := key_message(&a, MESSAGE_3, third, 40)
	bad[20] ~= 1
	wifi.station_receive(s, data_of(&a, a.station, 0x888E, bad), 4200)
	testing.expect_value(t, s.state, wifi.State.Agreeing)
	good := key_message(&a, MESSAGE_3, third, 40)
	wifi.station_receive(s, data_of(&a, a.station, 0x888E, slice.clone(good, context.temp_allocator)), 5000)
	testing.expect_value(t, s.state, wifi.State.Connected)
	testing.expect_value(t, len(a.heard), 3)
	if s.state != .Connected || len(a.heard) != 3 {
		return
	}
	testing.expect_value(t, answer_take(t, &a, a.heard[2], false), wifi.KEY_VERSION | wifi.KEY_PAIR | wifi.KEY_MIC | wifi.KEY_SECURE)
	clear(&a.heard)

	// To us, and to all. A counter that was seen, or that the third message says was used, is not taken.
	one := data_of(&a, a.station, 0x0800, {1, 2, 3}, a.traffic)
	testing.expect(t, slice.equal(wifi.station_receive(s, slice.clone(one, context.temp_allocator), 6000), unhex("020000000009 02000000004d 0800 010203")))
	testing.expect(t, wifi.station_receive(s, slice.clone(one, context.temp_allocator), 6000) == nil)
	a.sent = 39
	testing.expect(t, wifi.station_receive(s, data_of(&a, 255, 0x0806, {9}, GROUP[0][:], 1), 6000) == nil)
	testing.expect(t, slice.equal(wifi.station_receive(s, data_of(&a, 255, 0x0806, {9}, GROUP[0][:], 1), 6000), unhex("ffffffffffff 02000000004d 0806 09")))
	testing.expect(t, wifi.station_receive(s, data_of(&a, 255, 0x0806, {9}, GROUP[0][:], 2), 6000) == nil)
	testing.expect(t, wifi.station_receive(s, data_of(&a, a.station, 0x0800, {9}), 6000) == nil) // not encrypted

	put :: proc(t: ^testing.T, a: ^Access_Point, s: ^wifi.Station, n: int) {
		buffer: [wifi.FRAME_BYTES_MOST]u8
		copy(buffer[wifi.ETHERNET_AT:], unhex("02000000004d 020000000009 0800 0a0b0c"))
		frame := wifi.station_wrap(s, buffer[:], 17)
		header := slice.concatenate([][]u8{{8, 1, 0, 0}, a.bssid[:], a.station[:], unhex("02000000004d 0000"), SNAP, unhex("0800 0a0b0c")}, context.temp_allocator)
		testing.expect(t, slice.equal(frame, sealed_of(header, a.traffic, 0, n)))
	}
	put(t, &a, s, 1)
	put(t, &a, s, 2)

	// The third message again: as it was, it is too old. With a new counter it is answered, and nothing begins anew.
	wifi.station_receive(s, data_of(&a, a.station, 0x888E, slice.clone(good, context.temp_allocator)), 7000)
	testing.expect_value(t, len(a.heard), 0)
	wifi.station_receive(s, data_of(&a, a.station, 0x888E, key_message(&a, MESSAGE_3, third, 0)), 7000)
	testing.expect_value(t, len(a.heard), 1)
	put(t, &a, s, 3)
	testing.expect(t, wifi.station_receive(s, slice.clone(one, context.temp_allocator), 7000) == nil)
	a.sent = 39
	testing.expect(t, wifi.station_receive(s, data_of(&a, 255, 0x0806, {9}, GROUP[0][:], 1), 7000) == nil)

	// A new key for all, 12.7.7: only encrypted now, and the one before still counts.
	other := key_message(&a, GROUP_MESSAGE, group_element(2, GROUP[1][:]), 7)
	a.sent = 1000
	clear(&a.heard)
	wifi.station_receive(s, data_of(&a, a.station, 0x888E, slice.clone(other, context.temp_allocator)), 8000)
	testing.expect_value(t, len(a.heard), 0)
	wifi.station_receive(s, data_of(&a, a.station, 0x888E, slice.clone(other, context.temp_allocator), a.traffic), 8000)
	testing.expect_value(t, len(a.heard), 1)
	testing.expect(t, wifi.station_receive(s, data_of(&a, 255, 0x0806, {9}, GROUP[1][:], 2), 8000) != nil)
	testing.expect(t, wifi.station_receive(s, data_of(&a, 255, 0x0806, {9}, GROUP[0][:], 1), 8000) != nil)

	// The first message without encryption: from anybody, so it is not looked at.
	clear(&a.heard)
	wifi.station_receive(s, data_of(&a, a.station, 0x888E, key_message(&a, MESSAGE_1, nil)), 9000)
	testing.expect_value(t, len(a.heard), 0)
	put(t, &a, s, 5) // the 4 was the answer to the key for all
	stranger := a
	stranger.bssid[5] = 2
	wifi.station_receive(s, frame_of(&stranger, 0xC0, 0, a.station, a.bssid, {7, 0}), 9000)
	testing.expect_value(t, s.state, wifi.State.Connected)
	wifi.station_receive(s, frame_of(&a, 0xC0, 0, a.station, a.bssid, {7, 0}), 9000)
	testing.expect(t, s.state == .Failed && s.problem == .Ended && s.code == 7)
	testing.expect(t, s.master == {} && s.keys == {})
}

@(test)
wifi_says_why_it_failed :: proc(t: ^testing.T) {
	s := new(wifi.Station)
	defer free(s)

	// Nobody answers: four times, and then no more.
	a := access_point()
	n, _ := wifi.beacon_read(beacon_of(&a, elements_of()), 6, -40)
	now := u64(1000)
	wifi.station_begin(s, a.station, &n, "password", {}, now, hear, &a)
	for due := s.due_us; due != 0; due = wifi.station_tick(s, now) {
		now = due
	}
	testing.expect(t, s.problem == .No_Answer && len(a.heard) == wifi.STEPS_MOST)

	clear(&a.heard)

	// The other end has another passphrase: it does not go on after our proof.
	joined(t, &a, s, "Password")
	wifi.station_receive(s, data_of(&a, a.station, 0x888E, key_message(&a, MESSAGE_1, nil)), 4000)
	wifi.station_tick(s, 4000 + wifi.AGREE_US)
	testing.expect_value(t, s.problem, wifi.Problem.Wrong_Passphrase)

	// It says with proof that it is another network than its beacons said, or gives no key for the group.
	other := slice.clone(a.rsn, context.temp_allocator)
	other[len(other) - 2] = 0
	for data in ([][]u8{slice.concatenate([][]u8{other, group_element(1, GROUP[0][:])}, context.temp_allocator), a.rsn, group_element(1, GROUP[0][:])}) {
		clear(&a.heard)
		a.replay = 0
		joined(t, &a, s)
		wifi.station_receive(s, data_of(&a, a.station, 0x888E, key_message(&a, MESSAGE_1, nil)), 4000)
		answer_take(t, &a, a.heard[0], true)
		wifi.station_receive(s, data_of(&a, a.station, 0x888E, key_message(&a, MESSAGE_3, data)), 5000)
		testing.expect(t, s.state == .Failed && s.problem == .Security)
	}

	// An open one is not joined with a passphrase, and one that has another way not at all.
	n.security = .Open
	wifi.station_begin(s, a.station, &n, "password", {}, now, hear, &a)
	testing.expect_value(t, s.problem, wifi.Problem.Unencrypted)
	n.security = .Other
	wifi.station_begin(s, a.station, &n, "password", {}, now, hear, &a)
	testing.expect_value(t, s.problem, wifi.Problem.Security)
}

@(test)
wifi_reads_beacons :: proc(t: ^testing.T) {
	a := access_point()
	elements := elements_of()
	whole := beacon_of(&a, elements)
	n, ok := wifi.beacon_read(whole, 1, -40)
	testing.expect(t, ok && wifi.network_name(&n) == "IEEE" && n.channel == 6 && n.dtim == 3 && n.interval == 100 && n.rate_count == 12)
	testing.expect(t, n.security == .Wpa2 && slice.equal(n.rsn[:n.rsn_count], RSN[:]) && n.bssid == a.bssid)

	// Cut anywhere, it says what the elements that are still whole say.
	ends := make([dynamic]int, context.temp_allocator)
	for at := 0; at < len(elements); at += 2 + int(elements[at + 1]) {
		append(&ends, at)
	}
	append(&ends, len(elements))
	for cut in 0 ..= len(whole) {
		n, ok = wifi.beacon_read(slice.clone(whole[:cut], context.temp_allocator), 1, -40)
		testing.expect_value(t, ok, cut >= 36)
		has :: proc(ends: []int, cut, i: int) -> bool {
			return cut - 36 >= ends[i + 1]
		}
		if ok {
			testing.expect_value(t, n.name_count, 4 if has(ends[:], cut, 0) else 0)
			testing.expect_value(t, n.rate_count, 12 if has(ends[:], cut, 4) else 8 if has(ends[:], cut, 1) else 0)
			testing.expect_value(t, n.channel, 6 if has(ends[:], cut, 2) else 1)
			testing.expect_value(t, n.security, wifi.Security.Wpa2 if has(ends[:], cut, 5) else .Other)
		}
	}

	// What is changed in the element for security: another version or cipher, lists longer than it is, too little, and
	// protection of management frames as a must
	Change :: struct {
		at:       int,
		value:    u8,
		security: wifi.Security,
	}
	for c in ([]Change{{0, 2, .Other}, {5, 2, .Other}, {11, 2, .Other}, {6, 0, .Other}, {6, 200, .Other}, {7, 1, .Other}, {12, 200, .Other}, {17, 8, .Other}, {17, 1, .Other}, {22, 0xCC, .Other}, {22, 0, .Wpa2}}) {
		changed := slice.clone(RSN[:], context.temp_allocator)
		changed[c.at] = c.value
		n, _ = wifi.beacon_read(beacon_of(&a, slice.concatenate([][]u8{elements[:ends[5]], {48, u8(len(changed))}, changed}, context.temp_allocator)), 1, 0)
		testing.expectf(t, n.security == c.security, "%v: %v", c, n.security)
	}
	for size in 0 ..< len(RSN) {
		n, _ = wifi.beacon_read(beacon_of(&a, slice.concatenate([][]u8{elements[:ends[5]], {48, u8(size)}, RSN[:size]}, context.temp_allocator)), 1, 0)
		testing.expect_value(t, n.security, wifi.Security.Wpa2 if size >= 22 else .Other)
	}
	n, _ = wifi.beacon_read(beacon_of(&a, slice.concatenate([][]u8{elements, {48, 2, 1, 0}}, context.temp_allocator)), 1, 0) // the first one counts
	testing.expect_value(t, n.security, wifi.Security.Wpa2)
	n, _ = wifi.beacon_read(beacon_of(&a, elements[:ends[5]], 1), 1, 0)
	testing.expect_value(t, n.security, wifi.Security.Open)
	n, _ = wifi.beacon_read(beacon_of(&a, slice.concatenate([][]u8{{1, 2, 0x82, 0xFF}, elements}, context.temp_allocator)), 1, 0) // a rate that it insists on, and we do not have
	testing.expect_value(t, n.security, wifi.Security.Other)
	long := slice.concatenate([][]u8{{0, 33}, make([]u8, 33, context.temp_allocator)}, context.temp_allocator)
	_, ok = wifi.beacon_read(beacon_of(&a, long), 1, 0)
	testing.expect(t, !ok)
}

// Whatever comes at whatever time, nothing breaks, and a frame that was changed is not data.
@(test)
wifi_survives_damage :: proc(t: ^testing.T) {
	a := access_point()
	base := new(wifi.Station)
	s := new(wifi.Station)
	defer {
		free(base)
		free(s)
	}
	connected(t, &a, base)
	dice: Dice
	a.sent = 100
	frames := [][]u8 {
		data_of(&a, a.station, 0x0800, roll_bytes(&dice, 40), a.traffic),
		data_of(&a, 255, 0x0800, roll_bytes(&dice, 40), GROUP[0][:], 1),
		data_of(&a, a.station, 0x888E, key_message(&a, GROUP_MESSAGE, group_element(2, GROUP[1][:])), a.traffic),
		data_of(&a, a.station, 0x888E, key_message(&a, MESSAGE_1, nil), a.traffic),
		data_of(&a, a.station, 0x888E, key_message(&a, MESSAGE_3, slice.concatenate([][]u8{a.rsn, group_element(1, GROUP[0][:])}, context.temp_allocator))),
		frame_of(&a, 0xB0, 0, a.station, a.bssid, {0, 0, 2, 0, 0, 0}),
		frame_of(&a, 0x10, 0, a.station, a.bssid, {0x11, 4, 0, 0, 1, 0xC0}),
		frame_of(&a, 0xA0, 0, a.station, a.bssid, {8, 0}),
	}
	for frame, i in frames {
		for state in wifi.State.Authenticating ..= wifi.State.Connected {
			for cut in 0 ..= len(frame) + 40 {
				s^ = base^
				s.state = state
				if state < .Connected {
					s.is_agreed, s.pending = false, cut % 2 == 0
					s.fresh = s.confirmed
				}
				bytes := slice.clone(frame[:min(cut, len(frame))], context.temp_allocator)
				at := -1
				if cut > len(frame) {
					at = roll(&dice, len(bytes))
					bytes[at] ~= u8(1 + roll(&dice, 255))
				}
				got := wifi.station_receive(s, bytes, 9000)
				if got != nil {
					// Only the duration, and the bits that a repetition changes, are not proven.
					harmless := at < 0 || at == 1 || at == 2 || at == 3 || at == 22 || at == 23 || at == 26 // and one of the header that means nothing
					testing.expectf(t, i < 2 && state == .Connected && harmless, "frame %d in %v, cut %d, changed at %d", i, state, cut, at)
				}
			}
		}
	}
}
