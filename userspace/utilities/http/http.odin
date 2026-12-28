/*
Asks a server for a page. The network service does the work, and this only puts the question and shows the answer, so
it has no part in what is trusted. Services 58

  http.odin       the words, each request and where it moves, and the answer
  cookies.odin    the files of -b and -c
  shorthand.odin  the body of --json
  bar.odin        how far it is, on a screen
*/
package http

import "base:intrinsics"
import "lib:ipc"
import "lib:net/cookie"
import "lib:net/url"
import "lib:strconv"
import "lib:strings"
import "lib:system/utility"

WAIT_US    :: u64(60_000_000) // our choice: for one part of the answer
MOVES_MOST :: 5 // our choice, as for the network service
TRIES_MOST :: 100 // our choice
PAUSE_MOST :: 60 // our choice: seconds between two tries

// What is asked for, which changes when the page has moved.
Request :: struct {
	method:  ipc.Http_Method,
	address: [url.BYTES_MOST]u8,
	count:   int,
	size:    u64, // of the body
	is_away: bool, // from the server that the fields were for
	is_bare: bool, // it had a body, and has none any more
}

g_fields: [ipc.NET_HEAD_BYTES_MOST]u8 // that all requests begin with
g_field_count: int
g_text: []u8 // the body, if it was typed
g_body: ^ipc.Files // the file that the body comes from, or nil
g_body_name: string
g_out: utility.Word // the file for the answer
g_saves, g_shows, g_follows: bool // -o, -i, -L
g_columns: int // of the screen that the output is for, or 0

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	_, _, words := utility.open(start)
	if utility.g_net.channel == nil {
		utility.fail("there is no network")
	}
	g_columns, _ = utility.screen_size()
	text, has_text := utility.option("d")
	file, has_file := utility.option("data-file")
	shorthand, has_json := utility.option("json")
	method, given := utility.option("X")
	g_out, g_saves = utility.option("o")
	_, g_shows = utility.option("i")
	_, g_follows = utility.option("L")
	if int(has_text) + int(has_file) + int(has_json) > 1 {
		utility.usage_fail("takes only one of -d, --data-file and --json", "")
	}
	has_body := has_text || has_file || has_json
	@(static) first: Request
	first.method = method_read(method.text if given else "POST" if has_body else "GET")
	if has_body && !ipc.http_can_have_body(first.method) {
		utility.fail("GET and HEAD have no body")
	}
	address_set(&first, words[0].text)
	fields_read(has_body, has_json)

	g_text = transmute([]u8)text.text
	if has_json {
		ok: bool
		if g_text, ok = shorthand_read(shorthand.text); !ok {
			utility.fail("--json needs an object or an array, such as {name:bob,tags:[a,b]}, with quotes around words that have signs of JSON in them")
		}
	}
	first.size = u64(len(g_text))
	if has_file {
		g_body, g_body_name = file.files, file.text
		if error := ipc.fs_call(g_body, .Open); error != .None {
			utility.fail(file.text, ": ", ipc.fs_error_text(error))
		}
		if g_body.channel.is_directory {
			utility.fail(file.text, ": that is a folder")
		}
		first.size = g_body.channel.size
	}
	cookies_open()

	again := u64(0)
	if count, wanted := utility.option("retry"); wanted {
		ok: bool
		if again, ok = strconv.parse_u64(count.text); !ok || again > TRIES_MOST {
			utility.fail("--retry needs a number up to 100, not ", count.text)
		}
	}
	for number := u64(0); ; number += 1 {
		done, pause := request_try(&first, is_last = number == again)
		if done {
			break
		}
		wait(pause if pause > 0 else min(1 << min(number, 6), PAUSE_MOST))
	}
	cookies_save()
	utility.finish()
}
#assert(TRIES_MOST == 100) // as the message says

/*
Asks once, and follows the page if it has moved. Not done if it is worth another try: there was no answer, or one that
says that it may be otherwise soon. Nothing was put out then. `pause`: how many seconds the server asked to wait.
*/
request_try :: proc "contextless" (first: ^Request, is_last: bool) -> (done: bool, pause: u64) {
	n := &utility.g_net
	@(static) r: Request
	r = first^
	for moves := 0; ; moves += 1 {
		address := string(r.address[:r.count])
		from, ok := url.parse(address)
		if !ok {
			utility.fail("that is not a URL: ", address)
		}
		fields := fields_make(&r, from)
		body := g_text if r.size > 0 else nil
		if _, ok = ipc.http_ask(n, r.method, address, fields, body, r.size); !ok {
			utility.fail("the URL is too long")
		}
		if data := answer_begin(n); n.channel.response == .Failed {
			if is_last {
				utility.fail(string(data))
			}
			return
		}
		head, status := string(ipc.net_data(n)), n.channel.status
		cookies_take(from, head)
		if g_follows {
			at := 0
			switch status { // https://www.rfc-editor.org/rfc/rfc9110.html#section-15.4
			case 301, 302, 303, 307, 308:
				if leads, moved := ipc.http_field(head, "Location", &at); moved {
					if moves == MOVES_MOST {
						utility.fail("the page keeps moving")
					}
					request_move(&r, from, status, leads)
					continue
				}
			}
		}
		if !is_last && (status == 408 || status == 429 || status >= 500) {
			if seconds := pause_asked(head); seconds <= PAUSE_MOST {
				return false, seconds
			}
		}
		answer_show(n, r.method)
		return true, 0
	}
}

// How long a server wants us to wait, or 0. https://www.rfc-editor.org/rfc/rfc9110.html#section-10.2.3
pause_asked :: proc "contextless" (head: string) -> u64 {
	at := 0
	value, _ := ipc.http_field(head, "Retry-After", &at)
	if seconds, digits := strconv.read_u64(value); digits > 0 && digits == len(value) {
		return seconds
	}
	then, _ := cookie.date_read(value)
	return u64(max(then - ipc.now_unix(), 0))
}

wait :: proc "contextless" (seconds: u64) {
	for end := ipc.now_us() + seconds * 1_000_000; ipc.now_us() < end; {
		if utility.unwanted() {
			utility.finish()
		}
		ipc.wake_wait(end)
	}
}

/*
Changes the request for the page that the last one led to. Only 307 and 308 keep a POST.
https://www.rfc-editor.org/rfc/rfc9110.html#section-15.4.4
*/
request_move :: proc "contextless" (r: ^Request, from: url.Url, status: u32, leads: string) {
	@(static) bytes, copied: [url.BYTES_MOST]u8 // `leads` is in the channel, which host_read uses
	if len(leads) > len(copied) {
		utility.fail("the page moved to where we cannot go")
	}
	text, fits := url.resolve_with(bytes[:], string(r.address[:r.count]), string(copied[:copy(copied[:], leads)]), host_read)
	to, good := url.parse(text)
	if !fits || !good || !is_web(text) {
		utility.fail("the page moved to where we cannot go")
	}
	r.is_away ||= !url.same_origin(from, to)
	if (status == 303 && r.method != .Head) || (status < 303 && r.method == .Post) {
		r.method, r.size, r.is_bare = .Get, 0, true
	}
	r.count = copy(r.address[:], text)
}

// Without a scheme it is http, and a page that has moved needs to know that.
address_set :: proc "contextless" (r: ^Request, text: string) {
	whole: [url.BYTES_MOST + 8]u8
	count := 0 if is_web(text) else copy(whole[:], "http://")
	if len(text) <= len(whole) - count {
		count += copy(whole[count:], text)
		if at, fits := url.resolve_with(r.address[:], "", string(whole[:count]), host_read); fits { // with the name of the host as others know it
			r.count = len(at)
			return
		}
	}
	utility.fail("the URL is too long")
}

// Asks the network service, or else we would carry its tables, which are as large as all of this program.
host_read :: proc "contextless" (into: []u8, host: string) -> (text: string, fault: url.Fault) {
	problem: string
	if text, problem = ipc.net_name(&utility.g_net, host, into); problem != "" {
		utility.fail(problem, ": ", host)
	}
	return
}

is_web :: proc "contextless" (address: string) -> bool {
	return strings.starts_fold(address, "http://") || strings.starts_fold(address, "https://")
}

// -- The answer --

// Hands over the body, and returns what comes back first: the header, or why there is none.
answer_begin :: proc "contextless" (n: ^ipc.Net) -> []u8 {
	sent := u64(0)
	for {
		answer_wait(n)
		#partial switch n.channel.response {
		case .Want:
			count := body_more(n.channel.data[:], sent)
			n.channel.data_count = u32(count)
			sent += u64(count)
			ipc.net_ask(n, .More)
		case .Head, .Failed: return ipc.net_data(n)
		case:                utility.fail("the network service makes no sense")
		}
	}
}

answer_wait :: proc "contextless" (n: ^ipc.Net) {
	end := ipc.now_us() + WAIT_US
	for !ipc.net_answered(n) {
		if ipc.now_us() >= end {
			bar_break()
			utility.fail("the network does not answer")
		}
		ipc.wake_wait(end)
	}
}

// Puts out an answer whose header is there, to its end.
answer_show :: proc "contextless" (n: ^ipc.Net, method: ipc.Http_Method) {
	head := ipc.net_data(n)
	if g_shows {
		utility.put("HTTP/1.1 ")
		utility.put_number(u64(n.channel.status))
		utility.put("\n")
		show(head)
		utility.put("\n")
	}
	if g_saves {
		utility.save_begin(g_out.files, "", g_out.text)
		if method != .Head {
			bar_begin(g_out.text, string(head))
		}
	}
	for {
		ipc.net_ask(n, .More)
		answer_wait(n)
		data := ipc.net_data(n)
		#partial switch n.channel.response {
		case .Body:
			if g_saves {
				utility.save_put(data)
				bar_step(len(data))
			} else {
				show(data)
				utility.flush()
			}
		case .End:
			if g_saves {
				utility.save_keep()
			}
			bar_end()
			return
		case .Failed:
			bar_break()
			if g_saves {
				utility.save_forget()
			}
			utility.fail(string(data))
		case:
			bar_break()
			utility.fail("the network service makes no sense")
		}
	}
}

// What a server says. On a screen it cannot begin a sequence, as only we may give that colors.
show :: proc "contextless" (data: []u8) {
	from := 0
	if g_columns > 0 {
		for c, i in data {
			if c == 0x1B {
				utility.put(data[from:i])
				utility.put(".")
				from = i + 1
			}
		}
	}
	utility.put(data[from:])
}

// The next part of the file. A shorter one than at the start ends the request, as its length was said already.
body_more :: proc "contextless" (into: []u8, at: u64) -> int {
	if g_body == nil {
		return 0
	}
	data, error := ipc.fs_read(g_body, at)
	if error != .None {
		utility.fail(g_body_name, ": ", ipc.fs_error_text(error))
	}
	return copy(into, data)
}

// -- The question --

method_read :: proc "contextless" (text: string) -> ipc.Http_Method {
	for name, method in ipc.http_method_names {
		if strings.equal_fold(name, text) {
			return method
		}
	}
	utility.fail("a method is GET, HEAD, POST, PUT, PATCH, DELETE or OPTIONS, and not ", text)
}

// All fields of the options, each as a line. The network service looks at what they say.
fields_read :: proc "contextless" (has_body, is_json: bool) {
	at := 0
	for field in utility.option_next("H", &at) {
		field_add(field.text)
	}
	if has_body && !field_typed("Content-Type") {
		field_add("Content-Type: application/json" if is_json else "Content-Type: application/x-www-form-urlencoded") // as people expect from curl
	}
	if is_json && !field_typed("Accept") {
		field_add("Accept: application/json")
	}
}

field_typed :: proc "contextless" (name: string) -> bool {
	at := 0
	_, typed := ipc.http_field(string(g_fields[:g_field_count]), name, &at)
	return typed
}

field_add :: proc "contextless" (text: string) {
	if g_field_count + len(text) + 2 > len(g_fields) {
		utility.fail("there are too many fields")
	}
	g_field_count += copy(g_fields[g_field_count:], text)
	g_field_count += copy(g_fields[g_field_count:], "\r\n")
}

// The fields for one request: without those that are not for this server, or that told of a body, and with cookies.
fields_make :: proc "contextless" (r: ^Request, to: url.Url) -> string {
	@(static) bytes: [ipc.NET_HEAD_BYTES_MOST]u8
	count, start := 0, 0
	has_cookie := false
	for i in 0 ..< g_field_count {
		if g_fields[i] != '\n' {
			continue
		}
		line := string(g_fields[start:i + 1])
		start = i + 1
		name := line
		for c, at in transmute([]u8)line {
			if c == ':' {
				name = line[:at]
				break
			}
		}
		is_cookie := strings.equal_fold(name, "Cookie")
		if r.is_bare && strings.starts_fold(name, "Content-") ||
		   r.is_away && (is_cookie || strings.equal_fold(name, "Authorization") || strings.equal_fold(name, "Referer") || strings.equal_fold(name, "Origin")) {
			continue
		}
		has_cookie ||= is_cookie
		count += copy(bytes[count:], line)
	}
	if has_cookie { // there is only one: https://www.rfc-editor.org/rfc/rfc6265.html#section-5.4
		return string(bytes[:count])
	}
	NAME :: "Cookie: "
	if room := len(bytes) - count - len(NAME) - 2; room > 0 {
		if cookies := cookies_for(to, bytes[count + len(NAME):][:room]); cookies > 0 {
			count += copy(bytes[count:], NAME) + cookies
			count += copy(bytes[count:], "\r\n")
		}
	}
	return string(bytes[:count])
}