package net

import "lib:ipc"

/*
Connects to a host by what answers first, IPv6 or IPv4, while the name server may still be telling the addresses. An
address where nobody is costs a moment, not the 15 seconds until TCP gives up. Services 4.25
*/

ATTEMPT_US :: 250_000 // the head start of one attempt before the next. https://www.rfc-editor.org/rfc/rfc8305.html#section-8

@(private="file")
Attempt :: struct {
	state: enum u8 {
		Idle, // no address yet, or the other one has its head start
		Routing,
		Opening,
		Over,
	},
	to:    Address,
	from:  u64, // when it began
	c:     ^Connection,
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
	attempts: [Family]Attempt
	n: ^Name
	first := family_first()
	if address, ok := address_parse(host); ok {
		first = .V4 if is_v4(address) else .V6
		attempts[first].to = address
		attempts[family_other(first)].state = .Over
	} else {
		if n, problem = name_open(host, DNS_TRIES); problem != "" {
			return
		}
		first = n.best.? or_else first
	}
	defer if n != nil {
		n.users -= 1
	}
	order := [2]Family{first, family_other(first)}
	for {
		due: u64
		if n != nil {
			for family in order {
				due = sooner(due, question_step(n, family))
			}
		}
		again := false
		for family in order {
			a, other := &attempts[family], &attempts[family_other(family)]
			was := a.state
			later, why := attempt_step(a, other, n, family, family == first, port)
			due = sooner(due, later)
			if why != "" {
				problem = why
			}
			again |= a.state != was
			if a.state == .Opening && a.c.state == .Open {
				if other.state == .Opening {
					tcp_abort(other.c)
					other.c.job = nil
				}
				if n != nil {
					n.best = family
				}
				return a.c, ""
			}
		}
		if attempts[.V4].state == .Over && attempts[.V6].state == .Over {
			break
		}
		if !again {
			pump(sooner(due, g_job.end))
		}
		if gone := client_is_gone(); gone || g_job.end != 0 && now() >= g_job.end {
			for a in attempts {
				if a.state == .Opening {
					tcp_abort(a.c)
					a.c.job = nil
				}
			}
			return nil, GONE if gone else "The host takes too long"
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

@(private="file")
attempt_step :: proc "contextless" (a, other: ^Attempt, n: ^Name, family: Family, is_first: bool, port: u16) -> (due: u64, problem: string) {
	at := now()
	#partial switch a.state {
	case .Idle:
		if n != nil {
			q := &n.questions[family]
			if q.result == .Waiting {
				return
			}
			if q.result != .Found {
				a.state = .Over
				return
			}
			if other.state == .Routing || other.state == .Opening {
				due = other.from + ATTEMPT_US
			} else if other.state == .Idle && !is_first {
				due = q.found_at + RESOLUTION_US
			}
			if at < due {
				return
			}
			a.to = q.found
		}
		a.state, a.from = .Routing, at
	case .Routing:
		if !may_reach(a.to) { // here, as this is the address that is connected to, whatever the name server says later
			a.state = .Over
			return 0, NOT_PUBLIC
		}
		ready: bool
		if ready, problem = route_check(a.to); !ready {
			if problem == "" && at - a.from >= ROUTE_US {
				problem = route_problem(a.to)
			}
			if problem != "" {
				a.state = .Over
			}
			return at + ROUTE_LOOK_US, problem
		}
		a.c, problem = tcp_open(a.to, port)
		a.state = .Opening if problem == "" else .Over
	case .Opening:
		if a.c.state != .Opening && a.c.state != .Open {
			problem = a.c.problem
			tcp_close(a.c)
			a.state = .Over
		}
	}
	return 0, problem
}
