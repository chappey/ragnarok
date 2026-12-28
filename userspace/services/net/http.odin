package net

import "base:intrinsics"
import "lib:compress/brotli"
import "lib:compress/inflate"
import "lib:encoding/hex"
import "lib:fmt"
import "lib:ipc"
import "lib:net/h2"
import "lib:net/url"
import "lib:net/websocket"
import "lib:strings"
import "lib:sys"

/*
HTTP/1.1 for a client: RFC 9112 (June 2022) for how it is written, and RFC 9110 for what it means. A connection is used
again if it can be: keep.odin. A server that has HTTP/2 is asked with that: session.odin. Left out: pipelining (9.3.2),
what trailers say (7.1.2), all codings but chunked, gzip and Brotli, and proxies. Cookies and what was asked before are
the client's business. Services 4.13
https://www.rfc-editor.org/rfc/rfc9112.html
*/

HEADER_BYTES_MOST :: 48 * 1024 // our choice: all of a response's header
LINE_BYTES_MOST   :: h2.FIELD_BYTES_MOST
REDIRECTS_MOST    :: 5 // our choice
PAGE_BYTES_MOST   :: 1 << 30 // our choice: something that never ends does end
#assert(inflate.UNPACKED_BYTES_MOST == PAGE_BYTES_MOST) // packing does not get anybody past it
RINGS_BYTES_MOST  :: 48 << 20 // our choice: for all jobs together, as one that unpacks Brotli can want 16 MiB
HOLD_US           :: SECOND / 50 // our choice: how long a part of a page waits for more, as a chunk for each packet costs a lot
SKIP_BYTES_MOST   :: 32 * 1024 // our choice: what is read only to keep a connection
SKIP_US           :: SECOND / 4 // our choice: and how long that may take
#assert(HEADER_BYTES_MOST < ipc.NET_DATA_BYTES)
#assert(url.BYTES_MOST == ipc.NET_TEXT_BYTES_MOST)

// What the client asked for
Request :: struct {
	method:      ipc.Http_Method,
	field_count: int,
	fields:      [ipc.NET_HEAD_BYTES_MOST]u8,
	part_count:  int, // of the body, what came with the request
	part:        [ipc.NET_DATA_BYTES]u8,
	body_bytes:  u64,
	sent_more:   bool, // the client was asked for more of it, and cannot be asked again
	url:         [2][url.BYTES_MOST]u8, // the one in use, and room for where it leads
}

Response :: struct {
	c:           ^Connection,
	server:      Server,
	secure:      bool,
	session:     ^Session, // of HTTP/2, and what is ours of it; nil with HTTP/1.1
	stream:      ^h2.Stream,
	near:        bool, // it is at home
	heard:       bool, // the server has said something
	stays:       bool, // the connection is for another request once all of this response is read
	read:        bool, // which it is
	at, count:   int,
	header_left: int,
	bytes:       [16 * 1024]u8,
	line:        [LINE_BYTES_MOST]u8,
	key:         [websocket.KEY_BYTES]u8, // for Ws_Open
	out:         [40 * 1024]u8, // the header of the request
	head:        [HEADER_BYTES_MOST]u8, // the fields as they came
	head_count:  int,
	location:    [url.BYTES_MOST]u8,
}

// Takes over what the channel says, before the client can change it.
request_take :: proc "contextless" (j: ^Job, c: ^ipc.Net_Channel) {
	r := &j.request
	r.method, r.sent_more = .Get, false
	r.field_count, r.part_count, r.body_bytes = 0, 0, 0
	if j.op != .Http && j.op != .Ws_Open {
		return
	}
	fields := min(int(intrinsics.volatile_load(&c.head_count)), len(r.fields))
	all := min(int(intrinsics.volatile_load(&c.data_count)), len(c.data))
	r.field_count = copy(r.fields[:], c.data[:min(fields, all)])
	if j.op == .Ws_Open {
		return
	}
	r.method = intrinsics.volatile_load(&c.method)
	r.part_count = copy(r.part[:], c.data[r.field_count:all])
	r.body_bytes = intrinsics.volatile_load(&c.body_bytes)
}

// For a program, which hears all that the server says.
http :: proc "contextless" (text: string) -> string {
	r := &g_job.request
	if r.method > max(ipc.Http_Method) {
		return "Unknown HTTP method"
	}
	if r.body_bytes < u64(r.part_count) || (r.body_bytes > 0 && !ipc.http_can_have_body(r.method)) {
		return "The body does not fit the request"
	}
	if !fields_check(string(r.fields[:r.field_count])) {
		return "A field of the header is not allowed, or makes no sense"
	}
	to, ok := url.parse(text)
	if !ok {
		return address_problem(text)
	}
	problem, _, _ := fetch(to, text, notes = false)
	return problem
}

NO_URL :: "That is not a URL"

// Why there is no such address
address_problem :: proc "contextless" (address: string) -> string {
	fault := url.address_fault(address)
	return url.fault_texts[fault] if fault != .None else NO_URL
}

// For a person: only the page itself is worth having, wherever it has moved.
get :: proc "contextless" (text: string) -> string {
	r := &g_job.request
	whole: [url.BYTES_MOST + 8]u8 // A person can leave out the scheme.
	start := 0 if strings.starts_fold(text, "http://") || strings.starts_fold(text, "https://") else copy(whole[:], "http://")
	start += copy(whole[start:], text)
	address, whole_fits := url.resolve(r.url[0][:], "", string(whole[:start]))
	if !whole_fits {
		return NO_URL
	}
	which, count := 0, len(address)
	for _ in 0 ..= REDIRECTS_MOST {
		from, ok := url.parse(string(r.url[which][:count]))
		if !ok {
			return address_problem(string(r.url[which][:count]))
		}
		problem, leads, _ := fetch(from, string(r.url[which][:count]), notes = true)
		if problem != "" || leads == "" || g_job.dropped {
			return problem
		}
		next, fits := url.resolve(r.url[which ~ 1][:], string(r.url[which][:count]), leads)
		if !fits {
			return "The page moved to a URL that is too long"
		}
		_, good := url.parse(next)
		if !good || !(strings.starts_fold(next, "http://") || strings.starts_fold(next, "https://")) {
			return "The page moved to where we cannot go"
		}
		which ~= 1
		count = len(next)
		put("Moved to ")
		put(next)
		put("\n")
		put("\n")
		if !chunk_send(.Note) {
			return ""
		}
	}
	return "The page keeps moving"
}

// Takes a line with \r\n behind it off the front.
line_next :: proc "contextless" (rest: ^string) -> (line: string, ok: bool) {
	for i in 0 ..< len(rest) - 1 {
		if rest[i] == '\r' && rest[i + 1] == '\n' {
			line, rest^ = rest[:i], rest[i + 2:]
			return line, true
		}
	}
	return
}

// Whether these can go into a header without changing where it ends or what the rest of it means. The names that say
// how the message is put together are ours alone. https://www.rfc-editor.org/rfc/rfc9110.html#section-5.5
fields_check :: proc "contextless" (fields: string) -> bool {
	rest := fields
	for line in line_next(&rest) {
		colon := find(line, ':')
		if colon <= 0 {
			return false
		}
		for c in transmute([]u8)line[:colon] { // https://www.rfc-editor.org/rfc/rfc9110.html#section-5.6.2
			switch c {
			case '0' ..= '9', 'a' ..= 'z', 'A' ..= 'Z', '!', '#', '$', '%', '&', '\'', '*', '+', '-', '.', '^', '_', '`', '|', '~':
			case:
				return false
			}
		}
		for c in transmute([]u8)line[colon:] {
			if c < ' ' && c != '\t' || c == 0x7F {
				return false
			}
		}
		for ours in ([?]string{"Host", "Connection", "Content-Length", "Transfer-Encoding", "TE", "Trailer", "Upgrade", "Expect", "Accept-Encoding", "Keep-Alive", "Proxy-Connection", "Sec-WebSocket-Key", "Sec-WebSocket-Version", "Sec-WebSocket-Extensions", "Sec-WebSocket-Accept"}) {
			if strings.equal_fold(line[:colon], ours) {
				return false
			}
		}
	}
	return rest == ""
}

number_parse :: proc "contextless" (text: string, base: u64) -> (value: u64, digits: int) {
	for digits < len(text) {
		digit := u64(hex.digit_value(text[digits]))
		if digit >= base || value > 1 << 58 {
			break
		}
		value = value * base + digit
		digits += 1
	}
	return
}

/*
Gets one page and hands it over, or says where it moved. A server may end a connection that waits at any time, also just
when we use it again, and it may have forgotten its ticket. So if nothing at all comes back then, that did not count, and
all is new the second time. Only what can be asked twice goes over an old connection. PUT and DELETE could be, too, but
the second answer would be another one: https://www.rfc-editor.org/rfc/rfc9110.html#section-9.2.2
*/
fetch :: proc "contextless" (from: url.Url, address: string, notes: bool) -> (problem, leads: string, status: u64) {
	r := &g_job.response
	if len(from.host) > NAME_BYTES_MOST {
		return "That is not the name of a host", "", 0
	}
	r.secure, r.session, r.stream = from.secure, nil, nil
	server_set(&r.server, from.host, from.port, from.secure)
	g_kept.requests += 1
	q := &g_job.request
	twice := q.method == .Get || q.method == .Head || q.method == .Options && q.body_bytes == u64(q.part_count)
	for try in 1 ..= SESSION_TRIES {
		s := session_find(&r.server, twice)
		if s == nil {
			if problem, leads, status, s = connection_use(r, from, address, notes, twice); s == nil {
				return
			}
		}
		again: bool
		problem, leads, status, again = session_exchange(s, r, from, address, notes, twice)
		if !again || try == SESSION_TRIES {
			return
		}
	}
	return
}

// Asks with HTTP/1.1, or makes a connection that turns out to be for HTTP/2, over which nothing was asked yet.
connection_use :: proc "contextless" (r: ^Response, from: url.Url, address: string, notes, twice: bool) -> (problem, leads: string, status: u64, session: ^Session) {
	r.c = idle_take(&r.server, &g_tls.live) if twice else nil
	if r.c != nil {
		tls_again(r.c, &r.server)
		problem, leads, status = exchange(r, from, address, notes)
		if problem == "" || r.heard || g_job.dropped || client_is_gone() {
			return
		}
	}
	row := session_claim(&r.server)
	defer if session == nil {
		session_release(row)
	}
	if r.c, problem = server_connect(&r.server, HTTP_2_OR_1 if row != nil else HTTP_1); problem != "" {
		return
	}
	g_kept.connections += 1
	if row != nil {
		if g_tls.multiplexed {
			session_begin(row, r.c)
			return "", "", 0, row
		}
		plain_add(&r.server)
		session_release(row)
		row = nil // from now on another job can have it
	}
	problem, leads, status = exchange(r, from, address, notes)
	return
}

// One request and its response, over a connection that is then closed or kept.
exchange :: proc "contextless" (r: ^Response, to: url.Url, address: string, notes: bool) -> (problem, leads: string, status: u64) {
	r.at, r.count, r.header_left = 0, 0, HEADER_BYTES_MOST
	r.heard, r.stays, r.read, r.near = false, false, false, place_now(r.c.to) == .Home
	defer {
		quiet := r.at == r.count && (tls_is_quiet() if r.secure else r.c.in_count == 0)
		if r.read && r.stays && quiet && r.c.state == .Open && !r.c.peer_finished {
			idle_put(r.c, &r.server, &g_tls.live)
		} else {
			if r.secure {
				tls_close()
			}
			tcp_close(r.c)
		}
	}
	request_send(r, to)
	if problem = body_send(r); problem != "" || g_job.dropped {
		return
	}
	return response_read(r, address, notes)
}

// All in one piece, as each piece would go out by itself.
request_send :: proc "contextless" (r: ^Response, to: url.Url) {
	#assert(ipc.NET_HEAD_BYTES_MOST + 2 * url.BYTES_MOST + 512 < size_of(Response{}.out))
	count := 0
	for part in ([?]string{ipc.http_method_names[g_job.request.method], " ", "/" if to.path == "" || to.path[0] != '/' else "", to.path, " HTTP/1.1\r\nHost: "}) {
		out_put(r, &count, part)
	}
	authority_put(r, &count, to)
	out_put(r, &count, "\r\n")
	fields_put(r, &count)
	out_put(r, &count, "\r\n")
	write(r, string(r.out[:count]), false)
}

out_put :: proc "contextless" (r: ^Response, count: ^int, text: string) {
	count^ += copy(r.out[count^:], text)
}

// The host with its port, unless that is the usual one. https://www.rfc-editor.org/rfc/rfc9110.html#section-7.2
authority_put :: proc "contextless" (r: ^Response, count: ^int, to: url.Url) {
	bracket := find(to.host, ':') >= 0
	for part in ([?]string{"[" if bracket else "", to.host, "]" if bracket else ""}) {
		out_put(r, count, part)
	}
	number: [40]u8
	if to.port != (443 if to.secure else 80) {
		out_put(r, count, fmt.bprintf(number[:], ":%i", to.port))
	}
}

// What the client wants to say, and what it has left to us
fields_put :: proc "contextless" (r: ^Response, count: ^int) {
	q := &g_job.request
	fields := string(q.fields[:q.field_count])
	out_put(r, count, fields)
	at := 0
	if _, named := ipc.http_field(fields, "User-Agent", &at); !named {
		out_put(r, count, "User-Agent: wget\r\n")
	}
	at = 0
	if _, wished := ipc.http_field(fields, "Accept", &at); !wished {
		out_put(r, count, "Accept: */*\r\n")
	}
	if g_job.op == .Ws_Open { // https://www.rfc-editor.org/rfc/rfc6455.html#section-4.1
		out_put(r, count, "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: ")
		out_put(r, count, string(r.key[:]))
		out_put(r, count, "\r\n")
		return
	}
	number: [40]u8
	// The first three expect a body, even an empty one. https://www.rfc-editor.org/rfc/rfc9110.html#section-8.6
	if q.method == .Post || q.method == .Put || q.method == .Patch || q.body_bytes > 0 {
		out_put(r, count, fmt.bprintf(number[:], "Content-Length: %i\r\n", q.body_bytes))
	}
	// A part from the middle of something packed cannot be unpacked, as it is one of the packed bytes.
	// https://www.rfc-editor.org/rfc/rfc9110.html#section-14.1.2
	at = 0
	_, is_part := ipc.http_field(fields, "Range", &at)
	out_put(r, count, "Accept-Encoding: identity\r\n" if is_part else "Accept-Encoding: gzip, br\r\n")
}

// Sends the body, for all of which the client has to be asked if it is long.
body_send :: proc "contextless" (r: ^Response) -> string {
	q := &g_job.request
	left := q.body_bytes - u64(q.part_count)
	if q.body_bytes > 0 {
		if problem := write(r, string(q.part[:q.part_count]), left == 0); problem != "" {
			return problem
		}
	}
	// A server that answers now has had enough.
	for left > 0 && (stream_wants_more(r) if r.stream != nil else r.c.state == .Open && !(tls_has_data() if r.secure else r.c.in_count > 0)) {
		q.sent_more = true
		if !chunk_send(.Want) {
			return ""
		}
		channel := g_job.client.channel
		count := min(int(intrinsics.volatile_load(&channel.data_count)), len(channel.data))
		if count == 0 || u64(count) > left {
			return "The body has another length than was said"
		}
		q.part_count = copy(q.part[:], channel.data[:count])
		left -= u64(count)
		if problem := write(r, string(q.part[:q.part_count]), left == 0); problem != "" {
			return problem
		}
	}
	r.stays = left == 0
	return ""
}

// last if nothing of the request comes behind it, which only HTTP/2 has to know.
write :: proc "contextless" (r: ^Response, text: string, last: bool) -> (problem: string) {
	if r.stream != nil {
		return stream_body_send(r, transmute([]u8)text, last)
	}
	// A broken connection shows when we read, and takes nothing more until then.
	if r.secure {
		tls_write(transmute([]u8)text)
	} else {
		tcp_write(r.c, transmute([]u8)text)
	}
	return
}

// Why there was nothing more to read; empty if the server was done.
ended_why :: proc "contextless" (r: ^Response) -> string {
	if r.stream != nil {
		return stream_why(r)
	}
	return g_tls.problem if r.secure else r.c.problem
}

// Whether the next read has something to say without waiting: data, or that there will be none.
has_more :: proc "contextless" (r: ^Response) -> bool {
	return r.c.state != .Open || r.c.peer_finished || (tls_has_data() if r.secure else r.c.in_count > 0)
}

// For a job that has a part of the page and would wait for the next: does that for as long as the part can wait, and then
// hands it over. False if nobody wants the rest. Look at everything after it.
hold :: proc "contextless" () -> bool {
	if now() < g_job.send_by {
		pump(g_job.send_by)
		return true
	}
	return chunk_send(.Body)
}

// False at the end of what the server sends, or if nobody wants the rest.
fill :: proc "contextless" (r: ^Response) -> bool {
	r.at, r.count = 0, 0
	for g_job.send_by != 0 && !has_more(r) {
		if !hold() {
			return false
		}
	}
	r.count = tls_read(r.bytes[:]) if r.secure else tcp_read(r.c, r.bytes[:])
	r.heard ||= r.count > 0
	return r.count > 0
}

// A line without its end. It stays until the next one is read. A field can go on in lines that begin with a space.
// https://www.rfc-editor.org/rfc/rfc9112.html#section-5.2
line_read :: proc "contextless" (r: ^Response, is_field := false) -> (line: string, ok: bool) {
	count := 0
	for {
		if r.at == r.count && !fill(r) {
			return
		}
		c := r.bytes[r.at]
		r.at += 1
		r.header_left -= 1
		if c == '\n' {
			if count > 0 && r.line[count - 1] == '\r' {
				count -= 1
			}
			// There is always another one behind a field, so this does not wait for what never comes
			if !is_field || count == 0 || r.at == r.count && !fill(r) || r.bytes[r.at] != ' ' && r.bytes[r.at] != '\t' {
				break
			}
			c = ' '
		}
		if count == len(r.line) || r.header_left < 0 {
			return
		}
		r.line[count] = c
		count += 1
	}
	return string(r.line[:count]), true
}

cut_why :: proc "contextless" (r: ^Response) -> string {
	why := ended_why(r)
	return why if why != "" else "The connection ended before the page did"
}

BROKEN    :: "The server's answer makes no sense"
TOO_LARGE :: "The page is too large"
PACKED    :: "The server packs the page in a way we do not know"

// What comes before the page
Head :: struct {
	status:   u64,
	reason:   string, // the status in words, for when there is no page
	location: string, // empty if there is none
	length:   i64, // -1 if there is none
	chunked:  bool,
	packing:  enum u8 {None, Gzip, Brotli, Unknown}, // of the page itself
}

response_read :: proc "contextless" (r: ^Response, address: string, notes: bool) -> (problem, leads: string, status: u64) {
	head: Head
	if r.stream != nil {
		head, problem = stream_head_read(r)
	} else {
		head, problem = head_read(r)
	}
	status = head.status
	if problem != "" {
		return
	}
	switch status {
	case 301, 302, 303, 307, 308: // https://www.rfc-editor.org/rfc/rfc9110.html#section-15.4
		if head.location != "" && notes {
			body_skip(r, &head)
			return "", head.location, status
		}
	}
	// https://www.rfc-editor.org/rfc/rfc9112.html#section-6.3, 1
	is_bare := g_job.request.method == .Head || status == 204 || status == 304
	if notes {
		if status / 100 != 2 {
			return head.reason, "", status
		}
		r.read = is_bare
		return "" if is_bare else body_read(r, &head), "", status
	}
	channel := g_job.client.channel
	channel.status, channel.near = u32(status), b32(r.near)
	channel.text_count = u32(copy(channel.text[:], address))
	g_job.data_count = copy(channel.data[:], r.head[:r.head_count])
	if !chunk_send(.Head) {
		return
	}
	if is_bare {
		r.read = true
		return
	}
	return body_read(r, &head), "", status
}

head_read :: proc "contextless" (r: ^Response) -> (head: Head, problem: string) {
	for head.status < 200 && head.status != 101 { // the others only announce one. https://www.rfc-editor.org/rfc/rfc9110.html#section-15.2
		head, r.head_count = {length = -1}, 0
		line, ok := line_read(r)
		if !ok {
			why := ended_why(r)
			return head, why if why != "" else BROKEN
		}
		if len(line) < 12 || line[:7] != "HTTP/1." || line[8] != ' ' {
			return head, BROKEN
		}
		// https://www.rfc-editor.org/rfc/rfc9112.html#section-9.3. Older ones say if it stays, and we do not ask them to
		r.stays &&= line[7] != '0'
		digits: int
		head.status, digits = number_parse(line[9:12], 10)
		if digits != 3 || head.status < 100 || head.status == 101 && g_job.op != .Ws_Open {
			return head, BROKEN
		}
		reason := &g_job.problem
		count := copy(reason[:], "The server says ")
		count += copy(reason[count:], line[9:])
		head.reason = string(reason[:count])
		for {
			line, ok = line_read(r, true)
			if !ok {
				return head, BROKEN
			}
			if line == "" {
				break
			}
			for &c in r.line[:len(line)] { // https://www.rfc-editor.org/rfc/rfc9110.html#section-5.5
				c = ' ' if c == '\r' || c == 0 else c
			}
			colon := find(line, ':')
			if colon <= 0 || line[0] == ' ' || line[0] == '\t' { // no field, as old servers send at times. Nobody else gets this connection
				r.stays = false
				continue
			}
			if name := strings.trim(line[:colon]); len(name) < colon { // https://www.rfc-editor.org/rfc/rfc9112.html#section-5.1
				r.stays = false
				line = line[:len(name) + copy(r.line[len(name):], line[colon:])]
			}
			r.head_count += copy(r.head[r.head_count:], line)
			r.head_count += copy(r.head[r.head_count:], "\n")
			problem = field_in(r, &head, line)
			if problem != "" {
				return
			}
		}
	}
	// The chunks count, but who says both may want what follows to be taken for the next answer.
	// https://www.rfc-editor.org/rfc/rfc9112.html#section-6.3
	r.stays &&= !head.chunked || head.length < 0
	return
}

// Takes what we need from one line of the header.
field_in :: proc "contextless" (r: ^Response, head: ^Head, line: string) -> (problem: string) {
	colon := find(line, ':')
	if colon <= 0 {
		return BROKEN
	}
	name, value := line[:colon], strings.trim(line[colon + 1:])
	switch {
	case strings.equal_fold(name, "Content-Length"):
		number, digits := number_parse(value, 10)
		if digits == 0 || digits != len(value) || (head.length >= 0 && head.length != i64(number)) {
			return BROKEN
		}
		head.length = i64(number)
	case strings.equal_fold(name, "Transfer-Encoding"):
		if !strings.equal_fold(value, "chunked") {
			return PACKED
		}
		if head.chunked { // https://www.rfc-editor.org/rfc/rfc9112.html#section-6.1
			return BROKEN
		}
		head.chunked = true
	case strings.equal_fold(name, "Connection"): // https://www.rfc-editor.org/rfc/rfc9112.html#section-9.6
		for rest := value; rest != ""; {
			end := find(rest, ',')
			r.stays &&= !strings.equal_fold(strings.trim(rest[:end] if end >= 0 else rest), "close")
			rest = rest[end + 1:] if end >= 0 else ""
		}
	case strings.equal_fold(name, "Content-Encoding"): // https://www.rfc-editor.org/rfc/rfc9110.html#section-8.4
		switch {
		case strings.equal_fold(value, "identity"):
		case head.packing == .None && (strings.equal_fold(value, "gzip") || strings.equal_fold(value, "x-gzip")):
			head.packing = .Gzip
		case head.packing == .None && strings.equal_fold(value, "br"): // https://www.rfc-editor.org/rfc/rfc7932.html#section-13
			head.packing = .Brotli
		case:
			head.packing = .Unknown
		}
	case strings.equal_fold(name, "Location"):
		if len(value) <= len(r.location) {
			head.location = string(r.location[:copy(r.location[:], value)])
		}
	}
	return ""
}

// The page as it comes in
Body :: struct {
	chunked: bool,
	to_end:  bool, // of the connection
	begun:   bool, // the first chunk was
	left:    i64, // of the chunk, or of the page
	room:    i64, // for more chunks
	ended:   bool,
	problem: string, // if it ended too early
}

// Hands the page over. Nobody hears of a problem once the job is dropped. What is packed comes later than the rest, as a
// decoder only gives what it has once that fills a chunk of its own.
// https://www.rfc-editor.org/rfc/rfc9112.html#section-6.3
body_read :: proc "contextless" (r: ^Response, head: ^Head) -> string {
	b := &g_job.body
	b^ = {chunked = head.chunked, to_end = !head.chunked && head.length < 0, room = PAGE_BYTES_MOST}
	switch {
	case head.packing == .Unknown:       return PACKED
	case b.to_end:                       b.left = PAGE_BYTES_MOST
	case !b.chunked:                     b.left = head.length
	}
	if b.left > PAGE_BYTES_MOST {
		return TOO_LARGE
	}
	first := body_next()
	trouble := ""
	if head.packing == .Brotli && len(first) > 0 {
		trouble = brotli_read(first)
		if g_job.dropped {
			return ""
		}
	} else if head.packing == .Gzip && len(first) > 0 { // some servers also say so when there is nothing
		decoder := &g_job.decoder
		inflate.decode_begin(decoder, .Gzip, first, PAGE_BYTES_MOST, body_next)
		for chunk in inflate.decode_next(decoder) {
			if !page_put(chunk) {
				return ""
			}
		}
		trouble = inflate.error_text(decoder.error)
	} else {
		for part := first; len(part) > 0 && page_put(part); part = body_next() {}
	}
	if b.problem != "" {
		return b.problem
	}
	if trouble != "" {
		text := &g_job.problem
		count := copy(text[:], "The page does not unpack: ")
		count += copy(text[count:], trouble)
		return string(text[:count])
	}
	if g_job.data_count > 0 && !g_job.dropped {
		chunk_send(.Body)
	}
	if !g_job.dropped {
		body_finish(r)
	}
	return ""
}

// Reads what may still come behind the page: the end of the chunks, or of what a decoder had no use for.
body_finish :: proc "contextless" (r: ^Response) {
	b := &g_job.body
	if !r.stays || b.to_end || r.stream != nil { // a stream just ends, and the others go on
		return
	}
	g_job.patience = SKIP_US
	defer g_job.patience = 0
	for left := SKIP_BYTES_MOST; !b.ended && left > 0; {
		left -= len(body_next())
	}
	r.read = b.ended && b.problem == ""
}

// For a page that nobody wants, as it only leads to another
body_skip :: proc "contextless" (r: ^Response, head: ^Head) {
	if g_job.request.method == .Head {
		r.read = true
	} else if r.stream != nil {
		return
	} else if head.chunked || head.length >= 0 && head.length <= SKIP_BYTES_MOST {
		g_job.body = {chunked = head.chunked, room = SKIP_BYTES_MOST, left = 0 if head.chunked else head.length}
		body_finish(r)
	}
}

// Unpacks a page and hands it over. Returns why that did not work.
brotli_read :: proc "contextless" (first: []u8) -> string {
	j := g_job
	d := &j.unpacker
	defer if j.more != nil {
		ring_free(j.more)
		j.more = nil
	}
	brotli.decode_begin(d, first, j.ring[:], PAGE_BYTES_MOST, body_next, ring_grow)
	for chunk in brotli.decode_next(d) {
		if !page_put(chunk) {
			break
		}
	}
	return brotli.error_text(d.error)
}

g_rings_bytes: int // of all jobs

// What is mapped is larger than what is asked for, as most pages want it only once then.
ring_grow :: proc "contextless" (_: rawptr, ring: []u8, bytes: int) -> []u8 {
	RING_FIRST :: 1 << 20 // our choice
	j := g_job
	if len(j.more) >= bytes {
		return j.more[:bytes]
	}
	size := max(4 * len(j.more), RING_FIRST)
	if size < bytes || g_rings_bytes + size > RINGS_BYTES_MOST {
		return nil
	}
	at := pages_new(u64(size))
	if at == nil {
		return nil
	}
	more := ([^]u8)(at)[:size]
	g_rings_bytes += size
	copy(more, ring)
	if j.more != nil {
		ring_free(j.more)
	}
	j.more = more
	return more[:bytes]
}

ring_free :: proc "contextless" (ring: []u8) {
	sys.region_unmap(raw_data(ring), u64(len(ring) / sys.PAGE_BYTES))
	g_rings_bytes -= len(ring)
}

// The next part of the page as it comes in, which stays until the next call. Empty at its end.
body_next :: proc "contextless" (_: rawptr = nil) -> []u8 {
	r, b := &g_job.response, &g_job.body
	if r.stream != nil {
		return stream_next(r)
	}
	if !b.ended && b.left == 0 {
		b.problem = body_chunk_begin(r) if b.chunked else TOO_LARGE if b.to_end else ""
		b.ended = b.problem != "" || b.left == 0
	}
	if b.ended {
		return nil
	}
	if r.at == r.count && !fill(r) {
		b.ended = true
		b.problem = ended_why(r) if b.to_end else cut_why(r)
		return nil
	}
	part := r.bytes[r.at:][:min(i64(r.count - r.at), b.left)]
	r.at += len(part)
	b.left -= i64(len(part))
	return part
}

// Sets how long the next chunk is, which is 0 behind the last one.
// https://www.rfc-editor.org/rfc/rfc9112.html#section-7.1
body_chunk_begin :: proc "contextless" (r: ^Response) -> (problem: string) {
	b := &g_job.body
	r.header_left = HEADER_BYTES_MOST
	if b.begun {
		if line, ok := line_read(r); !ok || line != "" {
			return cut_why(r)
		}
	}
	b.begun = true
	line, ok := line_read(r)
	size, digits := number_parse(line, 16)
	if !ok || digits == 0 {
		return cut_why(r)
	}
	if i64(size) > b.room {
		return TOO_LARGE
	}
	b.room -= i64(size)
	b.left = i64(size)
	for size == 0 { // trailers, up to an empty line. https://www.rfc-editor.org/rfc/rfc9112.html#section-7.1.2
		if line, ok = line_read(r); !ok || line == "" {
			r.stays &&= ok
			break
		}
	}
	return ""
}

// Passes on a part of the page. What does not fill a chunk stays in `data` for up to HOLD_US. False if nobody wants
// more, which drops the job.
page_put :: proc "contextless" (bytes: []u8) -> bool {
	j := g_job
	for rest := bytes; len(rest) > 0; {
		if j.data_count == 0 {
			j.send_by = now() + HOLD_US
		}
		n := copy(j.client.channel.data[j.data_count:], rest)
		rest = rest[n:]
		j.data_count += n
		if j.data_count == ipc.NET_DATA_BYTES && !chunk_send(.Body) {
			return false
		}
	}
	return true
}
