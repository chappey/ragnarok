package net

import "base:intrinsics"
import "lib:fmt"

/*
Connections that others open to us, at a port that a client with the right to do so listens at. After
https://www.rfc-editor.org/rfc/rfc9293.html#section-3.10.7.2 and the SYN-RECEIVED parts of 3.10.7.4. Left out: SYN
cookies, and opening from both sides at once. Services 4.17
*/

WAITING_MOST :: 4 // our choice: of one port, that nobody has taken yet, so that they cannot use up all rows
WAITING_US   :: 10 * SECOND // our choice: until one that nobody takes is over

// Starts to listen, or changes the port.
listener_open :: proc "contextless" (c: ^Client) -> string {
	port := intrinsics.volatile_load(&c.channel.port)
	if port == 0 || port > 65535 {
		return "A port is a number from 1 to 65535"
	}
	far := bool(intrinsics.volatile_load(&c.channel.routed))
	if far && !c.routed {
		return "Only hosts on the same link can be let in"
	}
	for &other in g_clients { // the mesh is one program, which listens with all that it has. Services 4.17
		if other.channel != nil && &other != c && other.port == u16(port) && !(other.routed && c.routed) {
			return "Something listens there already"
		}
	}
	listener_close(c)
	c.port, c.far = u16(port), far
	return ""
}

listener_close :: proc "contextless" (c: ^Client) {
	c.port = 0
	for &waiting in g_connections {
		if waiting.listener == c {
			tcp_abort(&waiting)
			waiting.listener = nil
		}
	}
}

// Somebody wants to connect. False if nothing listens there, or not for them.
listener_in :: proc "contextless" (from, to: Address, header: ^Tcp, options: []u8) -> bool {
	listener: ^Client
	near := is_near(from)
	waiting := 0
	for &c in g_clients {
		if c.channel == nil || c.port == 0 || c.port != u16(header.to) || !near && !c.far {
			continue
		}
		count := 0
		for other in g_connections {
			count += 1 if other.listener == &c && other.state != .Free else 0
		}
		if listener == nil || (listener.stream != nil || waiting > 0) && c.stream == nil && count == 0 { // one that is free
			listener, waiting = &c, count
		}
	}
	if listener == nil {
		return false
	}
	if waiting >= WAITING_MOST {
		return true // as if it was lost: the other side tries again
	}
	c, problem := connection_new()
	if problem != "" {
		return true
	}
	c.from, c.to, c.port, c.peer, c.listener = to, from, u16(header.to), u16(header.from), listener
	options_take(c, options)
	c.in_next = u32(header.sequence) + 1
	c.window, c.window_seq = u32(header.window), u32(header.sequence)
	c.una = u32(random()) // as in tcp_open
	c.next, c.high, c.recover = c.una, c.una, c.una
	c.state = .Answering
	c.timeout = SECOND
	c.until = now() + WAITING_US
	tcp_output(c)
	return true
}

// The next one that is open, or nil.
listener_next :: proc "contextless" (listener: ^Client) -> ^Connection {
	for &c in g_connections {
		if c.listener == listener && c.state == .Open {
			return &c
		}
	}
	return nil
}

// Whether a host is on our link: nobody further away can connect, whatever a router lets in, but to whoever may ask for
// that and does.
is_near :: proc "contextless" (a: Address) -> bool {
	if is_v4(a) {
		here, there, mask := transmute(u32)g_v4.address, transmute(u32)v4_of(a), transmute(u32)g_v4.mask
		return here != 0 && (here ~ there) & mask == 0
	}
	// https://www.rfc-editor.org/rfc/rfc4291.html#section-2.5.6, and the /64 of our own address
	if a[0] == 0xFE && a[1] & 0xC0 == 0x80 {
		return true
	}
	same := g_v6.address != {}
	for i in 0 ..< 8 {
		same &&= a[i] == g_v6.address[i]
	}
	return same
}

// Gives a client the next connection to its port, in place of the one it had. The response says from where, and
// never waits.
listener_accept :: proc "contextless" (c: ^Client) {
	if c.port == 0 {
		respond(c, .Failed, copy(c.channel.data[:], "Nothing listens"))
		return
	}
	s := listener_next(c)
	if s == nil {
		c.starved = true
		respond(c, .Body, 0)
		return
	}
	stream_close(c)
	c.stream, s.listener, s.until = s, nil, 0
	c.starved, c.stuffed = false, false
	respond(c, .End, len(address_text(s.to, c.channel.data[:])))
}

address_text :: proc "contextless" (a: Address, into: []u8) -> string {
	if is_v4(a) {
		return fmt.bprintf(into, "%i.%i.%i.%i", a[12], a[13], a[14], a[15])
	}
	count := 0
	for i in 0 ..< 8 {
		count += len(fmt.bprintf(into[count:], "%s%x%x", "" if i == 0 else ":", a[2 * i], a[2 * i + 1]))
	}
	return string(into[:count])
}