package tests

import "core:strings"
import "core:testing"
import "lib:cookie"
import "lib:csp"
import "lib:url"

// Names of sites in all languages: what goes over the wire, and what people get to see of it

@(test)
site_names_become_ascii :: proc(t: ^testing.T) {
	for c in ([][2]string {
		{"münchen.de", "xn--mnchen-3ya.de"}, {"MÜNCHEN.DE", "xn--mnchen-3ya.de"}, {"m%C3%BCnchen.de", "xn--mnchen-3ya.de"},
		{"faß.de", "xn--fa-hia.de"}, {"пример.рф", "xn--e1afmkfd.xn--p1ai"}, {"例え。テスト", "xn--r8jz45g.xn--zckzah"}, {"例え.テスト.", "xn--r8jz45g.xn--zckzah."},
		{"ｅｘａｍｐｌｅ．ｃｏｍ", "example.com"}, {"１２７。０。０。１", "127.0.0.1"}, // which `parse` takes for the address that it is
		{"Example.COM", "example.com"}, {"xn--MNCHEN-3ya.de", "xn--mnchen-3ya.de"}, {"☕.example", "xn--53h.example"}, {"soft\u00ADhyphen.de", "softhyphen.de"},
		// Letters from right to left, and a joiner where it belongs
		{"אבג.com", "xn--4dbcd.com"}, {"नी\u200Dक्\u200Dष.com", ""}, // whose first joiner has nothing to join
		// An accent behind its letter is the same name, and so are the parts of a syllable of Hangul, and signs for what has two forms.
		{"mu\u0308nchen.de", "xn--mnchen-3ya.de"}, {"MU\u0308NCHEN.DE", "xn--mnchen-3ya.de"}, {"vie\u0302\u0323t.vn", "xn--vit-5kz.vn"}, {"vie\u0323\u0302t.vn", "xn--vit-5kz.vn"},
		{"\u1112\u1161\u11AB\u1100\u116E\u11A8.kr", "xn--3e0b707e.kr"}, {"한국.kr", "xn--3e0b707e.kr"}, {"\u212B.se", "xn--5ca.se"}, {"A\u030A.se", "xn--5ca.se"},
		{"क्\u200Dष.com", "xn--11b2ezcw70k.com"},
	}) {
		into: [url.HOST_BYTES + 1]u8
		text, fault := url.host_ascii(into[:], c[0])
		testing.expectf(t, (fault == .None) == (c[1] != "") && text == c[1], "%s became %s, %v and not %s", c[0], text, fault, c[1])
	}
}

@(test)
site_names_refuse_what_is_none :: proc(t: ^testing.T) {
	many := strings.repeat("ü", 60, context.temp_allocator)
	Case :: struct {
		fault: url.Fault,
		texts: []string,
	}
	for c in ([]Case{
		{.Letter, {"ü℀b.de", "a\uFF0Fü.de", "ü\uFF1Ab.de", "ü%2Fb.de", "ü%zz.de", "ü b.de", "ü\uFF20b.de", "ü\uFF05b.de"}}, // signs of an address
		{.Letter, {"\u0308a.de", "ü\u200B\u200Dx.de", "a\u200Dü.de", "ü\u202Ex.de", "ü\uFFFD.de", "\xFF.de", "。", "a%2Fb.de"}},
		{.Coding, {"xn--ü.de", "ü.xn--a.de", "ü.xn--.de", "ü.xn---.de", "ü.xn--99999999.de", "ü.xn--xn--a--gua.de"}},
		{.Coding, {"xn--a.com", "a.XN--.com", "%78n--a.com", "xn--abc-.com", "xn--munchen-gie.de"}}, // all in ASCII, and the last is ü in two parts
		{.Order, {"aא.de", "ü.אa", "א1٠.de"}},
		{.Too_Long, {many, strings.concatenate({many[:100], ".", many[:100], ".", many[:100], ".", many[:100], ".", many[:100], ".", many[:100]}, context.temp_allocator),
		strings.repeat("ü", 2000, context.temp_allocator), strings.repeat("\uFDFA", 60, context.temp_allocator)}}, // each is 18
	}) {
		for text in c.texts {
			into: [url.HOST_BYTES + 1]u8
			ascii, fault := url.host_ascii(into[:], text)
			testing.expectf(t, fault == c.fault && ascii == "", "%q became %s, %v", text, ascii, fault)
		}
	}
	small: [10]u8
	_, fault := url.host_ascii(small[:], "münchen.de")
	testing.expect_value(t, fault, url.Fault.Too_Long)
}

// The rule that people rely on to see where they are. Security 3.39
@(test)
site_names_are_shown_if_clear :: proc(t: ^testing.T) {
	Case :: struct {
		name:  string,
		shown: bool,
	}
	for c in ([]Case {
		{"münchen.de", true}, {"www.bücher.example", true}, {"faß.de", true}, {"việt.vn", true}, {"łódź.pl", true}, {"пример.рф", true}, {"правда.com", true},
		{"例え.テスト", true}, {"日本語abc.jp", true}, {"한국어.kr", true}, {"中文.cn", true}, {"ελλάδα.gr", true}, {"ไทย.com", true},
		{"аррӏе.com", false}, {"рау.com", false}, {"со.рф", true}, {"со.со", false}, // all of it is like Latin
		{"pаypal.com", false}, {"aльфа.com", false}, {"αβγд.com", false}, {"googlе.com", false}, // two scripts
		{"ımage.com", false}, {"ɡoogle.com", false}, {"l·l.com", false}, {"☕.example", false}, {"ⲥⲟ.com", false}, {"googleノsearch.com", false}, {"ー.com", false},
		{"a\u0331b.com", false}, {"क्\u200Dष.com", false}, {"אבג.com", false}, {"मुंबई.com", true},
		{"münchen.аррӏе.com", false}, // one part in doubt is enough
	}) {
		into: [url.HOST_BYTES + 1]u8
		room: [1024]u8
		ascii, fault := url.host_ascii(into[:], c.name)
		text, is_other := url.host_shown(room[:], ascii)
		testing.expectf(t, fault == .None && is_other == c.shown && text == (c.name if c.shown else ascii), "%s is shown as %s, %v", c.name, text, fault)
		again: [url.HOST_BYTES + 1]u8
		back, _ := url.host_ascii(again[:], text)
		testing.expectf(t, back == ascii, "%s leads to %s", text, back) // Whoever types what is shown gets there.
	}
	for text in ([]string{"example.com", "xn--a.com", "xn--mnchen-3yb.de", "xn--MNCHEN-3ya.de", "xn--8i7caa", "xn--", "", "a..b", "127.0.0.1", "xn--mnchen-3ya.xn--a"}) {
		room: [1024]u8
		shown, is_other := url.host_shown(room[:], text)
		testing.expectf(t, !is_other && shown == text || text == "xn--mnchen-3yb.de", "%s is shown as %s", text, shown)
	}
}

@(test)
site_names_survive_anything :: proc(t: ^testing.T) {
	dice: Dice
	signs := "xn-.abz019\xC3\xBC\xD0\xB0\xE3\x83\xBC%"
	for _ in 0 ..< 20000 {
		name: [80]u8
		count := roll(&dice, len(name))
		for &c in name[:count] {
			c = signs[roll(&dice, len(signs))]
		}
		into: [url.HOST_BYTES + 1]u8
		room: [1024]u8
		if ascii, fault := url.host_ascii(into[:], string(name[:count])); fault == .None {
			url.host_shown(room[:], ascii)
		}
	}
}

// One site however its name is written: the same address, and the same cookies.
@(test)
site_names_lead_to_one_site :: proc(t: ^testing.T) {
	for c in ([][2]string {
		{"https://münchen.de/ü?ä#ö", "https://xn--mnchen-3ya.de/%C3%BC?%C3%A4#%C3%B6"}, {"https://MÜNCHEN.de:8443", "https://xn--mnchen-3ya.de:8443"},
		{"https:\\\\münchen.de\\a", "https://xn--mnchen-3ya.de/a"}, {"//münchen。de/a", "https://xn--mnchen-3ya.de/a"}, {"https://m%C3%BCnchen.de/", "https://xn--mnchen-3ya.de/"},
		{"https://ex%61mple.com/", "https://example.com/"}, {"mailto:münchen", "mailto:m%C3%BCnchen"}, {"/ü.de", "https://a/%C3%BC.de"},
	}) {
		buffer: [256]u8
		text, ok := url.resolve(buffer[:], "https://a/b", c[0])
		testing.expectf(t, ok && text == c[1], "%s leads to %s and not to %s", c[0], text, c[1])
	}
	for text in ([]string{"https://ü@a.de/", "https://a.de%2Fü.de/", "https://a%2Fb.de/", "https://a%40b.de/", "https://ü℀.de/", "https://a%zz.de/", "https://a%00.de/", "https://ü:8b/", "https://１.２/", "https://%31%2e2/"}) {
		buffer: [256]u8
		address, _ := url.resolve(buffer[:], "", text)
		_, ok := url.parse(address)
		testing.expectf(t, !ok, "%s leads to %s", text, address)
	}

	jar := new(cookie.Jar, context.temp_allocator)
	NOW :: 1_700_000_000
	first, second: [256]u8
	typed, _ := url.resolve(first[:], "", "https://münchen.de/")
	ascii, _ := url.resolve(second[:], "", "https://XN--mnchen-3ya.de/")
	a, a_ok := url.parse(typed)
	b, b_ok := url.parse(ascii)
	testing.expect(t, a_ok && b_ok && url.same_origin(a, b))
	testing.expect(t, cookie.take(jar, a, "name=value; Secure", NOW))
	for to in ([]url.Url{a, b}) {
		into: [100]u8
		testing.expect_value(t, cookie.header(jar, to, .Same_Site, NOW, into[:]), "name=value")
		testing.expect(t, cookie.same_site(a, to))
	}
	for address in ([]string{typed, ascii}) { // A policy names hosts in ASCII, and anything else in it stands for none.
		ask := csp.Ask{kind = .Address, page = "https://example.com/", address = address}
		testing.expect(t, csp.allows("script-src xn--mnchen-3ya.de", ask))
		testing.expect(t, !csp.allows("script-src münchen.de", ask))
		ask.page = typed
		testing.expect(t, csp.allows("script-src 'self'", ask))
	}
}
