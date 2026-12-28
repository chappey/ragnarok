#+vet !unused-procedures
package dom

import "lib:web/js"

// What a script calls of IndexedDB. See indexed.odin for how it is kept and in which order it is done.


// The bytes of a key, behind what the place has already. https://w3c.github.io/IndexedDB/#convert-value-to-key
@(private = "file")
key_add :: proc "contextless" (d: ^Dom, p: ^Place, v: Value) -> bool {
	count, result := js.order_pack(v, p.bytes[p.count:min(p.count + BASE_KEY_BYTES, len(p.bytes) - 1)])
	switch result {
	case .Fine:
	case .Invalid: return throw_dom(d, .Data, "This is no key")
	case .Long:    return throw_dom(d, .Data, "The key is too long")
	}
	p.count += count
	return true
}

// -- indexedDB -- https://w3c.github.io/IndexedDB/#factory-interface

@(private)
FACTORY_METHODS := [?]js.Method{{"cmp", factory_compare, 2}, {"databases", factory_databases, 0}, {"deleteDatabase", factory_remove, 1}, {"open", factory_open, 1}}

@(private)
window_get_factory :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	h := kin_find(d, d.names, u32(Interface.Base_Factory))
	if h == nil {
		h = record_new(d, .Base_Factory, .Base_Factory, &RECORD_CLASS) or_return
		kin_note(d, d.names, u32(Interface.Base_Factory), h)
	}
	return js.object_value(h), true
}

@(private = "file")
opening :: proc "contextless" (vm: ^VM, this: Value, args: []Value, op: Base_Op) -> (result: Value, ok: bool) {
	d, _ := this_record(vm, this, .Base_Factory) or_return
	need(vm, args, 1) or_return
	name := js.keep(vm, js.string_value(arg_string(vm, args, 0) or_return))
	version := js.UNDEFINED
	if v := js.arg(args, 1); op == .Open && v != js.UNDEFINED {
		n := js.to_number(vm, v) or_return
		if !(n >= 1 && n < 1 << 53) {
			return js.UNDEFINED, js.throw_type(vm, "The version has to be a whole number from 1 on")
		}
		version = js.number_value(f64(u64(n)))
	}
	p: Place
	if count, right := js.order_pack(name, p.bytes[:BASE_KEY_BYTES]); right == .Fine {
		p.count = count
	} else {
		return js.UNDEFINED, js.throw_type(vm, "The name is too long")
	}
	base_lists(d) or_return
	key := place_value(vm, p.bytes[:p.count]) or_return
	r := request_new(d, .Base_Open_Request, op, js.NULL, js.NULL) or_return
	slot(r, R_STORE)^, slot(r, R_KEY)^, slot(r, R_LIMIT)^ = js.int_value(i32(Open_Stage.New)), key, version
	return js.object_value(r), js.array_push(vm, d.base_opens, js.object_value(r))
}

@(private = "file")
factory_open :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return opening(vm, this, args, .Open)
}

@(private = "file")
factory_remove :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return opening(vm, this, args, .Remove)
}

@(private = "file")
factory_compare :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_record(vm, this, .Base_Factory) or_return
	need(vm, args, 2) or_return
	keys: [2]Place
	for &p, i in keys {
		key_add(d, &p, args[i]) or_return
	}
	a, b := string(keys[0].bytes[:keys[0].count]), string(keys[1].bytes[:keys[1].count])
	return js.int_value(-1 if a < b else 1 if a > b else 0), true
}

// https://w3c.github.io/IndexedDB/#dom-idbfactory-databases
@(private = "file")
factory_databases :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, _ := this_record(vm, this, .Base_Factory) or_return
	promise := js.promise_pending(vm)
	(promise != nil) or_return
	js.keep(vm, js.object_value(promise))
	list := js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	if b := site_base(d); b != nil {
		first, end := under(b, .Database)
		for i in first ..< end {
			js.burn(vm, 4) or_return
			key, _ := base_entry(b, i)
			name := js.keep(vm, js.order_unpack(vm, key[1:]) or_return)
			_, version := database_find(b, place_value(vm, key[1:]) or_return)
			if is_new := made_now(d, key[1:]); version == 0 || is_new {
				continue
			}
			one := js.plain_new(vm)
			(one != nil) or_return
			js.keep(vm, js.object_value(one))
			js.define(vm, one, js.key_of(vm, "name") or_return, name) or_return
			js.define(vm, one, js.key_of(vm, "version") or_return, js.number_value(f64(version))) or_return
			js.array_push(vm, list, js.object_value(one)) or_return
		}
	}
	js.promise_resolve(vm, promise, js.object_value(list)) or_return
	return js.object_value(promise), true
}

// Whether a database is only there if the transaction that makes it gets through
@(private = "file")
made_now :: proc "contextless" (d: ^Dom, name: []u8) -> bool {
	if d.base_live == nil {
		return false
	}
	for v in d.base_live.items[:d.base_live.count] {
		tx, _ := js.as_host(v)
		link, _ := js.as_host(slot(tx, T_LINK)^)
		if slot(tx, T_OLD)^ == js.int_value(0) && string(bytes_of(slot(link, LINK_NAME)^)) == string(name) {
			return true
		}
	}
	return false
}

// -- Requests -- https://w3c.github.io/IndexedDB/#request-api

@(private)
REQUEST_BASE_ROWS := [?]js.Accessor_Row {
	{"readyState", request_get_state, nil, 0}, {"result", request_get_result, nil, R_RESULT}, {"error", request_get_result, nil, R_ERROR},
	{"source", request_get_slot, nil, R_SOURCE}, {"transaction", request_get_slot, nil, R_TX},
}

@(private)
request_new :: proc "contextless" (d: ^Dom, which: Interface, op: Base_Op, source, tx: Value) -> (r: ^js.Host, ok: bool) {
	r = record_new(d, which, .Base_Request, &RECORD_CLASS, js.FALSE, js.UNDEFINED, js.NULL, source, tx, js.int_value(i32(op)), js.int_value(0), js.int_value(0),
		js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.int_value(0)) or_return
	js.keep(&d.vm, js.object_value(r))
	return r, true
}

@(private = "file")
request_get_state :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, r := this_record(vm, this, .Base_Request) or_return
	return text_value(vm, "done" if slot(r, R_DONE)^ == js.TRUE else "pending")
}

@(private = "file")
request_get_result :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	d, r := this_record(vm, this, .Base_Request) or_return
	if slot(r, R_DONE)^ != js.TRUE {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "The request is not finished")
	}
	return slot(r, what)^, true
}

@(private = "file")
request_get_slot :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	_, r := this_record(vm, this, .Base_Request) or_return
	return slot(r, what)^, true
}

@(private = "file")
request_place :: proc "contextless" (vm: ^VM, r, tx: ^js.Host) -> (result: Value, ok: bool) {
	return js.object_value(r), js.array_push(vm, (^js.Array)(js.as_object(slot(tx, T_QUEUE)^)), js.object_value(r))
}

// -- Lists of names -- https://html.spec.whatwg.org/multipage/common-dom-interfaces.html#the-domstringlist-interface

@(private)
NAMES_METHODS := [?]js.Method{{"contains", names_contains, 1}, {"item", names_item, 1}}
@(private)
NAMES_ROWS := [?]js.Accessor_Row{{"length", names_get_length, nil, 0}}
@(private = "file")
NAMES_CLASS := js.Host_Class{find = names_find, keys = names_keys, trace = record_trace}

@(private = "file")
names_new :: proc "contextless" (d: ^Dom, list: ^js.Array) -> (result: Value, ok: bool) {
	h := record_new(d, .Text_List, .Text_List, &NAMES_CLASS, js.object_value(list)) or_return
	return js.object_value(h), true
}

@(private = "file")
names_in :: proc "contextless" (h: ^js.Host) -> []Value {
	list := (^js.Array)(js.as_object(slot(h, 0)^))
	return list.items[:list.count]
}

@(private = "file")
names_find :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (value: Value, flags: js.Property_Flags, has, ok: bool) {
	if all := names_in(h); js.is_int(key) && js.as_int(key) >= 0 && int(js.as_int(key)) < len(all) {
		return all[js.as_int(key)], {.Enumerable, .Configurable}, true, true
	}
	return js.UNDEFINED, {}, false, true
}

@(private = "file")
names_keys :: proc "contextless" (vm: ^VM, h: ^js.Host, list: ^js.Array, all: bool) -> bool {
	for i in 0 ..< len(names_in(h)) {
		js.array_push(vm, list, js.count_value(i)) or_return
	}
	return true
}

@(private = "file")
names_get_length :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Text_List) or_return
	return js.count_value(len(names_in(h))), true
}

@(private = "file")
names_item :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	_, h := this_record(vm, this, .Text_List) or_return
	index := arg_count(vm, args, 0) or_return
	return names_in(h)[index] if index < len(names_in(h)) else js.NULL, true
}

@(private = "file")
names_contains :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	_, h := this_record(vm, this, .Text_List) or_return
	s := arg_string(vm, args, 0) or_return
	for v in names_in(h) {
		js.burn(vm, 1) or_return
		if js.string_equal(vm, js.as_string(v), s) {
			return js.TRUE, true
		}
	}
	return js.FALSE, true
}

// -- A connection -- https://w3c.github.io/IndexedDB/#database-interface

@(private)
LINK_BASE_METHODS := [?]js.Method{{"close", link_close, 0}, {"createObjectStore", link_create_store, 1}, {"deleteObjectStore", link_delete_store, 1}, {"transaction", link_transaction, 1}}
@(private)
LINK_BASE_ROWS := [?]js.Accessor_Row{{"name", link_get, nil, LINK_NAME}, {"version", link_get, nil, LINK_VERSION}, {"objectStoreNames", link_get_names, nil, 0}}

@(private = "file")
link_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	_, h := this_record(vm, this, .Base_Link) or_return
	if what == LINK_NAME {
		return js.order_unpack(vm, bytes_of(slot(h, what)^))
	}
	return slot(h, what)^, true
}

@(private = "file")
link_get_names :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Base_Link) or_return
	return names_new(d, names_of(d, site_base(d), .Store, int_of(h, LINK_ID)) or_return)
}

@(private = "file")
link_close :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Base_Link) or_return
	slot(h, LINK_CLOSED)^ = js.TRUE
	return js.UNDEFINED, true
}

// The transaction that changes the version, for what can only be done in it
@(private = "file")
version_tx :: proc "contextless" (d: ^Dom, link: ^js.Host) -> (b: ^Base, tx: ^js.Host, ok: bool) {
	is_there: bool
	if tx, is_there = js.as_host(slot(link, LINK_TX)^); !is_there || tx_state(tx) == .Over {
		return nil, nil, throw_dom(d, .Invalid_State, "This is only possible while the version changes")
	}
	if tx_state(tx) != .Active {
		return nil, nil, throw_dom(d, .Transaction_Inactive, "The transaction is not active")
	}
	b = site_base(d)
	return b, tx, b != nil || throw_dom(d, .Unknown, "This page cannot keep anything")
}

@(private = "file")
room_need :: proc "contextless" (d: ^Dom, tx: ^js.Host, has_room: bool) -> bool {
	if has_room {
		return true
	}
	tx_abort(d, tx, fault_value(d, {.Quota_Exceeded, NO_ROOM}) or_return) or_return
	return throw_dom(d, .Quota_Exceeded, NO_ROOM)
}

// A key path as it is kept: a text, or a list of texts. Null for none.
@(private = "file")
path_take :: proc "contextless" (d: ^Dom, v: Value) -> (path: Value, is_right, ok: bool) {
	vm := &d.vm
	if js.is_nullish(v) {
		return js.NULL, true, true
	}
	if js.is_array(v) {
		from := js.list_from(vm, v) or_return
		js.keep(vm, js.object_value(from))
		list := js.array_new(vm)
		(list != nil) or_return
		path, is_right = js.keep(vm, js.object_value(list)), from.count > 0
		for i in 0 ..< int(from.count) {
			s := js.to_string(vm, from.items[i]) or_return
			js.array_push(vm, list, js.string_value(s)) or_return
			is_right &&= path_is_right(js.string_utf8(vm, s) or_return)
		}
	} else {
		s := js.to_string(vm, v) or_return
		path = js.keep(vm, js.string_value(s))
		is_right = path_is_right(js.string_utf8(vm, s) or_return)
	}
	buffer: [BASE_KEY_BYTES]u8
	if _, result := js.order_pack(path, buffer[:]); result != .Fine {
		is_right = false
	}
	return path, is_right, true
}

@(private = "file")
name_fits :: proc "contextless" (d: ^Dom, name: Value) -> bool {
	buffer: [BASE_KEY_BYTES]u8
	_, result := js.order_pack(name, buffer[:])
	return result == .Fine || throw_dom(d, .Data, "The name is too long")
}

// https://w3c.github.io/IndexedDB/#dom-idbdatabase-createobjectstore
@(private = "file")
link_create_store :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, link := this_record(vm, this, .Base_Link) or_return
	need(vm, args, 1) or_return
	name := js.keep(vm, js.string_value(arg_string(vm, args, 0) or_return))
	options := js.arg(args, 1)
	options_check(vm, options) or_return
	h := Head{name = name, path = js.NULL}
	is_right := true
	if js.is_object(options) {
		h.flags = {.Auto} if js.to_boolean(option_get(vm, options, "autoIncrement") or_return) else {}
		h.path, is_right = path_take(d, option_get(vm, options, "keyPath") or_return) or_return
	}
	b, tx := version_tx(d, link) or_return
	if !is_right {
		return js.UNDEFINED, throw_dom(d, .Syntax, "This is no key path")
	}
	name_fits(d, name) or_return
	id := int_of(link, LINK_ID)
	if named_find(d, b, name, .Store, id) != 0 {
		return js.UNDEFINED, throw_dom(d, .Constraint, "There is a store with this name already")
	}
	if h.path != js.NULL {
		h.flags += {.Has_Path}
		if .Auto in h.flags && (js.is_object(h.path) || js.as_string(h.path).length == 0) {
			return js.UNDEFINED, throw_dom(d, .Invalid_Access, "Numbers cannot be put at this key path")
		}
	}
	store, has_room := serial_next(d, b, tx) or_return
	if has_room {
		has_room = head_put(d, b, tx, id, store, 0, h) or_return
	}
	room_need(d, tx, has_room) or_return
	return store_handle(d, b, tx, store)
}

@(private = "file")
link_delete_store :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, link := this_record(vm, this, .Base_Link) or_return
	need(vm, args, 1) or_return
	name := js.keep(vm, js.string_value(arg_string(vm, args, 0) or_return))
	b, tx := version_tx(d, link) or_return
	id := int_of(link, LINK_ID)
	store := named_find(d, b, name, .Store, id)
	if store == 0 {
		return js.UNDEFINED, throw_dom(d, .Not_Found, "There is no store with this name")
	}
	for part in ([?]Base_Part{.Store, .Index, .Record}) {
		first, end := under(b, part, id, store)
		tx_remove(d, b, tx, first, end) or_return
	}
	return js.UNDEFINED, true
}

// https://w3c.github.io/IndexedDB/#dom-idbdatabase-transaction
@(private = "file")
link_transaction :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, link := this_record(vm, this, .Base_Link) or_return
	need(vm, args, 1) or_return
	names: ^js.Array
	if _, is_list := host_in(args[0], .Text_List); js.is_object(args[0]) && (js.is_array(args[0]) || is_list) {
		names = js.list_from(vm, args[0]) or_return
	} else {
		names = js.array_of(vm, args[0])
		(names != nil) or_return
	}
	js.keep(vm, js.object_value(names))
	for i in 0 ..< int(names.count) {
		s := js.to_string(vm, names.items[i]) or_return
		names.items[i] = js.string_value(s)
	}
	mode := Tx_Mode.Read
	if v := js.arg(args, 1); v != js.UNDEFINED {
		s := js.to_string(vm, v) or_return
		js.keep(vm, js.string_value(s))
		switch js.string_utf8(vm, s) or_return {
		case "readonly":
		case "readwrite": mode = .Write
		case "versionchange": mode = .Version
		case: return js.UNDEFINED, js.throw_type(vm, "The mode has to be readonly or readwrite")
		}
	}
	durable := text_value(vm, "default") or_return
	js.keep(vm, durable)
	if options := js.arg(args, 2); js.is_object(options) {
		if v := option_get(vm, options, "durability") or_return; v != js.UNDEFINED {
			s := js.to_string(vm, v) or_return
			durable = js.keep(vm, js.string_value(s))
			switch js.string_utf8(vm, s) or_return {
			case "default", "strict", "relaxed":
			case: return js.UNDEFINED, js.throw_type(vm, "The durability has to be default, strict or relaxed")
			}
		}
	}
	if slot(link, LINK_TX)^ != js.NULL {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "The version of the database changes")
	}
	if slot(link, LINK_CLOSED)^ == js.TRUE {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "The connection is closed")
	}
	b := site_base(d)
	if b == nil {
		return js.UNDEFINED, throw_dom(d, .Unknown, "This page cannot keep anything")
	}
	stores := js.array_new(vm)
	(stores != nil) or_return
	js.keep(vm, js.object_value(stores))
	each: for name in names.items[:names.count] {
		id := named_find(d, b, name, .Store, int_of(link, LINK_ID))
		if id == 0 {
			return js.UNDEFINED, throw_dom(d, .Not_Found, "One of the stores is not in the database")
		}
		for old in stores.items[:stores.count] {
			if old == js.int_value(i32(id)) {
				continue each
			}
		}
		js.array_push(vm, stores, js.int_value(i32(id))) or_return
	}
	if stores.count == 0 {
		return js.UNDEFINED, throw_dom(d, .Invalid_Access, "A transaction needs a store")
	}
	if mode == .Version {
		return js.UNDEFINED, js.throw_type(vm, "The mode has to be readonly or readwrite")
	}
	tx := tx_new(d, b, link, mode, js.object_value(stores), durable) or_return
	return js.object_value(tx), true
}

// -- A transaction -- https://w3c.github.io/IndexedDB/#transaction

@(private)
TX_METHODS := [?]js.Method{{"abort", tx_abort_native, 0}, {"commit", tx_commit, 0}, {"objectStore", tx_store, 1}}
@(private)
TX_ROWS := [?]js.Accessor_Row {
	{"objectStoreNames", tx_get_names, nil, 0}, {"mode", tx_get_mode, nil, 0}, {"durability", tx_get_slot, nil, T_DURABLE}, {"db", tx_get_slot, nil, T_LINK},
	{"error", tx_get_slot, nil, T_ERROR},
}

@(private = "file")
tx_get_slot :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	_, tx := this_record(vm, this, .Base_Transaction) or_return
	return slot(tx, what)^, true
}

@(private = "file")
tx_get_mode :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, tx := this_record(vm, this, .Base_Transaction) or_return
	names := [Tx_Mode]string{.Read = "readonly", .Write = "readwrite", .Version = "versionchange"}
	return text_value(vm, names[Tx_Mode(int_of(tx, T_MODE))])
}

@(private = "file")
tx_get_names :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, tx := this_record(vm, this, .Base_Transaction) or_return
	b := site_base(d)
	if slot(tx, T_STORES)^ == js.UNDEFINED {
		return names_new(d, names_of(d, b, .Store, link_id(tx)) or_return)
	}
	list := js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	stores := (^js.Array)(js.as_object(slot(tx, T_STORES)^))
	for id in stores.items[:stores.count] {
		if b == nil {
			break
		}
		if h, has := head_get(d, b, link_id(tx), int(js.as_int(id)), 0) or_return; has {
			js.array_push(vm, list, h.name) or_return
			names_sort(vm, list)
		}
	}
	return names_new(d, list)
}

@(private = "file")
tx_abort_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, tx := this_record(vm, this, .Base_Transaction) or_return
	if state := tx_state(tx); state != .Active && state != .Idle {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "The transaction is through")
	}
	return js.UNDEFINED, tx_abort(d, tx, js.NULL)
}

@(private = "file")
tx_commit :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, tx := this_record(vm, this, .Base_Transaction) or_return
	if tx_state(tx) != .Active {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "The transaction is not active")
	}
	tx_state_set(tx, .Ends)
	return js.UNDEFINED, true
}

// https://w3c.github.io/IndexedDB/#dom-idbtransaction-objectstore
@(private = "file")
tx_store :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, tx := this_record(vm, this, .Base_Transaction) or_return
	need(vm, args, 1) or_return
	name := js.keep(vm, js.string_value(arg_string(vm, args, 0) or_return))
	b := site_base(d)
	if state := tx_state(tx); state == .Aborted || state == .Over || b == nil {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "The transaction is through")
	}
	id := named_find(d, b, name, .Store, link_id(tx))
	if id != 0 && slot(tx, T_STORES)^ != js.UNDEFINED {
		stores := (^js.Array)(js.as_object(slot(tx, T_STORES)^))
		has := false
		for one in stores.items[:stores.count] {
			has ||= one == js.int_value(i32(id))
		}
		id = id if has else 0
	}
	if id == 0 {
		return js.UNDEFINED, throw_dom(d, .Not_Found, "This store is not in the transaction")
	}
	return store_handle(d, b, tx, id)
}

// -- A store and its indexes -- https://w3c.github.io/IndexedDB/#object-store-interface

@(private)
STORE_METHODS := [?]js.Method {
	{"add", store_add, 1}, {"clear", store_clear, 0}, {"count", source_count, 0}, {"createIndex", store_create_index, 2}, {"delete", store_delete, 1},
	{"deleteIndex", store_delete_index, 1}, {"get", source_get, 1}, {"getAll", source_get_all, 0}, {"getAllKeys", source_get_all_keys, 0},
	{"getKey", source_get_key, 1}, {"index", store_index, 1}, {"openCursor", source_cursor, 0}, {"openKeyCursor", source_key_cursor, 0}, {"put", store_put_native, 1},
}
@(private)
STORE_ROWS := [?]js.Accessor_Row {
	{"name", handle_get, handle_set_name, S_NAME}, {"keyPath", handle_get, nil, S_PATH}, {"indexNames", store_get_names, nil, 0},
	{"transaction", handle_get, nil, S_TX}, {"autoIncrement", handle_get, nil, S_AUTO},
}
@(private)
INDEX_METHODS := [?]js.Method {
	{"count", source_count, 0}, {"get", source_get, 1}, {"getAll", source_get_all, 0}, {"getAllKeys", source_get_all_keys, 0}, {"getKey", source_get_key, 1},
	{"openCursor", source_cursor, 0}, {"openKeyCursor", source_key_cursor, 0},
}
@(private)
INDEX_ROWS := [?]js.Accessor_Row {
	{"name", handle_get, handle_set_name, I_NAME}, {"objectStore", handle_get, nil, I_STORE}, {"keyPath", handle_get, nil, I_PATH},
	{"multiEntry", handle_get, nil, I_MULTI}, {"unique", handle_get, nil, I_UNIQUE},
}

@(private = "file")
handle_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	h, is_host := js.as_host(this)
	if !is_host || what_of(h) != .Base_Store && what_of(h) != .Base_Index {
		return js.UNDEFINED, js.throw_type(vm, "Illegal invocation")
	}
	return slot(h, what)^, true
}

// The same object each time in one transaction
@(private = "file")
handle_find :: proc "contextless" (list: Value, id_slot, id: int) -> (v: Value, has: bool) {
	all := (^js.Array)(js.as_object(list))
	for one in all.items[:all.count] {
		if h, _ := js.as_host(one); int_of(h, id_slot) == id {
			return one, true
		}
	}
	return js.UNDEFINED, false
}

@(private = "file")
store_handle :: proc "contextless" (d: ^Dom, b: ^Base, tx: ^js.Host, id: int) -> (v: Value, ok: bool) {
	vm := &d.vm
	if old, has := handle_find(slot(tx, T_OBJECTS)^, S_ID, id); has {
		return old, true
	}
	head, _ := head_get(d, b, link_id(tx), id, 0) or_return
	kids := js.array_new(vm)
	(kids != nil) or_return
	js.keep(vm, js.object_value(kids))
	h := record_new(d, .Base_Store, .Base_Store, &RECORD_CLASS, js.object_value(tx), js.int_value(i32(id)), head.name, head.path, js.bool_value(.Auto in head.flags), js.object_value(kids)) or_return
	v = js.keep(vm, js.object_value(h))
	return v, js.array_push(vm, (^js.Array)(js.as_object(slot(tx, T_OBJECTS)^)), v)
}

@(private = "file")
index_handle :: proc "contextless" (d: ^Dom, b: ^Base, store: ^js.Host, id: int) -> (v: Value, ok: bool) {
	vm := &d.vm
	if old, has := handle_find(slot(store, S_KIDS)^, I_ID, id); has {
		return old, true
	}
	tx, _ := js.as_host(slot(store, S_TX)^)
	head, _ := head_get(d, b, link_id(tx), int_of(store, S_ID), id) or_return
	h := record_new(d, .Base_Index, .Base_Index, &RECORD_CLASS, js.object_value(store), js.int_value(i32(id)), head.name, head.path, js.bool_value(.Unique in head.flags), js.bool_value(.Multi in head.flags)) or_return
	v = js.keep(vm, js.object_value(h))
	return v, js.array_push(vm, (^js.Array)(js.as_object(slot(store, S_KIDS)^)), v)
}

@(private = "file")
Source :: struct {
	d:                 ^Dom,
	b:                 ^Base,
	h, tx:             ^js.Host,
	link, store, index: int,
	head:              Head, // of the store
}

@(private = "file")
is_there :: proc "contextless" (d: ^Dom, b: ^Base, link, store, index: int) -> bool {
	p: Place
	head_place(&p, link, store, index)
	_, found := base_find(b, p.bytes[:p.count])
	return found
}

// `this` as a store or an index that is still there, in a transaction that can be asked now
@(private = "file")
source_take :: proc "contextless" (vm: ^VM, this: Value, only_store := false) -> (s: Source, ok: bool) {
	is_host: bool
	s.d = of(vm)
	s.h, is_host = js.as_host(this)
	if !is_host || what_of(s.h) != .Base_Store && (only_store || what_of(s.h) != .Base_Index) {
		return s, js.throw_type(vm, "Illegal invocation")
	}
	store := s.h
	if what_of(s.h) == .Base_Index {
		s.index = int_of(s.h, I_ID)
		store, _ = js.as_host(slot(s.h, I_STORE)^)
	}
	s.store = int_of(store, S_ID)
	s.tx, _ = js.as_host(slot(store, S_TX)^)
	s.link, s.b = link_id(s.tx), site_base(s.d)
	state := tx_state(s.tx)
	if s.b == nil || state != .Aborted && state != .Over && (!is_there(s.d, s.b, s.link, s.store, 0) || s.index != 0 && !is_there(s.d, s.b, s.link, s.store, s.index)) {
		return s, throw_dom(s.d, .Invalid_State, "It was removed")
	}
	if state != .Active {
		return s, throw_dom(s.d, .Transaction_Inactive, "The transaction is not active")
	}
	s.head, _ = head_get(s.d, s.b, s.link, s.store, 0) or_return
	return s, true
}

@(private = "file")
write_need :: proc "contextless" (s: ^Source) -> bool {
	return Tx_Mode(int_of(s.tx, T_MODE)) != .Read || throw_dom(s.d, .Read_Only, "The transaction is only for reading")
}

@(private = "file")
request_of :: proc "contextless" (s: ^Source, op: Base_Op) -> (r: ^js.Host, ok: bool) {
	r = request_new(s.d, .Base_Request, op, js.object_value(s.h), js.object_value(s.tx)) or_return
	slot(r, R_STORE)^, slot(r, R_INDEX)^ = js.int_value(i32(s.store)), js.int_value(i32(s.index))
	return r, true
}

// From where to where a question goes. https://w3c.github.io/IndexedDB/#convert-value-to-key-range
@(private = "file")
range_take :: proc "contextless" (s: ^Source, r: ^js.Host, v: Value, needs_key: bool) -> bool {
	d, vm := s.d, &s.d.vm
	from, to: Place
	place_of(&from, .Record, s.link, s.store, s.index)
	place_of(&to, .Record, s.link, s.store, s.index)
	range, is_range := host_in(v, .Base_Range)
	switch {
	case js.is_nullish(v):
		if needs_key {
			return throw_dom(d, .Data, "A key is needed")
		}
		place_behind(&to)
	case is_range:
		if low := slot(range, K_LOW)^; low != js.UNDEFINED {
			key_add(d, &from, low) or_return
			if slot(range, K_LOW_OPEN)^ == js.TRUE {
				place_behind(&from)
			}
		}
		high := slot(range, K_HIGH)^
		if high != js.UNDEFINED {
			key_add(d, &to, high) or_return
		}
		if high == js.UNDEFINED || slot(range, K_HIGH_OPEN)^ != js.TRUE {
			place_behind(&to)
		}
	case:
		key_add(d, &from, v) or_return
		key_add(d, &to, v) or_return
		place_behind(&to)
	}
	slot(r, R_FROM)^ = place_value(vm, from.bytes[:from.count]) or_return
	slot(r, R_TO)^ = place_value(vm, to.bytes[:to.count]) or_return
	return true
}

@(private = "file")
source_ask :: proc "contextless" (vm: ^VM, this: Value, args: []Value, op: Base_Op) -> (result: Value, ok: bool) {
	only_one := op == .Get || op == .Get_Key
	h, is_host := js.as_host(this)
	if is_host && (what_of(h) == .Base_Store || what_of(h) == .Base_Index) && only_one {
		need(vm, args, 1) or_return
	}
	limit := 0
	if op == .Get_All || op == .Get_All_Keys {
		if v := js.arg(args, 1); v != js.UNDEFINED {
			n := js.to_number(vm, v) or_return
			if !(n > -1 && n < 1 << 32) {
				return js.UNDEFINED, js.throw_type(vm, "The count is no number from 0 on")
			}
			limit = int(n)
		}
	}
	s := source_take(vm, this) or_return
	r := request_of(&s, op) or_return
	range_take(&s, r, js.arg(args, 0), only_one) or_return
	slot(r, R_LIMIT)^ = js.count_value(limit)
	return request_place(vm, r, s.tx)
}

@(private = "file")
source_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return source_ask(vm, this, args, .Get)
}

@(private = "file")
source_get_key :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return source_ask(vm, this, args, .Get_Key)
}

@(private = "file")
source_get_all :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return source_ask(vm, this, args, .Get_All)
}

@(private = "file")
source_get_all_keys :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return source_ask(vm, this, args, .Get_All_Keys)
}

@(private = "file")
source_count :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return source_ask(vm, this, args, .Count)
}

// https://w3c.github.io/IndexedDB/#add-or-put
@(private = "file")
value_store :: proc "contextless" (s: ^Source, source, value, key: Value, has_key: bool, op: Base_Op) -> (result: Value, ok: bool) {
	d, vm := s.d, &s.d.vm
	write_need(s) or_return
	has_path := .Has_Path in s.head.flags
	if has_path && has_key {
		return js.UNDEFINED, throw_dom(d, .Data, "The key is in the value, so none can be given")
	}
	if !has_path && .Auto not_in s.head.flags && !has_key {
		return js.UNDEFINED, throw_dom(d, .Data, "A key is needed")
	}
	p: Place
	if has_key {
		key_add(d, &p, key) or_return
	}
	tx_state_set(s.tx, .Idle) // for getters that the copy runs
	copied, fine := js.clone(vm, value)
	if tx_state(s.tx) == .Idle {
		tx_state_set(s.tx, .Active)
	}
	fine or_return
	if tx_state(s.tx) != .Active {
		return js.UNDEFINED, throw_dom(d, .Transaction_Inactive, "The transaction is not active")
	}
	js.keep(vm, copied)
	if has_path {
		if found, has := path_get(d, copied, s.head.path) or_return; has {
			key_add(d, &p, found) or_return
		} else if .Auto not_in s.head.flags {
			return js.UNDEFINED, throw_dom(d, .Data, "The value has no key")
		} else if fits := path_put(d, copied, s.head.path) or_return; !fits {
			return js.UNDEFINED, throw_dom(d, .Data, "No key can be put into the value")
		}
	}
	r := request_of(s, op) or_return
	slot(r, R_SOURCE)^, slot(r, R_INDEX)^, slot(r, R_VALUE)^ = source, js.int_value(0), copied
	if p.count > 0 {
		slot(r, R_KEY)^ = place_value(vm, p.bytes[:p.count]) or_return
	}
	return request_place(vm, r, s.tx)
}

@(private = "file")
store_put_native :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := source_take(vm, this, true) or_return
	need(vm, args, 1) or_return
	return value_store(&s, this, args[0], js.arg(args, 1), js.arg(args, 1) != js.UNDEFINED, .Put)
}

@(private = "file")
store_add :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := source_take(vm, this, true) or_return
	need(vm, args, 1) or_return
	return value_store(&s, this, args[0], js.arg(args, 1), js.arg(args, 1) != js.UNDEFINED, .Add)
}

@(private = "file")
store_delete :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := source_take(vm, this, true) or_return
	need(vm, args, 1) or_return
	write_need(&s) or_return
	r := request_of(&s, .Delete) or_return
	range_take(&s, r, args[0], true) or_return
	return request_place(vm, r, s.tx)
}

@(private = "file")
store_clear :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s := source_take(vm, this, true) or_return
	write_need(&s) or_return
	r := request_of(&s, .Delete) or_return
	range_take(&s, r, js.UNDEFINED, false) or_return
	slot(r, R_LIMIT)^ = js.TRUE
	return request_place(vm, r, s.tx)
}

@(private = "file")
store_get_names :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Base_Store) or_return
	tx, _ := js.as_host(slot(h, S_TX)^)
	return names_new(d, names_of(d, site_base(d), .Index, link_id(tx), int_of(h, S_ID)) or_return)
}

@(private = "file")
store_index :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Base_Store) or_return
	need(vm, args, 1) or_return
	name := js.keep(vm, js.string_value(arg_string(vm, args, 0) or_return))
	tx, _ := js.as_host(slot(h, S_TX)^)
	b := site_base(d)
	if state := tx_state(tx); state == .Aborted || state == .Over || b == nil || !is_there(d, b, link_id(tx), int_of(h, S_ID), 0) {
		return js.UNDEFINED, throw_dom(d, .Invalid_State, "The transaction is through, or the store was removed")
	}
	id := named_find(d, b, name, .Index, link_id(tx), int_of(h, S_ID))
	if id == 0 {
		return js.UNDEFINED, throw_dom(d, .Not_Found, "There is no index with this name")
	}
	return index_handle(d, b, h, id)
}

// Checks what is only possible while the version changes.
@(private = "file")
shape_take :: proc "contextless" (vm: ^VM, h: ^js.Host, is_index := false) -> (b: ^Base, tx: ^js.Host, link, store: int, ok: bool) {
	d := of(vm)
	owner := h
	if is_index {
		owner, _ = js.as_host(slot(h, I_STORE)^)
	}
	tx, _ = js.as_host(slot(owner, S_TX)^)
	link, store, b = link_id(tx), int_of(owner, S_ID), site_base(d)
	if Tx_Mode(int_of(tx, T_MODE)) != .Version || b == nil || tx_state(tx) != .Aborted && tx_state(tx) != .Over && !is_there(d, b, link, store, int_of(h, I_ID) if is_index else 0) {
		ok = throw_dom(d, .Invalid_State, "This is only possible while the version changes, and before it was removed")
		return
	}
	return b, tx, link, store, tx_state(tx) == .Active || throw_dom(d, .Transaction_Inactive, "The transaction is not active")
}

// https://w3c.github.io/IndexedDB/#dom-idbobjectstore-createindex
@(private = "file")
store_create_index :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Base_Store) or_return
	need(vm, args, 2) or_return
	head := Head{name = js.keep(vm, js.string_value(arg_string(vm, args, 0) or_return)), flags = {.Has_Path}}
	is_right: bool
	path := args[1]
	if js.is_nullish(path) { // here they are texts like any other
		path = js.keep(vm, js.string_value(js.to_string(vm, path) or_return))
	}
	head.path, is_right = path_take(d, path) or_return
	options := js.arg(args, 2)
	options_check(vm, options) or_return
	if js.is_object(options) {
		head.flags += {.Multi} if js.to_boolean(option_get(vm, options, "multiEntry") or_return) else {}
		head.flags += {.Unique} if js.to_boolean(option_get(vm, options, "unique") or_return) else {}
	}
	b, tx, link, store := shape_take(vm, h) or_return
	name_fits(d, head.name) or_return
	if named_find(d, b, head.name, .Index, link, store) != 0 {
		return js.UNDEFINED, throw_dom(d, .Constraint, "There is an index with this name already")
	}
	if !is_right {
		return js.UNDEFINED, throw_dom(d, .Syntax, "This is no key path")
	}
	if js.is_object(head.path) && .Multi in head.flags {
		return js.UNDEFINED, throw_dom(d, .Invalid_Access, "An index with several key paths cannot have several entries for a record")
	}
	id, has_room := serial_next(d, b, tx) or_return
	if has_room {
		head.flags += {.New}
		has_room = head_put(d, b, tx, link, store, id, head) or_return
	}
	room_need(d, tx, has_room) or_return
	result = index_handle(d, b, h, id) or_return
	r := request_new(d, .Base_Request, .Fill, js.NULL, js.object_value(tx)) or_return
	slot(r, R_STORE)^, slot(r, R_INDEX)^ = js.int_value(i32(store)), js.int_value(i32(id))
	_ = request_place(vm, r, tx) or_return
	return result, true
}

@(private = "file")
store_delete_index :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Base_Store) or_return
	need(vm, args, 1) or_return
	name := js.keep(vm, js.string_value(arg_string(vm, args, 0) or_return))
	b, tx, link, store := shape_take(vm, h) or_return
	id := named_find(d, b, name, .Index, link, store)
	if id == 0 {
		return js.UNDEFINED, throw_dom(d, .Not_Found, "There is no index with this name")
	}
	for part in ([?]Base_Part{.Index, .Record}) {
		first, end := under(b, part, link, store, id)
		tx_remove(d, b, tx, first, end) or_return
	}
	return js.UNDEFINED, true
}

// Of a store or an index, while the version changes. https://w3c.github.io/IndexedDB/#dom-idbobjectstore-name
@(private = "file")
handle_set_name :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	h, is_host := js.as_host(this)
	if !is_host || what_of(h) != .Base_Store && what_of(h) != .Base_Index {
		return js.UNDEFINED, js.throw_type(vm, "Illegal invocation")
	}
	name := js.keep(vm, js.string_value(arg_string(vm, args, 0) or_return))
	is_index := what_of(h) == .Base_Index
	b, tx, link, store := shape_take(vm, h, is_index) or_return
	if js.string_equal(vm, js.as_string(name), js.as_string(slot(h, S_NAME)^)) {
		return js.UNDEFINED, true
	}
	name_fits(d, name) or_return
	if (named_find(d, b, name, .Index, link, store) if is_index else named_find(d, b, name, .Store, link)) != 0 {
		return js.UNDEFINED, throw_dom(d, .Constraint, "This name is taken")
	}
	id := int_of(h, I_ID) if is_index else 0
	head, _ := head_get(d, b, link, store, id) or_return
	head.name = name
	room_need(d, tx, head_put(d, b, tx, link, store, id, head) or_return) or_return
	slot(h, S_NAME)^ = name
	return js.UNDEFINED, true
}

#assert(S_NAME == I_NAME && S_ID == I_ID)

// -- Cursors -- https://w3c.github.io/IndexedDB/#cursor-interface

@(private)
CURSOR_METHODS := [?]js.Method {
	{"advance", cursor_advance, 1}, {"continue", cursor_continue, 0}, {"continuePrimaryKey", cursor_continue_primary, 2}, {"delete", cursor_delete, 0}, {"update", cursor_update, 1},
}
@(private)
CURSOR_ROWS := [?]js.Accessor_Row {
	{"source", cursor_get, nil, C_SOURCE}, {"direction", cursor_get_way, nil, 0}, {"key", cursor_get, nil, C_KEY}, {"primaryKey", cursor_get, nil, C_PRIMARY},
	{"request", cursor_get, nil, C_REQUEST},
}
@(private)
CURSOR_VALUE_ROWS := [?]js.Accessor_Row{{"value", cursor_get, nil, C_VALUE}}

@(private = "file", rodata)
WAYS := [Way]string{.Next = "next", .Next_Unique = "nextunique", .Prev = "prev", .Prev_Unique = "prevunique"}

@(private = "file")
cursor_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	_, c := this_record(vm, this, .Base_Cursor) or_return
	return slot(c, what)^, true
}

@(private = "file")
cursor_get_way :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, c := this_record(vm, this, .Base_Cursor) or_return
	return text_value(vm, WAYS[Way(int_of(c, C_WAY))])
}

@(private = "file")
cursor_open :: proc "contextless" (vm: ^VM, this: Value, args: []Value, bare: bool) -> (result: Value, ok: bool) {
	way := Way.Next
	if v := js.arg(args, 1); v != js.UNDEFINED {
		s := js.to_string(vm, v) or_return
		js.keep(vm, js.string_value(s))
		text := js.string_utf8(vm, s) or_return
		has := false
		for name, one in WAYS {
			if name == text {
				way, has = one, true
			}
		}
		if !has {
			return js.UNDEFINED, js.throw_type(vm, "There is no such direction")
		}
	}
	s := source_take(vm, this) or_return
	r := request_of(&s, .Step) or_return
	range_take(&s, r, js.arg(args, 0), false) or_return
	c := record_new(s.d, .Base_Cursor if bare else .Base_Cursor_Value, .Base_Cursor, &RECORD_CLASS, this, js.object_value(r), js.int_value(i32(way)), js.UNDEFINED, js.UNDEFINED, js.UNDEFINED,
		js.UNDEFINED, js.FALSE, js.bool_value(bare)) or_return
	slot(r, R_VALUE)^ = js.object_value(c)
	return request_place(vm, r, s.tx)
}

@(private = "file")
source_cursor :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return cursor_open(vm, this, args, false)
}

@(private = "file")
source_key_cursor :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return cursor_open(vm, this, args, true)
}

// A cursor that stands on a record
@(private = "file")
cursor_take :: proc "contextless" (vm: ^VM, this: Value, writes := false) -> (s: Source, c: ^js.Host, ok: bool) {
	_, c = this_record(vm, this, .Base_Cursor) or_return
	s = source_take(vm, slot(c, C_SOURCE)^) or_return
	if writes {
		write_need(&s) or_return
	}
	if slot(c, C_HAS)^ != js.TRUE || writes && slot(c, C_BARE)^ == js.TRUE {
		return s, c, throw_dom(s.d, .Invalid_State, "The cursor is on its way, at its end, or has no value")
	}
	return s, c, true
}

@(private = "file")
cursor_go :: proc "contextless" (vm: ^VM, s: ^Source, c: ^js.Host, steps: f64) -> (result: Value, ok: bool) {
	r, _ := js.as_host(slot(c, C_REQUEST)^)
	slot(c, C_HAS)^ = js.FALSE
	slot(r, R_DONE)^, slot(r, R_RESULT)^, slot(r, R_LIMIT)^ = js.FALSE, js.UNDEFINED, js.number_value(steps)
	_ = request_place(vm, r, s.tx) or_return
	return js.UNDEFINED, true
}

@(private = "file")
cursor_advance :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _ = this_record(vm, this, .Base_Cursor) or_return
	need(vm, args, 1) or_return
	n := js.to_number(vm, args[0]) or_return
	if !(n >= 1 && n < 1 << 32) {
		return js.UNDEFINED, js.throw_type(vm, "The count has to be a whole number from 1 on")
	}
	s, c := cursor_take(vm, this) or_return
	return cursor_go(vm, &s, c, f64(u64(n)))
}

@(private = "file")
cursor_continue :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s, c := cursor_take(vm, this) or_return
	if key := js.arg(args, 0); key != js.UNDEFINED {
		cursor_jump(&s, c, key, js.UNDEFINED) or_return
	}
	return cursor_go(vm, &s, c, 1)
}

@(private = "file")
cursor_continue_primary :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _ = this_record(vm, this, .Base_Cursor) or_return
	need(vm, args, 2) or_return
	c, _ := js.as_host(this)
	s := source_take(vm, slot(c, C_SOURCE)^) or_return
	if way := Way(int_of(c, C_WAY)); s.index == 0 || way == .Next_Unique || way == .Prev_Unique {
		return js.UNDEFINED, throw_dom(s.d, .Invalid_Access, "This is only for a cursor of an index that leaves out nothing")
	}
	if slot(c, C_HAS)^ != js.TRUE {
		return js.UNDEFINED, throw_dom(s.d, .Invalid_State, "The cursor is on its way, or at its end")
	}
	cursor_jump(&s, c, args[0], args[1]) or_return
	return cursor_go(vm, &s, c, 1)
}

// Leaves out what is before a key, which has to be farther than where the cursor is.
@(private = "file")
cursor_jump :: proc "contextless" (s: ^Source, c: ^js.Host, key, primary: Value) -> bool {
	d, vm := s.d, &s.d.vm
	r, _ := js.as_host(slot(c, C_REQUEST)^)
	p: Place
	place_of(&p, .Record, s.link, s.store, s.index)
	key_add(d, &p, key) or_return
	at := bytes_of(slot(c, C_AT)^)
	if primary != js.UNDEFINED {
		key_add(d, &p, primary) or_return
	} else if s.index != 0 {
		at = at[:len(at) - len(primary_of(at, s.index))]
	}
	way := Way(int_of(c, C_WAY))
	if is_up := way == .Next || way == .Next_Unique; is_up {
		if string(p.bytes[:p.count]) <= string(at) {
			return throw_dom(d, .Data, "The key is not behind the cursor")
		}
		if string(p.bytes[:p.count]) > string(bytes_of(slot(r, R_FROM)^)) {
			slot(r, R_FROM)^ = place_value(vm, p.bytes[:p.count]) or_return
		}
		return true
	}
	if string(p.bytes[:p.count]) >= string(at) {
		return throw_dom(d, .Data, "The key is not before the cursor")
	}
	place_behind(&p)
	if string(p.bytes[:p.count]) < string(bytes_of(slot(r, R_TO)^)) {
		slot(r, R_TO)^ = place_value(vm, p.bytes[:p.count]) or_return
	}
	return true
}

@(private = "file")
cursor_delete :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	s, c := cursor_take(vm, this, true) or_return
	r := request_of(&s, .Delete) or_return
	slot(r, R_SOURCE)^ = this
	s.index = 0
	range_take(&s, r, slot(c, C_PRIMARY)^, true) or_return
	return request_place(vm, r, s.tx)
}

// https://w3c.github.io/IndexedDB/#dom-idbcursor-update
@(private = "file")
cursor_update :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, _ = this_record(vm, this, .Base_Cursor) or_return
	need(vm, args, 1) or_return
	s, c := cursor_take(vm, this, true) or_return
	primary := js.keep(vm, js.order_unpack(vm, primary_of(bytes_of(slot(c, C_AT)^), s.index)) or_return) // a script may have changed what it was given
	if .Has_Path not_in s.head.flags {
		return value_store(&s, this, args[0], primary, true, .Put)
	}
	result = value_store(&s, this, args[0], js.UNDEFINED, false, .Put) or_return
	r, _ := js.as_host(result)
	if string(bytes_of(slot(r, R_KEY)^)) != string(primary_of(bytes_of(slot(c, C_AT)^), s.index)) {
		queue := (^js.Array)(js.as_object(slot(s.tx, T_QUEUE)^))
		list_drop(queue, int(queue.count) - 1)
		return js.UNDEFINED, throw_dom(s.d, .Data, "The value has another key")
	}
	return result, true
}

// -- Ranges of keys -- https://w3c.github.io/IndexedDB/#keyrange

@(private = "file")
K_LOW, K_HIGH, K_LOW_OPEN, K_HIGH_OPEN :: 0, 1, 2, 3

@(private)
RANGE_KEY_METHODS := [?]js.Method{{"includes", range_includes, 1}}
@(private)
RANGE_KEY_STATICS := [?]js.Method{{"bound", range_bound, 2}, {"lowerBound", range_lower, 1}, {"only", range_only, 1}, {"upperBound", range_upper, 1}}
@(private)
RANGE_KEY_ROWS := [?]js.Accessor_Row {
	{"lower", range_key_get, nil, K_LOW}, {"upper", range_key_get, nil, K_HIGH}, {"lowerOpen", range_key_get, nil, K_LOW_OPEN}, {"upperOpen", range_key_get, nil, K_HIGH_OPEN},
}

@(private = "file")
range_key_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	_, h := this_record(vm, this, .Base_Range) or_return
	return slot(h, what)^, true
}

// Of copies of the keys. An end that is undefined is none.
@(private = "file")
range_make :: proc "contextless" (vm: ^VM, low, high: Value, has_low, has_high, low_open, high_open: bool) -> (result: Value, ok: bool) {
	d := of(vm)
	ends: [2]Place
	keys := [2]Value{js.UNDEFINED, js.UNDEFINED}
	for &p, i in ends {
		if has_low if i == 0 else has_high {
			key_add(d, &p, low if i == 0 else high) or_return
			keys[i] = js.keep(vm, js.order_unpack(vm, p.bytes[:p.count]) or_return)
		}
	}
	if has_low && has_high {
		a, b := string(ends[0].bytes[:ends[0].count]), string(ends[1].bytes[:ends[1].count])
		if a > b || a == b && (low_open || high_open) {
			return js.UNDEFINED, throw_dom(d, .Data, "There is no key in such a range")
		}
	}
	h := record_new(d, .Base_Range, .Base_Range, &RECORD_CLASS, keys[0], keys[1], js.bool_value(low_open), js.bool_value(high_open)) or_return
	return js.object_value(h), true
}

@(private = "file")
range_only :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	return range_make(vm, args[0], args[0], true, true, false, false)
}

@(private = "file")
range_lower :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	return range_make(vm, args[0], js.UNDEFINED, true, false, js.to_boolean(js.arg(args, 1)), true)
}

@(private = "file")
range_upper :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	return range_make(vm, js.UNDEFINED, args[0], false, true, true, js.to_boolean(js.arg(args, 1)))
}

@(private = "file")
range_bound :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 2) or_return
	return range_make(vm, args[0], args[1], true, true, js.to_boolean(js.arg(args, 2)), js.to_boolean(js.arg(args, 3)))
}

@(private = "file")
range_includes :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Base_Range) or_return
	need(vm, args, 1) or_return
	p: Place
	key_add(d, &p, args[0]) or_return
	key := string(p.bytes[:p.count])
	for i in 0 ..< 2 {
		if slot(h, K_LOW + i)^ == js.UNDEFINED {
			continue
		}
		end: Place
		key_add(d, &end, slot(h, K_LOW + i)^) or_return
		one := string(end.bytes[:end.count])
		if key == one && slot(h, K_LOW_OPEN + i)^ == js.TRUE || (key < one if i == 0 else key > one) {
			return js.FALSE, true
		}
	}
	return js.TRUE, true
}
