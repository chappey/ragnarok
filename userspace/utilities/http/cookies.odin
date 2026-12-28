package http

import "lib:ipc"
import "lib:net/cookie"
import "lib:net/url"
import "lib:system/utility"

/*
Cookies between calls: -b reads them from a file and -c writes them. The file is as that of `browse`, which can read
it. Those that end with a browser are written too, with 0 for their end: a call is no browser, and a login would be of
no use otherwise. `browse` passes over them. Services 58.5
*/

g_jar: ^cookie.Jar // nil: no cookies are wanted
@(private = "file")
g_text: []u8

cookies_open :: proc "contextless" () {
	from, reads := utility.option("b")
	_, writes := utility.option("c")
	if !reads && !writes {
		return
	}
	g_jar = (^cookie.Jar)(ipc.memory_new(size_of(cookie.Jar)))
	g_text = ipc.memory_new(cookie.FILE_BYTES_MOST)[:cookie.FILE_BYTES_MOST]
	if !reads {
		return
	}
	error := ipc.fs_call(from.files, .Open)
	if error == .Not_Found {
		return // the first call has none yet
	}
	size := from.files.channel.size
	if error == .None && (from.files.channel.is_directory || size > u64(len(g_text))) {
		utility.fail(from.text, ": not a cookie file")
	}
	count := 0
	for error == .None && u64(count) < size {
		data: []u8
		data, error = ipc.fs_read(from.files, u64(count))
		if len(data) == 0 {
			break
		}
		count += copy(g_text[count:], data)
	}
	if error != .None {
		utility.fail(from.text, ": ", ipc.fs_error_text(error))
	}
	r := cookie.file_reader(string(g_text[:count]))
	now := ipc.now_unix()
	for k in cookie.file_next(&r) {
		cookie.put(g_jar, k.host, k.path, k.name, k.value, k.expires, now, k.traits)
	}
}

// Writes the field for a request, and returns how long it is.
cookies_for :: proc "contextless" (to: url.Url, into: []u8) -> int {
	return len(cookie.header(g_jar, to, .Same_Site, ipc.now_unix(), into)) if g_jar != nil else 0
}

cookies_take :: proc "contextless" (from: url.Url, head: string) {
	if g_jar == nil {
		return
	}
	at := 0
	for value in ipc.http_field(head, "Set-Cookie", &at) {
		cookie.take(g_jar, from, value, ipc.now_unix())
	}
}

cookies_save :: proc "contextless" () {
	to, writes := utility.option("c")
	if !writes {
		return
	}
	utility.save_begin(to.files, "", to.text)
	utility.save_put(g_text[:cookie.file_write(g_jar, g_text, ipc.now_unix(), with_short = true)])
	utility.save_keep()
}
