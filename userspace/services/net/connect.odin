package net

import "lib:ipc"

/*
Connects to a host by what answers first of its addresses, IPv6 or IPv4, while the name server may still be telling them.
One where nobody is costs a moment, not the 15 seconds until TCP gives up. [doc:services/04-net#4] (4.25)
*/

ATTEMPT_US :: 250_000 // the head start of one attempt before the next. https://www.rfc-editor.org/rfc/rfc8305.html#section-8

CONNECT_US    :: 15 * SECOND // our choice: for all addresses of a host together, as TCP has for one
ATTEMPTS_SURE :: 2 // of one host at once, however few connections are free: one of each kind, as before
ATTEMPT_LEAST :: 3 * SECOND // our choice: two tries of TCP, and 2 s for the second to come back, before one makes room

@(private="file")
Attempt :: struct {
	state:  enum u8 {
		Routing,
		Opening,
		Over,
	},
	to:     Address,
	from:   u64, // when it began
	opened: u64, // when it got its connection
	c:      ^Connection,
	family: Family,
	at:     int, // of the addresses of that kind
}

// Connects to a server, and with TLS if that is what it is for. It may have forgotten its ticket, and then all is new the
// second time. `protocols` as for tls_open.
server_connect :: proc "contextless" (server: ^Server, protocols: string) -> (c: ^Connection, problem: string) {
	for tickets in ([2]bool{true, false}) {
		if c, problem = host_connect(string(server.host[:server.count]), server.port); problem != "" {
			return
		}
		if !server.secure {
			break
		}
		if problem = tls_open(c, server, ipc.now_unix(), tickets, protocols); problem == "" {
			break
		}
		tcp_close(c)
		if !g_tls.offered || client_is_gone() {
			return nil, problem
		}
	}
	return
}

host_connect :: proc "contextless" (host: string, port: u16) -> (c: ^Connection, problem: string) {
	attempts: [2 * ADDRESSES]Attempt
	count := 0
	begun, start: [Family]int // how many of each, and with which one, as other jobs can change `best`
	turn := family_first()
	n: ^Name
	if address, ok := address_parse(host); ok {
		attempts[0] = {to = address, from = now()}
		count = 1
	} else {
		if n, problem = name_open(host, DNS_TRIES); problem != "" {
			return
		}
		turn = n.best.? or_else turn
	}
	defer if n != nil {
		n.users -= 1
	}
	for {
		due: u64
		again, runs, asks, waits := false, false, false, false
		if n != nil {
			for family in ([2]Family{turn, family_other(turn)}) {
				due = sooner(due, question_step(n, family))
				asks |= n.questions[family].result == .Waiting
			}
		}
		for &a in attempts[:count] {
			was := a.state
			later, why, is_short := attempt_step(&a, attempts[:count], port)
			waits |= is_short
			due = sooner(due, later)
			if why != "" {
				problem = why
			}
			again |= a.state != was
			runs |= a.state != .Over
			if a.state == .Opening && a.c.state == .Open {
				won := a.c
				a.state = .Over
				attempts_end(attempts[:count])
				if n != nil {
					n.best = a.family
					if q := &n.questions[a.family]; q.found[a.at] == a.to { // or else the name server has said something new
						q.best = a.at
					}
				}
				return won, ""
			}
		}
		if waits { // for a connection, and this host has its share, so one of its own has to go
			later := attempt_yield(attempts[:count])
			due = sooner(due, later)
			again |= later == 0
		} else if n != nil && count < len(attempts) {
			family, later, ok := family_next(n, turn, &begun, attempts[count - 1].from if count > 0 && attempts[count - 1].state != .Over else 0, count == 0)
			due = sooner(due, later)
			if ok {
				q := &n.questions[family]
				if begun[family] == 0 {
					start[family] = q.best
				}
				at := (start[family] + begun[family]) % q.count
				attempts[count] = {to = q.found[at], from = now(), family = family, at = at}
				count += 1
				begun[family] += 1
				turn = family_other(family) // https://www.rfc-editor.org/rfc/rfc8305.html#section-4
				again = true
			}
			asks |= later != 0
		}
		if !runs && !again && !asks {
			break
		}
		if !again {
			if count > 0 {
				due = sooner(due, attempts[0].from + CONNECT_US)
			}
			pump(sooner(due, g_job.end))
		}
		if gone := client_is_gone(); gone || g_job.end != 0 && now() >= g_job.end {
			attempts_end(attempts[:count])
			return nil, GONE if gone else "The host takes too long"
		}
		if count > 0 && now() >= attempts[0].from + CONNECT_US {
			attempts_end(attempts[:count])
			problem = "The host does not answer"
			break
		}
	}
	if n != nil {
		if problem == "" {
			problem = name_problem(n)
		}
		for &q in n.questions {
			if q.result == .Found {
				q.until = 0 // the host may have moved, so the next one asks
			}
		}
	}
	return nil, problem
}

// Which kind the next attempt is for, if it is time for one, or else when it will be. `last` is when the one before began,
// or 0 if that has failed.
@(private="file")
family_next :: proc "contextless" (n: ^Name, turn: Family, begun: ^[Family]int, last: u64, is_first: bool) -> (family: Family, due: u64, ok: bool) {
	family = turn
	if n.questions[turn].result != .Found || begun[turn] >= n.questions[turn].count {
		family = family_other(turn)
	}
	q := &n.questions[family]
	if q.result != .Found || begun[family] >= q.count {
		return
	}
	if last != 0 {
		due = last + ATTEMPT_US
	} else if is_first && family != turn && n.questions[turn].result == .Waiting {
		due = q.found_at + RESOLUTION_US
	}
	if now() < due {
		return
	}
	return family, 0, true
}

// Ends the one that has tried for the longest, or tells when it may be ended.
@(private="file")
attempt_yield :: proc "contextless" (attempts: []Attempt) -> (due: u64) {
	oldest: ^Attempt
	for &a in attempts {
		if a.state == .Opening && (oldest == nil || a.opened < oldest.opened) {
			oldest = &a
		}
	}
	if oldest == nil {
		return 0
	}
	if due = oldest.opened + ATTEMPT_LEAST; now() < due {
		return
	}
	tcp_abort(oldest.c)
	oldest.c.job = nil
	oldest.state = .Over
	return 0
}

@(private="file")
attempts_end :: proc "contextless" (attempts: []Attempt) {
	for a in attempts {
		if a.state == .Opening {
			tcp_abort(a.c)
			a.c.job = nil
		}
	}
}

@(private="file")
attempt_step :: proc "contextless" (a: ^Attempt, all: []Attempt, port: u16) -> (due: u64, problem: string, is_short: bool) {
	at := now()
	#partial switch a.state {
	case .Routing:
		if !may_reach(a.to) { // here, as this is the address that is connected to, whatever the name server says later
			a.state = .Over
			return 0, NOT_PUBLIC, false
		}
		ready: bool
		if ready, problem = route_check(a.to); !ready {
			if problem == "" && at - a.from >= ROUTE_US {
				problem = route_problem(a.to)
			}
			if problem != "" {
				a.state = .Over
			}
			return at + ROUTE_POLL_US, problem, false
		}
		own := 0
		for other in all {
			own += int(other.state == .Opening)
		}
		if own >= ATTEMPTS_SURE && !connection_spare() {
			return at + ROUTE_POLL_US, "", true
		}
		a.opened = at
		a.c, problem = tcp_open(a.to, port)
		a.state = .Opening if problem == "" else .Over
	case .Opening:
		if a.c.state != .Opening && a.c.state != .Open {
			problem = a.c.problem
			tcp_close(a.c)
			a.state = .Over
		}
	}
	return 0, problem, false
}
