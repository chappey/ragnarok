package meta

import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:thread"
import "core:time"

/*
A web server for the files in tests/vm/home, so that a scenario can see what `browse` does with a page of a site. QEMU shows
the loopback of this computer to the machine as 10.0.2.2, which is an address at home like that of a printer. It takes one
question after the other, and answers from this folder only, by the name of the file.
https://www.qemu.org/docs/master/system/devices/net.html#using-the-user-mode-network-stack
*/

HOME       :: "tests/vm/home"
HOME_WORDS :: "{home}" // in a step, for its address

// Starts it at the first line that names it.
home_put :: proc(m: ^Machine, line: string) -> string {
	if !strings.contains(line, HOME_WORDS) {
		return line
	}
	if m.home == 0 {
		listener, err := net.listen_tcp({net.IP4_Loopback, 0})
		if err != nil {
			fail("cannot listen for the web server of the scenarios: %v", err)
		}
		place, place_err := net.bound_endpoint(listener)
		if place_err != nil {
			fail("the web server of the scenarios has no port: %v", place_err)
		}
		m.home = place.port
		thread.create_and_start_with_poly_data(listener, home_serve, self_cleanup = true)
	}
	text, _ := strings.replace_all(line, HOME_WORDS, fmt.tprintf("http://10.0.2.2:%d", m.home))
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
		home_answer(socket)
		net.shutdown(socket, .Send)
		net.close(socket)
		free_all(context.temp_allocator)
	}
}

@(private = "file")
home_answer :: proc(socket: net.TCP_Socket) {
	asked: [8192]u8
	count := 0
	for !strings.contains(string(asked[:count]), "\r\n\r\n") {
		read, err := net.recv_tcp(socket, asked[count:])
		if err != nil || read == 0 {
			return
		}
		count += read
	}
	words := strings.fields(string(asked[:count]), context.temp_allocator)
	name := words[1] if len(words) > 1 else "/"
	if query := strings.index_byte(name, '?'); query >= 0 {
		name = name[:query]
	}
	name = name[strings.last_index_byte(name, '/') + 1:]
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
}
