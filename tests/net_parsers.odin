package tests

import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:testing"
import "../userspace/programs/net"

/*
What strangers send to the network service, damaged. Each packet, handshake and header begins as one that is right, or
the damage would never get far. The bounds checks tell if something is read or written outside; for what is read through
a pointer to a header, the packet ends where the memory does. ROUNDS was 1000 times as large when this was written.
*/

@(private="file")
ROUNDS :: #config(NET_ROUNDS, 1500)

@(private="file")
HOST :: net.Address{10 = 0xFF, 11 = 0xFF, 12 = 192, 13 = 0, 14 = 2, 15 = 1}
@(private="file")
OURS :: net.Address{10 = 0xFF, 11 = 0xFF, 12 = 192, 13 = 0, 14 = 2, 15 = 2}
@(private="file")
ROUTER_6 :: net.Address{0 = 0xFE, 1 = 0x80, 15 = 1}
@(private="file")
OURS_6 :: net.Address{0 = 0xFE, 1 = 0x80, 15 = 2}

@(private="file")
bytes_of :: proc(value: $T) -> []u8 {
	value := value
	return slice.clone(slice.bytes_from_ptr(&value, size_of(T)), context.temp_allocator)
}

@(private="file")
join :: proc(parts: ..[]u8) -> []u8 {
	return slice.concatenate(parts, context.temp_allocator)
}

// Lengths and checksums fit again, or nothing would look at the rest.
@(private="file")
packet_mend :: proc(frame: []u8) {
	if len(frame) < 34 {
		return
	}
	packet := frame[14:]
	skip := 20
	from, to: net.Address
	protocol: u8
	if packet[0] >> 4 == 4 {
		header := (^net.Ipv4)(raw_data(packet))
		skip = int(packet[0] & 15) * 4
		if skip < 20 || skip > len(packet) {
			return
		}
		header.length, header.checksum, header.fragment = u16be(len(packet)), 0, 0
		header.checksum = net.checksum_end(net.checksum_add(0, packet[:skip]))
		from, to, protocol = net.mapped(header.from), net.mapped(header.to), header.protocol
	} else {
		if len(packet) < 40 {
			return
		}
		header := (^net.Ipv6)(raw_data(packet))
		skip = 40
		header.length = u16be(len(packet) - skip)
		from, to, protocol = header.from, header.to, header.protocol
	}
	body := packet[skip:]
	at := 2
	switch protocol {
	case net.PROTOCOL_UDP: at = 6
	case net.PROTOCOL_TCP: at = 16
	}
	if len(body) < at + 2 {
		return
	}
	if protocol == net.PROTOCOL_UDP {
		(^u16be)(raw_data(body[4:]))^ = u16be(len(body))
	}
	(^u16be)(raw_data(body[at:]))^ = 0
	(^u16be)(raw_data(body[at:]))^ = net.transport_checksum(from, to, protocol, body)
}

@(private="file")
packet_make :: proc(from, to: net.Address, protocol: u8, body: []u8) -> []u8 {
	mac := [12]u8{2, 0, 0, 0, 0, 2, 2, 0, 0, 0, 0, 1}
	frame: []u8
	if net.is_v4(to) {
		frame = join(mac[:], {8, 0}, bytes_of(net.Ipv4{version_words = 0x45, hops = 64, protocol = protocol, from = net.v4_of(from), to = net.v4_of(to)}), body)
	} else {
		frame = join(mac[:], {0x86, 0xDD}, bytes_of(net.Ipv6{version_flow = 6 << 28, hops = 255, protocol = protocol, from = from, to = to}), body)
	}
	packet_mend(frame)
	return frame
}

@(test)
net_survives_damaged_packets :: proc(t: ^testing.T) {
	Kind :: enum {Arp, Echo, Echo_6, Too_Far, Dns, Dns_6, Dhcp, Sntp, Tcp, Tcp_Opening, Router, Neighbor}
	A_NAME :: "\x03www\x07example\x03com\x00"
	question := transmute([]u8)string(A_NAME + "\x00\x01\x00\x01")
	alias := transmute([]u8)string("\xC0\x0C\x00\x05\x00\x01\x00\x00\x01\x00\x00\x06\x03cdn\xC0\x10")
	found := transmute([]u8)string("\xC0\x2D\x00\x01\x00\x01\x00\x00\x01\x00\x00\x04\xC6\x33\x64\x07")
	none := transmute([]u8)string("\xC0\x10\x00\x06\x00\x01\x00\x00\x01\x00\x00\x1B\x02ns\xC0\x10\xC0\x10\x00\x00\x00\x01\x00\x00\x00\x02\x00\x00\x00\x03\x00\x00\x00\x04\x00\x00\x00\x05")
	udp :: proc(from, to: u16be, data: []u8) -> []u8 {
		return join(bytes_of(net.Udp{from = from, to = to}), data)
	}
	question_6 := slice.clone(question, context.temp_allocator)
	question_6[len(A_NAME) + 1] = 28
	options := unhex("35 01 02 36 04 C0 00 02 01 33 04 00 00 0E 10 01 04 FF FF FF 00 03 04 C0 00 02 01 06 04 C0 00 02 01 2A 04 C0 00 02 01 3A 04 00 00 07 08 3B 04 00 00 0C 4E 00 FF")
	seeds := [Kind][]u8{
		.Arp      = join(unhex("02 00 00 00 00 02 02 00 00 00 00 01 08 06"), bytes_of(net.Arp{hardware = 1, protocol = 0x0800, hardware_bytes = 6, protocol_bytes = 4, operation = 2, sender_mac = {2, 0, 0, 0, 0, 1}, sender = {192, 0, 2, 9}, target_mac = {2, 0, 0, 0, 0, 2}, target = {192, 0, 2, 2}})),
		.Echo     = packet_make(HOST, OURS, net.PROTOCOL_ICMP, unhex("08 00 00 00 12 34 00 05 01 02 03 04 05 06 07 08")),
		.Echo_6   = packet_make(ROUTER_6, OURS_6, net.PROTOCOL_ICMPV6, unhex("80 00 00 00 12 34 00 05 01 02 03 04 05 06 07 08")),
		.Too_Far  = packet_make(HOST, OURS, net.PROTOCOL_ICMP, unhex("0B 00 00 00 00 00 00 00 45 00 00 3C 00 00 00 00 01 01 00 00 C0 00 02 02 C6 33 64 07 08 00 00 00 12 34 00 05")),
		.Dns      = packet_make(HOST, OURS, net.PROTOCOL_UDP, udp(53, 50000, join(bytes_of(net.Dns{id = 7, flags = 0x8180, questions = 1, answers = 2}), question, alias, found))),
		.Dns_6    = packet_make(HOST, OURS, net.PROTOCOL_UDP, udp(53, 50001, join(bytes_of(net.Dns{id = 8, flags = 0x8180, questions = 1, authorities = 1}), question_6, none))),
		.Dhcp     = packet_make(HOST, OURS, net.PROTOCOL_UDP, udp(67, 68, join(bytes_of(net.Dhcp{operation = 2, hardware = 1, hardware_bytes = 6, id = 77, yours = {192, 0, 2, 2}, client_mac = {0 = 2, 5 = 2}, cookie = net.DHCP_COOKIE}), options))),
		.Sntp     = packet_make(HOST, OURS, net.PROTOCOL_UDP, udp(net.NTP_PORT, 50002, bytes_of(net.Ntp{leap_version_mode = 4 << 3 | 4, stratum = 2, originate = 99, receive = 0xE800_0000_0000_0000, transmit = 0xE800_0000_1000_0000}))),
		.Tcp      = packet_make(HOST, OURS, net.PROTOCOL_TCP, join(bytes_of(net.Tcp{from = 443, to = 40000, sequence = 5500, ack = 1500, words = 8 << 4, flags = net.ACK | net.PSH, window = 4000}), unhex("01 01 05 0A 00 00 06 40 00 00 07 08"), make([]u8, 200, context.temp_allocator))),
		.Tcp_Opening = packet_make(HOST, OURS, net.PROTOCOL_TCP, join(bytes_of(net.Tcp{from = 443, to = 40000, sequence = 5000, ack = 1001, words = 8 << 4, flags = net.ACK | net.SYN, window = 4000}), unhex("02 04 05 B4 01 03 03 07 04 02 00 00"))),
		.Router   = packet_make(ROUTER_6, net.ALL_NODES, net.PROTOCOL_ICMPV6, join(unhex("86 00 00 00 40 00 07 08 00 00 00 00 00 00 00 00 01 01 02 00 00 00 00 01 03 04 40 C0 00 00 0E 10 00 00 0E 10 00 00 00 00"), unhex("20 01 0D B8 00 00 00 00 00 00 00 00 00 00 00 00 19 03 00 00 00 00 0E 10 20 01 0D B8 00 00 00 00 00 00 00 00 00 00 00 35"))),
		.Neighbor = packet_make(ROUTER_6, OURS_6, net.PROTOCOL_ICMPV6, join(unhex("88 00 00 00 E0 00 00 00"), bytes_of(ROUTER_6), unhex("02 01 02 00 00 00 00 01"))),
	}
	STAGE :: 4 * 4096
	stage, error := virtual.reserve(STAGE + 4096)
	testing.expect(t, error == nil && virtual.commit(raw_data(stage), STAGE) == nil)
	defer virtual.release(raw_data(stage), STAGE + 4096)

	w := net_begin()
	defer net_end(w)
	w.card.mac = {2, 0, 0, 0, 0, 2}
	w.start.clock.unix_start = -1 << 40 // no time server is near that, so the clock is never set
	w.c.sacks, w.c.out_count, w.c.next, w.c.high = true, 3000, 4000, 4000
	as_it_was, n := w.c^, &net.g_names[0]
	j := new(net.Job)
	defer free(j)
	net.g_jobs[0] = j
	defer {
		net.g_jobs[0], n^, net.g_v4, net.g_v6, net.g_neighbors, net.g_dhcp, net.g_sync = nil, {}, {}, {}, {}, {}, {}
	}
	dice: Dice
	understood: [Kind]int
	for round in 0 ..< ROUNDS * len(Kind) {
		kind := Kind(round % len(Kind))
		// The world, in which each of them is expected
		w.c^ = as_it_was
		if kind == .Tcp_Opening {
			w.c.state, w.c.next, w.c.high, w.c.out_count = .Opening, 1001, 1001, 0
		}
		w.card.sent_read.count = net.g_sent
		net.g_v4 = {address = {192, 0, 2, 2}, mask = {255, 255, 255, 0}, router = {192, 0, 2, 1}}
		net.g_v6 = {link = OURS_6}
		net.g_neighbors = {0 = {address = HOST, known = true, fresh = max(u64), used = 1}, 1 = {address = ROUTER_6, requested = 1, requests = 1, used = 1}, 2 = {address = net.mapped({192, 0, 2, 9}), requested = 1, requests = 1, used = 1}}
		net.g_dhcp = {state = .Selecting, id = 77}
		net.g_sync = {server = HOST, port = 50002, nonce = 99, waiting = true}
		n^ = {users = 1}
		n.count = copy(n.text[:], "www.example.com")
		n.questions[.V4] = {result = .Waiting, asked = HOST, port = 50000, id = 7}
		n.questions[.V6] = {result = .Waiting, asked = HOST, port = 50001, id = 8}
		j.sp, j.op, j.echo = 1, .Ping, {id = 0x1234, sequence = 5}

		seed := seeds[kind]
		length := len(seed)
		is_whole := round < len(Kind)
		if !is_whole && roll(&dice, 4) == 0 {
			length = roll(&dice, len(seed) + 1)
		} else if !is_whole && roll(&dice, 8) == 0 {
			length += roll(&dice, 60)
		}
		frame := stage[STAGE - length:][:length]
		slice.zero(frame)
		copy(frame, seed)
		if !is_whole && length > 0 {
			damage(&dice, frame[min(roll(&dice, 60), length - 1):])
			if roll(&dice, 5) > 0 {
				packet_mend(frame)
			}
		}
		net.frame_in(frame)

		good := false
		switch kind {
		case .Arp:         good = net.g_neighbors[2].known
		case .Echo, .Echo_6: good = kind == .Echo && net.g_sent > w.card.sent_read.count || kind == .Echo_6
		case .Too_Far:     good = j.echo.result == .Too_Far
		case .Dns:         good = n.questions[.V4].count == 1 && n.questions[.V4].found[0] == net.mapped({198, 51, 100, 7})
		case .Dns_6:       good = n.questions[.V6].result == .None && n.questions[.V6].until > 0
		case .Dhcp:        good = net.g_dhcp.state == .Requesting
		case .Sntp:        good = !net.g_sync.waiting
		case .Tcp:         good = w.c.una == 1500 && w.c.early.count == 1
		case .Tcp_Opening: good = w.c.state == .Open && w.c.in_next == 5001 && w.c.sacks
		case .Router:      good = net.g_v6.router == ROUTER_6 && net.g_v6.address != {} && net.g_v6.dns != {}
		case .Neighbor:    good = net.g_neighbors[1].known
		}
		if is_whole {
			testing.expectf(t, good, "%v is not understood even if it is whole", kind)
		}
		understood[kind] += int(good)
		c := w.c
		if !testing.expectf(t, c.in_count <= net.IN_BYTES && c.out_count <= net.OUT_BYTES && c.next - c.una <= net.OUT_BYTES + 1 && c.mss >= 64 && c.mss <= 1460, "round %d, %v: %v", round, kind, frame) {
			return
		}
	}
	for count, kind in understood {
		testing.expectf(t, count > ROUNDS / 20, "%v was understood %d times only, so this tests little", kind, count)
	}
}

// Puts this where the connection reads, and nothing comes behind it.
@(private="file")
server_said :: proc(w: ^Net_World, data: []u8) {
	c := w.c
	c.in_first, c.in_count, c.out_count, c.una, c.next, c.high = 0, u32(copy(w.bytes.in_bytes[:], data)), 0, 1000, 1000, 1000
	c.state, c.peer_finished, c.problem = .Open, true, ""
}

@(test)
net_survives_damaged_handshakes :: proc(t: ^testing.T) {
	Kind :: enum {Hello, Retry, Extensions, Certificates, Proof, After}
	w := net_begin()
	defer net_end(w)
	j := new(net.Job)
	defer free(j)
	net.g_job, net.g_tls = j, &j.tls
	defer net.g_job, net.g_tls = nil, nil
	defer net.g_tickets = {}
	tls := &j.tls
	message :: proc(kind: net.Message, parts: ..[]u8) -> []u8 {
		body := join(..parts)
		return join({u8(kind), u8(len(body) >> 16), u8(len(body) >> 8), u8(len(body))}, body)
	}
	sized :: proc(parts: ..[]u8) -> []u8 {
		body := join(..parts)
		return join({u8(len(body) >> 8), u8(len(body))}, body)
	}
	o := new(Office, context.temp_allocator)
	office_make(o)
	dice: Dice
	session := roll_bytes(&dice, 32)
	RETRY := unhex("CF21AD74E59A6111BE1D8C021E65B891C2A211167ABB8C5E079E09E2C8A8339C")
	list := make([dynamic]u8, context.temp_allocator)
	for p in ([]Plan{plan_server(), plan_middle()}) {
		one := sign(o, p)
		append(&list, 0, u8(len(one) >> 8), u8(len(one)))
		append(&list, ..one)
		append(&list, 0, 0)
	}
	seeds := [Kind][]u8{
		.Hello        = message(.Server_Hello, {3, 3}, roll_bytes(&dice, 32), {32}, session, {0x13, 1, 0}, sized({0, 43, 0, 2, 3, 4, 0, 51, 0, 36, 0, 29, 0, 32}, roll_bytes(&dice, 32))),
		.Retry        = message(.Server_Hello, {3, 3}, RETRY, {32}, session, {0x13, 2, 0}, sized({0, 43, 0, 2, 3, 4, 0, 51, 0, 2, 0, 23, 0, 44, 0, 6, 0, 4, 1, 2, 3, 4})),
		.Extensions   = message(.Encrypted_Extensions, sized({0, 0, 0, 0, 0, 10, 0, 4, 0, 2, 0, 29, 0, 16, 0, 5, 0, 3, 2, 'h', '2'})),
		.Certificates = join(message(.Certificate_Request, {0}, sized({0, 13, 0, 4, 0, 2, 4, 3})), message(.Certificate, {0, u8(len(list) >> 16), u8(len(list) >> 8), u8(len(list))}, list[:])),
		.Proof        = message(.Certificate_Verify, {4, 3}, sized(der(0x30, der(0x02, roll_bytes(&dice, 32)), der(0x02, roll_bytes(&dice, 32))))),
		.After        = join(message(.New_Ticket, {0, 0, 14, 16, 1, 2, 3, 4, 2, 0, 1}, sized(roll_bytes(&dice, 100)), sized()), message(.Key_Update, {0})),
	}
	taken: [Kind]int
	for round in 0 ..< ROUNDS {
		kind := Kind(round % len(Kind))
		is_whole := round < len(Kind)
		data := slice.clone(seeds[kind])
		defer delete(data)
		if !is_whole {
			if roll(&dice, 2) == 0 {
				damage(&dice, data[min(roll(&dice, 80), len(data) - 1):])
			} else {
				data[roll(&dice, len(data))] ~= 1 << uint(roll(&dice, 8))
			}
			if roll(&dice, 6) == 0 {
				data[roll(&dice, 4)] = u8(roll(&dice, 256))
			}
		}
		// In records of any size
		said := make([dynamic]u8)
		defer delete(said)
		for rest := data; len(rest) > 0; {
			n := len(rest) if is_whole || roll(&dice, 2) == 0 else 1 + roll(&dice, len(rest))
			append(&said, 22, 3, 3, u8(n >> 8), u8(n))
			append(&said, ..rest[:n])
			rest = rest[n:]
		}
		if !is_whole && roll(&dice, 10) == 0 {
			damage(&dice, said[:])
		}
		server_said(w, said[:])
		server := net.Server{}
		net.server_set(&server, "www.example.com", 443, true)
		net.tls_again(w.c, &server)
		tls.live = {suite = &net.suites[1]}
		net.transcript_begin()
		hello := net.Hello{group = &net.groups[1 if kind == .Hello else 0], ticket = roll(&dice, 4) == 0, protocols = net.HTTP_2_OR_1}
		copy(hello.session[:], session)
		tls.ticket.suite = &net.suites[1]
		good := false
		switch kind {
		case .Hello, .Retry:
			share, retry, ok := net.hello_in(&hello, false)
			good = ok && retry == (kind == .Retry)
			if ok && !retry {
				net.exchange_begin()
				_, _, _ = net.exchange_end(hello.group, share)
			}
		case .Extensions: good = net.extensions_in(net.HTTP_2_OR_1)
		case .Certificates: // whom we trust is not in there, so the last thing that it says is that
			_, _, ok := net.certificate_in("www.example.com", NOW)
			testing.expect(t, !ok)
			good = tls.problem == "Nobody we trust vouches for the server"
		case .Proof: // the key is one, but not that of the signature
			point := o.signers[1].info
			net.certificate_verify_in({kind = .P256, point = point[len(point) - 65:]})
			good = tls.problem == "The server does not have the key of its certificate"
		case .After:
			for net.tls_record_take() {}
			good = tls.in_.count == 0 && tls.message_used == tls.message_count && tls.problem == "The connection ended before the server said so"
		}
		if is_whole {
			testing.expectf(t, good, "%v is not understood even if it is whole: %s", kind, tls.problem)
		}
		taken[kind] += int(good)
		if !testing.expect(t, tls.message_used <= tls.message_count && tls.message_count <= len(tls.message) && (good || tls.problem != "" || tls.over)) {
			return
		}
	}
	for count, kind in taken {
		testing.expectf(t, count > ROUNDS / len(Kind) / 50, "%v was taken %d times only, so this tests little", kind, count)
	}
}

@(test)
net_survives_damaged_pages :: proc(t: ^testing.T) {
	w := net_begin()
	defer net_end(w)
	j := new(net.Job)
	defer free(j)
	net.g_job, net.g_tls = j, &j.tls
	defer net.g_job, net.g_tls = nil, nil
	r := &j.response
	r.c = w.c
	seeds := [?]string{
		"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 11\r\nConnection: keep-alive, x\r\n\r\nhello there",
		"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Encoding: br\r\n\r\n5;x=y\r\nhello\r\nA\r\n there you\r\n0\r\nMore: 1\r\n\r\n",
		"HTTP/1.0 302 Found\nLocation: /there\nSet-Cookie: a=b\n\nsome words up to the end",
	}
	sizes := [?]int{11, 15, 24}
	dice: Dice
	taken := 0
	for round in 0 ..< ROUNDS {
		data := transmute([]u8)strings.clone(seeds[round % len(seeds)])
		defer delete(data)
		is_whole := round < len(seeds)
		if !is_whole {
			damage(&dice, data)
			if roll(&dice, 4) == 0 {
				data[roll(&dice, len(data))] = '\n'
			}
		}
		server_said(w, data[:len(data) if is_whole || roll(&dice, 3) > 0 else roll(&dice, len(data))])
		r.at, r.count, r.header_left, r.stays = 0, 0, net.HEADER_BYTES_MOST, true
		head, problem := net.head_read(r)
		if problem != "" {
			testing.expect(t, !is_whole)
			continue
		}
		taken += 1
		if !testing.expect(t, head.status >= 200 && head.status <= 999 && r.head_count <= len(r.head) && head.length >= -1) {
			return
		}
		b := &j.body
		b^ = {chunked = head.chunked, to_end = !head.chunked && head.length < 0, room = net.PAGE_BYTES_MOST, left = max(head.length, 0)}
		if b.to_end {
			b.left = net.PAGE_BYTES_MOST
		}
		size := 0
		for part := net.body_next(); len(part) > 0; part = net.body_next() {
			size += len(part)
		}
		testing.expect(t, b.ended && size <= len(data) && (!is_whole || b.problem == "" && size == sizes[round]))
	}
	testing.expect(t, taken > ROUNDS / 4)
}

// Headers that are not as they should be, but that people meet. https://www.rfc-editor.org/rfc/rfc9112.html#section-5
@(test)
net_takes_untidy_headers :: proc(t: ^testing.T) {
	w := net_begin()
	defer net_end(w)
	j := new(net.Job)
	defer free(j)
	net.g_job, net.g_tls = j, &j.tls
	defer net.g_job, net.g_tls = nil, nil
	r := &j.response
	r.c = w.c
	long := strings.repeat("a ", 7000, context.temp_allocator)
	for c in ([]struct {
		fields, heard: string,
		stays:         bool,
	}{
		{"A: 1\r\nContent-Length: 5\r\n", "A: 1\nContent-Length: 5\n", true},
		{"A: 1\nContent-Length: 5\n", "A: 1\nContent-Length: 5\n", true},
		{"A: 1\r\n  2\r\n\t3\r\nContent-Length:\r\n 5\r\n", "A: 1   2 \t3\nContent-Length:  5\n", true}, // each of our spaces is where a line ended
		{"A: 1\n 2\nContent-Length: 5\r\n", "A: 1  2\nContent-Length: 5\n", true},
		{"what is this\r\nContent-Length: 5\r\n: 7\r\n", "Content-Length: 5\n", false},
		{" A: 1\r\nContent-Length: 5\r\n", "Content-Length: 5\n", false},
		{"Content-Length \t: 5\r\n", "Content-Length: 5\n", false},
		{"A: 1\r2\x003\r\nContent-Length: 5\r\n", "A: 1 2 3\nContent-Length: 5\n", true},
		{strings.concatenate({"A: ", long, "\r\nContent-Length: 5\r\n"}, context.temp_allocator), strings.concatenate({"A: ", long, "\nContent-Length: 5\n"}, context.temp_allocator), true},
	}) {
		server_said(w, transmute([]u8)strings.concatenate({"HTTP/1.1 200 OK\r\n", c.fields, "\r\nhello"}, context.temp_allocator))
		r.at, r.count, r.header_left, r.stays = 0, 0, net.HEADER_BYTES_MOST, true
		head, problem := net.head_read(r)
		heard := string(r.head[:r.head_count])
		testing.expectf(t, problem == "" && head.length == 5 && heard == c.heard && r.stays == c.stays, "%q: %s, %d, %q, %v", c.fields[:min(len(c.fields), 60)], problem, head.length, heard[:min(len(heard), 60)], r.stays)
	}
}
