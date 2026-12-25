package tests

import "core:strings"
import "core:testing"
import "lib:cookie"
import "lib:url"

// The rules, and most of the examples, are those of
// https://www.ietf.org/archive/id/draft-ietf-httpbis-rfc6265bis-22.html

COOKIE_NOW :: i64(1_800_000_000) // in January 2027

@(private = "file")
jar_new :: proc() -> ^cookie.Jar {
	return new(cookie.Jar, context.temp_allocator)
}

@(private = "file")
address :: proc(text: string) -> url.Url {
	u, ok := url.parse(text)
	assert(ok, "no address")
	return u
}

// What a request to that address gets.
@(private = "file")
sent :: proc(jar: ^cookie.Jar, to: string, asked := cookie.Asked.Same_Site, now := COOKIE_NOW) -> string {
	into := make([]u8, 8192, context.temp_allocator)
	return cookie.header(jar, address(to), asked, now, into)
}

@(test)
cookie_goes_where_it_belongs :: proc(t: ^testing.T) { // 3.1, 5.1.3, 5.1.4
	jar := jar_new()
	for field in ([]string{"SID=31d4d96e407aad42; Path=/; Secure", "lang=en-US; Path=/; Domain=site.example", "deep=1; Path=/a"}) {
		testing.expect(t, cookie.take(jar, address("https://www.site.example/a/b"), field, COOKIE_NOW))
	}
	testing.expect_value(t, sent(jar, "https://www.site.example/"), "SID=31d4d96e407aad42; lang=en-US")
	testing.expect_value(t, sent(jar, "https://www.site.example/a/c?d"), "deep=1; SID=31d4d96e407aad42; lang=en-US") // the longest path first
	testing.expect_value(t, sent(jar, "https://www.site.example/ab"), "SID=31d4d96e407aad42; lang=en-US")
	testing.expect_value(t, sent(jar, "http://www.site.example/"), "lang=en-US")
	testing.expect_value(t, sent(jar, "https://other.site.example/"), "lang=en-US")
	testing.expect_value(t, sent(jar, "https://othersite.example/"), "")
	testing.expect(t, !cookie.take(jar, address("https://www.site.example/"), "a=1; Domain=other.example", COOKIE_NOW))
	testing.expect(t, !cookie.take(jar, address("https://www.site.example/"), "a=1; Domain=example", COOKIE_NOW))
}

@(test)
cookie_of_an_address_is_for_it_alone :: proc(t: ^testing.T) { // 5.1.3, 5.7
	for c in ([][3]string {
			{"http://10.0.3.4/", "a=1; Domain=3.4", ""}, {"http://10.0.3.4/", "a=1; Domain=10.0.3.4", "a=1"},
			{"http://[::1]/", "a=1; Domain=::1", "a=1"}, {"http://[1::1]/", "a=1; Domain=:1", ""},
		}) {
		jar := jar_new()
		cookie.take(jar, address(c[0]), c[1], COOKIE_NOW)
		testing.expectf(t, sent(jar, c[0]) == c[2], "%v", c)
		for one in jar.cookies {
			testing.expect(t, !one.is_there || one.host_only)
		}
	}
}

@(test)
cookie_without_a_path_is_for_the_folder :: proc(t: ^testing.T) { // 5.1.4
	for c in ([][3]string{{"/a/b", "/a", "/ab"}, {"/a/b/", "/a/b/c", "/a"}, {"/a", "/b", ""}, {"/a/b?c/d/e", "/a/x", "/"}, {"", "/b", ""}, {"?a/b/c", "/b", ""}}) {
		jar := jar_new()
		cookie.take(jar, address(strings.concatenate({"http://a.example", c[0]}, context.temp_allocator)), "a=1", COOKIE_NOW)
		testing.expectf(t, sent(jar, strings.concatenate({"http://a.example", c[1]}, context.temp_allocator)) == "a=1", "%v", c)
		if c[2] != "" {
			testing.expectf(t, sent(jar, strings.concatenate({"http://a.example", c[2]}, context.temp_allocator)) == "", "%v", c)
		}
	}
}

// Many of these are from https://github.com/abarth/http-state/tree/master/tests/data/dates
@(test)
cookie_dates :: proc(t: ^testing.T) { // 5.1.1
	for c in ([]struct {text: string, unix: i64} { // -1: none
			{"Sat, 15-Apr-17 21:01:22 GMT", 1492290082}, {"Thu, 19/Apr\\2007 16:00:00 GMT", 1176998400},
			{"Partyday, 18- April-07 22:50:12", 1176936612}, {"\"Sat, 15-Apr-17\\\"21:01:22\\\"GMT\"", 1492290082},
			{"Sat, 15-Apr-17 ::00 21:01:22 11:22:33 -0400", 1492290082}, {"15-Sat, Apr 21:01:22 GMT 17", 1492290082},
			{"2017 April 15 21:01:22", 1492290082}, {"Thu, 10 Dec 2009 13:57:2 GMT", 1260453422}, {"1 Jan 70 00:00:00", 0},
			{"1 Jan 69 00:00:00", 3124224000}, {"1 Jan 1969 00:00:00", 1}, {"29 Feb 2028 00:00:00", 1835395200},
			{"29 Feb 2027 00:00:00", -1}, {"31 Apr 2027 00:00:00", -1}, {"1 Jan 1600 00:00:00", -1}, {"1 Jan 2027 24:00:00", -1},
			{"1 Jan 2027 00:60:00", -1}, {"1 Jan 2027 00:00:60", -1}, {"98 April 17 21:01:22", -1}, {"Thu, 012-Aug-2008 20:49:07 GMT", -1},
			{"Thu, 12-Aug-31841 20:49:07 GMT", -1}, {"Mon, 01-Jan-2011 00: 00:00 GMT", -1}, {"IAintNoDateFool", -1}, {"", -1},
		}) {
		unix, ok := cookie.date_read(c.text)
		testing.expectf(t, ok == (c.unix >= 0) && (!ok || unix == c.unix), "%q is %v", c.text, unix)
	}
}

@(test)
cookie_names_with_a_prefix_keep_their_word :: proc(t: ^testing.T) { // 5.4
	refused := []string {
		"__Secure-SID=12345; Domain=site.example", "__secure-SID=12345; Domain=site.example", "__SECURE-SID=12345; Domain=site.example",
		"__Host-SID=12345", "__host-SID=12345; Secure", "__host-SID=12345; Domain=site.example", "__HOST-SID=12345; Domain=site.example; Path=/",
		"__Host-SID=12345; Secure; Domain=site.example; Path=/", "__host-SID=12345; Secure; Domain=site.example; Path=/",
	}
	taken := []string {
		"__Secure-SID=12345; Domain=site.example; Secure", "__secure-SID=12345; Domain=site.example; Secure",
		"__Host-SID=12345; Secure; Path=/", "__HOST-SID=12345; Secure; Path=/",
	}
	for field in refused {
		testing.expectf(t, !cookie.take(jar_new(), address("https://site.example/"), field, COOKIE_NOW), "%s was taken", field)
	}
	for field in taken {
		testing.expectf(t, cookie.take(jar_new(), address("https://site.example/"), field, COOKIE_NOW), "%s was refused", field)
		testing.expectf(t, !cookie.take(jar_new(), address("http://site.example/"), field, COOKIE_NOW), "%s was taken without TLS", field)
	}
}

@(test)
cookie_of_an_open_line_never_hides_a_safe_one :: proc(t: ^testing.T) { // 5.7, 16, whose example this is
	jar := jar_new()
	testing.expect(t, cookie.take(jar, address("https://site.example/"), "a=safe; Secure; Path=/login", COOKIE_NOW))
	for path, i in ([]string{"/login", "/login/en", "/", "/foo"}) {
		field := []string{"a=1; Path=", path}
		taken := cookie.take(jar, address("http://site.example/"), concat_test(field), COOKIE_NOW)
		testing.expectf(t, taken == (i >= 2), "%s: %v", path, taken)
	}
	testing.expect(t, !cookie.take(jar, address("http://site.example/"), "b=1; Secure", COOKIE_NOW))
}

@(test)
cookie_ends_when_it_should :: proc(t: ^testing.T) { // 5.5, 5.6.1, 5.6.2
	DAY :: 86400
	here := address("https://site.example/")
	for field in ([]string {
		"a=; Expires=Thu, 01 Jan 1970 00:00:00 GMT", "a=; Expires=Thu, 01-Jan-1970 00:00:01 GMT", "a=; Max-Age=0", "a=; Max-Age=-1",
		"a=; Max-Age=0; Expires=Wed, 09 Jun 2027 10:18:14 GMT",
	}) {
		jar := jar_new()
		testing.expect(t, cookie.take(jar, here, "a=1; Secure", COOKIE_NOW))
		cookie.take(jar, here, field, COOKIE_NOW) // which need not say Secure, as the connection is
		testing.expectf(t, sent(jar, "https://site.example/") == "", "%s leaves it", field)
	}
	for field in ([]string{"a=1; Max-Age=99999999999", "a=1; Expires=Wed, 09 Jun 2100 10:18:14 GMT"}) {
		jar := jar_new()
		testing.expect(t, cookie.take(jar, here, field, COOKIE_NOW))
		testing.expect_value(t, sent(jar, "https://site.example/", now = COOKIE_NOW + 400 * DAY - 1), "a=1")
		testing.expect_value(t, sent(jar, "https://site.example/", now = COOKIE_NOW + 400 * DAY), "")
	}
}

@(test)
cookie_follows_same_site :: proc(t: ^testing.T) { // 5.8.3
	jar := jar_new()
	for field in ([]string{"d=1", "l=1; SameSite=Lax", "s=1; SameSite=strict", "n=1; SameSite=None; Secure", "x=1; SameSite=odd"}) {
		testing.expect(t, cookie.take(jar, address("https://site.example/"), field, COOKIE_NOW))
	}
	testing.expect(t, !cookie.take(jar, address("https://site.example/"), "m=1; SameSite=None", COOKIE_NOW)) // 5.7, 19
	testing.expect_value(t, sent(jar, "https://site.example/"), "d=1; l=1; s=1; n=1; x=1")
	testing.expect_value(t, sent(jar, "https://site.example/", .Link), "d=1; l=1; n=1; x=1")
	testing.expect_value(t, sent(jar, "https://site.example/", .Other), "n=1")
}

// The first five are examples of https://html.spec.whatwg.org/multipage/browsers.html#same-site
@(test)
cookie_sites_are_told_apart :: proc(t: ^testing.T) {
	for c in ([]struct {a, b: string, same: bool} {
			{"https://example.com/", "https://sub.example.com/", true},
			{"https://example.com/", "https://sub.other.example.com/", true},
			{"https://example.com/", "http://non-secure.example.com/", false},
			{"https://example.com/", "https://example.com/", true},
			{"https://example.com/", "https://example.com./", false},
			{"https://example.com/", "https://example.org/", false},
			{"http://example.com/", "http://sub.example.com:81/", true},
			{"https://example.com/", "http://example.com/", false},
			{"https://a.co.uk/", "https://b.co.uk/", false},
			{"https://1.2.3.4/", "https://1.2.3.4:81/", true},
			{"https://1.2.3.4/", "https://9.2.3.4/", false},
			{"https://com/", "https://a.com/", false},
		}) {
		testing.expectf(t, cookie.same_site(address(c.a), address(c.b)) == c.same && cookie.same_site(address(c.b), address(c.a)) == c.same, "%v", c)
	}
}

@(test)
cookie_for_the_host_and_one_for_the_domain_are_two :: proc(t: ^testing.T) { // 5.7, 23
	jar := jar_new()
	here := address("https://site.example/")
	cookie.take(jar, here, "a=host", COOKIE_NOW)
	cookie.take(jar, here, "a=domain; Domain=site.example", COOKIE_NOW)
	testing.expect_value(t, sent(jar, "https://site.example/"), "a=host; a=domain")
	cookie.take(jar, here, "a=; Domain=site.example; Max-Age=0", COOKIE_NOW)
	testing.expect_value(t, sent(jar, "https://site.example/"), "a=host")
}

@(test)
cookie_that_is_too_long_or_broken_is_refused :: proc(t: ^testing.T) { // 5.6
	here := address("https://site.example/")
	long := make([]u8, 5000, context.temp_allocator)
	for &c in long {
		c = 'x'
	}
	testing.expect(t, cookie.take(jar_new(), here, concat_test({"a=", string(long[:4095])}), COOKIE_NOW))
	testing.expect(t, !cookie.take(jar_new(), here, concat_test({"a=", string(long[:4096])}), COOKIE_NOW))
	testing.expect(t, !cookie.take(jar_new(), here, "a=1; Foo=\x01", COOKIE_NOW))
	jar := jar_new()
	testing.expect(t, cookie.take(jar, here, concat_test({"a=1; Path=/", string(long[:1024])}), COOKIE_NOW)) // that attribute does not count
	testing.expect_value(t, sent(jar, "https://site.example/"), "a=1")
}

@(test)
cookie_goes_when_there_are_too_many :: proc(t: ^testing.T) { // 5.7, at its end
	jar := jar_new()
	here := address("https://site.example/")
	cookie.take(jar, here, "safe=1; Secure", COOKIE_NOW)
	for i in 0 ..< 2 * cookie.HOST_MOST {
		name := []u8{'c', u8('a' + i / 26), u8('a' + i % 26), '=', '1'}
		testing.expect(t, cookie.take(jar, here, string(name), COOKIE_NOW))
	}
	count := 0
	for &c in jar.cookies {
		count += 1 if c.is_there else 0
	}
	testing.expect_value(t, count, cookie.HOST_MOST)
	testing.expect(t, len(sent(jar, "https://site.example/")) > 6 && sent(jar, "https://site.example/")[:6] == "safe=1") // though it is the oldest
}

@(test)
cookie_that_is_http_only_is_hidden_from_scripts :: proc(t: ^testing.T) { // 5.7, 15 and 23; 5.8.3
	jar := jar_new()
	page := address("https://site.example/a")
	seen :: proc(jar: ^cookie.Jar, page: url.Url) -> string {
		into := make([]u8, 8192, context.temp_allocator)
		return cookie.script_header(jar, page, COOKIE_NOW, into)
	}
	testing.expect(t, cookie.take(jar, page, "login=secret; Secure; httponly; Path=/", COOKIE_NOW))
	testing.expect(t, cookie.take(jar, page, "color=red; Path=/", COOKIE_NOW))
	testing.expect_value(t, sent(jar, "https://site.example/"), "login=secret; color=red")
	testing.expect_value(t, seen(jar, page), "color=red")
	for field in ([]string {
		"login=mine; Path=/", "login=mine; Path=/; Secure", "login=mine; Path=/; Domain=site.example", "login=; Path=/; Max-Age=0",
		"login=; Path=/; Expires=Thu, 01 Jan 1970 00:00:00 GMT", "other=1; HttpOnly", "__Host-a=1; Path=/", "c=1; SameSite=None",
	}) {
		testing.expectf(t, !cookie.script_take(jar, page, field, COOKIE_NOW), "a script could set %s", field)
	}
	testing.expect(t, cookie.script_take(jar, page, "color=blue; Path=/", COOKIE_NOW))
	testing.expect_value(t, sent(jar, "https://site.example/"), "login=secret; color=blue")
	testing.expect(t, cookie.script_take(jar, page, "color=; Path=/; Max-Age=0", COOKIE_NOW))
	testing.expect_value(t, sent(jar, "https://site.example/"), "login=secret")
	// Nor can it push that out with many others.
	for i in 0 ..< 2 * cookie.COOKIES_MOST {
		cookie.script_take(jar, page, string([]u8{'c', u8('a' + i / 26), u8('a' + i % 26), '=', '1', ';', 'S', 'e', 'c', 'u', 'r', 'e', ';', 'P', 'a', 't', 'h', '=', '/'}), COOKIE_NOW)
	}
	testing.expect_value(t, sent(jar, "https://site.example/")[:12], "login=secret")
	testing.expect(t, cookie.take(jar, page, "login=new; Path=/", COOKIE_NOW)) // but its server can change it
	testing.expect_value(t, seen(jar, page)[:9], "login=new")
}

@(test)
cookie_traits_come_back_from_a_file :: proc(t: ^testing.T) {
	into: [4]u8
	for i in 0 ..< 24 {
		traits := cookie.Traits{host_only = i & 1 != 0, secure = i & 2 != 0, http_only = i & 4 != 0, same_site = cookie.Same_Site(i / 8)}
		testing.expect_value(t, cookie.traits_read(cookie.traits_write(traits, &into)), traits)
	}
	// As the files were before HttpOnly was in them, which nobody knows of those cookies
	testing.expect_value(t, cookie.traits_read("hes"), cookie.Traits{host_only = true, secure = true, http_only = true, same_site = .Strict})
}

@(private = "file")
concat_test :: proc(parts: []string) -> string {
	bytes := make([dynamic]u8, context.temp_allocator)
	for part in parts {
		append(&bytes, part)
	}
	return string(bytes[:])
}

@(test)
cookie_without_a_name :: proc(t: ^testing.T) { // 5.6, 5.8.3
	jar := jar_new()
	at := address("https://site.example/")
	testing.expect(t, cookie.take(jar, at, "token; Path=/; Max-Age=60", COOKIE_NOW))
	testing.expect(t, cookie.take(jar, at, "a=1; Path=/", COOKIE_NOW))
	testing.expect_value(t, sent(jar, "https://site.example/"), "token; a=1")
	testing.expect(t, cookie.take(jar, at, "=other; Path=/; Max-Age=60", COOKIE_NOW)) // the same one
	testing.expect_value(t, sent(jar, "https://site.example/"), "other; a=1")
	for field in ([]string{"", "=", "; Path=/", "__Secure-a=1", "=__Secure-a=1", "=__host-a=1; Secure; Path=/"}) {
		testing.expectf(t, !cookie.take(jar, at, field, COOKIE_NOW), "%q was taken", field)
	}
	// It is still there when it comes back from the file.
	text := make([]u8, cookie.FILE_BYTES_MOST, context.temp_allocator)
	count := cookie.file_write(jar, text, COOKIE_NOW)
	again, known := jar_new(), new(cookie.Seen, context.temp_allocator)
	cookie.merge(again, known, string(text[:count]), COOKIE_NOW)
	testing.expect_value(t, sent(again, "https://site.example/"), "other")
}