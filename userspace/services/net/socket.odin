package net

import "base:intrinsics"
import "lib:ipc"
import "lib:net/url"
import "lib:net/websocket"
import "lib:strings"

/*
WebSockets, one for each channel. A job opens one, and then the main loop looks after it, where nothing waits. What is
said between the two sides to keep it going stays here: the client only has messages. lib:net/websocket knows the frames.
Services 4.28
https://www.rfc-editor.org/rfc/rfc6455.html
*/

SOCKETS_MOST :: 12 // our choice: open ones and those that are being opened, so that pages always find a job and a connection
CLOSE_US     :: 10 * SECOND // our choice: for the server to answer our Close

@(private="file")
CONTROL_ROOM :: websocket.CONTROL_BYTES_MOST + 6 + 22 // one frame of them, and record_seal
@(private="file")
SOCKET_ROOM :: STREAM_ROOM + 2 * CONTROL_ROOM // kept free of messages, for a Pong and a Close
@(private="file")
PART_BYTES_MOST :: RECORD_BYTES_MOST - websocket.HEADER_BYTES_MOST // so that a frame is one record
@(private="file")
PART_BYTES_LEAST :: 1024 // our choice: a message is not cut into smaller ones

Socket :: struct {
	reader:       websocket.Reader,
	at, count:    int, // what of `bytes` is not read yet
	whole:        bool, // the message has ended, which the client does not know yet
	sending:      bool, // the last part from the client was not the end of its message
	pong_due:     bool,
	pong_count:   int,
	pong:         [websocket.CONTROL_BYTES_MOST]u8, // for the last ping only, which is enough: 5.5.3
	closing_at:   u64, // when it is over in any case, once we have sent Close
	over:         bool, // for this reason, and there is no connection any more
	code:         websocket.Code,
	reason:       [128]u8,
	reason_count: int,
	bytes:        [16 * 1024]u8, // as they came
	out:          [RECORD_BYTES_MOST]u8, // one frame
}
#assert(size_of(Socket{}.bytes) >= size_of(Response{}.bytes))
#assert(size_of(Response{}.bytes) >= RECORD_BYTES_MOST) // so that nothing stays in the record when it is moved

// Runs in a job, and leaves what the server said for the client. 4.1
socket_open :: proc "contextless" (c: ^Client, text: string) -> string {
	j := g_job
	r, q := &j.response, &j.request
	stream_close(c)
	secure := strings.starts_fold(text, "wss://")
	if !secure && !strings.starts_fold(text, "ws://") {
		return NO_URL
	}
	rest := text[6 if secure else 5:]
	count := copy(q.url[0][:], "https://" if secure else "http://")
	if count + len(rest) > len(q.url[0]) {
		return NO_URL
	}
	count += copy(q.url[0][count:], rest)
	to, ok := url.parse(string(q.url[0][:count]))
	if !ok {
		return NO_URL
	}
	if len(to.host) > NAME_BYTES_MOST {
		return "That is not the name of a host"
	}
	fields := string(q.fields[:q.field_count])
	if !fields_check(fields) {
		return "A field of the header is not allowed, or makes no sense"
	}
	if sockets_count() > SOCKETS_MOST {
		return "Too many WebSockets are open"
	}
	server_set(&r.server, to.host, to.port, secure)
	for host_is_busy(&r.server) {
		pump(0)
		if client_is_gone() {
			return GONE
		}
	}
	j.opens = true
	defer j.opens = false

	problem: string
	if r.c, problem = server_connect(&r.server, HTTP_1); problem != "" { // always a new one
		return problem
	}
	is_kept := false
	defer if !is_kept {
		if secure {
			tls_close()
		}
		tcp_close(r.c)
	}
	r.secure, r.session, r.stream = secure, nil, nil
	r.at, r.count, r.header_left, r.head_count = 0, 0, HEADER_BYTES_MOST, 0
	bytes := random_bytes()
	r.key = websocket.key_make((^[16]u8)(&bytes)^)
	request_send(r, to)
	head: Head
	if head, problem = head_read(r); problem != "" {
		return problem
	}
	fields_back := string(r.head[:r.head_count])
	if head.status == 101 {
		if problem = response_check(fields_back, fields, string(r.key[:])); problem != "" {
			return problem
		}
		s := (^Socket)(pages_new(size_of(Socket)))
		if s == nil {
			return "Not enough memory"
		}
		if problem = stream_keep(c, r.c, secure); problem != "" {
			pages_drop(s, size_of(Socket))
			return problem
		}
		is_kept = true
		s.count = copy(s.bytes[:], r.bytes[r.at:r.count]) // it may have begun to talk
		c.socket = s
	}
	channel := c.channel
	channel.status, channel.near = u32(head.status), place_now(r.c.to) == .Home
	j.data_count = copy(channel.data[:], fields_back)
	return ""
}

@(private="file")
sockets_count :: proc "contextless" () -> (count: int) {
	for c in g_clients {
		count += 1 if c.socket != nil && !c.socket.over else 0
	}
	for j in g_jobs {
		count += 1 if j != nil && j.sp != 0 && j.op == .Ws_Open else 0
	}
	return
}

// Whether another one is being opened to that host. The rule is for its address, 4.1, but that is not known yet.
@(private="file")
host_is_busy :: proc "contextless" (server: ^Server) -> bool {
	for j in g_jobs {
		if j == nil || j.sp == 0 || !j.opens {
			continue
		}
		other := &j.response.server
		if strings.equal_fold(string(other.host[:other.count]), string(server.host[:server.count])) {
			return true
		}
	}
	return false
}

// Whether the server has understood what we want, and wants no more than that. `head` is what it sent, and `sent` the
// fields of the client. 4.1
response_check :: proc "contextless" (head, sent, key: string) -> string {
	at := 0
	upgrade, _ := ipc.http_field(head, "Upgrade", &at)
	at = 0
	accept, _ := ipc.http_field(head, "Sec-WebSocket-Accept", &at)
	_, twice := ipc.http_field(head, "Sec-WebSocket-Accept", &at) // which 11.3.3 forbids
	right := websocket.accept_make(key)
	if !strings.equal_fold(upgrade, "websocket") || !field_lists(head, "Connection", "upgrade", any_case = true) || accept != string(right[:]) || twice {
		return "The server does not know WebSockets"
	}
	at = 0
	if _, named := ipc.http_field(head, "Sec-WebSocket-Extensions", &at); named {
		return "The server uses an extension that was not requested"
	}
	at = 0
	if protocol, named := ipc.http_field(head, "Sec-WebSocket-Protocol", &at); named {
		_, twice = ipc.http_field(head, "Sec-WebSocket-Protocol", &at) // 11.3.4
		if twice || protocol == "" || !field_lists(sent, "Sec-WebSocket-Protocol", protocol, any_case = false) {
			return "The server chose a protocol that was not requested"
		}
	}
	return ""
}

// Whether a field, which can be there several times, has that in its list.
// https://www.rfc-editor.org/rfc/rfc9110.html#section-5.6.1
@(private="file")
field_lists :: proc "contextless" (fields, name, wanted: string, any_case: bool) -> bool {
	at := 0
	for value in ipc.http_field(fields, name, &at) {
		for rest := value; rest != ""; {
			end := find(rest, ',')
			item := strings.trim(rest[:end] if end >= 0 else rest)
			if item == wanted || any_case && strings.equal_fold(item, wanted) {
				return true
			}
			rest = rest[end + 1:] if end >= 0 else ""
		}
	}
	return false
}

// -- Requests that take no time --

socket_send :: proc "contextless" (c: ^Client) {
	s, channel := c.socket, c.channel
	kind := intrinsics.volatile_load(&channel.kind)
	if s == nil || s.over || s.closing_at != 0 || kind != .Text && kind != .Binary {
		respond(c, .Failed, copy(channel.data[:], "There is no WebSocket, or it does not take that"))
		return
	}
	data := channel.data[:min(intrinsics.volatile_load(&channel.data_count), ipc.NET_DATA_BYTES)]
	taken, sent := socket_put(c, kind, data, bool(intrinsics.volatile_load(&channel.is_last)))
	c.stuffed = !sent || taken < len(data)
	channel.taken = u32(taken)
	respond(c, .End if sent else .Body, 0)
}

// Takes as much of a message as there is room for. An empty one can end another, so whether anything went out is said, too.
socket_put :: proc "contextless" (c: ^Client, kind: ipc.Ws_Kind, data: []u8, is_last: bool) -> (taken: int, sent: bool) {
	s := c.socket
	for !sent || taken < len(data) {
		room := OUT_BYTES - int(c.stream.out_count) - SOCKET_ROOM - websocket.HEADER_BYTES_MOST
		count := min(len(data) - taken, PART_BYTES_MOST)
		if c.stream.state != .Open || room < min(count, PART_BYTES_LEAST) {
			break
		}
		count = min(count, room)
		is_end := is_last && taken + count == len(data)
		op := websocket.Op.More if s.sending else .Text if kind == .Text else .Binary
		if !frame_put(c, op, is_end, data[taken:][:count]) {
			break
		}
		s.sending, sent = !is_end, true
		taken += count
	}
	return
}

// There has to be room for it. Each has a mask of its own, from what the keys of TLS are made of, too. 10.3
@(private="file")
frame_put :: proc "contextless" (c: ^Client, op: websocket.Op, is_end: bool, data: []u8) -> bool {
	bytes := transmute([8]u8)random()
	count := websocket.write(c.socket.out[:], op, is_end, {bytes[0], bytes[1], bytes[2], bytes[3]}, data)
	return stream_put(c, c.socket.out[:count]) == count
}

socket_receive :: proc "contextless" (c: ^Client) {
	s, channel := c.socket, c.channel
	if s == nil {
		respond(c, .Failed, copy(channel.data[:], "There is no WebSocket"))
		return
	}
	count, is_last := socket_take(c, channel.data[:])
	channel.kind, channel.is_last = .None, b32(is_last)
	switch {
	case count > 0 || is_last:
		channel.kind = .Text if s.reader.op == .Text else .Binary
		respond(c, .Body, count)
	case s.over:
		channel.status = u32(s.code)
		respond(c, .End, copy(channel.data[:], s.reason[:s.reason_count]))
	case:
		c.starved = true
		respond(c, .Body, 0)
	}
}

// What has come of one message, and whether that was the end of it.
socket_take :: proc "contextless" (c: ^Client, into: []u8) -> (count: int, is_last: bool) {
	s := c.socket
	for count < len(into) {
		socket_step(c)
		if s.whole {
			s.whole = false
			return count, true
		}
		if s.over || !has_data(s) {
			break
		}
		count += socket_read(c, into[count:])
	}
	return
}

socket_close :: proc "contextless" (c: ^Client) {
	s, channel := c.socket, c.channel
	status := intrinsics.volatile_load(&channel.status)
	size := int(intrinsics.volatile_load(&channel.data_count))
	buffer: [websocket.REASON_BYTES_MOST]u8
	reason := buffer[:copy(buffer[:min(size, len(buffer))], channel.data[:])]
	text: websocket.Utf8
	is_right := websocket.utf8_add(&text, reason) && text.left == 0 && size <= len(buffer)
	if status == 0 {
		is_right &&= size == 0
	} else {
		is_right &&= status <= 0xFFFF && websocket.code_ok(websocket.Code(status))
	}
	if s == nil || !is_right {
		respond(c, .Failed, copy(channel.data[:], "There is no WebSocket, or it cannot end like that"))
		return
	}
	socket_leave(c, websocket.Code(status), reason)
	respond(c, .End, 0)
}

// Sends Close, unless that is done, and then the server has to do the same. 7.1.2
socket_leave :: proc "contextless" (c: ^Client, code: websocket.Code, reason: []u8) {
	s := c.socket
	if !s.over && s.closing_at == 0 {
		s.closing_at = now() + CLOSE_US
		close_put(c, code, reason)
	}
}

// -- What comes in --

/*
Reads up to the next thing that the client has to know, and does the rest. That stays where it is until the client takes
it, and nothing more is read before, so a server can fill no more than the window of its connection. Returns when to
look again in any case.
*/
socket_step :: proc "contextless" (c: ^Client) -> (due: u64) {
	s := c.socket
	for !s.over {
		if s.pong_due && c.stream.state == .Open && OUT_BYTES - int(c.stream.out_count) >= SOCKET_ROOM {
			s.pong_due = false
			frame_put(c, .Pong, true, s.pong[:s.pong_count])
		}
		if s.closing_at != 0 && now() >= s.closing_at {
			socket_end(c, .Lost, "The server did not answer the Close frame")
			break
		}
		if s.whole || has_data(s) {
			break
		}
		if s.at == s.count {
			end: Stream_End
			s.at = 0
			s.count, end = stream_take(c, s.bytes[:])
			if s.count == 0 {
				if end != .None {
					why := stream_problem(c)
					socket_end(c, .Lost, why if why != "" else "The connection ended without a Close frame")
				}
				break
			}
		}
		socket_read(c, nil)
	}
	return 0 if s.over else s.closing_at
}

// Whether a part of a message is there.
@(private="file")
has_data :: proc "contextless" (s: ^Socket) -> bool {
	return s.reader.in_frame && s.at < s.count
}

// Whether socket_take would say anything, after socket_step.
socket_has_news :: proc "contextless" (s: ^Socket) -> bool {
	return s.over || s.whole || has_data(s)
}

@(private="file")
socket_read :: proc "contextless" (c: ^Client, into: []u8) -> (count: int) {
	s := c.socket
	r := &s.reader
	used: int
	event: websocket.Event
	used, count, event = websocket.read(r, s.bytes[s.at:s.count], into)
	s.at += used
	switch event {
	case .None:
	case .Message:
		s.whole = true
	case .Ping:
		s.pong_count = copy(s.pong[:], r.control[:r.control_count])
		s.pong_due = true
	case .Close, .Broken: // 5.5.1, 7.1.7
		if s.closing_at == 0 {
			close_put(c, r.code, nil)
		}
		if event == .Close {
			socket_end(c, r.code, string(r.control[:r.control_count]))
		} else {
			socket_end(c, .Lost, r.problem)
		}
	}
	return
}

@(private="file")
close_put :: proc "contextless" (c: ^Client, code: websocket.Code, reason: []u8) {
	if c.stream.state == .Open && OUT_BYTES - int(c.stream.out_count) >= STREAM_ROOM + CONTROL_ROOM {
		buffer: [websocket.CONTROL_BYTES_MOST]u8
		frame_put(c, .Close, true, websocket.close_make(&buffer, code, reason))
	}
}

// The connection ends now, and the client hears why once it has taken what came before.
@(private="file")
socket_end :: proc "contextless" (c: ^Client, code: websocket.Code, reason: string) {
	s := c.socket
	s.over, s.code = true, code
	s.reason_count = copy(s.reason[:], reason)
	socket_empty(c)
	stream_end(c)
}

// Takes what nobody reads any more, as the connection would be cut otherwise, and our Close with it.
@(private="file")
socket_empty :: proc "contextless" (c: ^Client) {
	for tcp_take(c.stream, c.socket.bytes[:]) > 0 {}
}

// The client goes away, or wants another one.
socket_drop :: proc "contextless" (c: ^Client) {
	if !c.socket.over {
		if c.socket.closing_at == 0 {
			close_put(c, .Leaving, nil)
		}
		socket_empty(c)
	}
	pages_drop(c.socket, size_of(Socket))
	c.socket = nil
}
