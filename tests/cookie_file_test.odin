package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:cookie"
import "lib:url"

// Cookies in a file that several windows have open. Services 65.6

@(private = "file")
NOW :: i64(1_800_000_000)

@(private = "file")
Window :: struct {
	jar:  ^cookie.Jar,
	seen: ^cookie.Seen,
}

@(private = "file")
window_open :: proc(file: string) -> (w: Window) {
	w = {new(cookie.Jar, context.temp_allocator), new(cookie.Seen, context.temp_allocator)}
	cookie.merge(w.jar, w.seen, file, NOW)
	return
}

@(private = "file")
set :: proc(w: Window, field: string) {
	from, _ := url.parse("https://site.example/")
	cookie.take(w.jar, from, field, NOW)
}

// What `browse` does when it saves.
@(private = "file")
sync :: proc(w: Window, file: ^string) -> (wrote: bool) {
	if cookie.merge(w.jar, w.seen, file^, NOW) {
		into := make([]u8, cookie.FILE_BYTES_MOST, context.temp_allocator)
		file^ = string(into[:cookie.file_write(w.jar, into, NOW)])
		cookie.seen_set(w.jar, w.seen, NOW)
		return true
	}
	return false
}

// All that a jar has, in the order of a request.
@(private = "file")
has :: proc(w: Window) -> string {
	to, _ := url.parse("https://site.example/")
	return cookie.header(w.jar, to, .Same_Site, NOW, make([]u8, 1 << 20, context.temp_allocator))
}

@(private = "file")
in_file :: proc(file: string) -> string {
	return has(window_open(file))
}

@(test)
cookies_of_two_windows_are_joined :: proc(t: ^testing.T) {
	file: string
	a, b := window_open(file), window_open(file)
	set(a, "a=1; Max-Age=99")
	set(b, "b=2; Max-Age=99")
	testing.expect(t, sync(a, &file))
	testing.expect(t, sync(b, &file))
	testing.expect_value(t, in_file(file), "a=1; b=2")
	testing.expect_value(t, has(a), "a=1")
	testing.expect(t, !sync(a, &file)) // it only takes in the other, and leaves the file
	testing.expect_value(t, has(a), "a=1; b=2")
	set(b, "a=3; Max-Age=99")
	sync(b, &file)
	sync(a, &file)
	testing.expect_value(t, has(a), "a=3; b=2")
	testing.expect(t, !sync(a, &file) && !sync(b, &file)) // and they do not wake each other for ever
}

@(test)
cookie_that_one_window_deleted_stays_away :: proc(t: ^testing.T) {
	file: string
	a := window_open(file)
	set(a, "login=1; Max-Age=99")
	sync(a, &file)
	b := window_open(file)
	testing.expect_value(t, has(b), "login=1")
	set(a, "login=; Max-Age=0")
	sync(a, &file)
	// The other one still has it, and even got it anew before it looked.
	set(b, "login=2; Max-Age=99")
	set(b, "other=1; Max-Age=99")
	sync(b, &file)
	testing.expect_value(t, in_file(file), "other=1")
	testing.expect_value(t, has(b), "other=1")
	// And the other way around: deleted here, changed there
	set(a, "login=3; Max-Age=99")
	sync(a, &file)
	sync(b, &file)
	set(b, "login=; Max-Age=0")
	set(a, "login=4; Max-Age=99")
	sync(a, &file)
	sync(b, &file)
	sync(a, &file)
	testing.expect_value(t, in_file(file), "other=1")
	testing.expect_value(t, has(a), "other=1")
	// But after that a new login lasts.
	set(b, "login=5; Max-Age=99")
	sync(b, &file)
	sync(a, &file)
	testing.expect_value(t, has(a), "other=1; login=5")
}

@(test)
cookies_all_fit_into_the_file :: proc(t: ^testing.T) {
	a := window_open("")
	long := strings.repeat("x", 4000, context.temp_allocator)
	odd := strings.repeat("\xE9", 4000, context.temp_allocator)
	for i in 0 ..< cookie.COOKIES_MOST {
		from, _ := url.parse(fmt.tprintf("https://h%d.site.example/", i / 8))
		cookie.take(a.jar, from, fmt.tprintf("n%d\xFF=%s; Max-Age=99; Path=/p%d", i, long if i % 2 == 0 else odd, i), NOW)
	}
	file: string
	testing.expect(t, sync(a, &file))
	testing.expect(t, len(file) > 1 << 20)
	b := window_open(file)
	count := 0
	for &c in b.jar.cookies {
		for &other in a.jar.cookies {
			if c.is_there && other.is_there && cookie.path_of(&c) == cookie.path_of(&other) && cookie.name_of(&c) == cookie.name_of(&other) &&
			   cookie.host_of(&c) == cookie.host_of(&other) && cookie.value_of(&c) == cookie.value_of(&other) {
				count += 1
			}
		}
	}
	testing.expect_value(t, count, cookie.COOKIES_MOST)
	testing.expect(t, !sync(b, &file))
	// Two full jars come to rest as well.
	c := window_open("")
	for i in 0 ..< cookie.COOKIES_MOST {
		from, _ := url.parse(fmt.tprintf("https://g%d.site.example/", i / 8))
		cookie.take(c.jar, from, fmt.tprintf("m%d=1; Max-Age=99", i), NOW)
	}
	rounds := 0
	for rounds < 9 && (sync(c, &file) || sync(a, &file) || sync(b, &file)) {
		rounds += 1
	}
	testing.expectf(t, rounds < 9, "they write by turns for ever")
}

@(test)
cookie_file_that_is_broken_costs_only_that_part :: proc(t: ^testing.T) {
	FILE :: "[cookie]\nhost = site.example\npath = /\nname = a\nvalue = 1\nexpires = 1900000000\nflags = h\n" +
		"[cookie]\nhost = site.example\npath = /\nname = b\nvalue_hex = 3g\nexpires = 1900000000\nflags = h\n" + // no hex
		"[cookie]\nhost = site.example\npath = /\nname = c\nvalue = 3\nexpires = x\nflags = h\n" +
		"[cookie]\npath = /\nname = d\nvalue = 4\nexpires = 1900000000\nflags = h\n" +
		"[cookie]\nhost = site.example\npath = /\nname = a\nvalue = 5\nexpires = 1900000000\nflags = h\n" + // the last one counts
		"[cookie]\nhost = site.example\npath = /\nname_hex = 65E9\nvalue = 6\nexpires = 1900000000\nflags = h\n"
	testing.expect_value(t, in_file(FILE), "a=5; e\xE9=6")
}