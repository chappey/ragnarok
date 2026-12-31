package net

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"

// Connections that a client uses as it likes, one for each channel. Only opening one waits. With TLS the keys stay here,
// and the client has what is inside. [doc:services/04-net#4] (4.14)

STREAM_ROOM :: REPLY_BYTES + 22 // kept free for what TLS has to say by itself, and for record_seal

stream_open :: proc "contextless" (c: ^Client, host: string) -> string {
	port, secure := intrinsics.volatile_load(&c.channel.port), bool(intrinsics.volatile_load(&c.channel.secure))
	if port == 0 || port > 65535 {
		return "A port is a number from 1 to 65535"
	}
	if len(host) > NAME_BYTES_MOST {
		return "That is not the name of a host"
	}
	stream_close(c)
	server := &g_job.response.server
	server_set(server, host, u16(port), secure)
	connection, problem := server_connect(server, "")
	if problem != "" {
		return problem
	}
	if problem = stream_keep(c, connection, secure); problem != "" {
		tls_close()
		tcp_close(connection)
	}
	return problem
}

// Makes what the job has opened the one of its client, for the main loop to look after.
stream_keep :: proc "contextless" (c: ^Client, connection: ^Connection, secure: bool) -> string {
	if secure {
		c.tls = (^Tls)(pages_new(size_of(Tls)))
		if c.tls == nil {
			return "Not enough memory"
		}
		tls_move(c.tls)
	}
	c.stream, connection.job = connection, nil
	c.starved, c.stuffed = false, false
	return ""
}

stream_send :: proc "contextless" (c: ^Client) {
	if c.stream == nil || c.stream.state != .Open || c.tls != nil && c.tls.problem != "" {
		stream_fail(c)
		return
	}
	channel := c.channel
	data := channel.data[:min(intrinsics.volatile_load(&channel.data_count), ipc.NET_DATA_BYTES)]
	taken := stream_put(c, data)
	c.stuffed = taken < len(data)
	channel.taken = u32(taken)
	respond(c, .End, 0)
}

// Takes as much as there is room for.
stream_put :: proc "contextless" (c: ^Client, data: []u8) -> (taken: int) {
	if c.tls == nil {
		return tcp_queue(c.stream, data)
	}
	ours := g_tls
	g_tls = c.tls
	defer g_tls = ours
	for taken < len(data) {
		room := OUT_BYTES - int(c.stream.out_count) - STREAM_ROOM
		count := min(len(data) - taken, room, RECORD_BYTES_MOST)
		if count <= 0 || !tls_write(data[taken:][:count]) {
			break
		}
		taken += count
	}
	return
}

stream_receive :: proc "contextless" (c: ^Client) {
	if c.stream == nil {
		stream_fail(c)
		return
	}
	count, over := stream_take(c, c.channel.data[:])
	switch {
	case count > 0:       respond(c, .Body, count)
	case over == .Done:   respond(c, .End, 0)
	case over == .Broken: stream_fail(c)
	case:
		c.starved = true
		respond(c, .Body, 0)
	}
}

Stream_End :: enum u8 {
	None, // there may be more later
	Done, // the other side has said that it was all
	Broken,
}

// What has come, or if there is nothing, whether there ever will be.
stream_take :: proc "contextless" (c: ^Client, into: []u8) -> (count: int, end: Stream_End) {
	s, t := c.stream, c.tls
	if t == nil {
		count = tcp_take(s, into)
		count += tcp_take(s, into[count:]) // it may lie in two parts
		return count, .Done if s.peer_finished else .None if s.state == .Open else .Broken
	}
	ours := g_tls
	g_tls = t
	defer g_tls = ours
	for count < len(into) && (t.at < t.count || stream_has_record(c) && tls_record_take()) {
		n := copy(into[count:], t.record[t.at:t.count])
		t.at += n
		count += n
	}
	switch {
	case count > 0:
	case t.over:
		end = .Done
	case t.problem != "" || s.state != .Open:
		end = .Broken
	case s.peer_finished && !tls_has_record(s): // whoever cut it off need not be the server. [spec:rfc-8446#6.1]
		t.problem, end = "The connection ended before the server said so", .Broken
	}
	return
}

// Whether a record can be read, which may need an answer. Without room for one the other side has to take ours first.
@(private="file")
stream_has_record :: proc "contextless" (c: ^Client) -> bool {
	s, t := c.stream, c.tls
	return !t.over && t.problem == "" && tls_has_record(s) && (s.state != .Open || OUT_BYTES - s.out_count >= REPLY_BYTES)
}

// Whether stream_take would say anything.
stream_has_news :: proc "contextless" (c: ^Client) -> bool {
	s, t := c.stream, c.tls
	if s.state != .Open {
		return true
	}
	if t == nil {
		return s.in_count > 0 || s.peer_finished
	}
	return t.at < t.count || t.over || t.problem != "" || stream_has_record(c) || s.peer_finished && !tls_has_record(s)
}

@(private="file")
stream_fail :: proc "contextless" (c: ^Client) {
	why := stream_problem(c) if c.stream != nil else "There is no connection"
	respond(c, .Failed, copy(c.channel.data[:], why if why != "" else "The connection is over"))
}

stream_problem :: proc "contextless" (c: ^Client) -> string {
	return c.tls.problem if c.tls != nil && c.tls.problem != "" else c.stream.problem
}

// Ends whatever the client has open.
stream_close :: proc "contextless" (c: ^Client) {
	if c.socket != nil {
		socket_drop(c)
	}
	stream_end(c)
}

stream_end :: proc "contextless" (c: ^Client) {
	if c.tls != nil {
		if c.stream.state == .Open && OUT_BYTES - c.stream.out_count >= REPLY_BYTES {
			ours := g_tls
			g_tls = c.tls
			tls_close()
			g_tls = ours
		}
		intrinsics.mem_zero_volatile(c.tls, size_of(Tls))
		pages_drop(c.tls, size_of(Tls))
		c.tls = nil
	}
	if c.stream != nil {
		tcp_close(c.stream)
		c.stream = nil
	}
}

// Looks after the WebSockets, and wakes whoever waits for data or room.
streams_tell :: proc "contextless" () -> (due: u64) {
	for &c in g_clients {
		if c.channel == nil {
			continue
		}
		news: bool
		if s := c.socket; s != nil {
			due = sooner(due, socket_step(&c))
			news = c.starved && socket_has_news(s) || c.stuffed && s.over
		}
		if c.port != 0 && c.starved && listener_next(&c) != nil {
			c.starved = false
			client_notify(&c)
			continue
		}
		if s := c.stream; s != nil {
			news ||= c.socket == nil && c.starved && stream_has_news(&c) || c.stuffed && (s.state != .Open || s.out_count < OUT_BYTES / 2)
		}
		if news {
			c.starved, c.stuffed = false, false
			client_notify(&c)
		}
	}
	return
}

// Has it ask again.
client_notify :: proc "contextless" (c: ^Client) {
	intrinsics.atomic_add(&c.channel.news, 1)
	sys.event_raise(c.peer)
}
