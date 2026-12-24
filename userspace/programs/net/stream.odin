package net

import "lib:ipc"
import "lib:sys"
import "base:intrinsics"

// Connections that a client uses as it likes, one for each channel. Only opening one waits. Services 4.14

stream_open :: proc "contextless" (c: ^Client, host: string) -> string {
	port := intrinsics.volatile_load(&c.channel.port)
	if port == 0 || port > 65535 {
		return "A port is a number from 1 to 65535"
	}
	stream_close(c)
	connection, problem := host_connect(host, u16(port))
	if problem == "" {
		c.stream, connection.job = connection, nil
		c.starved, c.stuffed = false, false
	}
	return problem
}

stream_send :: proc "contextless" (c: ^Client) {
	s, channel := c.stream, c.channel
	if s == nil || s.state != .Open {
		stream_fail(c)
		return
	}
	data := channel.data[:min(intrinsics.volatile_load(&channel.data_count), ipc.NET_DATA_BYTES)]
	taken := tcp_queue(s, data)
	c.stuffed = taken < len(data)
	channel.taken = u32(taken)
	respond(c, .End, 0)
}

stream_receive :: proc "contextless" (c: ^Client) {
	s, channel := c.stream, c.channel
	if s == nil {
		stream_fail(c)
		return
	}
	count := tcp_take(s, channel.data[:])
	count += tcp_take(s, channel.data[count:]) // it may lie in two parts
	switch {
	case count > 0:        respond(c, .Body, count)
	case s.peer_finished:  respond(c, .End, 0)
	case s.state != .Open: stream_fail(c)
	case:
		c.starved = true
		respond(c, .Body, 0)
	}
}

@(private="file")
stream_fail :: proc "contextless" (c: ^Client) {
	why := c.stream.problem if c.stream != nil else "There is no connection"
	respond(c, .Failed, copy(c.channel.data[:], why if why != "" else "The connection is over"))
}

stream_close :: proc "contextless" (c: ^Client) {
	if c.stream != nil {
		tcp_close(c.stream)
		c.stream = nil
	}
}

// Wakes whoever waits for data or room.
streams_tell :: proc "contextless" () {
	for &c in g_clients {
		if c.port != 0 && c.starved && listener_next(&c) != nil {
			c.starved = false
			intrinsics.atomic_add(&c.channel.news, 1)
			sys.event_raise(c.peer)
			continue
		}
		s := c.stream
		if s == nil {
			continue
		}
		over := s.state != .Open
		if c.starved && (over || s.in_count > 0 || s.peer_finished) || c.stuffed && (over || s.out_count < OUT_BYTES / 2) {
			c.starved, c.stuffed = false, false
			intrinsics.atomic_add(&c.channel.news, 1)
			sys.event_raise(c.peer)
		}
	}
}
