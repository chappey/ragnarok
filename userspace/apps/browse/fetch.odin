package browse

import "base:intrinsics"
import "lib:fmt"
import "lib:ipc"
import "lib:net/cookie"
import "lib:net/url"
import "lib:strconv"
import "lib:strings"
import "lib:ui/app"
import "lib:web/cors"
import "lib:web/viewer"

/*
Asking servers, several at once. The network service speaks HTTP; what a browser adds to that is here: cookies, where a
page came from, and following a page that moved, as a cookie can come with that.
*/

CONNECTIONS_MOST :: ipc.NETS_MOST - LINES_MOST
MOVES_MOST       :: 10 // our choice
WAIT_US          :: u64(60_000_000) // our choice: for one part of an answer
POST_BYTES       :: 256 * 1024 // our choice: what a form can send without its files
// Our choice. Sites read the words after our name in this order, and send what does not know them to an old page or to none.
// They know few systems, too, so this names one that they do. The number of Chrome ages: raise it now and then. Services 65.33
AGENT            :: "Mozilla/5.0 (X11; Linux x86_64) Ragnarok/1.0 AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Safari/537.36"

Connection :: struct {
	net:      ipc.Net,
	key:      Key,
	busy:     bool,
	leaving:  bool, // what it did is not wanted any more, and the service has yet to hear of it
	method:   ipc.Http_Method,
	moves:    int,
	sent:     int, // of the body
	since_us: u64,
	from:     url.Url, // what was asked, in `address`
	address:  Address,
	saves:    bool,
	strayed:  bool, // another site was on the way
	tainted:  bool, // one that is not of the page has sent it on to yet another one
}

g_connections: [CONNECTIONS_MOST]Connection
g_connection_count: int
g_post: []u8 // what the last form sent
g_post_count: int
g_post_key: Key // who it is for
g_post_type: [128]u8 // of that. https://www.rfc-editor.org/rfc/rfc9110.html#section-8.3
g_post_type_count: int
@(private = "file")
g_post_own: []u8 // for forms without files
g_fields: [ipc.NET_HEAD_BYTES_MOST]u8
g_field_count: int
g_jar: ^cookie.Jar

connections_open :: proc "contextless" () {
	g_post_own = ipc.memory_new(POST_BYTES)[:POST_BYTES]
	g_post = g_post_own
	g_jar = (^cookie.Jar)(ipc.memory_new(size_of(cookie.Jar)))
	if app.g_net == nil {
		return
	}
	g_connections[0].net = {channel = app.g_net, peer = app.g_net_peer}
	g_connection_count = 1
	for g_connection_count < CONNECTIONS_MOST {
		app.g_net = nil
		if ipc.request(.Net) != .None {
			break
		}
		for app.g_net == nil { // it is on its way
			app.messages_read()
			if app.g_net == nil {
				ipc.wake_wait()
			}
		}
		g_connections[g_connection_count].net = {channel = app.g_net, peer = app.g_net_peer}
		g_connection_count += 1
	}
}

// Whether the last form is not at its server yet.
post_waits :: proc "contextless" () -> bool {
	r := resource_of(g_post_key)
	return r != nil && (r.state == .Waiting || r.state == .Asking)
}

// Memory for what a form sends, with that many bytes of files. False if that is more than there is.
post_begin :: proc "contextless" (file_bytes: int) -> bool {
	post_drop()
	if file_bytes == 0 {
		return true
	}
	bytes := file_bytes + POST_BYTES
	if bytes > g_unpack_most / 2 {
		return false
	}
	moving_drop_all()
	at := memory_try(bytes)
	if at == nil {
		return false
	}
	g_post = at[:bytes]
	g_held_bytes += bytes
	return true
}

post_drop :: proc "contextless" () {
	g_post_count, g_post_key = 0, {}
	if raw_data(g_post) != raw_data(g_post_own) {
		g_held_bytes -= len(g_post)
		ipc.memory_free(raw_data(g_post), len(g_post))
		g_post = g_post_own
	}
}

// How many are asked for or on their way.
loading_count :: proc "contextless" () -> (count: int) {
	for i in 1 ..< RESOURCES_MOST {
		if s := g_resources[i].state; s == .Waiting || s == .Asking || s == .Body {
			count += 1
		}
	}
	return
}

// Takes what came, and asks for what waits. True if something is there that was not before. `only_parts`: pages wait.
fetch_step :: proc "contextless" (now: u64, only_parts := false) -> (news: bool) {
	if g_post_key != {} && !post_waits() {
		post_drop()
	}
	for &c in g_connections[:g_connection_count] {
		if c.leaving {
			if intrinsics.atomic_load(&c.net.channel.turn) != .Requested {
				c.leaving, c.busy = false, false
			}
			continue
		}
		if !c.busy {
			continue
		}
		if resource_of(c.key) == nil {
			connection_leave(&c)
			continue
		}
		if only_parts && !g_resources[c.key.index].part {
			continue
		}
		for _ in 0 ..< 4 { // and then others get a turn
			if !c.busy || c.leaving || !ipc.net_answered(&c.net) {
				break
			}
			c.since_us = now
			news |= answer_take(&c)
		}
		if c.busy && !c.leaving && now > c.since_us + (CALL_WAIT_US if g_resources[c.key.index].call != 0 else WAIT_US) {
			failed(&c, "The server does not answer")
			news = true
		}
	}
	for &c in g_connections[:g_connection_count] {
		if c.busy {
			continue
		}
		next := waiting_next(only_parts)
		if next == 0 {
			break
		}
		r := &g_resources[next]
		r.state = .Asking
		c.key, c.busy, c.moves, c.sent, c.saves, c.strayed, c.tainted = {next, r.serial}, true, 0, 0, false, false, false
		c.method = call_of(r).method if r.call != 0 else .Post if r.post else .Get
		c.since_us = now
		address_set(&c.address, address_text(&r.url))
		ask(&c)
	}
	if g_connection_count == 0 {
		for next := waiting_next(only_parts); next != 0; next = waiting_next(only_parts) {
			resource_fail(&g_resources[next], "This window has no network")
			arrived(next)
			news = true
		}
	}
	return
}

// The next one to ask for, or 0: pages first, and then in the order they were asked for.
waiting_next :: proc "contextless" (only_parts: bool) -> (best: int) {
	for i in 1 ..< RESOURCES_MOST {
		r := &g_resources[i]
		if r.state != .Waiting || only_parts && !r.part {
			continue
		}
		if best == 0 || r.part != g_resources[best].part && !r.part || r.part == g_resources[best].part && r.serial < g_resources[best].serial {
			best = i
		}
	}
	return
}

connection_leave :: proc "contextless" (c: ^Connection) {
	if c.saves {
		save_end("It was stopped")
		c.saves = false
	}
	ipc.net_ask(&c.net, .Cancel)
	c.leaving = true
}

// Gives up what is not there yet.
resource_stop :: proc "contextless" (index: int) {
	for &c in g_connections[:g_connection_count] {
		if c.busy && !c.leaving && c.key.index == index {
			connection_leave(&c)
		}
	}
	resource_drop(index)
}

failed :: proc "contextless" (c: ^Connection, why: string) {
	if c.saves {
		save_end(why)
		c.saves = false
	}
	if r := resource_of(c.key); r != nil {
		resource_fail(r, why)
		arrived(c.key.index)
	}
	connection_leave(c)
}

field_add :: proc "contextless" (parts: ..string) {
	count := 0
	for part in parts {
		count += len(part)
	}
	if g_field_count + count + 2 > len(g_fields) {
		return
	}
	for part in parts {
		g_field_count += copy(g_fields[g_field_count:], part)
	}
	g_field_count += copy(g_fields[g_field_count:], "\r\n")
}

ask :: proc "contextless" (c: ^Connection) {
	r := resource_of(c.key)
	address := address_text(&c.address)
	ok: bool
	c.from, ok = url.parse(address)
	if !ok {
		failed(c, "Invalid URL")
		return
	}
	if r.call != 0 {
		call_ask(c, r, call_of(r))
		return
	}
	page, _ := url.parse(page_address())
	came_from := page_address() if r.part else tab_referer(c.key)
	source, has_source := url.parse(came_from)
	g_field_count = 0
	field_add("User-Agent: ", AGENT)
	field_add("Accept: ", "text/html,application/xhtml+xml,application/atom+xml,application/rss+xml,*/*;q=0.8" if !r.part || r.framed else "text/css,*/*;q=0.1" if r.type == .Css else "*/*" if r.type == .Script else "font/woff2,font/ttf,*/*;q=0.1" if r.type == .Font else "image/webp,image/svg+xml,image/png,image/jpeg,image/gif,*/*;q=0.1")
	field_add("Accept-Language: en-US,en;q=0.9") // as `navigator.languages` has it
	if c.from.secure {
		fetch_told(c, r, page, source, has_source)
	}
	// Who asked is told to the same server only. https://www.rfc-editor.org/rfc/rfc9110.html#section-10.1.3
	if has_source && url.same_origin(source, c.from) {
		field_add("Referer: ", without_fragment(came_from))
	}
	if c.method == .Post {
		field_add("Content-Type: ", string(g_post_type[:g_post_type_count]))
		if c.strayed || !has_source { // https://fetch.spec.whatwg.org/#origin-header
			field_add("Origin: null")
		} else {
			field_add("Origin: ", "https://" if source.secure else "http://", source.authority)
		}
	}
	shares := r.mode != .Plain && (c.tainted || !url.same_origin(page, c.from))
	if shares { // https://fetch.spec.whatwg.org/#append-a-request-origin-header
		origin: [url.BYTES_MOST]u8
		field_add("Origin: ", origin_of(c, page, origin[:]))
	}
	if !r.part || cookie.same_site(page, c.from) && (!shares || r.mode == .Credentials) { // what other sites put into a page gets none
		asked := cookie.Asked.Same_Site
		if !r.part && c.method == .Post && (c.strayed || !has_source || !cookie.same_site(source, c.from)) { // only a page sends forms
			asked = .Other
		} else if !r.part && has_source && !cookie.same_site(source, c.from) {
			asked = .Link
		}
		cookies: [8192]u8
		if text := cookie.header(g_jar, c.from, asked, ipc.now_unix(), cookies[:]); text != "" {
			field_add("Cookie: ", text)
		}
	}
	body := g_post[:g_post_count] if c.method == .Post && g_post_key == c.key else nil
	if c.method == .Post && g_post_key != c.key {
		failed(c, "What the form sent is not there any more")
		return
	}
	c.sent, ok = ipc.http_ask(&c.net, c.method, without_fragment(address), string(g_fields[:g_field_count]), body, u64(len(body)), public_only = r.outside)
	if !ok {
		failed(c, "That address is too long")
	}
}

// Tells a server who asks and what for, so that it can refuse what no page of its own would ask. https://www.w3.org/TR/fetch-metadata/
@(private = "file")
fetch_told :: proc "contextless" (c: ^Connection, r: ^Resource, page, source: url.Url, has_source: bool) {
	from := page if r.part else source
	site := "cross-site"
	switch {
	case !r.part && !has_source: site = "none" // the user typed it, or has it as a bookmark
	case c.strayed || !cookie.same_site(from, c.from):
	case r.strayed || !url.same_origin(from, c.from): site = "same-site"
	case: site = "same-origin"
	}
	field_add("Sec-Fetch-Site: ", site)
	field_add("Sec-Fetch-Mode: ", "navigate" if !r.part || r.framed else "same-origin" if r.worker else "cors" if r.mode != .Plain || r.type == .Font else "no-cors")
	field_add("Sec-Fetch-Dest: ", "document" if !r.part else "iframe" if r.framed else "worker" if r.worker else "style" if r.type == .Css else "script" if r.type == .Script else "font" if r.type == .Font else "image")
}

// Whether the page on show came from home. One from the internet must not reach what is there through its parts, and
// nobody knows who wrote one from the disk. Security 3.34
is_near :: proc "contextless" () -> bool {
	e := entry()
	r := resource_of(e.key) if e != nil else nil
	return r != nil && r.near
}

// https://fetch.spec.whatwg.org/#byte-serializing-a-request-origin
origin_of :: proc "contextless" (c: ^Connection, page: url.Url, into: []u8) -> string {
	return "null" if c.tainted else fmt.bprintf(into, "%s%s", "https://" if page.secure else "http://", page.authority)
}

@(private = "file")
answer_take :: proc "contextless" (c: ^Connection) -> (news: bool) {
	r := resource_of(c.key)
	data := ipc.net_data(&c.net)
	#partial switch c.net.channel.response {
	case .Head:
		if head_take(c, r, string(data), c.net.channel.status) {
			return true
		}
	case .Body:
		if c.saves {
			if !save_put(data) {
				failed(c, "It cannot be saved")
				return true
			}
			news = true
		} else if !r.part && r.type == .Html && r.count + len(data) > ONE_BYTES { // what is there is better than nothing
			r.short = true
			_ = resource_add(r, data[:ONE_BYTES - r.count])
			r.state = .Done
			arrived(c.key.index)
			connection_leave(c)
			return true
		} else if !resource_add(r, data) {
			index := c.key.index
			failed(c, "That is more than fits here")
			if part := &g_resources[index]; part.part && was_let_go(address_text(&part.asked)) { // it may come again
				resource_drop(index)
			}
			return true
		}
	case .Want:
		body := call_of(r).body if r.call != 0 else g_post[:g_post_count] if g_post_key == c.key else nil
		count := copy(c.net.channel.data[:], body[min(c.sent, len(body)):])
		c.net.channel.data_count = u32(count)
		c.sent += count
	case .End:
		c.busy = false
		if c.saves {
			c.saves = false
			save_end("")
			resource_drop(c.key.index)
		} else {
			r.state = .Done
			arrived(c.key.index)
		}
		return true
	case .Failed:
		c.busy = false
		text: [96]u8
		count := copy(text[:], data)
		if c.saves {
			c.saves = false
			save_end(string(text[:count]))
		}
		resource_fail(r, string(text[:count]))
		arrived(c.key.index)
		return true
	}
	ipc.net_ask(&c.net, .More)
	return
}

// True if this connection does something else now.
@(private = "file")
head_take :: proc "contextless" (c: ^Connection, r: ^Resource, head: string, status: u32) -> bool {
	if r.call != 0 {
		return call_head_take(c, r, call_of(r), head, status)
	}
	page, _ := url.parse(page_address())
	shares := r.mode != .Plain && (c.tainted || !url.same_origin(page, c.from))
	origin: [url.BYTES_MOST]u8
	if shares && !cors.allows(head, origin_of(c, page, origin[:]), r.mode == .Credentials) {
		failed(c, "Its server does not let this page have it")
		return true
	}
	if !r.part || cookie.same_site(page, c.from) && (!shares || r.mode == .Credentials) {
		at := 0
		for value in ipc.http_field(head, "Set-Cookie", &at) {
			cookie.take(g_jar, c.from, value, ipc.now_unix())
		}
	}
	at := 0
	switch status { // https://www.rfc-editor.org/rfc/rfc9110.html#section-15.4
	case 301, 302, 303, 307, 308:
		leads, there := ipc.http_field(head, "Location", &at)
		if !there {
			break
		}
		next: Address
		text, fits := url.resolve(next.bytes[:], address_text(&c.address), leads)
		next.count = len(text)
		c.moves += 1
		to, good := url.parse(text)
		if !fits || !good || !is_web(text) || c.moves > MOVES_MOST || r.part && c.from.secure && !to.secure || r.framed && !url.same_origin(page, to) || r.part && (r.type == .Script || r.framed) && !scripts_may_move(c.key, text) {
			failed(c, "The page keeps moving" if c.moves > MOVES_MOST else "The page moved to where we cannot go")
			return true
		}
		if status == 303 || status < 303 && c.method == .Post {
			c.method = .Get
			r.post = false // the answer has an address of its own
		}
		c.strayed ||= !cookie.same_site(c.from, to)
		c.tainted ||= !url.same_origin(c.from, to) && !url.same_origin(page, c.from)
		r.strayed ||= !url.same_origin(c.from, to)
		c.address = next
		if !address_put(r, &r.url, without_fragment(text)) {
			failed(c, "There is no room for its address")
			return true
		}
		ask(c) // which ends the answer to the last one
		return true
	}
	at = 0
	value, _ := ipc.http_field(head, "Content-Type", &at)
	r.type, r.charset = viewer.type_read(value)
	at = 0
	size, _ := ipc.http_field(head, "Content-Length", &at)
	bytes, _ := strconv.parse_u64(size)
	r.expected = int(min(bytes, 1 << 40))
	r.status, r.near = status, bool(c.net.channel.near)
	r.state = .Body
	at = 0
	exact, _ := ipc.http_field(head, "X-Content-Type-Options", &at)
	r.exact = strings.starts_fold(exact, "nosniff")
	if !r.part || r.worker {
		policy_take(r, head)
	}
	if r.part {
		if status != 200 {
			failed(c, "Not there")
			return true
		}
		if r.framed && !may_be_framed(head) {
			failed(c, "Its server does not let us show it in a frame")
			return true
		}
		return false
	}
	at = 0
	how, _ := ipc.http_field(head, "Content-Disposition", &at) // https://www.rfc-editor.org/rfc/rfc6266.html#section-4.2
	if strings.starts_fold(how, "attachment") || r.type == .Other && status == 200 {
		if why := save_begin(c.key, how, address_text(&r.url), r.expected); why != "" {
			failed(c, why)
			return true
		}
		c.saves = true
	}
	return false
}

/*
Whether a page may be in a frame of its own site. One with a policy may not, whatever that says, as it would count for its
scripts, and we only have that of the page around it.
https://html.spec.whatwg.org/multipage/document-lifecycle.html#the-x-frame-options-header
*/
@(private = "file")
may_be_framed :: proc "contextless" (head: string) -> bool {
	at := 0
	if _, has := ipc.http_field(head, "Content-Security-Policy", &at); has {
		return false
	}
	at = 0
	for value in ipc.http_field(head, "X-Frame-Options", &at) {
		if !strings.equal_fold(value, "SAMEORIGIN") {
			return false
		}
	}
	at = 0
	how, _ := ipc.http_field(head, "Content-Disposition", &at)
	return !strings.starts_fold(how, "attachment")
}

is_web :: proc "contextless" (address: string) -> bool {
	return strings.starts_fold(address, "http://") || strings.starts_fold(address, "https://")
}
