package meta

import "core:net"
import "core:sys/windows"

Host_Wait :: struct {
	socket: net.TCP_Socket,
	writes: bool, // it also waits for room
}

// Until there is something to do for one of them, or the time is up.
host_wait :: proc(sockets: []Host_Wait, limit_ms: int) {
	if len(sockets) == 0 { // which WSAPoll does not take
		windows.Sleep(windows.DWORD(limit_ms))
		return
	}
	list := make([]windows.WSA_POLLFD, len(sockets), context.temp_allocator)
	for s, i in sockets {
		list[i] = {fd = windows.SOCKET(s.socket), events = windows.POLLIN | (windows.POLLOUT if s.writes else 0)}
	}
	windows.WSAPoll(raw_data(list), u32(len(list)), i32(limit_ms))
}