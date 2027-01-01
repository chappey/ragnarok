package dom

import "lib:checksum"
import "lib:net/url"
import "lib:web/html"
import "lib:web/js"

/*
Scripts that are modules, `import()` and import maps: which module a name means, what else each of them needs, and when all of
it is there. The program only fetches texts: Hooks.module asks for one, and `module_came` brings it.
https://html.spec.whatwg.org/multipage/webappapis.html#integration-with-the-javascript-module-system

`with {type: "css"}` gives a sheet, and `with {type: "text"}` only the text.

A module is kept by its address and type, and is there once in a page. Those that somebody waits for are roots: a <script>, which the
program runs when it is its turn, or an `import()`, which runs here.
*/

@(private)
MODULES_MOST :: 1024 // our choice, of one page
@(private)
LINKS_MOST :: 8192 // our choice, of all of them
@(private)
ROOTS_MOST :: 128 // our choice
@(private)
NONCES_MOST :: 16 // our choice. A page has one
NONCE_BYTES_MOST :: 256 // our choice. A longer one counts as none

@(private)
Module_State :: enum u8 {
	Wanted, // the program was not asked yet, or had no room
	Asked,
	Read,
	Failed, // it did not come, or it is no script
	Wrong, // its text is, and `error` says how
}

@(private)
Module :: struct {
	hash:       u64, // of its address, which is in Dom.module_names. That of a script in the page is empty
	id:         js.Module_Id,
	sheet:      ^js.Host, // of one that is .Css and .Read, or nil
	blob:       ^js.Host, // what its blob: address stood for when somebody asked for it, until it is read, or nil
	error:      u32, // a slot of js.vm_retain, or 0
	link:       u16, // the first one that it asks for,
	link_count: u16,
	nonce:      u16, // of the <script> that it is for: nonce_of
	stamp:      u32, // `module_stamp` when it was seen last
	state:      Module_State,
	type:       js.Module_Type,
	by_parser:  bool,
	shares:     bool, // cookies also go to other sites
}

@(private)
Module_Link :: struct {
	from, to: u16, // `to` is 0 if the name means nothing
	request:  u16,
}

@(private)
Module_Root :: struct {
	module:  u16, // 0: this one is free, or its script cannot be run
	in_use:  bool,
	node:    html.Ref, // the <script>, or
	promise: u32, // that of import(), or, once it runs, that of the module: a slot of js.vm_retain
	runs:    bool,
}

Module_Answer :: enum u8 {
	Later, // there is no room now, so ask again
	Asked,
	Here, // it is allowed, and its address is a data URL that has all of it
	Refused,
}

// What a <script> is. https://html.spec.whatwg.org/multipage/scripting.html#prepare-the-script-element
Script_Kind :: enum u8 {
	None,
	Classic,
	Module,
	Import_Map,
}

script_kind :: proc "contextless" (d: ^Dom, id: Id) -> Script_Kind {
	if is_script_type(d, id) {
		_, is_old := attr_of(d, id, "nomodule")
		return .None if is_old else .Classic
	}
	type, _ := attr_of(d, id, "type")
	return .Module if html.same(type, "module") else .Import_Map if html.same(type, "importmap") else .None
}

@(private)
modules_open :: proc "contextless" (d: ^Dom) {
	d.module_count, d.link_count, d.module_stamp, d.roots, d.waits_for_text = 1, 0, 0, {}, false
	d.modules[0] = {}
	d.module_names, d.imports, d.import_map, d.nonces = js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED
}

@(private)
modules_mark :: proc "contextless" (d: ^Dom) {
	js.vm_mark(&d.vm, d.module_names)
	js.vm_mark(&d.vm, d.imports)
	js.vm_mark(&d.vm, d.import_map)
	js.vm_mark(&d.vm, d.nonces)
	for m in d.modules[:d.module_count] {
		for h in ([2]^js.Host{m.sheet, m.blob}) {
			if h != nil {
				js.vm_mark(&d.vm, js.object_value(h))
			}
		}
	}
}

@(private)
list_at :: proc "contextless" (vm: ^VM, v: ^Value) -> ^js.Array {
	if v^ == js.UNDEFINED {
		list := js.array_new(vm)
		if list == nil {
			return nil
		}
		v^ = js.object_value(list)
	}
	return (^js.Array)(js.as_object(v^))
}

/*
The number of the `nonce` of a <script>, or 0 if it has none. What the script imports is asked for with that nonce, also once its
element is gone, as many scripts take their own out of the page first.
https://html.spec.whatwg.org/multipage/webappapis.html#descendant-script-fetch-options
*/
@(private)
nonce_of :: proc "contextless" (d: ^Dom, script: Id) -> u16 {
	vm := &d.vm
	nonce, _ := attr_of(d, script, "nonce")
	if nonce == "" || len(nonce) > NONCE_BYTES_MOST {
		return 0
	}
	list := list_at(vm, &d.nonces)
	if list == nil {
		return 0
	}
	room: [NONCE_BYTES_MOST]u8
	for i in 1 ..< int(list.count) {
		if js.string_text(js.as_string(list.items[i]), room[:]) == nonce {
			return u16(i)
		}
	}
	if list.count == 0 && !js.array_push(vm, list, vm.names[.Empty]) || list.count > NONCES_MOST {
		return 0
	}
	text, ok := text_value(vm, nonce)
	if !ok || !js.array_push(vm, list, text) {
		return 0
	}
	return u16(list.count - 1)
}

// -- Names --

// Which address a name means that a module at `base` asks for. https://html.spec.whatwg.org/multipage/webappapis.html#resolve-a-module-specifier
@(private)
module_resolve :: proc "contextless" (d: ^Dom, name, base: string, buffer: []u8) -> (address: string, ok: bool) {
	spend(d, (len(name) + len(base)) / 8)
	if url.is_data(name) {
		return name, true
	}
	is_near := name != "" && (name[0] == '/' || len(name) > 1 && name[:2] == "./" || len(name) > 2 && name[:3] == "../")
	address, ok = resolve(d, buffer, base if is_near else "", name)
	if d.import_map == js.UNDEFINED {
		return
	}
	wanted := address if ok else name
	map_ := (^js.Array)(js.as_object(d.import_map))
	best, best_scope, best_key := -1, -1, -1
	rooms: [2][url.BYTES_MOST]u8
	for i := 0; i + 2 < int(map_.count); i += 3 { // the scope that it is for, or "", the name, and the address or null
		spend(d, 1)
		scope := js.string_text(js.as_string(map_.items[i]), rooms[0][:])
		if scope != "" && scope != base && !(scope[len(scope) - 1] == '/' && has_prefix(base, scope)) || len(scope) < best_scope {
			continue
		}
		key := js.string_text(js.as_string(map_.items[i + 1]), rooms[1][:])
		if key != wanted && !(key != "" && key[len(key) - 1] == '/' && has_prefix(wanted, key)) || len(scope) == best_scope && len(key) <= best_key {
			continue
		}
		best, best_scope, best_key = i, len(scope), len(key)
	}
	if best < 0 {
		return
	}
	to := map_.items[best + 2]
	if to == js.NULL {
		return "", false
	}
	rest := wanted[best_key:]
	target := js.string_text(js.as_string(to), rooms[0][:])
	if rest == "" {
		return string(buffer[:copy(buffer, target)]), true
	}
	tail := string(rooms[1][:copy(rooms[1][:], rest)]) // it can lie in `buffer`
	address = resolve(d, buffer, target, tail) or_return
	return address, has_prefix(address, target)
}

@(private)
has_prefix :: proc "contextless" (text, prefix: string) -> bool {
	return len(text) >= len(prefix) && text[:len(prefix)] == prefix
}

/*
Takes a <script type=importmap>. What an earlier one has said stays.
https://html.spec.whatwg.org/multipage/webappapis.html#parse-an-import-map-string
*/
@(private)
import_map_take :: proc "contextless" (d: ^Dom, id: Id) -> bool {
	work :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		vm := &d.vm
		id := (^Id)(data)^
		text := text_in(d, id, only_own = true) or_return
		js.keep(vm, text)
		taken := 0
		if !is_allowed(d, .Inline, id, text_take(d, js.as_string(text), &taken) or_return) {
			say(d, "The site does not allow an import map that stands in this page")
			return true
		}
		whole := js.keep(vm, js.json_read(vm, text) or_return)
		if !js.is_object(whole) {
			return js.throw_type(vm, "An import map has to be an object")
		}
		add :: proc "contextless" (d: ^Dom, scope: string, names: Value) -> bool {
			vm := &d.vm
			if names == js.UNDEFINED {
				return true
			}
			if !js.is_object(names) {
				return js.throw_type(vm, "The names of an import map have to be in an object")
			}
			rows := list_at(vm, &d.import_map)
			(rows != nil) or_return
			at_scope := js.keep(vm, text_value(vm, scope) or_return)
			keys := js.own_keys(vm, js.as_object(names), .Strings) or_return
			js.keep(vm, js.object_value(keys))
			mark := vm.temps_count
			base, room: [url.BYTES_MOST]u8
			from := base_of(d, base[:])
			names_: for i in 0 ..< int(keys.count) {
				vm.temps_count = mark
				key := js.as_string(keys.items[i])
				to := js.keep(vm, js.get(vm, names, js.to_key(vm, keys.items[i]) or_return) or_return)
				if js.string_bytes(key) > len(room) || key.length == 0 {
					continue
				}
				spend(d, 4 + rows.count >> 2)
				raw: [url.BYTES_MOST]u8
				name := js.string_text(key, raw[:])
				ends := name[len(name) - 1] == '/'
				if whole, is_address := address_like(d, name, from, room[:]); is_address {
					name = whole
				}
				at_name := js.keep(vm, text_value(vm, name) or_return)
				for at := 0; at < int(rows.count); at += 3 {
					if js.strict_equal(vm, rows.items[at], at_scope) && js.strict_equal(vm, rows.items[at + 1], at_name) {
						continue names_
					}
				}
				at_address := js.NULL
				if js.is_string(to) && js.string_bytes(js.as_string(to)) <= len(raw) {
					target := js.string_text(js.as_string(to), raw[:])
					if whole, is_address := address_like(d, target, from, room[:]); is_address && (!ends || whole[len(whole) - 1] == '/') {
						at_address = js.keep(vm, text_value(vm, whole) or_return)
					}
				}
				js.array_push_all(vm, rows, at_scope, at_name, at_address) or_return
			}
			return true
		}
		add(d, "", option_get(vm, whole, "imports") or_return) or_return
		scopes := option_get(vm, whole, "scopes") or_return
		if scopes == js.UNDEFINED {
			return true
		}
		if !js.is_object(scopes) {
			return js.throw_type(vm, "The scopes of an import map have to be in an object")
		}
		js.keep(vm, scopes)
		keys := js.own_keys(vm, js.as_object(scopes), .Strings) or_return
		js.keep(vm, js.object_value(keys))
		for i in 0 ..< int(keys.count) {
			raw, room: [url.BYTES_MOST]u8
			if key := js.as_string(keys.items[i]); js.string_bytes(key) <= len(raw) {
				if scope, fine := address_of(d, room[:], js.string_text(key, raw[:])); fine {
					add(d, scope, js.get(vm, scopes, js.to_key(vm, keys.items[i]) or_return) or_return) or_return
				}
			}
		}
		return true
	}
	id := id
	caught, threw := guarded(d, work, rawptr(&id)) or_return
	return !threw || complain(d, caught)
}

// Has a name mean an address, as if an import map said so. `is_new` is false if it means something already, which then stays.
@(private)
import_name_add :: proc "contextless" (d: ^Dom, name, address: Value) -> (is_new, ok: bool) {
	vm := &d.vm
	rows := list_at(vm, &d.import_map)
	(rows != nil) or_return
	base, room: [url.BYTES_MOST]u8
	key := name
	if text, has_room := js.string_utf8(vm, js.as_string(name)); has_room && name_fits(text) {
		if whole, is_address := address_like(d, text, base_of(d, base[:]), room[:]); is_address {
			key = js.keep(vm, text_value(vm, whole) or_return)
		}
	}
	scope := vm.names[.Empty]
	for at := 0; at < int(rows.count); at += 3 {
		spend(d, 1)
		if js.strict_equal(vm, rows.items[at], scope) && js.strict_equal(vm, rows.items[at + 1], key) {
			return false, true
		}
	}
	return true, js.array_push_all(vm, rows, scope, key, address)
}

// https://html.spec.whatwg.org/multipage/webappapis.html#resolving-a-url-like-module-specifier
@(private)
address_like :: proc "contextless" (d: ^Dom, name, base: string, buffer: []u8) -> (address: string, ok: bool) {
	is_near := name != "" && (name[0] == '/' || len(name) > 1 && name[:2] == "./" || len(name) > 2 && name[:3] == "../")
	return resolve(d, buffer, base if is_near else "", name)
}

// -- Modules --

// The module of that type at an address, which is asked for if nobody has yet. 0 if there are too many.
@(private)
module_want :: proc "contextless" (d: ^Dom, address: string, from: Module, type := js.Module_Type.Script) -> (at: u16) {
	hash := checksum.fnv64a(address)
	names := list_at(&d.vm, &d.module_names)
	if names == nil {
		return
	}
	room: [url.BYTES_MOST]u8
	spend(d, d.module_count >> 3)
	for i in 1 ..< d.module_count {
		if d.modules[i].hash == hash && d.modules[i].type == type && js.string_text(js.as_string(names.items[i]), room[:]) == address {
			return u16(i)
		}
	}
	return module_add(d, address, {hash = hash, nonce = from.nonce, by_parser = from.by_parser, shares = from.shares, type = type, blob = from.blob})
}

@(private)
module_add :: proc "contextless" (d: ^Dom, address: string, m: Module) -> (at: u16) {
	vm := &d.vm
	names := list_at(vm, &d.module_names)
	if names == nil || d.module_count == MODULES_MOST {
		return
	}
	for int(names.count) <= d.module_count { // one is before the first
		if !js.array_push(vm, names, vm.names[.Empty]) {
			return
		}
	}
	text, ok := text_value(vm, address)
	if !ok {
		return
	}
	names.items[d.module_count] = text
	d.modules[d.module_count] = m
	if !has_prefix(address, BLOB_SCHEME) {
		d.modules[d.module_count].blob = nil
	} else if m.blob == nil {
		d.modules[d.module_count].blob = blob_at(d, js.as_string(text))
	}
	d.module_count += 1
	d.waits_for_text = true
	return u16(d.module_count - 1)
}

// Reads a text, and wants all that it asks for. `base` is where it came from in the end.
@(private)
module_read :: proc "contextless" (d: ^Dom, at: int, text, base: string) {
	vm, m := &d.vm, &d.modules[at]
	if m.type != .Script {
		module_take(d, at, text, base)
		return
	}
	js.burn(vm, len(text) / 64)
	id, error := js.vm_module_read(vm, text, base, owner = u32(m.nonce))
	if error != .None {
		m.state = .Wrong
		if reason, has := js.exception_take(vm); has {
			m.error = js.vm_retain(vm, reason)
		}
		ended_note(d)
		return
	}
	m.state, m.id, m.link = .Read, id, u16(d.link_count)
	room: [url.BYTES_MOST]u8
	temps := vm.temps_count
	for i in 0 ..< js.vm_module_request_count(vm, id) {
		vm.temps_count = temps
		if d.link_count == LINKS_MOST {
			m.state = .Failed // our limit
			return
		}
		to := u16(0)
		request := js.vm_module_request(vm, id, i)
		if request.type == .Other {
			m.state, m.error = .Wrong, type_refused(d)
			return
		}
		specifier := js.as_string(request.specifier)
		if name, has_room := js.string_utf8(vm, specifier); has_room && name_fits(name) {
			if address, is_known := module_resolve(d, name, base, room[:]); is_known {
				to = module_want(d, address, m^, request.type)
			} else {
				name_complain(d, name)
			}
		}
		d.links[d.link_count] = {u16(at), to, u16(i)}
		d.link_count += 1
		m.link_count += 1
		if to != 0 && d.modules[to].id != 0 {
			js.vm_module_set_request(vm, id, i, d.modules[to].id)
		}
	}
	module_link(d, at)
	ended_note(d)
}

// Tells it to those that wait for it.
@(private = "file")
module_link :: proc "contextless" (d: ^Dom, at: int) {
	for l in d.links[:d.link_count] {
		if int(l.to) == at {
			js.vm_module_set_request(&d.vm, d.modules[l.from].id, l.request, d.modules[at].id)
		}
	}
}

// Makes a module out of a text that is no script.
// https://html.spec.whatwg.org/multipage/webappapis.html#creating-a-css-module-script
@(private = "file")
module_take :: proc "contextless" (d: ^Dom, at: int, text, base: string) {
	Given :: struct {
		at:         int,
		text, base: string,
	}
	work :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		g, vm := (^Given)(data), &d.vm
		m := &d.modules[g.at]
		text := g.text
		if has_prefix(text, "\xEF\xBB\xBF") {
			text = text[3:]
		}
		js.burn(vm, len(text) / 64) or_return
		v: Value
		if m.type == .Css {
			v = sheet_from(d, text) or_return
		} else {
			v = text_value(vm, text) or_return
		}
		js.keep(vm, v)
		id, error := js.vm_module_value(vm, v, g.base)
		(error == .None) or_return
		m.id, m.state = id, .Read
		if m.type == .Css {
			m.sheet, _ = js.as_host(v)
		}
		return true
	}
	given := Given{at, text, base}
	d.modules[at].state = .Failed // unless there is room for it
	if as_native(d, work, rawptr(&given)) {
		module_link(d, at)
	}
	ended_note(d)
}

// The error for a type that no module has, as `Module.error`
// https://html.spec.whatwg.org/multipage/webappapis.html#creating-a-javascript-module-script
@(private = "file")
type_refused :: proc "contextless" (d: ^Dom) -> (error: u32) {
	caught, threw, _ := guarded(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		return js.throw_type(&d.vm, "No module has this type")
	}, nil)
	return js.vm_retain(&d.vm, caught.value) if threw else 0
}

// Of what type the module is that `Hooks.module` was asked for. Its text is only taken if the server says that it is that, but anything
// can be a `Text`.
module_type :: proc "contextless" (d: ^Dom, module: int) -> js.Module_Type {
	return d.modules[module].type
}

// All but data URLs are for `url.resolve`.
@(private)
name_fits :: proc "contextless" (name: string) -> bool {
	return len(name) <= url.BYTES_MOST || url.is_data(name)
}

@(private)
name_complain :: proc "contextless" (d: ^Dom, name: string) {
	buffer: [256]u8
	at := copy(buffer[:], "Failed to resolve module specifier '")
	at += copy(buffer[at:len(buffer) - 1], name)
	buffer[at] = '\''
	say(d, string(buffer[:at + 1]))
}

// The program has the text of a module that it was asked for, or not. Not in the middle of a script.
module_came :: proc "contextless" (d: ^Dom, module: int, text, address: string, ok: bool) {
	if d.ended != .None || module <= 0 || module >= d.module_count || d.modules[module].state != .Asked {
		return
	}
	d.vm.temps_count = 0
	if !ok {
		d.modules[module].state = .Failed
		return
	}
	module_read(d, module, text, address)
	jobs_run(d)
}

// The same for one whose address has all of it. https://fetch.spec.whatwg.org/#data-urls
@(private)
module_unpack :: proc "contextless" (d: ^Dom, module: int, address: string) {
	m := &d.modules[module]
	m.state = .Failed
	data, is_data := url.data_open(address)
	if !is_data || !type_fits(m.type, data.type) {
		return
	}
	js.burn(&d.vm, len(address) / 16)
	if b, has_room := js.vm_new_buffer(&d.vm, len(data.rest) + 3); has_room {
		js.keep(&d.vm, js.object_value(b))
		if count, fine := url.data_next(&data, b.bytes[:b.length]); fine {
			module_read(d, module, string(b.bytes[:count]), address)
		}
	}
	js.exception_take(&d.vm) // if there was no room
	ended_note(d)
	jobs_run(d)
}

// Whether that can be a module of this type, by what is said of it
@(private = "file")
type_fits :: proc "contextless" (type: js.Module_Type, said: string) -> bool {
	words := said
	for i in 0 ..< len(words) {
		if words[i] == ';' {
			words = words[:i]
			break
		}
	}
	name, _ := word_next(&words)
	return !(type == .Script && !is_script_name(name) || type == .Css && !html.same(name, "text/css"))
}

// The same for one that a Blob of this page has, which the program knows nothing of. https://fetch.spec.whatwg.org/#scheme-fetch
@(private = "file")
module_unwrap :: proc "contextless" (d: ^Dom, module: int, address: string) {
	vm, m := &d.vm, &d.modules[module]
	h := js.keep(vm, js.object_value(m.blob))
	blob, _ := js.as_host(h)
	m.state, m.blob = .Failed, nil
	if m.type == .Script && !is_allowed(d, .Address, 0, address) {
		say(d, "The site does not allow a module from a Blob")
		return
	}
	type, has_type := js.string_utf8(vm, js.as_string(slot(blob, O_TYPE)^))
	if has_type && type_fits(m.type, type) {
		if bytes, has_room := body_bytes(vm, slot(blob, O_BYTES)^); has_room {
			js.burn(vm, len(bytes) / 16)
			module_read(d, module, string(bytes), address)
		}
	}
	js.exception_take(vm) // if there was no room
	ended_note(d)
	jobs_run(d)
}

@(private)
Reach :: enum u8 {
	Waits,
	Fine,
	Failed,
	Wrong,
}

// Whether all that a module needs is there. `module` is the first one that did not come or is wrong.
@(private)
module_reach :: proc "contextless" (d: ^Dom, from: u16) -> (reach: Reach, module: u16) {
	if from == 0 {
		return .Failed, 0
	}
	d.module_stamp += 1
	stamp := d.module_stamp
	walk := &d.module_walk
	walk[0] = from
	d.modules[from].stamp = stamp
	count := 1
	reach = .Fine
	for i := 0; i < count; i += 1 {
		m := &d.modules[walk[i]]
		switch m.state {
		case .Wanted, .Asked: return .Waits, 0
		case .Failed, .Wrong:
			if reach == .Fine {
				reach, module = .Failed if m.state == .Failed else .Wrong, walk[i]
			}
			continue
		case .Read:
		}
		for l in d.links[m.link:][:m.link_count] {
			if l.to == 0 {
				if reach == .Fine {
					reach, module = .Failed, 0
				}
			} else if d.modules[l.to].stamp != stamp {
				d.modules[l.to].stamp = stamp
				walk[count] = l.to
				count += 1
			}
		}
	}
	return
}

// -- Roots --

@(private)
root_new :: proc "contextless" (d: ^Dom) -> int {
	for &r, i in d.roots {
		if !r.in_use {
			r = {in_use = true}
			return i
		}
	}
	return -1
}

// Begins with a <script type=module>, for which `module_ready` and `module_run` take what this gives. Not in the middle of a
// script. -1: there is no such script any more, or no room.
module_begin :: proc "contextless" (d: ^Dom, script: html.Ref, by_parser: bool) -> (root: int) {
	id := html.find(doc(d), script)
	if id == 0 || d.ended != .None {
		return -1
	}
	root = root_new(d)
	if root < 0 {
		return
	}
	d.vm.temps_count = 0
	d.roots[root].node = script
	with, _ := attr_of(d, id, "crossorigin")
	m := Module{nonce = nonce_of(d, id), by_parser = by_parser, shares = html.same(with, "use-credentials")}
	room: [url.BYTES_MOST]u8
	if src, has := attr_of(d, id, "src"); has {
		if address, fine := address_of(d, room[:], src); fine && src != "" {
			d.roots[root].module = module_want(d, address, m)
		}
		ended_note(d)
		return
	}
	work :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
		r := (^Module_Root)(data)
		id := html.find(doc(d), r.node)
		v := text_in(d, id, only_own = true) or_return
		js.keep(&d.vm, v)
		taken := 0
		text := text_take(d, js.as_string(v), &taken) or_return
		if !is_allowed(d, .Inline, id, text) {
			say(d, "The site does not allow a script that stands in this page")
			r.module = 0
			return true
		}
		room: [url.BYTES_MOST]u8
		module_read(d, int(r.module), text, base_of(d, room[:]))
		return true
	}
	if d.roots[root].module = module_add(d, "", m); d.roots[root].module != 0 {
		d.modules[d.roots[root].module].state = .Failed // until it is read
		as_native(d, work, &d.roots[root])
	}
	jobs_run(d)
	return
}

// Whether it can run, or never will
module_ready :: proc "contextless" (d: ^Dom, root: int) -> bool {
	reach, _ := module_reach(d, d.roots[root].module)
	return reach != .Waits
}

// Runs it, or tells its <script> that this is not possible, as something of it did not come: then this is false.
// https://html.spec.whatwg.org/multipage/scripting.html#execute-the-script-element
module_run :: proc "contextless" (d: ^Dom, root: int) -> (came: bool) {
	r := &d.roots[root]
	node := r.node
	is_from_page := d.modules[r.module].hash == 0
	reach, broken := module_reach(d, r.module)
	switch reach {
	case .Waits: return true
	case .Failed:
		r^ = {}
		script_fail(d, node)
		return
	case .Wrong:
		r^ = {}
		reason_complain(d, js.vm_retained(&d.vm, d.modules[broken].error))
	case .Fine:
		promise, error := js.vm_module_run(&d.vm, d.modules[r.module].id)
		if error == .None {
			r.promise, r.runs = js.vm_retain(&d.vm, promise), true
		} else {
			r^ = {}
		}
	}
	jobs_run(d)
	if id := html.find(doc(d), node); id != 0 && !is_from_page && d.ended == .None {
		event_send(d, id, "load", {})
	}
	return true
}

@(private)
reason_complain :: proc "contextless" (d: ^Dom, reason: Value) {
	room: [url.BYTES_MOST]u8
	name, line, column := js.vm_error_place(&d.vm, reason, room[:])
	from := js.UNDEFINED
	if v, ok := text_value(&d.vm, name); ok && name != "" {
		from = js.keep(&d.vm, v)
	}
	complain(d, {value = reason, line = line, column = column, name = from})
}

@(private = "file")
IMPORT_VALUES :: 5 // of each `import()` in Dom.imports: where it stands, its nonce, the name, the promise, and a Blob or NULL

// A script has called `import()`. All else waits until it is over.
@(private)
import_asked :: proc "contextless" (vm: ^VM, user_ptr: rawptr, from: Value, owner: u32, specifier, promise: Value) -> (ok: bool) {
	d := (^Dom)(user_ptr)
	list := list_at(vm, &d.imports)
	(list != nil) or_return
	blob := blob_at(d, js.as_string(specifier)) // the script can take its address away before it is over
	return js.array_push_all(vm, list, from, js.int_value(i32(owner)), specifier, promise, js.object_value(blob) if blob != nil else js.NULL)
}

// Goes on with whatever modules wait for. True if it did something. Not in the middle of a script.
modules_step :: proc "contextless" (d: ^Dom) -> (did: bool) {
	vm := &d.vm
	if d.ended != .None {
		return
	}
	for d.imports != js.UNDEFINED && (^js.Array)(js.as_object(d.imports)).count > 0 {
		list := (^js.Array)(js.as_object(d.imports))
		vm.temps_count = 0
		root := root_new(d)
		if root < 0 {
			break // until another one is through
		}
		from, nonce, specifier, promise := list.items[0], u16(js.as_int(list.items[1])), list.items[2], list.items[3]
		blob, _ := js.as_host(list.items[4])
		if blob != nil {
			js.keep(vm, js.object_value(blob))
		}
		copy(list.items[:list.count - IMPORT_VALUES], list.items[IMPORT_VALUES:list.count])
		list.count -= IMPORT_VALUES
		list.length = list.count
		r := &d.roots[root]
		r.promise = js.vm_retain(vm, promise)
		js.keep(vm, from)
		room: [url.BYTES_MOST]u8
		name, has_name := js.string_utf8(vm, js.as_string(specifier))
		base, has_base := js.string_utf8(vm, js.as_string(from))
		if has_name && has_base && name_fits(name) {
			page: [url.BYTES_MOST]u8
			at := base
			if _, is_address := resolve(d, page[:], "", at); !is_address && !url.is_data(at) {
				at = base_of(d, page[:]) // what `eval` runs, for one
			}
			if address, is_known := module_resolve(d, name, at, room[:]); is_known {
				r.module = module_want(d, address, {nonce = nonce, blob = blob}, js.vm_import_type(promise))
			} else {
				name_complain(d, name)
			}
		}
		did = true
	}
	for i := 1; d.waits_for_text && i < d.module_count; i += 1 {
		if d.modules[i].state != .Wanted {
			continue
		}
		vm.temps_count = 0
		names := (^js.Array)(js.as_object(d.module_names))
		m := &d.modules[i]
		answer := Module_Answer.Refused
		address, has_room := js.string_utf8(vm, js.as_string(names.items[i]))
		if m.blob != nil && has_room && (m.type != .Css || d.view != nil) {
			module_unwrap(d, i, address)
			did = true
			if i == d.module_count - 1 {
				d.waits_for_text = false
			}
			continue
		}
		if d.hooks.module != nil && has_room && (m.type != .Css || d.view != nil) { // a worker has no sheets
			room: [NONCE_BYTES_MOST]u8
			nonce := ""
			if m.nonce != 0 {
				nonce = js.string_text(js.as_string(list_at(vm, &d.nonces).items[m.nonce]), room[:])
			}
			answer = d.hooks.module(d.hooks.user_ptr, i, address, nonce, m.by_parser, m.shares)
		}
		if answer == .Later {
			break
		}
		m.state = .Asked if answer == .Asked else .Failed
		if answer == .Here {
			module_unpack(d, i, address)
		}
		did = true
		if i == d.module_count - 1 {
			d.waits_for_text = false
		}
	}
	if d.ended != .None {
		return
	}
	for &r in d.roots {
		if !r.in_use {
			continue
		}
		vm.temps_count = 0
		if r.runs {
			state, value := js.vm_promise_look(vm, js.vm_retained(vm, r.promise))
			if state != .Pending {
				js.keep(vm, value)
				js.vm_release(vm, r.promise)
				r = {}
				did = true
				if state == .Rejected {
					reason_complain(d, value)
					jobs_run(d)
				}
			}
		} else if r.promise != 0 {
			reach, broken := module_reach(d, r.module)
			if reach == .Waits {
				continue
			}
			promise := js.keep(vm, js.vm_retained(vm, r.promise))
			module := r.module
			js.vm_release(vm, r.promise)
			r = {}
			#partial switch reach {
			case .Fine:  js.vm_import_run(vm, d.modules[module].id, promise)
			case .Wrong: js.vm_import_fail(vm, promise, js.vm_retained(vm, d.modules[broken].error))
			case:
				room: [url.BYTES_MOST]u8
				address := ""
				if broken != 0 {
					address = js.string_text(js.as_string(list_at(vm, &d.module_names).items[broken]), room[:])
				}
				js.vm_import_fail(vm, promise, address = address)
			}
			jobs_run(d)
			did = true
		}
		if d.ended != .None {
			return
		}
	}
	did |= sheet_links_step(d)
	return
}
