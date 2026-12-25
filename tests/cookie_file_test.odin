package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:cookie"
import "lib:url"

// Cookies in a file. Services 65.6

@(private = "file")
NOW :: i64(1_800_000_000)

@(private = "file")
jar_read :: proc(file: string) -> ^cookie.Jar {
	jar := new(cookie.Jar, context.temp_allocator)
	r := cookie.file_reader(file)
	for k in cookie.file_next(&r) {
		cookie.put(jar, k.host, k.path, k.name, k.value, k.expires, NOW, k.traits)
	}
	return jar
}

@(test)
cookies_all_fit_into_the_file :: proc(t: ^testing.T) {
	a := new(cookie.Jar, context.temp_allocator)
	long := strings.repeat("x", 4000, context.temp_allocator)
	odd := strings.repeat("\xE9", 4000, context.temp_allocator)
	for i in 0 ..< cookie.COOKIES_MOST {
		from, _ := url.parse(fmt.tprintf("https://h%d.site.example/", i / 8))
		cookie.take(a, from, fmt.tprintf("n%d\xFF=%s; Max-Age=99; Path=/p%d", i, long if i % 2 == 0 else odd, i), NOW)
	}
	into := make([]u8, cookie.FILE_BYTES_MOST, context.temp_allocator)
	file := string(into[:cookie.file_write(a, into, NOW)])
	testing.expect(t, len(file) > 1 << 20)
	b := jar_read(file)
	count := 0
	for &c in b.cookies {
		for &other in a.cookies {
			if c.is_there && other.is_there && cookie.path_of(&c) == cookie.path_of(&other) && cookie.name_of(&c) == cookie.name_of(&other) &&
			   cookie.host_of(&c) == cookie.host_of(&other) && cookie.value_of(&c) == cookie.value_of(&other) {
				count += 1
			}
		}
	}
	testing.expect_value(t, count, cookie.COOKIES_MOST)
}
@(test)
cookie_file_that_is_broken_costs_only_that_part :: proc(t: ^testing.T) {
	FILE :: "[cookie]\nhost = site.example\npath = /\nname = a\nvalue = 1\nexpires = 1900000000\nflags = h\n" +
		"[cookie]\nhost = site.example\npath = /\nname = b\nvalue_hex = 3g\nexpires = 1900000000\nflags = h\n" + // no hex
		"[cookie]\nhost = site.example\npath = /\nname = c\nvalue = 3\nexpires = x\nflags = h\n" +
		"[cookie]\npath = /\nname = d\nvalue = 4\nexpires = 1900000000\nflags = h\n" +
		"[cookie]\nhost = site.example\npath = /\nname = a\nvalue = 5\nexpires = 1900000000\nflags = h\n" + // the last one counts
		"[cookie]\nhost = site.example\npath = /\nname_hex = 65E9\nvalue = 6\nexpires = 1900000000\nflags = h\n"
	to, _ := url.parse("https://site.example/")
	testing.expect_value(t, cookie.header(jar_read(FILE), to, .Same_Site, NOW, make([]u8, 1000, context.temp_allocator)), "a=5; e\xE9=6")
}