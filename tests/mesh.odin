package tests

import core_hash "core:crypto/hash"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "lib:manifest"
import "lib:mesh"

@(private = "file")
filler :: proc "contextless" (into: []u8) {
	@(thread_local) state: u64
	for &b in into {
		state = state * 6364136223846793005 + 1442695040888963407
		b = u8(state >> 56)
	}
}

@(private = "file")
Pair :: struct {
	opener, accepter: mesh.Link,
}

@(private = "file")
who :: proc(number: u8) -> mesh.Identity {
	return mesh.identity_make({0 = number, 31 = 1})
}

// All that one link has to say goes to the other, in pieces, and the last event comes back.
@(private = "file")
link_give :: proc(d: ^Dice, to: ^mesh.Link, own: ^mesh.Identity, bytes: []u8) -> (event: mesh.Link_Event) {
	for rest := bytes; len(rest) > 0 && event != .Failed; {
		used: int
		piece := rest[:min(len(rest), 1 + roll(d, 900))]
		used, event = mesh.link_feed(to, own, filler, piece)
		rest = rest[used:]
	}
	return
}

@(private = "file")
answer_of :: proc(l: ^mesh.Link) -> []u8 {
	return slice.clone(l.answer[:l.answer_count], context.temp_allocator)
}

@(private = "file")
record_of :: proc(l: ^mesh.Link, text: string) -> []u8 {
	record := make([]u8, len(text) + mesh.RECORD_EXTRA, context.temp_allocator)
	copy(record[4:], text)
	mesh.link_seal(l, record)
	return record
}

@(test)
mesh_links :: proc(t: ^testing.T) {
	dice: Dice
	a, b, other := who(1), who(2), who(3)
	pair, before := new(Pair, context.temp_allocator), new(Pair, context.temp_allocator)

	mesh.link_open(&pair.opener, b.public, filler)
	mesh.link_accept(&pair.accepter)
	hello := answer_of(&pair.opener)
	before^ = pair^
	for i in 0 ..< len(hello) { // nothing is said to who does not know the key
		hello[i] ~= 1 << uint(roll(&dice, 8))
		testing.expectf(t, link_give(&dice, &pair.accepter, &b, hello) == .Failed && pair.accepter.answer_count == 0, "the hello with another byte %d", i)
		pair^ = before^
		copy(hello, before.opener.answer[:len(hello)])
	}
	testing.expect(t, link_give(&dice, &pair.accepter, &other, hello) == .Failed && pair.accepter.answer_count == 0)
	pair^ = before^

	impostor := mesh.Identity{other.seed, b.public} // it knows the key of b, but not the secret one
	testing.expect_value(t, link_give(&dice, &pair.accepter, &impostor, hello), mesh.Link_Event.None)
	testing.expect_value(t, link_give(&dice, &pair.opener, &a, answer_of(&pair.accepter)), mesh.Link_Event.Failed)
	pair^ = before^

	testing.expect_value(t, link_give(&dice, &pair.accepter, &b, hello), mesh.Link_Event.None)
	reply := answer_of(&pair.accepter)
	before^ = pair^
	for i := 0; i < len(reply); i += 1 if i >= len(reply) - mesh.PROOF_BYTES else 40 {
		reply[i] ~= 1 << uint(roll(&dice, 8))
		testing.expectf(t, link_give(&dice, &pair.opener, &a, reply) == .Failed && pair.opener.answer_count == 0, "the reply with another byte %d", i)
		pair^ = before^
		copy(reply, before.accepter.answer[:len(reply)])
	}
	pair.opener.peer = other.public // whom it wanted, while b answers
	testing.expect_value(t, link_give(&dice, &pair.opener, &a, reply), mesh.Link_Event.Failed)
	pair^ = before^
	impostor = {other.seed, a.public}
	testing.expect_value(t, link_give(&dice, &pair.opener, &impostor, reply), mesh.Link_Event.Open)
	testing.expect_value(t, link_give(&dice, &pair.accepter, &b, answer_of(&pair.opener)), mesh.Link_Event.Failed)
	pair^ = before^

	testing.expect_value(t, link_give(&dice, &pair.opener, &a, reply), mesh.Link_Event.Open)
	proof := answer_of(&pair.opener)
	before^ = pair^
	for i in 0 ..< len(proof) {
		proof[i] ~= 1 << uint(roll(&dice, 8))
		testing.expectf(t, link_give(&dice, &pair.accepter, &b, proof) == .Failed, "the proof with another byte %d", i)
		pair^ = before^
		copy(proof, before.opener.answer[:len(proof)])
	}
	testing.expect_value(t, link_give(&dice, &pair.accepter, &b, proof), mesh.Link_Event.Open)
	testing.expect(t, pair.opener.peer == b.public && pair.accepter.peer == a.public)

	// Records, past the end of a key
	for i in 0 ..< mesh.RECORDS_A_KEY + 110 {
		from, to, own := &pair.opener, &pair.accepter, &b
		if i % 2 == 1 && i < 200 {
			from, to, own = to, from, &a
		}
		text := string(roll_bytes(&dice, 1 + roll(&dice, 8 if i > 20 else mesh.RECORD_MOST)))
		if !testing.expectf(t, link_give(&dice, to, own, record_of(from, text)) == .Record && string(mesh.link_text(to)) == text, "record %d", i) {
			break
		}
	}
	testing.expect(t, pair.opener.to.count == 10) // under the next key
	first, second := record_of(&pair.opener, "first"), record_of(&pair.opener, "second")
	before^ = pair^
	for i in 0 ..< len(first) {
		bit := u8(1) << uint(roll(&dice, 8))
		first[i] ~= bit
		event := link_give(&dice, &pair.accepter, &b, first)
		testing.expectf(t, event == .Failed || i < 4 && event == .None, "a record with another byte %d", i) // it can wait for a longer one
		first[i] ~= bit
		pair^ = before^
	}
	twice := slice.concatenate([][]u8{first, first}, context.temp_allocator)
	for bytes in ([][]u8{second, twice, {0, 0, 0, 0}, {1, 0x40, 0, 0}, record_of(&pair.accepter, "back to who said it")}) {
		testing.expectf(t, link_give(&dice, &pair.accepter, &b, bytes) == .Failed, "it takes %x", bytes)
		pair^ = before^
	}
}

// -- Three machines --

@(private = "file")
Machine :: struct {
	node:   mesh.Node,
	config: mesh.Config,
}

@(private = "file")
Wire :: struct {
	nodes: [2]^mesh.Node,
	ends:  [2]^mesh.Conn,
}

@(private = "file")
Three :: struct {
	hub, desk, laptop: ^Machine,
	wires:             [2]Wire, // of the desk and of the laptop, to the hub
}

@(private = "file")
machine_make :: proc(t: ^testing.T, number: u8, text: string) -> ^Machine {
	m := new(Machine, context.temp_allocator)
	testing.expect_value(t, mesh.config_read(&m.config, text), "")
	m.node = {identity = who(number), random = filler, config = &m.config, offers = {.Rpc, .Fs}, version = "1"}
	memory := make([]u64, mesh.memory_bytes(4, 4, 4) / 8 + 1, context.temp_allocator)
	mesh.node_open(&m.node, slice.to_bytes(memory), 4, 4, 4)
	return m
}

@(private = "file")
wire_make :: proc(from, to: ^Machine) -> (w: Wire) {
	w.nodes = {&from.node, &to.node}
	w.ends = {mesh.conn_dial(&from.node, to.node.identity.public, "there", 1), mesh.conn_accept(&to.node, "here", 1)}
	from.node.hub = w.ends[0]
	return
}

// Until nobody has anything more to say
@(private = "file")
wires_run :: proc(d: ^Dice, wires: []Wire, now: u64) {
	for moved := true; moved; {
		moved = false
		for &w in wires {
			for side in 0 ..< 2 {
				mesh.node_tick(w.nodes[side], now)
				out := mesh.conn_out(w.ends[side])
				if len(out) == 0 {
					continue
				}
				moved = true
				count := 1 + roll(d, len(out))
				bytes := slice.clone(out[:count])
				defer delete(bytes)
				mesh.conn_sent(w.ends[side], count)
				mesh.conn_feed(w.nodes[1 - side], w.ends[1 - side], bytes, now)
			}
		}
	}
}

@(private = "file")
key_of :: proc(number: u8) -> string {
	text := mesh.key_text(who(number).public)
	return strings.clone(string(text[:]), context.temp_allocator)
}

@(private = "file")
three_make :: proc(t: ^testing.T, d: ^Dice) -> (m: Three) {
	m.hub = machine_make(t, 1, fmt.tprintf("[node]\nname = hub\nrelays = true\nlisten = 47111\n[peer desk]\nkey = %s\n[peer laptop]\nkey = %s\nrights = fs cpu\n", key_of(2), key_of(3)))
	m.desk = machine_make(t, 2, fmt.tprintf("[node]\nname = desk\nhub = hub.example\nhub_key = %s\n[peer laptop]\nkey = %s\nrights = rpc\n", key_of(1), key_of(3)))
	m.laptop = machine_make(t, 3, fmt.tprintf("[node]\nname = laptop\nhub = hub.example\nhub_key = %s\n", key_of(1)))
	m.wires = {wire_make(m.desk, m.hub), wire_make(m.laptop, m.hub)}
	wires_run(d, m.wires[:], 2)
	testing.expect(t, m.wires[0].ends[1].serves && m.wires[1].ends[1].serves)
	return
}

@(private = "file")
stream_open :: proc(m: ^Machine, c: ^mesh.Conn, text: string) -> ^mesh.Stream {
	return mesh.service_open(&m.node, c, transmute([]u8)text)
}

// What has come so far, up to so many bytes
@(private = "file")
stream_get :: proc(m: ^Machine, s: ^mesh.Stream, most := 1 << 20) -> string {
	b := strings.builder_make(context.temp_allocator)
	for strings.builder_len(b) < most {
		bytes, _ := mesh.stream_look(s)
		if len(bytes) == 0 {
			break
		}
		bytes = bytes[:min(len(bytes), most - strings.builder_len(b))]
		strings.write_bytes(&b, bytes)
		mesh.stream_take(&m.node, s, len(bytes))
	}
	return strings.to_string(b)
}

@(test)
mesh_of_three :: proc(t: ^testing.T) {
	dice: Dice
	m := three_make(t, &dice)
	wires, to_hub := m.wires[:], m.wires[1].ends[0]

	status := stream_open(m.laptop, to_hub, "status")
	wires_run(&dice, wires, 3)
	testing.expect_value(t, stream_get(m.laptop, status), "hub\there\t1\t47111\t0\t0\ndesk\tonline\there\t0\t1\t0\nlaptop\tonline\there\t0\t1\t0\n")
	mesh.stream_close(&m.laptop.node, status)

	refused := stream_open(m.laptop, to_hub, "cpu")
	wires_run(&dice, wires, 3)
	testing.expect_value(t, string(refused.text[:refused.text_count]), "This machine does not offer that")
	mesh.stream_close(&m.laptop.node, refused)

	// Through the hub to the desk, which does what its own list says
	inner := mesh.circuit_open(&m.laptop.node, to_hub, "desk", who(2).public, 3)
	wires_run(&dice, wires, 3)
	if !testing.expect(t, inner != nil && inner.state == .Open && inner.link.peer == who(2).public) {
		return
	}
	refused = stream_open(m.laptop, inner, "fs 1:/")
	s := stream_open(m.laptop, inner, "rpc hello there")
	wires_run(&dice, wires, 4)
	testing.expect(t, refused.lost && string(refused.text[:refused.text_count]) == "This machine does not let you do that")
	mesh.stream_close(&m.laptop.node, refused)
	there := mesh.service_next(&m.desk.node)
	if !testing.expect(t, there != nil && there.service == .Rpc && string(there.text[:there.text_count]) == "hello there" && mesh.service_next(&m.desk.node) == nil) {
		return
	}
	// More than any window, to one who reads slowly
	data := string(roll_bytes(&dice, 400_000))
	got := strings.builder_make(context.temp_allocator)
	for sent, round := 0, 0; round < 100 && strings.builder_len(got) < len(data); round += 1 {
		sent += mesh.stream_put(&m.laptop.node, s, transmute([]u8)data[sent:])
		if sent == len(data) {
			mesh.stream_end(&m.laptop.node, s)
		}
		wires_run(&dice, wires, 4)
		strings.write_string(&got, stream_get(m.desk, there, 50_000))
	}
	wires_run(&dice, wires, 4)
	_, over := mesh.stream_look(there)
	testing.expect(t, strings.to_string(got) == data && over)
	mesh.stream_put(&m.desk.node, there, transmute([]u8)string("good"))
	mesh.stream_end(&m.desk.node, there)
	mesh.stream_close(&m.desk.node, there)
	wires_run(&dice, wires, 5)
	testing.expect_value(t, stream_get(m.laptop, s), "good")
	mesh.stream_close(&m.laptop.node, s)

	// Who leaves the list of the hub has to go, and the circuit with it.
	testing.expect_value(t, mesh.config_read(&m.hub.config, fmt.tprintf("[node]\nname = hub\nrelays = true\n[peer desk]\nkey = %s\n", key_of(2))), "")
	mesh.peers_check(&m.hub.node)
	testing.expect(t, wires[1].ends[1].state == .Over && wires[0].ends[1].state == .Open)
	wires_run(&dice, wires[:1], 6)
	for &c in m.desk.node.inner {
		testing.expect(t, c.state == .Free || c.state == .Over)
	}
	// And who says nothing for long
	mesh.node_tick(&m.hub.node, 10 + mesh.SILENCE_US)
	testing.expect_value(t, wires[0].ends[1].state, mesh.Conn_State.Over)
}

@(private = "file")
frame_give :: proc(m: ^Three, kind: mesh.Frame_Kind, id: u8, payload: []u8) {
	frame := slice.concatenate([][]u8{{u8(kind), 0, 0, 0, id, 0, 0, 0}, payload}, context.temp_allocator)
	mesh.conn_feed(&m.hub.node, m.wires[1].ends[1], record_of(&m.wires[1].ends[0].link, string(frame)), 5)
}

// What the laptop may not say ends its link.
@(test)
mesh_rules :: proc(t: ^testing.T) {
	dice: Dice
	Frame :: struct {kind: mesh.Frame_Kind, id: u8, payload: string, times: int}
	OPEN :: Frame{.Open, 1, "fs 1:/", 1}
	part := strings.repeat("x", 16000, context.temp_allocator)
	for c in ([]struct {frames: []Frame, stays: bool} {
			{{OPEN, {.Data, 1, part, 8}, {.End, 1, "", 1}}, true},
			{{OPEN, {.Data, 1, part, 9}}, false}, // more than the window
			{{OPEN, {.Data, 1, "", 4000}}, true}, // empty ones cost something too, but that comes back
			{{OPEN, {.End, 1, "", 1}, {.Data, 1, "x", 1}}, false},
			{{OPEN, {.End, 1, "", 2}}, false},
			{{OPEN, {.Credit, 1, "\x00\x80\x00\x00", 1}}, false}, // nothing was sent that it could give back
			{{OPEN, {.Credit, 1, "\x00", 1}}, false},
			{{OPEN, OPEN}, false},
			{{{.Open, 2, "fs 1:/", 1}}, false}, // a number of the other side
			{{{.Open, 0, "fs 1:/", 1}}, false},
			{{{.Data, 9, "x", 1}, {.Reset, 9, "", 1}}, true}, // it was over before they knew
			{{{.Welcome, 0, "x", 1}}, false},
			{{{.Serve, 0, "x", 1}}, false},
			{{{.Ping, 0, "12345678", 1}}, true},
		}) {
		m := three_make(t, &dice)
		for frame in c.frames {
			for _ in 0 ..< frame.times {
				frame_give(&m, frame.kind, frame.id, transmute([]u8)frame.payload)
			}
		}
		testing.expectf(t, (m.wires[1].ends[1].state == .Open) == c.stays, "after %v", c.frames[len(c.frames) - 1].kind)
		testing.expect(t, m.wires[0].ends[1].state == .Open)
	}
}

// Somebody in the list who sends any frames at all can end their own link, and nobody else's.
@(test)
mesh_strange_frames :: proc(t: ^testing.T) {
	dice: Dice
	ended := 0
	for _ in 0 ..< 8 {
		m := three_make(t, &dice)
		bad_there := m.wires[1].ends[1]
		opens := [?]string{"relay desk", "relay hub", "relay x", "fs 1:/", "rpc", "status", "", "relay"}
		for _ in 0 ..< 300 {
			payload := roll_bytes(&dice, roll(&dice, 12))
			kind := mesh.Frame_Kind(roll(&dice, 10) if roll(&dice, 60) > 0 else roll(&dice, 256))
			#partial switch kind {
			case .Serve: payload = roll_bytes(&dice, 2)
			case .Pong:  payload = roll_bytes(&dice, 8)
			case .Open:  payload = transmute([]u8)opens[roll(&dice, len(opens))]
			case .Data:  payload = roll_bytes(&dice, roll(&dice, 3000))
			case .Welcome: continue
			case .Credit:
				if roll(&dice, 10) > 0 {
					continue
				}
				payload = {0, u8(roll(&dice, 256)), u8(roll(&dice, 3)), 0}
			}
			id := u8(roll(&dice, 6)) * 2 + (0 if roll(&dice, 60) == 0 else 1)
			frame_give(&m, kind, id, payload)
			if s := mesh.service_next(&m.hub.node); s != nil {
				mesh.stream_close(&m.hub.node, s, "no")
			}
			wires_run(&dice, m.wires[:1], 5)
			mesh.conn_sent(bad_there, len(mesh.conn_out(bad_there)))
			if bad_there.state != .Open {
				ended += 1
				break
			}
		}
		desk := m.wires[0].ends[1]
		testing.expect(t, desk.state == .Open && m.wires[0].ends[0].state == .Open)
		for s in desk.streams {
			testing.expect(t, s.kind == .Free || s.may_send >= 0 && s.may_send <= mesh.WINDOW && s.may_come >= 0 && s.may_come <= mesh.WINDOW)
			testing.expect(t, s.kind == .Free || bad_there.state == .Open) // what they had is gone with them
		}
		free_all(context.temp_allocator)
	}
	testing.expect(t, ended > 0)
}

@(test)
mesh_config :: proc(t: ^testing.T) {
	config := new(mesh.Config, context.temp_allocator)
	good := fmt.tprintf("[node]\nname = a\nhub = [fe80::1]:99\nhub_key = %s\n[peer b]\nkey = %s\nrights = fs all rpc\nexport = 1:/x\nreads = 1:/y\n[other]\nname = z\n", key_of(1), key_of(2))
	testing.expect_value(t, mesh.config_read(config, good), "")
	b := mesh.peer_named(config, "b")
	testing.expect(t, config.name == "a" && config.hub == "fe80::1" && config.hub_port == 99 && config.count == 1 && b.rights == {.Fs, .Rpc})
	testing.expect(t, b.export_count == 2 && b.exports[0] == {"1:/x", true} && b.exports[1] == {"1:/y", false} && mesh.peer_find(config, who(2).public) == 0)
	for bad in ([]string {
		"",
		"[node]\nname = A\n",
		"[node]\nname = a\nhub = h\n",
		"[node]\nname = a\nlisten = 65536\n",
		"[node]\nname = a\nhub_key = 00\n",
		"[node]\nname = a\n[peer c]\nrights = rpc\n",
		"[node]\nname = a\n[peer b c]\nrights = rpc\n",
		fmt.tprintf("[node]\nname = a\n[peer b]\nkey = %s\n[peer c]\nkey = %s\n", key_of(2), key_of(2)),
		fmt.tprintf("[node]\nname = a\n[peer b]\nkey = %s\n%s", key_of(2), strings.repeat("export = 1:/\n", 9, context.temp_allocator)),
	}) {
		testing.expectf(t, mesh.config_read(config, bad) != "" && config.hub == "fe80::1" && config.count == 1, "it takes %q", bad)
	}
	Address :: struct {text, host: string, port: u16, ok: bool}
	for c in ([]Address{{"h", "h", 47111, true}, {"h:1", "h", 1, true}, {":5", "", 5, true}, {"::1", "::1", 47111, true}, {"[::1]", "::1", 47111, true}, {"[::1]:7", "::1", 7, true}, {"h:0", "", 0, false}, {"h:", "", 0, false}, {"[::1", "", 0, false}, {"h:65536", "", 0, false}}) {
		host, port, ok := mesh.address_read(c.text)
		testing.expectf(t, ok == c.ok && (!ok || host == c.host && port == c.port), "%q: %q %d %v", c.text, host, port, ok)
	}
}

@(test)
manifest_check :: proc(t: ^testing.T) {
	entry :: proc(path, data: string) -> (e: manifest.Entry) {
		copy(e.path[:], path)
		core_hash.hash_string_to_buffer(.SHA256, data, e.digest[:])
		return
	}
	long := strings.repeat("L", 63, context.temp_allocator)
	endless := strings.repeat("M", 64, context.temp_allocator)
	entries := []manifest.Entry{entry("PROGRAMS/A", "one"), entry("PROGRAMS/AB", "two"), entry("PROGRAMS/A", "three"), entry(long, "long"), entry(endless, "no end")}
	for c in ([]struct {path, data: string, ok: bool} {
			{"PROGRAMS/A", "one", true},
			{"programs/a", "one", true}, // as FAT finds it
			{"PROGRAMS/A", "one ", false},
			{"PROGRAMS/A", "three", false}, // the first one counts
			{"PROGRAMS/A", "", false},
			{"PROGRAMS/AB", "two", true},
			{"PROGRAMS/AB", "one", false},
			{"PROGRAMS/", "one", false},
			{"PROGRAMS/ABC", "two", false},
			{"PROGRAMS\\A", "one", false},
			{"/PROGRAMS/A", "one", false},
			{"", "one", false},
			{long, "long", true},
			{strings.concatenate({long, "L"}, context.temp_allocator), "long", false},
			{endless[:63], "no end", false},
			{endless, "no end", false},
		}) {
		testing.expectf(t, manifest.check(entries, c.path, transmute([]u8)c.data) == c.ok, "%q with %q", c.path, c.data)
	}
}
