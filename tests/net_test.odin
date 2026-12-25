package tests

import "base:intrinsics"
import "core:slice"
import "core:strings"
import "core:testing"
import "../userspace/lib/ipc"
import "../userspace/programs/net"
import "lib:crypto/cipher"
import "lib:h2"
import "lib:url"

/*
The network service without a card, a kernel, or anything that waits: the test takes the place of its main loop and of the
server. What it sends is read from the ring of the connection, and what the server says goes in as TCP segments.
*/

@(private="file")
SERVER_ADDRESS :: net.Address{10 = 0xFF, 11 = 0xFF, 12 = 192, 13 = 0, 14 = 2, 15 = 1}
@(private="file")
OUR_ADDRESS :: net.Address{10 = 0xFF, 11 = 0xFF, 12 = 192, 13 = 0, 14 = 2, 15 = 2}

Net_World :: struct {
	start: ipc.Start,
	card:  ipc.Net_Card,
	bytes: net.Buffers,
	c:     ^net.Connection,
	// The server's side
	seq:   u32, // of the next byte that it sends
	taken: u32, // of the first byte that it has not seen
}

// One connection that is open, with the network up or not
@(private="file")
net_begin :: proc(up := true) -> ^Net_World {
	w := new(Net_World)
	w.start.clock.khz = 1_000_000
	ipc.g_start = &w.start
	net_time_set(w, 1_000_000)
	net.g_card, net.g_up, net.g_sent, net.g_job = &w.card, up, 0, nil
	w.c = &net.g_connections[0]
	w.seq, w.taken = 5000, 1000
	w.c^ = {
		buffers = &w.bytes, state = .Open, from = OUR_ADDRESS, to = SERVER_ADDRESS, port = 40000, peer = 443, mss = 1460,
		una = 1000, next = 1000, high = 1000, in_next = 5000, in_edge = 5000 + net.IN_BYTES, window = 65535, window_seq = 5000,
		window_ack = 1000, congestion = net.OUT_BYTES, slow = max(u32), timeout = net.SECOND,
	}
	return w
}

@(private="file")
net_end :: proc(w: ^Net_World) {
	w.c^ = {}
	ipc.g_start, net.g_card, net.g_up, net.g_sent = nil, nil, false, 0
	free(w)
}

@(private="file")
net_time_set :: proc(w: ^Net_World, us: u64) {
	w.start.clock.start = u64(intrinsics.read_cycle_counter()) - us * (w.start.clock.khz / 1000)
}

// The server acknowledges all up to `taken` and says how much it takes after that, maybe with data.
@(private="file")
net_server_says :: proc(w: ^Net_World, window: u16, data: []u8 = nil) {
	segment := make([]u8, size_of(net.Tcp) + len(data), context.temp_allocator)
	(^net.Tcp)(raw_data(segment))^ = {
		from = 443, to = 40000, sequence = u32be(w.seq), ack = u32be(w.taken), words = 5 << 4, flags = net.ACK, window = u16be(window),
	}
	copy(segment[size_of(net.Tcp):], data)
	net.tcp_in(SERVER_ADDRESS, OUR_ADDRESS, segment)
	w.seq += u32(len(data))
}

// Takes up to `most` of the bytes that we have sent.
@(private="file")
net_server_takes :: proc(w: ^Net_World, most: int, into: ^[dynamic]u8) {
	for _ in 0 ..< min(most, int(w.c.next - w.taken)) {
		append(into, w.bytes.out_bytes[(w.c.out_first + w.taken - w.c.una) % net.OUT_BYTES])
		w.taken += 1
	}
}

/*
A body over HTTP/2, larger than all that lies on its way, to a server that takes it slowly and stops now and then. The main
loop sends most of it, where there is no job. All of it has to arrive, in order.
https://www.rfc-editor.org/rfc/rfc9113.html#section-5.2
*/
@(test)
net_uploads_over_http2 :: proc(t: ^testing.T) {
	w := net_begin()
	defer net_end(w)
	dice: Dice
	s := new(net.Session)
	defer free(s)
	net.g_sessions[0] = s
	defer net.g_sessions[0] = nil
	s.state, s.c, s.users = .Open, w.c, 1
	s.tls.c = w.c
	server: net.Live
	from_server, to_server := roll_bytes(&dice, 32), roll_bytes(&dice, 32)
	for side in ([]^net.Traffic{&s.tls.out, &s.tls.in_, &server.out, &server.in_}) {
		theirs := side == &s.tls.in_ || side == &server.out
		testing.expect(t, cipher.key_set(&side.key, .Aes_256_Gcm, from_server if theirs else to_server))
		side.iv, side.on = u8(theirs), true
	}
	h2.begin(&s.h2)
	up := h2.stream_open(&s.h2, {method = "PUT", authority = "example.com", path = "/", ends = false}, make([]u8, 1024, context.temp_allocator), make([]u8, h2.WINDOW_BYTES, context.temp_allocator))
	testing.expect(t, up != nil)

	body := roll_bytes(&dice, 400_000)
	arrived := make([dynamic]u8, context.temp_allocator) // of the body
	sealed, plain := make([dynamic]u8, context.temp_allocator), make([dynamic]u8, context.temp_allocator)
	written, full, ended := 0, 0, false
	allowed := 65535 // https://www.rfc-editor.org/rfc/rfc9113.html#section-6.9.2
	greeted := false
	for step in 0 ..< 4000 {
		if ended {
			break
		}
		// What stream_body_send does in a job
		written += h2.stream_write(&s.h2, up, body[written:], true)
		net.session_flush(s)
		// And one turn of the main loop
		net.sessions_run()
		net.tcp_tick()
		testing.expect(t, w.c.out_count <= net.OUT_BYTES && s.state == .Open)
		full += 1 if net.OUT_BYTES - w.c.out_count < net.REPLY_BYTES else 0

		if step % 40 >= 30 {
			net_server_says(w, 0) // it is busy
			continue
		}
		net_server_takes(w, 1 + roll(&dice, 9000), &sealed)
		for len(sealed) >= 5 { // https://www.rfc-editor.org/rfc/rfc8446.html#section-5.2
			length := int(sealed[3]) << 8 | int(sealed[4])
			if len(sealed) < 5 + length {
				break
			}
			tag: [16]u8
			copy(tag[:], sealed[5 + length - 16:])
			nonce := server.in_.iv
			for b, i in transmute([8]u8)u64be(server.in_.count) {
				nonce[4 + i] ~= b
			}
			server.in_.count += 1
			data := sealed[5:][:length - 16]
			if !testing.expect(t, cipher.open(&server.in_.key, nonce, sealed[:5], data, tag)) {
				return
			}
			testing.expect(t, data[len(data) - 1] == u8(net.Content.Data))
			append(&plain, ..data[:len(data) - 1])
			remove_range(&sealed, 0, 5 + length)
		}
		if !greeted && len(plain) >= len(h2.PREFACE) {
			testing.expect(t, string(plain[:len(h2.PREFACE)]) == h2.PREFACE)
			remove_range(&plain, 0, len(h2.PREFACE))
			greeted = true
		}
		more := 0
		for greeted && len(plain) >= 9 { // https://www.rfc-editor.org/rfc/rfc9113.html#section-4.1
			length := int(plain[0]) << 16 | int(plain[1]) << 8 | int(plain[2])
			if len(plain) < 9 + length {
				break
			}
			if h2.Frame(plain[3]) == .Data {
				append(&arrived, ..plain[9:][:length])
				more += length
				ended = plain[4] & h2.END_STREAM != 0
			}
			remove_range(&plain, 0, 9 + length)
		}
		testing.expect(t, len(arrived) <= allowed, "more than the window allows")
		if step == 0 || more > 0 && !ended {
			allowed += more
			said := h2_frame(.Settings, 0, 0, nil) if step == 0 else nil
			if more > 0 {
				add := []u8{u8(more >> 24), u8(more >> 16), u8(more >> 8), u8(more)}
				said = slice.concatenate([][]u8{said, h2_frame(.Window_Update, 0, 0, add), h2_frame(.Window_Update, 0, 1, add)}, context.temp_allocator)
			}
			record: [256]u8
			net_server_says(w, 65535, net.record_seal(&server, record[:], .Data, said))
		} else {
			net_server_says(w, 65535)
		}
	}
	testing.expect(t, ended && s.tls.problem == "" && !s.h2.failed)
	testing.expect(t, slice.equal(arrived[:], body))
	testing.expect(t, full > 10, "the ring was hardly ever full, so this has tested little")
}

// Runs what TCP does by itself, from one time that it wants to the next, for so long or until the connection is over.
@(private="file")
net_run :: proc(w: ^Net_World, from, until: u64) -> (at: u64, turns: int) {
	at = from
	for at < until && w.c.state != .Failed && w.c.state != .Free && turns < 5000 {
		net_time_set(w, at)
		due := net.tcp_tick()
		turns += 1
		if due == 0 {
			break
		}
		at = max(due, at + 1)
	}
	return
}

/*
While a wireless network is gone nothing can be sent, and that counts as lost: TCP tries again at longer and longer
intervals and gives up in the end. https://www.rfc-editor.org/rfc/rfc6298.html#section-5
*/
@(test)
net_gives_up_without_a_network :: proc(t: ^testing.T) {
	w := net_begin(up = false)
	defer net_end(w)
	BEGIN :: 1_000_000
	testing.expect(t, net.tcp_queue(w.c, {1, 2, 3}) == 3)
	at, turns := net_run(w, BEGIN, 1000 * net.SECOND)
	testing.expectf(t, w.c.state == .Failed && w.c.problem == "The host does not answer", "%v", w.c.state)
	testing.expectf(t, turns < 3 * net.TRIES_MOST, "%d turns", turns)
	testing.expectf(t, at - BEGIN > 100 * net.SECOND && at - BEGIN < 400 * net.SECOND, "after %d s", (at - BEGIN) / net.SECOND)

	// One that is being opened gives up sooner.
	net_time_set(w, BEGIN)
	w.c.state, w.c.tries, w.c.due, w.c.timeout, w.c.out_count, w.c.held = .Opening, 0, 0, net.SECOND, 0, false
	w.c.una, w.c.next, w.c.high = 1000, 1000, 1000
	net.tcp_output(w.c)
	at, turns = net_run(w, BEGIN, 1000 * net.SECOND)
	testing.expectf(t, w.c.state == .Failed && turns < 10 && at - BEGIN < 30 * net.SECOND, "%v after %d s and %d turns", w.c.state, (at - BEGIN) / net.SECOND, turns)
}

// Once the network is back, what waits goes out soon, and not after the long interval that was next.
@(test)
net_goes_on_when_the_network_is_back :: proc(t: ^testing.T) {
	w := net_begin(up = false)
	defer net_end(w)
	net.tcp_queue(w.c, {1, 2, 3})
	net_run(w, 1_000_000, 40 * net.SECOND)
	testing.expect(t, w.c.state == .Open && w.c.due > 60 * net.SECOND && w.c.tries > 3)
	net.g_up = true
	net_time_set(w, 41 * net.SECOND)
	due := net.tcp_tick()
	testing.expectf(t, w.c.tries == 1 && w.c.next == w.c.una + 3 && due <= 44 * net.SECOND, "%d tries, next at %d ms", w.c.tries, due / 1000)
	w.taken = w.c.next
	net_server_says(w, 65535)
	testing.expect(t, w.c.out_count == 0 && w.c.due == 0)
}

// If only the card is behind, it is asked again soon, for as long as the connection lives and no longer.
@(test)
net_waits_for_the_card :: proc(t: ^testing.T) {
	w := net_begin()
	defer net_end(w)
	net.g_sent = ipc.SLOTS // none of which the card has taken
	net.tcp_queue(w.c, {1, 2, 3})
	testing.expect(t, w.c.held && w.c.next == w.c.una)
	net_time_set(w, 2_000_000)
	due := net.tcp_tick()
	testing.expect(t, w.c.held && due > 2_000_000 && due < 2_000_000 + 2 * net.HELD_US)
	w.card.sent_read.count = ipc.SLOTS
	net.tcp_tick()
	testing.expect(t, !w.c.held && w.c.next == w.c.una + 3)

	for how in 0 ..< 3 {
		w.card.sent_read.count = 0
		w.c.state, w.c.held, w.c.due, w.c.until = .Open, false, 0, 0
		net.tcp_queue(w.c, {4})
		testing.expect(t, w.c.held)
		switch how {
		case 0: net.tcp_abort(w.c)
		case 1: net.tcp_fail(w.c, "It broke")
		case 2: w.c.finished, w.c.until = true, 1 // its time is over
		}
		next := w.c.next
		w.card.sent_read.count = 1 if how == 1 else 0
		testing.expectf(t, net.tcp_tick() == 0 && !w.c.held && w.c.next == next, "%d: %v, held %v", how, w.c.state, w.c.held)
		w.c.finished = false
	}
}

/*
What a page from the internet can reach. Each range is tried at its first and last address, and just outside, where the next
one is something else. https://www.rfc-editor.org/rfc/rfc6890.html#section-2.2
*/
@(test)
net_knows_what_is_public :: proc(t: ^testing.T) {
	Case :: struct {
		text:  string,
		place: net.Place,
	}
	for c in ([]Case {
		{"0.0.0.0", .Other}, {"0.255.255.255", .Other}, {"1.0.0.0", .Public},
		{"9.255.255.255", .Public}, {"10.0.0.0", .Home}, {"10.255.255.255", .Home}, {"11.0.0.0", .Public},
		{"100.63.255.255", .Public}, {"100.64.0.0", .Other}, {"100.127.255.255", .Other}, {"100.128.0.0", .Public},
		{"126.255.255.255", .Public}, {"127.0.0.1", .Home}, {"127.255.255.255", .Home}, {"128.0.0.0", .Public},
		{"169.253.255.255", .Public}, {"169.254.0.0", .Home}, {"169.254.255.255", .Home}, {"169.255.0.0", .Public},
		{"172.15.255.255", .Public}, {"172.16.0.0", .Home}, {"172.31.255.255", .Home}, {"172.32.0.0", .Public},
		{"191.255.255.255", .Public}, {"192.0.0.0", .Other}, {"192.0.0.255", .Other}, {"192.0.1.0", .Public},
		{"192.0.2.0", .Other}, {"192.0.2.255", .Other}, {"192.0.3.0", .Public}, {"192.88.99.1", .Other},
		{"192.167.255.255", .Public}, {"192.168.0.0", .Home}, {"192.168.255.255", .Home}, {"192.169.0.0", .Public},
		{"198.17.255.255", .Public}, {"198.18.0.0", .Other}, {"198.19.255.255", .Other}, {"198.20.0.0", .Public},
		{"198.51.99.255", .Public}, {"198.51.100.0", .Other}, {"198.51.100.255", .Other}, {"198.51.101.0", .Public},
		{"203.0.112.255", .Public}, {"203.0.113.0", .Other}, {"203.0.113.255", .Other}, {"203.0.114.0", .Public},
		{"223.255.255.255", .Public}, {"224.0.0.0", .Other}, {"239.255.255.255", .Other}, {"240.0.0.0", .Other}, {"255.255.255.255", .Other},
		{"::", .Other}, {"::1", .Home}, {"::2", .Other}, {"::7f00:1", .Other}, {"::ffff:7f00:1", .Home}, {"::ffff:c0a8:101", .Home}, {"::ffff:808:808", .Public},
		{"64:ff9b::c0a8:101", .Home}, {"64:ff9b::808:808", .Public}, {"64:ff9b:1::808:808", .Other}, {"100::1", .Other},
		{"1fff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", .Other}, {"2001::1", .Other}, {"2001:1ff:ffff::1", .Other}, {"2001:200::", .Public},
		{"2001:db7:ffff::1", .Public}, {"2001:db8::1", .Other}, {"2001:db8:ffff:ffff::1", .Other}, {"2001:db9::", .Public},
		{"2001:ffff::1", .Public}, {"2002:c0a8:101::1", .Other}, {"2002:808:808::1", .Other}, {"2003::", .Public}, {"3fff:ffff:ffff::1", .Public}, {"4000::", .Other},
		{"fbff:ffff::1", .Other}, {"fc00::", .Home}, {"fdff:ffff:ffff:ffff:ffff:ffff:ffff:ffff", .Home}, {"fe00::", .Other},
		{"fe7f::1", .Other}, {"fe80::1", .Home}, {"febf:ffff::1", .Home}, {"fec0::1", .Other}, {"ff02::1", .Other},
	}) {
		a, ok := net.address_parse(c.text)
		testing.expectf(t, ok && net.place_of(a) == c.place, "%s: %v", c.text, net.place_of(a))
	}
}

/*
A request that is only for the internet neither connects to a host at home nor takes a connection to one that is there from
before, and another request does. That a host is at home can only be told by the link, too.
*/
@(test)
net_keeps_requests_from_home :: proc(t: ^testing.T) {
	w := net_begin()
	defer net_end(w)
	client: net.Client
	j, s := new(net.Job), new(net.Session)
	defer free(j)
	defer free(s)
	net.g_job, j.client = j, &client
	net.g_v4.address, net.g_v4.mask, net.g_v4.router = {192, 0, 2, 2}, {255, 255, 255, 0}, {192, 0, 2, 9}
	net.g_v6.address = {0 = 0x2A, 1 = 0x00, 7 = 5, 15 = 7}
	defer net.g_job, net.g_v4, net.g_v6, net.g_sessions[0], net.g_idle[0] = nil, {}, {}, nil, {}

	at_home, away := net.Address{0 = 0x2A, 1 = 0x00, 7 = 5, 15 = 8}, net.Address{0 = 0x2A, 1 = 0x00, 7 = 6, 15 = 8}
	testing.expect(t, net.place_of(at_home) == .Public && net.place_now(at_home) == .Home && net.place_now(away) == .Public)

	server: net.Server
	live: net.Live
	net.server_set(&server, "h.example", 80, false)
	s.server = server
	for near in ([2]bool{true, false}) {
		// The one on our link, and one beyond the router, to which the way is the same
		w.c.to = net.mapped({192, 0, 2, 1} if near else {8, 8, 8, 8})
		for is_public in ([2]bool{true, false}) {
			j.is_public = is_public
			allowed := !(near && is_public)
			net.g_idle[0] = {c = w.c, server = server, until = max(u64)}
			testing.expect(t, (net.idle_take(&server, &live) == w.c) == allowed)
			net.g_idle[0] = {}
			s.state, s.c, s.heard = .Open, w.c, net.now()
			net.g_sessions[0] = s
			testing.expect(t, (net.session_find(&server, true) == s) == allowed)
			testing.expect(t, s.state == .Open) // it is still there for others
			net.g_sessions[0] = nil
		}
	}

	j.is_public = true
	for host in ([?]string{"192.0.2.1", "127.0.0.1", "10.1.2.3", "::ffff:192.168.1.1", "::ffff:c0a8:101", "64:ff9b::a00:1", "fe80::1", "fd00::1", "::1", "2a00:0:0:5::8"}) {
		if _, ok := net.address_parse(host); !ok { // then it is asked for as a name, and what comes is looked at
			continue
		}
		c, problem := net.host_connect(host, 80)
		testing.expectf(t, c == nil && problem == net.NOT_PUBLIC, "%s: %s", host, problem)
	}
	testing.expect(t, net.g_sent == 0) // not even a question who has that address
}

/*
A connection is kept for the next request only if there is no doubt where this answer ends. One with both a length and
chunks may be two answers to somebody on the way, and the second one would be taken for that of the next request.
https://www.rfc-editor.org/rfc/rfc9112.html#section-6.3
*/
@(test)
net_keeps_only_clear_connections :: proc(t: ^testing.T) {
	CHUNKED :: "Transfer-Encoding: chunked\r\n"
	Case :: struct {
		version, fields, body: string,
		kept:                  bool,
	}
	for c in ([]Case {
		{"1.1", "Content-Length: 5\r\n", "hello", true},
		{"1.1", CHUNKED, "5\r\nhello\r\n0\r\n\r\n", true},
		{"1.1", CHUNKED + "Content-Length: 5\r\n", "5\r\nhello\r\n0\r\n\r\n", false},
		{"1.1", "Content-Length: 15\r\n" + CHUNKED, "5\r\nhello\r\n0\r\n\r\n", false},
		{"1.1", "Content-Length: 0\r\n" + CHUNKED, "0\r\n\r\n", false},
		{"1.1", CHUNKED + CHUNKED, "5\r\nhello\r\n0\r\n\r\n", false}, // twice means nothing. RFC 9112, 6.1
		{"1.1", "Content-Length: 5\r\nConnection: close\r\n", "hello", false},
		{"1.0", "Content-Length: 5\r\n", "hello", false},
	}) {
		w := net_begin()
		defer net_end(w)
		j := new(net.Job)
		defer free(j)
		net.g_job, net.g_tls = j, &j.tls
		defer net.g_job, net.g_tls = nil, nil
		j.request.follow = true
		r := &j.response
		r.c = w.c
		net.server_set(&r.server, "h.example", 80, false)
		net_server_says(w, 65535, transmute([]u8)strings.concatenate({"HTTP/", c.version, " 302 Moved\r\nLocation: /next\r\n", c.fields, "\r\n", c.body}, context.temp_allocator))
		to, _ := url.parse("http://h.example/")
		problem, leads, status := net.exchange(r, to, "http://h.example/", false)
		if c.fields != CHUNKED + CHUNKED {
			testing.expectf(t, problem == "" && leads == "/next" && status == 302, "%s: %s", c.fields, problem)
		}
		kept := false
		for &i in net.g_idle {
			kept ||= i.c != nil
			i = {}
		}
		testing.expectf(t, kept == c.kept, "HTTP/%s, %s: kept %v", c.version, c.fields, kept)
	}
}
