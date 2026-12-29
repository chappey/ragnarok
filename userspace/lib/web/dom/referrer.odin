package dom

import "lib:net/url"
import "lib:web/html"
import "lib:web/js"

/*
What the page in a frame hears of where it was sent from, as `document.referrer`. https://w3c.github.io/webappsec-referrer-policy/
Left out: the header `Referrer-Policy`, as the program does not tell us of it, and that a <meta> which is gone still counts.
*/

REFERRER_BYTES_MOST :: 4096 // of a whole address. A longer one is cut to its origin

@(private)
Referrer_Policy :: enum u8 {
	None, // nobody has said one
	No_Referrer,
	No_Referrer_When_Downgrade,
	Same_Origin,
	Origin,
	Strict_Origin,
	Origin_When_Cross_Origin,
	Strict_Origin_When_Cross_Origin,
	Unsafe_Url,
}

@(private = "file")
policy_names := [Referrer_Policy]string {
	.None                            = "",
	.No_Referrer                     = "no-referrer",
	.No_Referrer_When_Downgrade      = "no-referrer-when-downgrade",
	.Same_Origin                     = "same-origin",
	.Origin                          = "origin",
	.Strict_Origin                   = "strict-origin",
	.Origin_When_Cross_Origin        = "origin-when-cross-origin",
	.Strict_Origin_When_Cross_Origin = "strict-origin-when-cross-origin",
	.Unsafe_Url                      = "unsafe-url",
}

@(private = "file")
policy_find :: proc "contextless" (name: string) -> Referrer_Policy {
	for known, policy in policy_names {
		if html.same(name, known) {
			return policy
		}
	}
	return .None
}

// What an <a>, a <form> or an <iframe> says itself
// https://html.spec.whatwg.org/multipage/links.html#following-hyperlinks-2
@(private)
policy_of_element :: proc "contextless" (d: ^Dom, id: Id) -> Referrer_Policy {
	n := &doc(d).nodes[id]
	if n.tag == .A || n.tag == .Area || n.tag == .Form {
		if rel, _ := attr_of(d, id, "rel"); has_word(rel, "noreferrer", folds = true) {
			return .No_Referrer
		}
	}
	if n.tag == .Form || n.tag == .Frame { // which have no such attribute
		return .None
	}
	name, _ := attr_of(d, id, "referrerpolicy")
	return policy_find(name)
}

// By the last <meta> that says one. An empty document, and one from `srcdoc`, has that of the document around it.
// https://html.spec.whatwg.org/multipage/semantics.html#meta-referrer
@(private = "file")
policy_of_document :: proc "contextless" (d: ^Dom, root: Id) -> Referrer_Policy {
	doc := doc(d)
	for root := root; root != 0; {
		policy := Referrer_Policy.None
		for at := html.following(doc, root, root); at != 0; at = html.following(doc, at, root) {
			spend(d, 1)
			if n := &doc.nodes[at]; n.kind != .Element || n.tag != .Meta || n.space != .None {
				continue
			}
			if name, _ := attr_of(d, at, "name"); !html.same(name, "referrer") {
				continue
			}
			content, _ := attr_of(d, at, "content")
			said := policy_find(content)
			switch { // the names that these had once
			case html.same(content, "never"):                   said = .No_Referrer
			case html.same(content, "default"):                 said = .Strict_Origin_When_Cross_Origin
			case html.same(content, "always"):                  said = .Unsafe_Url
			case html.same(content, "origin-when-crossorigin"): said = .Origin_When_Cross_Origin
			}
			policy = said if said != .None else policy
		}
		if policy != .None {
			return policy
		}
		f := frame_with(d, root) if root != html.ROOT else nil
		if address := document_address(d, root); f == nil || address != "about:srcdoc" && !is_blank(address) {
			break
		}
		root = owner_of(d, f.element.id)
	}
	return .Strict_Origin_When_Cross_Origin
}

/*
What a page at `address`, a string or NULL as in `frame_wants`, hears of the document `from` that sends a frame there. nil if that is
nothing. `policy` is of the element that did it. https://w3c.github.io/webappsec-referrer-policy/#determine-requests-referrer
*/
@(private)
referrer_make :: proc "contextless" (d: ^Dom, from: Id, policy: Referrer_Policy, address: Value) -> (referrer: ^js.String, ok: bool) {
	if address == js.NULL { // nobody is asked for that
		return nil, true
	}
	policy := policy if policy != .None else policy_of_document(d, from)
	from := from
	for from != html.ROOT && document_address(d, from) == "about:srcdoc" {
		f := frame_with(d, from)
		if f == nil {
			return nil, true
		}
		from = owner_of(d, f.element.id)
	}
	buffer: [url.BYTES_MOST]u8
	text := referrer_write(document_address(d, from), js.string_text(js.as_string(address), nil), policy, buffer[:]) // which is ASCII
	if text == "" {
		return nil, true
	}
	v := text_value(&d.vm, text) or_return
	return js.as_string(v), true
}

@(private = "file")
referrer_write :: proc "contextless" (from, to: string, policy: Referrer_Policy, buffer: []u8) -> string {
	source, goal := url.split(from), url.split(to)
	if source.scheme != "http" && source.scheme != "https" {
		return ""
	}
	room: [512]u8
	origin := origin_write(from, buffer)
	is_same := origin == origin_write(to, room[:])
	is_downgrade := source.scheme == "https" && goal.scheme == "http"
	is_whole: bool
	switch policy {
	case .No_Referrer:                return ""
	case .Unsafe_Url:                 is_whole = true
	case .Origin:
	case .Origin_When_Cross_Origin:   is_whole = is_same
	case .No_Referrer_When_Downgrade:
		if is_downgrade {
			return ""
		}
		is_whole = true
	case .Same_Origin:
		if !is_same {
			return ""
		}
		is_whole = true
	case .Strict_Origin, .Strict_Origin_When_Cross_Origin, .None:
		if is_downgrade {
			return ""
		}
		is_whole = is_same && policy != .Strict_Origin
	}
	// https://w3c.github.io/webappsec-referrer-policy/#strip-url: without a name, a password and a fragment
	rest := without_fragment(from)[len(source.scheme) + len("://") + len(source.authority):]
	if !is_whole || len(origin) + len(rest) > REFERRER_BYTES_MOST {
		rest = "/"
	}
	return string(buffer[:len(origin) + copy(buffer[len(origin):], rest)])
}
