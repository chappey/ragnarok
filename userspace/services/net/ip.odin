package net

import "base:intrinsics"

// IPv4 addresses are stored as IPv4-mapped IPv6 addresses, https://www.rfc-editor.org/rfc/rfc4291.html#section-2.5.5.2
Address :: [16]u8

HOPS :: 64 // https://www.rfc-editor.org/rfc/rfc1122.html, 3.2.1.7, leaves the number to us

BROADCAST :: [4]u8{255, 255, 255, 255}

// The lease from DHCP, RFC 2131
V4 :: struct {
	address: [4]u8, // 0: none
	mask:    [4]u8,
	router:  [4]u8,
	dns:     Address,
	ntp:     Address, // 0: none
}

g_v4: V4

mapped :: proc "contextless" (a: [4]u8) -> Address {
	return {10 = 255, 11 = 255, 12 = a[0], 13 = a[1], 14 = a[2], 15 = a[3]}
}

is_v4 :: proc "contextless" (a: Address) -> bool {
	return transmute(u128be)a >> 32 == 0xFFFF
}

v4_of :: proc "contextless" (a: Address) -> [4]u8 {
	return {a[12], a[13], a[14], a[15]}
}

// A packet being built in the next slot
Packet :: struct {
	frame:    []u8,
	body:     []u8, // room for what the IP header carries
	from, to: Address,
	protocol: u8,
}

// Our address for packets to `to`, and the next hop: the host itself or the router.
route :: proc "contextless" (to: Address) -> (from, next: Address, ok: bool) {
	if !is_v4(to) {
		return route_v6(to)
	}
	if g_v4.address == {} {
		return
	}
	here, there, mask := transmute(u32)g_v4.address, transmute(u32)v4_of(to), transmute(u32)g_v4.mask
	next = to
	if (here ~ there) & mask != 0 {
		if g_v4.router == {} {
			return
		}
		next = mapped(g_v4.router)
	}
	return mapped(g_v4.address), next, true
}

// Starts a packet and fills in the Ethernet and IP headers. False if it cannot be sent now.
packet_begin :: proc "contextless" (p: ^Packet, to: Address, protocol: u8, hops: u8 = HOPS) -> bool {
	from, next := route(to) or_return
	mac := neighbor_mac(next) or_return
	return packet_begin_from(p, from, to, mac, protocol, hops)
}

packet_begin_from :: proc "contextless" (p: ^Packet, from, to: Address, mac: [6]u8, protocol: u8, hops: u8 = HOPS) -> bool {
	p.frame = frame_begin()
	if p.frame == nil {
		return false
	}
	p.from, p.to, p.protocol = from, to, protocol
	(^Ethernet)(raw_data(p.frame))^ = {mac, g_card.mac, TYPE_IPV4 if is_v4(to) else TYPE_IPV6}
	if is_v4(to) {
		p.body = p.frame[ETHERNET_BYTES + size_of(Ipv4):]
		(^Ipv4)(raw_data(p.frame[ETHERNET_BYTES:]))^ = {
			version_words = 0x45,
			id            = u16be(random()), // a router may fragment it, https://www.rfc-editor.org/rfc/rfc6864.html#section-4
			hops          = hops,
			protocol      = protocol,
			from          = v4_of(from),
			to            = v4_of(to),
		}
	} else {
		p.body = p.frame[ETHERNET_BYTES + size_of(Ipv6):]
		(^Ipv6)(raw_data(p.frame[ETHERNET_BYTES:]))^ = {
			version_flow = 6 << 28,
			protocol     = protocol,
			hops         = hops,
			from         = from,
			to           = to,
		}
	}
	return true
}

// Fills in the lengths and checksums, and sends the packet with `length` bytes of body.
packet_send :: proc "contextless" (p: ^Packet, length: int) {
	body := p.body[:length]
	at := 2 // in ICMP
	switch p.protocol {
	case PROTOCOL_UDP: at = 6
	case PROTOCOL_TCP: at = 16
	}
	field := (^u16be)(raw_data(body[at:][:2]))
	field^ = 0
	sum := transport_checksum(p.from, p.to, p.protocol, body)
	field^ = 0xFFFF if sum == 0 && p.protocol == PROTOCOL_UDP else sum // RFC 768: 0 would mean none
	if is_v4(p.to) {
		header := (^Ipv4)(raw_data(p.frame[ETHERNET_BYTES:]))
		header.length = u16be(size_of(Ipv4) + length)
		header.checksum = checksum_end(checksum_add(0, p.frame[ETHERNET_BYTES:][:size_of(Ipv4)]))
	} else {
		(^Ipv6)(raw_data(p.frame[ETHERNET_BYTES:])).length = u16be(length)
	}
	frame_send(len(p.frame) - len(p.body) + length)
}

// https://www.rfc-editor.org/rfc/rfc1071.html#section-1
checksum_add :: proc "contextless" (sum: u64, bytes: []u8) -> u64 {
	sum, rest := sum, bytes
	for len(rest) >= 4 {
		sum += u64(intrinsics.unaligned_load((^u32be)(raw_data(rest))))
		rest = rest[4:]
	}
	for b, i in rest {
		sum += u64(b) << (24 - 8 * uint(i))
	}
	return sum
}

checksum_end :: proc "contextless" (sum: u64) -> u16be {
	sum := sum
	for sum >> 16 != 0 {
		sum = sum & 0xFFFF + sum >> 16
	}
	return u16be(~u16(sum))
}

// Includes the pseudo header, https://www.rfc-editor.org/rfc/rfc8200.html#section-8.1. RFC 768 and RFC 9293 define the
// same one for IPv4, without the mapped prefix. ICMP for IPv4 has none.
transport_checksum :: proc "contextless" (from, to: Address, protocol: u8, body: []u8) -> u16be {
	sum := checksum_add(0, body)
	if protocol != PROTOCOL_ICMP {
		from, to := from, to
		skip := 12 if is_v4(to) else 0
		sum = checksum_add(checksum_add(sum, from[skip:]), to[skip:]) + u64(len(body)) + u64(protocol)
	}
	return checksum_end(sum)
}

// https://www.rfc-editor.org/rfc/rfc1122.html, 3.2.1. Fragments are dropped: nothing we ask for comes in them.
ipv4_in :: proc "contextless" (packet: []u8) {
	if len(packet) < size_of(Ipv4) {
		return
	}
	header := (^Ipv4)(raw_data(packet))
	words, length := int(header.version_words & 15) * 4, int(header.length)
	if header.version_words >> 4 != 4 || words < size_of(Ipv4) || length < words || length > len(packet) ||
	   checksum_end(checksum_add(0, packet[:words])) != 0 || header.fragment & 0x3FFF != 0 ||
	   header.from[0] >= 224 || header.from[0] == 127 {
		return
	}
	body := packet[words:length]
	// Before there is a lease, the server already uses the address it will give.
	if header.protocol == PROTOCOL_UDP && len(body) >= size_of(Udp) && (^Udp)(raw_data(body)).to == DHCP_CLIENT {
		dhcp_in(mapped(header.from), mapped(header.to), body)
		return
	}
	if g_v4.address == {} || header.to != g_v4.address {
		return
	}
	transport_in(mapped(header.from), mapped(header.to), header.protocol, body, false)
}

// `from_link`: it is IPv6, and its hop limit proves that no router forwarded it.
transport_in :: proc "contextless" (from, to: Address, protocol: u8, body: []u8, from_link: bool) {
	if len(body) < size_of(Udp) || (protocol != PROTOCOL_UDP && transport_checksum(from, to, protocol, body) != 0) {
		return
	}
	switch protocol {
	case PROTOCOL_ICMP:   icmp_in(from, to, body, {8, 0, 3, 11}, false)
	case PROTOCOL_ICMPV6: icmp_in(from, to, body, {128, 129, 1, 3}, from_link)
	case PROTOCOL_TCP:    tcp_in(from, to, body)
	case PROTOCOL_UDP:
		if data, ok := udp_open(from, to, body); ok {
			header := (^Udp)(raw_data(body))
			dns_in(from, u16(header.from), u16(header.to), data)
			sntp_in(from, u16(header.from), u16(header.to), data)
		}
	}
}

// Checks the length and checksum of a datagram, and returns its data.
udp_open :: proc "contextless" (from, to: Address, datagram: []u8) -> (data: []u8, ok: bool) {
	header := (^Udp)(raw_data(datagram))
	length := int(header.length)
	if length < size_of(Udp) || length > len(datagram) || (header.checksum == 0 && !is_v4(to)) ||
	   (header.checksum != 0 && transport_checksum(from, to, PROTOCOL_UDP, datagram[:length]) != 0) {
		return
	}
	return datagram[size_of(Udp):length], true
}

udp_begin :: proc "contextless" (p: ^Packet, port_from, port_to: u16) -> []u8 {
	(^Udp)(raw_data(p.body))^ = {from = u16be(port_from), to = u16be(port_to)}
	return p.body[size_of(Udp):]
}

udp_send :: proc "contextless" (p: ^Packet, length: int) {
	(^Udp)(raw_data(p.body)).length = u16be(size_of(Udp) + length)
	packet_send(p, size_of(Udp) + length)
}

Icmp_Types :: struct {
	request, reply, unreachable, exceeded: u8,
}

// https://www.rfc-editor.org/rfc/rfc1122.html, 3.2.2; https://www.rfc-editor.org/rfc/rfc4443.html
icmp_in :: proc "contextless" (from, to: Address, body: []u8, types: Icmp_Types, from_link: bool) {
	header := (^Icmp)(raw_data(body))
	switch header.type {
	case types.request:
		p: Packet
		if packet_begin(&p, from, PROTOCOL_ICMP if is_v4(to) else PROTOCOL_ICMPV6) && len(body) <= len(p.body) {
			copy(p.body, body)
			(^Icmp)(raw_data(p.body)).type = types.reply
			packet_send(&p, len(body))
		}
	case types.reply:
		echo_finish(header, from, .Reply)
	case types.unreachable, types.exceeded:
		// It quotes the start of the packet that was not delivered.
		inner := body[size_of(Icmp):]
		skip := size_of(Ipv4) if is_v4(to) else size_of(Ipv6)
		if len(inner) < skip + 8 {
			return
		}
		target: Address
		protocol: u8
		if is_v4(to) {
			target, protocol = mapped((^Ipv4)(raw_data(inner)).to), (^Ipv4)(raw_data(inner)).protocol
		} else {
			target, protocol = (^Ipv6)(raw_data(inner)).to, (^Ipv6)(raw_data(inner)).protocol
		}
		switch protocol {
		case PROTOCOL_TCP:
			if header.type == types.unreachable {
				tcp_unreachable(target, inner[skip:])
			}
		case PROTOCOL_ICMP, PROTOCOL_ICMPV6:
			if sent := (^Icmp)(raw_data(inner[skip:])); sent.type == types.request {
				echo_finish(sent, from, .No_Way if header.type == types.unreachable else .Too_Far)
			}
		}
	case:
		if from_link {
			ndp_in(from, body)
		}
	}
}
