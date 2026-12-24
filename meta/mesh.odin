package meta

import "../userspace/lib/mesh"
import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:thread"
import "core:time"
import "base:runtime"

/*
This computer as a part of a mesh: the hub that others connect to, or somebody who wants something of a machine, through
the hub or straight. All of the protocol is lib:mesh, the same code as in the bridge. docs/services.md, 76
*/

MESH_NAME    :: "mesh"
MESH_FOLDER  :: "build/" + MESH_NAME
NODE_FILE    :: "node.key"
LIST_FILE    :: "mesh.ini"
JOIN_LIMIT   :: 10 * time.Second // our choice: until the hub or a machine has to have answered
DIRECT_LIMIT :: 700 * time.Millisecond // our choice: a host on the same link answers in less, and others go through the hub
HUB_ROWS     :: 2 * mesh.PEERS_MOST // our choice: also for those who have not said who they are
LIST_TICK    :: 2 * time.Second // our choice: how soon the hub sees that the list has changed

Mesh_Options :: struct {
	folder: string, // with the key of this computer, and the list
	hub:    string, // instead of the one in the list
	at:     string, // the machine itself, without a hub
	peer:   string,
	listen: string,
	list:   string,
	name:   string,
	input:  bool,
}

// A socket, and the link over it.
Mesh_Line :: struct {
	socket: net.TCP_Socket,
	conn:   ^mesh.Conn, // nil: a free row
	told:   bool, // that it is there
}

Mesh :: struct {
	node:   mesh.Node,
	config: mesh.Config,
	lines:  []Mesh_Line,
	peer:   ^mesh.Conn, // the machine that is wanted
	way:    string, // to it
	stream: ^mesh.Stream, // of a Wire
	broken: string, // why nothing more will come
}

mesh_command :: proc(args: []string) {
	o, rest := mesh_options_read(args)
	word := rest[0] if len(rest) > 0 else ""
	if word == "" {
		fail("mesh needs a command\n%s", USAGE)
	}
	more, words := mesh_options_read(rest[1:], o)
	o = more
	argument := words[0] if len(words) > 0 else ""
	switch word {
	case "keygen": mesh_keygen(o)
	case "hub":    mesh_hub(o)
	case "status": mesh_status(o)
	case "rpc":
		peer_needed(o)
		rpc({mesh = o}, argument, words[1] if len(words) > 1 else "", words[2] if len(words) > 2 else "")
	case "deploy":
		peer_needed(o)
		deploy(concat(args[:len(args) - len(rest)], rest[1:]))
	case "ls":     mesh_list(o, argument)
	case "get":    mesh_get(o, argument, words[1] if len(words) > 1 else "")
	case "put":    mesh_put(o, argument, words[1] if len(words) > 1 else "")
	case "mkdir":  mesh_change(o, "make", argument)
	case "rm":     mesh_change(o, "remove", argument)
	case "cpu":    mesh_cpu(o, words)
	case:          fail("mesh has no command '%s'\n%s", word, USAGE)
	}
}

// Takes the options in front of the first word that is none.
mesh_options_read :: proc(args: []string, before := Mesh_Options{folder = MESH_FOLDER}) -> (o: Mesh_Options, rest: []string) {
	o, rest = before, args
	for len(rest) > 0 && mesh_option_read(&o, rest[0]) {
		rest = rest[1:]
	}
	return
}

mesh_option_read :: proc(o: ^Mesh_Options, arg: string) -> bool {
	name, value := option_split(arg)
	switch name {
	case "--dir":    o.folder = value
	case "--hub":    o.hub = value
	case "--at":     o.at = value
	case "--peer":   o.peer = value
	case "--listen": o.listen = value
	case "--peers":  o.list = value
	case "--name":   o.name = value
	case "--input":  o.input = true
	case:            return false
	}
	return true
}

peer_needed :: proc(o: Mesh_Options) {
	if o.peer == "" {
		fail("say which machine, with --peer=<name>")
	}
}

// -- What is on the disk --

// Makes the key of a machine, if it has none, and says what others put into their lists.
mesh_keygen :: proc(o: Mesh_Options) {
	os.make_directory_all(o.folder)
	path, list := fmt.tprintf("%s/%s", o.folder, NODE_FILE), fmt.tprintf("%s/%s", o.folder, LIST_FILE)
	if !os.exists(path) {
		seed: [mesh.KEY_BYTES]u8
		defer crypto.zero_explicit(&seed, size_of(seed))
		crypto.rand_bytes(seed[:])
		text := mesh.key_text(seed)
		defer crypto.zero_explicit(&text, size_of(text))
		f, err := os.open(path, os.O_WRONLY | os.O_CREATE | os.O_EXCL, {.Read_User, .Write_User})
		if err != nil {
			fail("cannot make %s: %v", path, err)
		}
		n, write_err := os.write(f, text[:])
		os.close(f)
		if write_err != nil || n != len(text) {
			fail("cannot write %s: %v", path, write_err)
		}
		fmt.eprintfln("Made %s. Whoever has it is this machine", path)
	}
	name := o.name
	if !os.exists(list) {
		if !mesh.is_name(name) {
			fail("say what the machine is called, with --name=<name>: 1 to 32 small letters, digits or -")
		}
		write_file(list, transmute([]u8)fmt.tprintf("[node]\nname = %s\n", name))
		fmt.eprintfln("Made %s, which knows nobody yet", list)
	} else if name == "" {
		name = mesh_list_read(list).name
	}
	public := mesh.key_text(node_key_read(o.folder).public)
	fmt.printfln("[peer %s]\nkey = %s", name, string(public[:]))
}

node_key_read :: proc(folder: string) -> mesh.Identity {
	path := fmt.tprintf("%s/%s", folder, NODE_FILE)
	if !os.exists(path) {
		fail("there is no %s; make one with 'mesh keygen'", path)
	}
	seed, ok := mesh.key_read(strings.trim_space(string(read_file(path))))
	if !ok {
		fail("%s is not a key, of 64 digits", path)
	}
	return mesh.identity_make(seed)
}

mesh_list_read :: proc(path: string) -> (c: ^mesh.Config) {
	c = new(mesh.Config)
	if problem := mesh.config_read(c, string(read_file(path))); problem != "" {
		fail("%s: %s", path, problem)
	}
	return
}

mesh_random :: proc "contextless" (into: []u8) {
	context = runtime.default_context()
	crypto.rand_bytes(into)
}

mesh_new :: proc(o: Mesh_Options, outer, inner, buffers: int) -> (m: ^Mesh) {
	m = new(Mesh)
	path := o.list if o.list != "" else fmt.tprintf("%s/%s", o.folder, LIST_FILE)
	if !os.exists(path) {
		fail("there is no %s; make one with 'mesh keygen'", path)
	}
	m.config = mesh_list_read(path)^
	m.node.identity, m.node.random, m.node.config, m.node.version = node_key_read(o.folder), mesh_random, &m.config, "meta"
	memory, err := mem.alloc_bytes(mesh.memory_bytes(outer, inner, buffers), 4096, context.allocator)
	if err != nil {
		fail("not enough memory")
	}
	mesh.node_open(&m.node, memory, outer, inner, buffers)
	m.lines = make([]Mesh_Line, outer)
	return
}

// -- Bytes --

mesh_now :: proc() -> u64 {
	@(static) start: time.Tick
	if start == {} {
		start = time.tick_now()
	}
	return u64(time.duration_microseconds(time.tick_since(start))) + 1 // 0 is never
}

mesh_line_add :: proc(m: ^Mesh, socket: net.TCP_Socket, conn: ^mesh.Conn) -> bool {
	if conn != nil {
		net.set_blocking(socket, false)
		for &line in m.lines {
			if line.conn == nil {
				line = {socket = socket, conn = conn}
				return true
			}
		}
		mesh.conn_detach(&m.node, conn, "There is no room")
	}
	net.close(socket)
	return false
}

// Moves what there is, and waits for more up to the limit. `extra` is another socket to wait for.
mesh_step :: proc(m: ^Mesh, limit: time.Duration, extra: net.TCP_Socket = 0) {
	@(static) chunk: [256 * 1024]u8
	moved := false
	for &line in m.lines {
		if line.conn == nil {
			continue
		}
		for line.conn.state != .Over {
			n, err := net.recv_tcp(line.socket, chunk[:])
			if err == .Would_Block || err == .Timeout {
				break
			}
			if err != nil || n == 0 {
				mesh.conn_end(&m.node, line.conn, "The connection is over")
				break
			}
			moved = true
			mesh.conn_feed(&m.node, line.conn, chunk[:n], mesh_now())
			if n < len(chunk) {
				break
			}
		}
	}
	due := mesh.node_tick(&m.node, mesh_now())
	sockets: [dynamic; HUB_ROWS + 2]Host_Wait
	if extra != 0 {
		append(&sockets, Host_Wait{extra, false})
	}
	for &line in m.lines {
		if line.conn == nil {
			continue
		}
		stuck := false
		for out := mesh.conn_out(line.conn); len(out) > 0 && !stuck; out = mesh.conn_out(line.conn) {
			n, err := net.send_tcp(line.socket, out)
			mesh.conn_sent(line.conn, n)
			moved ||= n > 0
			stuck = err == .Would_Block || err == .Timeout
			if err != nil && !stuck {
				mesh.conn_end(&m.node, line.conn, "The connection is over")
			}
		}
		if line.conn.state == .Over {
			if line.told {
				fmt.printfln("%s has left: %s", mesh_conn_name(m, line.conn), mesh.conn_why(line.conn))
			}
			net.close(line.socket)
			mesh.conn_detach(&m.node, line.conn, "")
			line = {}
			moved = true
			continue
		}
		append(&sockets, Host_Wait{line.socket, stuck})
	}
	if !moved {
		wait := limit
		if due != 0 {
			wait = min(wait, time.Duration(due - min(due, mesh_now())) * time.Microsecond)
		}
		host_wait(sockets[:], max(int(time.duration_milliseconds(wait)), 1))
	}
}

mesh_conn_name :: proc(m: ^Mesh, c: ^mesh.Conn) -> string {
	return m.config.peers[c.peer].name if c.peer >= 0 else string(c.place[:c.place_count])
}

// -- The hub --

mesh_hub :: proc(o: Mesh_Options) {
	context.allocator = runtime.heap_allocator() // this one goes on for long, so what is temporary has to go in between
	m := mesh_new(o, HUB_ROWS, 0, 4)
	path := strings.clone(o.list if o.list != "" else fmt.tprintf("%s/%s", o.folder, LIST_FILE))
	m.config.relays = true
	m.config.port = m.config.port if m.config.port != 0 else mesh.PORT
	place: net.Address = net.IP4_Any
	if o.listen != "" {
		host, port, ok := mesh.address_read(o.listen)
		if ok && host != "" {
			place = net.parse_address(host)
		}
		if !ok || place == nil {
			fail("--listen takes a port with a colon in front, or an address and a port")
		}
		m.config.port = port
	}
	port := m.config.port
	listener, listen_err := net.listen_tcp({place, int(port)})
	if listen_err != nil {
		fail("cannot listen at port %d: %v", port, listen_err)
	}
	net.set_blocking(listener, false)
	fmt.printfln("%s is the hub for %d machines, at port %d", m.config.name, m.config.count, port)

	read, looked := mesh_file_time(path), time.tick_now()
	for {
		for {
			socket, from, accept_err := net.accept_tcp(listener)
			if accept_err != nil {
				break
			}
			c := mesh.conn_accept(&m.node, net.to_string(from.address), mesh_now())
			if c == nil { // conn_accept has ended somebody for the next one
				net.close(socket)
				break
			}
			mesh_line_add(m, socket, c)
		}
		for &line in m.lines {
			if line.conn != nil && line.conn.serves && !line.told {
				line.told = true
				fmt.printfln("%s has come from %s", mesh_conn_name(m, line.conn), string(line.conn.place[:line.conn.place_count]))
			}
		}
		if time.tick_since(looked) > LIST_TICK {
			looked = time.tick_now()
			if now := mesh_file_time(path); now != read {
				read = now
				mesh_list_again(m, path)
			}
		}
		mesh_step(m, LIST_TICK, listener)
		free_all(context.temp_allocator)
	}
}

mesh_file_time :: proc(path: string) -> time.Time {
	info, err := os.stat(path, context.temp_allocator)
	return info.modification_time if err == nil else {}
}

// A list that cannot be read changes nothing: here somebody sees what is said about it.
mesh_list_again :: proc(m: ^Mesh, path: string) {
	data, err := os.read_entire_file(path, context.allocator)
	name, port := m.config.name, m.config.port
	if problem := mesh.config_read(&m.config, string(data)) if err == nil else "It cannot be read"; problem != "" {
		fmt.eprintfln("Warning: %s: %s. The old list stays", path, problem)
		return
	}
	m.config.relays, m.config.port, m.config.name = true, port, name
	mesh.peers_check(&m.node)
	fmt.printfln("The list has changed, and has %d machines", m.config.count)
}

// -- Somebody who wants something --

// Connects to the machine that is meant, or to the hub if none is.
mesh_join :: proc(o: Mesh_Options) -> (m: ^Mesh) {
	m = mesh_new(o, 2, 1, 4)
	wanted: ^mesh.Peer
	if o.peer != "" {
		wanted = mesh.peer_named(&m.config, o.peer)
	}
	if o.at != "" {
		if wanted == nil {
			fail("--at needs a --peer that is in the list, as its key has to be known")
		}
		m.peer = mesh_dial(m, o.at, wanted.key, JOIN_LIMIT)
		m.way = "direct"
		return
	}
	hub := o.hub
	if hub == "" && m.config.hub != "" {
		hub = fmt.tprintf("%s:%d" if !strings.contains(m.config.hub, ":") else "[%s]:%d", m.config.hub, m.config.hub_port)
	}
	if hub == "" || m.config.hub_key == {} {
		fail("the list has no hub: put 'hub' and 'hub_key' into its [node]")
	}
	c := mesh_dial(m, hub, m.config.hub_key, JOIN_LIMIT)
	if m.broken != "" {
		m.broken = fmt.tprintf("the hub at %s: %s", hub, m.broken)
		return
	}
	if o.peer != "" && wanted == nil {
		fail("the list has no [peer %s], so its key is not known", o.peer)
	}
	if wanted == nil || wanted.key == m.config.hub_key { // not by the name that it gives itself, or a hub could be anybody
		m.peer, m.way = c, "direct"
		return
	}
	for row in mesh_roster(m, c) {
		if row.name != o.peer {
			continue
		}
		if row.state != "online" {
			m.broken = fmt.tprintf("%s is not connected to the hub", o.peer)
			return
		}
		if row.port != 0 {
			m.peer = mesh_dial(m, mesh_address(row.place, row.port), wanted.key, DIRECT_LIMIT)
			if m.broken == "" {
				m.way = "direct"
				mesh.conn_end(&m.node, c, "")
				return
			}
			m.broken = ""
		}
	}
	m.peer = mesh.circuit_open(&m.node, c, o.peer, wanted.key, mesh_now())
	m.way = "relayed"
	mesh_greet(m, m.peer, JOIN_LIMIT)
	return
}

mesh_address :: proc(place: string, port: int) -> string {
	return fmt.tprintf("[%s]:%d" if strings.contains(place, ":") else "%s:%d", place, port)
}

// Connects, and waits until both know each other. If that does not work `broken` says why.
mesh_dial :: proc(m: ^Mesh, to: string, key: mesh.Public_Key, limit: time.Duration) -> ^mesh.Conn {
	Dial :: struct {
		host:   string,
		port:   int,
		socket: net.TCP_Socket,
		err:    net.Network_Error,
	}
	host, port, ok := mesh.address_read(to)
	if !ok || host == "" {
		fail("'%s' is no host and port", to)
	}
	// A thread, as nothing here can end an attempt to connect. One that takes too long is left behind.
	d, _ := new(Dial, runtime.heap_allocator())
	d.host, d.port = strings.clone(host, runtime.heap_allocator()), int(port)
	context.allocator = runtime.heap_allocator()
	t := thread.create_and_start_with_poly_data(d, proc(d: ^Dial) {
		d.socket, d.err = net.dial_tcp(d.host, d.port)
	})
	for began := time.tick_now(); !thread.is_done(t); {
		if time.tick_since(began) > limit {
			m.broken = "it does not answer"
			return nil
		}
		time.sleep(time.Millisecond)
	}
	if d.err != nil {
		m.broken = fmt.tprintf("nothing answers there: %v", d.err)
		return nil
	}
	c := mesh.conn_dial(&m.node, key, host, mesh_now())
	if !mesh_line_add(m, d.socket, c) {
		m.broken = "there is no room"
		return nil
	}
	mesh_greet(m, c, max(limit, 2 * time.Second))
	return c
}

mesh_greet :: proc(m: ^Mesh, c: ^mesh.Conn, limit: time.Duration) {
	if c == nil {
		m.broken = "there is no room"
		return
	}
	for began := time.tick_now(); !c.greeted; {
		if c.state == .Over || c.state == .Free {
			why := mesh.conn_why(c)
			m.broken = "it does not know this machine, or is not the one that the list means" if why == "The connection is over" || why == "" else why
			return
		}
		if time.tick_since(began) > limit {
			m.broken = "it does not answer"
			return
		}
		mesh_step(m, 100 * time.Millisecond)
	}
}

mesh_close :: proc(m: ^Mesh) {
	for &line in m.lines {
		if line.conn != nil {
			mesh.conn_end(&m.node, line.conn, "")
		}
	}
	mesh_step(m, 0) // lets go of the sockets
}

// Opens a stream to the machine that is meant. Ends this program if that cannot be reached.
mesh_ask :: proc(m: ^Mesh, c: ^mesh.Conn, text: string) -> ^mesh.Stream {
	if m.broken != "" {
		fail("%s", m.broken)
	}
	if len(text) > mesh.TEXT_MOST {
		fail("that is too long")
	}
	s := mesh.service_open(&m.node, c, transmute([]u8)text)
	if s == nil {
		fail("there is no room for a stream")
	}
	return s
}

// What comes next, until the next call of mesh_took. Empty at the end.
mesh_look :: proc(m: ^Mesh, s: ^mesh.Stream) -> []u8 {
	for {
		bytes, over := mesh.stream_look(s)
		if len(bytes) > 0 {
			return bytes
		}
		if over {
			if !s.peer_done {
				m.broken = string(s.text[:s.text_count])
			}
			return nil
		}
		mesh_step(m, time.Second)
	}
}

mesh_took :: proc(m: ^Mesh, s: ^mesh.Stream, count: int) {
	mesh.stream_take(&m.node, s, count)
}

// Sends all of it. False if the other side wants no more.
mesh_give :: proc(m: ^Mesh, s: ^mesh.Stream, bytes: []u8) -> bool {
	for done := 0; done < len(bytes); {
		if s.lost {
			return false
		}
		count := mesh.stream_put(&m.node, s, bytes[done:])
		done += count
		mesh_step(m, 0 if count > 0 else time.Second)
	}
	return true
}

// All that comes, or the end of this program if it is not whole.
mesh_whole :: proc(m: ^Mesh, s: ^mesh.Stream) -> string {
	text := strings.builder_make()
	for bytes := mesh_look(m, s); bytes != nil; bytes = mesh_look(m, s) {
		strings.write_bytes(&text, bytes)
		mesh_took(m, s, len(bytes))
	}
	if m.broken != "" {
		fail("%s", m.broken)
	}
	mesh.stream_close(&m.node, s)
	return strings.to_string(text)
}

Mesh_Row :: struct {
	name, state, place: string,
	port, trip_us, ago: int,
}

mesh_roster :: proc(m: ^Mesh, c: ^mesh.Conn) -> []Mesh_Row {
	rows: [dynamic]Mesh_Row
	text := mesh_whole(m, mesh_ask(m, c, "status"))
	for line in strings.split_lines_iterator(&text) {
		parts := strings.split(line, "\t")
		if len(parts) == 6 {
			append(&rows, Mesh_Row{parts[0], parts[1], parts[2], number_or(parts[3], 0), number_or(parts[4], 0), number_or(parts[5], -1)})
		}
	}
	return rows[:]
}

number_or :: proc(text: string, other: int) -> int {
	value := 0
	digits := strings.trim_prefix(text, "-")
	for c in digits {
		if c < '0' || c > '9' {
			return other
		}
		value = value * 10 + int(c - '0')
	}
	return other if digits == "" else -value if len(digits) < len(text) else value
}

mesh_status :: proc(o: Mesh_Options) {
	m := mesh_join(o)
	if m.broken != "" {
		fail("%s", m.broken)
	}
	fmt.printfln("%-16s %-8s %-10s %-9s %-8s %s", "machine", "is", "last seen", "there", "way", "address")
	for row in mesh_roster(m, m.peer) {
		seen := "-"
		switch {
		case row.state == "here": seen = "now"
		case row.ago >= 86400:    seen = fmt.tprintf("%d d ago", row.ago / 86400)
		case row.ago >= 3600:     seen = fmt.tprintf("%d h ago", row.ago / 3600)
		case row.ago >= 60:       seen = fmt.tprintf("%d min ago", row.ago / 60)
		case row.ago >= 0:        seen = fmt.tprintf("%d s ago", row.ago)
		}
		way, trip := "-", "-"
		if row.state == "online" {
			way = "relayed"
			trip = fmt.tprintf("%.1f ms", f64(row.trip_us) / 1000)
			if peer := mesh.peer_named(&m.config, row.name); peer != nil && row.port != 0 { // whether we can reach it ourselves
				if c := mesh_dial(m, mesh_address(row.place, row.port), peer.key, DIRECT_LIMIT); m.broken == "" {
					way = "direct"
					mesh.conn_end(&m.node, c, "")
					mesh_step(m, 0)
				}
				m.broken = ""
			}
		}
		fmt.printfln("%-16s %-8s %-10s %-9s %-8s %s", row.name, row.state, seen, trip, way, row.place)
	}
}

// -- Files --

mesh_list :: proc(o: Mesh_Options, path: string) {
	peer_needed(o)
	m := mesh_join(o)
	text := mesh_whole(m, mesh_ask(m, m.peer, fmt.tprintf("fs list %s", path) if path != "" else "fs list"))
	for line in strings.split_lines_iterator(&text) {
		parts := strings.split(line, "\t")
		if len(parts) != 4 {
			continue
		}
		when_ := "-"
		if seconds := number_or(parts[2], 0); seconds != 0 {
			buffer := make([]u8, 32)
			t := time.unix(i64(seconds), 0)
			when_ = fmt.tprintf("%s %s", time.to_string_yyyy_mm_dd(t, buffer), time.to_string_hms(t, buffer[16:]))
		}
		fmt.printfln("%12s  %-19s  %s%s", parts[1] if parts[0] == "f" else "-", when_, parts[3], "/" if parts[0] == "d" else "")
	}
}

mesh_get :: proc(o: Mesh_Options, from, to: string) {
	peer_needed(o)
	to := to
	if from == "" {
		fail("get needs a path there, and can have one here")
	}
	if to == "" {
		to = from[strings.last_index_any(from, "/:") + 1:]
	}
	m := mesh_join(o)
	size := number_or(strings.split(mesh_whole(m, mesh_ask(m, m.peer, fmt.tprintf("fs stat %s", from))), "\t")[1], -1)
	s := mesh_ask(m, m.peer, fmt.tprintf("fs read %s", from))
	part := fmt.tprintf("%s.part", to) // so that nobody takes half of one for the whole
	f, err := os.create(part)
	if err != nil {
		fail("cannot write %s: %v", part, err)
	}
	began, count := time.tick_now(), 0
	for bytes := mesh_look(m, s); bytes != nil; bytes = mesh_look(m, s) {
		if _, write_err := os.write(f, bytes); write_err != nil {
			fail("cannot write %s: %v", part, write_err)
		}
		count += len(bytes)
		mesh_took(m, s, len(bytes))
	}
	os.close(f)
	if m.broken != "" || count != size {
		os.remove(part)
		fail("%s", m.broken if m.broken != "" else "it is not whole")
	}
	if rename_err := os.rename(part, to); rename_err != nil {
		fail("cannot write %s: %v", to, rename_err)
	}
	mesh_moved("Got", to, count, began, m.way)
}

mesh_put :: proc(o: Mesh_Options, from, to: string) {
	peer_needed(o)
	if from == "" || to == "" {
		fail("put needs a path here, and one there")
	}
	data := read_file(from)
	m := mesh_join(o)
	s := mesh_ask(m, m.peer, fmt.tprintf("fs write %s", to))
	began := time.tick_now()
	if mesh_give(m, s, data) {
		mesh.stream_end(&m.node, s)
	}
	mesh_whole(m, s) // it ends once the file is there
	mesh_moved("Put", to, len(data), began, m.way)
}

mesh_moved :: proc(what, name: string, count: int, began: time.Tick, way: string) {
	seconds := max(time.duration_seconds(time.tick_since(began)), 0.001)
	fmt.printfln("%s %s: %d bytes in %.1f s, %.1f MiB/s, %s", what, name, count, seconds, f64(count) / seconds / (1 << 20), way)
}

mesh_change :: proc(o: Mesh_Options, what, path: string) {
	peer_needed(o)
	if path == "" {
		fail("that needs a path")
	}
	m := mesh_join(o)
	mesh_whole(m, mesh_ask(m, m.peer, fmt.tprintf("fs %s %s", what, path)))
}

// -- Lines --

// Runs a line of tools there, and is as if it ran here. `|` is a word of its own between two of them.
mesh_cpu :: proc(o: Mesh_Options, words: []string) {
	peer_needed(o)
	if len(words) == 0 {
		fail("cpu needs a line of tools, such as: cpu ls 1:/notes")
	}
	text := strings.builder_make()
	strings.write_string(&text, "cpu ")
	for word in words {
		fmt.sbprintf(&text, "%s%s\x00", "" if word == "|" else "=", word)
	}
	input: []u8
	if o.input {
		err: os.Error
		if input, err = os.read_entire_file(os.stdin, context.allocator); err != nil {
			fail("cannot read the input: %v", err)
		}
	}
	m := mesh_join(o)
	s := mesh_ask(m, m.peer, strings.to_string(text))
	if len(input) == 0 {
		mesh.stream_end(&m.node, s)
	}
	piece: [dynamic]u8
	for {
		if len(input) > 0 && !s.lost { // while output comes
			if input = input[mesh.stream_put(&m.node, s, input):]; len(input) == 0 {
				mesh.stream_end(&m.node, s)
			}
		}
		bytes, over := mesh.stream_look(s)
		if over {
			fail("%s", string(s.text[:s.text_count]) if s.lost else "the machine makes no sense")
		}
		append(&piece, ..bytes)
		mesh_took(m, s, len(bytes))
		for len(piece) >= 4 {
			size := int(piece[1]) | int(piece[2]) << 8 | int(piece[3]) << 16
			if len(piece) < 4 + size {
				break
			}
			body := piece[4:][:size]
			switch piece[0] {
			case 'o': os.write(os.stdout, body)
			case 'e': os.write(os.stderr, body)
			case 'x':
				if size < 4 {
					fail("the machine makes no sense")
				}
				if size > 4 {
					fmt.eprintln(string(body[4:]))
				}
				os.exit(int(body[0]))
			}
			remove_range(&piece, 0, 4 + size)
		}
		if len(bytes) == 0 {
			mesh_step(m, time.Second)
		}
	}
}

// -- A Wire of rpc.odin over a stream --

mesh_wire_send :: proc(m: ^Mesh, bytes: []u8) {
	if m.stream != nil {
		mesh.stream_close(&m.node, m.stream)
	}
	m.stream = mesh_ask(m, m.peer, "rpc") // each request has one of its own, so that somebody else can have a turn
	if mesh_give(m, m.stream, bytes) {
		mesh.stream_end(&m.node, m.stream)
	}
}

mesh_wire_receive :: proc(m: ^Mesh, chunk: []u8) -> (count: int, ok: bool) {
	bytes := mesh_look(m, m.stream)
	if bytes == nil {
		if m.broken == "" {
			m.broken = "the machine is gone"
		}
		return 0, false
	}
	count = copy(chunk, bytes)
	mesh_took(m, m.stream, count)
	return count, true
}