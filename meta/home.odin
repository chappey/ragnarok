package meta

import "core:crypto/legacy/sha1"
import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:thread"
import "core:time"

/*
A web server for the files in tests/vm/home, so that a scenario can see what `browse` does with a page of a site. QEMU shows
the loopback of this computer to the machine as 10.0.2.2, which is an address at home like that of a printer. It takes one
question after the other, and answers from this folder only, by the name of the file. `echo` is no file: it says what it
was asked, and its query says how. `socket` is a WebSocket that sends back what it gets. A second port has the same, as the
server of another site.
https://www.qemu.org/docs/master/system/devices/net.html#using-the-user-mode-network-stack
*/

HOME       :: "tests/vm/home"
HOME_WORDS :: "{home}" // in a step, for its address
HOME_OTHER :: "{other}" // for the host and the second port, without `http://`

// Starts it at the first line that names it.
home_put :: proc(m: ^Machine, line: string) -> string {
	if !strings.contains(line, HOME_WORDS) && !strings.contains(line, HOME_OTHER) {
		return line
	}
	for &port in m.home {
		if port != 0 {
			continue
		}
		listener, err := net.listen_tcp({net.IP4_Loopback, 0})
		if err != nil {
			fail("cannot listen for the web server of the scenarios: %v", err)
		}
		place, place_err := net.bound_endpoint(listener)
		if place_err != nil {
			fail("the web server of the scenarios has no port: %v", place_err)
		}
		port = place.port
		thread.create_and_start_with_poly_data(listener, home_serve, self_cleanup = true)
	}
	text, _ := strings.replace_all(line, HOME_WORDS, fmt.tprintf("http://10.0.2.2:%d", m.home[0]))
	text, _ = strings.replace_all(text, HOME_OTHER, fmt.tprintf("10.0.2.2:%d", m.home[1]))
	return text
}

@(private = "file")
home_serve :: proc(listener: net.TCP_Socket) {
	for {
		socket, _, err := net.accept_tcp(listener)
		if err != nil {
			return
		}
		net.set_option(socket, .Receive_Timeout, 5 * time.Second)
		if home_answer(socket) {
			continue // somebody else has it now
		}
		net.shutdown(socket, .Send)
		net.close(socket)
		free_all(context.temp_allocator)
	}
}

@(private = "file")
home_answer :: proc(socket: net.TCP_Socket) -> (is_kept: bool) {
	asked: [16384]u8
	count := 0
	for !strings.contains(string(asked[:count]), "\r\n\r\n") {
		read, err := net.recv_tcp(socket, asked[count:])
		if err != nil || read == 0 {
			return
		}
		count += read
	}
	words := strings.fields(string(asked[:count]), context.temp_allocator)
	name, query := words[1] if len(words) > 1 else "/", ""
	if at := strings.index_byte(name, '?'); at >= 0 {
		name, query = name[:at], name[at + 1:]
	}
	name = name[strings.last_index_byte(name, '/') + 1:]
	if name == "echo" {
		echo_answer(socket, asked[:], count, words[0], query)
		return
	}
	if name == "socket" {
		return socket_answer(socket, string(asked[:count]))
	}
	data, err := os.read_entire_file(fmt.tprintf("%s/%s", HOME, name), context.temp_allocator)
	type := "text/plain"
	switch {
	case strings.has_suffix(name, ".html"): type = "text/html; charset=utf-8"
	case strings.has_suffix(name, ".js"):   type = "text/javascript"
	case strings.has_suffix(name, ".css"):  type = "text/css"
	case strings.has_suffix(name, ".xml"):  type = "application/rss+xml"
	}
	head := fmt.tprintf(
		"HTTP/1.1 %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\n\r\n",
		"200 OK" if err == nil else "404 Not Found", type, len(data))
	net.send_tcp(socket, transmute([]u8)head)
	net.send_tcp(socket, data)
	return
}

@(private = "file")
field :: proc(head, name: string) -> string {
	head := head
	for line in strings.split_lines_iterator(&head) {
		if colon := strings.index_byte(line, ':'); colon > 0 && strings.equal_fold(line[:colon], name) {
			return strings.trim_space(line[colon + 1:])
		}
	}
	return ""
}

// Speaks the first protocol that it is offered, and says first where the page is from. https://www.rfc-editor.org/rfc/rfc6455.html#section-4.2.2
@(private = "file")
socket_answer :: proc(socket: net.TCP_Socket, asked: string) -> (is_kept: bool) {
	digest: [sha1.DIGEST_SIZE]u8
	c: sha1.Context
	sha1.init(&c)
	sha1.update(&c, transmute([]u8)field(asked, "Sec-WebSocket-Key"))
	sha1.update(&c, transmute([]u8)string("258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
	sha1.final(&c, digest[:])
	protocol := field(asked, "Sec-WebSocket-Protocol")
	if comma := strings.index_byte(protocol, ','); comma >= 0 {
		protocol = protocol[:comma]
	}
	line := fmt.tprintf("Sec-WebSocket-Protocol: %s\r\n", protocol) if protocol != "" else ""
	head := fmt.tprintf("HTTP/1.1 101 On\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n%s\r\n", base64.encode(digest[:], allocator = context.temp_allocator), line)
	net.send_tcp(socket, transmute([]u8)head)
	frame_send(socket, 1, transmute([]u8)fmt.tprintf("from %s, cookie %s", field(asked, "Origin"), field(asked, "Cookie")))
	thread.create_and_start_with_poly_data(socket, socket_serve, self_cleanup = true)
	return true
}

@(private = "file")
frame_send :: proc(socket: net.TCP_Socket, op: u8, data: []u8) {
	head := [10]u8{0 = 0x80 | op}
	n := len(data)
	switch {
	case n < 126:     head[1] = u8(n); net.send_tcp(socket, head[:2])
	case n < 1 << 16: head[1], head[2], head[3] = 126, u8(n >> 8), u8(n); net.send_tcp(socket, head[:4])
	case:
		head[1] = 127
		for i in 0 ..< 8 {
			head[2 + i] = u8(n >> uint(8 * (7 - i)))
		}
		net.send_tcp(socket, head[:10])
	}
	net.send_tcp(socket, data)
}

// Sends each message back, whole. After `bye` it ends with a code of its own.
@(private = "file")
socket_serve :: proc(socket: net.TCP_Socket) {
	defer {
		net.shutdown(socket, .Send)
		net.close(socket)
		free_all(context.temp_allocator)
	}
	read :: proc(socket: net.TCP_Socket, into: []u8) -> bool {
		for count := 0; count < len(into); {
			n, err := net.recv_tcp(socket, into[count:])
			if err != nil || n == 0 {
				return false
			}
			count += n
		}
		return true
	}
	net.set_option(socket, .Receive_Timeout, 60 * time.Second)
	whole: [dynamic]u8
	defer delete(whole)
	op: u8
	for {
		head: [2]u8
		read(socket, head[:]) or_break
		size := int(head[1] & 127)
		more: [8]u8
		if size >= 126 {
			more_count := 2 if size == 126 else 8
			read(socket, more[:more_count]) or_break
			size = 0
			for b in more[:more_count] {
				size = size << 8 | int(b)
			}
		}
		mask: [4]u8
		read(socket, mask[:]) or_break
		if size > 32 << 20 {
			return
		}
		at := len(whole)
		resize(&whole, at + size)
		read(socket, whole[at:]) or_break
		for &b, i in whole[at:] {
			b ~= mask[i & 3]
		}
		if head[0] & 15 != 0 {
			op = head[0] & 15
		}
		if head[0] & 0x80 == 0 {
			continue
		}
		if op == 8 {
			frame_send(socket, 8, whole[:])
			return
		}
		if string(whole[:]) == "bye" {
			frame_send(socket, 8, transmute([]u8)string("\x0f\xa1so long")) // 4001
			time.sleep(500 * time.Millisecond)
			return
		}
		frame_send(socket, op, whole[:])
		clear(&whole)
	}
}

/*
Says as JSON what it was asked: the method, some of the fields, the body, and how often a browser has asked before a
request. In the query, `origin` allows the page that asks, `use` also what it wants to send, `to=<address>` sends it on
there, and `slow` waits for 2 s.
*/
@(private = "file")
echo_answer :: proc(socket: net.TCP_Socket, asked: []u8, count: int, method, query: string) {
	@(static) questions: int
	count := count
	head_end := strings.index(string(asked[:count]), "\r\n\r\n") + 4
	head := string(asked[:head_end])
	bytes, _ := strconv.parse_int(field(head, "Content-Length"))
	for count < min(head_end + bytes, len(asked)) {
		read, err := net.recv_tcp(socket, asked[count:])
		if err != nil || read == 0 {
			return
		}
		count += read
	}
	if method == "OPTIONS" {
		questions += 1
	}
	if strings.contains(query, "slow") {
		time.sleep(2 * time.Second)
	}
	out := strings.builder_make(context.temp_allocator)
	to := strings.index(query, "to=")
	fmt.sbprintf(&out, "HTTP/1.1 %s\r\nConnection: close\r\nX-Hidden: 1\r\nContent-Type: application/json\r\n", "307 On" if to >= 0 else "201 Made")
	if to >= 0 {
		fmt.sbprintf(&out, "Location: %s\r\n", query[to + 3:])
	}
	if strings.contains(query, "origin") {
		fmt.sbprintf(&out, "Access-Control-Allow-Origin: %s\r\n", field(head, "Origin"))
	}
	if strings.contains(query, "use") {
		fmt.sbprintf(&out, "Access-Control-Allow-Methods: PUT\r\nAccess-Control-Allow-Headers: %s\r\n", field(head, "Access-Control-Request-Headers"))
	}
	Echo :: struct {
		method, cookie, origin, key, type, body: string,
		questions: int,
	}
	body, _ := json.marshal(Echo{
		method, field(head, "Cookie"), field(head, "Origin"), field(head, "Authorization"), field(head, "Content-Type"), string(asked[head_end:count]), questions,
	}, allocator = context.temp_allocator)
	fmt.sbprintf(&out, "Content-Length: %d\r\n\r\n%s", len(body), string(body))
	net.send_tcp(socket, out.buf[:])
}
