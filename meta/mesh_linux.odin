package meta

import "core:net"
import "core:sys/linux"

Host_Wait :: struct {
	socket: net.TCP_Socket,
	writes: bool, // it also waits for room
}

// Until there is something to do for one of them, or the time is up.
host_wait :: proc(sockets: []Host_Wait, limit_ms: int) {
	list := make([]linux.Poll_Fd, len(sockets), context.temp_allocator)
	for s, i in sockets {
		list[i] = {fd = linux.Fd(s.socket), events = {.IN, .OUT} if s.writes else {.IN}}
	}
	linux.poll(list, i32(limit_ms))
}