package net

import "lib:proto"

// Fetches a page. https://www.rfc-editor.org/rfc/rfc9112.html

URL_BYTES_MOST    :: 2048 // our choice
HEADER_BYTES_MOST :: 32 * 1024 // our choice: all of a response's header
REDIRECTS_MOST    :: 5 // our choice
PAGE_BYTES_MOST   :: 1 << 30 // our choice: something that never ends does end

Url :: struct {
	secure: bool,
	host:   string,
	port:   u16,
	path:   string, // with the query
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
		g_channel.data_count = 0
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
	if len(rest) >= 7 && same(rest[:7], "http://") {
		rest = rest[7:]
	} else if len(rest) >= 8 && same(rest[:8], "https://") {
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
	url.host, url.path = rest[:end], rest[end:]
	if len(url.host) > 0 && url.host[0] == '[' { // an IPv6 address
		close := find(url.host, ']')
		if close < 0 {
			return
		}
		rest = url.host[close + 1:]
		url.host = url.host[1:close]
	} else {
		colon := find(url.host, ':')
		rest = url.host[colon:] if colon >= 0 else ""
		url.host = url.host[:colon] if colon >= 0 else url.host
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
	parts: [7]string
	scheme := "https:" if base.secure else "http:"
	colon := find(leads, ':')
	slash := find(leads, '/')
	switch {
	case colon > 0 && (slash < 0 || colon < slash):
		parts[0] = leads
	case len(leads) >= 2 && leads[:2] == "//":
		parts[0], parts[1] = scheme, leads
	case:
		start := raw_data(base.host)
		length := len(base.host)
		if find(base.host, ':') >= 0 {
			start = ([^]u8)(uintptr(start) - 1)
			length += 2
		}
		parts[0], parts[1], parts[2] = scheme, "//", string(start[:length])
		// The port stands behind the host in the same text.
		behind := 0
		for start[length:] != raw_data(base.path) && behind < 6 {
			length += 1
			behind += 1
		}
		parts[2] = string(start[:length])
		if leads != "" && leads[0] != '/' {
			directory := 0
			for c, i in transmute([]u8)base.path {
				if c == '?' {
					break
				}
				if c == '/' {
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
		digit := u64(hex_digit(text[digits]))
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
		if problem = tls_open(r.c, url.host, proto.g_start.clock.unix_start + i64(now() / SECOND)); problem != "" {
			return
		}
	}
	defer if url.secure {
		tls_close()
	}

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
		digits := [6]u8{0 = ':'}
		for i, left := 5, url.port; i > 0; i -= 1 {
			digits[i] = u8(left % 10) + '0'
			left /= 10
		}
		start := 1
		for digits[start] == '0' {
			start += 1
		}
		write(r, ":")
		write(r, string(digits[start:]))
	}
	write(r, "\r\nUser-Agent: wget\r\nAccept: */*\r\nConnection: close\r\n\r\n")

	return response_read(r)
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

BROKEN :: "The server's answer makes no sense"

response_read :: proc "contextless" (r: ^Response) -> (problem, leads: string) {
	@(static) location: [URL_BYTES_MOST]u8
	status: u64
	length := i64(-1)
	chunked := false
	for status < 200 { // 1xx only announce another. https://www.rfc-editor.org/rfc/rfc9110.html#section-15.2
		line, ok := line_read(r)
		if !ok {
			why := ended_why(r)
			return why if why != "" else BROKEN, ""
		}
		if len(line) < 12 || line[:7] != "HTTP/1." || line[8] != ' ' {
			return BROKEN, ""
		}
		digits: int
		status, digits = number_parse(line[9:12], 10)
		if digits != 3 || status < 100 {
			return BROKEN, ""
		}
		count := copy(g_problem[:], "The server says ")
		count += copy(g_problem[count:], line[9:])
		problem = string(g_problem[:count])
		for {
			line, ok = line_read(r)
			if !ok {
				return BROKEN, ""
			}
			if line == "" {
				break
			}
			colon := find(line, ':')
			if colon <= 0 {
				return BROKEN, ""
			}
			name, value := line[:colon], trim(line[colon + 1:])
			switch {
			case same(name, "Content-Length"):
				number, read := number_parse(value, 10)
				if read == 0 || read != len(value) || (length >= 0 && length != i64(number)) {
					return BROKEN, ""
				}
				length = i64(number)
			case same(name, "Transfer-Encoding"):
				if !same(value, "chunked") {
					return "The server packs the page in a way we do not know", ""
				}
				chunked = true
			case same(name, "Location"):
				if len(value) <= len(location) {
					leads = string(location[:copy(location[:], value)])
				}
			}
		}
	}
	switch status {
	case 301, 302, 303, 307, 308:
		return problem if leads == "" else "", leads
	case 200 ..= 299:
	case:
		return problem, ""
	}

	// https://www.rfc-editor.org/rfc/rfc9112.html#section-6.3
	g_channel.data_count = 0
	left := i64(PAGE_BYTES_MOST)
	switch {
	case chunked: // https://www.rfc-editor.org/rfc/rfc9112.html#section-7.1
		for {
			r.header_left = HEADER_BYTES_MOST
			line, ok := line_read(r)
			size, digits := number_parse(line, 16)
			if !ok || digits == 0 {
				return cut_why(r), ""
			}
			if size == 0 {
				break
			}
			if i64(size) > left {
				return "The page is too large", ""
			}
			left -= i64(size)
			done, whole := body_pass(r, i64(size))
			if done {
				return "", ""
			}
			line, ok = line_read(r)
			if !whole || !ok || line != "" {
				return cut_why(r), ""
			}
		}
	case length > left:
		return "The page is too large", ""
	case length >= 0:
		if done, whole := body_pass(r, length); !done && !whole {
			return cut_why(r), ""
		} else if done {
			return "", ""
		}
	case:
		if done, whole := body_pass(r, left); done {
			return "", ""
		} else if whole {
			return "The page is too large", ""
		}
		if why := ended_why(r); why != "" {
			return why, ""
		}
	}
	if g_channel.data_count > 0 {
		chunk_send(.Body)
	}
	return "", ""
}

// Passes on so many bytes; what does not fill a chunk stays in `data`. `done` if nobody wants more,
// `whole` if all of them came.
body_pass :: proc "contextless" (r: ^Response, bytes: i64) -> (done, whole: bool) {
	left := bytes
	for left > 0 {
		if r.at == r.count && !fill(r) {
			return false, false
		}
		n := copy(g_channel.data[g_channel.data_count:], r.bytes[r.at:][:min(i64(r.count - r.at), left)])
		r.at += n
		left -= i64(n)
		g_channel.data_count += u32(n)
		if int(g_channel.data_count) == len(g_channel.data) {
			if !chunk_send(.Body) {
				return true, false
			}
			g_channel.data_count = 0
		}
	}
	return false, true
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
