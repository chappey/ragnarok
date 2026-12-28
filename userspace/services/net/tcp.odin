package net

import "base:intrinsics"
import "lib:sys"

// TCP, for connections that we open, and those that listen.odin lets in.
// https://www.rfc-editor.org/rfc/rfc9293.html#section-3.10

CONNECTIONS :: 32 // our choice: more than can be in use, as those that are over stay for a while
IN_BYTES    :: 256 * 1024 // our choice: a power of two. How much can be on its way to us
OUT_BYTES   :: 128 * 1024 // our choice: 50 Mbit/s to a host that is 20 ms away. More would fill the queue of a router
BLOCK       :: 4 // our choice: connections that get their memory together
IN_SCALE    :: 3 // https://www.rfc-editor.org/rfc/rfc7323.html#section-2
TRIES_MOST  :: 8 // our choice, two minutes; https://www.rfc-editor.org/rfc/rfc9293.html#section-3.8.3
OPEN_TRIES_MOST :: 3 // our choice, 15 seconds
SILENCE_US  :: 20 * SECOND // our choice: the longest that a reader waits for the next bytes
SLOWEST     :: 4 * 1024 // our choice: bytes each second, for what still has to go out before a reader can get any
HELD_US     :: 1000 // our choice: until the card is asked again
LINGER_US   :: 60 * SECOND // our choice: for the other side to finish too, and for old segments to die out

Connection_State :: enum u8 {
	Free,
	Opening,
	Answering, // SYN-RECEIVED: the other side opened it, and has to acknowledge that we agree
	Open,
	Waiting, // over; only acknowledges what comes late
	Failed, // over, and `problem` says why
}

Connection :: struct {
	state:         Connection_State,
	job:           ^Job, // that opened it, unless it is finished or somebody's for longer
	listener:      ^Client, // whose port it came to, until that one takes it
	finished:      bool, // we have nothing more to say
	finish_acked:  bool,
	peer_finished: bool, // all it had to say is in `in_bytes`
	peer_end:      u32, // where it finishes, if peer_ends
	peer_ends:     bool,
	ack_due:       bool,
	held:          bool, // there is more to send, but the card is behind
	problem:       string,
	from, to:      Address,
	port, peer:    u16,
	mss:           u32, // bytes of data in what we send
	until:         u64, // when it is dropped, once it is finished

	// Sequence numbers of what we send: acknowledged up to `una`, sent up to `next`, once up to `high`.
	una, next, high:   u32,
	window:            u32,
	window_seq, window_ack: u32, // of the segment that said so
	scale:             u8,
	congestion, slow:  u32, // cwnd and ssthresh
	sent_at:           u64, // when the last new segment went out
	repeats:           int, // of the same acknowledgment
	// Of recovery.odin
	sacks:             bool, // both sides know selective acknowledgments
	sacked:            Ranges, // what the other side has beyond a hole, in order
	recovering:        bool, // from a loss, until all up to `recover` is acknowledged
	recover:           u32,
	resent:            u32, // up to where holes were filled since then
	first_due:         bool, // the first hole has to go out again now
	rescued:           bool,
	// https://www.rfc-editor.org/rfc/rfc6298.html
	smooth, variance:  u64,
	timeout, due:      u64,
	tries:             int,
	scales:            bool, // it understands that windows are scaled, so we may too
	timing:            bool,
	timed:             u32,
	timed_at:          u64,
	out_first, out_count: u32,

	// What we receive
	in_next:       u32, // the first missing
	in_edge:       u32, // where the window that we last told ends
	in_first, in_count: u32,
	early:         Ranges, // what came before that, the latest first
	using buffers: ^Buffers, // last, and it stays
}

Buffers :: struct {
	in_bytes:  [IN_BYTES]u8,
	out_bytes: [OUT_BYTES]u8,
}

g_connections: [CONNECTIONS]Connection

// The best row for a new one, with memory: a free one, the one that is over for the longest, or one that only waits for
// another request.
connection_new :: proc "contextless" () -> (c: ^Connection, problem: string) {
	for &other in g_connections {
		if other.state == .Free {
			c = &other
			break
		}
		if other.finished && (c == nil || other.until < c.until) { // also if the other side never says that it is, too
			c = &other
		}
	}
	if c == nil {
		if !idle_yield() && !session_yield() {
			return nil, "Too many connections"
		}
		return connection_new()
	}
	if c.buffers == nil {
		at := pages_new(BLOCK * size_of(Buffers))
		if at == nil {
			return nil, "Not enough memory"
		}
		first := (intrinsics.ptr_sub(c, &g_connections[0])) / BLOCK * BLOCK
		for i in 0 ..< BLOCK {
			g_connections[first + i].buffers = &([^]Buffers)(at)[i]
		}
	}
	buffers := c.buffers
	c^ = {buffers = buffers}
	return
}
#assert(size_of(Buffers) % sys.PAGE_BYTES == 0 && CONNECTIONS % BLOCK == 0)

// Whether there is one that nobody will miss: each job could still begin one, without ending any that is kept.
connection_spare :: proc "contextless" () -> bool {
	free := 0
	for &c in g_connections {
		free += int(c.state == .Free || c.finished)
	}
	return free > JOBS
}

// Whether a comes after b. https://www.rfc-editor.org/rfc/rfc9293.html#section-3.4
after :: proc "contextless" (a, b: u32) -> bool {
	return i32(a - b) > 0
}

// Hard to guess, but not used again soon, since the other side can still have an old connection there and would
// not answer for seconds. https://www.rfc-editor.org/rfc/rfc6056.html#section-3.3.5
port_next :: proc "contextless" () -> u16 {
	PORTS_FROM :: 1024
	STEP_MOST  :: 64 // our choice: about 2,000 connections until it comes around
	@(static) at: u32
	if at == 0 {
		at = u32(random() % (65536 - PORTS_FROM))
	}
	at = (at + 1 + u32(random() % STEP_MOST)) % (65536 - PORTS_FROM)
	return u16(PORTS_FROM + at)
}

// Begins to connect, for the job that runs. The state tells how it goes. Packets have to be able to go there: route_check
tcp_open :: proc "contextless" (to: Address, peer: u16) -> (c: ^Connection, problem: string) {
	if c, problem = connection_new(); problem != "" {
		return
	}
	from, _, _ := route(to)
	c.from, c.to, c.peer, c.job = from, to, peer, g_job
	c.port = port_next()
	// https://www.rfc-editor.org/rfc/rfc6528.html#section-3 wants what nobody can guess. This is that.
	c.una = u32(random())
	c.next, c.high, c.recover = c.una, c.una, c.una
	c.state = .Opening
	c.timeout = SECOND
	tcp_output(c)
	return
}

// Queues all the bytes. False if the connection broke, or the other side took nothing for as long as a reader waits: it
// can say for ever that it has no room. https://www.rfc-editor.org/rfc/rfc9293.html#section-3.8.6.1
tcp_write :: proc "contextless" (c: ^Connection, data: []u8) -> bool {
	rest := data
	end := u64(0) // there is no job in the main loop, where whoever writes looks for room first
	for c.state == .Open && len(rest) > 0 {
		if n := tcp_queue(c, rest); n > 0 {
			rest = rest[n:]
			end = 0
			continue
		}
		if end == 0 {
			end = now() + (g_job.patience if g_job.patience > 0 else SILENCE_US)
		}
		pump(end)
		if gone := client_is_gone(); gone || now() >= end {
			c.problem = GONE if gone else "The host has gone silent"
			tcp_abort(c)
		}
	}
	return len(rest) == 0
}

// Takes as much as there is room for.
tcp_queue :: proc "contextless" (c: ^Connection, data: []u8) -> (taken: int) {
	for taken < len(data) && c.out_count < OUT_BYTES {
		at := (c.out_first + c.out_count) % OUT_BYTES
		n := copy(c.out_bytes[at:][:min(OUT_BYTES - at, OUT_BYTES - c.out_count)], data[taken:])
		c.out_count += u32(n)
		taken += n
	}
	if taken > 0 {
		tcp_output(c)
	}
	return
}

// Until when a reader waits. Nobody can reply to what a slow line has not taken yet.
silence_end :: proc "contextless" (c: ^Connection, patience: u64) -> u64 {
	return now() + patience + u64(c.out_count) * SECOND / SLOWEST
}

// Waits for data, and returns how much there was: 0 when there will be no more. Then state says why.
tcp_read :: proc "contextless" (c: ^Connection, into: []u8) -> int {
	if c.in_count > 0 { // sessions_run gets no further, as there is no job that could wait
		return tcp_take(c, into)
	}
	end := sooner(silence_end(c, g_job.patience if g_job.patience > 0 else SILENCE_US), g_job.end)
	for c.in_count == 0 && c.state == .Open && !c.peer_finished {
		if gone := client_is_gone(); gone || now() >= end {
			c.problem = GONE if gone else "The host has gone silent"
			tcp_abort(c)
			break
		}
		pump(end)
	}
	return tcp_take(c, into)
}

// What there is already, in one piece.
tcp_take :: proc "contextless" (c: ^Connection, into: []u8) -> int {
	n := copy(into, c.in_bytes[c.in_first:][:min(c.in_count, IN_BYTES - c.in_first)])
	c.in_first = (c.in_first + u32(n)) % IN_BYTES
	c.in_count -= u32(n)
	// https://www.rfc-editor.org/rfc/rfc9293.html#section-3.8.6.2.2: announce a larger window only once it has grown by a
	// quarter. An ACK that repeats the last one would count as a duplicate, and three of those as a lost segment.
	largest := min(IN_BYTES, 0xFFFF << window_scale(c))
	if c.state == .Open && !c.peer_finished && i32(c.in_next + window_free(c) - c.in_edge) >= i32(largest / 4) {
		c.ack_due = true
	}
	return n
}

// By how many bits the windows that we announce are shifted
window_scale :: proc "contextless" (c: ^Connection) -> uint {
	return IN_SCALE if c.scales else 0
}

// The window that we can announce now, in bytes
window_free :: proc "contextless" (c: ^Connection) -> u32 {
	scale := window_scale(c)
	return min((IN_BYTES - c.in_count) >> scale, 0xFFFF) << scale
}

// Says that we are done. If there is more to come, that is nobody's any more, and the other side hears it.
tcp_close :: proc "contextless" (c: ^Connection) {
	c.job = nil
	if c.state == .Failed {
		c.state = .Free
	}
	if c.state != .Open {
		return
	}
	if c.in_count > 0 {
		tcp_abort(c)
		return
	}
	c.finished = true
	c.until = now() + LINGER_US
	tcp_output(c)
}

tcp_abort :: proc "contextless" (c: ^Connection) {
	if c.state == .Open {
		segment_send(c, c.next, 0, RST | ACK)
	}
	c.state, c.held = .Free, false
}

// Ends all that a job has left behind.
connections_drop :: proc "contextless" (job: ^Job) {
	for &c in g_connections {
		if c.job == job {
			tcp_abort(&c)
			c.job = nil
		}
	}
}

tcp_fail :: proc "contextless" (c: ^Connection, problem: string) {
	c.problem, c.held = problem, false
	g_again = true
	c.state = .Free if c.finished || c.listener != nil else .Failed
}

tcp_tick :: proc "contextless" () -> (due: u64) {
	at := now()
	@(static) was_up: bool
	is_back := g_up && !was_up
	was_up = g_up
	for &c in g_connections {
		if is_back && c.due != 0 { // what went out meanwhile is lost, and the next try can be a minute away
			c.due, c.tries, c.timeout = at, 0, SECOND
		}
		if c.until != 0 && at >= c.until {
			tcp_abort(&c)
		}
		opening := c.state == .Opening || c.state == .Answering
		if (opening || c.state == .Open) && c.due != 0 && at >= c.due {
			c.tries += 1
			if c.tries > (OPEN_TRIES_MOST if opening else TRIES_MOST) {
				tcp_fail(&c, "The host does not answer")
				continue
			}
			// https://www.rfc-editor.org/rfc/rfc5681.html#section-3.1, and RFC 6298, 5.5
			if c.tries == 1 {
				c.slow = max((c.high - c.una) / 2, 2 * c.mss)
			}
			// It may have thrown away what it had, and all is sent again. RFC 6675, 5.1
			c.recovering, c.recover, c.sacked.count = false, c.high, 0
			c.congestion = c.mss
			c.timeout = min(c.timeout * 2, 60 * SECOND)
			c.next, c.due, c.timing, c.repeats = c.una, 0, false, 0
			tcp_output(&c, true)
		}
		if c.held {
			tcp_output(&c)
			if c.held {
				due = sooner(due, at + HELD_US)
			}
		}
		if c.state == .Free || c.state == .Failed {
			continue
		}
		for next in ([2]u64{c.due, c.until}) {
			if next != 0 && (due == 0 || next < due) {
				due = next
			}
		}
	}
	return
}

// Sends what the windows allow; with `force`, at least one byte into a window that is closed.
tcp_output :: proc "contextless" (c: ^Connection, force := false) {
	c.held = false
	for {
		if g_up && slot_free() == nil { // without a network it goes out and is lost, so that the timer runs
			c.held = true
			return
		}
		if c.state == .Opening || c.state == .Answering {
			if c.next != c.una {
				break
			}
			segment_next(c, 0, SYN if c.state == .Opening else SYN | ACK)
			break
		}
		if !hole_send(c, last_resort = false) && !data_send(c, force) && !hole_send(c, last_resort = true) {
			break
		}
	}
	if c.due == 0 && c.state == .Open && c.out_count > 0 {
		c.due = now() + c.timeout // to try a closed window
	}
}

// Sends the next segment, if there is one and the windows have room for it.
data_send :: proc "contextless" (c: ^Connection, force: bool) -> bool {
	for r in c.sacked.all[:c.sacked.count] { // after a timeout, what is there already
		if !after(r.from, c.next) && after(r.to, c.next) {
			c.next = r.to
		}
	}
	if c.high == c.una && now() - c.sent_at > c.timeout { // nothing is known about the way any more. RFC 5681, 4.1
		c.congestion = min(c.congestion, window_first(c))
	}
	sent := c.next - c.una
	if c.finish_acked || sent > c.out_count {
		return false // even the end has gone out
	}
	window, flight := c.window, in_flight(c)
	if force && window == 0 {
		window = 1
	}
	room := min(window - min(sent, window), c.congestion - min(flight, c.congestion))
	left := c.out_count - sent
	length := min(left, c.mss, room)
	if length < left && length < c.mss && sent > 0 {
		return false // wait for a window that takes a whole one
	}
	flags := u8(ACK)
	if length == left && c.finished {
		flags |= FIN
	} else if length == 0 {
		return false
	}
	if length == left {
		flags |= PSH
	}
	for r in c.sacked.all[:c.sacked.count] {
		if after(r.from, c.next) && r.from - c.next < length {
			length, flags = r.from - c.next, ACK
			break
		}
	}
	segment_next(c, length, flags)
	return true
}

// Sends the segment at `next`, and goes on behind it.
segment_next :: proc "contextless" (c: ^Connection, length: u32, flags: u8) {
	segment_send(c, c.next, length, flags)
	c.sent_at = now()
	if c.next == c.high && !c.timing {
		c.timing, c.timed, c.timed_at = true, c.next, now()
	}
	c.next += length + (1 if flags & (SYN | FIN) != 0 else 0)
	if after(c.next, c.high) {
		c.high = c.next
	}
	if c.due == 0 {
		c.due = now() + c.timeout
	}
}

segment_send :: proc "contextless" (c: ^Connection, sequence, length: u32, flags: u8) {
	p: Packet
	if !packet_begin(&p, c.to, PROTOCOL_TCP) {
		return // as good as lost on the way
	}
	header := (^Tcp)(raw_data(p.body))
	header^ = {from = u16be(c.port), to = u16be(c.peer), sequence = u32be(sequence), flags = flags}
	at := size_of(Tcp)
	if flags & SYN != 0 {
		most := u16(1460 if is_v4(c.to) else 1440)
		// https://www.rfc-editor.org/rfc/rfc9293.html#section-3.2: the largest segment, nothing, the scale
		options := [?]u8{2, 4, u8(most >> 8), u8(most)}
		at += copy(p.body[at:], options[:])
		// An answer only has these if the question had: https://www.rfc-editor.org/rfc/rfc7323.html#section-2.2 and
		// https://www.rfc-editor.org/rfc/rfc2018.html#section-4
		if flags & ACK == 0 || c.scales {
			options = {1, 3, 3, IN_SCALE}
			at += copy(p.body[at:], options[:])
		}
		if flags & ACK == 0 || c.sacks {
			options = {1, 1, 4, 2}
			at += copy(p.body[at:], options[:])
		}
		header.window = 0xFFFF
		if flags & ACK != 0 {
			header.ack = u32be(c.in_next)
			c.in_edge = c.in_next + 0xFFFF
		}
	} else {
		header.ack = u32be(c.in_next)
		window := window_free(c)
		header.window = u16be(window >> window_scale(c))
		c.in_edge = c.in_next + window
		c.ack_due = false
		if length == 0 { // one with data does not count as a repeated one
			at += sack_put(c, p.body[at:])
		}
	}
	header.words = u8(at / 4) << 4
	first := (c.out_first + sequence - c.una) % OUT_BYTES
	n := u32(copy(p.body[at:], c.out_bytes[first:][:min(length, OUT_BYTES - first)]))
	copy(p.body[at + int(n):], c.out_bytes[:length - n])
	packet_send(&p, at + int(length))
}

tcp_acks_send :: proc "contextless" () {
	for &c in g_connections {
		if c.ack_due && (c.state == .Open || c.state == .Waiting) {
			segment_send(&c, c.next, 0, ACK)
		}
		c.ack_due = false
	}
}

// Answers a segment that belongs to nothing. https://www.rfc-editor.org/rfc/rfc9293.html#section-3.10.7.1
reset_send :: proc "contextless" (from: Address, segment: ^Tcp, length: u32) {
	p: Packet
	if segment.flags & RST != 0 || !packet_begin(&p, from, PROTOCOL_TCP) {
		return
	}
	header := (^Tcp)(raw_data(p.body))
	header^ = {from = segment.to, to = segment.from, words = 5 << 4}
	if segment.flags & ACK != 0 {
		header.sequence, header.flags = segment.ack, RST
	} else {
		header.ack, header.flags = segment.sequence + u32be(length), RST | ACK
	}
	packet_send(&p, size_of(Tcp))
}

connection_find :: proc "contextless" (to: Address, port, peer: u16) -> ^Connection {
	for &c in g_connections {
		if c.state != .Free && c.state != .Failed && c.port == port && c.peer == peer && c.to == to {
			return &c
		}
	}
	return nil
}

// A router says that our first segment cannot arrive.
tcp_unreachable :: proc "contextless" (to: Address, start: []u8) {
	header := (^Tcp)(raw_data(start)) // only its first 8 bytes are there
	c := connection_find(to, u16(header.from), u16(header.to))
	if c != nil && c.state == .Opening && u32(header.sequence) == c.una {
		tcp_fail(c, "The host cannot be reached")
	}
}

tcp_in :: proc "contextless" (from, to: Address, segment: []u8) {
	if len(segment) < size_of(Tcp) {
		return
	}
	header := (^Tcp)(raw_data(segment))
	start := int(header.words >> 4) * 4
	if start < size_of(Tcp) || start > len(segment) {
		return
	}
	data := segment[start:]
	flags := header.flags
	sequence, ack := u32(header.sequence), u32(header.ack)
	length := u32(len(data)) + (1 if flags & SYN != 0 else 0) + (1 if flags & FIN != 0 else 0)
	c := connection_find(from, u16(header.to), u16(header.from))
	if c == nil && flags & (SYN | ACK | RST) == SYN && listener_in(from, to, header, segment[size_of(Tcp):start]) {
		return
	}
	if c == nil || c.from != to {
		reset_send(from, header, length)
		return
	}
	if c.state == .Opening {
		opening_in(c, header, segment[size_of(Tcp):start], length)
		return
	}

	// The order of the checks is that of https://www.rfc-editor.org/rfc/rfc9293.html#section-3.10.7.4
	if !sequence_check(c, flags, sequence, length) {
		return
	}
	if flags & ACK == 0 || c.state == .Waiting {
		c.ack_due = length > 0
		return
	}
	if c.state == .Answering {
		// https://www.rfc-editor.org/rfc/rfc9293.html#section-3.10.7.4, SYN-RECEIVED STATE of the fifth check
		if ack != c.una + 1 {
			reset_send(from, header, length)
			return
		}
		c.state = .Open
		c.window, c.window_seq, c.window_ack = u32(header.window) << c.scale, sequence, ack
		acked(c, ack)
	}
	if after(ack, c.high) {
		c.ack_due = true
		return
	}
	ack_in(c, header, segment[size_of(Tcp):start], length)
	if c.finished && len(data) > 0 {
		tcp_abort(c) // nobody will read it. Section 3.6.1
		return
	}
	if length > 0 {
		c.ack_due = true
	}
	text_in(c, sequence, data, flags & FIN != 0)
	if c.finish_acked && c.peer_finished {
		c.state = .Waiting
		c.until = now() + LINGER_US
	}
	tcp_output(c)
}

// Whether to go on with a segment: a part of it is in the window, and it neither resets nor opens.
sequence_check :: proc "contextless" (c: ^Connection, flags: u8, sequence, length: u32) -> bool {
	window := i32(IN_BYTES - c.in_count)
	at := i32(sequence - c.in_next)
	fits := at == 0 || (at > 0 && at < window)
	if length > 0 {
		fits = at < window && at + i32(length) > 0
	}
	if !fits {
		if flags & RST == 0 {
			c.ack_due = true
		}
		return false
	}
	if flags & SYN != 0 || (flags & RST != 0 && at != 0) {
		c.ack_due = true // the challenge for one that is guessed
		return false
	}
	if flags & RST != 0 {
		if c.state == .Waiting {
			c.state = .Free
		} else {
			tcp_fail(c, "The host broke the connection off")
		}
		return false
	}
	return true
}

// Takes what a segment acknowledges, and the window that it tells.
ack_in :: proc "contextless" (c: ^Connection, header: ^Tcp, options: []u8, length: u32) {
	sequence, ack := u32(header.sequence), u32(header.ack)
	told := u32(header.window) << c.scale
	is_new := after(ack, c.una)
	if is_new {
		acked(c, ack)
	}
	// https://www.rfc-editor.org/rfc/rfc6675.html#section-2, and for others https://www.rfc-editor.org/rfc/rfc5681.html#section-2
	if sack_in(c, options) || !c.sacks && !is_new && ack == c.una && length == 0 && told == c.window && c.high != c.una {
		repeated(c)
	}
	if after(sequence, c.window_seq) || (sequence == c.window_seq && !after(c.window_ack, ack)) {
		if c.window == 0 && told > 0 && c.next == c.una + 1 {
			// The window opens, and the byte that probed it was dropped. Send it again now, not when the timer fires, which can
			// take a minute after many probes.
			c.next, c.due = c.una, 0
		}
		c.window, c.window_seq, c.window_ack = told, sequence, ack
		if told == 0 {
			c.tries = 0 // it lives and is only busy
		}
	}
}

// Takes the part of the data that is new and in the window, and the end of all data behind it.
text_in :: proc "contextless" (c: ^Connection, sequence: u32, data: []u8, last: bool) {
	window := int(IN_BYTES - c.in_count)
	at := int(i32(sequence - c.in_next))
	new := data
	if at < 0 {
		new = new[min(-at, len(new)):]
		at = 0
	}
	if len(new) > window - at {
		new = new[:window - at]
	} else if last {
		c.peer_ends, c.peer_end = true, sequence + u32(len(data))
	}
	if len(new) > 0 && !c.peer_finished {
		data_in(c, u32(at), new)
	}
	if c.peer_ends && c.in_next == c.peer_end && !c.peer_finished {
		c.in_next += 1
		c.peer_finished = true
	}
}

// https://www.rfc-editor.org/rfc/rfc9293.html#section-3.10.7.3
opening_in :: proc "contextless" (c: ^Connection, header: ^Tcp, options: []u8, length: u32) {
	if header.flags & ACK == 0 {
		return // it opens one to us at the same time: we do not take that
	}
	if u32(header.ack) != c.una + 1 {
		reset_send(c.to, header, length)
		return
	}
	if header.flags & RST != 0 {
		tcp_fail(c, "The host refuses the connection")
		return
	}
	if header.flags & SYN == 0 {
		return
	}
	options_take(c, options)
	c.in_next = u32(header.sequence) + 1
	c.window, c.window_seq, c.window_ack = u32(header.window), u32(header.sequence), u32(header.ack)
	c.state = .Open
	acked(c, u32(header.ack))
	c.ack_due = true
}

// What the other side says about itself in its SYN. https://www.rfc-editor.org/rfc/rfc9293.html#section-3.2
options_take :: proc "contextless" (c: ^Connection, options: []u8) {
	most := u32(536 if is_v4(c.to) else 1220) // section 3.7.1
	rest := options
	for len(rest) > 0 && rest[0] != 0 {
		if rest[0] == 1 {
			rest = rest[1:]
			continue
		}
		if len(rest) < 2 || rest[1] < 2 || int(rest[1]) > len(rest) {
			break
		}
		if rest[0] == 2 && rest[1] == 4 {
			most = u32(rest[2]) << 8 | u32(rest[3])
		}
		if rest[0] == 3 && rest[1] == 3 {
			c.scale, c.scales = min(rest[2], 14), true
		}
		if rest[0] == 4 && rest[1] == 2 {
			c.sacks = true
		}
		rest = rest[rest[1]:]
	}
	// What every IPv6 link carries, so that no packet of ours is ever too big. RFC 8200, 5
	c.mss = clamp(most, 64, 1460 if is_v4(c.to) else 1220)
	c.congestion = window_first(c)
	c.slow = max(u32)
}

// https://www.rfc-editor.org/rfc/rfc5681.html#section-3.1
window_first :: proc "contextless" (c: ^Connection) -> u32 {
	return min(4 * c.mss, max(2 * c.mss, 4380))
}

acked :: proc "contextless" (c: ^Connection, ack: u32) {
	n := ack - c.una
	if c.finished && n > c.out_count {
		c.finish_acked = true
	}
	c.out_first = (c.out_first + min(n, c.out_count)) % OUT_BYTES
	c.out_count -= min(n, c.out_count)
	c.una = ack
	if after(c.una, c.next) {
		c.next = c.una
	}
	sacked_trim(c)
	c.tries = 0
	if c.timing && after(ack, c.timed) { // https://www.rfc-editor.org/rfc/rfc6298.html#section-2
		c.timing = false
		took := now() - c.timed_at
		if c.smooth == 0 {
			c.smooth, c.variance = took, took / 2
		} else {
			c.variance = (3 * c.variance + (max(took, c.smooth) - min(took, c.smooth))) / 4
			c.smooth = (7 * c.smooth + took) / 8
		}
		c.timeout = clamp(c.smooth + 4 * c.variance, SECOND, 60 * SECOND)
	}
	c.due = 0 if c.una == c.high else now() + c.timeout
	if c.recovering {
		recovery_step(c, n)
	} else if c.congestion < c.slow {
		c.congestion += min(n, c.mss)
	} else {
		c.congestion += max(c.mss * c.mss / c.congestion, 1)
	}
	c.congestion = min(c.congestion, OUT_BYTES)
	c.repeats = 0
	if !c.recovering && after(c.una, c.recover) {
		c.recover = c.una // so that it never falls too far behind to compare
	}
}

// Puts data into its place, `at` bytes after what is complete, and counts what has become complete.
data_in :: proc "contextless" (c: ^Connection, at: u32, data: []u8) {
	first := (c.in_first + c.in_count + at) % IN_BYTES
	n := copy(c.in_bytes[first:], data)
	copy(c.in_bytes[:], data[n:])
	new := Range{c.in_next + at, c.in_next + at + u32(len(data))}
	if at > 0 {
		early_add(&c.early, new)
		tcp_acks_send() // at once, as the other side counts them. RFC 5681, 4.2
		return
	}
	end := early_take(&c.early, new.to)
	c.in_count += end - c.in_next
	c.in_next = end
}
