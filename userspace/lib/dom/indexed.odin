#+vet !unused-procedures
package dom

import "lib:js"

/*
IndexedDB: transactions, and what runs in them. https://w3c.github.io/IndexedDB/
indexed_script.odin has what a script calls. All of it is kept in one Base for each site, whose keys begin with

	0 name of a database                          -> its id and version
	1 database, store                             -> Store_Head, name, key path
	2 database, store, index                      -> flags, name, key path
	3 database, store, 0, key                     -> the value, after js.pack
	3 database, store, index, key, primary key    -> nothing
	4                                             -> the last id that was given

Ids have four bytes, the highest first, and names, key paths and keys are as js.order_pack writes them. So each question is
about the keys from one text of bytes to another one, and `behind` a key is what begins with it and 0xFF.

A script asks, and `base_run` answers one thing at a time as a timer. Transactions are in one list in the order in which they
were made; one can run when none before it that uses the same store writes, or it does. What it changes is changed at once,
and it notes what was there, to put it back if it is given up.
*/

BASE_KEY_BYTES :: 2048 // our choice: of one key of a script
@(private)
PLACE_BYTES :: 13 + 2 * BASE_KEY_BYTES + 1

@(private)
Place :: struct {
	count: int,
	bytes: [PLACE_BYTES]u8,
}

@(private)
Base_Part :: enum u8 {Database, Store, Index, Record, Serial}

// The slots of the records. An id is an Int, bytes are an ArrayBuffer that no script has.
@(private)
LINK_NAME, LINK_ID, LINK_VERSION, LINK_CLOSED, LINK_TX :: 0, 1, 2, 3, 4 // an IDBDatabase
@(private)
T_LINK, T_MODE, T_STATE, T_STORES, T_QUEUE, T_UNDO, T_ERROR, T_OBJECTS, T_OPEN, T_OLD, T_DURABLE :: 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10
@(private)
S_TX, S_ID, S_NAME, S_PATH, S_AUTO, S_KIDS :: 0, 1, 2, 3, 4, 5 // an IDBObjectStore
@(private)
I_STORE, I_ID, I_NAME, I_PATH, I_UNIQUE, I_MULTI :: 0, 1, 2, 3, 4, 5 // an IDBIndex
@(private)
R_DONE, R_RESULT, R_ERROR, R_SOURCE, R_TX, R_OP, R_STORE, R_INDEX, R_FROM, R_TO, R_VALUE, R_KEY, R_LIMIT :: 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
@(private)
C_SOURCE, C_REQUEST, C_WAY, C_AT, C_KEY, C_PRIMARY, C_VALUE, C_HAS, C_BARE :: 0, 1, 2, 3, 4, 5, 6, 7, 8 // an IDBCursor

@(private)
Tx_Mode :: enum i32 {Read, Write, Version}
@(private)
Tx_State :: enum i32 {
	Active, // a script can ask it for something now
	Idle,
	Ends, // nothing more is asked
	Aborted, // all is put back, but not everybody was told
	Over,
}
@(private)
Base_Op :: enum i32 {Put, Add, Get, Get_Key, Get_All, Get_All_Keys, Count, Delete, Step, Fill, Open, Remove}
@(private)
Way :: enum i32 {Next, Next_Unique, Prev, Prev_Unique}

// Of a request to open or to remove a database, in R_STORE
@(private)
Open_Stage :: enum i32 {
	New,
	Blocked, // and the script knows that one has not
	Runs, // its transaction
	Made, // that is through
	Failed,
}

@(private)
Fault :: struct {
	error:   Error,
	message: string,
}

@(private)
STORE_HEAD_BYTES :: 9 // flags, and the next number of the key generator
@(private)
Head_Flag :: enum u8 {
	Auto,
	Has_Path,
	Unique,
	Multi,
	New, // an index that has not been given what its store has. What is put before that does not see it.
}

// -- Places --

@(private)
place_add :: proc "contextless" (p: ^Place, bytes: []u8) {
	p.count += copy(p.bytes[p.count:], bytes)
}

@(private)
place_of :: proc "contextless" (p: ^Place, part: Base_Part, ids: ..int) {
	p.bytes[0], p.count = u8(part), 1
	for id in ids {
		place_add(p, {u8(id >> 24), u8(id >> 16), u8(id >> 8), u8(id)})
	}
}

@(private)
place_behind :: proc "contextless" (p: ^Place) {
	place_add(p, {0xFF})
}

@(private)
place_value :: proc "contextless" (vm: ^VM, bytes: []u8) -> (v: Value, ok: bool) {
	b := js.vm_new_buffer(vm, len(bytes)) or_return
	copy(b.bytes[:b.length], bytes)
	return js.keep(vm, js.object_value(b)), true
}

@(private)
bytes_of :: proc "contextless" (v: Value) -> []u8 {
	bytes, _ := js.vm_bytes(v)
	return bytes
}

@(private)
id_at :: proc "contextless" (key: []u8, at: int) -> int {
	if at + 4 > len(key) {
		return 0
	}
	return (int(key[at]) << 24 | int(key[at + 1]) << 16 | int(key[at + 2]) << 8 | int(key[at + 3])) & 0x3FFF_FFFF
}

@(private)
number_get :: proc "contextless" (bytes: []u8) -> (n: u64) {
	for byte, i in bytes[:min(len(bytes), 8)] {
		n |= u64(byte) << uint(8 * i)
	}
	return
}

@(private)
number_set :: proc "contextless" (bytes: []u8, n: u64) {
	for &byte, i in bytes {
		byte = u8(n >> uint(8 * i))
	}
}

@(private)
range_of :: proc "contextless" (b: ^Base, from, to: []u8) -> (first, end: int) {
	first, _ = base_find(b, from)
	end, _ = base_find(b, to)
	return first, max(first, end)
}

@(private)
under :: proc "contextless" (b: ^Base, part: Base_Part, ids: ..int) -> (first, end: int) {
	p: Place
	place_of(&p, part, ..ids)
	first, _ = base_find(b, p.bytes[:p.count])
	place_behind(&p) // An id never begins with 0xFF, nor does a key.
	end, _ = base_find(b, p.bytes[:p.count])
	return
}

// -- What is written --

// The site has none if it has no place for it.
@(private)
site_base :: proc "contextless" (d: ^Dom, room := 0) -> ^Base {
	return d.hooks.base(d.hooks.user_ptr, room) if d.hooks.base != nil else nil
}

@(private)
base_write :: proc "contextless" (d: ^Dom, b: ^Base, key, value: []u8) -> bool {
	spend(d, (len(key) + len(value)) / 64 + 8)
	return base_put(b, key, value) || site_base(d, BASE_HEAD + len(key) + len(value) + 4) == b && base_put(b, key, value)
}

@(private)
undo_note :: proc "contextless" (d: ^Dom, b: ^Base, tx: ^js.Host, key: []u8) -> bool {
	vm := &d.vm
	mark := vm.temps_count
	defer vm.temps_count = mark
	if slot(tx, T_UNDO)^ == js.UNDEFINED {
		list := js.array_new(vm)
		(list != nil) or_return
		slot(tx, T_UNDO)^ = js.object_value(list)
		b.open += 1
	}
	list := (^js.Array)(js.as_object(slot(tx, T_UNDO)^))
	name := place_value(vm, key) or_return
	old := js.UNDEFINED
	if index, found := base_find(b, key); found {
		_, there := base_entry(b, index)
		old = place_value(vm, there) or_return
	}
	return js.array_push_all(vm, list, name, old)
}

// `has_room` is false if the site has no more, and then the transaction has to be given up. Not ok if the script has to end.
@(private)
tx_put :: proc "contextless" (d: ^Dom, b: ^Base, tx: ^js.Host, key, value: []u8) -> (has_room, ok: bool) {
	undo_note(d, b, tx, key) or_return
	return base_write(d, b, key, value), true
}

@(private)
tx_remove :: proc "contextless" (d: ^Dom, b: ^Base, tx: ^js.Host, from, to: int) -> bool {
	for i in from ..< to {
		js.burn(&d.vm, 2) or_return
		key, _ := base_entry(b, i)
		undo_note(d, b, tx, key) or_return
	}
	base_remove(b, from, to)
	return true
}

// No script runs here, and nothing is taken from its memory: this is also for when the page goes. All of it was there before,
// one step after the other, so it fits.
@(private)
undo :: proc "contextless" (b: ^Base, tx: ^js.Host) {
	if slot(tx, T_UNDO)^ == js.UNDEFINED {
		return
	}
	list := (^js.Array)(js.as_object(slot(tx, T_UNDO)^))
	for i := int(list.count) - 2; i >= 0; i -= 2 {
		key := bytes_of(list.items[i])
		if old := list.items[i + 1]; old != js.UNDEFINED {
			base_put(b, key, bytes_of(old))
		} else if index, found := base_find(b, key); found {
			base_remove(b, index, index + 1)
		}
	}
	undo_forget(b, tx)
}

@(private)
undo_forget :: proc "contextless" (b: ^Base, tx: ^js.Host) {
	if slot(tx, T_UNDO)^ != js.UNDEFINED {
		slot(tx, T_UNDO)^ = js.UNDEFINED
		b.open -= 1
	}
}

@(private)
serial_next :: proc "contextless" (d: ^Dom, b: ^Base, tx: ^js.Host) -> (id: int, has_room, ok: bool) {
	key := [1]u8{u8(Base_Part.Serial)}
	if index, found := base_find(b, key[:]); found {
		_, value := base_entry(b, index)
		id = int(number_get(value) & 0x3FFF_FFFF)
	}
	id += 1
	bytes: [4]u8
	number_set(bytes[:], u64(id))
	has_room, ok = tx_put(d, b, tx, key[:], bytes[:])
	return
}

// -- What is there --

@(private)
database_find :: proc "contextless" (b: ^Base, name: Value) -> (id: int, version: u64) {
	p: Place
	place_of(&p, .Database)
	place_add(&p, bytes_of(name))
	if index, found := base_find(b, p.bytes[:p.count]); found {
		if _, value := base_entry(b, index); len(value) == 12 {
			id, version = int(number_get(value[:4]) & 0x3FFF_FFFF), number_get(value[4:]) & (1 << 53 - 1)
		}
	}
	return
}

@(private)
Head :: struct {
	flags:      bit_set[Head_Flag; u8],
	next:       f64, // of a store
	name, path: Value,
}

// What is written of a store, or of an index if that is not 0. `has` is false if there is none.
@(private)
head_get :: proc "contextless" (d: ^Dom, b: ^Base, link, store, index: int) -> (h: Head, has, ok: bool) {
	p: Place
	head_place(&p, link, store, index)
	at := base_find(b, p.bytes[:p.count]) or_else -1
	if at < 0 {
		return h, false, true
	}
	_, value := base_entry(b, at)
	if len(value) < STORE_HEAD_BYTES {
		return h, false, true
	}
	h.flags = transmute(bit_set[Head_Flag; u8])value[0]
	h.next = f64(number_get(value[1:9]) & (1 << 54 - 1))
	h.path = js.NULL
	h.name = js.keep(&d.vm, js.order_unpack(&d.vm, value[9:]) or_return)
	if .Has_Path in h.flags {
		h.path = js.keep(&d.vm, js.order_unpack(&d.vm, value[9 + js.order_size(value[9:]):]) or_return)
	}
	return h, js.is_string(h.name), true
}

@(private)
head_place :: proc "contextless" (p: ^Place, link, store, index: int) {
	if index == 0 {
		place_of(p, .Store, link, store)
	} else {
		place_of(p, .Index, link, store, index)
	}
}

@(private)
head_put :: proc "contextless" (d: ^Dom, b: ^Base, tx: ^js.Host, link, store, index: int, h: Head) -> (has_room, ok: bool) {
	p: Place
	value: [STORE_HEAD_BYTES + 2 * BASE_KEY_BYTES]u8
	value[0] = transmute(u8)h.flags
	number_set(value[1:9], u64(h.next))
	count, _ := js.order_pack(h.name, value[9:][:BASE_KEY_BYTES])
	count += 9
	if .Has_Path in h.flags {
		more, _ := js.order_pack(h.path, value[count:][:BASE_KEY_BYTES])
		count += more
	}
	head_place(&p, link, store, index)
	return tx_put(d, b, tx, p.bytes[:p.count], value[:count])
}

// The id of the store of a database, or of the index of a store, that has this name, or 0
@(private)
named_find :: proc "contextless" (d: ^Dom, b: ^Base, name: Value, part: Base_Part, ids: ..int) -> int {
	wanted: [BASE_KEY_BYTES]u8
	count, _ := js.order_pack(name, wanted[:])
	first, end := under(b, part, ..ids)
	for i in first ..< end {
		spend(d, 2)
		key, value := base_entry(b, i)
		if len(value) > STORE_HEAD_BYTES && string(value[9:][:js.order_size(value[9:])]) == string(wanted[:count]) {
			return id_at(key, len(key) - 4)
		}
	}
	return 0
}

// All names, in their order
@(private)
names_of :: proc "contextless" (d: ^Dom, b: ^Base, part: Base_Part, ids: ..int) -> (list: ^js.Array, ok: bool) {
	vm := &d.vm
	list = js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	if b == nil {
		return list, true
	}
	first, end := under(b, part, ..ids)
	for i in first ..< end {
		_, value := base_entry(b, i)
		if len(value) <= STORE_HEAD_BYTES {
			continue
		}
		if name := js.order_unpack(vm, value[9:]) or_return; js.is_string(name) {
			js.array_push(vm, list, name) or_return
			names_sort(vm, list)
		}
	}
	return list, true
}

// Puts the last one where it belongs.
@(private)
names_sort :: proc "contextless" (vm: ^VM, list: ^js.Array) {
	for i := int(list.count) - 1; i > 0 && js.string_compare(vm, js.as_string(list.items[i - 1]), js.as_string(list.items[i])) > 0; i -= 1 {
		list.items[i - 1], list.items[i] = list.items[i], list.items[i - 1]
	}
}

// -- Key paths -- https://w3c.github.io/IndexedDB/#key-path-construct

@(private)
path_next :: proc "contextless" (rest: ^string) -> (name: string, ok: bool) {
	if rest^ == "" {
		return
	}
	for i in 0 ..< len(rest^) {
		if rest^[i] == '.' {
			name, rest^ = rest^[:i], rest^[i + 1:]
			return name, true
		}
	}
	name, rest^ = rest^, ""
	return name, true
}

@(private)
path_is_right :: proc "contextless" (path: string) -> bool {
	at_begin := true
	for c in path {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '_', '$', 0x80 ..= 0x10FFFF: at_begin = false
		case '0' ..= '9': (!at_begin) or_return
		case '.':
			(!at_begin) or_return
			at_begin = true
		case: return false
		}
	}
	return !at_begin || path == ""
}

// What a path leads to in a copy. `has` is false if a part of it is not there.
@(private)
path_get :: proc "contextless" (d: ^Dom, from, path: Value) -> (v: Value, has, ok: bool) {
	vm := &d.vm
	if js.is_object(path) {
		parts := (^js.Array)(js.as_object(path))
		list := js.array_new(vm)
		(list != nil) or_return
		js.keep(vm, js.object_value(list))
		for part in parts.items[:parts.count] {
			v, has = path_get(d, from, part) or_return
			if !has {
				return js.UNDEFINED, false, true
			}
			js.array_push(vm, list, v) or_return
		}
		return js.object_value(list), true, true
	}
	v, has = from, true
	rest := js.string_utf8(vm, js.as_string(path)) or_return
	for name in path_next(&rest) {
		if h, is_host := host_in(v, .Blob); is_host {
			v, has = blob_field(vm, h, name) or_return
		} else {
			v, has = js.clone_get(vm, v, name) or_return
		}
		if !has || v == js.UNDEFINED {
			return js.UNDEFINED, false, true
		}
	}
	return v, true, true
}

@(private)
blob_field :: proc "contextless" (vm: ^VM, h: ^js.Host, name: string) -> (v: Value, has, ok: bool) {
	switch name {
	case "size", "type":
		v, ok = js.get(vm, js.object_value(h), js.key_of(vm, name) or_return)
		return v, true, ok
	}
	return js.UNDEFINED, false, true
}

// Whether a number could be put there: https://w3c.github.io/IndexedDB/#check-that-a-key-could-be-injected-into-a-value
// With `key` it is put there.
@(private)
path_put :: proc "contextless" (d: ^Dom, into, path: Value, key := js.UNDEFINED) -> (fits, ok: bool) {
	vm := &d.vm
	at := into
	rest := js.string_utf8(vm, js.as_string(path)) or_return
	for name in path_next(&rest) {
		if !js.is_object(at) || js.as_object(at).kind == .Host {
			return false, true
		}
		if rest == "" {
			return true, key == js.UNDEFINED || js.define(vm, js.as_object(at), js.key_of(vm, name) or_return, key)
		}
		next, has := js.clone_get(vm, at, name) or_return
		if !has {
			if key == js.UNDEFINED {
				return true, true
			}
			made := js.plain_new(vm)
			(made != nil) or_return
			next = js.keep(vm, js.object_value(made))
			js.define(vm, js.as_object(at), js.key_of(vm, name) or_return, next) or_return
		}
		at = next
	}
	return false, true
}

// The keys that a value has in an index, as a list of bytes. One that is no key is left out.
@(private)
index_keys :: proc "contextless" (d: ^Dom, value: Value, h: Head) -> (list: ^js.Array, ok: bool) {
	vm := &d.vm
	list = js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	found, has := path_get(d, value, h.path) or_return
	if !has {
		return list, true
	}
	buffer: [BASE_KEY_BYTES]u8
	if .Multi in h.flags && js.is_array(found) {
		all := (^js.Array)(js.as_object(found))
		for item in all.items[:all.count] {
			js.burn(vm, 2) or_return
			if count, result := js.order_pack(item, buffer[:]); result == .Fine {
				js.array_push(vm, list, place_value(vm, buffer[:count]) or_return) or_return
			}
		}
		return list, true
	}
	if count, result := js.order_pack(found, buffer[:]); result == .Fine {
		js.array_push(vm, list, place_value(vm, buffer[:count]) or_return) or_return
	}
	return list, true
}

// The first index of a store with a higher id than `after`, or 0
@(private)
index_next :: proc "contextless" (b: ^Base, link, store, after: int) -> int {
	p: Place
	place_of(&p, .Index, link, store, after + 1)
	at, _ := base_find(b, p.bytes[:p.count])
	if at < b.count {
		if key, _ := base_entry(b, at); len(key) == 13 && string(key[:9]) == string(p.bytes[:9]) {
			return id_at(key, 9)
		}
	}
	return 0
}

// -- What a request does --

@(private)
link_id :: proc "contextless" (tx: ^js.Host) -> int {
	link, _ := js.as_host(slot(tx, T_LINK)^)
	return int_of(link, LINK_ID)
}

@(private)
op_run :: proc "contextless" (d: ^Dom, b: ^Base, tx, r: ^js.Host) -> (result: Value, fault: Fault, ok: bool) {
	vm := &d.vm
	switch Base_Op(int_of(r, R_OP)) {
	case .Put, .Add: return op_put(d, b, tx, r)
	case .Fill:      return op_fill(d, b, tx, r)
	case .Step:
		result, ok = op_step(d, b, tx, r)
		return
	case .Get, .Get_Key:
		first, end := range_of(b, bytes_of(slot(r, R_FROM)^), bytes_of(slot(r, R_TO)^))
		if first == end {
			return js.UNDEFINED, {}, true
		}
		result, ok = entry_read(d, b, first, int_of(r, R_INDEX), Base_Op(int_of(r, R_OP)) == .Get)
		return
	case .Get_All, .Get_All_Keys:
		first, end := range_of(b, bytes_of(slot(r, R_FROM)^), bytes_of(slot(r, R_TO)^))
		list := js.array_new(vm)
		(list != nil) or_return
		js.keep(vm, js.object_value(list))
		if limit := int(js.as_number(slot(r, R_LIMIT)^)); limit > 0 {
			end = min(end, first + limit)
		}
		mark := vm.temps_count
		for i in first ..< end {
			js.burn(vm, 2) or_return
			js.array_push(vm, list, entry_read(d, b, i, int_of(r, R_INDEX), Base_Op(int_of(r, R_OP)) == .Get_All) or_return) or_return
			vm.temps_count = mark
		}
		return js.object_value(list), {}, true
	case .Count:
		first, end := range_of(b, bytes_of(slot(r, R_FROM)^), bytes_of(slot(r, R_TO)^))
		return js.count_value(end - first), {}, true
	case .Delete: return op_delete(d, b, tx, r)
	case .Open, .Remove:
	}
	return js.UNDEFINED, {}, true
}

// The primary key at the end of the key of an entry
@(private)
primary_of :: proc "contextless" (key: []u8, index: int) -> []u8 {
	rest := key[min(13, len(key)):]
	return rest[js.order_size(rest):] if index != 0 else rest
}

@(private)
entry_read :: proc "contextless" (d: ^Dom, b: ^Base, at, index: int, whole: bool) -> (v: Value, ok: bool) {
	key, value := base_entry(b, at)
	primary := primary_of(key, index)
	if !whole {
		return js.order_unpack(&d.vm, primary)
	}
	if index != 0 {
		p: Place
		place_of(&p, .Record, id_at(key, 1), id_at(key, 5), 0)
		place_add(&p, primary)
		found: bool
		record: int
		if record, found = base_find(b, p.bytes[:p.count]); !found {
			return js.UNDEFINED, true
		}
		_, value = base_entry(b, record)
	}
	js.burn(&d.vm, len(value) / 32) or_return
	return js.unpack(&d.vm, value)
}

NO_ROOM :: "This site has no room for that"

@(private)
op_put :: proc "contextless" (d: ^Dom, b: ^Base, tx, r: ^js.Host) -> (result: Value, fault: Fault, ok: bool) {
	link, store := link_id(tx), int_of(r, R_STORE)
	head, has := head_get(d, b, link, store, 0) or_return
	if !has { // It was removed after this was asked for.
		return js.UNDEFINED, {}, true
	}
	result, fault = record_put(d, b, tx, r, head) or_return
	if fault.error == .Constraint && fault.message != "" && .Auto in head.flags { // It takes no number.
		_ = head_put(d, b, tx, link, store, 0, head) or_return
	}
	return result, fault, true
}

// https://w3c.github.io/IndexedDB/#store-a-record-into-an-object-store
@(private)
record_put :: proc "contextless" (d: ^Dom, b: ^Base, tx, r: ^js.Host, head: Head) -> (result: Value, fault: Fault, ok: bool) {
	vm, head := &d.vm, head
	link, store := link_id(tx), int_of(r, R_STORE)
	value := slot(r, R_VALUE)^
	room: [BASE_KEY_BYTES]u8
	count := copy(room[:], bytes_of(slot(r, R_KEY)^))
	if count == 0 {
		if head.next >= 1 << 53 {
			return js.UNDEFINED, {.Constraint, "The numbers for keys are used up"}, true
		}
		key := js.number_value(head.next + 1)
		count, _ = js.order_pack(key, room[:])
		if .Has_Path in head.flags {
			_ = path_put(d, value, head.path, key) or_return
		}
		head.next += 1
		if !(head_put(d, b, tx, link, store, 0, head) or_return) {
			return js.UNDEFINED, {.Quota_Exceeded, NO_ROOM}, true
		}
	} else if .Auto in head.flags && room[0] == 1 { // `next` is the last one that was given, or that a script gave
		given := js.as_number(js.order_unpack(vm, room[:count]) or_return)
		if given >= head.next + 1 {
			whole := f64(u64(min(given, 1 << 53)))
			head.next = whole
			if !(head_put(d, b, tx, link, store, 0, head) or_return) {
				return js.UNDEFINED, {.Quota_Exceeded, NO_ROOM}, true
			}
		}
	}
	key := room[:count]
	p: Place
	place_of(&p, .Record, link, store, 0)
	place_add(&p, key)
	at, is_there := base_find(b, p.bytes[:p.count])
	if is_there && Base_Op(int_of(r, R_OP)) == .Add {
		return js.UNDEFINED, {.Constraint, "There is a record with this key already"}, true
	}
	for index := index_next(b, link, store, 0); index != 0; index = index_next(b, link, store, index) {
		one, _ := head_get(d, b, link, store, index) or_return
		if one.flags & {.Unique, .New} == {.Unique} {
			if !(index_allows(d, b, index_keys(d, value, one) or_return, link, store, index, key) or_return) {
				return js.UNDEFINED, {.Constraint, "Another record has this key in a unique index"}, true
			}
		}
	}
	if is_there {
		index_forget(d, b, tx, at, link, store) or_return
	}
	small: [4096]u8
	bytes := small[:]
	size := js.pack(vm, value, bytes) or_return
	if size > len(bytes) {
		big := js.vm_new_buffer(vm, size) or_return
		js.keep(vm, js.object_value(big))
		bytes = big.bytes[:big.length]
		size = js.pack(vm, value, bytes) or_return
	}
	if !(tx_put(d, b, tx, p.bytes[:p.count], bytes[:min(size, len(bytes))]) or_return) {
		return js.UNDEFINED, {.Quota_Exceeded, NO_ROOM}, true
	}
	for index := index_next(b, link, store, 0); index != 0; index = index_next(b, link, store, index) {
		one, _ := head_get(d, b, link, store, index) or_return
		if .New in one.flags {
			continue
		}
		if !(index_note(d, b, tx, index_keys(d, value, one) or_return, link, store, index, key) or_return) {
			return js.UNDEFINED, {.Quota_Exceeded, NO_ROOM}, true
		}
	}
	result, ok = js.order_unpack(vm, key)
	return
}

@(private)
index_allows :: proc "contextless" (d: ^Dom, b: ^Base, keys: ^js.Array, link, store, index: int, primary: []u8) -> (allows, ok: bool) {
	for key in keys.items[:keys.count] {
		js.burn(&d.vm, 4) or_return
		p: Place
		place_of(&p, .Record, link, store, index)
		place_add(&p, bytes_of(key))
		first, _ := base_find(b, p.bytes[:p.count])
		size := p.count
		place_behind(&p)
		end, _ := base_find(b, p.bytes[:p.count])
		for i in first ..< end {
			if other, _ := base_entry(b, i); string(other[size:]) != string(primary) {
				return false, true
			}
		}
	}
	return true, true
}

@(private)
index_note :: proc "contextless" (d: ^Dom, b: ^Base, tx: ^js.Host, keys: ^js.Array, link, store, index: int, primary: []u8) -> (has_room, ok: bool) {
	for key in keys.items[:keys.count] {
		js.burn(&d.vm, 4) or_return
		p: Place
		place_of(&p, .Record, link, store, index)
		place_add(&p, bytes_of(key))
		place_add(&p, primary)
		if _, found := base_find(b, p.bytes[:p.count]); found {
			continue // twice in one list
		}
		if !(tx_put(d, b, tx, p.bytes[:p.count], {}) or_return) {
			return false, true
		}
	}
	return true, true
}

// Takes what the indexes have of the record at `at`.
@(private)
index_forget :: proc "contextless" (d: ^Dom, b: ^Base, tx: ^js.Host, at, link, store: int) -> bool {
	if index_next(b, link, store, 0) == 0 {
		return true
	}
	vm := &d.vm
	key, _ := base_entry(b, at)
	primary: [BASE_KEY_BYTES]u8
	count := copy(primary[:], primary_of(key, 0))
	value := js.keep(vm, entry_read(d, b, at, 0, true) or_return)
	for index := index_next(b, link, store, 0); index != 0; index = index_next(b, link, store, index) {
		one, _ := head_get(d, b, link, store, index) or_return
		keys := index_keys(d, value, one) or_return
		for k in keys.items[:keys.count] {
			js.burn(vm, 4) or_return
			p: Place
			place_of(&p, .Record, link, store, index)
			place_add(&p, bytes_of(k))
			place_add(&p, primary[:count])
			if i, found := base_find(b, p.bytes[:p.count]); found {
				tx_remove(d, b, tx, i, i + 1) or_return
			}
		}
	}
	return true
}

@(private)
op_delete :: proc "contextless" (d: ^Dom, b: ^Base, tx, r: ^js.Host) -> (result: Value, fault: Fault, ok: bool) {
	vm := &d.vm
	link, store := link_id(tx), int_of(r, R_STORE)
	from, to := bytes_of(slot(r, R_FROM)^), bytes_of(slot(r, R_TO)^)
	if index_next(b, link, store, 0) != 0 {
		if slot(r, R_LIMIT)^ == js.TRUE { // all of them
			for index := index_next(b, link, store, 0); index != 0; index = index_next(b, link, store, index) {
				first, end := under(b, .Record, link, store, index)
				tx_remove(d, b, tx, first, end) or_return
			}
		} else {
			mark := vm.temps_count
			first, end := range_of(b, from, to)
			for left := end - first; left > 0; left -= 1 {
				at, _ := base_find(b, from)
				index_forget(d, b, tx, at + left - 1, link, store) or_return
				vm.temps_count = mark
			}
		}
	}
	first, end := range_of(b, from, to)
	return js.UNDEFINED, {}, tx_remove(d, b, tx, first, end)
}

// Gives a new index what the store has. https://w3c.github.io/IndexedDB/#dom-idbobjectstore-createindex
@(private)
op_fill :: proc "contextless" (d: ^Dom, b: ^Base, tx, r: ^js.Host) -> (result: Value, fault: Fault, ok: bool) {
	vm := &d.vm
	link, store, index := link_id(tx), int_of(r, R_STORE), int_of(r, R_INDEX)
	head, has := head_get(d, b, link, store, index) or_return
	if !has {
		return js.UNDEFINED, {}, true
	}
	head.flags -= {.New}
	if !(head_put(d, b, tx, link, store, index, head) or_return) {
		return js.UNDEFINED, {.Quota_Exceeded, NO_ROOM}, true
	}
	first, end := under(b, .Record, link, store, 0)
	mark := vm.temps_count
	for i in 0 ..< end - first { // Those of an index come behind them.
		vm.temps_count = mark
		at, _ := under(b, .Record, link, store, 0)
		key, _ := base_entry(b, at + i)
		primary: [BASE_KEY_BYTES]u8
		count := copy(primary[:], primary_of(key, 0))
		value := js.keep(vm, entry_read(d, b, at + i, 0, true) or_return)
		keys := index_keys(d, value, head) or_return
		if .Unique in head.flags && !(index_allows(d, b, keys, link, store, index, primary[:count]) or_return) {
			return js.UNDEFINED, {.Constraint, "Two records have the same key in the new index"}, true
		}
		if !(index_note(d, b, tx, keys, link, store, index, primary[:count]) or_return) {
			return js.UNDEFINED, {.Quota_Exceeded, NO_ROOM}, true
		}
	}
	return js.UNDEFINED, {}, true
}

// Leads a cursor to its next record. https://w3c.github.io/IndexedDB/#iterate-a-cursor
@(private)
op_step :: proc "contextless" (d: ^Dom, b: ^Base, tx, r: ^js.Host) -> (result: Value, ok: bool) {
	vm := &d.vm
	c, _ := js.as_host(slot(r, R_VALUE)^)
	way, index := Way(int_of(c, C_WAY)), int_of(r, R_INDEX)
	is_up := way == .Next || way == .Next_Unique
	bounds: [2]Place
	place_add(&bounds[0], bytes_of(slot(r, R_FROM)^))
	place_add(&bounds[1], bytes_of(slot(r, R_TO)^))
	at := -1
	for left := max(js.as_number(slot(r, R_LIMIT)^), 1); left > 0; left -= 1 {
		js.burn(vm, 4) or_return
		first, end := range_of(b, bounds[0].bytes[:bounds[0].count], bounds[1].bytes[:bounds[1].count])
		if at = first if is_up else end - 1; first == end {
			at = -1
			break
		}
		key, _ := base_entry(b, at)
		alone := key[:len(key) - len(primary_of(key, index))] if index != 0 else key
		switch way {
		case .Next:
			bounds[0].count = 0
			place_add(&bounds[0], key)
			place_behind(&bounds[0])
		case .Next_Unique:
			bounds[0].count = 0
			place_add(&bounds[0], alone)
			place_behind(&bounds[0])
		case .Prev:
			bounds[1].count = 0
			place_add(&bounds[1], key)
		case .Prev_Unique:
			bounds[1].count = 0
			place_add(&bounds[1], alone)
			at, _ = base_find(b, bounds[1].bytes[:bounds[1].count]) // the first of those that have this key
		}
	}
	if at < 0 {
		slot(c, C_AT)^, slot(c, C_KEY)^, slot(c, C_PRIMARY)^, slot(c, C_VALUE)^ = js.UNDEFINED, js.UNDEFINED, js.UNDEFINED, js.UNDEFINED
		return js.NULL, true
	}
	key, _ := base_entry(b, at)
	slot(c, C_AT)^ = place_value(vm, key) or_return
	slot(r, R_FROM)^ = place_value(vm, bounds[0].bytes[:bounds[0].count]) or_return
	slot(r, R_TO)^ = place_value(vm, bounds[1].bytes[:bounds[1].count]) or_return
	slot(c, C_KEY)^ = js.order_unpack(vm, key[min(13, len(key)):]) or_return
	slot(c, C_PRIMARY)^ = slot(c, C_KEY)^ if index == 0 else js.order_unpack(vm, primary_of(key, index)) or_return
	if slot(c, C_BARE)^ != js.TRUE {
		slot(c, C_VALUE)^ = entry_read(d, b, at, index, true) or_return
	}
	slot(c, C_HAS)^ = js.TRUE
	return js.object_value(c), true
}

// -- The order in which it is done --

@(private)
base_open_page :: proc "contextless" (d: ^Dom) {
	d.base_live, d.base_opens, d.base_links = nil, nil, nil
	d.base_due, d.base_turn, d.has_thrown = false, 0, false
}

@(private)
base_mark :: proc "contextless" (d: ^Dom) {
	for list in ([?]^js.Array{d.base_live, d.base_opens, d.base_links}) {
		if list != nil {
			js.vm_mark(&d.vm, js.object_value(list))
		}
	}
}

// The page goes: what is not through never was.
@(private)
base_close :: proc "contextless" (d: ^Dom) {
	if d.base_live == nil {
		return
	}
	if d.base_live.count > 0 {
		if b := site_base(d); b != nil {
			#reverse for v in d.base_live.items[:d.base_live.count] {
				h, _ := js.as_host(v)
				undo(b, h)
				b.live -= 1
			}
			if b.owner == d {
				b.owner = nil
			}
		}
	}
	d.base_live = nil
}

@(private)
base_lists :: proc "contextless" (d: ^Dom) -> bool {
	for list in ([?]^^js.Array{&d.base_live, &d.base_opens, &d.base_links}) {
		if list^ == nil {
			list^ = js.array_new(&d.vm)
			(list^ != nil) or_return
		}
	}
	return true
}

@(private)
list_drop :: proc "contextless" (list: ^js.Array, index: int) {
	copy(list.items[index:list.count - 1], list.items[index + 1:list.count])
	list.count -= 1
	list.length = list.count
}

@(private)
list_forget :: proc "contextless" (list: ^js.Array, h: ^js.Host) {
	for v, i in list.items[:list.count] {
		if v == js.object_value(h) {
			list_drop(list, i)
			return
		}
	}
}

@(private)
tx_state :: #force_inline proc "contextless" (tx: ^js.Host) -> Tx_State {
	return Tx_State(int_of(tx, T_STATE))
}

@(private)
tx_state_set :: #force_inline proc "contextless" (tx: ^js.Host, state: Tx_State) {
	slot(tx, T_STATE)^ = js.int_value(i32(state))
}

// Whether two transactions cannot run at once
@(private)
tx_collides :: proc "contextless" (d: ^Dom, a, b: ^js.Host) -> bool {
	if link_id(a) != link_id(b) || int_of(a, T_MODE) == 0 && int_of(b, T_MODE) == 0 {
		return false
	}
	if slot(a, T_STORES)^ == js.UNDEFINED || slot(b, T_STORES)^ == js.UNDEFINED {
		return true
	}
	ones, others := (^js.Array)(js.as_object(slot(a, T_STORES)^)), (^js.Array)(js.as_object(slot(b, T_STORES)^))
	spend(d, ones.count * others.count / 8)
	for one in ones.items[:ones.count] {
		for other in others.items[:others.count] {
			if one == other {
				return true
			}
		}
	}
	return false
}

@(private)
tx_can_run :: proc "contextless" (d: ^Dom, index: int) -> bool {
	tx, _ := js.as_host(d.base_live.items[index])
	for v in d.base_live.items[:index] {
		if before, _ := js.as_host(v); tx_state(before) != .Aborted && tx_collides(d, before, tx) {
			return false
		}
	}
	return true
}

// A connection that was closed goes on until its transactions are through.
@(private)
link_is_closed :: proc "contextless" (d: ^Dom, link: ^js.Host) -> bool {
	if slot(link, LINK_CLOSED)^ != js.TRUE {
		return false
	}
	for v in d.base_live.items[:d.base_live.count] {
		if tx, _ := js.as_host(v); slot(tx, T_LINK)^ == js.object_value(link) {
			return false
		}
	}
	return true
}

@(private)
others_open :: proc "contextless" (d: ^Dom, r: ^js.Host) -> bool {
	for i := int(d.base_links.count) - 1; i >= 0; i -= 1 {
		link, _ := js.as_host(d.base_links.items[i])
		if link_is_closed(d, link) {
			list_drop(d.base_links, i)
		} else if string(bytes_of(slot(link, LINK_NAME)^)) == string(bytes_of(slot(r, R_KEY)^)) {
			return true
		}
	}
	return false
}

@(private)
open_can_run :: proc "contextless" (d: ^Dom, index: int) -> bool {
	r, _ := js.as_host(d.base_opens.items[index])
	for v in d.base_opens.items[:index] { // One database is opened after the other.
		if before, _ := js.as_host(v); string(bytes_of(slot(before, R_KEY)^)) == string(bytes_of(slot(r, R_KEY)^)) {
			return false
		}
	}
	#partial switch Open_Stage(int_of(r, R_STORE)) {
	case .Blocked: return !others_open(d, r)
	case .Runs:    return false
	}
	return true
}

// After each thing that the host starts: a transaction is only for what runs now and its promises.
// https://w3c.github.io/IndexedDB/#cleanup-indexed-database-transactions
@(private)
base_settle :: proc "contextless" (d: ^Dom) {
	if d.base_live == nil {
		return
	}
	for v in d.base_live.items[:d.base_live.count] {
		if tx, _ := js.as_host(v); tx_state(tx) == .Active {
			tx_state_set(tx, .Idle)
		}
	}
	if d.base_due || d.vm.error != .None {
		return
	}
	is_due := d.base_live.count > 0 // The first one can always run.
	for i := 0; !is_due && i < int(d.base_opens.count); i += 1 {
		is_due = open_can_run(d, i)
	}
	if is_due {
		d.base_due = true
		as_native(d, proc "contextless" (d: ^Dom, data: rawptr) -> bool {
			_, ok := later(d, base_run)
			return ok
		}, nil)
	}
}

// Between a page and its workers only one has transactions that run.
@(private)
base_run :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	b := site_base(d)
	if b == nil {
		d.base_due = false
		return base_turn_take(d)
	}
	if b.owner != nil && b.owner != d {
		id := later(d, base_run) or_return
		for &t in d.timers {
			if t.id == id {
				t.due += BASE_WAIT
			}
		}
		return js.UNDEFINED, true
	}
	d.base_due, b.owner = false, d
	result, ok = base_turn_take(d)
	if d.base_live.count == 0 {
		b.owner = nil
	}
	return
}

BASE_WAIT :: 5 // ms, our choice: until it looks again

@(private)
base_turn_take :: proc "contextless" (d: ^Dom) -> (result: Value, ok: bool) {
	vm := &d.vm
	live := int(d.base_live.count)
	count := live + int(d.base_opens.count)
	for step in 1 ..= count { // They take turns, as one can go on until a script has the answer of another one.
		js.burn(vm, 1) or_return
		i := (d.base_turn + step) % count
		if i < live {
			tx, _ := js.as_host(js.keep(vm, d.base_live.items[i]))
			if tx_state(tx) == .Aborted || tx_can_run(d, i) {
				d.base_turn = i
				return js.UNDEFINED, tx_step(d, tx)
			}
		} else if open_can_run(d, i - live) {
			r, _ := js.as_host(js.keep(vm, d.base_opens.items[i - live]))
			d.base_turn = i
			return js.UNDEFINED, open_step(d, r)
		}
	}
	return js.UNDEFINED, true
}

// Tells of an event. `threw` if one who listens did not get through.
@(private)
base_tell :: proc "contextless" (d: ^Dom, h: ^js.Host, name: string, flags: Event_Flags, which := Interface.Event, parts: ..Event_Part) -> (is_fine, threw, ok: bool) {
	type := text_value(&d.vm, name) or_return
	js.keep(&d.vm, type)
	e := event_make(d, which, type, flags + {.Ready, .Trusted}) or_return
	for part in parts {
		field_put(e, which, part.name, part.value)
	}
	d.has_thrown = false
	is_fine = dispatch(d, h, e) or_return
	return is_fine, d.has_thrown, true
}

@(private)
fault_value :: proc "contextless" (d: ^Dom, fault: Fault) -> (v: Value, ok: bool) {
	return error_make(d, fault.error, fault.message)
}

@(private)
request_failed :: proc "contextless" (d: ^Dom, tx, r: ^js.Host, error: Value) -> bool {
	slot(r, R_DONE)^, slot(r, R_RESULT)^, slot(r, R_ERROR)^ = js.TRUE, js.UNDEFINED, error
	if tx_state(tx) == .Idle {
		tx_state_set(tx, .Active)
	}
	is_fine, threw := base_tell(d, r, "error", {.Bubbles, .Cancelable}) or_return
	if state := tx_state(tx); state == .Aborted || state == .Over {
		return true
	}
	if threw && tx_state(tx) != .Ends {
		return tx_abort(d, tx, fault_value(d, {.Abort, "A listener did not get through"}) or_return)
	}
	return !is_fine || tx_abort(d, tx, error)
}

@(private)
tx_step :: proc "contextless" (d: ^Dom, tx: ^js.Host) -> bool {
	vm := &d.vm
	queue := (^js.Array)(js.as_object(slot(tx, T_QUEUE)^))
	state := tx_state(tx)
	b := site_base(d)
	if b == nil && state != .Aborted {
		return tx_abort(d, tx, fault_value(d, {.Unknown, "What this site keeps is gone"}) or_return)
	}
	if queue.count > 0 {
		r, _ := js.as_host(js.keep(vm, queue.items[0]))
		list_drop(queue, 0)
		spend(d, queue.count / 64)
		is_fill := Base_Op(int_of(r, R_OP)) == .Fill
		if state == .Aborted {
			if is_fill {
				return true
			}
			return request_failed(d, tx, r, fault_value(d, {.Abort, "The transaction was aborted"}) or_return)
		}
		result, fault := op_run(d, b, tx, r) or_return
		js.keep(vm, result)
		if fault.message != "" {
			error := js.keep(vm, fault_value(d, fault) or_return)
			if is_fill || fault.error == .Quota_Exceeded { // Some of it may be written, so that this cannot go on.
				if !is_fill {
					slot(r, R_DONE)^, slot(r, R_ERROR)^ = js.TRUE, error
					_, _ = base_tell(d, r, "error", {.Bubbles, .Cancelable}) or_return
				}
				return tx_state(tx) == .Aborted || tx_abort(d, tx, error)
			}
			return request_failed(d, tx, r, error)
		}
		if is_fill {
			return true
		}
		slot(r, R_DONE)^, slot(r, R_RESULT)^, slot(r, R_ERROR)^ = js.TRUE, result, js.NULL
		if state == .Idle {
			tx_state_set(tx, .Active)
		}
		_, threw := base_tell(d, r, "success", {}) or_return
		if threw && tx_state(tx) == .Active {
			return tx_abort(d, tx, fault_value(d, {.Abort, "A listener did not get through"}) or_return)
		}
		return true
	}
	list_forget(d.base_live, tx)
	d.base_turn -= 1 // or the next one would lose its turn
	open, is_upgrade := js.as_host(slot(tx, T_OPEN)^)
	link, _ := js.as_host(slot(tx, T_LINK)^)
	if is_upgrade {
		slot(link, LINK_TX)^ = js.NULL
		slot(open, R_STORE)^ = js.int_value(i32(Open_Stage.Failed if state == .Aborted else Open_Stage.Made))
	}
	if b != nil {
		b.live -= 1
	}
	if state != .Aborted {
		undo_forget(b, tx)
	}
	tx_state_set(tx, .Over)
	if state == .Aborted {
		_, _ = base_tell(d, tx, "abort", {.Bubbles}) or_return
	} else {
		_, _ = base_tell(d, tx, "complete", {}) or_return
	}
	if is_upgrade {
		slot(open, R_TX)^ = js.NULL
		for v, i in d.base_opens.items[:d.base_opens.count] {
			if v == js.object_value(open) {
				d.base_turn = int(d.base_live.count) + i - 1 // It comes before transactions that began in the upgrade.
			}
		}
	}
	return true
}

// Puts back what it has changed. Those who asked are told later. https://w3c.github.io/IndexedDB/#abort-a-transaction
@(private)
tx_abort :: proc "contextless" (d: ^Dom, tx: ^js.Host, error: Value) -> bool {
	js.keep(&d.vm, error)
	if b := site_base(d); b != nil {
		undo(b, tx)
	}
	tx_state_set(tx, .Aborted)
	slot(tx, T_ERROR)^ = error
	if Tx_Mode(int_of(tx, T_MODE)) == .Version {
		link, _ := js.as_host(slot(tx, T_LINK)^)
		slot(link, LINK_VERSION)^, slot(link, LINK_CLOSED)^ = slot(tx, T_OLD)^, js.TRUE
	}
	return true
}

@(private)
open_done :: proc "contextless" (d: ^Dom, r: ^js.Host, result: Value, fault: Fault) -> bool {
	list_forget(d.base_opens, r)
	d.base_turn -= 1
	slot(r, R_DONE)^, slot(r, R_RESULT)^, slot(r, R_ERROR)^ = js.TRUE, result, js.NULL
	if fault.message != "" {
		slot(r, R_ERROR)^ = fault_value(d, fault) or_return
		_, _ = base_tell(d, r, "error", {.Bubbles, .Cancelable}) or_return
	} else {
		_, _ = base_tell(d, r, "success", {}) or_return
	}
	return true
}

// Takes the next step of opening a database, or of removing it. https://w3c.github.io/IndexedDB/#open-a-database-connection
@(private)
open_step :: proc "contextless" (d: ^Dom, r: ^js.Host) -> bool {
	vm := &d.vm
	b := site_base(d)
	if b == nil {
		return open_done(d, r, js.UNDEFINED, {.Unknown, "This page cannot keep anything"})
	}
	id, version := database_find(b, slot(r, R_KEY)^)
	removes := Base_Op(int_of(r, R_OP)) == .Remove
	wanted := slot(r, R_LIMIT)^
	next := u64(js.as_number(wanted)) if wanted != js.UNDEFINED else max(version, 1)
	news := [2]Event_Part{{"oldVersion", js.number_value(f64(version))}, {"newVersion", js.NULL if removes else js.number_value(f64(next))}}
	#partial switch Open_Stage(int_of(r, R_STORE)) {
	case .New:
		if removes && id == 0 {
			break
		}
		if !removes && next < version {
			return open_done(d, r, js.UNDEFINED, {.Version, "The database has a higher version than that"})
		}
		if !removes && next == version {
			link := link_new(d, r, id, version) or_return
			return open_done(d, r, js.object_value(link), {})
		}
		if !others_open(d, r) {
			break
		}
		all := js.array_of(vm, ..d.base_links.items[:d.base_links.count]) // as those who are told change the list
		(all != nil) or_return
		js.keep(vm, js.object_value(all))
		for v in all.items[:all.count] {
			link, _ := js.as_host(v)
			if slot(link, LINK_CLOSED)^ != js.TRUE && string(bytes_of(slot(link, LINK_NAME)^)) == string(bytes_of(slot(r, R_KEY)^)) {
				_, _ = base_tell(d, link, "versionchange", {}, .Version_Event, ..news[:]) or_return
			}
		}
		if others_open(d, r) {
			slot(r, R_STORE)^ = js.int_value(i32(Open_Stage.Blocked))
			_, _ = base_tell(d, r, "blocked", {}, .Version_Event, ..news[:]) or_return
			return true
		}
	case .Made:
		link, _ := js.as_host(slot(r, R_RESULT)^)
		if slot(link, LINK_CLOSED)^ == js.TRUE {
			return open_done(d, r, js.UNDEFINED, {.Abort, "The connection was closed"})
		}
		return open_done(d, r, slot(r, R_RESULT)^, {})
	case .Failed: return open_done(d, r, js.UNDEFINED, {.Abort, "The version could not be changed"})
	}
	if removes {
		database_remove(b, r, id)
		list_forget(d.base_opens, r)
		d.base_turn -= 1
		slot(r, R_DONE)^, slot(r, R_RESULT)^, slot(r, R_ERROR)^ = js.TRUE, js.UNDEFINED, js.NULL
		_, _ = base_tell(d, r, "success", {}, .Version_Event, ..news[:]) or_return
		return true
	}
	return upgrade(d, b, r, id, version, next, news[:])
}

@(private)
database_remove :: proc "contextless" (b: ^Base, r: ^js.Host, id: int) {
	if id == 0 {
		return
	}
	for part in ([?]Base_Part{.Store, .Index, .Record}) {
		first, end := under(b, part, id)
		base_remove(b, first, end)
	}
	p: Place
	place_of(&p, .Database)
	place_add(&p, bytes_of(slot(r, R_KEY)^))
	if at, found := base_find(b, p.bytes[:p.count]); found {
		base_remove(b, at, at + 1)
	}
}

@(private)
link_new :: proc "contextless" (d: ^Dom, r: ^js.Host, id: int, version: u64) -> (link: ^js.Host, ok: bool) {
	link = record_new(d, .Base_Link, .Base_Link, &RECORD_CLASS, slot(r, R_KEY)^, js.int_value(i32(id)), js.number_value(f64(version)), js.FALSE, js.NULL) or_return
	js.keep(&d.vm, js.object_value(link))
	return link, js.array_push(&d.vm, d.base_links, js.object_value(link))
}

@(private)
tx_new :: proc "contextless" (d: ^Dom, b: ^Base, link: ^js.Host, mode: Tx_Mode, stores, durable: Value) -> (tx: ^js.Host, ok: bool) {
	vm := &d.vm
	queue, objects := js.array_new(vm), js.UNDEFINED
	(queue != nil) or_return
	js.keep(vm, js.object_value(queue))
	list := js.array_new(vm)
	(list != nil) or_return
	objects = js.keep(vm, js.object_value(list))
	tx = record_new(d, .Base_Transaction, .Base_Transaction, &RECORD_CLASS, js.object_value(link), js.int_value(i32(mode)), js.int_value(i32(Tx_State.Active)), stores,
		js.object_value(queue), js.UNDEFINED, js.NULL, objects, js.NULL, js.UNDEFINED, durable) or_return
	js.keep(vm, js.object_value(tx))
	js.array_push(vm, d.base_live, js.object_value(tx)) or_return
	b.live += 1
	return tx, true
}

// https://w3c.github.io/IndexedDB/#upgrade-a-database
@(private)
upgrade :: proc "contextless" (d: ^Dom, b: ^Base, r: ^js.Host, id: int, version, next: u64, news: []Event_Part) -> bool {
	id := id
	link := link_new(d, r, id, next) or_return
	tx := tx_new(d, b, link, .Version, js.UNDEFINED, text_value(&d.vm, "default") or_return) or_return
	slot(tx, T_OPEN)^, slot(tx, T_OLD)^ = js.object_value(r), js.number_value(f64(version))
	slot(link, LINK_TX)^ = js.object_value(tx)
	slot(r, R_STORE)^ = js.int_value(i32(Open_Stage.Runs))
	has_room := true
	if id == 0 {
		id, has_room = serial_next(d, b, tx) or_return
		slot(link, LINK_ID)^ = js.int_value(i32(id))
	}
	p: Place
	place_of(&p, .Database)
	place_add(&p, bytes_of(slot(r, R_KEY)^))
	value: [12]u8
	number_set(value[:4], u64(id))
	number_set(value[4:], next)
	if has_room {
		has_room = tx_put(d, b, tx, p.bytes[:p.count], value[:]) or_return
	}
	if !has_room {
		return tx_abort(d, tx, fault_value(d, {.Quota_Exceeded, NO_ROOM}) or_return)
	}
	slot(r, R_DONE)^, slot(r, R_RESULT)^, slot(r, R_TX)^, slot(r, R_ERROR)^ = js.TRUE, js.object_value(link), js.object_value(tx), js.NULL
	_, threw := base_tell(d, r, "upgradeneeded", {}, .Version_Event, ..news) or_return
	if threw && tx_state(tx) == .Active {
		return tx_abort(d, tx, fault_value(d, {.Abort, "A listener did not get through"}) or_return)
	}
	return true
}
