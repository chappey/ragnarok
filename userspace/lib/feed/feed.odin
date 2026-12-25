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
Reader :: struct {
	data: string,
	at:   int,
}

@(private)
Writer :: struct {
	into:  []u8,
	count: int,
	full:  bool,
}

@(private)
Kind :: enum u8 {
	End,
	Open, // `alone`: it is closed at once
	Close,
	Text, // with references
	Plain, // CDATA
}

@(private)
Token :: struct {
	kind:  Kind,
	alone: bool,
	name:  string, // without what is in front of a colon
	space: string, // that
	attrs: string,
	text:  string,
	whole: string, // of an element, everything in it as it stands. `text` is only its first piece that is not blank
}

// Whether the first element is one of a feed.
is_feed :: proc "contextless" (data: []u8) -> bool {
	r := Reader{string(data[:min(len(data), 8192)]), 0}
	for {
		t := next(&r)
		#partial switch t.kind {
		case .End:  return false
		case .Open: return t.name == "rss" || t.name == "feed" || t.name == "RDF"
		}
	}
}

// Writes the page. False if there was no room for all of it.
page_make :: proc "contextless" (data: []u8, into: []u8) -> (count: int, ok: bool) {
	r := Reader{string(data), 0}
	w := Writer{into = into}
	parts: [Part]Token // what the entry says, still as it stands in the feed
	kinds: [Part]string // the attribute `type`
	links: string
	in_entry, begun, atom := false, false, false
	put(&w, "<!DOCTYPE html>")
	for !w.full {
		t := next(&r)
		if t.kind == .End {
			break
		}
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
			parts, kinds, links, in_entry = {}, {}, "", !t.alone
			continue
		}
		atom ||= t.name == "feed"
		part := part_of(t)
		if part == .None {
			if t.name == "image" || t.name == "textInput" || t.name == "textinput" || t.name == "author" || t.name == "source" {
				skip(&r, t) // they have titles and links of their own
			}
			continue
		}
		if part == .Link {
			// https://www.rfc-editor.org/rfc/rfc4287.html#section-4.2.7
			if href, has := attr(t.attrs, "href"); has {
				rel, named := attr(t.attrs, "rel")
				if (!named || rel == "alternate") && links == "" {
					links = href
				}
				skip(&r, t)
				continue
			}
		}
		type, typed := attr(t.attrs, "type")
		if !typed && atom && t.space == "" {
			type = "text" // https://www.rfc-editor.org/rfc/rfc4287.html#section-3.1.1
		}
		content := inside(&r, t)
		if type == "xhtml" {
			content.text = content.whole
		}
		if parts[part].text == "" {
			parts[part], kinds[part] = content, type
			if part == .Link && links == "" {
				links = trim(content.text)
			}
			if part == .Guid && links == "" { // https://www.rssboard.org/rss-specification#ltguidgtSubelementOfLtitemgt
				if permanent, _ := attr(t.attrs, "isPermaLink"); permanent != "false" && starts(trim(content.text), "http") {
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
part_of :: proc "contextless" (t: Token) -> Part {
	if t.space != "" && t.space != "content" && t.space != "dc" && t.space != "atom" {
		return .None
	}
	switch t.name {
	case "title":                                 return .Title if t.space == "" else .None
	case "link":                                  return .Link if t.space == "" else .None // atom:link in RSS leads to the feed itself
	case "pubDate", "published", "date", "updated": return .Date
	case "description", "summary", "subtitle":    return .Short
	case "content", "encoded":                    return .Text
	case "guid":                                  return .Guid
	}
	return .None
}

@(private)
head_put :: proc "contextless" (w: ^Writer, parts: ^[Part]Token, kinds: ^[Part]string) {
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
entry_put :: proc "contextless" (w: ^Writer, parts: ^[Part]Token, kinds: ^[Part]string, link: string) {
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
words_put :: proc "contextless" (w: ^Writer, element: Token, type: string) {
	if type == "text" {
		content_put(w, element, type)
		return
	}
	r := Reader{element.whole, 0}
	for t in piece_next(&r, type == "xhtml") {
		piece_words_put(w, t)
	}
}

@(private)
piece_words_put :: proc "contextless" (w: ^Writer, t: Token) {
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
content_put :: proc "contextless" (w: ^Writer, element: Token, type: string) {
	if type == "xhtml" {
		put(w, element.whole)
		return
	}
	r := Reader{element.whole, 0}
	for t in piece_next(&r, false) {
		piece_put(w, t, type == "text" || type == "text/plain")
	}
}

@(private)
piece_put :: proc "contextless" (w: ^Writer, t: Token, plain: bool) {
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

// One byte of a text, with the references of XML taken away. Others stay for the reader of HTML.
// https://www.w3.org/TR/xml/#sec-predefined-ent
@(private)
byte_of :: proc "contextless" (t: Token, at: int) -> (c: u8, size: int) {
	if at >= len(t.text) {
		return 0, 0
	}
	c = t.text[at]
	if c != '&' || t.kind == .Plain {
		return c, 1
	}
	rest := t.text[at:]
	@(static, rodata) NAMES := [?]struct {
		name: string,
		c:    u8,
	}{{"&lt;", '<'}, {"&gt;", '>'}, {"&amp;", '&'}, {"&quot;", '"'}, {"&apos;", '\''}, {"&#60;", '<'}, {"&#62;", '>'}, {"&#38;", '&'}, {"&#x3C;", '<'}, {"&#x3c;", '<'}, {"&#x3E;", '>'}, {"&#x3e;", '>'}, {"&#x26;", '&'}}
	for n in NAMES {
		if starts(rest, n.name) {
			return n.c, len(n.name)
		}
	}
	return c, 1
}

// -- XML --

// https://www.w3.org/TR/xml/#sec-starttags and #syntax. Comments, declarations and instructions are skipped.
@(private)
next :: proc "contextless" (r: ^Reader) -> (t: Token) {
	for {
		if r.at >= len(r.data) {
			return {}
		}
		rest := r.data[r.at:]
		if rest[0] != '<' {
			end := find(rest, "<", 0)
			t.kind, t.text = .Text, rest[:end]
			r.at += end
			return
		}
		switch {
		case starts(rest, "<!--"): r.at += min(find(rest, "-->", 4) + 3, len(rest))
		case starts(rest, "<![CDATA["):
			end := find(rest, "]]>", 9)
			t.kind, t.text = .Plain, rest[min(9, end):end]
			r.at += min(end + 3, len(rest))
			return
		case starts(rest, "<?"): r.at += min(find(rest, "?>", 2) + 2, len(rest))
		case starts(rest, "<!"):
			depth := 0 // a DOCTYPE can have declarations of its own in [ ]
			i := 2
			for ; i < len(rest); i += 1 {
				if rest[i] == '[' {
					depth += 1
				} else if rest[i] == ']' {
					depth -= 1
				} else if rest[i] == '>' && depth <= 0 {
					break
				}
			}
			r.at += min(i + 1, len(rest))
		case:
			end, quote := 1, u8(0)
			for ; end < len(rest); end += 1 {
				c := rest[end]
				if quote != 0 {
					quote = 0 if c == quote else quote
				} else if c == '"' || c == '\'' {
					quote = c
				} else if c == '>' {
					break
				}
			}
			r.at += min(end + 1, len(rest))
			tag := rest[1:end]
			t.kind = .Open
			if tag != "" && tag[0] == '/' {
				t.kind, tag = .Close, tag[1:]
			} else if tag != "" && tag[len(tag) - 1] == '/' {
				t.alone, tag = true, tag[:len(tag) - 1]
			}
			stop := 0
			for stop < len(tag) && tag[stop] > ' ' {
				if tag[stop] == ':' && t.space == "" {
					t.space = tag[:stop]
				}
				stop += 1
			}
			t.name, t.attrs = tag[:stop], tag[stop:]
			if t.space != "" {
				t.name = t.name[len(t.space) + 1:]
			}
			return
		}
	}
}

// The next piece of the text of an element: "]]>" splits CDATA, and there can be comments. What is in elements within it
// only counts if `deep`. https://www.w3.org/TR/xml/#sec-cdata-sect
@(private)
piece_next :: proc "contextless" (r: ^Reader, deep: bool) -> (t: Token, ok: bool) {
	for {
		t = next(r)
		#partial switch t.kind {
		case .End: return t, false
		case .Open:
			if !deep {
				skip(r, t)
			}
		case .Text, .Plain: return t, true
		}
	}
}

// What is in an element, up to its end.
@(private)
inside :: proc "contextless" (r: ^Reader, open: Token) -> (content: Token) {
	content.kind = .Text
	if open.alone {
		return
	}
	from, depth := r.at, 1
	for {
		before := r.at
		t := next(r)
		#partial switch t.kind {
		case .End:
			content.whole = r.data[from:]
			return
		case .Open: depth += 0 if t.alone else 1
		case .Close:
			depth -= 1
			if depth == 0 {
				content.whole = r.data[from:before]
				return
			}
		case .Text, .Plain:
			if depth == 1 && trim(content.text) == "" {
				content.text, content.kind = t.text, t.kind
			}
		}
	}
}

@(private)
skip :: proc "contextless" (r: ^Reader, open: Token) {
	inside(r, open)
}

// The value as it stands there.
@(private)
attr :: proc "contextless" (attrs, name: string) -> (value: string, ok: bool) {
	for at := 0; at < len(attrs); {
		for at < len(attrs) && attrs[at] <= ' ' {
			at += 1
		}
		from := at
		for at < len(attrs) && attrs[at] != '=' && attrs[at] > ' ' {
			at += 1
		}
		key := attrs[from:at]
		for at < len(attrs) && (attrs[at] <= ' ' || attrs[at] == '=') {
			at += 1
		}
		if at >= len(attrs) {
			return
		}
		quote := attrs[at]
		if quote != '"' && quote != '\'' {
			at += 1
			continue
		}
		at += 1
		from = at
		for at < len(attrs) && attrs[at] != quote {
			at += 1
		}
		if key == name {
			return attrs[from:at], true
		}
		at += 1
	}
	return
}

// -- Helpers --

@(private)
starts :: proc "contextless" (text, with: string) -> bool {
	return len(text) >= len(with) && text[:len(with)] == with
}

// Where it is, or the end
@(private)
find :: proc "contextless" (text, what: string, from: int) -> int {
	for i := from; i + len(what) <= len(text); i += 1 {
		if text[i:][:len(what)] == what {
			return i
		}
	}
	return len(text)
}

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
