#+vet !unused-procedures
package dom

import "lib:checksum"
import "lib:web/csp"
import "lib:web/html"
import "lib:web/js"
import "lib:web/page"

/*
A <style type=module specifier="name">: its text is a CSS module that the name means from then on, as if an import map said so. It is not
a sheet of the page, until a script or a <link import> takes it as one.
https://github.com/MicrosoftEdge/MSEdgeExplainers/blob/main/ShadowDOM/explainer.md

What counts is how the element was when the parser was through with it. Later changes of its text or its attributes do nothing, and no
script can make such an element. The policy of the page has to allow it both as a style and as a script.
(Limits: 64 in a page, and none in a frame.)
*/

@(private)
STYLE_MODULES_MOST :: 64 // our choice

// Whether an element that the parser has made is one, or was one when that was so
@(private)
style_is_module :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	ref := html.ref_of(doc(d), id)
	for one in d.style_modules[:d.style_module_count] {
		if one == ref {
			return true
		}
	}
	return false
}

// Whether what is in a <style> counts as a sheet of the page
@(private)
style_counts :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	return page.style_is_css(doc(d), id) && !style_is_module(d, id)
}

// The parser is through with an element. In a native.
@(private)
style_module_came :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	vm := &d.vm
	if n := &doc(d).nodes[id]; n.kind != .Element || n.tag != .Style || n.space != .None || !is_in_page(d, id) {
		return true
	}
	if type, _ := attr_of(d, id, "type"); !html.same(type, "module") || d.style_module_count == STYLE_MODULES_MOST {
		return true
	}
	d.style_modules[d.style_module_count] = html.ref_of(doc(d), id)
	d.style_module_count += 1
	said, _ := attr_of(d, id, "specifier")
	if said == "" || !name_fits(said) {
		return true
	}
	name := js.keep(vm, text_value(vm, said) or_return)
	source := js.keep(vm, text_in(d, id, only_own = true) or_return)
	taken := 0
	text := text_take(d, js.as_string(source), &taken) or_return
	if !policy_allows(d, .Style, id, text) || !policy_allows(d, .Inline, id, text) {
		say(d, "The site does not allow a style module that stands in this page")
		return script_lose(d, id)
	}
	address := js.keep(vm, blob_address_new(d) or_return)
	if is_new := import_name_add(d, name, address) or_return; !is_new {
		return true // the name has a meaning already
	}
	whole := js.string_text(js.as_string(address), nil) // which is ASCII
	at := module_add(d, whole, {hash = checksum.fnv64a(whole), type = .Css, state = .Asked, nonce = nonce_of(d, id)})
	if at != 0 {
		module_read(d, int(at), text, whole)
	}
	return true
}

// `is_allowed`, or what the page itself says in a <meta> if the program has no say in it
@(private = "file")
policy_allows :: proc "contextless" (d: ^Dom, kind: csp.Kind, id: Id, text: string) -> bool {
	if d.hooks.allows != nil {
		return is_allowed(d, kind, id, text)
	}
	doc := doc(d)
	nonce, _ := attr_of(d, id, "nonce")
	for at := doc.nodes[doc.head].first if doc.head != 0 else 0; at != 0; at = doc.nodes[at].next {
		spend(d, 1)
		if doc.nodes[at].kind != .Element || doc.nodes[at].tag != .Meta {
			continue
		}
		if what, _ := attr_of(d, at, "http-equiv"); !html.same(what, "content-security-policy") {
			continue
		}
		if policy, _ := attr_of(d, at, "content"); !csp.allows(policy, {kind = kind, page = d.address, text = text, nonce = nonce}, in_page = true) {
			return false
		}
	}
	return true
}
