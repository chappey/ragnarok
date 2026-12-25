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
import "lib:websocket"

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
net_begin :: proc(up := true) -> ^Net_World {
	w := new(Net_World)
	w.start.clock.khz = 1_000_000_000 // so fast that the time almost stands still, however long the test is held up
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

net_end :: proc(w: ^Net_World) {
	w.c^ = {}
	ipc.g_start, net.g_card, net.g_up, net.g_sent = nil, nil, false, 0
	free(w)
}

net_time_set :: proc(w: ^Net_World, us: u64) {
	w.start.clock.start = u64(intrinsics.read_cycle_counter()) - us * (w.start.clock.khz / 1000)
}

// The server acknowledges all up to `taken` and says how much it takes after that, maybe with data.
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
	count := min(most, int(w.c.next - w.taken)) // first, as a range looks at its end on each turn
	for _ in 0 ..< count {
		append(into, w.bytes.out_bytes[(w.c.out_first + w.taken - w.c.una) % net.OUT_BYTES])
		w.taken += 1
	}
}

// What segment_send says about the window, as nothing gets out here without a route.
@(private="file")
net_window_tell :: proc(w: ^Net_World) {
	if w.c.ack_due {
		w.c.in_edge, w.c.ack_due = w.c.in_next + net.IN_BYTES - w.c.in_count, false
	}
}

// Gives both sides the same keys, as after a handshake.
@(private="file")
net_keys_share :: proc(t: ^testing.T, dice: ^Dice, ours, server: ^net.Live) {
	from_server, to_server := roll_bytes(dice, 32), roll_bytes(dice, 32)
	for side in ([]^net.Traffic{&ours.out, &ours.in_, &server.out, &server.in_}) {
		theirs := side == &ours.in_ || side == &server.out
		testing.expect(t, cipher.key_set(&side.key, .Aes_256_Gcm, from_server if theirs else to_server))
		side.iv, side.on = u8(theirs), true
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
	net_keys_share(t, &dice, &s.tls, &server)
	h2.begin(&s.h2)
	up := h2.stream_open(&s.h2, {method = "PUT", authority = "example.com", path = "/", ends = false}, make([]u8, 1024, context.temp_allocator), make([]u8, h2.WINDOW_BYTES, context.temp_allocator))
	testing.expect(t, up != nil)

	body := roll_bytes(&dice, 600_000)
	arrived := make([dynamic]u8, context.temp_allocator) // of the body
	sealed, plain := make([dynamic]u8, context.temp_allocator), make([dynamic]u8, context.temp_allocator)
	written, full, ended := 0, 0, false
	allowed := 65535 // https://www.rfc-editor.org/rfc/rfc9113.html#section-6.9.2
	MORE :: 2 * net.OUT_BYTES // or that would be all that ever waits here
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
			said: []u8
			if step == 0 {
				allowed += MORE
				all, add := u32be(65535 + MORE), u32be(MORE)
				settings := slice.concatenate([][]u8{{0, 4}, slice.bytes_from_ptr(&all, 4)}, context.temp_allocator) // section 6.5.2
				said = slice.concatenate([][]u8{h2_frame(.Settings, 0, 0, settings), h2_frame(.Window_Update, 0, 0, slice.bytes_from_ptr(&add, 4))}, context.temp_allocator)
			}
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
		r := &j.response
		r.c = w.c
		net.server_set(&r.server, "h.example", 80, false)
		net_server_says(w, 65535, transmute([]u8)strings.concatenate({"HTTP/", c.version, " 302 Moved\r\nLocation: /next\r\n", c.fields, "\r\n", c.body}, context.temp_allocator))
		to, _ := url.parse("http://h.example/")
		problem, leads, status := net.exchange(r, to, "http://h.example/", true)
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

/*
A secure stream while its client asks for what there is: only whole records are opened, whatever pieces they come in, and
the client is told only of what it can have, or it would ask for ever. The other side has to say that it is done, as
anybody on the way can cut the connection. https://www.rfc-editor.org/rfc/rfc8446.html#section-6.1
*/
@(test)
net_streams_are_secure :: proc(t: ^testing.T) {
	dice: Dice
	End :: enum {Said, Cut, Changed, Too_Long}
	for how in End {
		w := net_begin()
		defer net_end(w)
		tls := new(net.Tls)
		defer free(tls)
		server: net.Live
		net_keys_share(t, &dice, tls, &server)
		tls.c, tls.steady = w.c, true
		client := net.Client{stream = w.c, tls = tls}
		into := make([]u8, 1500, context.temp_allocator)
		sealed := make([]u8, net.RECORD_BYTES_MOST + 22, context.temp_allocator)

		// What the server says, in pieces of any size, some records empty
		said, heard := make([dynamic]u8, context.temp_allocator), make([dynamic]u8, context.temp_allocator)
		for _ in 0 ..< 60 {
			data := roll_bytes(&dice, roll(&dice, 6000) if roll(&dice, 5) > 0 else 0)
			append(&said, ..data)
			for rest := net.record_seal(&server, sealed, .Data, data); len(rest) > 0; {
				n := min(len(rest), 1 + roll(&dice, 1400))
				net_server_says(w, 65535, rest[:n])
				rest = rest[n:]
				for {
					news := net.stream_has_news(&client)
					count, end := net.stream_take(&client, into)
					append(&heard, ..into[:count])
					testing.expect(t, end == .None && (news || count == 0))
					if count == 0 {
						break
					}
				}
				testing.expect(t, !net.stream_has_news(&client))
			}
		}
		testing.expect(t, slice.equal(said[:], heard[:]) && len(said) > 100_000)

		// What the client says, as much as fits, which leaves room for TLS itself
		data, got := roll_bytes(&dice, 3 * net.OUT_BYTES), make([dynamic]u8, context.temp_allocator)
		out := make([dynamic]u8, context.temp_allocator)
		full := false
		for sent := 0; len(got) < len(data); {
			sent += net.stream_put(&client, data[sent:])
			testing.expect(t, net.OUT_BYTES - w.c.out_count >= net.REPLY_BYTES)
			if sent < len(data) && !full { // a record that may want an answer waits until there is room, and nobody is told
				full = true
				before := w.c.out_count
				w.c.out_count = net.OUT_BYTES - net.REPLY_BYTES + 1
				net_server_says(w, 65535, net.record_seal(&server, sealed, .Data, {7}))
				testing.expect(t, !net.stream_has_news(&client))
				count, end := net.stream_take(&client, into)
				testing.expect(t, count == 0 && end == .None)
				w.c.out_count = before
				testing.expect(t, net.stream_has_news(&client))
				count, _ = net.stream_take(&client, into)
				testing.expect(t, count == 1 && into[0] == 7)
			}
			net_server_takes(w, 5000, &out)
			net_server_says(w, 65535)
			for len(out) >= 5 {
				length := int(out[3]) << 8 | int(out[4])
				if len(out) < 5 + length {
					break
				}
				tag: [16]u8
				copy(tag[:], out[5 + length - 16:])
				testing.expect(t, cipher.open(&server.in_.key, net.nonce_next(&server.in_), out[:5], out[5:][:length - 16], tag))
				testing.expect(t, out[5 + length - 17] == u8(net.Content.Data))
				append(&got, ..out[5:][:length - 17])
				remove_range(&out, 0, 5 + length)
			}
		}
		testing.expect(t, full && slice.equal(data, got[:]))

		// The end, behind some last words
		net_server_says(w, 65535, net.record_seal(&server, sealed, .Data, {1, 2, 3}))
		switch how {
		case .Said:
			net_server_says(w, 65535, net.record_seal(&server, sealed, .Alert, {1, 0}))
		case .Cut: // in the middle of a record
			net_server_says(w, 65535, net.record_seal(&server, sealed, .Data, {4, 5, 6})[:10])
			w.c.peer_finished = true
		case .Changed:
			record := net.record_seal(&server, sealed, .Data, {4, 5, 6})
			record[6] ~= 1
			net_server_says(w, 65535, record)
		case .Too_Long:
			net_server_says(w, 65535, {23, 3, 3, 0xFF, 0xFF})
		}
		testing.expect(t, net.stream_has_news(&client))
		count, end := net.stream_take(&client, into)
		testing.expect(t, count == 3 && end == .None)
		for _ in 0 ..< 2 { // and it stays so
			testing.expect(t, net.stream_has_news(&client))
			count, end = net.stream_take(&client, into)
			testing.expectf(t, count == 0 && end == (.Done if how == .Said else .Broken) && (tls.problem == "") == (how == .Said), "%v: %v, %s", how, end, tls.problem)
		}
	}
}

// An answer that says that there is nothing ends with its header, and nobody waits for a page behind it.
// https://www.rfc-editor.org/rfc/rfc9112.html#section-6.3
@(test)
net_knows_when_there_is_no_page :: proc(t: ^testing.T) {
	w := net_begin()
	defer net_end(w)
	j := new(net.Job)
	defer free(j)
	net.g_job, net.g_tls = j, &j.tls
	defer net.g_job, net.g_tls = nil, nil
	r := &j.response
	net.server_set(&r.server, "h.example", 80, false)
	to, _ := url.parse("http://h.example/")
	for fields in ([?]string{"", "Content-Length: 5\r\n"}) {
		r.c = w.c
		net_server_says(w, 65535, transmute([]u8)strings.concatenate({"HTTP/1.1 204 No Content\r\n", fields, "\r\n"}, context.temp_allocator))
		problem, _, status := net.exchange(r, to, "http://h.example/", true)
		testing.expectf(t, problem == "" && status == 204 && net.g_idle[0].c == w.c, "%d, %s: %s", status, fields, problem)
		net.g_idle[0] = {}
	}
}

/*
A name server that a router tells of is used for as long as that says, and only its own end takes it away.
https://www.rfc-editor.org/rfc/rfc8106.html#section-6.2
*/
@(test)
net_forgets_name_servers :: proc(t: ^testing.T) {
	w := net_begin()
	defer net_end(w)
	defer net.g_v6 = {}
	says :: proc(server: net.Address, seconds: u32be) {
		body: [16 + 24]u8
		body[0], body[16], body[17] = net.ROUTER_ADVERTISE, 25, 3
		(^u32be)(&body[20])^ = seconds
		server := server
		copy(body[24:], server[:])
		net.router_in({0 = 0xFE, 1 = 0x80, 15 = 1}, body[:])
	}
	one, other := net.Address{0 = 0x2A, 15 = 1}, net.Address{0 = 0x2A, 15 = 2}
	net.g_v6.solicits, net.g_v6.router = net.SOLICITS_MOST, one // so that nothing is asked for
	look :: proc(w: ^Net_World, second: u64) -> net.Address {
		net_time_set(w, second * net.SECOND)
		net.g_v6.due = 0
		net.router_tick()
		return net.g_v6.dns
	}
	net_time_set(w, 10 * net.SECOND)
	says(one, 30)
	testing.expect(t, look(w, 39) == one && net.g_v6.due <= 41 * net.SECOND)
	says(one, 30) // again, which counts from now
	testing.expect(t, look(w, 60) == one)
	testing.expect(t, look(w, 70) == {} && look(w, 71) == {})
	says(one, 1000)
	says(other, 0) // not the one that we have
	testing.expect(t, look(w, 72) == one)
	says(other, 1000)
	testing.expect(t, look(w, 73) == other)
	says(other, 0)
	testing.expect(t, look(w, 74) == {})
	says(one, max(u32be)) // for ever
	testing.expect(t, look(w, 1_000_000) == one)
}

// -- WebSockets --

// One over the connection of the world, without TLS
@(private="file")
net_socket_begin :: proc(w: ^Net_World) -> ^net.Client {
	c := &net.g_clients[0]
	c^ = {stream = w.c, socket = new(net.Socket, context.temp_allocator)}
	return c
}

@(private="file")
Client_Frame :: struct {
	op:    websocket.Op,
	final: bool,
	data:  []u8,
}

// The frames in what a client has sent. All have to be whole and masked, each in its own way.
// https://www.rfc-editor.org/rfc/rfc6455.html#section-5.3
@(private="file")
net_frames_read :: proc(t: ^testing.T, sent: []u8, masks: ^map[u32]bool) -> []Client_Frame {
	frames := make([dynamic]Client_Frame, context.temp_allocator)
	for rest := sent; len(rest) > 0; {
		testing.expect(t, rest[1] & 0x80 != 0)
		length, at := int(rest[1] & 0x7F), 2
		if length == 126 {
			length, at = int(rest[2]) << 8 | int(rest[3]), 4
		}
		mask := rest[at:][:4]
		masks[(^u32)(raw_data(mask))^] = true
		data := slice.clone(rest[at + 4:][:length], context.temp_allocator)
		for &b, i in data {
			b ~= mask[i % 4]
		}
		append(&frames, Client_Frame{websocket.Op(rest[0] & 0x0F), rest[0] & 0x80 != 0, data})
		rest = rest[at + 4 + length:]
	}
	return frames[:]
}

/*
A client that takes nothing keeps the server from sending more. Then it gets all of it in order, while the pings between
the parts are answered without it, and what it sends itself is cut where the connection has no more room.
https://www.rfc-editor.org/rfc/rfc6455.html#section-5.4
*/
@(test)
net_socket_carries_messages :: proc(t: ^testing.T) {
	w := net_begin()
	defer net_end(w)
	c := net_socket_begin(w)
	defer c^ = {}
	dice: Dice

	message := roll_bytes(&dice, 600_000)
	frames := make([dynamic]u8, context.temp_allocator)
	pings := 0
	for at := 0; at < len(message); {
		n := min(1000 + roll(&dice, 40_000), len(message) - at)
		append(&frames, (2 if at == 0 else 0) | (0x80 if at + n == len(message) else 0))
		testing.expect(t, n >= 126) // or the length would have to be written in another way
		append(&frames, 126, u8(n >> 8), u8(n))
		append(&frames, ..message[at:][:n])
		at += n
		append(&frames, 0x89, 1, u8(pings))
		pings += 1
	}
	// It takes nothing: the window closes, and nothing more is kept than that and what is next.
	sent := 0
	for _ in 0 ..< 2000 {
		room := int(w.c.in_edge - w.seq)
		n := min(1400, room, len(frames) - sent)
		if n > 0 {
			net_server_says(w, 65535, frames[sent:][:n])
			sent += n
		}
		net.socket_step(c)
		net_window_tell(w)
	}
	testing.expect(t, sent < net.IN_BYTES + size_of(c.socket.bytes) + 1 && sent > net.IN_BYTES / 2)
	testing.expect(t, net.socket_has_news(c.socket))

	got, out := make([dynamic]u8, context.temp_allocator), make([dynamic]u8, context.temp_allocator)
	into := make([]u8, 65536, context.temp_allocator)
	ended := false
	for _ in 0 ..< 5000 {
		count, is_last := net.socket_take(c, into[:1 + roll(&dice, len(into))])
		append(&got, ..into[:count])
		ended ||= is_last
		net_window_tell(w)
		n := min(1400, int(w.c.in_edge - w.seq), len(frames) - sent)
		net_server_takes(w, 65535, &out)
		net_server_says(w, 65535, frames[sent:][:max(n, 0)])
		sent += max(n, 0)
		net.socket_step(c)
		if ended && sent == len(frames) {
			break
		}
	}
	net_server_takes(w, 65535, &out)
	testing.expect(t, ended && slice.equal(got[:], message))
	masks := make(map[u32]bool, context.temp_allocator)
	pongs := net_frames_read(t, out[:], &masks)
	testing.expect(t, len(pongs) > 0 && len(pongs) <= pings)
	last := -1
	for p in pongs {
		testing.expect(t, p.op == .Pong && p.final && len(p.data) == 1 && int(p.data[0]) > last)
		last = int(p.data[0])
	}
	testing.expect_value(t, last, pings - 1)

	// The other way
	clear(&out)
	body := roll_bytes(&dice, 3 * net.OUT_BYTES)
	written, waited := 0, 0
	for _ in 0 ..< 5000 {
		if written < len(body) {
			n := min(65536, len(body) - written)
			taken, _ := net.socket_put(c, .Binary, body[written:][:n], written + n == len(body))
			written += taken
			waited += 1 if taken < n else 0
			// A Pong and a Close still fit, each with a header of 6 bytes. https://www.rfc-editor.org/rfc/rfc6455.html#section-5.5
			testing.expect(t, w.c.out_count + net.STREAM_ROOM + 2 * (125 + 6) <= net.OUT_BYTES)
		}
		net_server_takes(w, 1 + roll(&dice, 9000), &out)
		net_server_says(w, 65535)
	}
	taken, was_sent := net.socket_put(c, .Text, nil, true) // an empty message is one, too
	testing.expect(t, taken == 0 && was_sent)
	net_server_takes(w, 65535, &out)
	clear(&masks)
	parts := net_frames_read(t, out[:], &masks)
	clear(&got)
	for p, i in parts[:len(parts) - 1] {
		testing.expect(t, p.op == (.Binary if i == 0 else .More) && p.final == (i == len(parts) - 2))
		append(&got, ..p.data)
	}
	testing.expect(t, waited > 0 && slice.equal(got[:], body) && len(masks) == len(parts))
	empty := parts[len(parts) - 1]
	testing.expect(t, empty.op == .Text && empty.final && len(empty.data) == 0)
}

// How one ends, and what each side hears of it. https://www.rfc-editor.org/rfc/rfc6455.html#section-7.1
@(test)
net_socket_closes :: proc(t: ^testing.T) {
	Case :: struct {
		we_begin:    bool,
		server:      string, // what it sends then
		heard:       string, // the message before the end
		code, sent:  websocket.Code, // that our program hears, and that the server does
		reason:      string,
	}
	for k in ([]Case{
		{false, "88 05 03 E8 62 79 65", "", .Normal, .Normal, "bye"},
		{false, "88 00", "", .No_Code, .None, ""},
		{false, "81 02 68 69 88 02 03 E9", "hi", .Leaving, .Leaving, ""},
		{true, "81 02 68 69 88 02 03 E8", "hi", .Normal, .Normal, ""},
		{true, "", "", .Lost, .Normal, "The server did not answer the Close frame"},
		{false, "83 00", "", .Lost, .Protocol, "The server sent a frame of a kind that there is not"},
		{false, "81 01 FF", "", .Lost, .Not_Text, "The server sent text that is not UTF-8"},
	}) {
		w := net_begin()
		defer net_end(w)
		c := net_socket_begin(w)
		defer c^ = {}
		s := c.socket
		if k.we_begin {
			net.socket_leave(c, .Normal, nil)
			testing.expect_value(t, net.socket_step(c) > 1_000_000, true) // it knows when to give up
		}
		net_server_says(w, 65535, unhex(k.server))
		if k.server != "" { // what comes behind the end counts for nothing
			for _ in 0 ..< 20 {
				net_server_says(w, 65535, make([]u8, 1400, context.temp_allocator))
			}
		}
		into: [64]u8
		count, is_last := net.socket_take(c, into[:])
		testing.expect(t, string(into[:count]) == k.heard && is_last == (k.heard != ""))
		net.socket_step(c)
		testing.expect_value(t, s.over, k.server != "")
		net_time_set(w, 1_000_000 + net.CLOSE_US + net.SECOND)
		net.socket_step(c)
		testing.expect(t, s.over && s.code == k.code && string(s.reason[:s.reason_count]) == k.reason)
		testing.expect(t, c.stream == nil && w.c.finished) // with FIN, and not cut off

		out := make([dynamic]u8, context.temp_allocator)
		net_server_takes(w, int(w.c.out_count), &out)
		masks := make(map[u32]bool, context.temp_allocator)
		frames := net_frames_read(t, out[:], &masks)
		if testing.expect(t, len(frames) == 1 && frames[0].op == .Close && frames[0].final) {
			data := frames[0].data
			testing.expect_value(t, websocket.Code(u16(data[0]) << 8 | u16(data[1])) if len(data) >= 2 else .None, k.sent)
		}
	}
	// A server that goes without a word
	w := net_begin()
	defer net_end(w)
	c := net_socket_begin(w)
	defer c^ = {}
	w.c.peer_finished = true
	net.socket_step(c)
	testing.expect(t, c.socket.over && c.socket.code == .Lost)
}

// https://www.rfc-editor.org/rfc/rfc6455.html#section-4.1, with the key of 1.3
@(test)
net_socket_checks_the_response :: proc(t: ^testing.T) {
	KEY   :: "dGhlIHNhbXBsZSBub25jZQ=="
	UP    :: "Upgrade: websocket\nConnection: Upgrade\n"
	RIGHT :: "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\n"
	ASKED :: "Origin: https://example.com\r\nSec-WebSocket-Protocol: chat, superchat\r\n"
	Case :: struct {
		answer, asked: string,
		good:          bool,
	}
	for k in ([]Case{
		{UP + RIGHT, "", true},
		{UP + RIGHT, ASKED, true},
		{"upgrade:  WebSocket \nconnection: keep-alive, UPGRADE\n" + RIGHT, "", true},
		{UP + RIGHT + "Sec-WebSocket-Protocol: superchat\n", ASKED, true},
		{RIGHT, "", false},
		{"Upgrade: websocket\n" + RIGHT, "", false},
		{"Connection: Upgrade\n" + RIGHT, "", false},
		{"Upgrade: h2c\nConnection: Upgrade\n" + RIGHT, "", false},
		{UP, "", false},
		{UP + "Sec-WebSocket-Accept: S3pPLMBiTxaQ9kYGzzhZRbK+xOo=\n", "", false},
		{UP + "Sec-WebSocket-Accept: " + KEY + "\n", "", false},
		{UP + RIGHT + RIGHT, "", false},
		{UP + RIGHT + "Sec-WebSocket-Extensions: permessage-deflate\n", "", false},
		{UP + RIGHT + "Sec-WebSocket-Protocol: chat\n", "", false},
		{UP + RIGHT + "Sec-WebSocket-Protocol: other\n", ASKED, false},
		{UP + RIGHT + "Sec-WebSocket-Protocol: Chat\n", ASKED, false},
		{UP + RIGHT + "Sec-WebSocket-Protocol: chat, superchat\n", ASKED, false},
		{UP + RIGHT + "Sec-WebSocket-Protocol: chat\nSec-WebSocket-Protocol: superchat\n", ASKED, false},
	}) {
		problem := net.response_check(k.answer, k.asked, KEY)
		testing.expectf(t, (problem == "") == k.good, "%q: %s", k.answer, problem)
	}
	for name in ([]string{"Sec-WebSocket-Key", "sec-websocket-version", "Sec-WebSocket-Extensions", "Upgrade", "Connection", "Host"}) {
		testing.expect(t, !net.fields_check(strings.concatenate({name, ": x\r\n"}, context.temp_allocator)))
	}
	testing.expect(t, net.fields_check(ASKED + "Cookie: a=b\r\n"))
	testing.expect(t, !net.fields_check("Origin: a\r\n\r\nGET / HTTP/1.1\r\n"))
}

// What net_begin has with a route, so that segments get into the ring of the card
@(private="file")
net_wire_begin :: proc() -> ^Net_World {
	w := net_begin()
	net.g_v4 = {address = {192, 0, 2, 2}, mask = {255, 255, 255, 0}}
	net.g_neighbors[0] = {address = SERVER_ADDRESS, known = true, fresh = max(u64), used = 1}
	w.c.sacks = true
	return w
}

@(private="file")
net_wire_end :: proc(w: ^Net_World) {
	net.g_v4, net.g_neighbors = {}, {}
	net_end(w)
}

Net_Segment :: struct {
	sequence, ack: u32,
	flags:         u8,
	options, data: []u8,
}

// Takes the next segment off the wire.
@(private="file")
net_segment_next :: proc(w: ^Net_World) -> (s: Net_Segment, ok: bool) {
	at := w.card.sent_read.count
	if at == net.g_sent {
		return
	}
	w.card.sent_read.count += 1
	frame := w.card.sent_data.slots[at % ipc.SLOTS][ipc.FRAME_AT:][:w.card.sent_lengths[at % ipc.SLOTS]]
	segment := frame[14 + 20:14 + int(frame[16]) << 8 + int(frame[17])]
	header := (^net.Tcp)(raw_data(segment))^
	start := int(header.words >> 4) * 4
	return {u32(header.sequence), u32(header.ack), header.flags, segment[size_of(net.Tcp):start], segment[start:]}, true
}

// The blocks of its option, which stands behind two that mean nothing
@(private="file")
net_blocks :: proc(s: Net_Segment) -> (blocks: [dynamic][2]u32) {
	blocks = make([dynamic][2]u32, context.temp_allocator)
	if len(s.options) >= 4 && s.options[2] == 5 {
		for i := 4; i < 2 + int(s.options[3]); i += 8 {
			pair := (^[2]u32be)(raw_data(s.options[i:]))^
			append(&blocks, [2]u32{u32(pair[0]), u32(pair[1])})
		}
	}
	return
}

/*
What we say about data behind a gap: the examples of https://www.rfc-editor.org/rfc/rfc2018.html#section-7, segments of 500
bytes from 5000 on, of which some are lost.
*/
@(test)
net_tells_what_came_early :: proc(t: ^testing.T) {
	Step :: struct {
		sequence, ack: u32,
		blocks:        [][2]u32,
	}
	examples := [][]Step{
		{{5000, 5500, {}}, {5500, 6000, {}}, {6000, 6500, {}}, {6500, 7000, {}}},
		{
			{5500, 5000, {{5500, 6000}}}, {6000, 5000, {{5500, 6500}}}, {6500, 5000, {{5500, 7000}}}, {7000, 5000, {{5500, 7500}}},
			{7500, 5000, {{5500, 8000}}}, {8000, 5000, {{5500, 8500}}}, {8500, 5000, {{5500, 9000}}},
		},
		{
			{5000, 5500, {}}, {6000, 5500, {{6000, 6500}}}, {7000, 5500, {{7000, 7500}, {6000, 6500}}},
			{8000, 5500, {{8000, 8500}, {7000, 7500}, {6000, 6500}}}, {6500, 5500, {{6000, 7500}, {8000, 8500}}},
			{5500, 7500, {{8000, 8500}}},
		},
	}
	for example, i in examples {
		w := net_wire_begin()
		defer net_wire_end(w)
		for step in example {
			w.seq = step.sequence
			net_server_says(w, 65535, make([]u8, 500, context.temp_allocator))
			net.tcp_acks_send()
			s, ok := net_segment_next(w)
			blocks := net_blocks(s)
			testing.expectf(t, ok && s.ack == step.ack && slice.equal(blocks[:], step.blocks), "%d, %d: %d %v", i, step.sequence, s.ack, blocks)
		}
	}
}

/*
A small segment is lost while more waits to be sent. What goes out again must not have more than went out before, or the
server acknowledges what we never sent as far as we know, and we would never believe it.
https://www.rfc-editor.org/rfc/rfc9293.html#section-3.10.7.4
*/
@(test)
net_sends_again_what_it_sent :: proc(t: ^testing.T) {
	for sacks in ([]bool{false, true}) {
		w := net_wire_begin()
		defer net_wire_end(w)
		w.c.sacks = sacks
		w.c.window = 100
		net.tcp_queue(w.c, make([]u8, 1000, context.temp_allocator))
		s, _ := net_segment_next(w)
		testing.expect(t, len(s.data) == 100 && w.c.high == 1100)
		w.c.finished = true
		w.c.recovering, w.c.first_due, w.c.recover, w.c.resent = true, true, 1100, 1000
		net.tcp_output(w.c)
		s, _ = net_segment_next(w)
		testing.expectf(t, s.sequence == 1000 && len(s.data) == 100 && s.flags & net.FIN == 0, "%d again, %x", len(s.data), s.flags)
	}
}

/*
A server that loses, doubles and mixes up what we send, and says what it has, truly or not. All has to arrive as it was
sent, and only a server that lies may get much of it twice.
*/
@(test)
net_fills_gaps :: proc(t: ^testing.T) {
	BYTES :: 300_000
	Server :: enum {
		Plain,
		Sacks,
		Lies,
	}
	dice: Dice
	for how in Server {
		w := net_wire_begin()
		defer net_wire_end(w)
		w.c.sacks = how != .Plain
		w.c.congestion = 4 * 1460
		body := roll_bytes(&dice, BYTES)
		arrived, has := make([]u8, BYTES, context.temp_allocator), make([]bool, BYTES + 1, context.temp_allocator)
		queued, lost, sent, timeouts := 0, 0, 0, 0
		at, idle := u64(1_000_000), 0
		for turn := 0; w.taken < 1000 + BYTES && turn < 20_000; turn += 1 {
			queued += net.tcp_queue(w.c, body[queued:])
			some := false
			for {
				s := net_segment_next(w) or_break
				some = true
				sent += len(s.data)
				if roll(&dice, 100) < 5 {
					lost += len(s.data)
					continue
				}
				from := int(s.sequence - 1000)
				if !testing.expect(t, from >= 0 && from + len(s.data) <= queued) {
					return
				}
				copy(arrived[from:], s.data)
				slice.fill(has[from:][:len(s.data)], true)
				for has[w.taken - 1000] {
					w.taken += 1
				}
				net_server_acks(w, has, from, &dice, how == .Lies)
				if roll(&dice, 20) == 0 {
					net_server_acks(w, has, from, &dice, how == .Lies)
				}
			}
			idle = 0 if some else idle + 1
			at += 20_000
			if idle > 0 { // nothing is on its way, so only the timer goes on
				timeouts += 1
				at += 2 * w.c.timeout
			}
			net_time_set(w, at)
			net.tcp_tick()
		}
		testing.expectf(t, w.taken == 1000 + BYTES && slice.equal(arrived, body), "%v: %d arrived", how, w.taken - 1000)
		if how == .Sacks {
			testing.expectf(t, sent - BYTES - lost < BYTES / 20 && timeouts < 10, "%d sent, %d lost, %d timeouts", sent, lost, timeouts)
		}
	}
}

// Acknowledges as RFC 2018 wants it, or with ranges that make no sense or that are not there.
@(private="file")
net_server_acks :: proc(w: ^Net_World, has: []bool, came: int, dice: ^Dice, lies: bool) {
	blocks := make([dynamic][2]u32be, context.temp_allocator)
	if lies {
		near := u32(roll(dice, 200_000)) - 50_000 + w.taken
		append(&blocks, [2]u32be{u32be(near), u32be(near + u32(roll(dice, 60_000)) - 20_000)}, [2]u32be{u32be(roll(dice, 1 << 32)), u32be(roll(dice, 1 << 32))})
	} else if w.c.sacks {
		for i := int(w.taken) - 1000; i < len(has); {
			for i < len(has) && !has[i] {
				i += 1
			}
			from := i
			for i < len(has) && has[i] {
				i += 1
			}
			if i > from {
				if came >= from && came < i {
					inject_at(&blocks, 0, [2]u32be{u32be(from + 1000), u32be(i + 1000)})
				} else {
					append(&blocks, [2]u32be{u32be(from + 1000), u32be(i + 1000)})
				}
			}
		}
	}
	count := min(len(blocks), 4)
	segment := make([]u8, size_of(net.Tcp) + (4 + 8 * count if count > 0 else 0), context.temp_allocator)
	(^net.Tcp)(raw_data(segment))^ = {
		from = 443, to = 40000, sequence = u32be(w.seq), ack = u32be(w.taken), words = u8(len(segment) / 4) << 4, flags = net.ACK, window = 65535,
	}
	if count > 0 {
		option := segment[size_of(net.Tcp):]
		copy(option, []u8{1, 1, 5, u8(2 + 8 * count)})
		copy(option[4:], slice.to_bytes(blocks[:count]))
	}
	net.tcp_in(SERVER_ADDRESS, OUR_ADDRESS, segment)
}

/*
What hosts say about an echo of ours: the reply, or a message with the start of what they did not pass on.
https://www.rfc-editor.org/rfc/rfc792.html and https://www.rfc-editor.org/rfc/rfc4443.html#section-3
*/
@(test)
net_hears_of_its_echoes :: proc(t: ^testing.T) {
	w := net_wire_begin()
	defer net_wire_end(w)
	j := new(net.Job)
	defer free(j)
	net.g_jobs[0] = j
	defer net.g_jobs[0] = nil
	j.sp, j.op = 1, .Ping // as one that waits
	ROUTER :: net.Address{0 = 0xFE, 1 = 0x80, 15 = 9}
	ip4 := "45 00 00 3C 00 00 00 00 01 01 00 00 C0 00 02 02 C6 33 64 07" // to 198.51.100.7
	ip6 := "60 00 00 00 00 28 3A 01" + "20 01 0D B8 00 00 00 00 00 00 00 00 00 00 00 02" + "20 01 0D B8 00 00 00 00 00 00 00 00 00 00 00 07"
	for k in ([]struct {
		is_v6:  bool,
		packet: string,
		result: ipc.Ping_Result, // Silent: it is not for us
	}{
		{false, "00 00 00 00 12 34 00 05", .Reply},
		{false, "00 00 00 00 12 34 00 06", .Silent},
		{false, "00 00 00 00 12 35 00 05", .Silent},
		{false, strings.concatenate({"0B 00 00 00 00 00 00 00", ip4, "08 00 00 00 12 34 00 05"}, context.temp_allocator), .Too_Far},
		{false, strings.concatenate({"03 01 00 00 00 00 00 00", ip4, "08 00 00 00 12 34 00 05"}, context.temp_allocator), .No_Way},
		{false, strings.concatenate({"0B 00 00 00 00 00 00 00", ip4, "08 00 00 00 12 34 00 06"}, context.temp_allocator), .Silent},
		{false, strings.concatenate({"0B 00 00 00 00 00 00 00", ip4, "00 00 00 00 12 34 00 05"}, context.temp_allocator), .Silent}, // of a reply, not of a request
		{false, strings.concatenate({"0B 00 00 00 00 00 00 00", ip4, "08 00 00 00 12 34 00"}, context.temp_allocator), .Silent}, // cut
		{true, "81 00 00 00 12 34 00 05", .Reply},
		{true, "00 00 00 00 12 34 00 05", .Silent}, // what IPv4 has for a reply
		{true, strings.concatenate({"03 00 00 00 00 00 00 00", ip6, "80 00 00 00 12 34 00 05"}, context.temp_allocator), .Too_Far},
		{true, strings.concatenate({"01 00 00 00 00 00 00 00", ip6, "80 00 00 00 12 34 00 05"}, context.temp_allocator), .No_Way},
	}) {
		j.echo = {id = 0x1234, sequence = 5}
		by := ROUTER if k.is_v6 else SERVER_ADDRESS
		if k.is_v6 {
			net.icmp_in(by, net.Address{0 = 0x20, 1 = 1, 15 = 2}, unhex(k.packet), {128, 129, 1, 3}, false)
		} else {
			net.icmp_in(by, OUR_ADDRESS, unhex(k.packet), {8, 0, 3, 11}, false)
		}
		testing.expectf(t, j.echo.result == k.result && (j.echo.ended != 0) == (k.result != .Silent) && (j.echo.by == by) == (k.result != .Silent), "%s: %v", k.packet, j.echo)
	}
}

/*
Somebody waits, and the network that we had or never had is not there: DHCP begins anew instead of waiting on, but not
all the time, and an address stays until a server says no. https://www.rfc-editor.org/rfc/rfc2131.html#section-3.7
*/
@(test)
net_hurries_for_an_address :: proc(t: ^testing.T) {
	w := net_wire_begin()
	defer net_wire_end(w)
	defer net.g_dhcp = {}
	FAR :: net.Address{10 = 0xFF, 11 = 0xFF, 12 = 198, 13 = 51, 14 = 100, 15 = 7}
	net_time_set(w, 100 * net.SECOND)

	// None yet, and the next try is far away
	net.g_v4 = {}
	net.g_dhcp = {state = .Selecting, tries = 5, requested = 95 * net.SECOND, due = 150 * net.SECOND}
	net.route_check(FAR)
	testing.expect_value(t, net.g_dhcp.due, 150 * net.SECOND) // it was tried just before
	net_time_set(w, 106 * net.SECOND)
	net.route_check(FAR)
	testing.expect(t, net.g_dhcp.due < 107 * net.SECOND && net.g_dhcp.tries == 0)
	net.dhcp_tick()
	testing.expect(t, net.g_dhcp.due > 108 * net.SECOND && net.g_dhcp.due < 112 * net.SECOND) // section 4.1
	due := net.g_dhcp.due
	net.route_check(FAR)
	testing.expect_value(t, net.g_dhcp.due, due)

	// One, but the router has gone silent
	net.g_v4 = {address = {192, 0, 2, 2}, mask = {255, 255, 255, 0}, router = {192, 0, 2, 9}}
	net.g_dhcp = {state = .Bound, requested = 10 * net.SECOND, due = 1000 * net.SECOND, rebind = 1800 * net.SECOND, end = 2000 * net.SECOND}
	for second in u64(110) ..= 112 {
		net_time_set(w, second * net.SECOND)
		net.route_check(FAR)
		testing.expect_value(t, net.g_dhcp.due, 1000 * net.SECOND) // it may be one that got lost
	}
	net.route_check(SERVER_ADDRESS)
	testing.expect_value(t, net.g_dhcp.due, 1000 * net.SECOND) // somebody near needs no router
	net_time_set(w, 113 * net.SECOND)
	net.route_check(FAR)
	testing.expect(t, net.g_dhcp.due < 114 * net.SECOND)
	net.dhcp_tick()
	testing.expect(t, net.g_dhcp.state == .Renewing && net.g_v4.address != {})
	frame := w.card.sent_data.slots[(net.g_sent - 1) % ipc.SLOTS][ipc.FRAME_AT:]
	testing.expect(t, slice.equal(frame[:6], []u8{255, 255, 255, 255, 255, 255}) && frame[23] == net.PROTOCOL_UDP) // to whatever server there is
}

// A part of a page is one of its bytes as they are sent, so it must not come packed.
// https://www.rfc-editor.org/rfc/rfc9110.html#section-14.1.2
@(test)
net_wants_parts_unpacked :: proc(t: ^testing.T) {
	j := new(net.Job)
	defer free(j)
	net.g_job = j
	defer net.g_job = nil
	for c in ([][2]string{
		{"", "gzip, br"},
		{"X-Range: bytes=0-9\r\n", "gzip, br"},
		{"range: bytes=100-199\r\n", "identity"},
		{"Accept: text/html\r\nRange: bytes=-5\r\n", "identity"},
	}) {
		j.request.field_count = copy(j.request.fields[:], c[0])
		count := 0
		net.fields_put(&j.response, &count)
		wanted := strings.concatenate({"\r\nAccept-Encoding: ", c[1], "\r\n"}, context.temp_allocator)
		testing.expectf(t, strings.contains(string(j.response.out[:count]), wanted), "%q: %q", c[0], string(j.response.out[:count]))
	}
}

// All addresses of a host, up to the most that are kept, as long as the first of them ends.
// https://www.rfc-editor.org/rfc/rfc1035.html#section-4.1.3 and https://www.rfc-editor.org/rfc/rfc2181.html#section-5.2
@(test)
net_keeps_several_addresses :: proc(t: ^testing.T) {
	w := net_begin()
	defer net_end(w)
	n := &net.g_names[0]
	defer n^ = {}
	QUESTION :: "\x01h\x07example\x00\x00\x01\x00\x01"
	A :: "\xC0\x0C\x00\x01\x00\x01\x00\x00\x00" // behind it the lowest byte of the time to live, the length and the address
	Case :: struct {
		answers, flags: u16be,
		records:        string,
		hosts:          []u8, // the last byte of each address
		seconds:        u64,
		truncated:      bool,
	}
	for c in ([]Case {
		{1, 0x8180, A + "\x3C\x00\x04\xC6\x33\x64\x01", {1}, 60, false},
		{3, 0x8180, A + "\x3C\x00\x04\xC6\x33\x64\x01" + A + "\x1E\x00\x04\xC6\x33\x64\x02" + A + "\x78\x00\x04\xC6\x33\x64\x03", {1, 2, 3}, 30, false},
		{5, 0x8180, A + "\x3C\x00\x04\xC6\x33\x64\x01" + A + "\x3C\x00\x04\xC6\x33\x64\x02" + A + "\x3C\x00\x04\xC6\x33\x64\x03" + A + "\x3C\x00\x04\xC6\x33\x64\x04" + A + "\x05\x00\x04\xC6\x33\x64\x05", {1, 2, 3, 4}, 60, false},
		{2, 0x8180, A + "\x3C\x00\x04\xC6\x33\x64\x01" + "\x03www\xC0\x0C\x00\x01\x00\x01\x00\x00\x00\x3C\x00\x04\xC6\x33\x64\x09", {1}, 60, false}, // of another host
		{2, 0x8180, A + "\x3C\x00\x04\xC6\x33\x64\x01" + A + "\x3C\x00\x04\xC6", {1}, 60, false}, // cut
		{2, 0x8380, A + "\x3C\x00\x04\xC6\x33\x64\x01" + A + "\x3C\x00\x04\xC6\x33\x64\x02", {1, 2}, 0, true},
	}) {
		n^ = {users = 1}
		n.count = copy(n.text[:], "h.example")
		q := &n.questions[.V4]
		q^ = {result = .Waiting, asked = SERVER_ADDRESS, port = 50000, id = 7}
		header := net.Dns{id = 7, flags = c.flags, questions = 1, answers = c.answers}
		data := slice.concatenate([][]u8{slice.bytes_from_ptr(&header, size_of(header)), transmute([]u8)string(QUESTION), transmute([]u8)c.records}, context.temp_allocator)
		net.dns_in(SERVER_ADDRESS, net.DNS_PORT, 50000, data)
		testing.expectf(t, q.count == len(c.hosts) && q.truncated == c.truncated && (q.result == .Found) == !c.truncated, "%q: %v", c.records, q^)
		for host, i in c.hosts {
			testing.expect(t, q.found[i] == net.mapped({198, 51, 100, host}))
		}
		testing.expect(t, c.truncated || q.until == q.found_at + c.seconds * net.SECOND)
	}
}

// A host with many addresses must leave a connection for every job.
@(test)
net_spares_connections :: proc(t: ^testing.T) {
	w := net_begin()
	defer net_end(w)
	defer for &c in net.g_connections {
		c = {}
	}
	for i in 1 ..< net.CONNECTIONS {
		used := i // with the one of net_begin
		testing.expect(t, net.connection_spare() == (net.CONNECTIONS - used > net.JOBS))
		net.g_connections[i].state = .Opening
	}
	testing.expect(t, !net.connection_spare())
	for &c in net.g_connections[:net.JOBS + 1] { // these only linger
		c.state, c.finished = .Open, true
	}
	testing.expect(t, net.connection_spare())
}
