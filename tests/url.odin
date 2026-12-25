package tests

import "core:strings"
import "core:testing"
import "lib:url"

// Where references lead from this page. https://www.rfc-editor.org/rfc/rfc3986.html#section-5.4
@(test)
url_references :: proc(t: ^testing.T) {
	for c in ([][2]string {
			{"g:h", "g:h"}, {"g", "http://a/b/c/g"}, {"./g", "http://a/b/c/g"}, {"g/", "http://a/b/c/g/"}, {"/g", "http://a/g"},
			{"//g", "http://g"}, {"?y", "http://a/b/c/d;p?y"}, {"g?y", "http://a/b/c/g?y"}, {"#s", "http://a/b/c/d;p?q#s"},
			{"g#s", "http://a/b/c/g#s"}, {"g?y#s", "http://a/b/c/g?y#s"}, {";x", "http://a/b/c/;x"}, {"g;x", "http://a/b/c/g;x"},
			{"g;x?y#s", "http://a/b/c/g;x?y#s"}, {"", "http://a/b/c/d;p?q"}, {".", "http://a/b/c/"}, {"./", "http://a/b/c/"},
			{"..", "http://a/b/"}, {"../", "http://a/b/"}, {"../g", "http://a/b/g"}, {"../..", "http://a/"}, {"../../", "http://a/"},
			{"../../g", "http://a/g"}, // here on 5.4.2, which has the odd ones
			{"../../../g", "http://a/g"}, {"../../../../g", "http://a/g"}, {"/./g", "http://a/g"}, {"/../g", "http://a/g"},
			{"g.", "http://a/b/c/g."}, {".g", "http://a/b/c/.g"}, {"g..", "http://a/b/c/g.."}, {"..g", "http://a/b/c/..g"},
			{"./../g", "http://a/b/g"}, {"./g/.", "http://a/b/c/g/"}, {"g/./h", "http://a/b/c/g/h"}, {"g/../h", "http://a/b/c/h"},
			{"g;x=1/./y", "http://a/b/c/g;x=1/y"}, {"g;x=1/../y", "http://a/b/c/y"}, {"g?y/./x", "http://a/b/c/g?y/./x"},
			{"g?y/../x", "http://a/b/c/g?y/../x"}, {"g#s/./x", "http://a/b/c/g#s/./x"}, {"g#s/../x", "http://a/b/c/g#s/../x"},
			{"http:g", "http://a/b/c/g"},
			// What people and browsers take for a host is one. https://url.spec.whatwg.org/#special-authority-slashes-state
			{"http:/g", "http://a/g"}, {"http:", "http://a/b/c/d;p?q"}, {"HTTP:g", "http://a/b/c/g"}, {"https:g/h", "https://g/h"}, {"https:/g/h", "https://g/h"},
			{"///g/h", "http://g/h"}, {"https:////g", "https://g"}, {"\\\\g\\h", "http://g/h"}, {"/\\g/h", "http://g/h"},
			{"/\t/g/h", "http://g/h"}, {"ht\ntp:\\\\g\\h", "http://g/h"}, {"g\\h?i\\j#k\\l", "http://a/b/c/g/h?i\\j#k\\l"},
			{"\\\\g\\0123456789/0123456789/0123456789/0123456789", "http://g/0123456789/0123456789/0123456789/0123456789"},
			{"..\\g", "http://a/b/g"}, {"mailto:a\\b", "mailto:a\\b"},
			{" a\tb\r\nc ", "http://a/b/c/abc"}, {"a b\"<é", "http://a/b/c/a%20b%22%3C%C3%A9"}, // https://url.spec.whatwg.org/#concept-basic-url-parser
		}) {
		buffer: [256]u8
		text, ok := url.resolve(buffer[:], "http://a/b/c/d;p?q", c[0])
		testing.expectf(t, ok && text == c[1], "%q leads to %q and not to %q", c[0], text, c[1])
	}
}

// Which server a URL is for. Where people and programs could read another one out of it, there is none.
@(test)
url_hosts :: proc(t: ^testing.T) {
	Case :: struct {
		text:   string,
		host:   string, // "" if it is refused
		port:   u16,
		secure: bool,
		path:   string,
	}
	for c in ([]Case {
			{"http://a.example", "a.example", 80, false, ""},
			{"HTTPS://a.example/", "a.example", 443, true, "/"},
			{"a.example/x", "a.example", 80, false, "/x"},
			{"http://a.example:/x", "a.example", 80, false, "/x"},
			{"https://a.example:8443?q", "a.example", 8443, true, "?q"},
			{"http://a.example:00080/", "a.example", 80, false, "/"},
			{"http://a.example#@b.example/", "a.example", 80, false, ""},
			{"http://a.example?@b.example/", "a.example", 80, false, "?@b.example/"},
			{"http://a.example/@b.example", "a.example", 80, false, "/@b.example"},
			{"http://a.example/x#y#z", "a.example", 80, false, "/x"},
			{"http://[2001:db8::1]:81/", "2001:db8::1", 81, false, "/"},
			{"https://[::1]", "::1", 443, true, ""},
			// Names and passwords
			{"http://a.example@b.example/", "", 0, false, ""},
			{"http://a.example:80@b.example/", "", 0, false, ""},
			{"http://a.example:@b.example/", "", 0, false, ""},
			{"http://a.example\\@b.example/", "", 0, false, ""},
			{"http://@b.example/", "", 0, false, ""},
			{"http://[::1]@b.example/", "", 0, false, ""},
			{"http://[a@b.example]/", "", 0, false, ""},
			{"http://[::ffff:10.0.0.1]/", "::ffff:10.0.0.1", 80, false, "/"},
			{"http://[a.example]/", "", 0, false, ""}, // only addresses with colons have brackets
			{"http:/a.example/", "", 0, false, ""}, // or it would be for a machine called http
			{"https:a.example/", "", 0, false, ""},
			{"http:", "", 0, false, ""},
			// https://url.spec.whatwg.org/#forbidden-domain-code-point
			{"http://a%2eexample/", "", 0, false, ""},
			{"http://a.example%40b.example/", "", 0, false, ""},
			{"http://a.example\\b", "", 0, false, ""},
			{"http://a[b/", "", 0, false, ""},
			{"http://a|b/", "", 0, false, ""},
			{"http://a^b/", "", 0, false, ""},
			{"http://[::1%25a]/", "", 0, false, ""},
			{"http://a_b.example/", "a_b.example", 80, false, "/"},
			// Hosts that look like numbers. https://url.spec.whatwg.org/#ends-in-a-number-checker
			{"http://127.0.0.1/", "127.0.0.1", 80, false, "/"},
			{"http://255.0.10.200:81", "255.0.10.200", 81, false, ""},
			{"http://1.2.3.4.example", "1.2.3.4.example", 80, false, ""},
			{"http://1.0xg/", "1.0xg", 80, false, "/"},
			{"http://4a/", "4a", 80, false, "/"},
			{"http://0x7f.0.0.1/", "", 0, false, ""},
			{"http://127.0.0.0x1/", "", 0, false, ""},
			{"http://010.0.0.1/", "", 0, false, ""},
			{"http://127.0.0.01/", "", 0, false, ""},
			{"http://127.1/", "", 0, false, ""},
			{"http://2130706433/", "", 0, false, ""},
			{"http://0x7f000001/", "", 0, false, ""},
			{"http://127.0.0.1./", "", 0, false, ""},
			{"http://127.0.0.256/", "", 0, false, ""},
			{"http://127.0.0.18446744073709551617/", "", 0, false, ""}, // 1 in 64 bits
			{"http://1.2.3.4.5/", "", 0, false, ""},
			{"http://1..2.3/", "", 0, false, ""},
			{"http://a.example.09/", "", 0, false, ""},
			{"http://a.0X/", "", 0, false, ""},
			// Ports
			{"http://a.example:0/", "", 0, false, ""},
			{"http://a.example:65536/", "", 0, false, ""},
			{"http://a.example:65616/", "", 0, false, ""}, // 80 in 16 bits
			{"http://a.example:18446744073709551696/", "", 0, false, ""}, // and in 64
			{"http://a.example:+80/", "", 0, false, ""},
			{"http://a.example:8 0/", "", 0, false, ""},
			{"http://a.example:80:81/", "", 0, false, ""},
			{"http://[::1]80/", "", 0, false, ""},
			// What would end a line or a word of the request
			{"http://a.example/x y", "", 0, false, ""},
			{"http://a.example/\r\nHost: b.example", "", 0, false, ""},
			{"http://a.example\t/", "", 0, false, ""},
			{"http://a.example/\x00", "", 0, false, ""},
			{"http://é.example/", "", 0, false, ""},
			{"http://", "", 0, false, ""},
			{"http:///x", "", 0, false, ""},
			{"http://:80/", "", 0, false, ""},
			{"http://[]/", "", 0, false, ""},
			{"http://[::1/", "", 0, false, ""},
			{"", "", 0, false, ""},
		}) {
		u, ok := url.parse(c.text)
		if c.host == "" {
			testing.expectf(t, !ok, "%q is for %q", c.text, u.host)
		} else {
			testing.expectf(t, ok && u.host == c.host && u.port == c.port && u.secure == c.secure && u.path == c.path, "%q: %v", c.text, u)
		}
	}
}

@(test)
url_same_origin :: proc(t: ^testing.T) { // https://www.rfc-editor.org/rfc/rfc9110.html#section-4.3.1
	for c in ([]struct {a, b: string, same: bool} {
			{"http://a.example/x", "http://A.EXAMPLE:80/y", true},
			{"https://a.example", "https://a.example:443", true},
			{"http://a.example", "https://a.example", false},
			{"http://a.example:443", "https://a.example:443", false},
			{"http://a.example", "http://a.example:81", false},
			{"http://a.example", "http://b.a.example", false},
			{"http://a.example", "http://a.example.b", false},
		}) {
		a, _ := url.parse(c.a)
		b, _ := url.parse(c.b)
		testing.expectf(t, url.same_origin(a, b) == c.same && url.same_origin(b, a) == c.same, "%v", c)
	}
}

/*
Random references, made of what means something in one. What comes out fits into a request, leads to the same place when
it is read again, and has the path that keeping a list of its segments gives (5.2.4).
*/
@(test)
url_invariants :: proc(t: ^testing.T) {
	dice: Dice
	pieces := [?]string{"/", "/", "..", ".", "a", "b", "?", "#", ":", "@", "//", "http://", "[", "]", "\\", "%2e", " ", "\n", "\t", "\r", "é", "\x00", "8", "<"}
	bases := [?]string{"http://h/a/b/c?q", "https://h", "http://h:81/x/"}
	parsed := 0
	for _ in 0 ..< 60_000 {
		b := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< roll(&dice, 10) {
			strings.write_string(&b, pieces[roll(&dice, len(pieces))])
		}
		reference := strings.to_string(b)
		base := bases[roll(&dice, len(bases))]
		buffer, again: [256]u8
		room := roll(&dice, 60) if roll(&dice, 4) == 0 else len(buffer)
		text, ok := url.resolve(buffer[:room], base, reference)
		if !ok {
			testing.expect(t, room < 60)
			continue
		}
		for c in transmute([]u8)text {
			testing.expectf(t, c > ' ' && c < 0x7F, "%q gives %q", reference, text)
		}
		second, _ := url.resolve(again[:], base, text)
		parts := url.split(text)
		if parts.has_scheme {
			testing.expectf(t, second == text, "%q gives %q, and that %q", reference, text, second)
		}
		u, good := url.parse(text)
		if !good || !parts.has_scheme || !strings.has_prefix(text, "http") {
			continue
		}
		parsed += 1
		// The host by itself: behind //, before the first / ? or #, and that without its port
		rest := text[strings.index(text, "//") + 2:]
		if end := strings.index_any(rest, "/?#"); end >= 0 {
			rest = rest[:end]
		}
		if colon := strings.last_index_byte(rest, ':'); colon >= 0 && colon > strings.last_index_byte(rest, ']') {
			rest = rest[:colon]
		}
		testing.expectf(t, strings.trim(rest, "[]") == strings.trim(u.host, "[]") && !strings.contains_any(u.host, "/?#@\\%[]"), "%q is for %q", text, u.host)
		path, _, _ := strings.partition(u.path, "?")
		for segment in strings.split(path, "/", context.temp_allocator) {
			testing.expectf(t, segment != "." && segment != "..", "%q gives %q", reference, text)
		}
		reference, _ = strings.replace_all(reference, "\\", "/", context.temp_allocator)
		if strings.has_prefix(reference, "/") && !strings.has_prefix(reference, "//") && strings.index_any(reference, "?#: \t\r\n\x00<é") < 0 {
			testing.expectf(t, path == url_path_slowly(reference), "%q gives %q", reference, path)
		}
	}
	testing.expect(t, parsed > 20_000)
}

@(private = "file")
url_path_slowly :: proc(path: string) -> string {
	segments := strings.split(path[1:], "/", context.temp_allocator)
	kept := make([dynamic]string, context.temp_allocator)
	for segment, i in segments {
		if segment == ".." && len(kept) > 0 {
			pop(&kept)
		}
		if segment != "." && segment != ".." {
			append(&kept, segment)
		} else if i == len(segments) - 1 {
			append(&kept, "")
		}
	}
	return strings.concatenate({"/", strings.join(kept[:], "/", context.temp_allocator)}, context.temp_allocator)
}

@(test)
url_holds_data :: proc(t: ^testing.T) {
	Case :: struct {
		address, type, says: string,
		is_data, is_good: bool,
	}
	for c in ([]Case {
		{"data:,a%20b%2", "", "a b%2", true, true},
		{"DATA:text/plain;charset=utf-8,a#b", "text/plain;charset=utf-8", "a", true, true},
		{"data:text/plain;base64,aGVs bG8%3D", "text/plain", "hello", true, true},
		{"data:;Base64,aGVsbG8gd29ybGQ", "", "hello world", true, true},
		{"data:x; base64,", "x", "", true, true},
		{"data:base64,YQ", "base64", "YQ", true, true}, // the word is only at its place behind a ;
		{"data:;base64,a*b", "", "", true, false},
		{"data:text/plain", "", "", false, false},
		{"https://a/,b", "", "", false, false},
	}) {
		d, is_data := url.data_open(c.address)
		testing.expectf(t, is_data == c.is_data && (!is_data || d.type == c.type), "%s: %v %q", c.address, is_data, d.type)
		if !is_data {
			continue
		}
		for size in ([]int{3, 4, 5, 64}) { // in parts, which must come to the same
			d, _ = url.data_open(c.address)
			all: [dynamic]u8
			defer delete(all)
			part: [64]u8
			for {
				count, ok := url.data_next(&d, part[:size])
				append(&all, ..part[:count])
				if !ok || count == 0 {
					testing.expectf(t, ok == c.is_good && (!ok || string(all[:]) == c.says), "%s by %d: %v %q", c.address, size, ok, string(all[:]))
					break
				}
			}
		}
	}
}
