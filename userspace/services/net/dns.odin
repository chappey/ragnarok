package net

import "lib:fmt"
import "lib:net/url"

/*
Asks the configured servers for the addresses of hosts, and keeps the answers for as long as they say. A name has one
row, and all who want it share its two questions. https://www.rfc-editor.org/rfc/rfc1035.html, Services 4.24
*/

DNS_PORT :: 53
DNS_TRIES :: 3
DNS_TCP_US :: 5 * SECOND // our choice, for all of it: others wait for the same name
DNS_TCP_BYTES_MOST :: 4096 // our choice: we want one address, and that is near the start
NAME_BYTES_MOST :: 253 // as text, https://www.rfc-editor.org/rfc/rfc1035.html#section-2.3.4
ADDRESSES     :: 4 // our choice, of each kind: a host with more has them for the load, and not as some may be dead
RESOLUTION_US :: 50_000 // how long one address waits for the other. https://www.rfc-editor.org/rfc/rfc8305.html#section-8
NAMES :: 64 // our choice: more than the jobs, so there is always a row that nobody uses
#assert(NAMES > JOBS)

// Our choice. https://www.rfc-editor.org/rfc/rfc2181.html#section-8 lets us set a bound, and
// https://www.rfc-editor.org/rfc/rfc2308.html#section-5 wants one for names that do not exist.
FOUND_SECONDS_MOST :: 3600
NONE_SECONDS_MOST  :: 600

// How long to wait for the first try, the second and so on. Our choice: one lost packet should not be felt for long.
@(rodata)
DNS_WAITS := [DNS_TRIES]u64{1 * SECOND, 2 * SECOND, 3 * SECOND}

Dns_Type :: enum u16be {
	A     = 1,
	Cname = 5,
	Soa   = 6,
	Aaaa  = 28, // https://www.rfc-editor.org/rfc/rfc3596.html#section-2.1
}

Dns_Result :: enum u8 {
	Failed, // the server could not say, or nobody has asked yet
	Waiting,
	Found,
	None, // no such name, or it has no address of that kind
}

Family :: enum u8 {
	V4,
	V6,
}

@(rodata)
FAMILY_TYPES := [Family]Dns_Type{.V4 = .A, .V6 = .Aaaa}

// One question. Only the answer to its last try counts.
Question :: struct {
	result:     Dns_Result,
	found:      [ADDRESSES]Address, // in the order of the server
	count:      int, // of those
	best:       int, // the one that connected the last time
	found_at:   u64,
	until:      u64, // how long the result may be used
	asked:      Address, // the server
	port:       u16,
	id:         u16be,
	tries:      int,
	tries_most: int,
	due:        u64, // when to try again
	unready:    u64, // since when there is no way to the server, or 0
	truncated:  bool, // the answer was too long for a datagram
	over_tcp:   bool, // a job is asking it again
}

Name :: struct {
	text:      [NAME_BYTES_MOST]u8,
	count:     int,
	used:      u64,
	users:     int, // jobs that look at it now
	questions: [Family]Question,
	best:      Maybe(Family), // that connected first the last time
}

g_names: [NAMES]Name

// Finds up to two addresses, the one to try first in front.
host_find :: proc "contextless" (host: string, to: ^[2]Address, tries := DNS_TRIES) -> string {
	if address, ok := address_parse(host); ok {
		to[0] = address
		return ""
	}
	n, problem := name_open(host, tries)
	if problem != "" {
		return problem
	}
	defer n.users -= 1
	for {
		due := sooner(question_step(n, .V6), question_step(n, .V4))
		waits := false
		for q in n.questions {
			waits |= q.result == .Waiting
		}
		if !waits {
			break
		}
		for q in n.questions {
			if q.result == .Found {
				due = sooner(due, q.found_at + RESOLUTION_US)
				waits &= now() < q.found_at + RESOLUTION_US
			}
		}
		if !waits {
			break
		}
		pump(due)
		if client_is_gone() {
			return GONE
		}
	}
	at := 0
	first := family_first()
	for family in ([2]Family{first, family_other(first)}) {
		if n.questions[family].result == .Found {
			to[at] = n.questions[family].found[n.questions[family].best]
			at += 1
		}
	}
	return name_problem(n) if at == 0 else ""
}

// https://www.rfc-editor.org/rfc/rfc6724.html#section-5: IPv6 first, if our address reaches as far
family_first :: proc "contextless" () -> Family {
	return .V6 if g_v6.address[0] & 0xE0 == 0x20 else .V4
}

family_other :: proc "contextless" (family: Family) -> Family {
	return .V4 if family == .V6 else .V6
}

// For `net host`: what is used for a name here, who said so, and how long that stays.
host_report :: proc "contextless" (host: string) -> string {
	if _, ok := address_parse(host); ok {
		return "That is an address already"
	}
	n, problem := name_open(host, DNS_TRIES)
	if problem != "" {
		return problem
	}
	defer n.users -= 1
	for {
		due := sooner(question_step(n, .V6), question_step(n, .V4))
		if n.questions[.V4].result != .Waiting && n.questions[.V6].result != .Waiting {
			break
		}
		pump(due)
		if client_is_gone() {
			return GONE
		}
	}
	at, is_found := now(), false
	for q, family in n.questions {
		put("  ipv4   " if family == .V4 else "  ipv6   ")
		if q.asked == {} {
			put("not asked for, as there is no such network here\n")
			continue
		}
		switch q.result {
		case .Found:
			is_found = true
			for k in 0 ..< q.count {
				put(", " if k > 0 else "")
				put_address(q.found[k])
			}
		case .None:             put("none")
		case .Failed, .Waiting: put("no answer")
		}
		put("  from ")
		put_address(q.asked)
		if q.result != .Failed && q.until > at {
			seconds := (q.until - at) / SECOND
			put(", kept for ")
			put_number(seconds if seconds < 120 else seconds / 60)
			put(" s more" if seconds < 120 else " min more")
		}
		put("\n")
	}
	if !chunk_send(.Note) || is_found {
		return ""
	}
	return name_problem(n)
}

// Why there is no address.
name_problem :: proc "contextless" (n: ^Name) -> string {
	for q in n.questions {
		if q.result == .Failed {
			return "The name server does not answer"
		}
	}
	return "No such host"
}

// The name of a host as others know it, in place of the one that somebody typed. Addresses stay, and so does nothing.
host_to_ascii :: proc "contextless" (into: []u8, host: string) -> (name, problem: string) {
	if _, ok := address_parse(host); ok || host == "" {
		return host, ""
	}
	fault: url.Fault
	name, fault = url.host_ascii(into, host)
	return name, url.fault_texts[fault]
}

name_is_valid :: proc "contextless" (name: string) -> bool {
	label := 0
	for c in transmute([]u8)name {
		switch c {
		case '.':
			if label == 0 {
				return false
			}
			label = 0
		case '0' ..= '9', 'a' ..= 'z', 'A' ..= 'Z', '-', '_':
			label += 1
		case:
			return false
		}
		if label > 63 {
			return false
		}
	}
	return len(name) <= NAME_BYTES_MOST && label > 0
}

// The row of a name, with questions for what is not known or too old. Whoever gets it counts among its users, and
// calls question_step until there are results.
name_open :: proc "contextless" (host: string, tries: int) -> (n: ^Name, problem: string) {
	if !name_is_valid(host) {
		return nil, "That is not the name of a host"
	}
	if url.has_coded(host) { // an xn-- that no rule makes is one that somebody could take for another
		into: [url.HOST_BYTES + 1]u8
		if _, fault := url.host_ascii(into[:], host); fault != .None {
			return nil, url.fault_texts[fault]
		}
	}
	for end := now() + 10 * SECOND; g_v4.dns == {} && g_v6.dns == {}; {
		if now() >= end {
			return nil, "No name server"
		}
		dhcp_retry()
		pump(end)
		if client_is_gone() {
			return nil, GONE
		}
	}
	for &other in g_names {
		if other.count > 0 && fmt.equal_fold(string(other.text[:other.count]), host) {
			n = &other
			break
		}
		if other.users == 0 && (n == nil || other.used < n.used) {
			n = &other
		}
	}
	if !fmt.equal_fold(string(n.text[:n.count]), host) {
		n^ = {}
		n.count = copy(n.text[:], host)
	}
	n.used = now()
	n.users += 1
	for &q, family in n.questions {
		is_left := n.users == 1 && (q.truncated || n.used >= q.due) // nobody has gone on with it, so its tries say nothing now
		switch {
		case q.result == .Waiting && !is_left:
			q.tries_most = max(q.tries_most, tries)
		case family == .V6 && g_v6.address == {}:
			q = {result = .None}
		case q.result == .Waiting || n.used >= q.until:
			question_begin(&q, tries)
			n.best = nil // what was wrong with the other may be over
		}
	}
	return
}

// What the last network said may be wrong in this one.
names_expire :: proc "contextless" () {
	for &n in g_names {
		n.best = nil
		for &q in n.questions {
			q.until = 0
			if q.result == .Waiting {
				question_begin(&q, q.tries_most)
			}
		}
	}
}

@(private="file")
question_begin :: proc "contextless" (q: ^Question, tries: int) {
	q^ = {result = .Waiting, tries_most = tries}
}

// Goes on with a question, for all who wait for it. Returns when to come back at the latest.
question_step :: proc "contextless" (n: ^Name, family: Family) -> (due: u64) {
	q := &n.questions[family]
	if q.result == .Waiting && q.truncated && !q.over_tcp {
		question_over_tcp(n, family)
	}
	if q.result != .Waiting || q.truncated {
		return 0
	}
	at := now()
	if at < q.due {
		return q.due
	}
	if q.tries >= q.tries_most {
		q.result = .Failed
		g_again = true
		return 0
	}
	server := g_v4.dns if q.tries % 2 == 0 && g_v4.dns != {} || g_v6.dns == {} else g_v6.dns
	if ready, problem := route_check(server); !ready {
		if q.unready == 0 {
			q.unready = at
		}
		q.due = at + ROUTE_POLL_US
		if problem != "" || at - q.unready >= ROUTE_US {
			q.tries += 1
			q.unready = 0
		}
		return q.due
	}
	// Both are hard to guess for whoever would like to respond in the server's place, and other ones for each try, as what
	// lost the last may do it again to the same port. https://www.rfc-editor.org/rfc/rfc5452.html#section-9.2
	q.asked, q.port, q.id = server, u16(49152 + random() % 16384), u16be(random())
	p: Packet
	if packet_begin(&p, server, PROTOCOL_UDP) {
		udp_send(&p, question_write(udp_begin(&p, q.port, DNS_PORT), n, family))
	}
	q.due = at + DNS_WAITS[min(q.tries, DNS_TRIES - 1)]
	q.tries += 1
	return q.due
}

@(private="file")
question_write :: proc "contextless" (data: []u8, n: ^Name, family: Family) -> (count: int) {
	(^Dns)(raw_data(data))^ = {id = n.questions[family].id, flags = 0x0100, questions = 1} // recursion desired
	at := size_of(Dns)
	start := 0
	for i in 0 ..= n.count {
		if i == n.count || n.text[i] == '.' {
			data[at] = u8(i - start)
			at += 1 + copy(data[at + 1:], n.text[start:i])
			start = i + 1
		}
	}
	type := transmute([2]u8)FAMILY_TYPES[family]
	return at + copy(data[at:], []u8{0, type[0], type[1], 0, 1})
}

// https://www.rfc-editor.org/rfc/rfc2181.html#section-9: the whole answer comes over TCP. If that cannot be had, an
// address from the part that did come serves this once.
@(private="file")
question_over_tcp :: proc "contextless" (n: ^Name, family: Family) {
	q := &n.questions[family]
	id := q.id
	q.over_tcp = true
	data: [2 + DNS_TCP_BYTES_MOST]u8
	count := tcp_exchange(q.asked, data[:], question_write(data[2:], n, family))
	if q.id != id || q.result != .Waiting { // the network is another now, and so is the question
		return
	}
	q.over_tcp = false
	g_again = true
	if count > 0 {
		answer_read(n, family, data[2:][:count], true)
	}
	if q.result == .Waiting && !client_is_gone() { // or else another job that wants the name asks
		q.result = .Found if q.count > 0 else .Failed
	}
}

// Sends `count` bytes after the first two of `data`, and gets the answer to the same place, or as much as there is room for.
// https://www.rfc-editor.org/rfc/rfc7766.html#section-8
@(private="file")
tcp_exchange :: proc "contextless" (server: Address, data: []u8, count: int) -> (got: int) {
	c, problem := tcp_open(server, DNS_PORT)
	if problem != "" {
		return 0
	}
	end := now() + DNS_TCP_US
	for c.state == .Opening && now() < end && !client_is_gone() {
		pump(end)
	}
	if c.state != .Open {
		tcp_abort(c)
		c.job = nil
		return 0
	}
	patience := g_job.patience
	defer {
		g_job.patience = patience
		tcp_close(c)
	}
	data[0], data[1] = u8(count >> 8), u8(count)
	if !tcp_write(c, data[:2 + count]) {
		return 0
	}
	most := 2
	for got < most {
		at := now()
		if at >= end {
			return 0
		}
		g_job.patience = end - at
		n := tcp_read(c, data[got:most])
		if n == 0 {
			return 0
		}
		got += n
		if got == 2 && most == 2 {
			most = min(2 + int(data[0]) << 8 + int(data[1]), len(data))
		}
	}
	return got - 2
}

// https://www.rfc-editor.org/rfc/rfc5452.html#section-9.1: what does not fit to a question of ours is as if it had not come.
dns_in :: proc "contextless" (from: Address, port_from, port_to: u16, data: []u8) {
	if port_from != DNS_PORT {
		return
	}
	at := now()
	for &n in g_names {
		for &q, family in n.questions {
			if n.users == 0 && at >= q.due { // left, and too late
				continue
			}
			if q.result != .Waiting || q.truncated || q.port != port_to || from != q.asked {
				continue
			}
			if answer_read(&n, family, data, false) == .Truncated {
				q.truncated = true
			}
		}
	}
}

@(private="file")
Answer :: enum u8 {
	Taken,
	Foreign, // not to this question, or broken
	Truncated,
}

@(private="file")
answer_read :: proc "contextless" (n: ^Name, family: Family, data: []u8, over_tcp: bool) -> Answer {
	q, asked := &n.questions[family], FAMILY_TYPES[family]
	if len(data) < size_of(Dns) {
		return .Foreign
	}
	header := (^Dns)(raw_data(data))
	if header.id != q.id || header.flags & 0x8000 == 0 || header.questions != 1 {
		return .Foreign
	}
	names: [2][NAME_BYTES_MOST + 2]u8
	found: [ADDRESSES]Address
	count := 0
	at := size_of(Dns)
	question, ok := name_read(data, &at, &names[0])
	if !ok || !fmt.equal_fold(question, string(n.text[:n.count])) || len(data) - at < 4 ||
	   (^Dns_Type)(raw_data(data[at:]))^ != asked || (^u16be)(raw_data(data[at + 2:]))^ != 1 {
		return .Foreign
	}
	at += 4
	code := header.flags & 15
	if code != 0 && code != 3 {
		q.due = 0 // the next try can be another server
		if over_tcp {
			q.result = .Failed
		}
		return .Taken
	}

	// An alias comes before what it stands for. https://www.rfc-editor.org/rfc/rfc1035.html#section-4.1.3
	wanted, spare := question, 1
	seconds := u32(FOUND_SECONDS_MOST)
	none := u32(0) // how long it stays without an address: not at all if there is no SOA
	for i in 0 ..< int(header.answers) + int(header.authorities) {
		if count == len(found) || count > 0 && i >= int(header.answers) {
			break
		}
		owner, whole := name_read(data, &at, &names[spare])
		if !whole || len(data) - at < 10 {
			if count > 0 { // what came before is enough
				break
			}
			return .Foreign
		}
		type, class := (^Dns_Type)(raw_data(data[at:]))^, (^u16be)(raw_data(data[at + 2:]))^
		life := u32((^u32be)(raw_data(data[at + 4:]))^)
		if life >> 31 != 0 { // https://www.rfc-editor.org/rfc/rfc2181.html#section-8
			life = 0
		}
		length := int((^u16be)(raw_data(data[at + 8:]))^)
		at += 10
		if len(data) - at < length {
			if count > 0 {
				break
			}
			return .Foreign
		}
		value := data[at:][:length]
		if i >= int(header.answers) {
			// https://www.rfc-editor.org/rfc/rfc2308.html#section-5. The last field is MINIMUM
			if type == .Soa && class == 1 && length >= 22 {
				none = min(life, u32((^u32be)(raw_data(value[length - 4:]))^), NONE_SECONDS_MOST)
				break
			}
		} else if code == 0 && class == 1 && fmt.equal_fold(owner, wanted) {
			address: Address
			switch {
			case type == asked && asked == .A && length == 4:
				address = mapped({value[0], value[1], value[2], value[3]})
			case type == asked && asked == .Aaaa && length == 16:
				copy(address[:], value)
				if is_v4(address) {
					address = {}
				}
			case type == .Cname && count == 0:
				alias := at
				if name, read := name_read(data, &alias, &names[spare]); read {
					wanted = name
					spare ~= 1
					seconds = min(seconds, life)
				}
			}
			if address != {} {
				found[count] = address
				count += 1
				seconds = min(seconds, life)
			}
		}
		at += length
	}
	if count > 0 {
		q.found, q.count, q.best, q.found_at = found, count, 0, now()
	}
	if header.flags & 0x0200 != 0 && !over_tcp {
		return .Truncated
	}
	if count > 0 {
		q.result, q.until = .Found, q.found_at + u64(seconds) * SECOND
		return .Taken
	}
	q.count, q.result, q.until = 0, .None, now() + u64(min(none, seconds)) * SECOND
	return .Taken
}

// Reads a name, which may go on earlier in the message, and moves `at` behind it.
// https://www.rfc-editor.org/rfc/rfc1035.html#section-4.1.4
name_read :: proc "contextless" (data: []u8, at: ^int, into: ^[NAME_BYTES_MOST + 2]u8) -> (name: string, ok: bool) {
	place, count := at^, 0
	jumped := false
	for {
		if place >= len(data) {
			return
		}
		length := int(data[place])
		if length >= 0xC0 {
			if place + 1 >= len(data) {
				return
			}
			target := (length & 0x3F) << 8 | int(data[place + 1])
			if !jumped {
				at^ = place + 2
			}
			if target >= place { // only backwards, so it ends
				return
			}
			place, jumped = target, true
			continue
		}
		if length > 63 || place + 1 + length > len(data) || count + length + 1 > len(into) {
			return
		}
		place += 1
		if length == 0 {
			break
		}
		if count > 0 {
			into[count] = '.'
			count += 1
		}
		count += copy(into[count:], data[place:][:length])
		place += length
	}
	if !jumped {
		at^ = place
	}
	return string(into[:count]), true
}
