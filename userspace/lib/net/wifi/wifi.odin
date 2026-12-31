/*
What a station says to a Wi-Fi access point: which networks there are, joining one, the keys of WPA2 with a passphrase,
and frames to and from Ethernet. No device and no clock: the caller passes frames and times in, and gets frames to send.

IEEE 802.11-2020 (https://standards.ieee.org/ieee/802.11/7028/), RFC 1042 for what is in a data frame. Left out: WPA3,
WPA, WEP and 802.1X; protected management frames, so networks that insist on them; QoS, and with it aggregation and all
rates above 54 Mbit/s; fragments; roaming between access points. Services 74
*/
// [doc:services/74#74]
package wifi

// 9.2.4.1: the first byte holds the type and subtype, the second flags
FRAME_ASSOCIATE_REQUEST  :: 0x00
FRAME_ASSOCIATE_RESPONSE :: 0x10
FRAME_PROBE_RESPONSE     :: 0x50
FRAME_BEACON             :: 0x80
FRAME_DISASSOCIATE       :: 0xA0
FRAME_AUTHENTICATE       :: 0xB0
FRAME_DEAUTHENTICATE     :: 0xC0
FRAME_DATA               :: 0x08

FLAG_TO_SYSTEM   :: 0x01
FLAG_FROM_SYSTEM :: 0x02
FLAG_FRAGMENTS   :: 0x04
FLAG_PROTECTED   :: 0x40

// The header of every frame here. 9.2.3, with three addresses
Header :: struct #packed {
	type:     u8,
	flags:    u8,
	duration: u16le, // by the card
	to:       [6]u8,
	from:     [6]u8,
	third:    [6]u8, // the network's, or with data the other end's
	sequence: u16le, // by the card; the low 4 bits are the fragment
}
#assert(size_of(Header) == 24)

HEADER_BYTES     :: size_of(Header)
CCMP_BYTES       :: 8 // 12.5.3.2, and as many for the MIC at the end
SNAP_BYTES       :: 8 // RFC 1042, "Header Format"
ETHERNET_BYTES   :: 14
ETHERNET_AT      :: HEADER_BYTES + CCMP_BYTES + SNAP_BYTES - ETHERNET_BYTES // see `station_wrap`
FRAME_BYTES_MOST :: HEADER_BYTES + CCMP_BYTES + SNAP_BYTES + 1500 + CCMP_BYTES

NETWORK_NAME_MOST  :: 32 // 9.4.2.2
RATES_MOST         :: 12 // all there are without 802.11n
RSN_BYTES_MOST     :: 64 // our choice, for the element of the access point

Security :: enum u8 {
	Open,
	Wpa2, // with a passphrase
	Other, // nothing we can do
}

// As its beacon tells
Network :: struct {
	bssid:      [6]u8,
	channel:    u8, // above 14: in the band of 5 GHz
	signal:     i8, // dBm
	security:   Security,
	name_count: u8,
	rate_count: u8,
	rsn_count:  u8,
	name:       [NETWORK_NAME_MOST]u8, // any bytes at all
	interval:   u16, // from one beacon to the next, in units of 1024 us
	capability: u16,
	dtim:       u8, // beacons from one that announces broadcasts to the next; 0: not said
	rates:      [RATES_MOST]u8, // those we have too, in 500 kbit/s; the high bit marks what every member must have
	rsn:        [RSN_BYTES_MOST]u8, // the element as it was, to compare it later
}

network_name :: proc "contextless" (n: ^Network) -> string {
	return string(n.name[:n.name_count])
}

// 9.4.2.1: elements follow each other as a number, a length and a body.
element_next :: proc "contextless" (rest: ^[]u8) -> (id: u8, body: []u8, ok: bool) {
	r := rest^
	if len(r) < 2 || len(r) - 2 < int(r[1]) {
		return
	}
	rest^ = r[2 + int(r[1]):]
	return r[0], r[2:][:r[1]], true
}

ELEMENT_NAME           :: 0
ELEMENT_RATES          :: 1
ELEMENT_CHANNEL        :: 3
ELEMENT_TIM            :: 5
ELEMENT_RSN            :: 48
ELEMENT_RATES_MORE     :: 50
ELEMENT_HT_OPERATION   :: 61
ELEMENT_VENDOR         :: 221

CAPABILITY_MEMBER         :: 1 << 0 // 9.4.1.4: of an infrastructure network
CAPABILITY_PRIVACY        :: 1 << 4
CAPABILITY_SHORT_PREAMBLE :: 1 << 5
CAPABILITY_SHORT_SLOT     :: 1 << 10

// 9.4.2.3. The first four are those of 802.11b, which only the band of 2.4 GHz has.
@(rodata)
OUR_RATES := [RATES_MOST]u8{2, 4, 11, 22, 12, 18, 24, 36, 48, 72, 96, 108}

RATES_FIRST_ELEMENT :: 8

// What a beacon or a response to a probe tells. `channel` is where it was heard, and its own word counts for more.
beacon_read :: proc "contextless" (frame: []u8, channel: u8, signal: i8) -> (n: Network, ok: bool) {
	FIXED :: 8 + 2 + 2 // 9.3.3.2: a timestamp, the interval and the capabilities
	if len(frame) < HEADER_BYTES + FIXED || (frame[0] != FRAME_BEACON && frame[0] != FRAME_PROBE_RESPONSE) {
		return
	}
	header := (^Header)(raw_data(frame))
	body := frame[HEADER_BYTES:]
	n = {bssid = header.third, channel = channel, signal = signal}
	n.interval = u16(body[8]) | u16(body[9]) << 8
	n.capability = u16(body[10]) | u16(body[11]) << 8
	if n.capability & CAPABILITY_MEMBER == 0 || n.bssid[0] & 1 != 0 || n.interval == 0 {
		return
	}
	n.security = .Other if n.capability & CAPABILITY_PRIVACY != 0 else .Open
	named, demanding := false, false
	rest := body[FIXED:]
	for id, e in element_next(&rest) {
		switch id {
		case ELEMENT_NAME:
			if len(e) > NETWORK_NAME_MOST {
				return
			}
			if !named {
				named = true
				n.name_count = u8(copy(n.name[:], e))
			}
		case ELEMENT_RATES, ELEMENT_RATES_MORE:
			for rate in e {
				// Marked, and none of ours: the network wants something newer of its members, such as 802.11n.
				if !rate_add(&n, rate) && rate & 0x80 != 0 {
					demanding = true
				}
			}
		case ELEMENT_CHANNEL:
			if len(e) >= 1 && channel <= 14 && e[0] >= 1 && e[0] <= 14 {
				n.channel = e[0]
			}
		case ELEMENT_HT_OPERATION:
			if len(e) >= 1 && channel > 14 && e[0] > 14 {
				n.channel = e[0]
			}
		case ELEMENT_TIM:
			if len(e) >= 2 {
				n.dtim = e[1]
			}
		case ELEMENT_RSN:
			if n.rsn_count == 0 && len(e) <= RSN_BYTES_MOST {
				n.rsn_count = u8(copy(n.rsn[:], e))
				n.security = rsn_read(e)
			}
		}
	}
	if demanding || n.rate_count == 0 {
		n.security = .Other
	}
	return n, true
}

@(private)
rate_add :: proc "contextless" (n: ^Network, rate: u8) -> bool {
	for our, i in OUR_RATES {
		if our != rate & 0x7F || (n.channel > 14 && i < 4) {
			continue
		}
		for have in n.rates[:n.rate_count] {
			if have & 0x7F == our {
				return true
			}
		}
		n.rates[n.rate_count] = rate // there is room: each of ours is in it once
		n.rate_count += 1
		return true
	}
	return false
}

// 9.4.2.24: a version, the cipher for groups, and lists of ciphers for pairs and of ways to agree on keys
@(private)
rsn_read :: proc "contextless" (body: []u8) -> Security {
	CIPHER_CCMP :: [4]u8{0x00, 0x0F, 0xAC, 4}
	KEYS_PSK    :: [4]u8{0x00, 0x0F, 0xAC, 2}
	list_has :: proc "contextless" (rest: ^[]u8, wanted: [4]u8) -> bool {
		r := rest^
		if len(r) < 2 {
			return false
		}
		count := int(r[0]) | int(r[1]) << 8
		r = r[2:]
		if count > len(r) / 4 {
			return false
		}
		rest^ = r[count * 4:]
		for i in 0 ..< count {
			if (^[4]u8)(&r[i * 4])^ == wanted {
				return true
			}
		}
		return false
	}
	if len(body) < 6 || body[0] != 1 || body[1] != 0 || (^[4]u8)(&body[2])^ != CIPHER_CCMP {
		return .Other
	}
	rest := body[6:]
	if !list_has(&rest, CIPHER_CCMP) || !list_has(&rest, KEYS_PSK) {
		return .Other
	}
	PROTECTION_REQUIRED :: 1 << 6 // of management frames. 9.4.2.24
	if len(rest) >= 2 && rest[0] & PROTECTION_REQUIRED != 0 {
		return .Other
	}
	return .Wpa2
}

// What we ask for: CCMP and a passphrase
@(private, rodata)
OUR_RSN := [?]u8{
	ELEMENT_RSN, 20,
	1, 0,
	0x00, 0x0F, 0xAC, 4,
	1, 0, 0x00, 0x0F, 0xAC, 4,
	1, 0, 0x00, 0x0F, 0xAC, 2,
	0, 0,
}