package browse

import "lib:ipc"
import "lib:net/cookie"
import "lib:net/url"
import "lib:strconv"
import "lib:strings"
import "lib:web/cors"
import "lib:web/dom"

/*
What the scripts of the page ask servers for, with `fetch` and XMLHttpRequest, and the files of <audio> and <video>. Each is a resource like the parts of a page,
but nothing else ever finds it, and it goes as soon as the script has the answer. `fetch` has that as soon as its head is
there, and gets the body in pieces while it reads. What no script waits for stays here until all of it has come.
[doc:services/65-browse#65] (65.34), [doc:security#3] (3.22)

- Another server than that of the page has to allow what no form could send before it is asked for, and has to say that the
  page may see the answer. Of the fields of an answer the script sees only those that the server names.
- One that is not of the same site gets no cookies and can set none, whatever the script wants.
- What a page from the internet asks for cannot be at home: `public_only`.
https://fetch.spec.whatwg.org/#http-fetch
*/

CALLS_MOST   :: dom.ASKS_MOST
CALL_WAIT_US :: u64(300_000_000) // our choice: an answer can be long in coming, as with a server that waits for news

Script_Call :: struct {
	owner:       int, // see owner_of
	serial:      u32, // 0: this place is free
	key:         Key,
	memory:      []u8, // for the fields and the body
	fields:      []u8, // what the script has set, as lines
	body:        []u8,
	method:      ipc.Http_Method,
	mode:        dom.Call_Mode,
	credentials: dom.Call_Credentials,
	redirect:    dom.Call_Redirect,
	due_us:      u64, // when the script gives it up, or 0
	is_media:    bool, // for an <audio> or a <video>,
	is_video:    bool, // and for the second
	asks:        bool, // the server is asked whether it may be sent at all,
	cleared:     bool, // and has allowed it
	moved:       bool,
	timed_out:   bool,
	told:        bool, // the script has the answer, but not all of its body
	head:        []u8, // the fields of the answer that the script may see
	head_count:  int,
	kind:        type_of(dom.Answer{}.kind),
}

@(private = "file")
g_calls: [CALLS_MOST]Script_Call

call_of :: proc "contextless" (r: ^Resource) -> ^Script_Call {
	return &g_calls[r.call - 1]
}

// -- From scripts, for dom.Hooks --

call_begin :: proc "contextless" (user_ptr: rawptr, c: ^dom.Call) -> bool {
	owner := owner_of(user_ptr)
	owner_has_site(owner) or_return
	place := 0
	for place < CALLS_MOST && g_calls[place].serial != 0 {
		place += 1
	}
	method: ipc.Http_Method
	known := false
	for name, one in ipc.http_method_names {
		if name == c.method {
			method, known = one, true
		}
	}
	page, _ := url.parse(page_address())
	to, is_fine := url.parse(c.address)
	if place == CALLS_MOST || !known || !is_fine || !is_web(c.address) {
		return false
	}
	if page.secure && !to.secure { // https://www.w3.org/TR/mixed-content/#should-block-fetch
		wrong_add("A safe page cannot ask for something over an open line")
		return false
	}
	if c.mode == .Same_Origin && !url.same_origin(page, to) {
		return false
	}
	if !call_allowed(owner, c.address, c.is_media, moved = false) {
		return false
	}
	call := Script_Call {
		owner       = owner,
		serial      = c.serial,
		method      = method,
		mode        = c.mode,
		credentials = c.credentials,
		redirect    = c.redirect,
		is_media    = c.is_media,
		is_video    = c.is_video,
		due_us      = ipc.now_us() + u64(c.timeout_ms) * 1000 if c.timeout_ms > 0 else 0,
	}
	if bytes := len(c.fields) + len(c.body); bytes > 0 {
		at := memory_try(bytes)
		if at == nil {
			return false
		}
		call.memory = at[:bytes]
		call.fields = call.memory[:copy(call.memory, c.fields)]
		call.body = call.memory[len(c.fields):]
		copy(call.body, c.body)
	}
	ok: bool
	call.key, ok = resource_new(c.address, part = true)
	if !ok {
		call_free(&call)
		return false
	}
	r := &g_resources[call.key.index]
	r.type, r.by, r.call = .Other, page_key(), u16(place + 1)
	r.mode = .Plain if c.mode == .No_Cors else .Credentials if c.credentials == .Include else .Anonymous
	g_calls[place] = call
	return true
}

call_stop :: proc "contextless" (user_ptr: rawptr, serial: u32) {
	owner := owner_of(user_ptr)
	for &call in g_calls {
		if call.serial == serial && call.owner == owner {
			call_drop(&call)
		}
	}
}

call_allowed :: proc "contextless" (owner: int, address: string, is_media, moved: bool) -> bool {
	if owner_allows(owner, {kind = .Media if is_media else .Connect, address = address, moved = moved}) {
		return true
	}
	wrong_add("The site does not allow sound or video from that address" if is_media else "The site does not allow its scripts to ask that address")
	return false
}

// -- Memory --

@(private = "file")
call_free :: proc "contextless" (call: ^Script_Call) {
	for bytes in ([2][]u8{call.memory, call.head}) {
		if len(bytes) > 0 {
			ipc.memory_free(raw_data(bytes), len(bytes))
		}
	}
	call^ = {}
}

@(private = "file")
call_drop :: proc "contextless" (call: ^Script_Call) {
	if r := resource_of(call.key); r != nil {
		r.call = 0
		resource_stop(call.key.index)
	}
	call_free(call)
}

// With the page that asked, or only those of a worker
calls_drop :: proc "contextless" (owner := -1) {
	for &call in g_calls {
		if call.serial != 0 && (owner < 0 || call.owner == owner) {
			call_drop(&call)
		}
	}
}

// -- To scripts --

// When the first one is given up, or 0
calls_due :: proc "contextless" () -> (due: u64) {
	for call in g_calls {
		if call.serial != 0 && call.due_us != 0 && (due == 0 || call.due_us < due) {
			due = call.due_us
		}
	}
	return
}

// Gives one answer, or a piece of one, to the script that waits for it, if one is there.
calls_tell :: proc "contextless" (d: ^dom.Dom, now: u64, owner: int) -> bool {
	for &call in g_calls {
		if call.serial == 0 || call.owner != owner {
			continue
		}
		r := resource_of(call.key)
		is_done := r != nil && r.state == .Done
		is_over := r == nil || is_done || r.state == .Failed
		wish := dom.answer_wish(d, call.serial) if !is_over && r.state == .Body else .Whole
		if call.told {
			if is_over {
				serial, rest := call.serial, resource_bytes(r) if is_done else nil
				call_drop(&call)
				dom.answer_more(d, serial, rest, .Done if is_done else .Failed)
				return true
			} else if wish == .More && r.count > 0 {
				piece := resource_bytes(r)
				blocks_drop(r) // so a body that never ends can go on
				dom.answer_more(d, call.serial, piece, .Open) // the script can give up the call
				return true
			}
			continue
		}
		begins := wish == .Head && call.kind <= .Cors // the others have no body for the script
		if !is_over && !begins && (call.due_us == 0 || now < call.due_us) {
			continue
		}
		answer := dom.Answer{timed_out = !is_over && !begins}
		if is_done || begins {
			answer = {
				is_there = true,
				kind     = call.kind,
				status   = int(r.status),
				address  = address_text(&r.url),
				moved    = call.moved,
				fields   = string(call.head[:call.head_count]),
				body     = resource_bytes(r) if is_done else nil,
				is_open  = begins,
			}
		}
		if begins {
			call.told = true
			dom.answered(d, call.serial, &answer) // here, too
			return true
		}
		dom.answered(d, call.serial, &answer)
		call_drop(&call)
		return true
	}
	return false
}

// -- To and from servers --

// Whether the server that is asked now has to agree to what the page sees
@(private = "file")
is_shared_with :: proc "contextless" (c: ^Connection, call: ^Script_Call, page: url.Url) -> bool {
	return call.mode != .No_Cors && (c.tainted || !url.same_origin(page, c.from))
}

// https://fetch.spec.whatwg.org/#concept-http-network-or-cache-fetch
@(private = "file")
takes_cookies :: proc "contextless" (c: ^Connection, call: ^Script_Call, page: url.Url) -> bool {
	switch call.credentials {
	case .Omit:        return false
	case .Same_Origin: return !c.tainted && url.same_origin(page, c.from)
	case .Include:     return cookie.same_site(page, c.from)
	}
	return false
}

@(private = "file")
has_field :: proc "contextless" (fields: string, name: string) -> bool {
	at := 0
	for one in cors.field_next(fields, &at) {
		if strings.equal_fold(one, name) {
			return true
		}
	}
	return false
}

@(private = "file")
fields_remove :: proc "contextless" (call: ^Script_Call, names: ..string) {
	count, at := 0, 0
	for at < len(call.fields) {
		from := at
		_, at = strings.line_at(string(call.fields), at)
		first := 0
		name, _, has := cors.field_next(string(call.fields[from:at]), &first)
		stays := true
		for one in names {
			stays &&= !has || !strings.equal_fold(name, one)
		}
		if stays {
			count += copy(call.fields[count:], call.fields[from:at])
		}
	}
	call.fields = call.fields[:count]
}

call_ask :: proc "contextless" (c: ^Connection, r: ^Resource, call: ^Script_Call) {
	page, _ := url.parse(page_address())
	shares := is_shared_with(c, call, page)
	fields := string(call.fields)
	name := ipc.http_method_names[call.method]
	call.asks = shares && !call.cleared && cors.asks_first(name, fields)
	origin: [url.BYTES_MOST]u8
	g_field_count = 0
	if call.asks || !has_field(fields, "User-Agent") {
		field_add("User-Agent: ", AGENT)
	}
	if call.asks || !has_field(fields, "Accept") {
		field_add("Accept: */*")
	}
	if call.asks || !has_field(fields, "Accept-Language") {
		field_add("Accept-Language: en-US,en;q=0.9")
	}
	if c.from.secure {
		field_add("Sec-Fetch-Site: ", "cross-site" if c.strayed || !cookie.same_site(page, c.from) else "same-site" if r.strayed || !url.same_origin(page, c.from) else "same-origin")
		field_add("Sec-Fetch-Mode: ", "no-cors" if call.mode == .No_Cors else "same-origin" if call.mode == .Same_Origin else "cors")
		field_add("Sec-Fetch-Dest: ", "video" if call.is_video else "audio" if call.is_media else "empty")
	}
	if shares || call.method != .Get && call.method != .Head { // https://fetch.spec.whatwg.org/#append-a-request-origin-header
		field_add("Origin: ", origin_of(c, page, origin[:]))
	}
	if url.same_origin(page, c.from) && !c.tainted {
		field_add("Referer: ", without_fragment(page_address()))
	}
	body: []u8
	if call.asks {
		names: [2048]u8
		text, fits := cors.names_write(fields, names[:])
		if !fits {
			failed(c, "The script sends too many fields")
			return
		}
		field_add("Access-Control-Request-Method: ", name)
		if text != "" {
			field_add("Access-Control-Request-Headers: ", text)
		}
		c.method = .Options
	} else {
		if g_field_count + len(fields) > len(g_fields) {
			failed(c, "The script sends too many fields")
			return
		}
		g_field_count += copy(g_fields[g_field_count:], fields)
		if takes_cookies(c, call, page) {
			cookies: [8192]u8
			if text := cookie.header(g_jar, c.from, .Same_Site, ipc.now_unix(), cookies[:]); text != "" {
				field_add("Cookie: ", text)
			}
		}
		c.method, body = call.method, call.body
	}
	ok: bool
	c.sent, ok = ipc.http_ask(&c.net, c.method, without_fragment(address_text(&c.address)), string(g_fields[:g_field_count]), body, u64(len(body)), public_only = r.outside)
	if !ok {
		failed(c, "That address is too long")
	}
}

// True if this connection does something else now.
call_head_take :: proc "contextless" (c: ^Connection, r: ^Resource, call: ^Script_Call, head: string, status: u32) -> bool {
	page, _ := url.parse(page_address())
	shares := is_shared_with(c, call, page)
	with := call.credentials == .Include
	origin: [url.BYTES_MOST]u8
	if shares && !cors.allows(head, origin_of(c, page, origin[:]), with) {
		return call_refuse(c, "Its server does not let this page have it")
	}
	if call.asks { // https://fetch.spec.whatwg.org/#cors-preflight-fetch
		if status < 200 || status > 299 || !cors.allows_use(head, ipc.http_method_names[call.method], string(call.fields), with) {
			return call_refuse(c, "Its server does not allow what the script sends")
		}
		call.cleared = true
		ask(c) // which ends the answer to the question
		return true
	}
	if takes_cookies(c, call, page) {
		at := 0
		for value in ipc.http_field(head, "Set-Cookie", &at) {
			cookie.take(g_jar, c.from, value, ipc.now_unix())
		}
	}
	at := 0
	switch status {
	case 301, 302, 303, 307, 308:
		if leads, there := ipc.http_field(head, "Location", &at); there {
			return call_move(c, r, call, page, leads, status)
		}
	}
	at = 0
	size, _ := ipc.http_field(head, "Content-Length", &at)
	bytes, _ := strconv.parse_u64(size)
	r.expected = int(min(bytes, 1 << 40))
	r.status, r.state = status, .Body
	call.kind = .Cors if shares else .Opaque if c.tainted || !url.same_origin(page, c.from) else .Basic
	if call.kind == .Opaque || len(head) == 0 {
		return false
	}
	memory := memory_try(2 * len(head)) // no line is written longer than that
	if memory == nil {
		return call_refuse(c, "Not enough memory")
	}
	call.head = memory[:2 * len(head)]
	at = 0
	for name, value in cors.field_next(head, &at) {
		if strings.equal_fold(name, "set-cookie") || strings.equal_fold(name, "set-cookie2") || shares && !cors.is_shown(head, name, with) {
			continue
		}
		if call.head_count + len(name) + len(value) + 4 > len(call.head) {
			break
		}
		for part in ([4]string{name, ": ", value, "\r\n"}) {
			call.head_count += copy(call.head[call.head_count:], part)
		}
	}
	return false
}

@(private = "file")
call_refuse :: proc "contextless" (c: ^Connection, why: string) -> bool {
	wrong_add(why)
	failed(c, why)
	return true
}

// https://fetch.spec.whatwg.org/#http-redirect-fetch
@(private = "file")
call_move :: proc "contextless" (c: ^Connection, r: ^Resource, call: ^Script_Call, page: url.Url, leads: string, status: u32) -> bool {
	switch call.redirect {
	case .Follow:
	case .Error: return call_refuse(c, "The server sends a script on that does not want that")
	case .Manual:
		call.kind, r.state = .Opaque_Redirect, .Done
		connection_leave(c)
		return true
	}
	next: Address
	text, fits := url.resolve(next.bytes[:], address_text(&c.address), leads)
	next.count = len(text)
	c.moves += 1
	to, good := url.parse(text)
	if !fits || !good || !is_web(text) || c.moves > MOVES_MOST || c.from.secure && !to.secure || call.mode == .Same_Origin && !url.same_origin(page, to) {
		return call_refuse(c, "What a script asked for moved to where we cannot go")
	}
	if !call_allowed(call.owner, text, call.is_media, moved = true) {
		failed(c, "The site does not allow that")
		return true
	}
	if status == 303 && call.method != .Get && call.method != .Head || status < 303 && call.method == .Post {
		call.method, call.body = .Get, nil
		fields_remove(call, "content-encoding", "content-language", "content-location", "content-type")
	}
	if !url.same_origin(c.from, to) {
		fields_remove(call, "authorization")
	}
	c.strayed ||= !cookie.same_site(c.from, to)
	c.tainted ||= !url.same_origin(c.from, to) && !url.same_origin(page, c.from)
	r.strayed ||= !url.same_origin(c.from, to)
	c.address, call.moved, call.cleared = next, true, false
	if !address_put(r, &r.url, without_fragment(text)) {
		return call_refuse(c, "There is no room for its address")
	}
	ask(c)
	return true
}
