package tests

import "base:intrinsics"
import "core:slice"
import "core:testing"
import "../userspace/lib/ipc"
import "../userspace/programs/net"
import "lib:crypto/cipher"
import "lib:h2"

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
