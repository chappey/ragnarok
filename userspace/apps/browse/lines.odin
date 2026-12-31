package browse

import "base:intrinsics"
import "lib:ipc"
import "lib:net/cookie"
import "lib:net/url"
import "lib:ui/app"
import "lib:web/dom"

/*
The WebSockets of the page on show. The network service has the protocol ([doc:services/04-net#4] (4.28)), and
lib:web/dom what a script sees of it. A line is one connection to that service: it is asked for with the first WebSocket
that needs it, and then stays, as the next page can use it again.
https://websockets.spec.whatwg.org/#concept-websocket-establish
*/

LINES_MOST         :: 4 // our choice: WebSockets at once, for one window
MESSAGE_BYTES_MOST :: 16 << 20 // our choice: of one that comes, and of all that wait to be sent
@(private = "file")
ROOM_BYTES         :: 64 << 10 // our choice: what a line has at first, each way
@(private = "file")
CODE_LEFT          :: 1001 // https://www.rfc-editor.org/rfc/rfc6455.html#section-7.4.1
@(private = "file")
CODE_LOST          :: 1006

@(private = "file")
Doing :: enum u8 {Nothing, Open, Send, Receive, Close, Cancel}

// Before each message that waits
@(private = "file")
Waiting :: struct {
	bytes:   u32,
	is_text: b32,
}

@(private = "file")
Line :: struct {
	net:        ipc.Net,
	owner:      int, // see owner_of
	serial:     u32, // of the script, or 0 if nobody has it
	doing:      Doing, // what the service was asked and has not answered
	begins:     bool, // it is still to be asked for
	is_open:    bool,
	leaving:    bool, // the page is gone, so only the end is still awaited
	closing:    bool, // the script wants it to end,
	close_sent: bool, // and the service knows
	code:       u16, // with this one, and
	reason:     [123]u8, // this
	reason_count: int,
	dry, stuffed: bool, // there was nothing to receive, or no room to send,
	dry_news, stuffed_news: u32, // when `news` was that
	address:    Address, // with http or https
	protocols:  Address,
	outside:    bool,
	out:        []u8, // each a Waiting and then its bytes
	out_from, out_count: int, // what of it is still to be sent
	out_asked:  int, // bytes that the service was asked to take
	sent:       int, // that the script was not told of
	came:       []u8,
	came_count: int,
	came_is_text: bool,
	is_whole:   bool, // what came is a message
	news:       enum u8 {None, Opened, Closed}, // to be told, besides messages
	end:        dom.Socket_News,
	end_text:   [128]u8, // the reason, or the protocol that the server chose
	end_count:  int,
}

@(private = "file")
g_lines: [LINES_MOST]Line

@(private = "file")
line_of :: proc "contextless" (user_ptr: rawptr, serial: u32) -> ^Line {
	owner := owner_of(user_ptr)
	for &l in g_lines {
		if serial != 0 && l.serial == serial && l.owner == owner {
			return &l
		}
	}
	return nil
}

// -- From scripts, for dom.Hooks --

line_open :: proc "contextless" (user_ptr: rawptr, serial: u32, address, protocols: string) -> bool {
	owner := owner_of(user_ptr)
	owner_has_site(owner) or_return
	l: ^Line
	for &one in g_lines {
		if one.serial == 0 && one.doing == .Nothing && !one.leaving {
			l = &one
			break
		}
	}
	if l == nil {
		wrong_add("The page has too many WebSockets at once")
		return false
	}
	address_set(&l.address, "http", address[2:]) or_return
	address_set(&l.protocols, protocols) or_return
	page, _ := url.parse(page_address())
	to := url.parse(address_text(&l.address)) or_return
	if page.secure && !to.secure { // https://www.w3.org/TR/mixed-content/#should-block-fetch
		wrong_add("A safe page cannot ask for something over an open line")
		return false
	}
	call_allowed(owner, address_text(&l.address), is_media = false, moved = false) or_return
	l.owner, l.serial, l.begins, l.outside = owner, serial, true, !is_near()
	return true
}

line_send :: proc "contextless" (user_ptr: rawptr, serial: u32, is_text: bool, data: []u8) {
	l := line_of(user_ptr, serial)
	if l == nil || !l.is_open || l.news == .Closed {
		return
	}
	need := size_of(Waiting) + len(data)
	if l.out_from > 0 && l.out_from + l.out_count + need > len(l.out) {
		copy(l.out, l.out[l.out_from:][:l.out_count])
		l.out_from = 0
	}
	if l.out_count + need > MESSAGE_BYTES_MOST || !room_grow(&l.out, l.out_from + l.out_count, need) {
		line_lost(l)
		return
	}
	head := Waiting{u32(len(data)), b32(is_text)}
	at := l.out_from + l.out_count
	intrinsics.mem_copy_non_overlapping(&l.out[at], &head, size_of(Waiting))
	copy(l.out[at + size_of(Waiting):], data)
	l.out_count += need
}

line_close :: proc "contextless" (user_ptr: rawptr, serial: u32, code: u16, reason: string) {
	l := line_of(user_ptr, serial)
	if l == nil || l.news == .Closed {
		return
	}
	if !l.is_open {
		line_lost(l)
		return
	}
	l.closing, l.code = true, code
	l.reason_count = copy(l.reason[:], reason)
}

// -- What becomes of one --

// More room behind what is there
room_grow :: proc "contextless" (room: ^[]u8, used, need: int) -> bool {
	if used + need <= len(room) {
		return true
	}
	bytes := max(len(room), ROOM_BYTES)
	for bytes < used + need {
		bytes *= 2
	}
	at := memory_try(bytes)
	if at == nil {
		return false
	}
	copy(at[:bytes], room[:used])
	room_drop(room)
	room^ = at[:bytes]
	return true
}

room_drop :: proc "contextless" (room: ^[]u8) {
	if len(room) > 0 {
		ipc.memory_free(raw_data(room^), len(room))
	}
	room^ = nil
}

// Forgets what the script had of it. The connection to the service goes on until that says that all is over.
@(private = "file")
line_leave :: proc "contextless" (l: ^Line) {
	room_drop(&l.out)
	room_drop(&l.came)
	l^ = {net = l.net, doing = l.doing, leaving = l.is_open || l.doing != .Nothing, is_open = l.is_open, close_sent = l.close_sent && l.is_open}
	if l.doing == .Open {
		ipc.net_ask(&l.net, .Cancel)
		l.doing = .Cancel
	}
}

// It broke, or cannot go on.
@(private = "file")
line_lost :: proc "contextless" (l: ^Line) {
	l.news, l.end = .Closed, {kind = .Closed, code = CODE_LOST, failed = true}
	l.end_count, l.is_whole, l.begins = 0, false, false
}

// With the page that has them, or only those of a worker
lines_drop :: proc "contextless" (owner := -1) {
	for &l in g_lines {
		if l.serial != 0 && (owner < 0 || l.owner == owner) {
			line_leave(&l)
		}
	}
}

@(private = "file")
line_ask :: proc "contextless" (l: ^Line) -> bool {
	if l.net.channel == nil {
		before, before_peer := app.g_net, app.g_net_peer
		app.g_net = nil
		if before == nil || ipc.request(.Net) != .None {
			app.g_net, app.g_net_peer = before, before_peer
			return false
		}
		for app.g_net == nil { // it is on its way
			app.messages_read()
			if app.g_net == nil {
				ipc.wake_wait()
			}
		}
		l.net = {channel = app.g_net, peer = app.g_net_peer}
	}
	page, _ := url.parse(page_address())
	to := url.parse(address_text(&l.address)) or_return
	g_field_count = 0
	field_add("User-Agent: ", AGENT)
	field_add("Accept-Language: en-US,en;q=0.9")
	field_add("Cache-Control: no-cache")
	field_add("Origin: ", "https://" if page.secure else "http://", page.authority)
	if l.protocols.count > 0 {
		field_add("Sec-WebSocket-Protocol: ", address_text(&l.protocols))
	}
	if cookie.same_site(page, to) {
		cookies: [8192]u8
		if text := cookie.header(g_jar, to, .Same_Site, ipc.now_unix(), cookies[:]); text != "" {
			field_add("Cookie: ", text)
		}
	}
	address: Address
	address_set(&address, "ws", address_text(&l.address)[4:]) or_return
	return ipc.ws_open(&l.net, address_text(&address), string(g_fields[:g_field_count]), public_only = l.outside)
}

@(private = "file")
line_opened :: proc "contextless" (l: ^Line) -> bool {
	c := l.net.channel
	if c.response != .End || c.status != 101 {
		return false
	}
	l.is_open = true
	head := string(ipc.net_data(&l.net))
	page, _ := url.parse(page_address())
	to := url.parse(address_text(&l.address)) or_return
	at := 0
	if cookie.same_site(page, to) {
		for value in ipc.http_field(head, "Set-Cookie", &at) {
			cookie.take(g_jar, to, value, ipc.now_unix())
		}
	}
	at = 0
	protocol, _ := ipc.http_field(head, "Sec-WebSocket-Protocol", &at) // which the service has checked, if it is there
	if len(protocol) > len(l.end_text) || protocol == "" && l.protocols.count > 0 {
		return false
	}
	l.news, l.end_count = .Opened, copy(l.end_text[:], protocol)
	return true
}

// Takes what the service has answered. False if there is no connection any more, or it is of no use.
@(private = "file")
line_take :: proc "contextless" (l: ^Line, was: Doing) -> bool {
	c := l.net.channel
	switch was {
	case .Nothing, .Cancel:
	case .Open: return line_opened(l)
	case .Close: return c.response == .End
	case .Send:
		if l.leaving {
			return true
		}
		if c.response != .End && c.response != .Body { // the server has ended it meanwhile, and what is to be received says how
			l.out_from, l.out_count, l.dry = 0, 0, false
			return true
		}
		taken := min(int(c.taken), l.out_asked) if c.response == .End else 0
		head := (^Waiting)(&l.out[l.out_from])
		left := intrinsics.unaligned_load(&head.bytes)
		l.stuffed = c.response == .Body || taken < l.out_asked
		l.sent += taken
		if c.response == .End && taken == int(left) {
			l.out_from += size_of(Waiting) + taken
			l.out_count -= size_of(Waiting) + taken
			break
		}
		// The rest of it gets its own head, over what has gone.
		next := Waiting{left - u32(taken), intrinsics.unaligned_load(&head.is_text)}
		l.out_from += taken
		l.out_count -= taken
		intrinsics.mem_copy(&l.out[l.out_from], &next, size_of(Waiting))
	case .Receive:
		data := ipc.net_data(&l.net)
		if c.response == .End && !l.leaving {
			l.news, l.end_count = .Closed, copy(l.end_text[:], data) if c.status != CODE_LOST else 0
			l.end = {kind = .Closed, code = u16(c.status), failed = c.status == CODE_LOST, is_clean = c.status != CODE_LOST}
			l.is_open = false
			return true
		}
		if c.response != .Body {
			return false
		}
		if l.dry = c.kind == .None; l.dry || l.leaving {
			return true
		}
		if l.came_count + len(data) > MESSAGE_BYTES_MOST || !room_grow(&l.came, l.came_count, len(data)) {
			return false
		}
		l.came_count += copy(l.came[l.came_count:], data)
		l.came_is_text, l.is_whole = c.kind == .Text, bool(c.is_last)
	}
	return true
}

// What to ask the service for next
@(private = "file")
line_next :: proc "contextless" (l: ^Line) -> Doing {
	if l.doing != .Nothing {
		return .Nothing
	}
	if l.begins {
		return .Open
	}
	if !l.is_open || l.news == .Closed && !l.leaving {
		return .Nothing
	}
	news := intrinsics.atomic_load(&l.net.channel.news)
	switch {
	case !l.close_sent && (l.leaving || l.closing && l.out_count == 0):              return .Close
	case !l.close_sent && l.out_count > 0 && (!l.stuffed || news != l.stuffed_news): return .Send
	case !l.is_whole && l.news == .None && (!l.dry || news != l.dry_news):           return .Receive
	}
	return .Nothing
}

@(private = "file")
line_has_answer :: proc "contextless" (l: ^Line) -> bool {
	if l.doing == .Cancel { // which is answered with nothing
		return intrinsics.atomic_load(&l.net.channel.turn) != .Requested
	}
	return l.doing != .Nothing && ipc.net_answered(&l.net)
}

lines_step :: proc "contextless" () {
	for &l in g_lines {
		for _ in 0 ..< 8 { // and then others get a turn
			if line_has_answer(&l) {
				was := l.doing
				l.doing = .Nothing
				if was == .Cancel {
					l.is_open = true // it may have been, just before that, and then it has to be closed
				} else if !line_take(&l, was) {
					if !l.leaving {
						line_lost(&l) // and what is still open is closed once the script has heard of it
						l.is_open &&= was == .Open || was == .Receive && l.net.channel.response == .Body
					} else {
						l.is_open = false
					}
				}
				if l.leaving && !l.is_open {
					line_leave(&l)
				}
			}
			next := line_next(&l)
			if next == .Nothing {
				break
			}
			line_do(&l, next)
		}
	}
}

@(private = "file")
line_do :: proc "contextless" (l: ^Line, next: Doing) {
	news := intrinsics.atomic_load(&l.net.channel.news) if l.net.channel != nil else 0
	l.doing = next
	switch next {
	case .Nothing, .Cancel:
	case .Open:
		l.begins = false
		if !line_ask(l) {
			l.doing = .Nothing
			line_lost(l)
		}
	case .Close:
		l.close_sent = true
		ipc.ws_close(&l.net, CODE_LEFT if l.leaving else u32(l.code), "" if l.leaving else string(l.reason[:l.reason_count]))
	case .Send:
		l.stuffed_news = news
		head: Waiting
		intrinsics.mem_copy_non_overlapping(&head, &l.out[l.out_from], size_of(Waiting))
		data := l.out[l.out_from + size_of(Waiting):][:head.bytes]
		l.out_asked = min(len(data), ipc.NET_DATA_BYTES)
		ipc.ws_send(&l.net, .Text if head.is_text else .Binary, data, is_last = true)
	case .Receive:
		l.dry_news = news
		ipc.net_ask(&l.net, .Ws_Recv)
	}
}

// Whether lines_step would do anything
lines_wait :: proc "contextless" () -> bool {
	for &l in g_lines {
		if line_has_answer(&l) || line_next(&l) != .Nothing {
			return true
		}
	}
	return false
}

// -- To scripts --

lines_have_news :: proc "contextless" () -> bool {
	for &l in g_lines {
		if l.serial != 0 && (l.news != .None || l.is_whole || l.sent > 0) {
			return true
		}
	}
	return false
}

// Tells one thing. False if there is none.
lines_tell :: proc "contextless" (d: ^dom.Dom, owner: int) -> bool {
	for &l in g_lines {
		if l.serial == 0 || l.owner != owner {
			continue
		}
		if l.sent > 0 {
			dom.socket_sent(d, l.serial, l.sent)
			l.sent = 0
		}
		switch {
		case l.news == .Opened:
			l.news = .None
			dom.socket_told(d, l.serial, {kind = .Opened, data = l.end_text[:l.end_count]})
			return true
		case l.is_whole:
			// The script can send while it reads this, but nothing comes in before the next step.
			dom.socket_told(d, l.serial, {kind = .Message, data = l.came[:l.came_count], is_text = l.came_is_text})
			l.is_whole, l.came_count = false, 0
			if len(l.came) > ROOM_BYTES {
				room_drop(&l.came)
			}
			return true
		case l.news == .Closed:
			serial, end := l.serial, l.end
			text := l.end_text
			end.data = text[:l.end_count]
			line_leave(&l)
			dom.socket_told(d, serial, end)
			return true
		}
	}
	return false
}
