package tests

import "core:testing"
import "lib:cors"

@(test)
cors_asks_before_what_no_form_could_send :: proc(t: ^testing.T) {
	Case :: struct {
		method, fields: string,
		asks: bool,
	}
	for c in ([]Case {
		{"GET", "", false},
		{"POST", "Content-Type: text/plain;charset=UTF-8\r\nAccept: */*\r\n", false},
		{"POST", "Content-Type: application/json\r\n", true},
		{"POST", "Content-Type: text/plain; a=\"b\"\r\n", true},
		{"GET", "Authorization: Bearer x\r\n", true},
		{"GET", "Range: bytes=0-99\r\n", false},
		{"GET", "Range: bytes=-99\r\n", true},
		{"DELETE", "", true},
		{"PUT", "", true},
	}) {
		testing.expectf(t, cors.asks_first(c.method, c.fields) == c.asks, "%s %q", c.method, c.fields)
	}
	into: [64]u8
	text, ok := cors.names_write("X-B: 1\r\nAccept: a\r\nAuthorization: x\r\nx-b: 2\r\nX-A: 3\r\n", into[:])
	testing.expect_value(t, text, "authorization,x-a,x-b")
	testing.expect(t, ok)
	_, ok = cors.names_write("X-Very-Long-Name: 1\r\n", into[:8])
	testing.expect(t, !ok)
}

@(test)
cors_lets_only_the_right_page_see :: proc(t: ^testing.T) {
	A :: "https://a.example"
	any, mine := "Access-Control-Allow-Origin: *\r\n", "access-control-allow-origin: https://a.example\r\n"
	testing.expect(t, cors.allows(any, A, false))
	testing.expect(t, !cors.allows(any, A, true)) // `*` never counts with cookies
	testing.expect(t, cors.allows(mine, A, false))
	testing.expect(t, !cors.allows(mine, A, true))
	testing.expect(t, cors.allows("access-control-allow-origin: https://a.example\r\nAccess-Control-Allow-Credentials: true\r\n", A, true))
	testing.expect(t, !cors.allows("Access-Control-Allow-Origin: https://a.example.evil\r\n", A, false))
	testing.expect(t, !cors.allows("Access-Control-Allow-Origin: *\r\nAccess-Control-Allow-Origin: *\r\n", A, false))
	testing.expect(t, !cors.allows("", A, false))

	head := "Access-Control-Allow-Methods: PUT, DELETE\r\nAccess-Control-Allow-Headers: X-A, content-type\r\nAccess-Control-Expose-Headers: X-Seen\r\n"
	testing.expect(t, cors.allows_use(head, "PUT", "x-a: 1\r\nContent-Type: application/json\r\n", true))
	testing.expect(t, !cors.allows_use(head, "PATCH", "", true))
	testing.expect(t, !cors.allows_use(head, "PUT", "X-B: 1\r\n", true))
	star := "Access-Control-Allow-Methods: *\r\nAccess-Control-Allow-Headers: *\r\n"
	testing.expect(t, cors.allows_use(star, "PATCH", "Authorization: x\r\n", false))
	testing.expect(t, !cors.allows_use(star, "PATCH", "Authorization: x\r\n", true))
	testing.expect(t, cors.is_shown(head, "x-seen", true) && cors.is_shown(head, "Content-Type", true) && !cors.is_shown(head, "X-Secret", true))
}

@(test)
cors_keeps_what_only_the_browser_says :: proc(t: ^testing.T) {
	for name in ([]string{"Cookie", "HOST", "sec-fetch-site", "Proxy-Authorization", "Origin", "Referer", "Content-Length"}) {
		testing.expect(t, cors.is_forbidden(name, ""), name)
	}
	testing.expect(t, cors.is_forbidden("X-HTTP-Method-Override", "get, TRACE") && !cors.is_forbidden("X-HTTP-Method-Override", "PUT"))
	testing.expect(t, !cors.is_forbidden("User-Agent", "x") && !cors.is_forbidden("Authorization", "x"))
}
