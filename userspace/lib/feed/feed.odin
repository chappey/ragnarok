#+vet !unused-procedures
/*
News that sites offer as a list for programs, made into a page. Services 65

RSS 2.0, of 2009                   https://www.rssboard.org/rss-specification
Atom, RFC 4287 of December 2005    https://www.rfc-editor.org/rfc/rfc4287.html
XML 1.0, for as much as they need  https://www.w3.org/TR/xml/

The title, link, date and text of the feed and of each entry. Left out: everything else in them, such as pictures and
sounds that are attached; xml:base; and all of XML that comes before the first element, but for skipping it. What is
wrong in it is skipped as well. What an entry says is HTML, and goes to the page as it is: whoever shows the page has
no scripts.
*/
package feed

import "lib:xml"

// The parts of an entry, or of the whole feed
@(private)
Part :: enum u8 {
	None,
	Title,
	Link,
	Date,
	Short,
	Text,
	Guid,
}

@(private)
Writer :: struct {
	into:  []u8,
	count: int,
	full:  bool,
}

@(private)
Content :: struct {
	whole: string, // of an element, everything in it as it stands
	text:  string, // the first piece of that which is not blank
}

// Whether the first element is one of a feed.
is_feed :: proc "contextless" (data: []u8) -> bool {
	s := xml.Scanner{text = string(data[:min(len(data), 8192)])}
	for t in xml.token_next(&s) {
		if t.kind == .Open {
			return t.name == "rss" || t.name == "feed" || t.name == "RDF"
		}
	}
	return false
}

// Writes the page. False if there was no room for all of it.
page_make :: proc "contextless" (data: []u8, into: []u8) -> (count: int, ok: bool) {
	s := xml.Scanner{text = string(data)}
	w := Writer{into = into}
	parts: [Part]Content // what the entry says, still as it stands in the feed
	kinds: [Part]string // the attribute `type`
	links: string
	own: string // the prefix that all elements of Atom have here, or none
	in_entry, begun, atom := false, false, false
	put(&w, "<!DOCTYPE html>")
	for !w.full {
		t := xml.token_next(&s) or_break
		if t.kind == .Close {
			if in_entry && (t.name == "item" || t.name == "entry") {
				entry_put(&w, &parts, &kinds, links)
				parts, kinds, links, in_entry = {}, {}, "", false
			}
			continue
		}
		if t.kind != .Open {
			continue
		}
		if t.name == "item" || t.name == "entry" {
			if !begun {
				head_put(&w, &parts, &kinds)
				begun = true
			}
			parts, kinds, links, in_entry = {}, {}, "", !t.is_empty
			continue
		}
		if t.name == "feed" {
			atom, own = true, t.prefix
		}
		prefix := t.prefix if t.prefix != own else ""
		part := part_of(prefix, t.name)
		if part == .None {
			if t.name == "image" || t.name == "textInput" || t.name == "textinput" || t.name == "author" || t.name == "source" {
				inside(&s, t) // they have titles and links of their own
			}
			continue
		}
		if part == .Link {
			// https://www.rfc-editor.org/rfc/rfc4287.html#section-4.2.7
			if href, has := xml.attribute(t.attributes, "href"); has {
				rel, named := xml.attribute(t.attributes, "rel")
				if (!named || rel == "alternate") && links == "" {
					links = href
				}
				inside(&s, t)
				continue
			}
		}
		type, typed := xml.attribute(t.attributes, "type")
		if !typed && atom && prefix == "" {
			type = "text" // https://www.rfc-editor.org/rfc/rfc4287.html#section-3.1.1
		}
		content := inside(&s, t)
		if type == "xhtml" {
			content.text = content.whole
		}
		if parts[part].text == "" {
			parts[part], kinds[part] = content, type
			if part == .Link && links == "" {
				links = trim(content.text)
			}
			if part == .Guid && links == "" { // https://www.rssboard.org/rss-specification#ltguidgtSubelementOfLtitemgt
				if permanent, _ := xml.attribute(t.attributes, "isPermaLink"); permanent != "false" && xml.begins(trim(content.text), "http") {
					links = trim(content.text)
				}
			}
		}
	}
	if in_entry {
		entry_put(&w, &parts, &kinds, links)
	}
	if !begun {
		head_put(&w, &parts, &kinds)
	}
	return w.count, !w.full
}

@(private)
part_of :: proc "contextless" (prefix, name: string) -> Part {
	if prefix != "" && prefix != "content" && prefix != "dc" && prefix != "atom" {
		return .None
	}
	switch name {
	case "title":                                 return .Title if prefix == "" else .None
	case "link":                                  return .Link if prefix == "" else .None // atom:link in RSS leads to the feed itself
	case "pubDate", "published", "date", "updated": return .Date
	case "description", "summary", "subtitle":    return .Short
	case "content", "encoded":                    return .Text
	case "guid":                                  return .Guid
	}
	return .None
}

@(private)
head_put :: proc "contextless" (w: ^Writer, parts: ^[Part]Content, kinds: ^[Part]string) {
	put(w, "<title>")
	words_put(w, parts[.Title], kinds[.Title])
	put(w, "</title><style>body{max-width:44em;margin:1.5em auto;padding:0 1em;line-height:1.5}h2{font-size:1.2em;margin:1.6em 0 0}",
	    ".when{color:#767676;font-size:.85em;margin:.2em 0}img{max-width:100%;height:auto}</style><h1>")
	words_put(w, parts[.Title], kinds[.Title])
	put(w, "</h1>")
	if parts[.Short].text != "" {
		put(w, "<p>")
		content_put(w, parts[.Short], kinds[.Short])
	}
}

@(private)
entry_put :: proc "contextless" (w: ^Writer, parts: ^[Part]Content, kinds: ^[Part]string, link: string) {
	before := w.count
	put(w, "<article><h2>")
	if link != "" {
		put(w, "<a href=\"")
		for c in transmute([]u8)link { // references in it stay as they are
			switch c {
			case '"', '<', '>':
			case: byte_put(w, c)
			}
		}
		put(w, "\">")
	}
	if parts[.Title].text != "" {
		words_put(w, parts[.Title], kinds[.Title])
	} else {
		put(w, "Untitled")
	}
	put(w, "</a></h2>" if link != "" else "</h2>")
	if parts[.Date].text != "" {
		put(w, "<p class=when>")
		words_put(w, parts[.Date], kinds[.Date])
		put(w, "</p>")
	}
	which := Part.Text if parts[.Text].text != "" else .Short
	put(w, "<div>")
	content_put(w, parts[which], kinds[which])
	put(w, "</div></article>")
	if w.full { // all of an entry or nothing
		w.count = before
	}
}

// A title or a date: words without tags. References count once more, as many feeds write them twice.
@(private)
words_put :: proc "contextless" (w: ^Writer, element: Content, type: string) {
	if type == "text" {
		content_put(w, element, type)
		return
	}
	s := xml.Scanner{text = element.whole}
	for t in piece_next(&s, type == "xhtml") {
		piece_words_put(w, t)
	}
}

@(private)
piece_words_put :: proc "contextless" (w: ^Writer, t: xml.Token) {
	for at := 0; at < len(t.text); {
		c, size := byte_of(t, at)
		at += size
		if size == 0 {
			break
		}
		next, _ := byte_of(t, at)
		if c == '<' && next != '/' && (next | 0x20 < 'a' || next | 0x20 > 'z') { // no tag
			put(w, "&lt;")
			continue
		}
		if c == '<' {
			// A tag in a title is of no use, and <b>, <i> and <em> are all that there are
			end := at
			for end < len(t.text) && end - at < 200 {
				d, more := byte_of(t, end)
				end += max(more, 1)
				if d == '>' {
					break
				}
			}
			at = end
			continue
		}
		byte_put(w, c)
	}
}

// https://www.rfc-editor.org/rfc/rfc4287.html#section-3.1.1. In RSS it always is HTML
@(private)
content_put :: proc "contextless" (w: ^Writer, element: Content, type: string) {
	if type == "xhtml" {
		put(w, element.whole)
		return
	}
	s := xml.Scanner{text = element.whole}
	for t in piece_next(&s, false) {
		piece_put(w, t, type == "text" || type == "text/plain")
	}
}

@(private)
piece_put :: proc "contextless" (w: ^Writer, t: xml.Token, plain: bool) {
	for at := 0; at < len(t.text); {
		c, size := byte_of(t, at)
		if size == 0 {
			break
		}
		at += size
		if plain && c == '<' {
			put(w, "&lt;")
		} else if plain && c == '&' {
			put(w, "&amp;")
		} else {
			byte_put(w, c)
		}
	}
}

// One byte of a text, with the references to ASCII taken away. Others stay for the reader of HTML.
@(private)
byte_of :: proc "contextless" (t: xml.Token, at: int) -> (c: u8, size: int) {
	if at >= len(t.text) {
		return 0, 0
	}
	if t.text[at] == '&' && !t.is_raw {
		if meant, bytes := xml.reference_read(t.text[at:]); bytes > 0 && meant < 0x80 {
			return u8(meant), bytes
		}
	}
	return t.text[at], 1
}

// -- What is in an element --

// The next piece of the text of an element: "]]>" splits CDATA, and there can be comments. What is in elements within it
// only counts if `deep`. https://www.w3.org/TR/xml/#sec-cdata-sect
@(private)
piece_next :: proc "contextless" (s: ^xml.Scanner, deep: bool) -> (t: xml.Token, ok: bool) {
	for {
		t = xml.token_next(s) or_return
		if t.kind == .Text {
			return t, true
		}
		if t.kind == .Open && !deep {
			inside(s, t)
		}
	}
}

// All of it, and moves on behind its end.
@(private)
inside :: proc "contextless" (s: ^xml.Scanner, open: xml.Token) -> (content: Content) {
	if open.is_empty {
		return
	}
	from, depth := s.at, 1
	for {
		before := s.at
		t, ok := xml.token_next(s)
		if !ok {
			content.whole = s.text[from:]
			return
		}
		switch t.kind {
		case .Open: depth += 0 if t.is_empty else 1
		case .Close:
			depth -= 1
			if depth == 0 {
				content.whole = s.text[from:before]
				return
			}
		case .Text:
			if depth == 1 && trim(content.text) == "" {
				content.text = t.text
			}
		}
	}
}

// -- Helpers --

@(private)
trim :: proc "contextless" (text: string) -> string {
	first, end := 0, len(text)
	for first < end && text[first] <= ' ' {
		first += 1
	}
	for end > first && text[end - 1] <= ' ' {
		end -= 1
	}
	return text[first:end]
}

@(private)
byte_put :: proc "contextless" (w: ^Writer, c: u8) {
	if w.count == len(w.into) {
		w.full = true
		return
	}
	w.into[w.count] = c
	w.count += 1
}

@(private)
put :: proc "contextless" (w: ^Writer, texts: ..string) {
	for text in texts {
		for c in transmute([]u8)text {
			byte_put(w, c)
		}
	}
}
