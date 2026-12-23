package net

import "lib:fmt"
import "lib:inflate"
import "lib:ipc"

// Fetches a page. https://www.rfc-editor.org/rfc/rfc9112.html

URL_BYTES_MOST    :: 2048 // our choice
HEADER_BYTES_MOST :: 32 * 1024 // our choice: all of a response's header
REDIRECTS_MOST    :: 5 // our choice
PAGE_BYTES_MOST   :: 1 << 30 // our choice: something that never ends does end
#assert(inflate.UNPACKED_BYTES_MOST == PAGE_BYTES_MOST) // packing does not get anybody past it

Url :: struct {
	secure:    bool,
	authority: string, // host and port as they were written
	host:      string, // without the brackets of an IPv6 address
	port:      u16,
	path:      string, // with the query
}

Response :: struct {
	c:           ^Connection,
	secure:      bool,
	at, count:   int,
	header_left: int,
	bytes:       [16 * 1024]u8,
}

g_url:    [2][URL_BYTES_MOST]u8 // the one in use, and room for where it leads
g_response: Response
g_problem: [128]u8
g_decoder: inflate.Decoder // of the page

get :: proc "contextless" (text: string) -> string {
	if len(text) > URL_BYTES_MOST {
		return "The URL is too long"
	}
	which := 0
	count := copy(g_url[0][:], text)
	for _ in 0 ..= REDIRECTS_MOST {
		url, ok := url_parse(string(g_url[which][:count]))
		if !ok {
			return "That is not a URL"
		}
		problem, leads := fetch(url)
		if problem != "" || leads == "" {
			return problem
		}
		count = url_join(&g_url[which ~ 1], url, leads)
		which ~= 1
		if count == 0 {
			return "The page moved to a URL that is too long"
		}
		put("Moved to ")
		put(string(g_url[which][:count]))
		if !chunk_send(.Note) {
			return ""
		}
	}
	return "The page keeps moving"
}

// https://www.rfc-editor.org/rfc/rfc3986.html#section-3. Without a scheme it is http.
url_parse :: proc "contextless" (text: string) -> (url: Url, ok: bool) {
	rest := text
	url.port = 80
	if len(rest) >= 7 && fmt.equal_fold(rest[:7], "http://") {
		rest = rest[7:]
	} else if len(rest) >= 8 && fmt.equal_fold(rest[:8], "https://") {
		rest = rest[8:]
		url.secure, url.port = true, 443
	}
	for c, i in transmute([]u8)rest {
		if c <= ' ' || c > '~' {
			return
		}
		if c == '#' {
			rest = rest[:i]
			break
		}
	}
	end := 0
	for end < len(rest) && rest[end] != '/' && rest[end] != '?' {
		end += 1
	}
	url.authority, url.path = rest[:end], rest[end:]
	url.host = url.authority
	if len(url.host) > 0 && url.host[0] == '[' { // an IPv6 address
		close := find(url.host, ']')
		if close < 0 {
			return
		}
		rest = url.authority[close + 1:]
		url.host = url.authority[1:close]
	} else {
		colon := find(url.host, ':')
		rest = ""
		if colon >= 0 {
			rest = url.authority[colon:]
			url.host = url.authority[:colon]
		}
	}
	if len(rest) > 1 {
		port, digits := number_parse(rest[1:], 10)
		if rest[0] != ':' || digits != len(rest) - 1 || port == 0 || port > 65535 {
			return
		}
		url.port = u16(port)
	} else if rest != "" && rest != ":" {
		return
	}
	return url, url.host != ""
}

// Where a Location leads, https://www.rfc-editor.org/rfc/rfc3986.html#section-5.2, without tidying up
// dots, which servers do too. Returns its length, or 0 if it does not fit.
url_join :: proc "contextless" (into: ^[URL_BYTES_MOST]u8, base: Url, leads: string) -> int {
	parts: [5]string
	scheme := "https:" if base.secure else "http:"
	end := 0 // of the scheme, if there is one
	for end < len(leads) && find(":/?#", leads[end]) < 0 {
		end += 1
	}
	switch {
	case end > 0 && end < len(leads) && leads[end] == ':':
		parts[0] = leads
	case len(leads) >= 2 && leads[:2] == "//":
		parts[0], parts[1] = scheme, leads
	case:
		parts[0], parts[1], parts[2] = scheme, "//", base.authority
		if leads != "" && leads[0] != '/' {
			directory := 0
			for c, i in transmute([]u8)base.path {
				if c == '?' {
					break
				}
				if c == '/' || leads[0] == '?' { // a query alone keeps the whole path
					directory = i + 1
				}
			}
			parts[3] = base.path[:directory] if directory > 0 else "/"
		}
		parts[4] = leads
	}
	count := 0
	for part in parts {
		if count + len(part) > len(into) {
			return 0
		}
		count += copy(into[count:], part)
	}
	return count
}

number_parse :: proc "contextless" (text: string, base: u64) -> (value: u64, digits: int) {
	for digits < len(text) {
		digit := u64(fmt.hex_digit(text[digits]))
		if digit >= base || value > 1 << 58 {
			break
		}
		value = value * base + digit
		digits += 1
	}
	return
}

// Gets one page and hands it over, or says where it moved.
fetch :: proc "contextless" (url: Url) -> (problem, leads: string) {
	to: [2]Address
	if problem = host_find(url.host, &to); problem != "" {
		return
	}
	r := &g_response
	r.at, r.count, r.header_left = 0, 0, HEADER_BYTES_MOST
	r.secure = url.secure
	for address in to {
		if address != {} {
			r.c, problem = tcp_connect(address, url.port)
			if problem == "" {
				break
			}
		}
	}
	if problem != "" {
		return
	}
	defer tcp_close(r.c)
	if url.secure {
		if problem = tls_open(r.c, url.host, ipc.now_unix()); problem != "" {
			return
		}
	}
	defer if url.secure {
		tls_close()
	}

	request_send(r, url)
	return response_read(r)
}

request_send :: proc "contextless" (r: ^Response, url: Url) {
	// https://www.rfc-editor.org/rfc/rfc9110.html#section-7.2: the host with its port, unless that is the usual one
	bracket := find(url.host, ':') >= 0
	request := [?]string {
		"GET ", "/" if url.path == "" || url.path[0] != '/' else "", url.path, " HTTP/1.1\r\nHost: ",
		"[" if bracket else "", url.host, "]" if bracket else "",
	}
	for part in request {
		write(r, part)
	}
	if url.port != (443 if url.secure else 80) {
		port: [8]u8
		write(r, fmt.bprintf(port[:], ":%i", url.port))
	}
	write(r, "\r\nUser-Agent: wget\r\nAccept: */*\r\nAccept-Encoding: gzip\r\nConnection: close\r\n\r\n")
}

write :: proc "contextless" (r: ^Response, text: string) {
	// A broken connection shows when we read.
	if r.secure {
		tls_write(transmute([]u8)text)
	} else {
		tcp_write(r.c, transmute([]u8)text)
	}
}

// Why there was nothing more to read; empty if the server was done.
ended_why :: proc "contextless" (r: ^Response) -> string {
	return g_tls.problem if r.secure else r.c.problem
}

// False at the end of what the server sends.
fill :: proc "contextless" (r: ^Response) -> bool {
	r.at = 0
	r.count = tls_read(r.bytes[:]) if r.secure else tcp_read(r.c, r.bytes[:])
	return r.count > 0
}

// A line without its end. It stays until the next one is read.
line_read :: proc "contextless" (r: ^Response) -> (line: string, ok: bool) {
	@(static) bytes: [8 * 1024]u8
	count := 0
	for {
		if r.at == r.count && !fill(r) {
			return
		}
		c := r.bytes[r.at]
		r.at += 1
		r.header_left -= 1
		if c == '\n' {
			break
		}
		if count == len(bytes) || r.header_left < 0 {
			return
		}
		bytes[count] = c
		count += 1
	}
	if count > 0 && bytes[count - 1] == '\r' {
		count -= 1
	}
	return string(bytes[:count]), true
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
	packing:  enum u8 {None, Gzip, Unknown}, // of the page itself
}

response_read :: proc "contextless" (r: ^Response) -> (problem, leads: string) {
	head: Head
	head, problem = head_read(r)
	if problem != "" {
		return
	}
	switch head.status {
	case 200 ..= 299:
		return body_read(r, &head), ""
	case 301, 302, 303, 307, 308:
		if head.location != "" {
			return "", head.location
		}
	}
	return head.reason, ""
}

head_read :: proc "contextless" (r: ^Response) -> (head: Head, problem: string) {
	head.length = -1
	for head.status < 200 { // 1xx only announce another. https://www.rfc-editor.org/rfc/rfc9110.html#section-15.2
		line, ok := line_read(r)
		if !ok {
			why := ended_why(r)
			return head, why if why != "" else BROKEN
		}
		if len(line) < 12 || line[:7] != "HTTP/1." || line[8] != ' ' {
			return head, BROKEN
		}
		digits: int
		head.status, digits = number_parse(line[9:12], 10)
		if digits != 3 || head.status < 100 {
			return head, BROKEN
		}
		count := copy(g_problem[:], "The server says ")
		count += copy(g_problem[count:], line[9:])
		head.reason = string(g_problem[:count])
		for {
			line, ok = line_read(r)
			if !ok {
				return head, BROKEN
			}
			if line == "" {
				break
			}
			problem = field_in(&head, line)
			if problem != "" {
				return
			}
		}
	}
	return
}

// Takes what we need from one line of the header.
field_in :: proc "contextless" (head: ^Head, line: string) -> (problem: string) {
	@(static) location: [URL_BYTES_MOST]u8
	colon := find(line, ':')
	if colon <= 0 {
		return BROKEN
	}
	name, value := line[:colon], trim(line[colon + 1:])
	switch {
	case fmt.equal_fold(name, "Content-Length"):
		number, digits := number_parse(value, 10)
		if digits == 0 || digits != len(value) || (head.length >= 0 && head.length != i64(number)) {
			return BROKEN
		}
		head.length = i64(number)
	case fmt.equal_fold(name, "Transfer-Encoding"):
		if !fmt.equal_fold(value, "chunked") {
			return PACKED
		}
		head.chunked = true
	case fmt.equal_fold(name, "Content-Encoding"): // https://www.rfc-editor.org/rfc/rfc9110.html#section-8.4
		switch {
		case fmt.equal_fold(value, "identity"):
		case head.packing == .None && (fmt.equal_fold(value, "gzip") || fmt.equal_fold(value, "x-gzip")):
			head.packing = .Gzip
		case:
			head.packing = .Unknown
		}
	case fmt.equal_fold(name, "Location"):
		if len(value) <= len(location) {
			head.location = string(location[:copy(location[:], value)])
		}
	}
	return ""
}

// The page as it comes in
g_body: struct {
	chunked: bool,
	to_end:  bool, // of the connection
	begun:   bool, // the first chunk was
	left:    i64, // of the chunk, or of the page
	room:    i64, // for more chunks
	ended:   bool,
	problem: string, // if it ended too early
}

// Hands the page over. Nobody hears of a problem once g_dropped is set.
// https://www.rfc-editor.org/rfc/rfc9112.html#section-6.3
body_read :: proc "contextless" (r: ^Response, head: ^Head) -> string {
	b := &g_body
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
	trouble := inflate.Error.None
	if head.packing == .Gzip && len(first) > 0 { // some servers also say so when there is nothing
		inflate.decode_begin(&g_decoder, .Gzip, first, PAGE_BYTES_MOST, body_next)
		for chunk in inflate.decode_next(&g_decoder) {
			if !page_put(chunk) {
				return ""
			}
		}
		trouble = g_decoder.error
	} else {
		for part := first; len(part) > 0 && page_put(part); part = body_next() {}
	}
	if b.problem != "" {
		return b.problem
	}
	if trouble != .None {
		count := copy(g_problem[:], "The page does not unpack: ")
		count += copy(g_problem[count:], inflate.error_text(trouble))
		return string(g_problem[:count])
	}
	if g_data_count > 0 {
		chunk_send(.Body)
	}
	return ""
}

// The next part of the page as it comes in, which stays until the next call. Empty at its end.
body_next :: proc "contextless" (_: rawptr = nil) -> []u8 {
	r, b := &g_response, &g_body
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
	b := &g_body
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
	return ""
}

// Passes on a part of the page. What does not fill a chunk stays in `data`. False if nobody wants more,
// which sets g_dropped.
page_put :: proc "contextless" (bytes: []u8) -> bool {
	for rest := bytes; len(rest) > 0; {
		n := copy(g_client.channel.data[g_data_count:], rest)
		rest = rest[n:]
		g_data_count += n
		if g_data_count == ipc.NET_DATA_BYTES && !chunk_send(.Body) {
			return false
		}
	}
	return true
}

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
