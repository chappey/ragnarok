package http

import "lib:cookie"
import "lib:fmt"
import "lib:ini"
import "lib:ipc"
import "lib:tool"
import "lib:url"

/*
Cookies between calls: -b reads them from a file and -c writes them. The file is as that of `browse`, which can read
it. Those that end with a browser are written too, with 0 for their end: a call is no browser, and a login would be of
no use otherwise. `browse` passes over them. Services 58.5
*/

g_jar: ^cookie.Jar // nil: no cookies are wanted
g_ini: [ini.BYTES_MOST]u8

cookies_open :: proc "contextless" () {
	from, reads := tool.option("b")
	_, writes := tool.option("c")
	if !reads && !writes {
		return
	}
	g_jar = (^cookie.Jar)(ipc.memory_new(size_of(cookie.Jar)))
	if !reads {
		return
	}
	error := ipc.fs_call(from.files, .Open)
	if error == .Not_Found {
		return // the first call has none yet
	}
	size := from.files.channel.size
	if error == .None && (from.files.channel.is_directory || size > len(g_ini)) {
		tool.fail(from.text, ": that is no file with cookies")
	}
	count := 0
	for error == .None && u64(count) < size {
		data: []u8
		data, error = ipc.fs_read(from.files, u64(count))
		if len(data) == 0 {
			break
		}
		count += copy(g_ini[count:], data)
	}
	if error != .None {
		tool.fail(from.text, ": ", ipc.fs_error_text(error))
	}
	cookies_read(string(g_ini[:count]), ipc.now_unix())
}

cookies_read :: proc "contextless" (text: string, now: i64) {
	r := ini.reader(text)
	host, path, name, content: string
	expires: u64
	good := true
	for section, key, value in ini.next(&r) {
		if section != "cookie" {
			continue
		}
		switch key {
		case "host":    host, path, name, content, expires, good = value, "", "", "", 0, true
		case "path":    path = value
		case "name":    name = value
		case "value":   content = value
		case "expires":
			expires, good = fmt.parse_u64(value)
			good &&= expires < 1 << 40
		case "flags": // the last line of each
			same_site := cookie.Same_Site.None if ipc.has(value, 'n') else .Strict if ipc.has(value, 's') else .Lax
			if good && host != "" && name != "" {
				cookie.put(g_jar, host, path, name, content, i64(expires), now, ipc.has(value, 'h'), ipc.has(value, 'e'), same_site)
			}
			host = ""
		}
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
	to, writes := tool.option("c")
	if !writes {
		return
	}
	text, lost := cookies_write(ipc.now_unix())
	tool.save_begin(to.files, "", to.text)
	tool.save_put(text)
	tool.save_keep()
	if lost > 0 {
		buffer: [64]u8
		tool.fail(to.text, fmt.bprintf(buffer[:], ": %i cookies could not be written", lost))
	}
}

cookies_write :: proc "contextless" (now: i64) -> (text: []u8, lost: int) {
	w := ini.Writer{into = g_ini[:]}
	ini.put_comment(&w, "Whoever has these is logged in as you")
	for &c in g_jar.cookies {
		if !c.is_there || (c.expires != 0 && c.expires <= now) {
			continue
		}
		before := w
		flags: [4]u8
		count := 0
		for flag in ([4]struct {
			on:     bool,
			letter: u8,
		}{{c.host_only, 'h'}, {c.secure, 'e'}, {c.same_site == .Strict, 's'}, {c.same_site == .None, 'n'}}) {
			if flag.on {
				flags[count] = flag.letter
				count += 1
			}
		}
		digits: [20]u8
		error := ini.put(&w, "cookie", "host", cookie.host_of(&c))
		for pair in ([5][2]string{{"path", cookie.path_of(&c)}, {"name", cookie.name_of(&c)}, {"value", cookie.value_of(&c)}, {"expires", fmt.format_u64(&digits, u64(c.expires))}, {"flags", string(flags[:count])}}) {
			if error == .None {
				error = ini.put(&w, "cookie", pair[0], pair[1])
			}
		}
		if error != .None {
			w = before
			lost += 1
		}
	}
	return g_ini[:w.count], lost
}