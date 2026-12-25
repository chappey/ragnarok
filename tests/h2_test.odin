package tests

import "core:slice"
import "core:strings"
import "core:testing"
import "lib:h2"

// HTTP/2, against the examples of RFC 7541 and a server that is played by hand

h2_unpack :: proc(table: ^h2.Table, block: []u8) -> (text: string, ok: bool) {
	b := strings.builder_make(context.temp_allocator)
	d := h2.Decoder{table = table, data = block, text = make([]u8, h2.FIELD_BYTES_MOST, context.temp_allocator)}
	for f in h2.field_next(&d) {
		strings.write_string(&b, f.name)
		strings.write_string(&b, "=")
		strings.write_string(&b, f.value)
		strings.write_string(&b, "\n")
	}
	return strings.to_string(b), !d.failed
}

Hpack_Example :: struct {
	block:  string,
	fields: []h2.Field,
	size:   int, // of the table behind it
}

// https://www.rfc-editor.org/rfc/rfc7541.html#appendix-C.4
@(rodata)
HPACK_REQUESTS := [?]Hpack_Example {
	{"8286 8441 8cf1 e3c2 e5f2 3a6b a0ab 90f4 ff", {{":method", "GET"}, {":scheme", "http"}, {":path", "/"}, {":authority", "www.example.com"}}, 57},
	{"8286 84be 5886 a8eb 1064 9cbf", {{":method", "GET"}, {":scheme", "http"}, {":path", "/"}, {":authority", "www.example.com"}, {"cache-control", "no-cache"}}, 110},
	{"8287 85bf 4088 25a8 49e9 5ba9 7d7f 8925 a849 e95b b8e8 b4bf", {{":method", "GET"}, {":scheme", "https"}, {":path", "/index.html"}, {":authority", "www.example.com"}, {"custom-key", "custom-value"}}, 164},
}

// https://www.rfc-editor.org/rfc/rfc7541.html#appendix-C.6, with a table of 256 bytes
@(rodata)
HPACK_RESPONSES := [?]Hpack_Example {
	{
		"4882 6402 5885 aec3 771a 4b61 96d0 7abe 9410 54d4 44a8 2005 9504 0b81 66e0 82a6 2d1b ff6e 919d 29ad 1718 63c7 8f0b 97c8 e9ae 82ae 43d3",
		{{":status", "302"}, {"cache-control", "private"}, {"date", "Mon, 21 Oct 2013 20:13:21 GMT"}, {"location", "https://www.example.com"}},
		222,
	},
	{
		"4883 640e ffc1 c0bf",
		{{":status", "307"}, {"cache-control", "private"}, {"date", "Mon, 21 Oct 2013 20:13:21 GMT"}, {"location", "https://www.example.com"}},
		222,
	},
	{
		"88c1 6196 d07a be94 1054 d444 a820 0595 040b 8166 e084 a62d 1bff c05a 839b d9ab 77ad 94e7 821d d7f2 e6c7 b335 dfdf cd5b 3960 d5af 2708 7f36 72c1 ab27 0fb5 291f 9587 3160 65c0 03ed 4ee5 b106 3d50 07",
		{{":status", "200"}, {"cache-control", "private"}, {"date", "Mon, 21 Oct 2013 20:13:22 GMT"}, {"location", "https://www.example.com"}, {"content-encoding", "gzip"}, {"set-cookie", "foo=ASDJKHQKBZXOQWEOPIUAXQWEOIU; max-age=3600; version=1"}},
		215,
	},
}

@(test)
hpack_does_the_examples :: proc(t: ^testing.T) {
	run :: proc(t: ^testing.T, examples: []Hpack_Example, most: int) {
		table: h2.Table
		encoder: h2.Encoder
		h2.table_begin(&table)
		h2.table_begin(&encoder.table)
		h2.table_limit(&table, most)
		h2.table_limit(&encoder.table, most)
		for e in examples {
			block := unhex(e.block)
			expected := strings.builder_make(context.temp_allocator)
			w := h2.Writer{bytes = make([]u8, 1024, context.temp_allocator)}
			for f in e.fields {
				strings.write_string(&expected, strings.concatenate({f.name, "=", f.value, "\n"}, context.temp_allocator))
				h2.field_write(&encoder, &w, f, .Yes)
			}
			text, ok := h2_unpack(&table, block)
			testing.expectf(t, ok && text == strings.to_string(expected), "read %q", text)
			testing.expect(t, table.size == e.size && encoder.table.size == e.size)
			if most == h2.TABLE_BYTES_MOST { // with a small table ours keeps less than the example does
				testing.expectf(t, slice.equal(w.bytes[:w.count], block), "written %x", w.bytes[:w.count])
			}
		}
	}
	run(t, HPACK_REQUESTS[:], h2.TABLE_BYTES_MOST)

	// The responses only for reading
	table: h2.Table
	h2.table_begin(&table)
	h2.table_limit(&table, 256)
	for e in HPACK_RESPONSES {
		text, ok := h2_unpack(&table, unhex(e.block))
		expected := strings.builder_make(context.temp_allocator)
		for f in e.fields {
			strings.write_string(&expected, strings.concatenate({f.name, "=", f.value, "\n"}, context.temp_allocator))
		}
		testing.expectf(t, ok && text == strings.to_string(expected), "read %q", text)
		testing.expect(t, table.size == e.size)
	}
}

@(test)
hpack_reads_numbers :: proc(t: ^testing.T) {
	// https://www.rfc-editor.org/rfc/rfc7541.html#appendix-C.1
	Number :: struct {
		bytes: string,
		bits:  uint,
		value: int,
	}
	for c in ([]Number{{"0a", 5, 10}, {"1f9a0a", 5, 1337}, {"2a", 8, 42}, {"1f00", 5, 31}}) {
		d := h2.Decoder{data = unhex(c.bytes)}
		testing.expect(t, h2.integer_read(&d, c.bits) == c.value && !d.failed && len(d.data) == 0)
		w := h2.Writer{bytes = make([]u8, 8, context.temp_allocator)}
		h2.integer_write(&w, 0, c.bits, c.value)
		testing.expect(t, slice.equal(w.bytes[:w.count], unhex(c.bytes)))
	}
	for bad in ([]string{"", "1f", "1f80", "1f8080808080808001", "1fffffffffffffffff7f"}) {
		d := h2.Decoder{data = unhex(bad)}
		h2.integer_read(&d, 5)
		testing.expectf(t, d.failed, "%s", bad)
	}
}

@(test)
hpack_huffman_goes_both_ways :: proc(t: ^testing.T) {
	dice: Dice
	for round in 0 ..< 2000 {
		text := roll_bytes(&dice, roll(&dice, 200))
		if round < 256 { // each byte by itself, whose code fills no whole byte
			text = []u8{u8(round)}
		} else if round % 2 == 0 {
			for &b in text {
				b = b % 95 + ' '
			}
		}
		w := h2.Writer{bytes = make([]u8, 1024, context.temp_allocator)}
		h2.huffman_write(&w, string(text))
		into := make([]u8, len(text), context.temp_allocator)
		count, ok := h2.huffman_read(into, w.bytes[:w.count])
		testing.expect(t, ok && !w.cut && count == len(text) && slice.equal(into, text))
		if len(text) > 0 { // no room
			_, ok = h2.huffman_read(into[1:], w.bytes[:w.count])
			testing.expect(t, !ok)
		}
		free_all(context.temp_allocator)
	}
	into: [64]u8
	// Too much at the end, not that of EOS, and EOS itself. https://www.rfc-editor.org/rfc/rfc7541.html#section-5.2
	for bad in ([]string{"ff", "1fff", "18", "00", "ffffffff", "fffffffc"}) {
		_, ok := h2.huffman_read(into[:], unhex(bad))
		testing.expectf(t, !ok, "%s", bad)
	}
}

// Whatever one side writes the other one reads, with tables that change their size on the way.
@(test)
hpack_stays_in_step :: proc(t: ^testing.T) {
	dice: Dice
	encoder: h2.Encoder
	table: h2.Table
	h2.table_begin(&encoder.table)
	h2.table_begin(&table)
	names := [?]string{"accept", "x-a", ":path", "cookie", "x-much-longer-than-the-others", "date"}
	for _ in 0 ..< 3000 {
		if roll(&dice, 10) == 0 {
			h2.encoder_limit(&encoder, roll(&dice, 6000))
		}
		w := h2.Writer{bytes = make([]u8, 32 * 1024, context.temp_allocator)}
		h2.block_begin(&encoder, &w)
		expected := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< roll(&dice, 8) {
			value := make([]u8, roll(&dice, 4) * roll(&dice, 300), context.temp_allocator)
			for &b in value {
				b = u8('a' + roll(&dice, 2)) if len(value) < 8 else u8(' ' + roll(&dice, 95))
			}
			f := h2.Field{names[roll(&dice, len(names))], string(value)}
			h2.field_write(&encoder, &w, f, h2.Keep(roll(&dice, 3)))
			strings.write_string(&expected, strings.concatenate({f.name, "=", f.value, "\n"}, context.temp_allocator))
		}
		text, ok := h2_unpack(&table, w.bytes[:w.count])
		testing.expect(t, ok && !w.cut && text == strings.to_string(expected))
		testing.expect(t, table.size == encoder.table.size && table.count == encoder.table.count && table.size <= table.most)
		free_all(context.temp_allocator)
	}
}

@(test)
hpack_refuses_damage :: proc(t: ^testing.T) {
	// No entry 0 and none that far, a table that is too large, a new size behind a field, and text that breaks off
	for bad in ([]string{"80", "be", "ff8001", "3fe2 1f", "82 20", "4001", "0005 6161", "7f"}) {
		table: h2.Table
		h2.table_begin(&table)
		_, ok := h2_unpack(&table, unhex(bad))
		testing.expectf(t, !ok, "%s", bad)
	}
	dice: Dice
	for round in 0 ..< 5000 {
		table: h2.Table
		h2.table_begin(&table)
		bytes := unhex(HPACK_RESPONSES[round % len(HPACK_RESPONSES)].block)
		damage(&dice, bytes)
		h2_unpack(&table, bytes)
		testing.expect(t, table.size >= 0 && table.size <= table.most && table.count <= h2.ENTRIES_MOST)
		free_all(context.temp_allocator)
	}
}

// -- Frames --

H2_Server :: struct {
	c:       ^h2.Connection,
	encoder: h2.Encoder,
	decoder: h2.Table,
}

h2_begin :: proc() -> ^H2_Server {
	s := new(H2_Server, context.temp_allocator)
	s.c = new(h2.Connection, context.temp_allocator)
	h2.table_begin(&s.encoder.table)
	h2.table_begin(&s.decoder)
	h2.begin(s.c)
	return s
}

h2_frame :: proc(kind: h2.Frame, flags: u8, id: u32, payload: []u8) -> []u8 {
	n := len(payload)
	head := []u8{u8(n >> 16), u8(n >> 8), u8(n), u8(kind), flags, u8(id >> 24), u8(id >> 16), u8(id >> 8), u8(id)}
	return slice.concatenate([][]u8{head, payload}, context.temp_allocator)
}

h2_send :: proc(s: ^H2_Server, kind: h2.Frame, flags: u8, id: u32, payload: []u8) {
	h2.receive(s.c, h2_frame(kind, flags, id, payload))
}

h2_block :: proc(s: ^H2_Server, fields: []h2.Field) -> []u8 {
	w := h2.Writer{bytes = make([]u8, 32 * 1024, context.temp_allocator)}
	for f in fields {
		h2.field_write(&s.encoder, &w, f, .Yes)
	}
	return w.bytes[:w.count]
}

h2_ask :: proc(s: ^H2_Server, ends := true) -> ^h2.Stream {
	return h2.stream_open(
		s.c,
		{method = "GET" if ends else "POST", authority = "example.com", path = "/a", fields = "Accept: */*\r\nCookie: a=b; session=0123456789abcdef0123\r\n", ends = ends},
		make([]u8, 1024, context.temp_allocator),
		make([]u8, h2.WINDOW_BYTES, context.temp_allocator),
	)
}

// The next frame that the client wants to send, which it is over with then.
h2_sent :: proc(s: ^H2_Server) -> (kind: h2.Frame, flags: u8, id: u32, payload: []u8, ok: bool) {
	out := s.c.out[:s.c.out_count]
	if len(out) < 9 {
		return
	}
	n := int(out[0]) << 16 | int(out[1]) << 8 | int(out[2])
	kind, flags, id = h2.Frame(out[3]), out[4], u32(out[5]) << 24 | u32(out[6]) << 16 | u32(out[7]) << 8 | u32(out[8])
	payload = slice.clone(out[9:][:n], context.temp_allocator)
	h2.out_taken(s.c, 9 + n)
	return kind, flags, id, payload, true
}

h2_drain :: proc(s: ^H2_Server) -> (kinds: [dynamic]h2.Frame) {
	kinds.allocator = context.temp_allocator
	for kind in h2_sent(s) {
		append(&kinds, kind)
	}
	return
}

h2_settled :: proc() -> ^H2_Server {
	s := h2_begin()
	h2.out_taken(s.c, len(h2.PREFACE))
	h2_send(s, .Settings, 0, 0, nil)
	h2_drain(s)
	return s
}

@(test)
h2_asks_for_several_at_once :: proc(t: ^testing.T) {
	s := h2_begin()
	c := s.c
	testing.expect(t, strings.has_prefix(string(c.out[:c.out_count]), h2.PREFACE))
	h2.out_taken(c, len(h2.PREFACE))
	kind, flags, id, payload, _ := h2_sent(s)
	testing.expect(t, kind == .Settings && flags == 0 && id == 0 && len(payload) % 6 == 0)
	kind, _, id, _, _ = h2_sent(s)
	testing.expect(t, kind == .Window_Update && id == 0)

	one, two := h2_ask(s), h2_ask(s)
	testing.expect(t, one.id == 1 && two.id == 3)
	for expected in ([]u32{1, 3}) {
		kind, flags, id, payload, _ = h2_sent(s)
		testing.expect(t, kind == .Headers && flags == h2.END_HEADERS | h2.END_STREAM && id == expected)
		text, ok := h2_unpack(&s.decoder, payload)
		testing.expect(t, ok)
		testing.expectf(t, text == ":method=GET\n:scheme=https\n:authority=example.com\n:path=/a\naccept=*/*\ncookie=a=b\ncookie=session=0123456789abcdef0123\n", "%q", text)
	}

	// The second is answered first, with its bytes one by one.
	h2_send(s, .Settings, 0, 0, nil)
	kind, flags, _, payload, _ = h2_sent(s)
	testing.expect(t, kind == .Settings && flags == h2.ACK && len(payload) == 0)
	all := slice.concatenate([][]u8{
		h2_frame(.Headers, h2.END_HEADERS, 3, h2_block(s, {{":status", "103"}, {"link", "</a>"}})),
		h2_frame(.Headers, h2.END_HEADERS, 3, h2_block(s, {{":status", "200"}, {"content-type", "text/html"}})),
		h2_frame(.Data, 0, 3, transmute([]u8)string("hello ")),
		h2_frame(.Data, h2.PADDED, 3, transmute([]u8)string("\x02you..")),
		h2_frame(.Headers, h2.END_HEADERS | h2.END_STREAM, 1, h2_block(s, {{":status", "404"}})),
		h2_frame(.Headers, h2.END_HEADERS | h2.END_STREAM, 3, h2_block(s, {{"x-trailer", "1"}})),
	}, context.temp_allocator)
	for i in 0 ..< len(all) {
		h2.receive(c, all[i:][:1])
	}
	testing.expect(t, !c.failed && one.status == 404 && one.ended && one.count == 0)
	testing.expect(t, two.status == 200 && two.ended && string(two.head[:two.head_count]) == "content-type: text/html\n")
	into: [64]u8
	testing.expect(t, string(into[:h2.stream_read(c, two, into[:])]) == "hello you")
	h2.stream_close(c, one)
	h2.stream_close(c, two)
	testing.expect(t, c.out_count == 0 && h2.streams_open(c) == 0)
}

@(test)
h2_keeps_to_the_windows :: proc(t: ^testing.T) {
	// What we send: 65535 bytes to begin with, for a stream and for all
	s := h2_settled()
	c := s.c
	up := h2_ask(s, ends = false)
	body := make([]u8, 200_000, context.temp_allocator)
	sent, frames := 0, 0
	for step in 0 ..< 10 {
		sent += h2.stream_write(c, up, body[sent:], true)
		for kind, _, _, payload in h2_sent(s) {
			if kind == .Data {
				frames += len(payload)
			}
		}
		if step == 4 {
			testing.expect(t, sent == 65535 && frames == sent)
			h2_send(s, .Window_Update, 0, up.id, {0, 1, 0, 0})
			testing.expect(t, h2.stream_write(c, up, body[sent:], true) == 0) // the other window is still closed
			h2_send(s, .Window_Update, 0, 0, {0, 16, 0, 0})
		}
	}
	testing.expect(t, sent == 65535 + 65536)
	h2_send(s, .Settings, 0, 0, {0, 4, 0, 0, 0, 0}) // all less by 65535: 6.9.2
	testing.expect(t, up.window_out == -65535)
	h2_send(s, .Settings, 0, 0, {0, 4, 0, 4, 0, 0})
	for sent < len(body) {
		h2_drain(s)
		n := h2.stream_write(c, up, body[sent:], true)
		testing.expect(t, n > 0) or_break
		sent += n
	}
	testing.expect(t, up.sent_all && !c.failed)

	// A body that waits to be sent leaves room for what the server has to hear.
	s = h2_settled()
	h2_send(s, .Settings, 0, 0, {0, 4, 0, 16, 0, 0})
	h2_send(s, .Window_Update, 0, 0, {0, 16, 0, 0})
	h2_drain(s)
	up = h2_ask(s, ends = false)
	testing.expect(t, h2.stream_write(s.c, up, body, true) < len(body) && h2.can_receive(s.c))
	for _ in 0 ..< 16384 / 17 {
		h2_send(s, .Ping, 0, 0, make([]u8, 8, context.temp_allocator))
	}
	testing.expect(t, !s.c.failed && !h2.can_receive(s.c) && h2.stream_write(s.c, up, body, true) == 0)
	h2_drain(s)
	testing.expect(t, h2.can_receive(s.c))

	// What we take: never more than there is room for, and each byte that was read is given back
	s = h2_settled()
	c = s.c
	down := h2_ask(s)
	h2_send(s, .Headers, h2.END_HEADERS, 1, h2_block(s, {{":status", "200"}}))
	h2_drain(s)
	dice: Dice
	may, all, came, got := h2.WINDOW_BYTES, h2.STREAMS_MOST * h2.WINDOW_BYTES, 0, 0
	into := make([]u8, 50_000, context.temp_allocator)
	for _ in 0 ..< 2000 {
		n := min(roll(&dice, 16385), may, all)
		data := make([]u8, n, context.temp_allocator)
		for &b, i in data {
			b = u8((came + i) * 7 >> 3)
		}
		h2_send(s, .Data, 0, 1, data)
		may, all, came = may - n, all - n, came + n
		for b in into[:h2.stream_read(c, down, into[:roll(&dice, len(into))])] {
			testing.expect(t, b == u8(got * 7 >> 3)) or_break
			got += 1
		}
		for kind, _, id, payload in h2_sent(s) {
			testing.expect(t, kind == .Window_Update)
			more := int(payload[0]) << 24 | int(payload[1]) << 16 | int(payload[2]) << 8 | int(payload[3])
			if id == 0 {
				all += more
			} else {
				may += more
			}
		}
	}
	testing.expect(t, !c.failed && !down.reset && came > 2 * h2.STREAMS_MOST * h2.WINDOW_BYTES)
	for may > 0 {
		n := min(may, 16384)
		h2_send(s, .Data, 0, 1, make([]u8, n, context.temp_allocator))
		may -= n
	}
	testing.expect(t, !down.reset)
	h2_send(s, .Data, 0, 1, {0})
	testing.expect(t, down.reset && down.code == .Flow_Control && !c.failed)
}

@(test)
h2_ends_what_it_may_not :: proc(t: ^testing.T) {
	Case :: struct {
		kind:    h2.Frame,
		flags:   u8,
		id:      u32,
		payload: []u8,
		code:    h2.Code,
	}
	for c, i in ([]Case{
		{.Data, 0, 0, {1}, .Protocol},
		{.Data, 0, 9, {1}, .Protocol}, // nobody has asked for that yet
		{.Data, h2.PADDED, 1, {1}, .Protocol},
		{.Data, h2.PADDED, 1, {}, .Protocol},
		{.Headers, h2.END_HEADERS, 0, {0x88}, .Protocol},
		{.Headers, h2.END_HEADERS, 2, {0x88}, .Protocol},
		{.Headers, h2.END_HEADERS, 1, {0x80}, .Compression},
		{.Headers, h2.END_HEADERS | h2.PRIORITY, 1, {0x88}, .Frame_Size},
		{.Priority, 0, 1, {1}, .Frame_Size},
		{.Priority, 0, 0, {0, 0, 0, 0, 0}, .Protocol},
		{.Rst_Stream, 0, 1, {0}, .Frame_Size},
		{.Rst_Stream, 0, 5, {0, 0, 0, 0}, .Protocol},
		{.Settings, 0, 1, {}, .Protocol},
		{.Settings, 0, 0, {0, 1}, .Frame_Size},
		{.Settings, h2.ACK, 0, {0, 1, 0, 0, 0, 0}, .Frame_Size},
		{.Settings, 0, 0, {0, 2, 0, 0, 0, 1}, .Protocol},
		{.Settings, 0, 0, {0, 4, 0x80, 0, 0, 0}, .Flow_Control},
		{.Settings, 0, 0, {0, 5, 0, 0, 0, 1}, .Protocol},
		{.Push_Promise, h2.END_HEADERS, 1, {0, 0, 0, 2, 0x82}, .Protocol},
		{.Ping, 0, 0, {1}, .Frame_Size},
		{.Ping, 0, 1, {0, 0, 0, 0, 0, 0, 0, 0}, .Protocol},
		{.Goaway, 0, 0, {0}, .Frame_Size},
		{.Goaway, 0, 1, {0, 0, 0, 0, 0, 0, 0, 0}, .Protocol},
		{.Window_Update, 0, 0, {0, 0, 0, 0}, .Protocol},
		{.Window_Update, 0, 0, {0x7F, 0xFF, 0xFF, 0xFF}, .Flow_Control},
		{.Window_Update, 0, 0, {1}, .Frame_Size},
		{.Continuation, h2.END_HEADERS, 1, {0x88}, .Protocol},
	}) {
		s := h2_settled()
		h2_ask(s)
		h2_drain(s)
		h2_send(s, c.kind, c.flags, c.id, c.payload)
		testing.expectf(t, s.c.failed && s.c.code == c.code, "case %d: %v %v", i, s.c.failed, s.c.code)
		kind, _, _, payload, _ := h2_sent(s)
		testing.expect(t, kind == .Goaway && payload[7] == u8(c.code))
	}

	s := h2_begin() // its settings have to come first
	h2_send(s, .Ping, 0, 0, make([]u8, 8, context.temp_allocator))
	testing.expect(t, s.c.failed && s.c.code == .Protocol)

	s = h2_settled() // longer than we allow
	h2.receive(s.c, {0, 64, 1, 0, 0, 0, 0, 0, 1})
	testing.expect(t, s.c.failed && s.c.code == .Frame_Size)

	s = h2_settled() // something between the parts of a header
	h2_ask(s)
	h2_send(s, .Headers, 0, 1, {0x88})
	h2_send(s, .Ping, 0, 0, make([]u8, 8, context.temp_allocator))
	testing.expect(t, s.c.failed && s.c.code == .Protocol)

	// Only that one answer is lost: https://www.rfc-editor.org/rfc/rfc9113.html#section-8.1.1
	for bad in ([][]h2.Field{
		{{"a", "b"}},
		{{":status", "20"}},
		{{":status", "101"}},
		{{":status", "200"}, {":status", "200"}},
		{{"a", "b"}, {":status", "200"}},
		{{":status", "200"}, {":path", "/"}},
		{{":status", "200"}, {"Upper", "b"}},
		{{":status", "200"}, {"a:b", "c"}},
		{{":status", "200"}, {"a", "b\nc: d"}},
		{{":status", "200"}, {"transfer-encoding", "chunked"}},
	}) {
		s = h2_settled()
		stream := h2_ask(s)
		h2_drain(s)
		h2_send(s, .Headers, h2.END_HEADERS, 1, h2_block(s, bad))
		testing.expectf(t, !s.c.failed && stream.reset && stream.code == .Protocol, "%v", bad)
		kind, _, id, _, _ := h2_sent(s)
		testing.expect(t, kind == .Rst_Stream && id == 1)
	}
}

// What costs a server nothing must not cost us much.
@(test)
h2_takes_no_floods :: proc(t: ^testing.T) {
	s := h2_settled()
	h2_ask(s)
	h2_send(s, .Headers, 0, 1, {0x88})
	for _ in 0 ..< 100_000 {
		h2_send(s, .Continuation, 0, 1, nil)
	}
	testing.expect(t, s.c.failed && s.c.code == .Enhance_Your_Calm)

	s = h2_settled()
	h2_ask(s)
	h2_send(s, .Headers, 0, 1, {0x88})
	for _ in 0 ..< 10 {
		h2_send(s, .Continuation, 0, 1, make([]u8, 16384, context.temp_allocator))
	}
	testing.expect(t, s.c.failed && s.c.code == .Enhance_Your_Calm)

	for kind in ([]h2.Frame{.Ping, .Settings, .Rst_Stream, .Data}) {
		s = h2_settled()
		h2_ask(s)
		h2_send(s, .Headers, h2.END_HEADERS, 1, {0x88})
		payload := make([]u8, 8 if kind == .Ping else 4 if kind == .Rst_Stream else 0, context.temp_allocator)
		for _ in 0 ..< 100_000 {
			h2_send(s, kind, 0, 1 if kind == .Rst_Stream || kind == .Data else 0, payload)
			h2_drain(s)
		}
		testing.expectf(t, s.c.failed && s.c.code == .Enhance_Your_Calm, "%v", kind)
	}

	s = h2_settled() // one long field that is named again and again
	stream := h2_ask(s)
	h2_drain(s)
	long := make([]u8, 3000, context.temp_allocator)
	slice.fill(long, 'a')
	block := make([dynamic]u8, context.temp_allocator)
	append(&block, ..[]u8{0x88, 0x40, 1, 'x', 0x7F, 0xB9, 0x16}) // 3000 with a prefix of 7 bits
	append(&block, ..long)
	for _ in 0 ..< 10_000 {
		append(&block, 0xBE)
	}
	h2_send(s, .Headers, h2.END_HEADERS, 1, block[:])
	testing.expect(t, s.c.failed && s.c.code == .Enhance_Your_Calm && stream.status == 0)
}

@(test)
h2_says_what_can_be_asked_again :: proc(t: ^testing.T) {
	s := h2_settled()
	one, two, three := h2_ask(s), h2_ask(s), h2_ask(s)
	h2_send(s, .Rst_Stream, 0, 1, {0, 0, 0, 7})
	testing.expect(t, one.reset && one.untouched && one.code == .Refused_Stream)
	h2_send(s, .Goaway, 0, 0, {0, 0, 0, 3, 0, 0, 0, 0})
	testing.expect(t, !two.reset && three.reset && three.untouched && !h2.stream_fits(s.c))
	h2_send(s, .Headers, h2.END_HEADERS | h2.END_STREAM, 3, {0x88})
	testing.expect(t, two.status == 200 && two.ended && !s.c.failed)

	// An answer that is whole stays, whatever comes behind it, also if we have not said all: 8.1
	s = h2_settled()
	one = h2_ask(s, ends = false)
	h2_send(s, .Headers, h2.END_HEADERS | h2.END_STREAM, 1, {0x88})
	h2_send(s, .Rst_Stream, 0, 1, {0, 0, 0, 8})
	testing.expect(t, one.status == 200 && one.ended && !one.reset && one.sent_all)

	// No more at once than the server wants
	s = h2_settled()
	h2_send(s, .Settings, 0, 0, {0, 3, 0, 0, 0, 1})
	one = h2_ask(s)
	testing.expect(t, one != nil && h2_ask(s) == nil)
	h2_drain(s)
	h2.stream_close(s.c, one) // it is told that nobody wants it any more, and what still comes is thrown away
	kind, _, id, payload, _ := h2_sent(s)
	testing.expect(t, kind == .Rst_Stream && id == 1 && payload[3] == u8(h2.Code.Cancel))
	h2_send(s, .Headers, h2.END_HEADERS, 1, h2_block(s, {{":status", "200"}, {"x-new", "1"}}))
	h2_send(s, .Data, h2.END_STREAM, 1, {1, 2, 3})
	two = h2_ask(s)
	h2_send(s, .Headers, h2.END_HEADERS, two.id, h2_block(s, {{":status", "200"}, {"x-new", "1"}})) // by its number
	testing.expect(t, !s.c.failed && string(two.head[:two.head_count]) == "x-new: 1\n")
}

// A header that does not fit into one frame, and one that comes in several
@(test)
h2_cuts_long_headers :: proc(t: ^testing.T) {
	s := h2_settled()
	dice: Dice
	fields := strings.builder_make(context.temp_allocator)
	signs := "{}~^|<>\\"
	for i in 0 ..< 10 {
		strings.write_string(&fields, "X-Field-")
		strings.write_byte(&fields, u8('0' + i))
		strings.write_string(&fields, ": ")
		for _ in 0 ..< 1700 {
			strings.write_byte(&fields, signs[roll(&dice, len(signs))]) // which are longer packed than plain
		}
		strings.write_string(&fields, "\r\n")
	}
	stream := h2.stream_open(s.c, {method = "GET", authority = "a", path = "/", fields = strings.to_string(fields), ends = true}, make([]u8, 32 * 1024, context.temp_allocator), make([]u8, h2.WINDOW_BYTES, context.temp_allocator))
	testing.expect(t, stream != nil)
	block := make([dynamic]u8, context.temp_allocator)
	frames := 0
	for kind, flags, id, payload in h2_sent(s) {
		testing.expect(t, id == 1 && kind == (.Headers if frames == 0 else .Continuation) && len(payload) <= 16384)
		testing.expect(t, flags == (h2.END_STREAM if frames == 0 else 0) | (h2.END_HEADERS if s.c.out_count == 0 else 0))
		append(&block, ..payload)
		frames += 1
	}
	text, ok := h2_unpack(&s.decoder, block[:])
	testing.expect(t, ok && frames == 2 && strings.count(text, "\n") == 14 && strings.contains(text, "x-field-9="))

	answer := h2_block(s, {{":status", "200"}, {"a", "b"}, {"c", "d"}})
	h2_send(s, .Headers, h2.END_STREAM, 1, answer[:2])
	h2_send(s, .Continuation, 0, 1, answer[2:3])
	testing.expect(t, stream.status == 0)
	h2_send(s, .Continuation, h2.END_HEADERS, 1, answer[3:])
	testing.expect(t, stream.status == 200 && stream.ended && string(stream.head[:stream.head_count]) == "a: b\nc: d\n")
}

@(test)
h2_survives_damage :: proc(t: ^testing.T) {
	dice: Dice
	for _ in 0 ..< 3000 {
		s := h2_settled()
		stream := h2_ask(s)
		all := slice.concatenate([][]u8{
			h2_frame(.Headers, 0, 1, h2_block(s, {{":status", "200"}})),
			h2_frame(.Continuation, h2.END_HEADERS, 1, h2_block(s, {{"server", "x"}, {"etag", "abcdef"}})),
			h2_frame(.Data, h2.PADDED, 1, {2, 'a', 'b', 0, 0}),
			h2_frame(.Settings, 0, 0, {0, 1, 0, 0, 1, 0, 0, 4, 0, 0, 1, 0}),
			h2_frame(.Window_Update, 0, 1, {0, 0, 1, 0}),
			h2_frame(.Data, h2.END_STREAM, 1, {'c'}),
			h2_frame(.Goaway, 0, 0, {0, 0, 0, 1, 0, 0, 0, 0}),
		}, context.temp_allocator)
		damage(&dice, all)
		for rest := all; len(rest) > 0; {
			n := 1 + roll(&dice, len(rest))
			h2.receive(s.c, rest[:n])
			rest = rest[n:]
		}
		testing.expect(t, stream.count >= 0 && stream.count <= h2.WINDOW_BYTES && stream.head_count <= len(stream.head))
		testing.expect(t, s.c.out_count <= h2.OUT_BYTES)
		free_all(context.temp_allocator)
	}
}

// The standard forbids the spaces: https://www.rfc-editor.org/rfc/rfc9113.html#section-8.2.1. But some sites send them.
@(test)
h2_takes_spaces_around_values :: proc(t: ^testing.T) {
	s := h2_settled()
	stream := h2_ask(s)
	h2_drain(s)
	h2_send(s, .Headers, h2.END_HEADERS, 1, h2_block(s, {{":status", "200"}, {"a", " b  c \t"}, {"d", "  "}}))
	testing.expect(t, !s.c.failed && !stream.reset && stream.status == 200)
	testing.expect_value(t, string(stream.head[:stream.head_count]), "a: b  c\nd: \n")
}
