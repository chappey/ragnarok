package net

import "base:intrinsics"
import "lib:crypto/hash"
import "lib:strings"

/*
What stays after a page, so that the next one from the same server comes sooner: the connection for a while, and after
that a ticket, with which TLS begins without certificates. A connection goes back and forth between here and a job.
https://www.rfc-editor.org/rfc/rfc9112.html#section-9.3
*/

IDLE_MOST          :: 12 // our choice: far fewer than CONNECTIONS, as these are the first to go
IDLE_US            :: 20 * SECOND // our choice: how long one stays that nobody uses. Many servers wait 5 to 75 s
TICKETS_MOST       :: 32 // our choice
TICKETS_EACH       :: 6 // our choice: for one server, as many as a browser opens at once
TICKET_BYTES_MOST  :: 1024 // our choice: most have about 200
TICKET_US_MOST     :: 3600 * SECOND // our choice: after that long a server has to show its certificates again

// Who is at the other end. Only what is for exactly the same is used again.
Server :: struct {
	host:   [NAME_BYTES_MOST]u8,
	count:  int,
	port:   u16,
	secure: bool,
}

Idle :: struct {
	c:      ^Connection, // nil: a free row
	server: Server,
	live:   Live,
	until:  u64,
}

// https://www.rfc-editor.org/rfc/rfc8446.html#section-4.6.1
Ticket :: struct {
	server: Server,
	suite:  ^Suite, // nil: a free row
	secret: Secret, // the PSK
	came:   u64,
	proven: u64, // when the server showed its certificates, which a ticket that comes after a ticket does not change
	until:  u64,
	add:    u32, // ticket_age_add
	count:  int,
	bytes:  [TICKET_BYTES_MOST]u8,
}

g_idle: [IDLE_MOST]Idle
g_tickets: [TICKETS_MOST]Ticket
g_kept: struct { // for `net`
	requests, connections, tickets: u64,
	shared: u64, // requests over HTTP/2
}

server_set :: proc "contextless" (s: ^Server, host: string, port: u16, secure: bool) {
	s.count, s.port, s.secure = copy(s.host[:], host), port, secure
}

server_same :: proc "contextless" (a, b: ^Server) -> bool {
	return a.port == b.port && a.secure == b.secure && strings.equal_fold(string(a.host[:a.count]), string(b.host[:b.count]))
}

// Leaves a connection for the next request to the same server. All of the last response has been read.
idle_put :: proc "contextless" (c: ^Connection, server: ^Server, live: ^Live) {
	row := &g_idle[0]
	for &i in g_idle {
		if i.c == nil {
			row = &i
			break
		}
		if i.until < row.until {
			row = &i
		}
	}
	if row.c != nil {
		idle_drop(row)
	}
	c.job = nil
	row.c, row.server, row.until = c, server^, now() + IDLE_US
	if server.secure {
		row.live = live^
	}
	intrinsics.mem_zero_volatile(live, size_of(Live))
}

// The one that was used last, as it is the most likely to be still there.
idle_take :: proc "contextless" (server: ^Server, live: ^Live) -> ^Connection {
	best: ^Idle
	for &i in g_idle {
		if i.c != nil && server_same(&i.server, server) && idle_ok(&i) && may_reach(i.c.to) && (best == nil || i.until > best.until) {
			best = &i
		}
	}
	if best == nil {
		return nil
	}
	c := best.c
	c.job = g_job
	live^ = best.live
	best.c = nil
	intrinsics.mem_zero_volatile(&best.live, size_of(Live))
	return c
}

// Whether the other side still listens, and from where we are now. Only TLS may say something by itself: a ticket.
@(private="file")
idle_ok :: proc "contextless" (i: ^Idle) -> bool {
	c := i.c
	if c.state != .Open || c.peer_finished || c.in_count > 0 && !i.server.secure || now() >= i.until {
		return false
	}
	from, _, ok := route(c.to)
	return ok && from == c.from
}

idle_drop :: proc "contextless" (i: ^Idle) {
	if i.server.secure && i.c.state == .Open { // https://www.rfc-editor.org/rfc/rfc8446.html#section-6.1
		sealed: [64]u8
		tcp_queue(i.c, record_seal(&i.live, sealed[:], .Alert, {1, u8(Alert.Close)}))
	}
	tcp_close(i.c)
	i.c = nil
	intrinsics.mem_zero_volatile(&i.live, size_of(Live))
}

// Drops the one that waits for the longest, if there is any, as its place is wanted.
idle_yield :: proc "contextless" () -> bool {
	oldest: ^Idle
	for &i in g_idle {
		if i.c != nil && (oldest == nil || i.until < oldest.until) {
			oldest = &i
		}
	}
	if oldest == nil {
		return false
	}
	c := oldest.c
	idle_drop(oldest)
	tcp_abort(c)
	return true
}

idle_tick :: proc "contextless" () -> (due: u64) {
	for &i in g_idle {
		if i.c == nil {
			continue
		}
		if idle_ok(&i) {
			due = sooner(due, i.until)
		} else {
			idle_drop(&i)
		}
	}
	for &t in g_tickets {
		if t.suite != nil && now() >= t.until {
			ticket_drop(&t)
		}
	}
	return
}

// -- Tickets --

ticket_drop :: proc "contextless" (t: ^Ticket) {
	intrinsics.mem_zero_volatile(t, size_of(Ticket))
}

// Takes one out for a server. Each is used only once, so that nobody on the way can tell that two connections are from
// the same machine. https://www.rfc-editor.org/rfc/rfc8446.html#appendix-C.4
ticket_take :: proc "contextless" (server: ^Server, into: ^Ticket) -> bool {
	best: ^Ticket
	for &t in g_tickets {
		if t.suite != nil && now() < t.until && server_same(&t.server, server) && (best == nil || t.came > best.came) {
			best = &t
		}
	}
	if best == nil {
		return false
	}
	into^ = best^
	ticket_drop(best)
	return true
}

// https://www.rfc-editor.org/rfc/rfc8446.html#section-4.6.1. False if it makes no sense.
ticket_in :: proc "contextless" (message: []u8) -> bool {
	t := g_tls
	body := Reader{data = message}
	lifetime, add := u64(take_number(&body, 4)), u32(take_number(&body, 4))
	nonce, ticket := take_sized(&body, 1), take_sized(&body, 2)
	take_sized(&body, 2)
	if !read_whole(&body) || len(ticket) == 0 {
		return false
	}
	if lifetime == 0 || len(ticket) > TICKET_BYTES_MOST {
		return true
	}
	row := &g_tickets[0]
	same := 0
	oldest: ^Ticket
	for &other in g_tickets {
		if other.came < row.came { // 0 if it is free
			row = &other
		}
		if other.suite != nil && server_same(&other.server, &t.server) {
			same += 1
			if oldest == nil || other.came < oldest.came {
				oldest = &other
			}
		}
	}
	if same >= TICKETS_EACH {
		row = oldest
	}
	ticket_drop(row)
	row.server, row.suite, row.add, row.came = t.server, t.suite, add, now()
	row.proven = t.proven
	row.until = min(row.came + lifetime * SECOND, row.proven + TICKET_US_MOST)
	row.count = copy(row.bytes[:], ticket)
	label_expand(&t.resumption, "resumption", nonce, row.secret[:hash.digest_bytes(t.suite.hash)])
	return true
}
