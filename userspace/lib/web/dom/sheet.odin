#+vet !unused-procedures
package dom

import "lib:strings"
import "lib:web/css"
import "lib:web/html"
import "lib:web/js"

/*
Style sheets as objects: `sheet` of a <style> or a <link>, `new CSSStyleSheet()`, `document.adoptedStyleSheets`, and the rules
in them. https://drafts.csswg.org/cssom/#css-style-sheets

A sheet is a list of rules, and a rule is its text: nothing here knows what they mean. Many sites put all their rules in with
`insertRule`, one after the other. Once a script has changed a sheet, or asked for a rule that it could change, that list
counts and no longer what the page says, so whoever gives the sheets of a page to lib:web/css has to ask `sheet_give` for each and
`adopted_give` at the end. That can happen in the middle of a script, so neither makes anything in the VM.

Left out: `StyleSheetList` and `CSSRuleList` as classes (scripts get arrays, and that of the rules follows the sheet), `@import`
in a sheet that a script made, changes of a list of media, and rules in the block of a style rule.
*/

// The slots of a sheet, and of a rule, which is one with a text
@(private)
K_KIDS, K_LIST, K_OWNER, K_SHEET, K_TEXT, K_STYLE, K_MEDIA, K_DISABLED, K_CHANGED, K_HREF, K_SERIAL :: 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10
/*
K_KIDS:  its rules, or UNDEFINED if nobody has asked yet. Each is a Rule or, before anybody wants it as such, only its text
K_LIST:  the same as Rules, for scripts, or UNDEFINED
K_OWNER: of a sheet its element, or NULL if a script has made it. Of a rule the one around it, or NULL
K_SHEET: of a rule
K_TEXT:  of a rule: a string if it is ASCII, or a buffer with UTF-8
K_STYLE: of a rule: the object for its declarations, or NULL
K_SERIAL: of a sheet: another number after each change to it
*/

Sheet_State :: enum u8 {
	None, // it is not there, or not yet
	Foreign, // another site sent it, and does not let the page read it
	There,
}

@(private = "file")
Rule_Kind :: enum i32 {Other, Style, Media, Supports, Keyframes, Keyframe, Font_Face, Import, Container, Layer}

@(private = "file", rodata)
RULE_CLASSES := [Rule_Kind]Interface {
	.Other = .Css_Rule, .Style = .Css_Style_Rule, .Media = .Css_Media_Rule, .Supports = .Css_Supports_Rule, .Keyframes = .Css_Keyframes_Rule,
	.Keyframe = .Css_Keyframe_Rule, .Font_Face = .Css_Font_Rule, .Import = .Css_Import_Rule, .Container = .Css_Container_Rule, .Layer = .Css_Layer_Rule,
}

// https://drafts.csswg.org/cssom/#dom-cssrule-type
@(private = "file", rodata)
RULE_TYPES := [Rule_Kind]i32{.Other = 0, .Style = 1, .Media = 4, .Supports = 12, .Keyframes = 7, .Keyframe = 8, .Font_Face = 5, .Import = 3, .Container = 0, .Layer = 0}

@(private = "file")
serial_next :: proc "contextless" (d: ^Dom) -> Value {
	d.sheet_serial += 1
	return js.int_value(d.sheet_serial)
}

@(private)
sheets_mark :: proc "contextless" (d: ^Dom) {
	js.vm_mark(&d.vm, d.sheet_list)
	js.vm_mark(&d.vm, d.adopted)
}

// -- Texts --

// Of a rule, or of what stands for one in a list. It makes nothing in the VM.
@(private = "file")
rule_text :: proc "contextless" (v: Value) -> string {
	v := v
	if h, is_rule := host_in(v, .Rule); is_rule {
		v = slot(h, K_TEXT)^
	}
	if js.is_string(v) {
		return js.string_text(js.as_string(v), nil)
	}
	bytes, _ := js.vm_bytes(v)
	return string(bytes)
}

@(private = "file")
rule_parts :: proc "contextless" (v: Value) -> css.Rule_Text {
	text := rule_text(v)
	r, _ := css.rule_next(&text)
	return r
}

// To close the blocks that the end of a sheet has left open
@(private = "file", rodata)
ENDS := "}}}}}}}}"

// Puts texts together to one that `rule_text` can read. None of them may be in the VM if nobody keeps it.
@(private = "file")
text_join :: proc "contextless" (vm: ^VM, parts: ..string) -> (v: Value, ok: bool) {
	size := 0
	for part in parts {
		size += len(part)
	}
	js.burn(vm, size >> 6) or_return
	b := js.vm_new_buffer(vm, size) or_return
	count := 0
	for part in parts {
		count += copy(b.bytes[count:b.length], part)
	}
	return js.keep(vm, js.object_value(b)), true
}

@(private = "file")
starts :: proc "contextless" (text, name: string) -> bool {
	return len(text) >= len(name) && html.same(text[:len(name)], name) && (len(text) == len(name) || !is_name(text[len(name)]))
}

@(private = "file")
is_name :: proc "contextless" (c: u8) -> bool {
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_' || c >= 0x80
}

@(private = "file")
rule_kind :: proc "contextless" (r: ^css.Rule_Text, parent: Rule_Kind) -> Rule_Kind {
	if parent == .Keyframes {
		return .Keyframe
	}
	if r.head == "" || r.head[0] != '@' {
		return .Style
	}
	name := r.head[1:]
	switch {
	case starts(name, "media"):               return .Media
	case starts(name, "supports"):            return .Supports
	case starts(name, "keyframes"), starts(name, "-webkit-keyframes"): return .Keyframes
	case starts(name, "font-face"):           return .Font_Face
	case starts(name, "import"):              return .Import
	case starts(name, "container"):           return .Container
	case starts(name, "layer") && r.has_block: return .Layer
	}
	return .Other
}

@(private = "file")
kind_of :: proc "contextless" (h: ^js.Host) -> Rule_Kind {
	return Rule_Kind(int_of(h, K_MEDIA)) if what_of(h) == .Rule else .Other
}

@(private = "file")
has_rules :: proc "contextless" (kind: Rule_Kind) -> bool {
	#partial switch kind {
	case .Media, .Supports, .Keyframes, .Container, .Layer: return true
	}
	return false
}

// -- Sheets and what is in them --

@(private = "file")
sheet_new :: proc "contextless" (d: ^Dom, owner, media, href: Value, proto: ^js.Object = nil) -> (h: ^js.Host, ok: bool) {
	on := proto
	if on == nil {
		on = proto_of(d, .Css_Sheet) or_return
	}
	h = record_on(d, on, .Sheet, &RECORD_CLASS, js.UNDEFINED, js.UNDEFINED, owner, js.NULL, js.UNDEFINED, js.NULL, media, js.FALSE, js.FALSE, href, serial_next(d)) or_return
	js.keep(&d.vm, js.object_value(h))
	return h, true
}

// That of an element, if a script has asked for it before
@(private)
sheet_known :: proc "contextless" (d: ^Dom, id: Id) -> (h: ^js.Host, at: int) {
	if d.sheet_list == js.UNDEFINED {
		return nil, -1
	}
	list := (^js.Array)(js.as_object(d.sheet_list))
	for v, i in list.items[:list.count] {
		one, _ := js.as_host(v)
		if owner, _ := node_in(d, slot(one, K_OWNER)^); owner == id {
			return one, i
		}
	}
	return nil, -1
}

// What is in a <style> has changed, or the element was taken out of the page, so its sheet is another one from now on.
// https://html.spec.whatwg.org/multipage/semantics.html#update-a-style-block
@(private)
sheet_forget :: proc "contextless" (d: ^Dom, id: Id) {
	if h, at := sheet_known(d, id); h != nil {
		slot(h, K_OWNER)^ = js.NULL
		list := (^js.Array)(js.as_object(d.sheet_list))
		list.count -= 1
		list.length = list.count
		list.items[at] = list.items[list.count]
	}
}

// The text of a <style> is another one.
@(private)
style_changed :: proc "contextless" (d: ^Dom, id: Id) {
	sheet_forget(d, id)
	if !is_in_page(d, id) {
		return // what a frame has is read again with each version of the document
	}
	sheet_moved(d, id)
	style_tell_later(d, id)
}

// Each <style> and <link> in `top` is in the page now.
@(private)
styles_placed :: proc "contextless" (d: ^Dom, top: Id) {
	for at := top; at != 0; at = html.following(doc(d), at, top) {
		spend(d, 1)
		style_tell_later(d, at)
		sheet_link_note(d, at)
	}
}

/*
Has a <style> hear `load` once the script is over, and only once if it changes again before that.
https://html.spec.whatwg.org/multipage/semantics.html#update-a-style-block
(Limit: one with @import hears nothing, as only the program knows whether that came.)
*/
@(private)
style_tell_later :: proc "contextless" (d: ^Dom, id: Id) {
	n := &doc(d).nodes[id]
	if n.kind != .Element || n.tag != .Style || n.space != .None || !is_in_page(d, id) {
		return
	}
	if !style_counts(d, id) {
		return
	}
	was, mark := d.is_changing, d.vm.temps_count
	d.is_changing = true
	defer d.is_changing, d.vm.temps_count = was, mark
	later_once(d, id, proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		if id, has := node_in(d, args[0]); has {
			style_tell(d, id)
		}
		return js.UNDEFINED, vm.error == .None
	})
}

@(private = "file")
style_tell :: proc "contextless" (d: ^Dom, id: Id) {
	texts: for at := doc(d).nodes[id].first; at != 0; at = doc(d).nodes[at].next {
		for rest := html.text_of(doc(d), doc(d).nodes[at].text); rest != ""; {
			before := len(rest)
			r, more := css.rule_next(&rest)
			spend(d, (before - len(rest)) / 16)
			if !more {
				break
			}
			if r.head == "" || r.head[0] != '@' {
				break texts
			}
			if starts(r.head[1:], "import") {
				return
			}
			if !starts(r.head[1:], "charset") && !starts(r.head[1:], "layer") { // nothing else can stand before one
				break texts
			}
		}
	}
	event_send(d, id, "load", {})
}

// Tells those that wait for it at once, as the page waits for them with its own `load`.
@(private)
styles_tell :: proc "contextless" (d: ^Dom) {
	for &t in d.timers {
		if id := html.find(doc(d), t.about) if t.id != 0 && t.about.id != 0 else 0; id != 0 && doc(d).nodes[id].tag == .Style {
			t = {}
			style_tell(d, id)
		}
	}
}

@(private)
sheets_forget_gone :: proc "contextless" (d: ^Dom) {
	sheet_links_leave(d)
	if d.sheet_list == js.UNDEFINED {
		return
	}
	list := (^js.Array)(js.as_object(d.sheet_list))
	for i := int(list.count) - 1; i >= 0; i -= 1 {
		one, _ := js.as_host(list.items[i])
		if owner, _ := node_in(d, slot(one, K_OWNER)^); !is_shown(d, owner) {
			sheet_forget(d, owner)
		}
	}
}

@(private = "file")
is_sheet_link :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	n := &doc(d).nodes[id]
	return n.kind == .Element && (n.tag == .Style || n.tag == .Link)
}

// The sheet of a <style> or <link>, or NULL
@(private = "file")
sheet_of :: proc "contextless" (d: ^Dom, id: Id) -> (v: Value, ok: bool) {
	vm := &d.vm
	if !is_sheet_link(d, id) || !is_shown(d, id) {
		return js.NULL, true
	}
	href := js.NULL
	if doc(d).nodes[id].tag == .Style && !style_counts(d, id) {
		return js.NULL, true
	}
	if sheet_is_module(d, id) {
		h := sheet_link_sheet(d, id)
		return js.object_value(h) if h != nil else js.NULL, true
	}
	if doc(d).nodes[id].tag == .Link {
		if d.hooks.sheet == nil {
			return js.NULL, true
		}
		if _, state := d.hooks.sheet(d.hooks.user_ptr, html.ref_of(doc(d), id)); state == .None {
			return js.NULL, true
		}
		address, _ := attr_of(d, id, "href")
		buffer: [2048]u8
		if whole, fine := address_in(d, buffer[:], id, address); fine {
			href = text_value(vm, whole) or_return
			js.keep(vm, href)
		}
	}
	if h, _ := sheet_known(d, id); h != nil {
		return js.object_value(h), true
	}
	list := list_at(vm, &d.sheet_list)
	(list != nil) or_return
	owner := wrap(d, id) or_return
	js.keep(vm, owner)
	said, _ := attr_of(d, id, "media")
	media := text_value(vm, said) or_return
	js.keep(vm, media)
	h := sheet_new(d, owner, media, href) or_return
	return js.object_value(h), js.array_push(vm, list, js.object_value(h))
}

// All rules of a text at the end of a list
@(private = "file")
rules_read :: proc "contextless" (vm: ^VM, list: ^js.Array, source: string, imports := true) -> bool {
	js.burn(vm, len(source) >> 4) or_return
	temps := vm.temps_count
	for rest := source; rest != ""; {
		r, more := css.rule_next(&rest)
		if !more {
			break
		}
		if !imports && rule_kind(&r, .Other) == .Import {
			continue
		}
		vm.temps_count = temps
		v := text_join(vm, r.all) or_return
		if r.open > 0 && !r.is_cut {
			v = text_join(vm, r.all, ENDS[:min(r.open, len(ENDS))]) or_return
		}
		js.array_push(vm, list, v) or_return
	}
	return true
}

// The list of its rules, read if it was not yet
@(private = "file")
kids_of :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (kids: ^js.Array, ok: bool) {
	vm := &d.vm
	if v := slot(h, K_KIDS)^; v != js.UNDEFINED {
		return (^js.Array)(js.as_object(v)), true
	}
	kids = js.array_new(vm)
	(kids != nil) or_return
	js.keep(vm, js.object_value(kids))
	if what_of(h) == .Rule {
		// The text of a rule stays where it is while its parts are copied: only the rule could let it go.
		rules_read(vm, kids, rule_parts(js.object_value(h)).body) or_return
	} else if id, has := node_in(d, slot(h, K_OWNER)^); has {
		if doc(d).nodes[id].tag == .Link {
			text: string
			state := Sheet_State.None
			if d.hooks.sheet != nil {
				text, state = d.hooks.sheet(d.hooks.user_ptr, html.ref_of(doc(d), id))
			}
			if state != .There {
				return nil, throw_dom(d, .Security, "The site of this sheet does not let the page read it")
			}
			rules_read(vm, kids, text) or_return
		} else {
			for at := doc(d).nodes[id].first; at != 0; at = doc(d).nodes[at].next {
				rules_read(vm, kids, html.text_of(doc(d), doc(d).nodes[at].text)) or_return
			}
		}
	}
	slot(h, K_KIDS)^ = js.object_value(kids)
	return kids, true
}

// One of them as an object for scripts
@(private = "file")
rule_at :: proc "contextless" (d: ^Dom, h: ^js.Host, kids: ^js.Array, index: int) -> (v: Value, ok: bool) {
	v = kids.items[index]
	if _, is_rule := host_in(v, .Rule); is_rule {
		return v, true
	}
	r := rule_parts(v)
	kind := rule_kind(&r, kind_of(h))
	is_sheet := what_of(h) == .Sheet
	sheet := js.object_value(h) if is_sheet else slot(h, K_SHEET)^
	made := record_new(d, RULE_CLASSES[kind], .Rule, &RECORD_CLASS, js.UNDEFINED, js.UNDEFINED, js.NULL if is_sheet else js.object_value(h), sheet, v,
		js.NULL, js.int_value(i32(kind)), js.FALSE, js.FALSE, js.NULL) or_return
	v = js.object_value(made)
	kids.items[index] = v
	return v, true
}

@(private = "file")
rules_list :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (v: Value, ok: bool) {
	vm := &d.vm
	if v = slot(h, K_LIST)^; v != js.UNDEFINED {
		return v, true
	}
	kids := kids_of(d, h) or_return
	list := js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	temps := vm.temps_count
	for i in 0 ..< int(kids.count) {
		vm.temps_count = temps
		js.burn(vm, 1) or_return
		rule := rule_at(d, h, kids, i) or_return
		js.array_push(vm, list, rule) or_return
	}
	slot(h, K_LIST)^ = js.object_value(list)
	return js.object_value(list), true
}

// The rules of `h` are others now. The text of a rule with rules in it follows them, and so on outwards.
@(private = "file")
rules_changed :: proc "contextless" (d: ^Dom, h: ^js.Host) -> bool {
	vm := &d.vm
	at := h
	for what_of(at) == .Rule {
		kids := kids_of(d, at) or_return
		head := rule_parts(js.object_value(at)).head
		size := len(head) + 3
		for v in kids.items[:kids.count] {
			size += len(rule_text(v)) + 1
		}
		js.burn(vm, int(kids.count) + size >> 6) or_return
		b := js.vm_new_buffer(vm, size) or_return
		count := copy(b.bytes[:size], head)
		count += copy(b.bytes[count:size], " {")
		for v in kids.items[:kids.count] {
			count += copy(b.bytes[count:size], rule_text(v))
			count += copy(b.bytes[count:size], "\n")
		}
		count += copy(b.bytes[count:size], "}")
		slot(at, K_TEXT)^ = js.object_value(b)
		up, is_rule := js.as_host(slot(at, K_OWNER)^)
		if !is_rule {
			up, _ = js.as_host(slot(at, K_SHEET)^)
		}
		if up == nil {
			return true
		}
		at = up
	}
	if slot(at, K_KIDS)^ == js.UNDEFINED {
		kids_of(d, at) or_return
	}
	slot(at, K_CHANGED)^, slot(at, K_SERIAL)^ = js.TRUE, serial_next(d)
	d.sheets_due = true
	return true
}

// -- For the program --

/*
Gives the sheet of an element to `d.view.c`, if a script has changed it, with the number that the program has for it, or nothing if the
element has none. False if the program has to do that with what the page says. Before that it gives the modules of the links in front of
the element, so the program has to ask for the elements in their order.
*/
sheet_give :: proc "contextless" (d: ^Dom, id: Id, number := 0) -> bool {
	sheet_links_give(d, id)
	if doc(d).nodes[id].tag == .Style && !style_counts(d, id) {
		return true // and it has none
	}
	h, _ := sheet_known(d, id)
	if h == nil || !sheet_is_own(h) {
		return false
	}
	give(d, h, number)
	return true
}

// Those that a script has made for the page, which count after all others. The program has given all of these before.
adopted_give :: proc "contextless" (d: ^Dom) {
	sheet_links_give(d, 0)
	if d.adopted == js.UNDEFINED {
		return
	}
	list := (^js.Array)(js.as_object(d.adopted))
	for v in list.items[:list.count] {
		if h, is_sheet := host_in(v, .Sheet); is_sheet { // the script has this list, and may have put anything into it
			give(d, h, 0)
		}
	}
}

// Whether what the page says about it no longer counts
@(private)
sheet_is_own :: proc "contextless" (h: ^js.Host) -> bool {
	return slot(h, K_CHANGED)^ == js.TRUE || slot(h, K_DISABLED)^ == js.TRUE
}

@(private)
sheet_counts :: proc "contextless" (d: ^Dom, h: ^js.Host, c: ^css.Sheets) -> bool {
	if slot(h, K_DISABLED)^ == js.TRUE || slot(h, K_KIDS)^ == js.UNDEFINED {
		return false
	}
	if media := js.as_string(slot(h, K_MEDIA)^); slot(h, K_OWNER)^ == js.NULL && media.length > 0 {
		buffer: [1024]u8
		return int(media.length) * 3 <= len(buffer) && css.sheet_fits(c, js.string_text(media, buffer[:]))
	}
	return true
}

@(private)
give :: proc "contextless" (d: ^Dom, h: ^js.Host, number: int, into: ^css.Sheets = nil) {
	c := into if into != nil else &d.view.c
	if !sheet_counts(d, h, c) {
		return
	}
	kids := (^js.Array)(js.as_object(slot(h, K_KIDS)^))
	css.namespaces_forget(c)
	for v in kids.items[:kids.count] {
		css.sheet_add(c, rule_text(v), number, is_part = true)
	}
	css.namespaces_forget(c)
}

// -- What scripts see --

@(private)
element_get_sheet :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_element(vm, this) or_return
	return sheet_of(d, id)
}

// https://drafts.csswg.org/cssom/#dom-documentorshadowroot-stylesheets
@(private)
document_get_sheets :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, top := this_node(vm, this) or_return
	list := js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	sheets_forget_gone(d)
	js.burn(vm, doc(d).node_count >> 4) or_return
	temps := vm.temps_count
	for id := top; id != 0; id = html.following(doc(d), id, top) {
		if is_sheet_link(d, id) {
			vm.temps_count = temps
			if v := sheet_of(d, id) or_return; v != js.NULL {
				js.array_push(vm, list, v) or_return
			}
		}
	}
	return js.object_value(list), true
}

@(private)
document_get_adopted :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_node(vm, this) or_return
	list := list_at(vm, &d.adopted)
	(list != nil) or_return
	d.sheets_due = true // it may be on its way to a `push`, of which nobody would hear
	return d.adopted, true
}

// https://drafts.csswg.org/cssom/#dom-documentorshadowroot-adoptedstylesheets
@(private)
document_set_adopted :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_node(vm, this) or_return
	list := sheets_check(d, js.arg(args, 0)) or_return
	d.adopted, d.sheets_due = js.object_value(list), true
	return js.UNDEFINED, true
}

// A list of sheets that a page or a shadow tree can adopt
@(private)
sheets_check :: proc "contextless" (d: ^Dom, from: Value) -> (list: ^js.Array, ok: bool) {
	vm := &d.vm
	list = js.list_from(vm, from) or_return
	js.keep(vm, js.object_value(list))
	for v in list.items[:list.count] {
		h, is_sheet := host_in(v, .Sheet)
		if !is_sheet {
			return nil, js.throw_type(vm, "This is not a CSSStyleSheet")
		}
		if slot(h, K_CHANGED)^ != js.TRUE || slot(h, K_OWNER)^ != js.NULL {
			return nil, throw_dom(d, .Not_Allowed, "Only a sheet that a script has made can be adopted")
		}
	}
	return list, true
}

@(private)
sheet_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	options := js.arg(args, 0)
	options_check(vm, options) or_return
	media, off := vm.names[.Empty], js.FALSE
	if js.is_object(options) {
		if v := option_get(vm, options, "media") or_return; v != js.UNDEFINED {
			s := js.to_string(vm, v) or_return
			media = js.keep(vm, js.string_value(s))
		}
		off = js.bool_value(js.to_boolean(option_get(vm, options, "disabled") or_return))
	}
	h := sheet_new(d, js.NULL, media, js.NULL, proto) or_return
	kids := js.array_new(vm)
	(kids != nil) or_return
	slot(h, K_KIDS)^, slot(h, K_CHANGED)^, slot(h, K_DISABLED)^ = js.object_value(kids), js.TRUE, off
	return js.object_value(h), true
}

// The sheet that a CSS module is. It is like one that a script has made.
@(private)
sheet_from :: proc "contextless" (d: ^Dom, text: string) -> (v: Value, ok: bool) {
	vm := &d.vm
	h := sheet_new(d, js.NULL, vm.names[.Empty], js.NULL) or_return
	kids := js.array_new(vm)
	(kids != nil) or_return
	slot(h, K_KIDS)^, slot(h, K_CHANGED)^ = js.object_value(kids), js.TRUE
	return js.object_value(h), rules_read(vm, kids, text, imports = false)
}

@(private)
Sheet_Get :: enum i32 {Rules, Owner, Parent, Href, Title, Type, Media, Disabled}

@(private)
sheet_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Sheet) or_return
	switch Sheet_Get(js.as_int(vm.callee.data[0])) {
	case .Rules:    return rules_list(d, h)
	case .Owner:    return slot(h, K_OWNER)^, true
	case .Parent:   return js.NULL, true
	case .Href:     return slot(h, K_HREF)^, true
	case .Type:     return text_value(vm, "text/css")
	case .Media:    return media_list(vm, slot(h, K_MEDIA)^)
	case .Disabled: return slot(h, K_DISABLED)^, true
	case .Title:
		if id, has := node_in(d, slot(h, K_OWNER)^); has {
			if title, _ := attr_of(d, id, "title"); title != "" {
				return text_value(vm, title)
			}
		}
		return js.NULL, true
	}
	return
}

@(private = "file")
media_list :: proc "contextless" (vm: ^VM, text: Value) -> (result: Value, ok: bool) {
	o := js.vm_new_object(vm)
	(o != nil) or_return
	result = js.keep(vm, js.object_value(o))
	said := js.as_string(text)
	buffer, into: [1024]u8
	text := text
	if int(said.length) * 3 <= len(buffer) {
		text = js.keep(vm, text_value(vm, css.media_text(&of(vm).view.c, js.string_text(said, buffer[:]), into[:])) or_return)
	}
	prop(vm, o, "mediaText", text) or_return
	return result, prop(vm, o, "length", js.int_value(i32(said.length > 0)))
}

@(private)
sheet_set_disabled :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Sheet) or_return
	is_off := js.bool_value(js.to_boolean(js.arg(args, 0)))
	d.sheets_due |= slot(h, K_DISABLED)^ != is_off
	slot(h, K_DISABLED)^ = is_off
	return js.UNDEFINED, true
}

@(private = "file")
this_holder :: proc "contextless" (vm: ^VM, this: Value) -> (d: ^Dom, h: ^js.Host, ok: bool) {
	is_host: bool
	h, is_host = js.as_host(this)
	is_host = is_host && (what_of(h) == .Sheet || what_of(h) == .Rule && has_rules(kind_of(h)))
	return of(vm), h, is_host || js.throw_type(vm, "Illegal invocation")
}

// https://drafts.csswg.org/cssom/#insert-a-css-rule
@(private)
rules_insert :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_holder(vm, this) or_return
	need(vm, args, 1) or_return
	s := arg_string(vm, args, 0) or_return
	js.keep(vm, js.string_value(s))
	index := arg_count(vm, args, 1) or_return
	kids := kids_of(d, h) or_return
	if kind_of(h) == .Keyframes { // `appendRule`
		index = int(kids.count)
	}
	if index > int(kids.count) {
		return js.UNDEFINED, throw_dom(d, .Index_Size, "There are not so many rules")
	}
	source := js.string_utf8(vm, s) or_return
	js.burn(vm, len(source) >> 4) or_return
	rest := source
	r, has := css.rule_next(&rest)
	_, has_more := css.rule_next(&rest)
	kind := rule_kind(&r, kind_of(h))
	is_fine := has && !has_more && !r.is_cut && r.open <= len(ENDS) && (r.has_block || kind == .Import || kind == .Other && r.head[0] == '@')
	if is_fine && kind == .Style {
		c := &d.view.c
		q, is_valid := css.question_begin(c, r.head, 0)
		had_room := css.question_end(c, &q)
		is_fine = is_valid || !had_room
	}
	if !is_fine {
		return js.UNDEFINED, throw_dom(d, .Syntax, "This is not a valid rule")
	}
	if kind == .Import && (what_of(h) != .Sheet || slot(h, K_OWNER)^ == js.NULL) {
		return js.UNDEFINED, throw_dom(d, .Syntax, "This sheet cannot import others")
	}
	v := js.string_value(s)
	if len(source) != int(s.length) || r.open > 0 || len(r.all) != len(source) {
		v = text_join(vm, r.all, ENDS[:r.open]) or_return
	}
	list_put(vm, kids, index, v) or_return
	if shown := slot(h, K_LIST)^; shown != js.UNDEFINED {
		rule := rule_at(d, h, kids, index) or_return
		list := (^js.Array)(js.as_object(shown))
		list_put(vm, list, min(index, int(list.count)), rule) or_return
	}
	rules_changed(d, h) or_return
	return js.count_value(index), true
}

@(private = "file")
list_put :: proc "contextless" (vm: ^VM, list: ^js.Array, index: int, v: Value) -> bool {
	js.array_push(vm, list, v) or_return
	js.burn(vm, (int(list.count) - index) >> 5) or_return
	if index >= int(list.count) { // a script has made holes in its list
		return true
	}
	for i := int(list.count) - 1; i > index; i -= 1 {
		list.items[i] = list.items[i - 1]
	}
	list.items[index] = v
	return true
}

@(private)
rules_delete :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_holder(vm, this) or_return
	need(vm, args, 1) or_return
	index := arg_count(vm, args, 0) or_return
	kids := kids_of(d, h) or_return
	if index >= int(kids.count) {
		return js.UNDEFINED, throw_dom(d, .Index_Size, "There are not so many rules")
	}
	if rule, is_rule := host_in(kids.items[index], .Rule); is_rule {
		slot(rule, K_OWNER)^, slot(rule, K_SHEET)^ = js.NULL, js.NULL
	}
	take :: proc "contextless" (vm: ^VM, list: ^js.Array, index: int) {
		if index < int(list.count) && list.length == list.count {
			copy(list.items[index:list.count - 1], list.items[index + 1:list.count])
			list.count -= 1
			list.length = list.count
			vm.fuel -= i64(int(list.count) - index) >> 5
		}
	}
	take(vm, kids, index)
	if shown := slot(h, K_LIST)^; shown != js.UNDEFINED {
		take(vm, (^js.Array)(js.as_object(shown)), index)
	}
	return js.UNDEFINED, rules_changed(d, h)
}

// https://drafts.csswg.org/cssom/#synchronously-replace-the-rules-of-a-cssstylesheet
@(private = "file")
replace :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Sheet) or_return
	need(vm, args, 1) or_return
	s := arg_string(vm, args, 0) or_return
	text := js.string_utf8(vm, s) or_return
	if slot(h, K_OWNER)^ != js.NULL || slot(h, K_CHANGED)^ != js.TRUE {
		return js.UNDEFINED, throw_dom(d, .Not_Allowed, "Only a sheet that a script has made can be replaced")
	}
	kids := js.array_new(vm)
	(kids != nil) or_return
	js.keep(vm, js.object_value(kids))
	rules_read(vm, kids, text, imports = false) or_return
	slot(h, K_KIDS)^, slot(h, K_LIST)^ = js.object_value(kids), js.UNDEFINED
	d.sheets_due = true
	return this, true
}

@(private)
sheet_replace_now :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	replace(vm, this, args) or_return
	return js.UNDEFINED, true
}

@(private)
sheet_replace :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, replace(vm, this, args))
}

// -- One rule -- https://drafts.csswg.org/cssom/#css-rules

@(private)
Rule_Get :: enum i32 {Text, Type, Parent, Sheet, Selector, Style, Rules, Condition, Media, Name}

@(private)
rule_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Rule) or_return
	kind := kind_of(h)
	what := Rule_Get(js.as_int(vm.callee.data[0]))
	#partial switch what {
	case .Text:
		if kind == .Style {
			return style_rule_text(d, this)
		}
		return text_value(vm, rule_text(this))
	case .Type:   return js.int_value(RULE_TYPES[kind]), true
	case .Parent: return slot(h, K_OWNER)^, true
	case .Sheet:  return slot(h, K_SHEET)^, true
	case .Rules:
		this_holder(vm, this) or_return
		return rules_list(d, h)
	case .Style:
		if slot(h, K_STYLE)^ == js.NULL {
			style := record_new(d, .Style_Declaration, .Style, &STYLE_CLASS, this) or_return
			slot(h, K_STYLE)^ = js.object_value(style)
		}
		return slot(h, K_STYLE)^, true
	}
	head := rule_parts(this).head
	if what == .Selector {
		return text_value(vm, head)
	}
	at := 0
	for at < len(head) && !html.is_space(head[at]) && head[at] != '(' {
		at += 1
	}
	for at < len(head) && html.is_space(head[at]) {
		at += 1
	}
	result = text_value(vm, head[at:]) or_return
	if what == .Media {
		js.keep(vm, result)
		return media_list(vm, result)
	}
	return result, true
}

@(private)
rule_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Rule) or_return
	if Rule_Get(js.as_int(vm.callee.data[0])) == .Style {
		return js.UNDEFINED, style_from(d, {rule = h}, js.arg(args, 0))
	}
	s := arg_string(vm, args, 0) or_return
	text := js.string_utf8(vm, s) or_return
	js.burn(vm, len(text)) or_return
	rest := text
	r, has := css.rule_next(&rest)
	if !has || rest != "" || r.has_block || r.is_cut || len(r.all) != len(text) {
		return js.UNDEFINED, true
	}
	c := &d.view.c
	q, is_valid := css.question_begin(c, text, 0)
	css.question_end(c, &q)
	if !is_valid && kind_of(h) != .Keyframe {
		return js.UNDEFINED, true // it stays as it was
	}
	return js.UNDEFINED, rule_put(d, h, text, rule_parts(this).body)
}

// Of a style rule, with only those declarations that are valid. https://drafts.csswg.org/cssom/#serialize-a-css-rule
// (Limit: one with a block in it, or with too much for `style`, stays as it was written.)
@(private = "file")
style_rule_text :: proc "contextless" (d: ^Dom, rule: Value) -> (v: Value, ok: bool) {
	r := rule_parts(rule)
	if !r.has_block || strings.contains_byte(r.body, '{') {
		return text_value(&d.vm, rule_text(rule))
	}
	b := &d.block
	css.block_open(b, &d.view.c, r.body)
	text := css.block_text(b)
	fits := css.block_fits(b)
	if fits {
		v, ok = text_join(&d.vm, r.head, " { ", text, " }" if text != "" else "}")
	}
	spend(d, b.work)
	css.block_close(b)
	if !fits {
		return text_value(&d.vm, rule_text(rule))
	}
	if !ok {
		return
	}
	return text_value(&d.vm, rule_text(v))
}

// The declarations of a rule, for `style`
@(private)
rule_body :: proc "contextless" (h: ^js.Host) -> string {
	return rule_parts(js.object_value(h)).body
}

@(private)
rule_body_set :: proc "contextless" (d: ^Dom, h: ^js.Host, body: string) -> bool {
	return rule_put(d, h, rule_parts(js.object_value(h)).head, body)
}

@(private = "file")
rule_put :: proc "contextless" (d: ^Dom, h: ^js.Host, head, body: string) -> bool {
	v := text_join(&d.vm, head, " { ", body, " }") or_return
	slot(h, K_TEXT)^ = v
	up, has := js.as_host(slot(h, K_OWNER)^)
	if !has {
		up, has = js.as_host(slot(h, K_SHEET)^)
	}
	return !has || rules_changed(d, up)
}
