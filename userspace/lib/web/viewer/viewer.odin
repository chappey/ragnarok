#+vet !unused-procedures
/*
What a server sent, as the HTML of a page: that itself, or one that is made here to show a text, a picture or a feed.

Whether scripts may run in it is said here as well, and only by where it comes from: `is_site`. What is made here can have
in it what strangers wrote, such as the entries of a feed or the source of a page, so it never has scripts, and no filter
has to find them. Services 93
*/
// [doc:services/93#93]
package viewer

import "lib:encoding/charset"
import "lib:strings"
import "lib:web/feed"
import "lib:web/html"

Type :: enum u8 {
	Unknown,
	Html,
	Xml, // it may be a feed
	Text,
	Css,
	Picture,
	Font,
	Script,
	Other,
}

Writer :: struct {
	into:  []u8,
	count: int,
}

put :: proc "contextless" (w: ^Writer, texts: ..string) {
	for text in texts {
		w.count += copy(w.into[w.count:], text)
	}
}

// Text that means nothing else, also in an attribute with double quotes
put_html :: proc "contextless" (w: ^Writer, text: string) {
	from := 0
	for c, i in transmute([]u8)text {
		name := "&amp;" if c == '&' else "&lt;" if c == '<' else "&quot;" if c == '"' else ""
		if name != "" {
			put(w, text[from:i], name)
			from = i + 1
		}
	}
	put(w, text[from:])
}

// What the server says it is. [spec:rfc-9110#8.3]
type_read :: proc "contextless" (value: string) -> (type: Type, said: charset.Encoding) {
	kind := value
	for i in 0 ..< len(value) {
		if value[i] == ';' || value[i] == ' ' {
			kind = value[:i]
			break
		}
	}
	said = html.charset_in(value)
	switch {
	case value == "": type = .Unknown
	case strings.equal_fold(kind, "text/html"), strings.equal_fold(kind, "application/xhtml+xml"): type = .Html
	case strings.equal_fold(kind, "text/css"): type = .Css
	case strings.starts_fold(kind, "image/"): type = .Picture
	case strings.ends_fold(kind, "xml"): type = .Xml
	case strings.ends_fold(kind, "javascript"), strings.ends_fold(kind, "ecmascript"): type = .Script
	case strings.starts_fold(kind, "text/"), strings.equal_fold(kind, "application/json"): type = .Text
	case: type = .Other
	}
	return
}

// What it is, also if the server did not say so clearly. `start` is its first bytes.
type_found :: proc "contextless" (type: Type, start: []u8) -> Type {
	if type != .Unknown && type != .Xml && type != .Css {
		return type
	}
	start := string(start[:min(len(start), 4096)])
	if feed.is_feed(transmute([]u8)start) {
		return .Xml
	}
	return .Html if type != .Css && (strings.find_fold(start, "<html") >= 0 || strings.find_fold(start, "<!doctype html") >= 0) else .Text
}

// An answer of a server, or a file
Answer :: struct {
	type:      Type, // as the server said
	charset:   charset.Encoding,
	address:   string, // where it is from
	count:     int, // bytes
	is_source: bool, // it is to be shown as a text
	is_web:    bool, // a site has sent it
	// All of it in a row, at a place of `into` from page_of
	read:      proc "contextless" (user_ptr: rawptr, at: int) -> []u8,
	user_ptr:  rawptr,
}

/*
The bytes of the page, in `into`.

`is_site`: a site has sent exactly these as HTML, so the user may let its scripts run. Not what only looks like HTML, and not
a file from the disk: that has no site to keep a choice for, and nobody can say who wrote it. Security 3.22
*/
// [doc:security#3]
page_of :: proc "contextless" (a: Answer, into: []u8) -> (data: []u8, said: charset.Encoding, is_site: bool) {
	type := a.type if !a.is_source else .Text
	if type != .Text && a.count <= len(into) {
		type = type_found(type, a.read(a.user_ptr, 0))
	}
	w := Writer{into = into}
	#partial switch type {
	case .Html: return a.read(a.user_ptr, 0), a.charset, a.type == .Html && a.is_web
	case .Xml: // the feed at the end, and the page in front of it
		from := len(into) - a.count
		if from < a.count {
			from = len(into) / 2 // the rest of it is left out
		}
		source := a.read(a.user_ptr, from) if len(into) - from >= a.count else nil
		count, _ := feed.page_make(source, into[:from])
		return into[:count], a.charset, false
	case .Picture:
		put(&w, "<!DOCTYPE html><title>")
		put_html(&w, a.address)
		put(&w, "</title><body style=\"margin:0\"><img src=\"")
		put_html(&w, a.address)
		put(&w, "\">")
		return into[:w.count], .Utf8, false
	}
	// https://html.spec.whatwg.org/multipage/parsing.html#parsing-main-inbody: nothing ends a <plaintext>
	put(&w, "<!DOCTYPE html><title>", "Source of " if a.is_source else "")
	put_html(&w, a.address)
	put(&w, "</title><style>plaintext{white-space:pre-wrap;margin:0}</style><plaintext>")
	if w.count + a.count > len(into) {
		return into[:w.count], .Utf8, false
	}
	return into[:w.count + len(a.read(a.user_ptr, w.count))], a.charset, false
}
