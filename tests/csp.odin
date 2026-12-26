package tests

import "core:testing"
import "lib:csp"

// What a Content-Security-Policy says about scripts. https://www.w3.org/TR/CSP3/#script-src
@(test)
csp_scripts :: proc(t: ^testing.T) {
	PAGE :: "https://example.com/a/b.html"
	Case :: struct {
		policy: string,
		ask:    csp.Ask,
		fits:   bool,
	}
	inline :: proc(text := "alert(1)", nonce := "", kind := csp.Kind.Inline) -> csp.Ask {
		return {kind = kind, page = PAGE, text = text, nonce = nonce, by_parser = true}
	}
	at :: proc(address: string, page := PAGE, nonce := "", by_parser := true, moved := false) -> csp.Ask {
		return {kind = .Address, page = page, address = address, nonce = nonce, by_parser = by_parser, moved = moved}
	}
	// The digests of the text `alert('Hello, world.');` that the standard has in #framework-directive-source-list
	HELLO :: "alert('Hello, world.');"
	SHA256 :: "script-src 'sha256-qznLcsROx4GACP2dm0UCKCzCG+HiZ1guq6ZZDob/Tng='"
	for c in ([]Case{
		{"", inline(), true},
		{"img-src 'none'", inline(), true},
		{"default-src 'self'", inline(), false},
		{"default-src 'none'; script-src 'unsafe-inline'", inline(), true},
		{"script-src 'unsafe-inline'; script-src 'none'", inline(), true}, // the first of a name counts
		{"script-src 'none'; script-src-elem 'unsafe-inline'", inline(), true},
		{"script-src 'none'; script-src-elem 'unsafe-inline'", inline(kind = .Handler), false},
		{"SCRIPT-SRC 'UNSAFE-INLINE'", inline(), true},
		{"script-src 'unsafe-inline', script-src 'self'", inline(), false}, // all of them have to allow it
		{"script-src", inline(), false},
		{"script-src *", at("data:text/javascript,1"), false},
		{"script-src 'self' data:", at("data:text/javascript,1"), true},
		{"script-src data:", at("https://example.com/a.js"), false},
		{"script-src 'unsafe-inline' 'nonce-abc'", inline(), false},
		{"script-src 'unsafe-inline' 'nonce-abc'", inline(nonce = "abc"), true},
		{"script-src 'unsafe-inline' 'nonce-abc'", inline(nonce = "ABC"), false},
		{"script-src 'nonce-abc'", inline(nonce = "abc", kind = .Handler), false},
		{"script-src 'nonce-'", inline(nonce = ""), false},
		{"script-src 'unsafe-inline' 'strict-dynamic'", inline(), false},
		{SHA256, inline(HELLO), true},
		{SHA256, inline(HELLO + " "), false},
		{SHA256, inline(HELLO, kind = .Handler), false},
		{SHA256 + " 'unsafe-hashes'", inline(HELLO, kind = .Handler), true},
		{SHA256 + " 'unsafe-hashes'", inline(HELLO, kind = .Link), true},
		{"script-src 'sha256-qznLcsROx4GACP2dm0UCKCzCG-HiZ1guq6ZZDob_Tng'", inline(HELLO), true},
		{"script-src 'sha256-qznLcsROx4GACP2dm0UCKCzCG'", inline(HELLO), false},
		{"script-src 'self' 'unsafe-inline'", inline(kind = .Eval), false},
		{"script-src 'self' 'UNSAFE-EVAL'", inline(kind = .Eval), true},
		{"default-src 'unsafe-eval'; script-src-elem 'none'", inline(kind = .Eval), true},
		{"script-src-elem 'none'", inline(kind = .Eval), true}, // which has no say about it
		{"worker-src 'self'; script-src 'none'", {kind = .Worker, page = "https://a.com/", address = "https://a.com/w.js"}, true},
		{"worker-src 'self'", {kind = .Worker, page = "https://a.com/", address = "blob:https://a.com/1"}, false},
		{"worker-src blob:", {kind = .Worker, page = "https://a.com/", address = "blob:https://a.com/1"}, true},
		{"child-src 'none'; script-src *", {kind = .Worker, page = "https://a.com/", address = "https://a.com/w.js"}, false},
		{"script-src 'nonce-x' 'strict-dynamic'; default-src 'none'", {kind = .Worker, page = "https://a.com/", address = "https://a.com/w.js"}, true},
		{"default-src data:", {kind = .Worker, page = "https://a.com/", address = "data:,"}, true},
		{"img-src 'none'", {kind = .Worker, page = "https://a.com/", address = "https://a.com/w.js"}, true},
		{"sandbox", inline(), false},
		{"sandbox allow-forms", at("https://example.com/x.js"), false},
		{"sandbox allow-scripts", inline(), true},

		{"script-src 'self'", at("https://example.com/x.js"), true},
		{"script-src 'self'", at("https://example.com:8443/x.js"), false},
		{"script-src 'self'", at("http://example.com/x.js"), false},
		{"script-src 'self'", at("https://example.com/x.js", page = "http://example.com/"), true},
		{"script-src 'self'", at("https://cdn.example.com/x.js"), false},
		{"script-src 'none'", at("https://example.com/x.js"), false},
		{"script-src *", at("https://other.example/x.js"), true},
		{"script-src https:", at("https://other.example/x.js"), true},
		{"script-src https:", at("http://other.example/x.js"), false},
		{"script-src http:", at("https://other.example/x.js"), true},
		{"script-src data:", at("https://other.example/x.js"), false},
		// A WebSocket is asked for with http, and ws in a policy means that as well
		{"script-src ws:", at("http://other.example/x"), true},
		{"script-src wss:", at("https://other.example/x"), true},
		{"script-src wss:", at("http://other.example/x"), false},
		{"script-src wss://cdn.example.com", at("https://cdn.example.com/x"), true},
		{"script-src wss://cdn.example.com", at("https://other.example/x"), false},
		{"script-src ftp://cdn.example.com", at("https://cdn.example.com/x"), false},
		{"script-src :", at("https://other.example/x.js"), false},
		{"script-src cdn.example.com", at("https://CDN.example.com/x.js"), true},
		{"script-src cdn.example.com", at("http://cdn.example.com/x.js"), false},
		{"script-src http://cdn.example.com", at("https://cdn.example.com/x.js"), true},
		{"script-src *.example.com", at("https://a.b.example.com/x.js"), true},
		{"script-src *.example.com", at("https://example.com/x.js"), false},
		{"script-src *.example.com", at("https://badexample.com/x.js"), false},
		{"script-src cdn.example.com:*", at("https://cdn.example.com:81/x.js"), true},
		{"script-src cdn.example.com:81", at("https://cdn.example.com/x.js"), false},
		{"script-src cdn.example.com/js/", at("https://cdn.example.com/js/x.js?v=1"), true},
		{"script-src cdn.example.com/js/", at("https://cdn.example.com/other/x.js"), false},
		{"script-src cdn.example.com/js", at("https://cdn.example.com/js/x.js"), false},
		{"script-src cdn.example.com/js/x.js", at("https://cdn.example.com/js/x.js"), true},
		{"script-src cdn.example.com/%6As/x.js", at("https://cdn.example.com/js/x.js"), true},
		{"script-src cdn.example.com/js/x.js", at("https://cdn.example.com/js%2Fx.js"), false},
		{"script-src cdn.example.com/js/", at("https://cdn.example.com/other/x.js", moved = true), true},
		{"script-src 'nonce-abc'", at("https://other.example/x.js", nonce = "abc"), true},
		{"script-src https: 'strict-dynamic' 'nonce-abc'", at("https://other.example/x.js"), false},
		{"script-src https: 'strict-dynamic' 'nonce-abc'", at("https://other.example/x.js", by_parser = false), true},
	}) {
		testing.expectf(t, csp.allows(c.policy, c.ask) == c.fits, "%q and %v", c.policy, c.ask)
	}
	// A <meta> is one policy, with commas as part of what stands there, and has no say about a sandbox.
	testing.expect(t, csp.allows("sandbox", inline(), in_page = true))
	testing.expect(t, !csp.allows("script-src 'self',", inline(), in_page = true))
}

// The digests of "alert('Hello, world.');" are those of the standard. https://www.w3.org/TR/SRI/#integrity-metadata-description
@(test)
csp_knows_a_file :: proc(t: ^testing.T) {
	FILE :: "alert('Hello, world.');"
	GOOD :: "sha384-H8BRh8j48O9oYatfu5AZzq6A9RINhZO5H16dQZngK7T62em8MUt1FLm52t+eX6xO"
	WEAK :: "sha256-qznLcsROx4GACP2dm0UCKCzCG+HiZ1guq6ZZDob/Tng="
	for c in ([?]struct {
		integrity: string,
		fits:      bool,
	}{
		{"", true},
		{GOOD, true},
		{"  " + GOOD + "?ct=x ", true},
		{WEAK, true},
		{"sha384-AAAA" + " " + WEAK, false}, // the stronger one counts
		{"sha384-AAAA " + GOOD, true},
		{"sha256-AAAA", false},
		{"md5-AAAA", true},
	}) {
		testing.expectf(t, csp.is_intact(c.integrity, transmute([]u8)string(FILE)) == c.fits, "%q", c.integrity)
		testing.expect(t, c.integrity == "" || c.integrity == "md5-AAAA" || !csp.is_intact(c.integrity, transmute([]u8)string("alert('Hello')")))
	}
}

// What is left out of a policy must never let more through.
@(test)
csp_keeps_what_it_needs :: proc(t: ^testing.T) {
	into: [128]u8
	for pair in ([?][2]string{
		{"img-src a b; Script-Src 'self'; font-src x;default-src 'none'", "Script-Src 'self';default-src 'none';,"},
		{"object-src 'none', script-src-elem 'nonce-1';connect-src *;report-uri /r", ",script-src-elem 'nonce-1';connect-src *;,"},
		{"img-src *; SandBox allow-forms; script-src *", "SandBox allow-forms; script-src *;,"},
		{"", ""},
	}) {
		count, ok := csp.needed(into[:], pair[0])
		got := string(into[:count])
		testing.expect(t, ok)
		for kind in csp.Kind {
			ask := csp.Ask{kind = kind, page = "https://a.org/", address = "https://b.org/x.js", nonce = "1"}
			testing.expect_value(t, csp.allows(got, ask), csp.allows(pair[0], ask))
		}
		testing.expectf(t, len(got) <= len(pair[1]) + 2, "%q", got)
	}
	_, ok := csp.needed(into[:20], "script-src 'self' https://example.com")
	testing.expect(t, !ok)
}
