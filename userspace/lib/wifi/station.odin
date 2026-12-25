#+vet !unused-procedures
// Joining a network and staying in it. IEEE 802.11-2020, 11.3 and 12.7.6
package wifi

import "lib:crypto/hash"
import "lib:crypto/secret"

State :: enum u8 {
	Idle,
	Authenticating,
	Associating,
	Agreeing, // on keys
	Connected,
	Failed, // `problem` says why
}

Problem :: enum u8 {
	None,
	Security, // the network wants what we do not have
	Unencrypted, // it wants no passphrase, and there is one
	Bad_Passphrase, // it cannot be one
	No_Answer,
	Refused, // `code` is the status
	Wrong_Passphrase, // most likely: the access point did not go on after our proof
	Ended, // by the access point; `code` is the reason
}

problem_text :: proc "contextless" (p: Problem) -> string {
	switch p {
	case .None:
	case .Security:         return "The network wants a kind of security or speed that is not here"
	case .Unencrypted:      return "The network has no encryption, but there is a passphrase for it"
	case .Bad_Passphrase:   return "A passphrase has 8 to 63 characters"
	case .No_Answer:        return "The access point does not answer"
	case .Refused:          return "The access point refused"
	case .Wrong_Passphrase: return "The passphrase seems to be wrong"
	case .Ended:            return "The access point ended the connection"
	}
	return ""
}

STEP_US      :: 300_000 // our choice: how long an answer may take before we ask again
STEPS_MOST   :: 4 // our choice
AGREE_US     :: 5_000_000 // our choice: for all of the handshake
LISTEN_BEACONS :: 10 // our choice, and what the card is told

// Takes a frame to send, which is only valid during the call.
Send :: #type proc "contextless" (user_ptr: rawptr, frame: []u8)

Station :: struct {
	state:     State,
	problem:   Problem,
	code:      u16,
	id:        u16, // that the access point gave us. 9.4.1.8
	mac:       [6]u8,
	network:   Network,
	master:    Master_Key,
	seed:      [32]u8, // for nonces
	nonces:    u64, // how many there were
	fresh:     Pair_Keys, // agreed on, but not in use yet
	pending:   bool, // `fresh` has keys
	proven:    bool, // we have shown that we know the master key
	confirmed: Pair_Keys, // in use
	is_agreed: bool, // `confirmed` has keys
	nonce:     [32]u8, // ours
	replay:    u64, // of the last message with a right MIC
	replayed:  bool, // there was one
	keys:      Keys,
	steps:     int,
	due_us:    u64,
	send:      Send,
	user_ptr:  rawptr,
}

// Begins with asking. The card has to be on the channel already. `seed` is random.
station_begin :: proc "contextless" (s: ^Station, mac: [6]u8, network: ^Network, passphrase: string, seed: [32]u8, now: u64, send: Send, user_ptr: rawptr) {
	target := network^
	secret.wipe(s)
	s.mac, s.network, s.seed, s.send, s.user_ptr = mac, target, seed, send, user_ptr
	switch network.security {
	case .Other:
		station_fail(s, .Security)
		return
	case .Wpa2:
		ok := master_set(s, passphrase)
		secret.stack_wipe(STACK_BYTES)
		if !ok {
			station_fail(s, .Bad_Passphrase)
			return
		}
	case .Open: // anybody can give a network the name of one that we trust
		if passphrase != "" {
			station_fail(s, .Unencrypted)
			return
		}
	}
	s.state = .Authenticating
	s.due_us = now
	station_tick(s, now)
}

@(private)
master_set :: #force_no_inline proc "contextless" (s: ^Station, passphrase: string) -> (ok: bool) {
	s.master, ok = master_key(passphrase, network_name(&s.network))
	return
}

// Says goodbye, if there is anyone to say it to. 9.3.3.12; the reason is that we leave. 9.4.1.7
station_end :: proc "contextless" (s: ^Station) {
	if s.state >= .Associating && s.state <= .Connected {
		frame: [HEADER_BYTES + 2]u8
		header_put(s, frame[:], FRAME_DEAUTHENTICATE)
		frame[HEADER_BYTES] = 3
		s.send(s.user_ptr, frame[:])
	}
	secret.wipe(s)
}

@(private)
station_fail :: proc "contextless" (s: ^Station, problem: Problem, code: u16 = 0) {
	s.state, s.problem, s.code = .Failed, problem, code
	secret.wipe(&s.keys)
	secret.wipe(&s.fresh)
	secret.wipe(&s.confirmed)
	secret.wipe(&s.master)
	secret.wipe(&s.seed)
	s.pending, s.is_agreed = false, false
	s.due_us = 0
}

// Asks again, or gives up. Returns when to come back; 0: not before something arrives.
station_tick :: proc "contextless" (s: ^Station, now: u64) -> u64 {
	if s.due_us == 0 || now < s.due_us {
		return s.due_us
	}
	#partial switch s.state {
	case .Authenticating, .Associating:
		if s.steps == STEPS_MOST {
			station_fail(s, .No_Answer)
			break
		}
		s.steps += 1
		s.due_us = now + STEP_US
		if s.state == .Authenticating {
			authenticate(s)
		} else {
			associate(s)
		}
	case .Agreeing:
		station_fail(s, .Wrong_Passphrase if s.proven else .No_Answer)
	case:
		s.due_us = 0
	}
	return s.due_us
}

@(private)
station_step :: proc "contextless" (s: ^Station, state: State, now: u64) {
	s.state, s.steps, s.due_us = state, 0, now
	station_tick(s, now)
}

@(private)
header_put :: proc "contextless" (s: ^Station, frame: []u8, type: u8) {
	(^Header)(raw_data(frame))^ = {type = type, to = s.network.bssid, from = s.mac, third = s.network.bssid}
}

// 9.3.3.11: open system, first of two. That it proves nothing is what 12.7.6 is for.
@(private)
authenticate :: proc "contextless" (s: ^Station) {
	frame: [HEADER_BYTES + 6]u8
	header_put(s, frame[:], FRAME_AUTHENTICATE)
	frame[HEADER_BYTES + 2] = 1
	s.send(s.user_ptr, frame[:])
}

// 9.3.3.5
@(private)
associate :: proc "contextless" (s: ^Station) {
	n := &s.network
	frame: [HEADER_BYTES + 4 + (2 + NETWORK_NAME_MOST) + (2 + 2 + RATES_MOST) + len(OUR_RSN)]u8
	header_put(s, frame[:], FRAME_ASSOCIATE_REQUEST)
	capability := u16(CAPABILITY_MEMBER) | n.capability & (CAPABILITY_PRIVACY | CAPABILITY_SHORT_PREAMBLE | CAPABILITY_SHORT_SLOT)
	at := HEADER_BYTES
	frame[at], frame[at + 1], frame[at + 2] = u8(capability), u8(capability >> 8), LISTEN_BEACONS
	at += 4
	at += element_put(frame[at:], ELEMENT_NAME, n.name[:n.name_count])
	first := min(int(n.rate_count), RATES_FIRST_ELEMENT)
	at += element_put(frame[at:], ELEMENT_RATES, n.rates[:first])
	if int(n.rate_count) > first {
		at += element_put(frame[at:], ELEMENT_RATES_MORE, n.rates[first:n.rate_count])
	}
	if n.security == .Wpa2 {
		at += copy(frame[at:], OUR_RSN[:])
	}
	s.send(s.user_ptr, frame[:at])
}

@(private)
element_put :: proc "contextless" (to: []u8, id: u8, body: []u8) -> int {
	to[0], to[1] = id, u8(len(body))
	return 2 + copy(to[2:], body)
}

// A frame that arrived. If it was data, `ethernet` is what it held, in the same memory.
station_receive :: proc "contextless" (s: ^Station, frame: []u8, now: u64) -> (ethernet: []u8) {
	if len(frame) < HEADER_BYTES || s.state == .Idle || s.state == .Failed {
		return
	}
	h := (^Header)(raw_data(frame))
	if h.from != s.network.bssid || (h.to != s.mac && h.to[0] & 1 == 0) || h.flags & FLAG_FRAGMENTS != 0 || h.sequence & 0xF != 0 {
		return
	}
	if h.type == FRAME_DATA {
		return data_receive(s, frame, now)
	}
	body := frame[HEADER_BYTES:]
	word :: proc "contextless" (body: []u8, at: int) -> u16 {
		return u16(body[at]) | u16(body[at + 1]) << 8
	}
	switch h.type {
	case FRAME_AUTHENTICATE: // 9.3.3.11
		if s.state == .Authenticating && len(body) >= 6 && word(body, 0) == 0 && word(body, 2) == 2 {
			if status := word(body, 4); status != 0 {
				station_fail(s, .Refused, status)
				return
			}
			station_step(s, .Associating, now)
		}
	case FRAME_ASSOCIATE_RESPONSE: // 9.3.3.6
		if s.state == .Associating && len(body) >= 6 {
			if status := word(body, 2); status != 0 {
				station_fail(s, .Refused, status)
				return
			}
			s.id = word(body, 4) & 0x3FFF // the two high bits are always set. 9.4.1.8
			if s.network.security == .Open {
				s.state, s.due_us = .Connected, 0
			} else {
				s.state, s.due_us = .Agreeing, now + AGREE_US
			}
		}
	case FRAME_DEAUTHENTICATE, FRAME_DISASSOCIATE: // 9.3.3.12, 9.3.3.4
		if len(body) >= 2 && h.flags & FLAG_PROTECTED == 0 {
			reason := word(body, 0)
			if s.state == .Agreeing && s.proven {
				station_fail(s, .Wrong_Passphrase, reason)
			} else {
				station_fail(s, .Ended, reason)
			}
		}
	}
	return
}

ETHERTYPE_EAPOL :: 0x888E

@(private)
data_receive :: proc "contextless" (s: ^Station, frame: []u8, now: u64) -> (ethernet: []u8) {
	h := (^Header)(raw_data(frame))
	if s.state < .Agreeing && s.state != .Associating || h.flags & (FLAG_TO_SYSTEM | FLAG_FROM_SYSTEM) != FLAG_FROM_SYSTEM || h.third == s.mac {
		return // the last: a broadcast of ours comes back
	}
	is_sealed := h.flags & FLAG_PROTECTED != 0
	text := frame[HEADER_BYTES:]
	if is_sealed {
		text = ccmp_open(&s.keys, frame) or_else nil
	}
	if len(text) < SNAP_BYTES || (^[6]u8)(raw_data(text))^ != SNAP {
		return
	}
	type := u16(text[6]) << 8 | u16(text[7])
	if type == ETHERTYPE_EAPOL {
		if s.network.security == .Wpa2 && h.to == s.mac {
			key_receive(s, text[SNAP_BYTES:], is_sealed, now)
			secret.stack_wipe(STACK_BYTES)
		}
		return
	}
	if s.state != .Connected || is_sealed != (s.network.security == .Wpa2) {
		return
	}
	// The type is in its place already, and before it there is room for both addresses.
	to, from := h.to, h.third
	at := (HEADER_BYTES + CCMP_BYTES if is_sealed else HEADER_BYTES) + SNAP_BYTES - ETHERNET_BYTES
	ethernet = frame[at:][:ETHERNET_BYTES + len(text) - SNAP_BYTES]
	(^[6]u8)(&ethernet[0])^ = to
	(^[6]u8)(&ethernet[6])^ = from
	return
}

SNAP :: [6]u8{0xAA, 0xAA, 0x03, 0, 0, 0} // RFC 1042, "Header Format"; the type follows

// Makes the frame for an Ethernet frame of `length` bytes that is at ETHERNET_AT of `buffer`, which has room for
// FRAME_BYTES_MOST. nil if there is no connection. The frame may begin a little later than the buffer.
station_wrap :: proc "contextless" (s: ^Station, buffer: []u8, length: int) -> []u8 {
	if s.state != .Connected || length < ETHERNET_BYTES || length > ETHERNET_BYTES + 1500 || len(buffer) < FRAME_BYTES_MOST {
		return nil
	}
	return data_wrap(s, buffer, length, s.network.security == .Wpa2)
}

@(private)
data_wrap :: proc "contextless" (s: ^Station, buffer: []u8, length: int, seal: bool) -> []u8 {
	to := (^[6]u8)(&buffer[ETHERNET_AT])^
	(^[6]u8)(&buffer[HEADER_BYTES + CCMP_BYTES])^ = SNAP
	at := 0 if seal else CCMP_BYTES
	end := ETHERNET_AT + length + (CCMP_BYTES if seal else 0)
	frame := buffer[at:end]
	(^Header)(raw_data(frame))^ = {type = FRAME_DATA, flags = FLAG_TO_SYSTEM, to = s.network.bssid, from = s.mac, third = to}
	if seal {
		ccmp_seal(&s.keys.pair, 0, frame)
	}
	return frame
}

// -- The 4-way handshake and the one for a new key of the group. 12.7.6 and 12.7.7 --

// What `stack_wipe` has to reach below it: keys on their way to their places
@(private)
STACK_BYTES :: 4096

@(private)
key_receive :: #force_no_inline proc "contextless" (s: ^Station, padded: []u8, is_sealed: bool, now: u64) {
	m, data, ok := key_message_read(padded)
	if !ok || s.state == .Associating {
		return
	}
	text := padded[:size_of(Key_Message) + len(data)]
	info := u16(m.info)
	if info & KEY_VERSION_MASK != KEY_VERSION || info & KEY_ACK == 0 || info & (KEY_ERROR | KEY_REQUEST) != 0 {
		return
	}
	// 12.7.2: a message from before is not looked at.
	replay := u64(m.replay)
	if s.replayed && replay <= s.replay {
		return
	}
	if s.is_agreed && !is_sealed && info & KEY_PAIR == 0 {
		return
	}
	switch {
	case info & KEY_PAIR != 0 && info & KEY_MIC == 0: // 12.7.6.2. Nothing proves yet who sent it.
		if s.is_agreed && !is_sealed {
			return
		}
		// If this comes again, the access point may still take our answer to the first one, so the nonce stays the same.
		if !s.pending {
			s.nonce = nonce_make(s)
		}
		s.fresh = pair_keys(&s.master, s.network.bssid, s.mac, m.nonce, s.nonce)
		s.pending = true
		key_send(s, &s.fresh, KEY_VERSION | KEY_PAIR | KEY_MIC, replay, &s.nonce, OUR_RSN[:], is_sealed) // 12.7.6.3
		s.proven = true
	case info & KEY_PAIR != 0: // 12.7.6.4
		// The same message again means that ours was lost: it gets the same answer, and the keys stay as they are.
		keys := &s.fresh if s.pending else &s.confirmed
		if !s.pending && !s.is_agreed || info & (KEY_SECURE | KEY_ENCRYPTED | KEY_INSTALL) != KEY_SECURE | KEY_ENCRYPTED | KEY_INSTALL ||
		   !key_mic_is_right(&keys.confirm, text) {
			return
		}
		received := group_counter(m)
		defer secret.wipe_bytes(data) // the key of the group is in it, unwrapped
		group, rsn, is_right := key_data_read(keys, data)
		if !is_right {
			return
		}
		// 12.7.6.4: what the access point says now, with proof, has to be what its beacons said without.
		if string(rsn) != string(s.network.rsn[:s.network.rsn_count]) || !group.found {
			station_fail(s, .Security)
			return
		}
		s.replay, s.replayed = replay, true
		key_send(s, keys, KEY_VERSION | KEY_PAIR | KEY_MIC | KEY_SECURE, replay, nil, nil, is_sealed) // 12.7.6.5
		if s.pending {
			s.confirmed = s.fresh
			secret.wipe(&s.fresh)
			s.pending, s.is_agreed = false, true
			traffic_key_set(&s.keys.pair, s.confirmed.traffic, 0)
		}
		traffic_key_set(&s.keys.groups[group.id], group.secret, received)
		s.state, s.due_us = .Connected, 0
	case: // 12.7.7.2
		if !s.is_agreed || info & (KEY_SECURE | KEY_ENCRYPTED | KEY_MIC) != KEY_SECURE | KEY_ENCRYPTED | KEY_MIC ||
		   !key_mic_is_right(&s.confirmed.confirm, text) {
			return
		}
		received := group_counter(m)
		defer secret.wipe_bytes(data)
		group, _, is_right := key_data_read(&s.confirmed, data)
		if !is_right || !group.found {
			return
		}
		s.replay, s.replayed = replay, true
		traffic_key_set(&s.keys.groups[group.id], group.secret, received)
		key_send(s, &s.confirmed, KEY_VERSION | KEY_MIC | KEY_SECURE, replay, nil, nil, is_sealed) // 12.7.7.3
	}
}

@(private)
group_counter :: proc "contextless" (m: ^Key_Message) -> (n: u64) {
	for i in 0 ..< 6 {
		n |= u64(m.received[i]) << (8 * uint(i))
	}
	return
}

// 12.7.5: from a random seed, and a count so that none comes twice
@(private)
nonce_make :: proc "contextless" (s: ^Station) -> (nonce: [32]u8) {
	data: [6 + 8]u8
	(^[6]u8)(&data[0])^ = s.mac
	(^[8]u8)(&data[6])^ = transmute([8]u8)s.nonces
	s.nonces += 1
	hash.prf_sha1(s.seed[:], "Init Counter", data[:], nonce[:])
	return
}

@(private)
key_send :: proc "contextless" (s: ^Station, keys: ^Pair_Keys, info: u16, replay: u64, nonce: ^[32]u8, data: []u8, seal: bool) {
	buffer: [HEADER_BYTES + CCMP_BYTES + SNAP_BYTES + size_of(Key_Message) + len(OUR_RSN) + CCMP_BYTES]u8
	ethernet := buffer[ETHERNET_AT:]
	(^[6]u8)(&ethernet[0])^ = s.network.bssid
	ethernet[12], ethernet[13] = ETHERTYPE_EAPOL >> 8, ETHERTYPE_EAPOL & 0xFF
	text := ethernet[ETHERNET_BYTES:][:size_of(Key_Message) + len(data)]
	m := (^Key_Message)(raw_data(text))
	m^ = {
		version     = 1, // what every access point takes
		type        = KEY_MESSAGE_TYPE,
		length      = u16be(len(text) - 4),
		descriptor  = KEY_DESCRIPTOR,
		info        = u16be(info),
		replay      = u64be(replay),
		data_length = u16be(len(data)),
	}
	if nonce != nil {
		m.nonce = nonce^
	}
	copy(text[size_of(Key_Message):], data)
	m.mic = key_mic(&keys.confirm, text)
	s.send(s.user_ptr, data_wrap(s, buffer[:], ETHERNET_BYTES + len(text), seal))
}