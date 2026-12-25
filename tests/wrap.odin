package tests

import "core:strings"
import "core:testing"
import "lib:wrap"

// Whether scripts may run in a page is said by where it comes from, and not by what is in it.
@(test)
wrap_says_who_may_have_scripts :: proc(t: ^testing.T) {
	SCRIPT :: "<!DOCTYPE html><html><script>alert(1)</script><p onclick=alert(2)><a href=javascript:alert(3)>x</a>"
	RSS :: "<?xml version='1.0'?><rss version='2.0'><channel><title>T</title><item><title>E</title><description><![CDATA[" + SCRIPT + "]]></description></item></channel></rss>"
	ATOM :: "<?xml version='1.0'?><feed xmlns='http://www.w3.org/2005/Atom'><title>T</title><entry><title>E</title><content type='xhtml'><div><script>alert(1)</script></div></content></entry></feed>"
	File :: struct {
		text: string,
		into: []u8,
	}
	into := make([]u8, 1 << 16)
	defer delete(into)
	for text in ([?]string{SCRIPT, RSS, ATOM, "", "alert(1)"}) {
		for type in wrap.Type {
			for bits in 0 ..< 4 {
				is_source, is_web := bits & 1 != 0, bits & 2 != 0
				f := File{text, into}
				read :: proc "contextless" (user_ptr: rawptr, at: int) -> []u8 {
					f := (^File)(user_ptr)
					return f.into[at:][:copy(f.into[at:], f.text)]
				}
				data, _, is_site := wrap.page_of({type, .Utf8, "https://example.org/<script>alert(1)</script>", len(text), is_source, is_web, read, &f}, into)
				testing.expectf(t, is_site == (type == .Html && is_web && !is_source), "%v, source %v, web %v: %v", type, is_source, is_web, is_site)
				testing.expect(t, !is_site || string(data) == text)
				if type == .Xml && !is_source && text == RSS {
					testing.expect(t, strings.contains(string(data), "<script>alert(1)"), "the feed is not shown as a page")
				}
			}
		}
	}
}
