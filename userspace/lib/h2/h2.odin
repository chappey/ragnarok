#+vet !unused-procedures
/*
HTTP/2 for a client, RFC 9113: many requests at once over one connection. It neither reads nor writes by itself: the
caller gives `receive` what came in, and sends what is in `out`. Each response goes to memory of whoever asked.
*/
package h2

import "lib:fmt"

STREAMS_MOST     :: 16 // our choice: requests at once over one connection
FRAME_BYTES_MOST :: 16384 // https://www.rfc-editor.org/rfc/rfc9113.html#section-4.2: the least that all have to take
FRAME_HEAD_BYTES :: 9 // https://www.rfc-editor.org/rfc/rfc9113.html#section-4.1
WINDOW_BYTES     :: 256 * 1024 // our choice: how much of a response can be on its way, as much as TCP takes for all
BLOCK_BYTES_MOST :: 32 * 1024 // our choice: a packed header, over all of its frames
FIELD_BYTES_MOST :: 16 * 1024 // our choice: one unpacked field
OUT_BYTES        :: 64 * 1024 // our choice: more than a header and a frame of data
REPLY_BYTES_MOST :: 20 * 1024 // our choice: more than what 16 KiB of frames, all PING, make us say
QUIET_FRAMES     :: 2000 // our choice: frames in a row that bring nobody anything
WINDOW_FIRST     :: 65535 // https://www.rfc-editor.org/rfc/rfc9113.html#section-6.9.2
WINDOW_MOST      :: 1 << 31 - 1 // https://www.rfc-editor.org/rfc/rfc9113.html#section-6.9.1
PREFACE          :: "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n" // https://www.rfc-editor.org/rfc/rfc9113.html#section-3.4

// https://www.rfc-editor.org/rfc/rfc9113.html#section-6
Frame :: enum u8 {
	Data          = 0,
	Headers       = 1,
	Priority      = 2,
	Rst_Stream    = 3,
	Settings      = 4,
	Push_Promise  = 5,
	Ping          = 6,
	Goaway        = 7,
	Window_Update = 8,
	Continuation  = 9,
}

END_STREAM  :: 0x01
ACK         :: 0x01
END_HEADERS :: 0x04
PADDED      :: 0x08
PRIORITY    :: 0x20

// https://www.rfc-editor.org/rfc/rfc9113.html#section-6.5.2
Setting :: enum u16 {
	Header_Table_Size      = 1,
	Enable_Push            = 2,
	Max_Concurrent_Streams = 3,
	Initial_Window_Size    = 4,
	Max_Frame_Size         = 5,
	Max_Header_List_Size   = 6,
}

// https://www.rfc-editor.org/rfc/rfc9113.html#section-7
Code :: enum u32 {
	None                = 0x0,
	Protocol            = 0x1,
	Internal            = 0x2,
	Flow_Control        = 0x3,
	Settings_Timeout    = 0x4,
	Stream_Closed       = 0x5,
	Frame_Size          = 0x6,
	Refused_Stream      = 0x7,
	Cancel              = 0x8,
	Compression         = 0x9,
	Connect             = 0xA,
	Enhance_Your_Calm   = 0xB,
	Inadequate_Security = 0xC,
	Http_1_1_Required   = 0xD,
}

// One request and its response
Stream :: struct {
	id:         u32, // 0: a free row
	// What the caller looks at
	status:     int, // of the response, 0 until all of its header is there
	head:       []u8, // its fields, each as "name: value\n"
	head_count: int,
	count:      int, // bytes of its body that wait in `ring`
	ended:      bool, // all of it has come
	reset:      bool, // it breaks off, and `code` says why
	untouched:  bool, // the server has not even looked at it, so it can be asked again whatever it is
	code:       Code,
	// And what it does not
	ring:       []u8,
	first:      int,
	sent_all:   bool, // of the request
	window_out: i64, // how much we may send
	window_in:  int, // how much the server may
	used:       int, // was read, and the server has not heard of it yet
}

Connection :: struct {
	failed:       bool, // it is over at once, and `code` says why
	leaving:      bool, // the server takes no more requests, or there are no numbers left for them
	code:         Code,
	settled:      bool, // the server has begun, as it has to, with its settings
	next:         u32, // the number of the next request
	streams:      [STREAMS_MOST]Stream,
	streams_most: int, // that the server takes at once
	window_first: i64, // what a new one may send
	frame_most:   int,
	window_out:   i64, // how much we may send on all of them together
	window_in:    int, // how much the server may
	used:         int,
	quiet:        int, // frames since the last that was of any use
	decoded:      Table,
	encoder:      Encoder,

	header:       [FRAME_HEAD_BYTES]u8, // of the frame that is coming in
	header_count: int,
	payload:      [FRAME_BYTES_MOST]u8,
	count:        int, // of what is there of it
	block:        [BLOCK_BYTES_MOST]u8, // a header over several frames
	block_count:  int,
	block_id:     u32, // whose it is; 0: none is on its way
	block_ends:   bool, // nothing comes behind it
	text:         [FIELD_BYTES_MOST]u8, // the field that is being unpacked

	out:          [OUT_BYTES]u8, // what the caller has to send
	out_count:    int,
}

// What the caller asks for. The `fields` are lines with \r\n behind each.
Request :: struct {
	method, authority, path: string,
	fields: string,
	ends:   bool, // no body comes behind it
}

// How much all responses together can have on their way: each of them has room for its own part.
@(private)
WINDOW_ALL :: STREAMS_MOST * WINDOW_BYTES

begin :: proc "contextless" (c: ^Connection) {
	c.failed, c.leaving, c.settled, c.code = false, false, false, .None
	c.next, c.streams, c.streams_most = 1, {}, STREAMS_MOST
	c.window_first, c.window_out, c.frame_most = WINDOW_FIRST, WINDOW_FIRST, FRAME_BYTES_MOST
	c.window_in, c.used, c.quiet = WINDOW_ALL, 0, 0
	c.header_count, c.count, c.block_count, c.block_id, c.out_count = 0, 0, 0, 0, 0
	table_begin(&c.decoded)
	table_begin(&c.encoder.table)
	c.encoder.resized = false

	c.out_count += copy(c.out[:], PREFACE)
	settings: [18]u8
	setting_put(settings[0:], .Enable_Push, 0)
	setting_put(settings[6:], .Initial_Window_Size, WINDOW_BYTES)
	setting_put(settings[12:], .Max_Header_List_Size, BLOCK_BYTES_MOST)
	frame_put(c, .Settings, 0, 0, settings[:])
	window_give(c, 0, WINDOW_ALL - WINDOW_FIRST)

	setting_put :: proc "contextless" (into: []u8, which: Setting, value: u32) {
		into[0], into[1] = u8(u16(which) >> 8), u8(which)
		number_put(into[2:], value)
	}
}

// The caller has sent so much of `out`.
out_taken :: proc "contextless" (c: ^Connection, count: int) {
	copy(c.out[:], c.out[count:c.out_count])
	c.out_count -= count
}

// Whether whatever 16 KiB of frames ask for fits into `out`. If not, the server has to wait until it takes some of that.
can_receive :: proc "contextless" (c: ^Connection) -> bool {
	return out_room(c) >= 0
}

// What requests can still fill of it: the rest is for what the server has to hear, or an upload would crowd that out.
@(private="file")
out_room :: proc "contextless" (c: ^Connection) -> int {
	return len(c.out) - REPLY_BYTES_MOST - c.out_count
}

streams_open :: proc "contextless" (c: ^Connection) -> (count: int) {
	for &s in c.streams {
		count += 1 if s.id != 0 else 0
	}
	return
}

// Whether another request can go out now.
stream_fits :: proc "contextless" (c: ^Connection) -> bool {
	return !c.failed && !c.leaving && streams_open(c) < min(c.streams_most, STREAMS_MOST)
}

/*
Sends a request. The response goes to `head` and `ring`, which stay until stream_close, and `ring` has WINDOW_BYTES.
Nil if there is no room now: the caller waits until some of `out` is gone, or another response is over.
*/
stream_open :: proc "contextless" (c: ^Connection, r: Request, head, ring: []u8) -> ^Stream {
	// Text is never longer packed than plain, but for a few bytes of each field.
	if !stream_fits(c) || len(ring) < WINDOW_BYTES || out_room(c) < len(r.path) + len(r.authority) + 2 * len(r.fields) + 512 {
		return nil
	}
	s: ^Stream
	for &one in c.streams {
		if one.id == 0 {
			s = &one
			break
		}
	}
	s^ = {id = c.next, head = head, ring = ring[:WINDOW_BYTES], window_out = c.window_first, window_in = WINDOW_BYTES, sent_all = r.ends}
	c.next += 2
	c.leaving ||= c.next > WINDOW_MOST // https://www.rfc-editor.org/rfc/rfc9113.html#section-5.1.1
	c.quiet = 0

	// The block goes to `out` as one piece, and is cut into frames then, so that nothing has to be kept twice.
	start := c.out_count + FRAME_HEAD_BYTES
	w := Writer{bytes = c.out[start:]}
	block_begin(&c.encoder, &w)
	field_write(&c.encoder, &w, {":method", r.method}, .Yes)
	field_write(&c.encoder, &w, {":scheme", "https"}, .Yes)
	field_write(&c.encoder, &w, {":authority", r.authority}, .Yes)
	field_write(&c.encoder, &w, {":path", r.path}, .No)
	rest := r.fields
	for line in line_next(&rest) {
		line_write(c, &w, line)
	}
	left, at, kind := w.count, start, Frame.Headers
	for {
		n := min(left, c.frame_most)
		flags := u8(END_HEADERS if n == left else 0) | u8(END_STREAM if kind == .Headers && r.ends else 0)
		head_put(c.out[at - FRAME_HEAD_BYTES:], n, kind, flags, s.id)
		left -= n
		at += n
		if left == 0 {
			break
		}
		copy(c.out[at + FRAME_HEAD_BYTES:][:left], c.out[at:][:left])
		at += FRAME_HEAD_BYTES
		kind = .Continuation
	}
	c.out_count = at
	return s

	line_next :: proc "contextless" (rest: ^string) -> (line: string, ok: bool) {
		for i in 0 ..< len(rest) - 1 {
			if rest[i] == '\r' && rest[i + 1] == '\n' {
				line, rest^ = rest[:i], rest[i + 2:]
				return line, true
			}
		}
		return
	}
}

@(private="file")
line_write :: proc "contextless" (c: ^Connection, w: ^Writer, line: string) {
	SECRET_LEAST :: 20 // our choice: a value that is longer is not found by trying
	colon := 0
	for colon < len(line) && line[colon] != ':' {
		colon += 1
	}
	if colon == len(line) || colon == 0 || colon > len(c.text) {
		return
	}
	name, value := name_lower(c.text[:], line[:colon]), trim(line[colon + 1:])
	switch name {
	case "cookie": // one by one, so that a new one does not send all again. RFC 9113, 8.2.3
		for value != "" {
			end := 0
			for end < len(value) && value[end] != ';' {
				end += 1
			}
			if one := trim(value[:end]); one != "" {
				field_write(&c.encoder, w, {name, one}, .Yes if len(one) >= SECRET_LEAST else .Never)
			}
			value = value[min(end + 1, len(value)):]
		}
	case "authorization":
		field_write(&c.encoder, w, {name, value}, .Never)
	case "content-length", "if-none-match", "if-modified-since", "range":
		field_write(&c.encoder, w, {name, value}, .No)
	case:
		field_write(&c.encoder, w, {name, value}, .Yes)
	}
}

@(private)
trim :: proc "contextless" (text: string) -> string {
	first, end := 0, len(text)
	for first < end && (text[first] == ' ' || text[first] == '\t') {
		first += 1
	}
	for end > first && (text[end - 1] == ' ' || text[end - 1] == '\t') {
		end -= 1
	}
	return text[first:end]
}

// Sends as much of the body as both windows and `out` have room for. With `ends`, all of `data` is the last of it.
stream_write :: proc "contextless" (c: ^Connection, s: ^Stream, data: []u8, ends: bool) -> (taken: int) {
	for !c.failed && !s.reset && !s.sent_all {
		room := min(out_room(c) - FRAME_HEAD_BYTES, c.frame_most, int(max(min(s.window_out, c.window_out), 0)))
		n := min(len(data) - taken, room)
		last := ends && taken + n == len(data)
		if room < 0 || n <= 0 && !last { // an empty frame needs no window. RFC 9113, 6.9.1
			break
		}
		frame_put(c, .Data, u8(END_STREAM if last else 0), s.id, data[taken:][:n])
		s.window_out -= i64(n)
		c.window_out -= i64(n)
		c.quiet = 0
		s.sent_all = last
		taken += n
	}
	return
}

// Takes what is there of the response, in one piece, and lets the server send as much again.
stream_read :: proc "contextless" (c: ^Connection, s: ^Stream, into: []u8) -> int {
	n := copy(into, s.ring[s.first:][:min(s.count, len(s.ring) - s.first)])
	s.first = (s.first + n) % len(s.ring)
	s.count -= n
	s.used += n
	if s.used >= WINDOW_BYTES / 4 && !s.ended && !s.reset && window_give(c, s.id, s.used) {
		s.window_in += s.used
		s.used = 0
	}
	return n
}

// The caller wants no more of it, whether it is over or not.
stream_close :: proc "contextless" (c: ^Connection, s: ^Stream) {
	if !c.failed && !s.reset && !(s.ended && s.sent_all) {
		stream_fail(c, s, .None if s.ended else .Cancel)
	}
	s^ = {}
}

// Says that nothing more will come from us. https://www.rfc-editor.org/rfc/rfc9113.html#section-6.8
goodbye :: proc "contextless" (c: ^Connection) {
	if !c.failed {
		fail(c, .None)
	}
}

// -- What comes in --

// Takes the next bytes of the server, in pieces of any size.
receive :: proc "contextless" (c: ^Connection, bytes: []u8) {
	rest := bytes
	for !c.failed {
		if c.header_count < FRAME_HEAD_BYTES {
			n := copy(c.header[c.header_count:], rest)
			c.header_count += n
			rest = rest[n:]
			if c.header_count < FRAME_HEAD_BYTES {
				return
			}
		}
		length := int(c.header[0]) << 16 | int(c.header[1]) << 8 | int(c.header[2])
		if length > FRAME_BYTES_MOST {
			fail(c, .Frame_Size)
			return
		}
		n := copy(c.payload[c.count:length], rest)
		c.count += n
		rest = rest[n:]
		if c.count < length {
			return
		}
		c.header_count, c.count = 0, 0
		frame_in(c, Frame(c.header[3]), c.header[4], number_get(c.header[5:]) & WINDOW_MOST, c.payload[:length])
	}
}

@(private="file")
frame_in :: proc "contextless" (c: ^Connection, kind: Frame, flags: u8, id: u32, payload: []u8) {
	// A server that only sends what costs it nothing would keep us busy for free. RFC 9113, 10.5
	c.quiet += 1
	switch {
	case c.quiet > QUIET_FRAMES:
		fail(c, .Enhance_Your_Calm)
		return
	case !c.settled && (kind != .Settings || flags & ACK != 0),
	     c.block_id != 0 && (kind != .Continuation || id != c.block_id): // nothing may come in between: 6.10
		fail(c, .Protocol)
		return
	}
	switch kind {
	case .Data:          data_in(c, flags, id, payload)
	case .Headers:       headers_in(c, flags, id, payload)
	case .Settings:      settings_in(c, flags, id, payload)
	case .Window_Update: window_in(c, id, payload)
	case .Priority: // which means nothing any more: 5.3.2
		if id == 0 {
			fail(c, .Protocol)
		} else if len(payload) != 5 {
			fail(c, .Frame_Size)
		}
	case .Rst_Stream: // https://www.rfc-editor.org/rfc/rfc9113.html#section-6.4
		s, ok := stream_find(c, id)
		if !ok {
			return
		}
		if len(payload) != 4 {
			fail(c, .Frame_Size)
		} else if s != nil && !s.reset {
			if s.ended { // all of its answer is there, so this only means that we need not say the rest: 8.1
				s.sent_all = true
				return
			}
			code := Code(number_get(payload))
			s.reset, s.ended, s.code, s.untouched = true, false, code, code == .Refused_Stream
		}
	case .Push_Promise: // which we have forbidden: 6.6
		fail(c, .Protocol)
	case .Ping: // https://www.rfc-editor.org/rfc/rfc9113.html#section-6.7
		if id != 0 {
			fail(c, .Protocol)
		} else if len(payload) != 8 {
			fail(c, .Frame_Size)
		} else if flags & ACK == 0 {
			reply(c, .Ping, ACK, payload)
		}
	case .Goaway: // https://www.rfc-editor.org/rfc/rfc9113.html#section-6.8
		if id != 0 {
			fail(c, .Protocol)
			return
		}
		if len(payload) < 8 {
			fail(c, .Frame_Size)
			return
		}
		c.leaving = true
		last := number_get(payload) & WINDOW_MOST
		for &s in c.streams {
			if s.id > last && !s.reset {
				s.reset, s.ended, s.untouched, s.code = true, false, true, Code(number_get(payload[4:]))
			}
		}
	case .Continuation: // https://www.rfc-editor.org/rfc/rfc9113.html#section-6.10
		if c.block_id == 0 {
			fail(c, .Protocol)
			return
		}
		block_in(c, flags, payload)
	} // what we do not know means nothing: 4.1
}

// The stream of a frame, or nil if we want no more of it. Not ok if there never was one.
@(private="file")
stream_find :: proc "contextless" (c: ^Connection, id: u32) -> (s: ^Stream, ok: bool) {
	if id & 1 == 0 || id >= c.next { // the server opens none, and 0 is the connection
		fail(c, .Protocol)
		return
	}
	for &one in c.streams {
		if one.id == id {
			return &one, true
		}
	}
	return nil, true
}

// Leaves out the padding. https://www.rfc-editor.org/rfc/rfc9113.html#section-6.1
@(private="file")
padding_cut :: proc "contextless" (c: ^Connection, flags: u8, payload: []u8) -> (data: []u8, ok: bool) {
	if flags & PADDED == 0 {
		return payload, true
	}
	if len(payload) == 0 || int(payload[0]) >= len(payload) {
		fail(c, .Protocol)
		return
	}
	return payload[1:len(payload) - int(payload[0])], true
}

// https://www.rfc-editor.org/rfc/rfc9113.html#section-6.1
@(private="file")
data_in :: proc "contextless" (c: ^Connection, flags: u8, id: u32, payload: []u8) {
	s, ok := stream_find(c, id)
	if !ok {
		return
	}
	// It counts for the connection whoever it is for, and whether or not anybody wants it. RFC 9113, 6.9
	if len(payload) > c.window_in {
		fail(c, .Flow_Control)
		return
	}
	c.window_in -= len(payload)
	c.used += len(payload)
	if c.used >= WINDOW_ALL / 4 {
		if !window_give(c, 0, c.used) {
			fail(c, .Enhance_Your_Calm)
			return
		}
		c.window_in += c.used
		c.used = 0
	}
	data: []u8
	if data, ok = padding_cut(c, flags, payload); !ok || s == nil || s.reset {
		return
	}
	switch {
	case s.ended:
		stream_fail(c, s, .Stream_Closed)
		return
	case s.status == 0:
		stream_fail(c, s, .Protocol)
		return
	case len(payload) > s.window_in: // so there is always room for it in the ring
		stream_fail(c, s, .Flow_Control)
		return
	}
	s.window_in -= len(payload)
	s.used += len(payload) - len(data)
	at := (s.first + s.count) % len(s.ring)
	n := copy(s.ring[at:], data)
	copy(s.ring, data[n:])
	s.count += len(data)
	if len(data) > 0 {
		c.quiet = 0
	}
	s.ended = flags & END_STREAM != 0
}

// https://www.rfc-editor.org/rfc/rfc9113.html#section-6.2
@(private="file")
headers_in :: proc "contextless" (c: ^Connection, flags: u8, id: u32, payload: []u8) {
	if _, ok := stream_find(c, id); !ok {
		return
	}
	data, ok := padding_cut(c, flags, payload)
	if !ok {
		return
	}
	if flags & PRIORITY != 0 {
		if len(data) < 5 {
			fail(c, .Frame_Size)
			return
		}
		data = data[5:]
	}
	c.block_id, c.block_ends, c.block_count = id, flags & END_STREAM != 0, 0
	block_in(c, flags, data)
}

@(private="file")
block_in :: proc "contextless" (c: ^Connection, flags: u8, part: []u8) {
	if len(part) > len(c.block) - c.block_count {
		fail(c, .Enhance_Your_Calm)
		return
	}
	c.block_count += copy(c.block[c.block_count:], part)
	if flags & END_HEADERS == 0 {
		return
	}
	s, _ := stream_find(c, c.block_id)
	c.block_id = 0
	block_read(c, s)
}

// Unpacks a header, for a stream or for nobody. https://www.rfc-editor.org/rfc/rfc9113.html#section-8.1
@(private="file")
block_read :: proc "contextless" (c: ^Connection, s: ^Stream) {
	wanted := s != nil && !s.reset
	trailer := wanted && s.status != 0
	good := !wanted || !s.ended && (!trailer || c.block_ends)
	status, count, size := 0, 0, 0
	regular := false
	d := Decoder{table = &c.decoded, data = c.block[:c.block_count], text = c.text[:]}
	for f in field_next(&d) {
		size += len(f.name) + len(f.value) + ENTRY_BYTES
		if size > 2 * BLOCK_BYTES_MOST { // a few bytes can name long fields again and again. RFC 9113, 10.5.1
			fail(c, .Enhance_Your_Calm)
			return
		}
		if !wanted || !good {
			continue
		}
		if len(f.name) > 0 && f.name[0] == ':' {
			// https://www.rfc-editor.org/rfc/rfc9113.html#section-8.3.2
			good = f.name == ":status" && status == 0 && !regular && !trailer && len(f.value) == 3
			for digit in transmute([]u8)f.value {
				good &&= digit >= '0' && digit <= '9'
				status = status * 10 + int(digit - '0')
			}
			good &&= status >= 100
			continue
		}
		regular = true
		good = field_good(f)
		if !good || trailer {
			continue
		}
		if count + len(f.name) + len(f.value) + 3 > len(s.head) {
			good = false
			continue
		}
		for text in ([?]string{f.name, ": ", f.value, "\n"}) {
			count += copy(s.head[count:], text)
		}
	}
	if d.failed {
		fail(c, .Compression)
		return
	}
	if !wanted {
		return
	}
	// One that only announces another has nothing behind it, and nobody has asked for 101.
	if !trailer && (status == 0 || status == 101 || status < 200 && c.block_ends) {
		good = false
	}
	if !good {
		stream_fail(c, s, .Protocol)
		return
	}
	if !trailer && status >= 200 {
		s.status, s.head_count = status, count
		c.quiet = 0
	}
	s.ended = c.block_ends
}

// https://www.rfc-editor.org/rfc/rfc9113.html#section-8.2.1, and 8.2.2 for those that are not allowed here
@(private="file")
field_good :: proc "contextless" (f: Field) -> bool {
	switch f.name {
	case "", "connection", "proxy-connection", "keep-alive", "transfer-encoding", "upgrade":
		return false
	}
	for c in transmute([]u8)f.name {
		if c <= ' ' || c >= 0x7F || c == ':' || c >= 'A' && c <= 'Z' {
			return false
		}
	}
	for c in transmute([]u8)f.value {
		if c == 0 || c == '\r' || c == '\n' {
			return false
		}
	}
	return len(trim(f.value)) == len(f.value)
}

// https://www.rfc-editor.org/rfc/rfc9113.html#section-6.5
@(private="file")
settings_in :: proc "contextless" (c: ^Connection, flags: u8, id: u32, payload: []u8) {
	if id != 0 {
		fail(c, .Protocol)
		return
	}
	if len(payload) % 6 != 0 || flags & ACK != 0 && len(payload) != 0 {
		fail(c, .Frame_Size)
		return
	}
	if flags & ACK != 0 {
		return
	}
	c.settled = true
	for rest := payload; len(rest) > 0; rest = rest[6:] {
		value := number_get(rest[2:])
		#partial switch Setting(u16(rest[0]) << 8 | u16(rest[1])) {
		case .Header_Table_Size:
			encoder_limit(&c.encoder, int(value))
		case .Enable_Push:
			if value != 0 {
				fail(c, .Protocol)
				return
			}
		case .Max_Concurrent_Streams:
			c.streams_most = int(value)
		case .Initial_Window_Size: // https://www.rfc-editor.org/rfc/rfc9113.html#section-6.9.2
			if value > WINDOW_MOST {
				fail(c, .Flow_Control)
				return
			}
			change := i64(value) - c.window_first
			c.window_first = i64(value)
			for &s in c.streams {
				if s.id == 0 {
					continue
				}
				s.window_out += change
				if s.window_out > WINDOW_MOST {
					fail(c, .Flow_Control)
					return
				}
			}
		case .Max_Frame_Size:
			if value < FRAME_BYTES_MOST || value >= 1 << 24 {
				fail(c, .Protocol)
				return
			}
			c.frame_most = min(int(value), FRAME_BYTES_MOST) // larger ones would only hold others up
		}
	}
	reply(c, .Settings, ACK, nil)
}

// https://www.rfc-editor.org/rfc/rfc9113.html#section-6.9
@(private="file")
window_in :: proc "contextless" (c: ^Connection, id: u32, payload: []u8) {
	if len(payload) != 4 {
		fail(c, .Frame_Size)
		return
	}
	more := i64(number_get(payload) & WINDOW_MOST)
	if id == 0 {
		c.window_out += more
		if more == 0 {
			fail(c, .Protocol)
		} else if c.window_out > WINDOW_MOST {
			fail(c, .Flow_Control)
		}
		return
	}
	s, ok := stream_find(c, id)
	if !ok || s == nil || s.reset {
		return
	}
	s.window_out += more
	if more == 0 {
		stream_fail(c, s, .Protocol)
	} else if s.window_out > WINDOW_MOST {
		stream_fail(c, s, .Flow_Control)
	}
}

// -- What goes out --

// Ends all of it. https://www.rfc-editor.org/rfc/rfc9113.html#section-5.4.1
@(private="file")
fail :: proc "contextless" (c: ^Connection, code: Code) {
	if c.failed {
		return
	}
	last: [8]u8 // that we have taken none of the server's streams, and why it ends
	number_put(last[4:], u32(code))
	frame_put(c, .Goaway, 0, 0, last[:])
	c.failed, c.code = true, code
}

// Ends one. https://www.rfc-editor.org/rfc/rfc9113.html#section-5.4.2
@(private="file")
stream_fail :: proc "contextless" (c: ^Connection, s: ^Stream, code: Code) {
	why: [4]u8
	number_put(why[:], u32(code))
	reply(c, .Rst_Stream, 0, why[:], s.id)
	s.reset, s.ended, s.code = true, false, code
}

// For what the server has to hear. If it takes none of it, yet goes on, that is its own fault.
@(private="file")
reply :: proc "contextless" (c: ^Connection, kind: Frame, flags: u8, payload: []u8, id := u32(0)) {
	if !frame_put(c, kind, flags, id, payload) {
		fail(c, .Enhance_Your_Calm)
	}
}

@(private="file")
window_give :: proc "contextless" (c: ^Connection, id: u32, more: int) -> bool {
	bytes: [4]u8
	number_put(bytes[:], u32(more))
	return frame_put(c, .Window_Update, 0, id, bytes[:])
}

// All of it, or nothing.
@(private="file")
frame_put :: proc "contextless" (c: ^Connection, kind: Frame, flags: u8, id: u32, payload: []u8) -> bool {
	into := c.out[c.out_count:]
	if len(into) < FRAME_HEAD_BYTES + len(payload) {
		return false
	}
	head_put(into, len(payload), kind, flags, id)
	c.out_count += FRAME_HEAD_BYTES + copy(into[FRAME_HEAD_BYTES:], payload)
	return true
}

// https://www.rfc-editor.org/rfc/rfc9113.html#section-4.1
@(private="file")
head_put :: proc "contextless" (into: []u8, length: int, kind: Frame, flags: u8, id: u32) {
	into[0], into[1], into[2], into[3], into[4] = u8(length >> 16), u8(length >> 8), u8(length), u8(kind), flags
	number_put(into[5:], id)
}

@(private="file")
number_put :: proc "contextless" (into: []u8, value: u32) {
	into[0], into[1], into[2], into[3] = u8(value >> 24), u8(value >> 16), u8(value >> 8), u8(value)
}

// Why it broke off, for a person
code_text :: proc "contextless" (into: []u8, code: Code) -> string {
	switch code {
	case .None:                return "The server ended the connection"
	case .Refused_Stream:      return "The server takes no more requests"
	case .Enhance_Your_Calm:   return "The connection was used too much"
	case .Compression:         return "The header of the answer is damaged"
	case .Protocol, .Internal, .Flow_Control, .Settings_Timeout, .Stream_Closed, .Frame_Size, .Cancel, .Connect, .Inadequate_Security, .Http_1_1_Required:
	}
	return fmt.bprintf(into, "HTTP/2 broke off with error %i", u32(code))
}
