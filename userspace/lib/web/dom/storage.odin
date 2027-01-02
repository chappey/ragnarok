#+vet !unused-procedures
package dom

import "lib:strconv"
import "lib:net/url"
import "lib:web/html"
import "lib:web/js"

/*
What a site keeps here: localStorage and sessionStorage. https://html.spec.whatwg.org/multipage/webstorage.html

A Store is one block of memory with its keys and values as UTF-8, one behind the other in the order in which the keys came,
so that the caller can write it to a file as it is. Half a pair of surrogates is there as if UTF-8 could say it. All procedures check it as if a stranger had written it.
*/

STORE_BYTES :: 1 << 20 // our choice. Browsers have about five times that
@(private)
OWN_STORE_BYTES :: 256 << 10 // our choice, for each of the two in the memory of the scripts

Store :: struct {
	bytes:   []u8,
	used:    int,
	changes: u32, // rises with each change
}

@(private)
STORE_HEAD :: 8 // bytes: how long the key is, and how long the value

@(private)
store_number :: proc "contextless" (bytes: []u8) -> int {
	return int(bytes[0]) | int(bytes[1]) << 8 | int(bytes[2]) << 16 | int(bytes[3]) << 24
}

@(private)
store_number_put :: proc "contextless" (bytes: []u8, n: int) {
	bytes[0], bytes[1], bytes[2], bytes[3] = u8(n), u8(n >> 8), u8(n >> 16), u8(n >> 24)
}

// The pair that begins at `at`, and where the next one does. Not ok at the end.
store_next :: proc "contextless" (s: ^Store, at: int) -> (key, value: string, next: int, ok: bool) {
	if at < 0 || at + STORE_HEAD > s.used || s.used > len(s.bytes) {
		return
	}
	key_count, value_count := store_number(s.bytes[at:]), store_number(s.bytes[at + 4:])
	from := at + STORE_HEAD
	if key_count > s.used - from || value_count > s.used - from - key_count {
		return
	}
	return string(s.bytes[from:][:key_count]), string(s.bytes[from + key_count:][:value_count]), from + key_count + value_count, true
}

// Whether it is a store from its start to its end, for one that comes from a file
store_is_whole :: proc "contextless" (s: ^Store) -> bool {
	at := 0
	for {
		_, _, next, ok := store_next(s, at)
		if !ok {
			return at == s.used
		}
		at = next
	}
}

store_find :: proc "contextless" (s: ^Store, key: string) -> (value: string, at: int, ok: bool) {
	for {
		k, v, next := store_next(s, at) or_break
		if k == key {
			return v, at, true
		}
		at = next
	}
	return "", 0, false
}

// False if there is no room. Then all is as it was. `key` and `value` must not be in the store.
store_put :: proc "contextless" (s: ^Store, key, value: string) -> bool {
	old, at, is_there := store_find(s, key)
	if is_there && old == value {
		return true
	}
	if is_there { // in its place, as the order of the keys is not to change
		from := at + STORE_HEAD + len(key)
		if s.used - len(old) + len(value) > len(s.bytes) {
			return false
		}
		copy(s.bytes[from + len(value):], s.bytes[from + len(old):s.used])
		copy(s.bytes[from:], value)
		store_number_put(s.bytes[at + 4:], len(value))
		s.used += len(value) - len(old)
	} else {
		if s.used + STORE_HEAD + len(key) + len(value) > len(s.bytes) {
			return false
		}
		store_number_put(s.bytes[s.used:], len(key))
		store_number_put(s.bytes[s.used + 4:], len(value))
		copy(s.bytes[s.used + STORE_HEAD:], key)
		copy(s.bytes[s.used + STORE_HEAD + len(key):], value)
		s.used += STORE_HEAD + len(key) + len(value)
	}
	s.changes += 1
	return true
}

store_remove :: proc "contextless" (s: ^Store, key: string) -> bool {
	_, at := store_find(s, key) or_return
	_, _, next := store_next(s, at) or_return
	copy(s.bytes[at:], s.bytes[next:s.used])
	s.used -= next - at
	s.changes += 1
	return true
}

// -- What a script sees --

@(private)
STORAGE_CLASS := js.Host_Class{find = storage_find, put = storage_put, remove = storage_remove, keys = storage_keys, trace = record_trace, names_behind = true}

// The caller may have none for this page. It is asked each time, as it may have written it to the disk and let go of it.
@(private)
store_of :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (s: ^Store, ok: bool) {
	lasts := slot(h, 0)^ == js.TRUE
	if d.hooks.store != nil {
		s = d.hooks.store(d.hooks.user_ptr, lasts)
	} else {
		s = own_store(d, lasts) or_return
	}
	if s == nil {
		return nil, throw_dom(d, .Security, "This page cannot keep anything")
	}
	spend(d, s.used / 64)
	return s, true
}

// Without such a hook a site has its stores in the memory of the scripts, until the page goes. nil if the page is of no site.
@(private)
own_store :: proc "contextless" (d: ^Dom, lasts: bool) -> (s: ^Store, ok: bool) {
	buffer: [url.BYTES_MOST]u8
	if origin_write(d.address, buffer[:]) == "null" {
		return nil, true
	}
	own := &d.stores[int(lasts)]
	if own.memory == nil {
		own.memory = js.vm_new_buffer(&d.vm, OWN_STORE_BYTES) or_return
		own.store = {bytes = own.memory.bytes[:OWN_STORE_BYTES]}
	}
	return &own.store, true
}

@(private)
stores_mark :: proc "contextless" (d: ^Dom) {
	for own in d.stores {
		if own.memory != nil {
			js.vm_mark(&d.vm, js.object_value(own.memory))
		}
	}
}

@(private)
window_get_storage :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	if w := window_in(this); w != nil {
		if _, is_there := node_in(d, slot(w, W_DOCUMENT)^); !is_there {
			return js.UNDEFINED, throw_dom(d, .Security, "The document in this frame is of another site")
		}
		if d.hooks.store == nil { // own_store is only for the page itself
			return js.UNDEFINED, throw_dom(d, .Security, "A frame cannot keep anything here")
		}
	}
	lasts := js.as_int(vm.callee.data[0]) == 1
	which := u32(Interface.Storage) + 1000 * u32(js.as_int(vm.callee.data[0]))
	h := kin_find(d, d.names, which)
	if h == nil {
		h = record_new(d, .Storage, .Storage, &STORAGE_CLASS, js.bool_value(lasts)) or_return
		kin_note(d, d.names, which, h)
	}
	store_of(d, h) or_return
	return js.object_value(h), true
}

// A key as a script has it for a property: a number or a text
@(private)
storage_key :: proc "contextless" (d: ^Dom, key: Value, buffer: []u8, taken: ^int) -> (text: string, ok: bool) {
	if js.is_int(key) {
		return js.number_text(buffer, f64(js.as_int(key))), true
	}
	return text_take(d, js.as_string(key), taken, halves = true)
}

@(private)
storage_find :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (value: Value, flags: js.Property_Flags, has, ok: bool) {
	d := of(vm)
	s := store_of(d, h) or_return
	digits: [32]u8
	taken := 0
	name := storage_key(d, key, digits[:], &taken) or_return
	text: string
	if text, _, has = store_find(s, name); has {
		value = text_value(vm, text, halves = true) or_return
	}
	return value, js.PLAIN, has, true
}

@(private)
storage_set :: proc "contextless" (d: ^Dom, h: ^js.Host, key: Value, value: ^js.String) -> bool {
	s := store_of(d, h) or_return
	digits: [32]u8
	taken := 0
	name := storage_key(d, key, digits[:], &taken) or_return
	text := text_take(d, value, &taken, halves = true) or_return
	return store_put(s, name, text) || throw_dom(d, .Quota_Exceeded, "This site has no room for that")
}

@(private)
storage_put :: proc "contextless" (vm: ^VM, h: ^js.Host, key, value: Value) -> (taken, ok: bool) {
	s := js.to_string(vm, value) or_return
	js.keep(vm, js.string_value(s))
	return true, storage_set(of(vm), h, key, s)
}

@(private)
storage_remove :: proc "contextless" (vm: ^VM, h: ^js.Host, key: Value) -> (taken, deleted, ok: bool) {
	d := of(vm)
	s := store_of(d, h) or_return
	digits: [32]u8
	used := 0
	name := storage_key(d, key, digits[:], &used) or_return
	taken = store_remove(s, name)
	return taken, taken, true
}

@(private)
storage_keys :: proc "contextless" (vm: ^VM, h: ^js.Host, list: ^js.Array, all: bool) -> bool {
	s := store_of(of(vm), h) or_return
	temps := vm.temps_count
	at := 0
	for {
		key, _, next := store_next(s, at) or_break
		js.burn(vm, 1) or_return
		v: Value
		if number, digits := strconv.read_u64(key); digits == len(key) && digits > 0 && number < 1 << 31 && (digits == 1 || key[0] != '0') {
			v = js.int_value(i32(number)) // as the engine asks for it
		} else {
			v = text_value(vm, key, halves = true) or_return
		}
		js.array_push(vm, list, v) or_return
		vm.temps_count = temps
		at = next
	}
	return true
}

@(private)
storage_length :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Storage) or_return
	s := store_of(d, h) or_return
	count, at := i32(0), 0
	for {
		_, _, at = store_next(s, at) or_break
		count += 1
	}
	return js.int_value(count), true
}

@(private)
storage_get_key :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Storage) or_return
	need(vm, args, 1) or_return
	number := js.to_int32(vm, args[0]) or_return
	left := u32(number)
	s := store_of(d, h) or_return
	at := 0
	for {
		key: string
		key, _, at = store_next(s, at) or_break
		if left == 0 {
			return text_value(vm, key, halves = true)
		}
		left -= 1
	}
	return js.NULL, true
}

@(private)
storage_get_item :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Storage) or_return
	need(vm, args, 1) or_return
	key := arg_string(vm, args, 0) or_return
	s := store_of(d, h) or_return
	taken := 0
	value, _, has := store_find(s, text_take(d, key, &taken, halves = true) or_return)
	if !has {
		return js.NULL, true
	}
	return text_value(vm, value, halves = true)
}

@(private)
storage_set_item :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Storage) or_return
	need(vm, args, 2) or_return
	key := arg_string(vm, args, 0) or_return
	js.keep(vm, js.string_value(key))
	value := arg_string(vm, args, 1) or_return
	js.keep(vm, js.string_value(value))
	return js.UNDEFINED, storage_set(d, h, js.string_value(key), value)
}

@(private)
storage_remove_item :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Storage) or_return
	need(vm, args, 1) or_return
	key := arg_string(vm, args, 0) or_return
	s := store_of(d, h) or_return
	taken := 0
	store_remove(s, text_take(d, key, &taken, halves = true) or_return)
	return js.UNDEFINED, true
}

@(private)
storage_clear :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Storage) or_return
	s := store_of(d, h) or_return
	if s.used > 0 {
		s.used = 0
		s.changes += 1
	}
	return js.UNDEFINED, true
}

// -- document.cookie -- https://html.spec.whatwg.org/multipage/dom.html#dom-document-cookie

@(private)
cookie_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_document(vm, this) or_return
	if id != html.ROOT || d.hooks.cookies == nil {
		return vm.names[.Empty], true
	}
	buffer: [16 * 1024]u8 // our choice: more than a server would take in a head
	return text_value(vm, d.hooks.cookies(d.hooks.user_ptr, buffer[:]))
}

@(private)
cookie_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, id := this_document(vm, this) or_return
	s := arg_string(vm, args, 0) or_return
	taken := 0
	text := text_take(d, s, &taken) or_return
	if id == html.ROOT && d.hooks.cookie_set != nil {
		d.hooks.cookie_set(d.hooks.user_ptr, text)
	}
	return js.UNDEFINED, true
}
