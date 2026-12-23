/*
Asks a server for a page. The network service does the work, and this only puts the question and shows the answer, so
it has no part in what is trusted. Services 58
*/
package http

import "base:intrinsics"
import "lib:fmt"
import "lib:ipc"
import "lib:tool"

WAIT_US :: u64(60_000_000) // our choice: for one part of the answer

g_fields: [ipc.NET_HEAD_BYTES_MOST]u8
g_field_count: int
g_body: ^ipc.Files // the file that the body comes from, or nil
g_body_name: string

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	_, _, words := tool.open(start)
	n := &tool.g_net
	if n.channel == nil {
		tool.fail("there is no network")
	}
	text, has_text := tool.option("d")
	file, has_file := tool.option("data-file")
	method, given := tool.option("X")
	out, saves := tool.option("o")
	_, shows := tool.option("i")
	_, follows := tool.option("L")
	if has_text && has_file {
		tool.fail("either -d or --data-file")
	}
	has_body := has_text || has_file
	kind := method_read(method.text if given else "POST" if has_body else "GET")
	if has_body && (kind == .Get || kind == .Head) {
		tool.fail("only POST and PUT have a body")
	}
	fields_read(has_body)

	size := u64(len(text.text))
	first: []u8 = transmute([]u8)text.text
	if has_file {
		g_body, g_body_name = file.files, file.text
		if error := ipc.fs_call(g_body, .Open); error != .None {
			tool.fail(file.text, ": ", ipc.fs_error_text(error))
		}
		if g_body.channel.is_directory {
			tool.fail(file.text, ": that is a folder")
		}
		size = g_body.channel.size
	}
	_, ok := ipc.http_ask(n, kind, words[0].text, string(g_fields[:g_field_count]), first, size, bool(follows))
	if !ok {
		tool.fail("the URL is too long")
	}
	answer_take(n, out, saves, shows)
	tool.finish()
}

answer_take :: proc "contextless" (n: ^ipc.Net, out: tool.Word, saves, shows: bool) {
	sent := u64(0)
	begun := false
	for {
		end := ipc.now_us() + WAIT_US
		for !ipc.net_answered(n) {
			if ipc.now_us() >= end {
				tool.fail("the network does not answer")
			}
			ipc.wake_wait(end)
		}
		data := ipc.net_data(n)
		#partial switch n.channel.response {
		case .Head:
			if shows {
				tool.put("HTTP/1.1 ")
				tool.put_number(u64(n.channel.status))
				tool.put("\n")
				tool.put(data)
				tool.put("\n")
			}
			if saves {
				tool.save_begin(out.files, "", out.text)
				begun = true
			}
		case .Body:
			if saves {
				tool.save_put(data)
			} else {
				tool.put(data)
				tool.flush()
			}
		case .Want:
			count := body_more(n.channel.data[:], sent)
			n.channel.data_count = u32(count)
			sent += u64(count)
		case .End:
			if begun {
				tool.save_keep()
			}
			return
		case .Failed:
			if begun {
				tool.save_forget()
			}
			tool.fail(string(data))
		case:
			tool.fail("the network service makes no sense")
		}
		ipc.net_ask(n, .More)
	}
}

// The next part of the file. A shorter one than at the start ends the request, as its length was said already.
body_more :: proc "contextless" (into: []u8, at: u64) -> int {
	if g_body == nil {
		return 0
	}
	data, error := ipc.fs_read(g_body, at)
	if error != .None {
		tool.fail(g_body_name, ": ", ipc.fs_error_text(error))
	}
	return copy(into, data)
}

method_read :: proc "contextless" (text: string) -> ipc.Http_Method {
	@(static, rodata) NAMES := [ipc.Http_Method]string{.Get = "GET", .Head = "HEAD", .Post = "POST", .Put = "PUT"}
	for name, method in NAMES {
		if fmt.equal_fold(name, text) {
			return method
		}
	}
	tool.fail("a method is GET, POST, HEAD or PUT, and not ", text)
}

// All fields of the options, each as a line. The network service looks at what they say.
fields_read :: proc "contextless" (has_body: bool) {
	at := 0
	for field in tool.option_next("H", &at) {
		field_add(field.text)
	}
	from := 0
	if _, typed := ipc.http_field(string(g_fields[:g_field_count]), "Content-Type", &from); has_body && !typed {
		field_add("Content-Type: application/x-www-form-urlencoded") // as people expect from curl
	}
}

field_add :: proc "contextless" (text: string) {
	if g_field_count + len(text) + 2 > len(g_fields) {
		tool.fail("there are too many fields")
	}
	g_field_count += copy(g_fields[g_field_count:], text)
	g_field_count += copy(g_fields[g_field_count:], "\r\n")
}
