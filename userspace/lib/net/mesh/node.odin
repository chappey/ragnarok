#+vet !unused-procedures
package mesh

import "../../crypto/secret"
import "../../fmt"
import "base:intrinsics"

/*
A machine in the mesh. It has links to others, and each carries up to STREAMS_MOST streams that either side opens by the
name of a service. One service is `relay`: the hub joins such a stream to one that it opens to the machine that was
asked for, and the two at its ends begin a link of their own in it, in the same way as with the hub. So the hub can
neither read nor change what they say, and what somebody may do is up to the machine that does it, by its own list.

Whoever has the sockets moves bytes: conn_feed takes what came, and conn_out has what is to be sent.

No machine gets more than half of the links, streams and buffers that others need, too: whoever is in the list of the hub
cannot keep somebody else from a machine. Two that work together can.

A record is a frame: a Frame_Kind, three zeroes, the number of the stream in 4 bytes, and what belongs to it. A side may
only send as much on a stream as it was allowed: WINDOW at first, and more with each Credit. A frame costs FRAME_COST
beside its bytes, so small ones cannot be used to fill the memory of somebody in between.
*/

STREAMS_MOST :: 8 // our choice: of one link
WINDOW       :: 128 * 1024 // our choice
FRAME_COST   :: 64 // our choice: more than a frame takes beside its bytes
FRAME_HEAD   :: 8
DATA_MOST    :: RECORD_MOST - FRAME_HEAD
RESERVE      :: 64 * 1024 // our choice: of a queue, for frames that no window counts
QUEUE_OUTER  :: STREAMS_MOST * WINDOW + 2 * RESERVE // so a hub always has room for what it passes on
QUEUE_INNER  :: WINDOW + 2 * RESERVE
CREDIT_LEAST :: WINDOW / 4 // our choice: so that nobody sends one for each byte

SECOND       :: u64(1_000_000)
GREETING_US  :: 10 * SECOND // our choice: for both to prove who they are
PING_US      :: 20 * SECOND // our choice: less than a router keeps an idle connection in its table
SILENCE_US   :: 60 * SECOND // our choice: then the other side is gone

NAME_MOST    :: 32 // our choice
WHERE_MOST   :: 64
WHY_MOST     :: 160

Frame_Kind :: enum u8 {
	None,
	Welcome, // from the accepter, first of all: you may come in. With its name
	Serve, // I take streams that others ask for. With the port in 2 bytes at which I listen, or 0
	Ping, // with 8 bytes that come back
	Pong,
	Open, // a stream, with the name of a service, a space, and what it is to know
	Data,
	Credit, // so much more may be sent, in 4 bytes
	End, // of what I say in the stream
	Reset, // the stream is over, with a line saying why
}

Service :: enum u8 {
	Rpc, // the methods of the bridge: all that the user can do
	Fs, // files below what is exported to that machine
	Cpu, // lines of tools, which have the same files
}
Services :: bit_set[Service; u8]

@(rodata)
service_names := [Service]string{.Rpc = "rpc", .Fs = "fs", .Cpu = "cpu"}

// Bytes on their way, always in one piece.
Queue :: struct {
	bytes: []u8,
	first, count: int,
}

Buffer :: struct {
	bytes: [WINDOW]u8,
}

Stream_Kind :: enum u8 {
	Free,
	Relay, // passed on to `other`
	Circuit, // carries the link `other`
	Service, // for the program: see stream_read and stream_put
}

Stream :: struct {
	kind:        Stream_Kind,
	id:          u32,
	conn:        ^Conn,
	other:       ^Conn,
	other_id:    u32,
	may_send:    int,
	may_come:    int, // from the other side
	taken:       int, // of that, and not yet given back
	done:        bool, // we said End
	peer_done:   bool,
	// Service
	fresh:       bool, // nobody has looked at it yet. What it was opened with is in `text`
	lost:        bool, // `text` says why
	buffer:      ^Buffer, // bytes from the other side
	first, count: int,
	service:     Service,
	text:        [TEXT_MOST]u8,
	text_count:  int,
}

TEXT_MOST :: 2048 // our choice: what an Open can say

Conn_State :: enum u8 {
	Free,
	Greeting,
	Open,
	Over, // conn_why says it. Free once nobody holds anything of it
}

Conn :: struct {
	state:      Conn_State,
	link:       Link,
	attached:   bool, // there is a socket, whose owner has to let go of it
	greeted:    bool, // we have a Welcome
	serves:     bool,
	inner:      bool,
	carrier:    ^Conn, // of an inner one
	carrier_id: u32,
	peer:       int, // in the list, or -1
	next_id:    u32,
	port:       u16, // where the other side listens, too
	place:      [WHERE_MOST]u8, // its address
	place_count: int,
	name:       [NAME_MOST]u8, // as it says itself
	name_count: int,
	began, heard, pinged: u64,
	trip_us:    u64, // there and back, or 0
	why:        [WHY_MOST]u8,
	why_count:  int,
	out:        Queue,
	streams:    [STREAMS_MOST]Stream,
}

Node :: struct {
	identity: Identity,
	random:   Random,
	config:   ^Config,
	offers:   Services, // that the program looks after
	hub:      ^Conn, // the one that we have opened to it, or nil
	outer, inner: []Conn,
	buffers:  []Buffer,
	used:     [BUFFERS_MOST]bool,
	version:  string,
}

BUFFERS_MOST :: 16

memory_bytes :: proc "contextless" (outer, inner, buffers: int) -> int {
	return outer * (size_of(Conn) + QUEUE_OUTER) + inner * (size_of(Conn) + QUEUE_INNER) + buffers * size_of(Buffer)
}

// `memory` is zeroes, as many as memory_bytes says, at an address that fits all.
node_open :: proc "contextless" (n: ^Node, memory: []u8, outer, inner, buffers: int) {
	rest := raw_data(memory)
	n.outer = ([^]Conn)(rest)[:outer]
	rest = rest[outer * size_of(Conn):]
	n.inner = ([^]Conn)(rest)[:inner]
	rest = rest[inner * size_of(Conn):]
	n.buffers = ([^]Buffer)(rest)[:min(buffers, BUFFERS_MOST)]
	rest = rest[buffers * size_of(Buffer):]
	for &c in n.outer {
		c.out.bytes = rest[:QUEUE_OUTER]
		rest = rest[QUEUE_OUTER:]
	}
	for &c in n.inner {
		c.out.bytes, c.inner = rest[:QUEUE_INNER], true
		rest = rest[QUEUE_INNER:]
	}
}

// -- Links --

// Opens a link to the machine with that key, over a connection that the caller has made. Nil: no room.
conn_dial :: proc "contextless" (n: ^Node, key: Public_Key, place: string, now: u64) -> ^Conn {
	c := conn_new(n.outer, place, now)
	if c != nil {
		c.attached, c.next_id = true, 1
		c.peer = peer_find(n.config, key)
		link_open(&c.link, key, n.random)
		answer_queue(n, c)
	}
	return c
}

// For somebody who has connected. If all rows are in use, one that has not proved anything yet goes, the oldest first, so
// that nobody can keep others out by saying nothing.
conn_accept :: proc "contextless" (n: ^Node, place: string, now: u64) -> ^Conn {
	c := conn_new(n.outer, place, now)
	if c == nil {
		oldest: ^Conn
		for &other in n.outer {
			if other.state == .Greeting && !other.link.opens && (oldest == nil || other.began < oldest.began) {
				oldest = &other
			}
		}
		if oldest != nil {
			conn_end(n, oldest, "Others are waiting")
		}
		return nil // the caller lets go of that one first, and asks again
	}
	c.attached, c.next_id, c.peer = true, 2, -1
	link_accept(&c.link)
	return c
}

// A link to another machine through the hub that `hub` leads to.
circuit_open :: proc "contextless" (n: ^Node, hub: ^Conn, name: string, key: Public_Key, now: u64) -> ^Conn {
	text: [6 + NAME_MOST]u8
	count := copy(text[:], "relay ")
	count += copy(text[count:], name)
	s := stream_new(n, hub, .Circuit)
	if s == nil {
		return nil
	}
	c := conn_new(n.inner, name, now)
	if c == nil {
		s^ = {}
		return nil
	}
	c.carrier, c.carrier_id, c.next_id = hub, s.id, 1
	c.peer = peer_find(n.config, key)
	s.other = c
	frame_put(n, hub, .Open, s.id, text[:count])
	link_open(&c.link, key, n.random)
	answer_queue(n, c)
	return c
}

@(private)
conn_new :: proc "contextless" (rows: []Conn, place: string, now: u64) -> ^Conn {
	for &c in rows {
		if c.state == .Free {
			bytes, inner := c.out.bytes, c.inner
			c = {}
			c.out.bytes, c.inner = bytes, inner
			c.state, c.began, c.heard = .Greeting, now, now
			c.place_count = copy(c.place[:], place)
			return &c
		}
	}
	return nil
}

// Ends a link and all in it. What it still had to say is lost.
conn_end :: proc "contextless" (n: ^Node, c: ^Conn, why: string) {
	if c.state == .Free || c.state == .Over {
		return
	}
	c.why_count = copy(c.why[:], why) // it may lie in what is wiped here
	c.state = .Over
	link_forget(&c.link)
	secret.wipe_bytes(c.out.bytes[:c.out.first + c.out.count])
	c.out.first, c.out.count = 0, 0
	if n.hub == c {
		n.hub = nil
	}
	for &s in c.streams {
		stream_lose(n, &s, conn_why(c))
	}
	if carrier := c.carrier; carrier != nil {
		c.carrier = nil
		if s := stream_find(carrier, c.carrier_id); s != nil && s.kind == .Circuit {
			s^ = {}
			frame_put(n, carrier, .Reset, c.carrier_id, c.why[:c.why_count])
		}
	}
	conn_free(c)
}

conn_why :: proc "contextless" (c: ^Conn) -> string {
	return string(c.why[:c.why_count])
}

// The owner of the socket has let go of it.
conn_detach :: proc "contextless" (n: ^Node, c: ^Conn, why: string) {
	conn_end(n, c, why)
	c.attached = false
	conn_free(c)
}

@(private)
conn_free :: proc "contextless" (c: ^Conn) {
	if c.state != .Over || c.attached {
		return
	}
	for s in c.streams {
		if s.kind != .Free {
			return // the program has yet to see that it is over
		}
	}
	c.state = .Free
}

// What came over the connection of a link.
conn_feed :: proc "contextless" (n: ^Node, c: ^Conn, bytes: []u8, now: u64) {
	for rest := bytes; len(rest) > 0 && (c.state == .Greeting || c.state == .Open); {
		used, event := link_feed(&c.link, &n.identity, n.random, rest)
		rest = rest[used:]
		answer_queue(n, c)
		switch event {
		case .None:
		case .Failed:
			conn_end(n, c, "It cannot prove who it is, or somebody has changed what it said")
		case .Open:
			c.heard = now
			if !c.link.opens {
				if c.peer = peer_find(n.config, c.link.peer); c.peer < 0 {
					conn_end(n, c, "Its key is not in the list")
					break
				}
			}
			c.state = .Open
			if !c.link.opens {
				links_limit(n, c)
			}
			if c.peer >= 0 {
				n.config.peers[c.peer].seen = now
			}
			if !c.link.opens {
				frame_put(n, c, .Welcome, 0, transmute([]u8)n.config.name)
			}
		case .Record:
			c.heard = now
			if c.peer >= 0 {
				n.config.peers[c.peer].seen = now
			}
			if problem := frame_in(n, c, link_text(&c.link), now); problem != "" {
				conn_end(n, c, problem)
			}
		}
	}
}

// Ends the link of that machine that has been silent for the longest, if it has more than its half.
@(private)
links_limit :: proc "contextless" (n: ^Node, c: ^Conn) {
	rows := n.inner if c.inner else n.outer
	oldest: ^Conn
	count := 0
	for &other in rows {
		if other.state == .Open && other.link.peer == c.link.peer {
			count += 1
			if &other != c && (oldest == nil || other.heard < oldest.heard) {
				oldest = &other
			}
		}
	}
	if oldest != nil && count > max(len(rows) / 2, 1) {
		conn_end(n, oldest, "It has too many links")
	}
}

@(private)
answer_queue :: proc "contextless" (n: ^Node, c: ^Conn) {
	if count := c.link.answer_count; count > 0 {
		c.link.answer_count = 0
		if room := queue_room(&c.out, count); room != nil {
			copy(room, c.link.answer[:count])
		}
	}
}

conn_out :: proc "contextless" (c: ^Conn) -> []u8 {
	return c.out.bytes[c.out.first:][:c.out.count]
}

conn_sent :: proc "contextless" (c: ^Conn, count: int) {
	c.out.first += count
	c.out.count -= count
	if c.out.count == 0 {
		c.out.first = 0
	}
}

// Looks after time, and moves what inner links have to say into the streams that carry them. Call it before looking at
// conn_out. Returns when it wants to be called again, or 0.
node_tick :: proc "contextless" (n: ^Node, now: u64) -> (due: u64) {
	for rows in ([2][]Conn{n.inner, n.outer}) {
		for &c in rows {
			next: u64
			#partial switch c.state {
			case .Greeting:
				if next = c.began + GREETING_US; now >= next {
					conn_end(n, &c, "It does not answer")
				}
			case .Open:
				if now >= c.heard + SILENCE_US {
					conn_end(n, &c, "It has gone silent")
					break
				}
				if now >= c.pinged + PING_US || c.pinged == 0 {
					c.pinged = now
					said := transmute([8]u8)u64le(now)
					frame_put(n, &c, .Ping, 0, said[:])
				}
				next = min(c.pinged + PING_US, c.heard + SILENCE_US)
			case .Over: conn_free(&c)
			}
			if c.inner {
				circuit_pump(n, &c)
			}
			if (c.state == .Greeting || c.state == .Open) && next != 0 && (due == 0 || next < due) {
				due = next
			}
		}
	}
	return
}

@(private)
circuit_pump :: proc "contextless" (n: ^Node, c: ^Conn) {
	for (c.state == .Greeting || c.state == .Open) && c.out.count > 0 {
		s := stream_find(c.carrier, c.carrier_id)
		if s == nil {
			return
		}
		count := min(c.out.count, DATA_MOST, s.may_send - FRAME_COST, queue_free(&c.carrier.out) - RESERVE)
		if count <= 0 {
			return
		}
		s.may_send -= count + FRAME_COST
		frame_put(n, c.carrier, .Data, s.id, conn_out(c)[:count])
		conn_sent(c, count)
	}
}

// Another list of machines: who is not in it any more has to go.
peers_check :: proc "contextless" (n: ^Node) {
	for rows in ([2][]Conn{n.inner, n.outer}) {
		for &c in rows {
			if c.state == .Greeting || c.state == .Open {
				c.peer = peer_find(n.config, c.link.peer) if c.link.opens || c.state == .Open else -1
				c.serves &&= c.peer >= 0 // or somebody could still ask for it by the name that it had
				if c.peer < 0 && !c.link.opens && c.state == .Open {
					conn_end(n, &c, "Its key is not in the list any more")
				}
			}
		}
	}
}

// -- Frames --

@(private)
frame_put :: proc "contextless" (n: ^Node, c: ^Conn, kind: Frame_Kind, id: u32, payload: []u8) { // of at most DATA_MOST
	if c.state != .Open {
		return
	}
	record := queue_room(&c.out, RECORD_EXTRA + FRAME_HEAD + len(payload))
	if record == nil {
		conn_end(n, c, "It does not take what it asked for")
		return
	}
	record[4], record[5], record[6], record[7] = u8(kind), 0, 0, 0
	number := transmute([4]u8)u32le(id)
	copy(record[8:], number[:])
	copy(record[4 + FRAME_HEAD:], payload)
	link_seal(&c.link, record)
}

// Not "": the other side does not keep to the rules, and the link has to end.
@(private)
frame_in :: proc "contextless" (n: ^Node, c: ^Conn, text: []u8, now: u64) -> (problem: string) {
	BROKEN :: "It makes no sense"
	if len(text) < FRAME_HEAD {
		return BROKEN
	}
	kind, id, payload := Frame_Kind(text[0]), u32(intrinsics.unaligned_load((^u32le)(&text[4]))), text[FRAME_HEAD:]
	#partial switch kind {
	case .Welcome:
		if !c.link.opens || c.greeted {
			return BROKEN
		}
		c.greeted = true
		c.name_count = copy(c.name[:], payload)
		if c == n.hub {
			port := transmute([2]u8)u16le(n.config.port)
			frame_put(n, c, .Serve, 0, port[:])
		}
		return
	case .Serve:
		if len(payload) != 2 || c.peer < 0 || c.inner {
			return BROKEN
		}
		c.port = u16(payload[0]) | u16(payload[1]) << 8
		c.serves = true
		for &other in n.outer { // it was here before, over a connection that has not noticed yet that it is dead
			if &other != c && other.serves && other.state == .Open && other.peer == c.peer {
				conn_end(n, &other, "It has come again")
			}
		}
		return
	case .Ping:
		frame_put(n, c, .Pong, 0, payload[:min(len(payload), 8)])
		return
	case .Pong:
		if len(payload) != 8 {
			return BROKEN
		}
		if sent := u64(intrinsics.unaligned_load((^u64le)(raw_data(payload)))); sent == c.pinged && now >= sent {
			c.trip_us = max(now - sent, 1)
		}
		return
	case .Open:
		if id == 0 || (id & 1 == 1) == c.link.opens || stream_find(c, id) != nil {
			return BROKEN
		}
		if why := stream_in(n, c, id, payload, now); why != "" {
			frame_put(n, c, .Reset, id, transmute([]u8)why)
		}
		return
	}

	s := stream_find(c, id)
	if s == nil {
		return // it was over before the other side knew
	}
	#partial switch kind {
	case .Data:
		cost := len(payload) + FRAME_COST
		if s.peer_done || cost > s.may_come {
			return "It sends more than it may"
		}
		s.may_come -= cost
		switch s.kind {
		case .Free:
		case .Relay:
			if to := stream_find(s.other, s.other_id); to != nil {
				to.may_send -= cost
				frame_put(n, s.other, .Data, to.id, payload)
			}
		case .Circuit:
			other := s.other // the credit can end the link, and all in it
			stream_credit(n, s, cost)
			conn_feed(n, other, payload, now)
		case .Service:
			at := (s.first + s.count) % WINDOW
			first := copy(s.buffer.bytes[at:], payload)
			copy(s.buffer.bytes[:], payload[first:])
			s.count += len(payload)
			stream_credit(n, s, FRAME_COST) // at once, or many small frames would leave no room for bytes
		}
	case .Credit:
		if len(payload) != 4 {
			return BROKEN
		}
		more := int(intrinsics.unaligned_load((^u32le)(raw_data(payload))))
		if more < CREDIT_LEAST || more > WINDOW - s.may_send {
			return BROKEN
		}
		s.may_send += more
		if s.kind == .Relay {
			if to := stream_find(s.other, s.other_id); to != nil {
				to.may_come += more
				frame_put(n, s.other, .Credit, to.id, payload)
			}
		}
	case .End:
		if s.peer_done {
			return BROKEN
		}
		s.peer_done = true
		#partial switch s.kind {
		case .Relay:
			if to := stream_find(s.other, s.other_id); to != nil {
				to.done = true
				frame_put(n, s.other, .End, to.id, nil)
				if s.done {
					to^, s^ = {}, {}
				}
			}
		case .Circuit:
			conn_end(n, s.other, "The other side has ended it")
		}
	case .Reset:
		stream_lose(n, s, string(payload))
	case: return BROKEN
	}
	return
}

// Somebody opens a stream. Returns why that cannot be, or "".
@(private)
stream_in :: proc "contextless" (n: ^Node, c: ^Conn, id: u32, payload: []u8, now: u64) -> string {
	word, argument := string(payload), ""
	for b, i in payload {
		if b == ' ' {
			word, argument = string(payload[:i]), string(payload[i + 1:])
			break
		}
	}
	if len(payload) > TEXT_MOST {
		return "That is too long"
	}
	if word == "relay" {
		return relay_in(n, c, id, argument, now)
	}
	if word == "status" {
		s := stream_new(n, c, .Service, id)
		if s == nil {
			return BUSY
		}
		roster_put(n, s, now)
		stream_end(n, s)
		stream_close(n, s)
		return ""
	}
	for name, service in service_names {
		if word != name {
			continue
		}
		if service not_in n.offers {
			return "This machine does not offer that"
		}
		if c.peer < 0 || service not_in n.config.peers[c.peer].rights {
			return "This machine does not let you do that"
		}
		if buffers_held(n, c.link.peer) >= max(len(n.buffers) / 2, 1) {
			return BUSY
		}
		s := stream_new(n, c, .Service, id)
		if s == nil {
			return BUSY
		}
		s.fresh, s.service = true, service
		s.text_count = copy(s.text[:], argument)
		return ""
	}
	return "There is no such service"
}

@(private)
buffers_held :: proc "contextless" (n: ^Node, peer: Public_Key) -> (count: int) {
	for rows in ([2][]Conn{n.inner, n.outer}) {
		for &c in rows {
			for &s in c.streams {
				count += 1 if s.kind == .Service && c.link.peer == peer else 0
			}
		}
	}
	return
}

@(private)
BUSY :: "There is no room for more at the moment"

@(private)
relay_in :: proc "contextless" (n: ^Node, c: ^Conn, id: u32, name: string, now: u64) -> string {
	if c.inner {
		return "One hub is enough"
	}
	from_hub := c == n.hub
	if from_hub || (n.config.relays && name == n.config.name) { // for ourselves
		s := stream_new(n, c, .Circuit, id)
		if s == nil {
			return BUSY
		}
		inner := conn_new(n.inner, "through the hub" if from_hub else "", now)
		if inner == nil {
			s^ = {}
			return BUSY
		}
		inner.carrier, inner.carrier_id, inner.next_id, inner.peer = c, id, 2, -1
		link_accept(&inner.link)
		s.other = inner
		return ""
	}
	if !n.config.relays || c.peer < 0 {
		return "This machine is not a hub"
	}
	for &to in n.outer {
		if to.state != .Open || !to.serves || n.config.peers[to.peer].name != name {
			continue
		}
		room, held := queue_free(&to.out) - RESERVE - WINDOW, 0
		for &s in to.streams {
			if s.kind != .Free {
				room -= s.may_send // what may still come for it has to fit beside what is there
			}
			held += 1 if s.kind == .Relay && s.other.link.peer == c.link.peer else 0
		}
		if room < 0 || held >= STREAMS_MOST / 2 {
			return BUSY
		}
		there := stream_new(n, &to, .Relay)
		if there == nil {
			return BUSY
		}
		here := stream_new(n, c, .Relay, id)
		if here == nil {
			there^ = {}
			return BUSY
		}
		there.other, there.other_id = c, id
		here.other, here.other_id = &to, there.id
		frame_put(n, &to, .Open, there.id, transmute([]u8)string("relay"))
		return ""
	}
	return "That machine is not here"
}

// -- Streams --

@(private)
stream_find :: proc "contextless" (c: ^Conn, id: u32) -> ^Stream {
	if c != nil {
		for &s in c.streams {
			if s.kind != .Free && s.id == id && !s.lost {
				return &s
			}
		}
	}
	return nil
}

// `id` 0: we open it.
@(private)
stream_new :: proc "contextless" (n: ^Node, c: ^Conn, kind: Stream_Kind, id: u32 = 0) -> ^Stream {
	if c.state != .Open {
		return nil
	}
	for &s in c.streams {
		if s.kind != .Free {
			continue
		}
		buffer: ^Buffer
		if kind == .Service {
			for &b, i in n.buffers {
				if !n.used[i] {
					n.used[i] = true
					buffer = &b
					break
				}
			}
			if buffer == nil {
				return nil
			}
		}
		s = {kind = kind, id = id, conn = c, may_send = WINDOW, may_come = WINDOW, buffer = buffer}
		if id == 0 {
			s.id = c.next_id
			c.next_id += 2
		}
		return &s
	}
	return nil
}

// Tells the other side how much it may send again, once that is worth a frame.
@(private)
stream_credit :: proc "contextless" (n: ^Node, s: ^Stream, taken: int) {
	s.taken += taken
	if s.taken >= CREDIT_LEAST && !s.peer_done && !s.lost {
		more := transmute([4]u8)u32le(s.taken)
		s.may_come += s.taken
		s.taken = 0
		frame_put(n, s.conn, .Credit, s.id, more[:])
	}
}

// It ended from the other side, or its link has.
@(private)
stream_lose :: proc "contextless" (n: ^Node, s: ^Stream, why: string) {
	was := s^
	switch s.kind {
	case .Free:
	case .Relay:
		s^ = {}
		if to := stream_find(was.other, was.other_id); to != nil {
			to^ = {}
			frame_put(n, was.other, .Reset, was.other_id, transmute([]u8)why[:min(len(why), WHY_MOST)])
			conn_free(was.other)
		}
	case .Circuit:
		s^ = {}
		was.other.carrier = nil
		conn_end(n, was.other, "The other side has ended it" if why == "" else why)
	case .Service:
		if !s.lost {
			s.lost = true
			if !s.fresh {
				s.text_count = copy(s.text[:], why)
			}
		}
	}
}

// Opens a stream to a service of the other side. Nil: no room.
service_open :: proc "contextless" (n: ^Node, c: ^Conn, text: []u8) -> ^Stream {
	s := stream_new(n, c, .Service)
	if s != nil {
		frame_put(n, c, .Open, s.id, text)
	}
	return s
}

// The next one that somebody has opened to us. It has to be closed with stream_close.
service_next :: proc "contextless" (n: ^Node) -> ^Stream {
	for rows in ([2][]Conn{n.inner, n.outer}) {
		for &c in rows {
			for &s in c.streams {
				if s.kind == .Service && s.fresh {
					s.fresh = false
					return &s
				}
			}
		}
	}
	return nil
}

// What has come and lies in one piece. Empty and `over`: no more will.
stream_look :: proc "contextless" (s: ^Stream) -> (bytes: []u8, over: bool) {
	bytes = s.buffer.bytes[s.first:][:min(s.count, WINDOW - s.first)]
	return bytes, s.count == 0 && (s.peer_done || s.lost)
}

stream_take :: proc "contextless" (n: ^Node, s: ^Stream, count: int) {
	s.first = (s.first + count) % WINDOW
	s.count -= count
	stream_credit(n, s, count)
}

// How much stream_put would take.
stream_room :: proc "contextless" (s: ^Stream) -> int {
	if s.lost || s.done || s.conn.state != .Open {
		return 0
	}
	return max(min(s.may_send - FRAME_COST, queue_free(&s.conn.out) - RESERVE), 0)
}

// Sends as much as there is room for.
stream_put :: proc "contextless" (n: ^Node, s: ^Stream, bytes: []u8) -> (count: int) {
	for count < len(bytes) {
		size := min(len(bytes) - count, DATA_MOST, stream_room(s))
		if size <= 0 {
			break
		}
		s.may_send -= size + FRAME_COST
		frame_put(n, s.conn, .Data, s.id, bytes[count:][:size])
		count += size
	}
	return
}

stream_end :: proc "contextless" (n: ^Node, s: ^Stream) {
	if !s.done && !s.lost {
		s.done = true
		frame_put(n, s.conn, .End, s.id, nil)
	}
}

// The program is done with it, and `s` means nothing from now on.
stream_close :: proc "contextless" (n: ^Node, s: ^Stream, why := "") {
	c := s.conn
	if !s.lost && !(s.done && s.peer_done) && !(s.done && why == "") {
		frame_put(n, c, .Reset, s.id, transmute([]u8)why)
	}
	for &b, i in n.buffers {
		if &b == s.buffer {
			secret.wipe(&b)
			n.used[i] = false
		}
	}
	s^ = {}
	conn_free(c)
}

// -- Who is there --

/*
A line for each machine, with tabs between: its name, `here`, `online` or `offline`, where it is, the port at which it
listens, too, or 0, microseconds there and back, and the seconds since something came from it. -1: not since the start.
*/
@(private)
roster_put :: proc "contextless" (n: ^Node, s: ^Stream, now: u64) {
	line: [NAME_MOST + WHERE_MOST + 80]u8
	stream_put(n, s, transmute([]u8)fmt.bprintf(line[:], "%s\there\t%s\t%i\t0\t0\n", n.config.name, n.version, n.config.port))
	if !n.config.relays {
		return // whom it knows is nobody's business
	}
	for &peer, i in n.config.peers[:n.config.count] {
		there: ^Conn
		for &c in n.outer {
			if c.state == .Open && c.serves && c.peer == i {
				there = &c
			}
		}
		ago := i64(-1) if peer.seen == 0 else i64((now - peer.seen) / SECOND)
		if there != nil {
			stream_put(n, s, transmute([]u8)fmt.bprintf(line[:], "%s\tonline\t%s\t%i\t%i\t%i\n", peer.name, string(there.place[:there.place_count]), there.port, there.trip_us, ago))
		} else {
			stream_put(n, s, transmute([]u8)fmt.bprintf(line[:], "%s\toffline\t\t0\t0\t%i\n", peer.name, ago))
		}
	}
}

// -- Queues --

@(private)
queue_free :: proc "contextless" (q: ^Queue) -> int {
	return len(q.bytes) - q.count
}

// Room for so many bytes at the end, which count from now on. Nil: there is none.
@(private)
queue_room :: proc "contextless" (q: ^Queue, count: int) -> []u8 {
	if queue_free(q) < count {
		return nil
	}
	if q.first + q.count + count > len(q.bytes) {
		copy(q.bytes, q.bytes[q.first:][:q.count])
		q.first = 0
	}
	q.count += count
	return q.bytes[q.first + q.count - count:][:count]
}