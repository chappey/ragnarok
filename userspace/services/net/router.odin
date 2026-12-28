package net

import "base:intrinsics"

// IPv6 autoconfiguration from router advertisements, and Neighbor Discovery.

// https://www.rfc-editor.org/rfc/rfc4861.html#section-4 (the messages) and 10 (the numbers)
ROUTER_SOLICIT   :: 133
ROUTER_ADVERTISE :: 134
SOLICIT          :: 135
ADVERTISE        :: 136
SOLICITS_MOST    :: 3
SOLICIT_US       :: 4 * SECOND

g_v6: struct {
	link:        Address, // link-local; 0: none, or another host has the same
	link_from:   u64, // usable from then on, if no other host claims it
	address:     Address, // from the prefix of the router; 0: none
	from, until: u64,
	preferred_until: u64, // after that, another prefix takes its place
	on_link:     bool, // hosts with the same prefix are on this link
	router:      Address,
	router_until: u64,
	dns:         Address,
	dns_until:   u64,
	solicits:    int,
	due:         u64,
}

ALL_NODES   :: Address{0 = 0xFF, 1 = 2, 15 = 1} // https://www.rfc-editor.org/rfc/rfc4291.html#section-2.7.1
ALL_ROUTERS :: Address{0 = 0xFF, 1 = 2, 15 = 2}

// https://www.rfc-editor.org/rfc/rfc4862.html#section-5
router_tick :: proc "contextless" () -> (due: u64) {
	v := &g_v6
	at := now()
	if at < v.due {
		return v.due
	}
	if v.solicits == 0 {
		// The interface half is random, so it does not reveal the MAC address.
		v.link = transmute(Address)[2]u64be{0xFE80 << 48, u64be(random())}
		v.link_from = at + REQUEST_US
		solicit_send({}, v.link)
	}
	if v.router_until != 0 && at >= v.router_until {
		v.router, v.router_until = {}, 0
	}
	if v.until != 0 && at >= v.until {
		v.address, v.until = {}, 0
	}
	if v.dns_until != 0 && at >= v.dns_until {
		v.dns, v.dns_until = {}, 0
	}
	v.due = sooner(at + 60 * SECOND, v.dns_until)
	if v.solicits < SOLICITS_MOST && v.router == {} {
		if v.solicits > 0 && v.link != {} {
			p: Packet
			if packet_begin(&p, ALL_ROUTERS, PROTOCOL_ICMPV6, 255) {
				copy(p.body, []u8{ROUTER_SOLICIT, 0, 0, 0, 0, 0, 0, 0})
				packet_send(&p, 8)
			}
		}
		v.due = at + (REQUEST_US if v.solicits == 0 else SOLICIT_US)
		v.solicits += 1
	}
	return v.due
}

route_v6 :: proc "contextless" (to: Address) -> (from, next: Address, ok: bool) {
	v := &g_v6
	at := now()
	if to[0] == 0xFE && to[1] & 0xC0 == 0x80 || to[0] == 0xFF {
		return v.link, to, v.link != {} && at >= v.link_from
	}
	if v.address == {} || at < v.from {
		return
	}
	if v.on_link && (transmute([2]u64be)v.address)[0] == (transmute([2]u64be)to)[0] {
		return v.address, to, true
	}
	return v.address, v.router, v.router != {}
}

// Asks for the MAC address of `target`. With `from` 0, it checks whether another host uses our address.
solicit_send :: proc "contextless" (from, target: Address) {
	// https://www.rfc-editor.org/rfc/rfc4291.html#section-2.7.1 (Solicited-Node Address)
	to := Address{0 = 0xFF, 1 = 2, 11 = 1, 12 = 0xFF, 13 = target[13], 14 = target[14], 15 = target[15]}
	p: Packet
	mac, _ := neighbor_mac(to)
	if !packet_begin_from(&p, from, to, mac, PROTOCOL_ICMPV6, 255) {
		return
	}
	neighbor_send(&p, SOLICIT, 0, target, 1 if from != {} else 0)
}

// Announces that `target` is ours: to the host that asked, or to all if it has no address yet.
advertise_send :: proc "contextless" (target, to: Address, mac: [6]u8) {
	p: Packet
	if packet_begin_from(&p, target, to, mac, PROTOCOL_ICMPV6, 255) {
		neighbor_send(&p, ADVERTISE, 0x60 if to != ALL_NODES else 0x20, target, 2) // solicited, override
	}
}

// Sends either message. `option` is the type of the option with our MAC address, or 0 for none.
// https://www.rfc-editor.org/rfc/rfc4861.html#section-4.3, and 4.4
neighbor_send :: proc "contextless" (p: ^Packet, type, flags: u8, target: Address, option: u8) {
	intrinsics.mem_zero(raw_data(p.body), 32)
	target := target
	p.body[0], p.body[4] = type, flags
	copy(p.body[8:], target[:])
	length := 24
	if option != 0 {
		p.body[24], p.body[25] = option, 1
		copy(p.body[26:], g_card.mac[:])
		length = 32
	}
	packet_send(p, length)
}

ndp_in :: proc "contextless" (from: Address, body: []u8) {
	if body[1] != 0 {
		return
	}
	v := &g_v6
	switch body[0] {
	case SOLICIT, ADVERTISE:
		if len(body) < 24 {
			return
		}
		target: Address
		copy(target[:], body[8:24])
		if target[0] == 0xFF || target == {} {
			return
		}
		mac, has_mac := option_mac(body[24:], 1 if body[0] == SOLICIT else 2)
		ours := target == v.link || target == v.address
		tentative := target == v.link && now() < v.link_from || target == v.address && now() < v.from
		if body[0] == ADVERTISE {
			if ours { // https://www.rfc-editor.org/rfc/rfc4862.html#section-5.4.4
				address_drop(target)
			} else if has_mac {
				neighbor_learn(target, mac)
			}
			return
		}
		if !ours {
			return
		}
		if tentative {
			if from == {} {
				address_drop(target)
			}
			return
		}
		if from == {} {
			mac, _ = neighbor_mac(ALL_NODES)
			advertise_send(target, ALL_NODES, mac)
			return
		}
		if has_mac {
			neighbor_learn(from, mac)
		} else {
			mac, _ = neighbor_mac(ALL_NODES)
		}
		advertise_send(target, from, mac)
	case ROUTER_ADVERTISE:
		if len(body) >= 16 && from[0] == 0xFE && from[1] & 0xC0 == 0x80 {
			router_in(from, body)
		}
	}
}

address_drop :: proc "contextless" (address: Address) {
	if address == g_v6.link {
		g_v6.link = {}
	}
	if address == g_v6.address {
		g_v6.address, g_v6.until = {}, 0
	}
}

// Splits off the next option. Lengths count units of 8 bytes. https://www.rfc-editor.org/rfc/rfc4861.html#section-4.6
option_next :: proc "contextless" (options: ^[]u8) -> (option: []u8, ok: bool) {
	if len(options) < 8 {
		return
	}
	length := int(options[1]) * 8
	if length == 0 || length > len(options) {
		return
	}
	option = options[:length]
	options^ = options[length:]
	return option, true
}

option_mac :: proc "contextless" (options: []u8, type: u8) -> (mac: [6]u8, ok: bool) {
	options := options
	for option in option_next(&options) {
		if option[0] == type {
			copy(mac[:], option[2:8])
			return mac, true
		}
	}
	return
}

// https://www.rfc-editor.org/rfc/rfc4861.html#section-6.3.4, https://www.rfc-editor.org/rfc/rfc4862.html#section-5.5.3
router_in :: proc "contextless" (from: Address, body: []u8) {
	v := &g_v6
	at := now()
	lifetime := u64((^u16be)(raw_data(body[6:]))^) * SECOND
	if lifetime != 0 && (v.router == {} || v.router == from) {
		v.router, v.router_until = from, at + lifetime
	} else if v.router == from {
		v.router, v.router_until = {}, 0
	}
	options := body[16:]
	for option in option_next(&options) {
		switch {
		case option[0] == 3 && len(option) == 32: // a prefix
			valid, preferred := u64((^u32be)(raw_data(option[4:]))^), u64((^u32be)(raw_data(option[8:]))^)
			prefix := (^u64be)(raw_data(option[16:]))^
			if option[2] != 64 || option[3] & 0x40 == 0 || preferred > valid || prefix >> 54 == 0x3FA || prefix >> 56 == 0xFF || v.link == {} {
				continue
			}
			ours := (transmute([2]u64be)v.address)[0]
			if v.address == {} || ours != prefix {
				// There is room for one address. It changes if the router no longer prefers the old prefix, as after the provider
				// gave out a new one, or if only the new one reaches the internet.
				is_better := at >= v.preferred_until || ours >> 61 != 1 && prefix >> 61 == 1
				if valid == 0 || v.address != {} && (preferred == 0 || !is_better) {
					continue
				}
				v.address = transmute(Address)[2]u64be{prefix, (transmute([2]u64be)v.link)[1]}
				v.from, v.until = at + REQUEST_US, 0
				solicit_send({}, v.address)
			}
			v.preferred_until = at + preferred * SECOND
			v.on_link = option[3] & 0x80 != 0
			// A forged message must not end an address at once, so it cannot cut the lifetime below two hours.
			if hours := u64(2 * 3600); valid > hours || at + valid * SECOND > v.until {
				v.until = at + valid * SECOND
			} else {
				v.until = min(v.until, at + hours * SECOND)
			}
		case option[0] == 25 && len(option) >= 24: // https://www.rfc-editor.org/rfc/rfc8106.html#section-6.2
			server: Address
			copy(server[:], option[8:24])
			if seconds := u64((^u32be)(raw_data(option[4:]))^); seconds != 0 { // there is room for one, so the last wins
				v.dns, v.dns_until = server, at + seconds * SECOND
			} else if server == v.dns {
				v.dns, v.dns_until = {}, 0
			}
		}
	}
	v.due = at + REQUEST_US
}

// https://www.rfc-editor.org/rfc/rfc8200.html#section-4: headers in between are skipped, fragments dropped.
ipv6_in :: proc "contextless" (packet: []u8) {
	if len(packet) < size_of(Ipv6) {
		return
	}
	header := (^Ipv6)(raw_data(packet))
	length := int(header.length)
	if header.version_flow >> 28 != 6 || length > len(packet) - size_of(Ipv6) || header.from[0] == 0xFF || is_v4(header.from) {
		return
	}
	v := &g_v6
	to := header.to
	node := transmute([2]u64be)to
	solicited := false // one of our solicited-node addresses
	if node[0] == 0xFF02 << 48 && node[1] >> 24 == 0x1FF {
		solicited = string(to[13:]) == string(v.link[13:]) || string(to[13:]) == string(v.address[13:])
	}
	if to == {} || (to != v.link && to != v.address && to != ALL_NODES && !solicited) {
		return
	}
	body := packet[size_of(Ipv6):][:length]
	protocol := header.protocol
	for protocol == 0 || protocol == 43 || protocol == 60 { // hop by hop, routing, destination
		if len(body) < 8 || len(body) < int(body[1]) * 8 + 8 {
			return
		}
		protocol = body[0]
		body = body[int(body[1]) * 8 + 8:]
	}
	if to[0] == 0xFF && protocol != PROTOCOL_ICMPV6 {
		return
	}
	// The hop limit proves that it comes from this link. https://www.rfc-editor.org/rfc/rfc4861.html#section-7.1, and 6.1.2
	// Such messages never need extension headers, so we refuse them with any.
	from_link := header.hops == 255 && header.protocol == PROTOCOL_ICMPV6
	transport_in(header.from, to, protocol, body, from_link)
}
