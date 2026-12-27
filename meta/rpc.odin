package meta

import "base:runtime"
import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:math/rand"
import "core:net"
import "core:os"
import "core:strings"
import "core:time"

// The host's end of the channel to the bridge. Only a machine that was started with --rpc has one, and only
// programs on this computer reach it: they have all that the user of that machine has. Services 24

RPC_PORT     :: 47110 // our choice
CREDIT_BYTES :: 32 * 1024 // as in userspace/programs/bridge
READY_WAIT   :: 250 * time.Millisecond // our choice: what is sent before the bridge runs is lost, so this is how late we notice it
READY_TRIES  :: 240 // our choice: a minute, and a machine starts in less
ANSWER_LIMIT :: 11 * time.Minute // the longest a call may take is ten

// Sends one request, and prints its result. With - the params come from the input.
rpc :: proc(to: Rpc_Target, method, argument, part: string) {
	params, picture := argument, ""
	switch {
	case method == "get" || method == "put":
		if argument == "" || part == "" {
			fail("rpc get <there> <here>, or rpc put <here> <there>, where a path there is such as 1:/notes/a.txt")
		}
		wire := rpc_open(to)
		if method == "get" {
			file_get(&wire, argument, part)
		} else {
			file_put(&wire, argument, part)
		}
		wire_close(&wire)
		return
	case method == "":
		fail("rpc needs a method; 'rpc describe' lists them")
	case argument == "-":
		input, err := os.read_entire_file(os.stdin, context.allocator)
		if err != nil {
			fail("cannot read the input: %v", err)
		}
		params = string(input)
	case method == "screenshot" && argument != "" && argument[0] != '{':
		params, picture = fmt.tprintf("{{\"rect\":[%s]}}", part) if part != "" else "", argument
	}
	if strings.trim_space(params) == "" {
		params = "{}"
	}
	params = params_line(params)

	wire := rpc_open(to)
	result, object := rpc_ask(&wire, method, params)
	wire_close(&wire)
	if picture != "" {
		picture_write(picture, object)
		fmt.println("Saved", picture)
		return
	}
	fmt.println(result)
	if !(object["ok"].(json.Boolean) or_else true) {
		os.exit(1)
	}
}

// Brings a file of any size, in parts. It gets its name here once all of it has come.
file_get :: proc(wire: ^Wire, from, to: string) {
	began := time.tick_now()
	new := fmt.tprintf("%s.%d.part", to, os.get_pid())
	file, err := os.create(new)
	if err != nil {
		fail("cannot write %s: %v", new, err)
	}
	at, size := 0, -1
	version := 0
	stop :: proc(file: ^os.File, new, format: string, args: ..any) -> ! {
		os.close(file)
		os.remove(new)
		fail(format, ..args)
	}
	for at != size {
		memory := runtime.default_temp_allocator_temp_begin()
		_, object, why := rpc_call(wire, "file_read", fmt.tprintf(`{{"path":%s,"offset":%d}}`, json_text(from), at), ANSWER_LIMIT)
		if why == "" && !(object["ok"].(json.Boolean) or_else false) {
			why = fmt.tprint(object["stderr"])
		}
		if why != "" {
			stop(file, new, "%s: %s", from, why)
		}
		now := json_int(object["version"])
		if size < 0 {
			size, version = json_int(object["size"]), now
		} else if now != version {
			stop(file, new, "%s was changed meanwhile", from)
		}
		text, _ := object["data"].(json.String)
		data, base64_err := base64.decode(text)
		if base64_err != nil || len(data) == 0 && at < size || at + len(data) > size {
			stop(file, new, "%s: invalid data at byte %d of %d", from, at, size)
		}
		if _, write_err := os.write(file, data); write_err != nil {
			stop(file, new, "cannot write %s: %v", new, write_err)
		}
		at += len(data)
		runtime.default_temp_allocator_temp_end(memory) // nothing else is freed here, but a large file has many parts
	}
	os.close(file)
	if rename_err := os.rename(new, to); rename_err != nil {
		os.remove(new)
		fail("cannot write %s: %v", to, rename_err)
	}
	transfer_tell(to, size, began)
}

file_put :: proc(wire: ^Wire, from, to: string) {
	PART :: 11 * 64 * 1024 // the bridge takes whole 64 KiB, and 1 MiB of JSON
	to := to
	if strings.has_suffix(to, "/") {
		to = fmt.tprintf("%s%s", to, from[strings.last_index_any(from, "/\\") + 1:])
	}
	began := time.tick_now()
	file, err := os.open(from)
	size, size_err := os.file_size(file)
	if err != nil || size_err != nil {
		fail("cannot read %s: %v", from, err if err != nil else size_err)
	}
	defer os.close(file)
	part := make([]u8, PART)
	for at := 0; at == 0 || at < int(size); at += PART {
		memory := runtime.default_temp_allocator_temp_begin()
		count := min(PART, int(size) - at)
		if count > 0 {
			if _, read_err := os.read_at_least(file, part[:count], count); read_err != nil {
				fail("cannot read %s: %v", from, read_err)
			}
		}
		data := base64.encode(part[:count])
		rpc_ask(wire, "file_write", fmt.tprintf(`{{"path":%s,"offset":%d,"last":%v,"data":"%s"}}`, json_text(to), at, at + count == int(size), data))
		runtime.default_temp_allocator_temp_end(memory) // nothing else is freed here, but a large file has many parts
	}
	transfer_tell(to, int(size), began)
}

transfer_tell :: proc(path: string, size: int, began: time.Tick) {
	seconds := time.duration_seconds(time.tick_since(began))
	fmt.printfln("Saved %s, %s in %.1fs", path, size_text(i64(size)), seconds)
}

// What came of a screenshot
picture_write :: proc(path: string, object: json.Object) {
	text, _ := object["png"].(json.String)
	png, base64_err := base64.decode(text)
	if base64_err != nil || !(object["ok"].(json.Boolean) or_else false) {
		fail("no picture: %v", object["stderr"])
	}
	write_file(path, png)
}

// The machine that is meant: one on this computer, or one on the network.
Rpc_Target :: struct {
	host: string, // "" for this computer
	port: int,
	key:  string, // the file with the key that both have
	mesh: Mesh_Options, // with a peer: that machine of the mesh
}

rpc_target_read :: proc(args: []string) -> (to: Rpc_Target, rest: []string) {
	to, rest = {port = RPC_PORT, key = PUPPET_FILE, mesh = {folder = MESH_FOLDER}}, args
	for len(rest) > 0 && strings.has_prefix(rest[0], "--") {
		name, value := option_split(rest[0])
		switch name {
		case "--port": to.port = port_read(value)
		case "--host": to.host = value
		case "--key":  to.key = value
		case:
			if !mesh_option_read(&to.mesh, rest[0]) {
				return
			}
		}
		rest = rest[1:]
	}
	return
}

rpc_open :: proc(to: Rpc_Target) -> Wire {
	wire := rpc_try(to, READY_TRIES)
	if wire.broken != "" {
		fail("%s", wire.broken)
	}
	return wire
}

// The same for a machine that may not be there: the connection says so then.
rpc_try :: proc(to: Rpc_Target, tries: int) -> (wire: Wire) {
	if to.mesh.peer != "" {
		m := mesh_join(to.mesh)
		return {mesh = m, secret = true, broken = m.broken}
	}
	if to.host != "" {
		return lan_open(to.host, to.port, puppet_key(path = to.key))
	}
	socket, dial_err := net.dial_tcp(net.IP4_Loopback, to.port)
	if dial_err != nil {
		wire.broken = fmt.tprintf("no machine listens at port %d; start one with 'run --rpc=%d'", to.port, to.port)
		return
	}
	wire.socket = socket
	rpc_ready(&wire, rpc_id(), tries)
	return
}

rpc_id :: proc() -> string {
	return fmt.tprintf("%d-%d", os.get_pid(), time.now()._nsec)
}

// Sends a request, whose params are one line, and waits for what comes of it.
rpc_ask :: proc(wire: ^Wire, method, params: string) -> (result: string, object: json.Object) {
	why: string
	if result, object, why = rpc_call(wire, method, params, ANSWER_LIMIT); why != "" {
		fail("%s", why)
	}
	return
}

// The same for whoever goes on without it: `why` is "" if there is a result.
rpc_call :: proc(wire: ^Wire, method, params: string, limit: time.Duration) -> (result: string, object: json.Object, why: string) {
	return rpc_end(wire, rpc_begin(wire, method, params), limit)
}

// Only sends it, for whoever has something to do meanwhile. Returns what rpc_end wants to know.
rpc_begin :: proc(wire: ^Wire, method, params: string) -> (id: string) {
	id = rpc_id()
	rpc_send(wire, fmt.tprintf("\n{{\"id\":\"%s\",\"method\":%s,\"params\":%s}}\n", id, json_text(method), params))
	return
}

rpc_end :: proc(wire: ^Wire, id: string, limit: time.Duration) -> (result: string, object: json.Object, why: string) {
	rpc_wait(wire^, limit)
	response, in_time := rpc_receive(wire, id)
	if !in_time {
		return "", nil, wire.broken if wire.broken != "" else "the machine does not answer any more"
	}
	RESULT :: "\"result\":"
	if !strings.has_prefix(response, RESULT) {
		return "", nil, response
	}
	result = response[len(RESULT):]
	value, json_err := json.parse_string(result, .JSON, true)
	is_object: bool
	if object, is_object = value.(json.Object); json_err != nil || !is_object {
		why = fmt.tprintf("the machine makes no sense: %s", result)
	}
	return
}

/*
A port that nobody listens at, and that no other `meta` takes until this process ends: a file beside what the worktrees
share stands for each. They are below those that Windows gives to connections (49152 and up) and Linux (32768 and up),
as it hands these out one after another, so any program could get one before QEMU listens there.
https://learn.microsoft.com/en-us/troubleshoot/windows-server/networking/default-dynamic-port-range-tcpip-chang
*/
port_free :: proc() -> int {
	FIRST, COUNT :: 20480, 1024 // our choice
	folder := shared_path("ports")
	if folder != "" && os.make_directory_all(folder) != nil && !os.is_dir(folder) {
		folder = ""
	}
	start := rand.int_max(COUNT)
	for i in 0 ..< COUNT {
		port := FIRST + (start + i) % COUNT
		if folder != "" && !host_hold(fmt.tprintf("%s/%d", folder, port)) {
			continue
		}
		if socket, err := net.listen_tcp({net.IP4_Loopback, port}); err == nil { // another program may have it
			net.close(socket)
			return port
		}
	}
	fail("cannot find a free port")
}

// The params as one line, which is what ends a request. A line break between two values means nothing and is
// left out. In a string it has to be written as \n, as RFC 8259, 7 has it for all control characters.
params_line :: proc(params: string) -> string {
	line := strings.builder_make()
	quoted, escaped := false, false
	for i in 0 ..< len(params) {
		c := params[i]
		if quoted && c < ' ' {
			fail("the params have a control character in a string, at byte %d: write it as \\u%04x", i, c)
		}
		if escaped {
			escaped = false
		} else if quoted && c == '\\' {
			escaped = true
		} else if c == '"' {
			quoted = !quoted
		}
		if c != '\r' && c != '\n' {
			strings.write_byte(&line, c)
		}
	}
	// Of the original. Without .JSON this would take JSON5, where a line break can end a comment.
	if !json.is_valid(transmute([]u8)params, .JSON) {
		fail("the params are not JSON: %s", params)
	}
	return strings.to_string(line)
}

// QEMU listens before the machine has started, and what arrives before the bridge runs is lost. So this asks
// for something that changes nothing until there is an answer; only then is the request sent, and only once.
rpc_ready :: proc(wire: ^Wire, id: string, tries: int) {
	rpc_wait(wire^, READY_WAIT)
	for _ in 0 ..< tries {
		rpc_send(wire, fmt.tprintf("\n{{\"id\":\"%s-ready\",\"method\":\"windows\"}}\n", id))
		if _, in_time := rpc_receive(wire, id, "-ready"); in_time || wire.broken != "" {
			return
		}
	}
	wire.broken = "the machine does not answer: it has not started, or is busy with another request"
}

// How long the socket waits for the next bytes.
rpc_wait :: proc(wire: Wire, limit: time.Duration) {
	if wire.mesh != nil { // which notices itself when the other side is gone
		return
	}
	if err := net.set_option(wire.socket, .Receive_Timeout, limit); err != nil {
		fail("cannot limit how long to wait: %v", err)
	}
}

// A whole number, or 0 for anything else.
json_int :: proc(value: json.Value) -> int {
	return int(value.(json.Integer) or_else 0)
}

json_text :: proc(text: string) -> string {
	data, err := json.marshal(text)
	if err != nil {
		fail("cannot write '%s' as JSON", text)
	}
	return string(data)
}

rpc_send :: proc(wire: ^Wire, text: string) {
	wire_send(wire, transmute([]u8)text)
}

// Waits for the response to `id` with `kind` behind it, and returns the rest of it without its last bracket.
// False if nothing came for as long as the socket waits, or the connection is broken. Any other line is told of, and dropped: somebody
// before us did not wait for it.
rpc_receive :: proc(wire: ^Wire, id: string, kind := "") -> (string, bool) {
	start := fmt.tprintf("{{\"id\":\"%s%s\",", id, kind)
	ours := fmt.tprintf("{{\"id\":\"%s", id) // also what comes late to a second question of rpc_ready
	line := strings.builder_make()
	chunk := make([]u8, CREDIT_BYTES)
	paid := 0
	for {
		count, in_time := 0, false
		if wire.broken == "" { // it may be since we sent
			count, in_time = wire_receive(wire, chunk)
		}
		if !in_time {
			return "", false
		}
		for c in chunk[:count] {
			if c != '\n' {
				strings.write_byte(&line, c)
				if !wire.secret && strings.builder_len(line) - paid == CREDIT_BYTES && strings.has_prefix(strings.to_string(line), start) {
					paid += CREDIT_BYTES
					rpc_send(wire, "\n") // so that it goes on
				}
				continue
			}
			text := strings.to_string(line)
			if strings.has_prefix(text, start) {
				return text[len(start):len(text) - 1], true
			}
			if strings.contains(text, "The bridge has started again") {
				wire.broken = "the bridge failed, and has started again"
				return "", false
			}
			if kind == "" && strings.has_prefix(text, "{\"id\":null,") { // it could not even read who asks
				fail("the machine refused the request: %s", text)
			}
			// The firmware talks here too, and one who asked whether the machine is ready can have left before the answer
			if strings.has_prefix(text, "{") && !strings.has_prefix(text, ours) && !strings.contains(text[:min(len(text), 64)], "-ready\",") {
				fmt.eprintfln("warning: dropped an unexpected response: %s", text[:min(len(text), 200)])
			}
			strings.builder_reset(&line)
			paid = 0
		}
	}
}
