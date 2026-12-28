package net

import "lib:fmt"
import "lib:ipc"

import "base:intrinsics"

// Gets an IPv4 address and keeps it. https://www.rfc-editor.org/rfc/rfc2131.html#section-4.4

DHCP_SERVER :: 67
DHCP_CLIENT :: 68
DHCP_COOKIE :: 0x6382_5363
DHCP_BYTES  :: 300 // as BOOTP had it. The fixed fields of https://www.rfc-editor.org/rfc/rfc2131.html#section-2 take 236

// https://www.rfc-editor.org/rfc/rfc2132.html#section-9.6
Dhcp_Kind :: enum u8 {
	Discover = 1,
	Offer    = 2,
	Request  = 3,
	Ack      = 5,
	Nak      = 6,
}

Dhcp_State :: enum u8 {
	Selecting,
	Requesting,
	Bound,
	Renewing,
}

Dhcp_Offer :: struct {
	kind:                   Dhcp_Kind,
	lease:                  V4,
	server:                 [4]u8,
	seconds, renew, rebind: u64, // how long, and when to ask for more; 0: it does not say
}

g_dhcp: struct {
	state:            Dhcp_State,
	tries:            uint,
	id:               u32,
	due:              u64,
	server, offered:  [4]u8,
	requested:        u64, // when the lease was requested, as it counts from there
	rebind, end:      u64,
}

SECOND :: 1_000_000
RETRY_LEAST_US :: 10 * SECOND // our choice

// Another network, or none: all that the last one told us is worth nothing.
network_reset :: proc "contextless" () {
	address_set({})
	g_dhcp, g_v6 = {}, {}
	g_neighbors = {}
	names_expire()
}

dhcp_tick :: proc "contextless" () -> (due: u64) {
	d := &g_dhcp
	at := now()
	if at < d.due {
		return d.due
	}
	switch d.state {
	case .Requesting:
		if d.tries == 4 { // our choice
			d.state = .Selecting
			d.tries = 0
		}
	case .Bound:
		d.state = .Renewing
		d.id = u32(random())
	case .Renewing:
		if at >= d.end {
			address_set({})
			d.state = .Selecting
			d.tries = 0
		}
	case .Selecting:
	}
	if d.state == .Selecting {
		d.id = u32(random())
	}
	d.requested = at
	dhcp_send(.Discover if d.state == .Selecting else .Request)
	if d.state == .Renewing { // https://www.rfc-editor.org/rfc/rfc2131.html#section-4.4.5
		next := d.rebind if at < d.rebind else d.end
		d.due = min(at + max((next - at) / 2, 60 * SECOND), max(next, at + SECOND))
	} else { // 4 seconds, doubled up to 64, give or take one. Section 4.1
		d.due = at + (4 << min(d.tries, 4) - 1) * SECOND + random() % (2 * SECOND)
		d.tries += 1
	}
	return d.due
}

// Somebody waits for the network, and it is gone: the cable may have been out, or be in another network now. So it begins
// anew, but not more often than each 10 s, instead of waiting up to a minute. An address that we have is only confirmed,
// by whatever server there is, and stays until one says no. https://www.rfc-editor.org/rfc/rfc2131.html#section-3.7
dhcp_retry :: proc "contextless" () {
	d := &g_dhcp
	at := now()
	if d.state == .Requesting || d.due <= at || at < d.requested + RETRY_LEAST_US {
		return
	}
	if d.state != .Selecting {
		d.rebind = min(d.rebind, at)
	}
	d.tries, d.due = 0, at
	g_again = true
}

dhcp_send :: proc "contextless" (kind: Dhcp_Kind) {
	d := &g_dhcp
	p: Packet
	if d.state == .Renewing && now() < d.rebind {
		if !packet_begin(&p, mapped(d.server), PROTOCOL_UDP) {
			return
		}
	} else if !packet_begin_from(&p, mapped(g_v4.address), mapped(BROADCAST), 255, PROTOCOL_UDP) {
		return
	}
	data := udp_begin(&p, DHCP_CLIENT, DHCP_SERVER)[:DHCP_BYTES]
	intrinsics.mem_zero(raw_data(data), len(data))
	header := (^Dhcp)(raw_data(data))
	header^ = {operation = 1, hardware = 1, hardware_bytes = 6, id = u32be(d.id), client = g_v4.address, cookie = DHCP_COOKIE}
	copy(header.client_mac[:], g_card.mac[:])
	options := data[size_of(Dhcp):]
	at := copy(options, []u8{53, 1, u8(kind), 55, 4, 1, 3, 6, 42})
	if d.state == .Requesting {
		a, b := d.offered, d.server
		at += copy(options[at:], []u8{50, 4, a[0], a[1], a[2], a[3], 54, 4, b[0], b[1], b[2], b[3]})
	}
	options[at] = 255
	udp_send(&p, len(data))
}

dhcp_in :: proc "contextless" (from, to: Address, datagram: []u8) {
	d := &g_dhcp
	data, ok := udp_open(from, to, datagram)
	if !ok || len(data) < size_of(Dhcp) {
		return
	}
	header := (^Dhcp)(raw_data(data))
	if header.operation != 2 || header.id != u32be(d.id) || header.cookie != DHCP_COOKIE || string(header.client_mac[:6]) != string(g_card.mac[:]) {
		return
	}
	offer, read := dhcp_options_read(data[size_of(Dhcp):])
	if !read {
		return
	}
	lease, seconds := offer.lease, offer.seconds
	lease.address = header.yours

	#partial switch offer.kind {
	case .Offer:
		if d.state == .Selecting && lease.address != {} && offer.server != {} {
			d.state = .Requesting
			d.offered, d.server = lease.address, offer.server
			d.tries, d.due = 0, 0
		}
	case .Ack:
		mask := u32(transmute(u32be)lease.mask)
		first := lease.address[0]
		if (d.state != .Requesting && d.state != .Renewing) || seconds == 0 || first == 0 || first == 127 || first >= 224 ||
		   ~mask & (~mask + 1) != 0 { // the mask has a hole
			return
		}
		if mask == 0 { // it does not say, so only we are near, and all else is behind the router
			lease.mask = 255
		}
		address_set(lease)
		if offer.server != {} { // it has to say who it is, but some do not, and we still know whom we asked
			d.server = offer.server
		}
		d.state = .Bound
		d.due = d.requested + (offer.renew if offer.renew != 0 && offer.renew < seconds else seconds / 2)
		d.rebind = d.requested + (offer.rebind if offer.rebind != 0 && offer.rebind < seconds else seconds / 8 * 7)
		d.end = d.requested + seconds
	case .Nak:
		if d.state == .Requesting || d.state == .Renewing {
			address_set({})
			d.state = .Selecting
			d.tries, d.due = 0, 0
		}
	}
}

// All that we understand; the address is not among them. https://www.rfc-editor.org/rfc/rfc2132.html#section-2
dhcp_options_read :: proc "contextless" (data: []u8) -> (offer: Dhcp_Offer, ok: bool) {
	options := data
	for len(options) > 0 && options[0] != 255 {
		if options[0] == 0 {
			options = options[1:]
			continue
		}
		if len(options) < 2 || len(options) - 2 < int(options[1]) {
			return
		}
		value := options[2:][:options[1]]
		number: [4]u8
		copy(number[:], value)
		time := u64(transmute(u32be)number) * SECOND
		switch options[0] {
		case 1:  offer.lease.mask = number
		case 3:  offer.lease.router = number
		case 6:  offer.lease.dns = mapped(number) if number != {} else {} // some routers send 0.0.0.0 for none
		case 42: offer.lease.ntp = mapped(number) if number != {} else {} // section 8.3
		case 51: offer.seconds = time
		case 53: offer.kind = Dhcp_Kind(number[0])
		case 54: offer.server = number
		case 58: offer.renew = time
		case 59: offer.rebind = time
		}
		options = options[2 + len(value):]
	}
	return offer, true
}

// Takes on an address, or none, and shows it as the status of the service.
@(private="file")
address_set :: proc "contextless" (lease: V4) {
	if lease.address != g_v4.address || lease.dns != g_v4.dns {
		names_expire()
	}
	g_v4 = lease
	if lease.address == {} {
		ipc.status_set("")
		return
	}
	text: [16]u8
	a := lease.address
	ipc.status_set(fmt.bprintf(text[:], "%i.%i.%i.%i", a[0], a[1], a[2], a[3]))
}
