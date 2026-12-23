package net

import "lib:fmt"

// Asks the configured servers for the address of a host. https://www.rfc-editor.org/rfc/rfc1035.html

DNS_PORT :: 53
DNS_US   :: 2 * SECOND // our choice, for one try
DNS_TRIES :: 3
NAME_BYTES_MOST :: 253 // as text, https://www.rfc-editor.org/rfc/rfc1035.html#section-2.3.4

Dns_Type :: enum u16be {
	A     = 1,
	Cname = 5,
	Aaaa  = 28, // https://www.rfc-editor.org/rfc/rfc3596.html#section-2.1
}

Dns_Result :: enum u8 {
	Waiting,
	Found,
	None, // no such name, or it has no address of that kind
	Failed, // the server could not say
}

// One question
Dns_Query :: struct {
	server: Address,
	port:   u16,
	id:     u16be,
	name:   string,
	type:   Dns_Type,
	result: Dns_Result,
	found:  Address,
}

// Finds up to two addresses, the one to try first in front.
host_find :: proc "contextless" (host: string, to: ^[2]Address, tries := DNS_TRIES) -> string {
	if address, ok := address_parse(host); ok {
		to[0] = address
		return ""
	}
	if !name_ok(host) {
		return "That is not the name of a host"
	}
	for end := now() + 10 * SECOND; g_v4.dns == {} && g_v6.dns == {}; {
		if now() >= end {
			return "No name server"
		}
		pump(end)
	}
	v4, v4_problem := lookup(host, .A, tries)
	v6: Address
	if g_v6.address != {} {
		v6, _ = lookup(host, .Aaaa, tries)
	}
	// https://www.rfc-editor.org/rfc/rfc6724.html#section-5: IPv6 first, if our address reaches as far
	if v6 != {} && (v4 == {} || g_v6.address[0] & 0xE0 == 0x20) {
		to^ = {v6, v4}
	} else {
		to^ = {v4, v6}
	}
	return v4_problem if to[0] == {} else ""
}

name_ok :: proc "contextless" (name: string) -> bool {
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

lookup :: proc "contextless" (name: string, type: Dns_Type, tries: int) -> (found: Address, problem: string) {
	d := &g_job.dns
	defer d.result = .Failed // so that late responses are ignored
	for try in 0 ..< tries {
		server := g_v4.dns if try % 2 == 0 && g_v4.dns != {} || g_v6.dns == {} else g_v6.dns
		if problem = route_ready(server); problem != "" {
			continue
		}
		// Both are hard to guess for whoever would like to respond in the server's place.
		d^ = {server = server, port = u16(49152 + random() % 16384), id = u16be(random()), name = name, type = type}
		dns_send(d)
		for end := now() + DNS_US; d.result == .Waiting && now() < end; {
			pump(end)
		}
		#partial switch d.result {
		case .Found: return d.found, ""
		case .None:  return {}, "No such host"
		}
		problem = "The name server does not answer"
	}
	return
}

dns_send :: proc "contextless" (d: ^Dns_Query) {
	p: Packet
	if !packet_begin(&p, d.server, PROTOCOL_UDP) {
		return
	}
	data := udp_begin(&p, d.port, DNS_PORT)
	(^Dns)(raw_data(data))^ = {id = d.id, flags = 0x0100, questions = 1} // recursion desired
	at := size_of(Dns)
	start := 0
	for i in 0 ..= len(d.name) {
		if i == len(d.name) || d.name[i] == '.' {
			data[at] = u8(i - start)
			at += 1 + copy(data[at + 1:], d.name[start:i])
			start = i + 1
		}
	}
	type := transmute([2]u8)d.type
	at += copy(data[at:], []u8{0, type[0], type[1], 0, 1})
	udp_send(&p, at)
}

dns_in :: proc "contextless" (from: Address, port_from, port_to: u16, data: []u8) {
	for j in g_jobs {
		if j != nil && j.sp != 0 {
			answer_in(&j.dns, from, port_from, port_to, data)
		}
	}
}

@(private="file")
answer_in :: proc "contextless" (d: ^Dns_Query, from: Address, port_from, port_to: u16, data: []u8) {
	if d.result != .Waiting || from != d.server || port_from != DNS_PORT || port_to != d.port || len(data) < size_of(Dns) {
		return
	}
	header := (^Dns)(raw_data(data))
	if header.id != d.id || header.flags & 0x8000 == 0 || header.questions != 1 {
		return
	}
	names: [2][NAME_BYTES_MOST + 2]u8
	at := size_of(Dns)
	question, ok := name_read(data, &at, &names[0])
	if !ok || !fmt.equal_fold(question, d.name) || len(data) - at < 4 || (^Dns_Type)(raw_data(data[at:]))^ != d.type {
		return
	}
	at += 4
	switch header.flags & 15 {
	case 0:
	case 3:
		d.result = .None
		return
	case:
		d.result = .Failed
		return
	}

	// An alias comes before what it stands for. https://www.rfc-editor.org/rfc/rfc1035.html#section-4.1.3
	wanted, spare := question, 1
	d.result = .None
	for _ in 0 ..< int(header.answers) {
		owner := name_read(data, &at, &names[spare]) or_break
		if len(data) - at < 10 {
			break
		}
		type := (^Dns_Type)(raw_data(data[at:]))^
		length := int((^u16be)(raw_data(data[at + 8:]))^)
		at += 10
		if len(data) - at < length {
			break
		}
		value := data[at:][:length]
		if fmt.equal_fold(owner, wanted) {
			switch {
			case type == .A && d.type == .A && length == 4:
				d.found = mapped({value[0], value[1], value[2], value[3]})
				d.result = .Found
				return
			case type == .Aaaa && d.type == .Aaaa && length == 16:
				copy(d.found[:], value)
				d.result = .Found if !is_v4(d.found) else .None
				return
			case type == .Cname:
				alias := at
				if name, read := name_read(data, &alias, &names[spare]); read {
					wanted = name
					spare ~= 1
				}
			}
		}
		at += length
	}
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
