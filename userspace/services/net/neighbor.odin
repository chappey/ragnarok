package net

// The MAC addresses of hosts on the link. ARP and Neighbor Discovery fill the same table.

NEIGHBORS     :: 16 // our choice
FRESH_US      :: 30_000_000 // https://www.rfc-editor.org/rfc/rfc4861.html#section-10, REACHABLE_TIME
REQUEST_US    :: 1_000_000 // the same, RETRANS_TIMER; https://www.rfc-editor.org/rfc/rfc1122.html, 2.3.2.1 for ARP
REQUESTS_MOST :: 3 // MAX_UNICAST_SOLICIT

Neighbor :: struct {
	address:   Address,
	mac:       [6]u8,
	known:     bool,
	fresh:     u64, // until when
	requested: u64, // the last time
	requests:  int, // without a reply
	used:      u64,
}

g_neighbors: [NEIGHBORS]Neighbor

// The MAC address of a host on the link. Sends a request if it is unknown or old. An old one stays in use until
// REQUESTS_MOST requests went unanswered.
neighbor_mac :: proc "contextless" (address: Address) -> (mac: [6]u8, ok: bool) {
	if is_v4(address) && v4_of(address) == BROADCAST {
		return 255, true
	}
	if address[0] == 0xFF { // https://www.rfc-editor.org/rfc/rfc2464.html#section-7
		return {0x33, 0x33, address[12], address[13], address[14], address[15]}, true
	}
	at := now()
	n := neighbor_find(address)
	if n == nil {
		n = &g_neighbors[0]
		for &other in g_neighbors {
			if other.used < n.used {
				n = &other
			}
		}
		n^ = {address = address}
	}
	n.used = at
	if at >= n.fresh && (n.requested == 0 || at - n.requested >= REQUEST_US) {
		if n.requests >= REQUESTS_MOST {
			n.known = false
		}
		n.requests += 1
		n.requested = at
		if is_v4(address) {
			arp_send(1, {}, address)
		} else {
			solicit_send(g_v6.link, address)
		}
	}
	return n.mac, n.known
}

neighbor_find :: proc "contextless" (address: Address) -> ^Neighbor {
	for &n in g_neighbors {
		if n.used != 0 && n.address == address {
			return &n
		}
	}
	return nil
}

// Updates only hosts we asked about, so that nobody can fill the table.
neighbor_learn :: proc "contextless" (address: Address, mac: [6]u8) {
	if n := neighbor_find(address); n != nil && mac[0] & 1 == 0 {
		n.mac, n.known, n.requests = mac, true, 0
		n.fresh = now() + FRESH_US
	}
}

ROUTE_US      :: (REQUESTS_MOST + 1) * REQUEST_US // after that, the next hop will not answer any more
ROUTE_POLL_US :: REQUEST_US / 10 // our choice: how often to look

// Whether packets to the address can be sent now. If not, it requests what is missing, or returns a problem that waiting
// does not solve.
route_check :: proc "contextless" (to: Address) -> (ready: bool, problem: string) {
	_, next, ok := route(to)
	if !ok {
		if !is_v4(to) {
			return false, "No route to that address"
		}
		dhcp_retry()
		return
	}
	_, ready = neighbor_mac(next)
	if n := neighbor_find(next); !ready && next == mapped(g_v4.router) && n != nil && n.requests > REQUESTS_MOST {
		dhcp_retry()
	}
	return
}

// The error after waiting for ROUTE_US
route_problem :: proc "contextless" (to: Address) -> string {
	_, _, ok := route(to)
	return "The next host on the way does not answer" if ok else "No network address yet"
}

// Waits until packets to the address can be sent.
route_wait :: proc "contextless" (to: Address) -> string {
	end := now() + ROUTE_US
	for {
		if ready, problem := route_check(to); ready || problem != "" {
			return problem
		}
		at := now()
		if at >= end {
			return route_problem(to)
		}
		pump(min(at + ROUTE_POLL_US, end))
	}
}

arp_send :: proc "contextless" (operation: u16be, mac: [6]u8, to: Address) {
	frame := frame_begin()
	if frame == nil {
		return
	}
	(^Ethernet)(raw_data(frame))^ = {255 if operation == 1 else mac, g_card.mac, TYPE_ARP}
	(^Arp)(raw_data(frame[ETHERNET_BYTES:]))^ = {1, TYPE_IPV4, 6, 4, operation, g_card.mac, g_v4.address, mac, v4_of(to)}
	frame_send(ETHERNET_BYTES + size_of(Arp))
}

// https://www.rfc-editor.org/rfc/rfc826.html, "Packet Reception"
arp_in :: proc "contextless" (packet: []u8) {
	if len(packet) < size_of(Arp) {
		return
	}
	arp := (^Arp)(raw_data(packet))
	if arp.hardware != 1 || arp.protocol != TYPE_IPV4 || arp.hardware_bytes != 6 || arp.protocol_bytes != 4 || g_v4.address == {} {
		return
	}
	neighbor_learn(mapped(arp.sender), arp.sender_mac)
	if arp.operation == 1 && arp.target == g_v4.address && arp.sender_mac[0] & 1 == 0 {
		arp_send(2, arp.sender_mac, mapped(arp.sender))
	}
}
