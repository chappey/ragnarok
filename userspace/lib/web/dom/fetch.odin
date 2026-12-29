#+vet !unused-procedures
package dom

import "base:intrinsics"
import "lib:encoding/hex"
import "lib:net/url"
import "lib:strings"
import "lib:text/utf8"
import "lib:web/cors"
import "lib:web/html"
import "lib:web/js"

/*
How scripts ask servers: `fetch` with Headers, Request, Response and FormData. XMLHttpRequest is in xhr.odin. The program
does the asking (`Hooks.ask`) and gives the answer with `answered`: all of it, or for `fetch` only what comes before the body,
which then follows in pieces, with `answer_more`.
https://fetch.spec.whatwg.org/ https://xhr.spec.whatwg.org/#interface-formdata

Left out: sending a body in pieces, as a request with a stream only goes once all of it is there; the files that the user has
picked in a form; and requests that hold up the script.
*/

ASKS_MOST :: 128 // our choice: on their way at the same time

// What a script wants from a server. All of it is only there until the hook returns.
Call :: struct {
	serial:      u32, // for `answered` and `Hooks.ask_stop`
	address:     string, // whole
	method:      string,
	fields:      string, // lines, each with its end
	body:        []u8,
	has_body:    bool,
	mode:        Call_Mode,
	credentials: Call_Credentials,
	redirect:    Call_Redirect,
	fresh:       bool, // nothing that was kept will do
	timeout_ms:  u32, // or 0
	is_media:    bool, // it is for an <audio> or a <video>,
	is_video:    bool, // and for the second
}

Call_Mode :: enum u8 {Cors, No_Cors, Same_Origin}
Call_Credentials :: enum u8 {Same_Origin, Include, Omit}
Call_Redirect :: enum u8 {Follow, Error, Manual}

Answer :: struct {
	is_there:  bool, // or the server cannot be reached, or does not let the page see what it says
	timed_out: bool,
	kind:      enum u8 {Basic, Cors, Opaque, Opaque_Redirect},
	status:    int,
	address:   string, // where it was in the end
	moved:     bool,
	fields:    string, // lines, only those that the page may know
	body:      []u8,
	is_open:   bool, // the body is not in `body`, but follows with `answer_more`. Only if `answer_wish` was Head
}

// What the one who asked can use now
Answer_Wish :: enum u8 {
	Whole, // only all of what is still to come
	Head, // the answer without its body
	More, // the next piece of the body, as a script waits for it
}

Answer_End :: enum u8 {
	Open, // more follows
	Done,
	Failed,
}

@(private)
Asked :: struct {
	serial: u32, // 0: this place is free
	owner:  Value, // a promise, an XMLHttpRequest, an <audio> or <video>, or the ReadableStream for the rest of the body
	signal: ^js.Host, // or nil
}

// The slots of the records
@(private)
H_LIST, H_GUARD :: 0, 1 // of Headers: names in small letters and values, one after the other
@(private)
Guard :: enum i32 {None, Request, Immutable}
@(private)
B_BODY, B_USED, B_HEADERS :: 0, 1, 2 // of both Request and Response. A body is a string, a buffer, NULL, or a ReadableStream once a script has seen one or while it still comes.
@(private)
R_URL, R_METHOD, R_MODE, R_CREDENTIALS, R_REDIRECT, R_CACHE, R_SIGNAL :: 3, 4, 5, 6, 7, 8, 9
@(private)
S_URL, S_STATUS, S_TEXT, S_TYPE, S_MOVED :: 3, 4, 5, 6, 7

@(private)
int_of :: #force_inline proc "contextless" (h: ^js.Host, index: int) -> int {
	return int(js.as_int(slot(h, index)^))
}

@(private)
host_in :: proc "contextless" (v: Value, what: What) -> (h: ^js.Host, ok: bool) {
	h = js.as_host(v) or_return
	return h, what_of(h) == what
}

@(private)
list_in :: #force_inline proc "contextless" (h: ^js.Host) -> ^js.Array {
	return (^js.Array)(js.as_object(slot(h, H_LIST)^))
}

// A promise that has failed already if `ok` is false, as a function that returns one never throws.
@(private)
promised :: proc "contextless" (vm: ^VM, value: Value, ok: bool) -> (result: Value, fine: bool) {
	error := js.UNDEFINED
	if !ok {
		error = js.exception_take(vm) or_return
		js.keep(vm, error)
	}
	js.keep(vm, value)
	p := js.promise_pending(vm)
	(p != nil) or_return
	js.keep(vm, js.object_value(p))
	if ok {
		js.promise_resolve(vm, p, value) or_return
	} else {
		js.promise_reject(vm, p, error) or_return
	}
	return js.object_value(p), true
}

// -- Lists of names and values: Headers and FormData --

@(private)
pair_find :: proc "contextless" (vm: ^VM, list: ^js.Array, name: ^js.String, from := 0) -> int {
	for i := from; i + 1 < int(list.count); i += 2 {
		vm.fuel -= 1
		if js.string_equal(vm, js.as_string(list.items[i]), name) {
			return i
		}
	}
	return -1
}

// Without those of a name from `from` on
@(private)
pair_remove :: proc "contextless" (vm: ^VM, list: ^js.Array, name: ^js.String, from := 0) {
	count := from
	for i := from; i + 1 < int(list.count); i += 2 {
		vm.fuel -= 1
		if !js.string_equal(vm, js.as_string(list.items[i]), name) {
			list.items[count], list.items[count + 1] = list.items[i], list.items[i + 1]
			count += 2
		}
	}
	list.count, list.length = u32(count), u32(count)
}

@(private)
pair_set :: proc "contextless" (vm: ^VM, list: ^js.Array, name, value: Value) -> bool {
	at := pair_find(vm, list, js.as_string(name))
	if at < 0 {
		return js.array_push_all(vm, list, name, value)
	}
	list.items[at + 1] = value
	pair_remove(vm, list, js.as_string(name), at + 2)
	return true
}

@(private)
Pairs :: enum u8 {Entries, Keys, Values}

// What `entries` and so on give: the iterator of a list that is made for it
@(private)
pairs_iterate :: proc "contextless" (vm: ^VM, list: ^js.Array, which: Pairs) -> (result: Value, ok: bool) {
	all := js.array_new(vm)
	(all != nil) or_return
	js.keep(vm, js.object_value(all))
	temps := vm.temps_count
	for i := 0; i + 1 < int(list.count); i += 2 {
		vm.temps_count = temps
		js.burn(vm, 1) or_return
		v := list.items[i if which == .Keys else i + 1]
		if which == .Entries {
			both := js.array_of(vm, list.items[i], list.items[i + 1])
			(both != nil) or_return
			v = js.object_value(both)
		}
		js.array_push(vm, all, v) or_return
	}
	f := js.get(vm, js.object_value(all), vm.names[.Iterator]) or_return
	return js.call(vm, f, js.object_value(all))
}

@(private)
pairs_each :: proc "contextless" (vm: ^VM, this: Value, list: ^js.Array, args: []Value) -> (result: Value, ok: bool) {
	f := js.arg(args, 0)
	if !js.is_callable(f) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a function")
	}
	temps := vm.temps_count
	for i := 0; i + 1 < int(list.count); i += 2 {
		vm.temps_count = temps
		js.burn(vm, 1) or_return
		js.call(vm, f, js.arg(args, 1), list.items[i + 1], list.items[i], this) or_return
	}
	return js.UNDEFINED, true
}

// -- Headers -- https://fetch.spec.whatwg.org/#headers-class

// A name in small letters
@(private)
field_name :: proc "contextless" (vm: ^VM, v: Value) -> (name: Value, ok: bool) {
	s := js.to_string(vm, v) or_return
	text := js.string_utf8(vm, s) or_return
	buffer: [256]u8
	if len(text) > len(buffer) || !cors.is_token(text) {
		return js.UNDEFINED, js.throw_type(vm, "Invalid header name")
	}
	for c, i in transmute([]u8)text {
		buffer[i] = strings.lower(c)
	}
	return text_value(vm, string(buffer[:len(text)]))
}

@(private)
field_value :: proc "contextless" (vm: ^VM, v: Value) -> (value: Value, ok: bool) {
	s := js.to_string(vm, v) or_return
	text := js.string_utf8(vm, s) or_return
	spend(of(vm), len(text) / 16)
	text = cors.trim(text)
	for rest := transmute([]u8)text; len(rest) > 0; {
		c, size := utf8.decode_rune(rest)
		if size == 0 || c > 0xFF || c == 0 || c == '\r' || c == '\n' {
			return js.UNDEFINED, js.throw_type(vm, "Invalid header value")
		}
		rest = rest[size:]
	}
	return text_value(vm, text)
}

// Whether a field may be changed. Of a request some never can, which a script does not hear of.
@(private)
field_may :: proc "contextless" (vm: ^VM, h: ^js.Host, name, value: Value) -> (may, ok: bool) {
	switch Guard(int_of(h, H_GUARD)) {
	case .None:
	case .Immutable: return false, js.throw_type(vm, "These headers are immutable")
	case .Request:
		a, b := js.string_utf8(vm, js.as_string(name)) or_return, js.string_utf8(vm, js.as_string(value)) or_return
		return !cors.is_forbidden(a, b), true
	}
	return true, true
}

@(private)
headers_add :: proc "contextless" (vm: ^VM, h: ^js.Host, name, value: Value) -> bool {
	name, value := name, value
	name = field_name(vm, name) or_return
	js.keep(vm, name)
	value = field_value(vm, value) or_return
	js.keep(vm, value)
	may := field_may(vm, h, name, value) or_return
	return !may || js.array_push_all(vm, list_in(h), name, value)
}

@(private)
headers_new :: proc "contextless" (d: ^Dom, guard: Guard, from := js.UNDEFINED, proto: ^js.Object = nil) -> (h: ^js.Host, ok: bool) {
	vm := &d.vm
	list := js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	on := proto
	if on == nil {
		on = proto_of(d, .Headers) or_return
	}
	h = record_on(d, on, .Headers, &RECORD_CLASS, js.object_value(list), js.int_value(i32(guard))) or_return
	js.keep(vm, js.object_value(h))
	if from == js.UNDEFINED {
		return h, true
	}
	if !js.is_object(from) {
		return nil, js.throw_type(vm, "Headers need an object or a list of pairs")
	}
	pairs := js.array_new(vm)
	(pairs != nil) or_return
	js.keep(vm, js.object_value(pairs))
	if other, is_headers := host_in(from, .Headers); is_headers {
		js.array_push_all(vm, pairs, ..list_in(other).items[:list_in(other).count]) or_return
	} else {
		js.pairs_read(vm, pairs, from) or_return
	}
	temps := vm.temps_count
	for i := 0; i + 1 < int(pairs.count); i += 2 {
		vm.temps_count = temps
		headers_add(vm, h, pairs.items[i], pairs.items[i + 1]) or_return
	}
	return h, true
}

@(private)
headers_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	h := headers_new(of(vm), .None, js.arg(args, 0), proto) or_return
	return js.object_value(h), true
}

// All values of a name with commas between them, or NULL
@(private)
headers_find :: proc "contextless" (vm: ^VM, list: ^js.Array, name: ^js.String) -> (value: Value, ok: bool) {
	at := pair_find(vm, list, name)
	if at < 0 {
		return js.NULL, true
	}
	value = list.items[at + 1]
	for {
		at = pair_find(vm, list, name, at + 2)
		if at < 0 {
			return value, true
		}
		comma := text_value(vm, ", ") or_return
		js.keep(vm, comma)
		s := js.string_join(vm, js.as_string(value), js.as_string(comma))
		(s != nil) or_return
		js.keep(vm, js.string_value(s))
		s = js.string_join(vm, s, js.as_string(list.items[at + 1]))
		(s != nil) or_return
		value = js.keep(vm, js.string_value(s))
	}
}

// In order and each name once, but for Set-Cookie. https://fetch.spec.whatwg.org/#concept-header-list-sort-and-combine
@(private)
headers_sorted :: proc "contextless" (vm: ^VM, from: ^js.Array) -> (list: ^js.Array, ok: bool) {
	list = js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	text :: proc "contextless" (v: Value) -> string {
		return js.string_text(js.as_string(v), nil) // a name is ASCII
	}
	temps := vm.temps_count
	for i := 0; i + 1 < int(from.count); i += 2 {
		vm.temps_count = temps
		name, value := from.items[i], from.items[i + 1]
		if text(name) != "set-cookie" {
			if pair_find(vm, list, js.as_string(name)) >= 0 {
				continue
			}
			value = headers_find(vm, from, js.as_string(name)) or_return
		}
		js.array_push_all(vm, list, name, value) or_return
		for j := int(list.count) - 2; j >= 2 && cors.is_before(text(list.items[j]), text(list.items[j - 2])); j -= 2 {
			js.burn(vm, 1) or_return
			list.items[j], list.items[j - 2] = list.items[j - 2], list.items[j]
			list.items[j + 1], list.items[j - 1] = list.items[j - 1], list.items[j + 1]
		}
	}
	return list, true
}

@(private)
headers_append :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Headers) or_return
	need(vm, args, 2) or_return
	return js.UNDEFINED, headers_add(vm, h, args[0], args[1])
}

@(private)
headers_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Headers) or_return
	need(vm, args, 2) or_return
	name := field_name(vm, args[0]) or_return
	js.keep(vm, name)
	value := field_value(vm, args[1]) or_return
	js.keep(vm, value)
	may := field_may(vm, h, name, value) or_return
	return js.UNDEFINED, !may || pair_set(vm, list_in(h), name, value)
}

@(private)
headers_delete :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Headers) or_return
	need(vm, args, 1) or_return
	name := field_name(vm, args[0]) or_return
	js.keep(vm, name)
	if may := field_may(vm, h, name, vm.names[.Empty]) or_return; may {
		pair_remove(vm, list_in(h), js.as_string(name))
	}
	return js.UNDEFINED, true
}

@(private)
headers_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Headers) or_return
	need(vm, args, 1) or_return
	name := field_name(vm, args[0]) or_return
	js.keep(vm, name)
	return headers_find(vm, list_in(h), js.as_string(name))
}

@(private)
headers_has :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Headers) or_return
	need(vm, args, 1) or_return
	name := field_name(vm, args[0]) or_return
	js.keep(vm, name)
	return js.bool_value(pair_find(vm, list_in(h), js.as_string(name)) >= 0), true
}

@(private)
headers_iterate :: proc "contextless" (vm: ^VM, this: Value, which: Pairs) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Headers) or_return
	list := headers_sorted(vm, list_in(h)) or_return
	return pairs_iterate(vm, list, which)
}

@(private)
headers_entries :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return headers_iterate(vm, this, .Entries)
}

@(private)
headers_keys :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return headers_iterate(vm, this, .Keys)
}

@(private)
headers_values :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return headers_iterate(vm, this, .Values)
}

@(private)
headers_each :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Headers) or_return
	list := headers_sorted(vm, list_in(h)) or_return
	return pairs_each(vm, this, list, args)
}

// -- FormData --

@(private)
form_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	proto := proto_for_new(vm) or_return
	list := js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	if v := js.arg(args, 0); v != js.UNDEFINED {
		form, is_node := node_in(d, v)
		if !is_node || html.control_of(doc(d), form) != .None || doc(d).nodes[form].tag != .Form {
			return js.UNDEFINED, js.throw_type(vm, "Argument 1 is not a form")
		}
		by := Id(0)
		if button := js.arg(args, 1); !js.is_nullish(button) {
			by, is_node = node_in(d, button)
			if !is_node || html.form_of(doc(d), by) != form {
				return js.UNDEFINED, js.throw_type(vm, "Argument 2 is no button of that form")
			}
		}
		form_read(d, list, form, by) or_return
	}
	h := record_on(d, proto, .Form, &RECORD_CLASS, js.object_value(list)) or_return
	return js.object_value(h), true
}

// What a form would send, without its files. https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#constructing-the-form-data-set
@(private)
form_read :: proc "contextless" (d: ^Dom, list: ^js.Array, form, by: Id) -> bool {
	vm := &d.vm
	js.burn(vm, int(doc(d).node_count) >> 2) or_return
	held_by :: proc "contextless" (user_ptr: rawptr, id: Id) -> (value: string, ok: bool) {
		d := (^Dom)(user_ptr)
		value, ok = holds(d, id)
		kind := html.control_of(doc(d), id)
		return value, ok || d.hooks.sends == nil && kind != .Checkbox && kind != .Radio
	}
	for size := 4096; size <= FORM_BYTES_MOST; size *= 8 {
		b := js.vm_new_buffer(vm, size) or_return
		js.keep(vm, js.object_value(b))
		if count, fits := html.form_encode(doc(d), form, by, held_by, d, b.bytes[:size]); fits {
			return js.query_read(vm, list, string(b.bytes[:count]))
		}
	}
	return js.throw_range(vm, "The form holds too much")
}

@(private)
FORM_BYTES_MOST :: 4096 * 8 * 8 * 8 // our choice: 2 MiB

@(private)
form_pair :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (list: ^js.Array, name, value: Value, ok: bool) {
	_, h := this_record(vm, this, .Form) or_return
	need(vm, args, 2) or_return
	a := js.to_string(vm, args[0]) or_return
	js.keep(vm, js.string_value(a))
	value = form_value(of(vm), args[1], js.arg(args, 2)) or_return
	return list_in(h), js.string_value(a), value, true
}

@(private)
form_named :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (list: ^js.Array, name: ^js.String, ok: bool) {
	_, h := this_record(vm, this, .Form) or_return
	need(vm, args, 1) or_return
	name = js.to_string(vm, args[0]) or_return
	js.keep(vm, js.string_value(name))
	return list_in(h), name, true
}

@(private)
form_append :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	list, name, value := form_pair(vm, this, args) or_return
	return js.UNDEFINED, js.array_push_all(vm, list, name, value)
}

@(private)
form_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	list, name, value := form_pair(vm, this, args) or_return
	return js.UNDEFINED, pair_set(vm, list, name, value)
}

@(private)
form_delete :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	list, name := form_named(vm, this, args) or_return
	pair_remove(vm, list, name)
	return js.UNDEFINED, true
}

@(private)
form_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	list, name := form_named(vm, this, args) or_return
	at := pair_find(vm, list, name)
	return list.items[at + 1] if at >= 0 else js.NULL, true
}

@(private)
form_get_all :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	list, name := form_named(vm, this, args) or_return
	all := js.array_new(vm)
	(all != nil) or_return
	js.keep(vm, js.object_value(all))
	for at := pair_find(vm, list, name); at >= 0; at = pair_find(vm, list, name, at + 2) {
		js.array_push(vm, all, list.items[at + 1]) or_return
	}
	return js.object_value(all), true
}

@(private)
form_has :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	list, name := form_named(vm, this, args) or_return
	return js.bool_value(pair_find(vm, list, name) >= 0), true
}

@(private)
form_entries :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Form) or_return
	return pairs_iterate(vm, list_in(h), .Entries)
}

@(private)
form_keys :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Form) or_return
	return pairs_iterate(vm, list_in(h), .Keys)
}

@(private)
form_values :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Form) or_return
	return pairs_iterate(vm, list_in(h), .Values)
}

@(private)
form_each :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, h := this_record(vm, this, .Form) or_return
	return pairs_each(vm, this, list_in(h), args)
}

// As a request sends it. It is gone through twice, the first time without a place to write to.
// https://html.spec.whatwg.org/multipage/form-control-infrastructure.html#multipart-form-data
@(private)
form_write :: proc "contextless" (vm: ^VM, list: ^js.Array, boundary: string) -> (body: Value, ok: bool) {
	Writer :: struct {
		into:  []u8,
		count: int,
	}
	put :: proc "contextless" (w: ^Writer, text: string) {
		if w.into != nil {
			copy(w.into[w.count:], text)
		}
		w.count += len(text)
	}
	put_text :: proc "contextless" (w: ^Writer, text: string, is_name: bool) {
		from := 0
		for i := 0; i < len(text); i += 1 {
			c := text[i]
			if c != '\r' && c != '\n' && (c != '"' || !is_name) {
				continue
			}
			put(w, text[from:i])
			if c == '"' {
				put(w, "%22")
			} else {
				put(w, "%0D%0A" if is_name else "\r\n")
				i += int(c == '\r' && i + 1 < len(text) && text[i + 1] == '\n')
			}
			from = i + 1
		}
		put(w, text[from:])
	}
	w: Writer
	for pass in 0 ..< 2 {
		w.count = 0
		temps := vm.temps_count
		for i := 0; i + 1 < int(list.count); i += 2 {
			vm.temps_count = temps
			name := js.string_utf8(vm, js.as_string(list.items[i])) or_return
			value := part_bytes(vm, list.items[i + 1]) or_return
			file, is_blob := host_in(list.items[i + 1], .Blob)
			js.burn(vm, len(name) >> 4 + len(value) >> (uint(6) if is_blob else 4)) or_return
			put(&w, "--")
			put(&w, boundary)
			put(&w, "\r\nContent-Disposition: form-data; name=\"")
			put_text(&w, name, true)
			if is_blob {
				called, type := file_name(vm, file) or_return
				put(&w, "\"; filename=\"")
				put_text(&w, called, true)
				put(&w, "\"\r\nContent-Type: ")
				put(&w, type)
				put(&w, "\r\n\r\n")
				put(&w, string(value))
			} else {
				put(&w, "\"\r\n\r\n")
				put_text(&w, string(value), false)
			}
			put(&w, "\r\n")
		}
		put(&w, "--")
		put(&w, boundary)
		put(&w, "--\r\n")
		if pass == 0 {
			b := js.vm_new_buffer(vm, w.count) or_return
			body = js.keep(vm, js.object_value(b))
			w.into = b.bytes[:w.count]
		}
	}
	return body, true
}

// -- Bodies --

// What a script gives as a body: a string or a buffer of its own, and the type that it has if no other is said.
// https://fetch.spec.whatwg.org/#concept-bodyinit-extract
@(private)
body_take :: proc "contextless" (d: ^Dom, v: Value) -> (body, type: Value, ok: bool) {
	vm := &d.vm
	text, is_params := js.params_text(vm, v) or_return
	if is_params {
		type = text_value(vm, "application/x-www-form-urlencoded;charset=UTF-8") or_return
		return js.keep(vm, text), js.keep(vm, type), true
	}
	if bytes, is_bytes := js.vm_bytes(v); is_bytes {
		b := js.vm_new_buffer(vm, len(bytes)) or_return
		bytes, _ = js.vm_bytes(v)
		copy(b.bytes[:b.length], bytes)
		return js.keep(vm, js.object_value(b)), js.UNDEFINED, true
	}
	if h, is_blob := host_in(v, .Blob); is_blob {
		type = slot(h, O_TYPE)^
		return slot(h, O_BYTES)^, type if js.as_string(type).length > 0 else js.UNDEFINED, true
	}
	if h, is_form := host_in(v, .Form); is_form {
		START :: "multipart/form-data; boundary="
		buffer: [len(START) + 40]u8
		count := copy(buffer[:], START + "----RagnarokForm")
		random: [12]u8
		js.random_fill(vm, random[:]) or_return

		count += len(hex.encode(buffer[count:], random[:]))
		type = text_value(vm, string(buffer[:count])) or_return
		js.keep(vm, type)
		body = form_write(vm, list_in(h), string(buffer[len(START):count])) or_return
		return body, type, true
	}
	s := js.to_string(vm, v) or_return
	js.keep(vm, js.string_value(s))
	type = text_value(vm, "text/plain;charset=UTF-8") or_return
	return js.string_value(s), js.keep(vm, type), true
}

// The same, or a stream for a Request or a Response
@(private)
body_or_stream_take :: proc "contextless" (d: ^Dom, v: Value) -> (body, type: Value, ok: bool) {
	stream, is_stream := host_in(v, .Readable)
	if !is_stream {
		return body_take(d, v)
	}
	return v, js.UNDEFINED, !stream_is_unusable(stream) || js.throw_type(&d.vm, "The stream is locked, or somebody has read from it")
}

@(private)
stream_is_unusable :: proc "contextless" (stream: ^js.Host) -> bool {
	return slot(stream, RS_DISTURBED)^ == js.TRUE || slot(stream, RS_READER)^ != js.UNDEFINED
}

// https://fetch.spec.whatwg.org/#body-unusable
@(private)
body_is_unusable :: proc "contextless" (h: ^js.Host) -> bool {
	if stream, is_stream := host_in(slot(h, B_BODY)^, .Readable); is_stream {
		return stream_is_unusable(stream)
	}
	return slot(h, B_USED)^ == js.TRUE
}

// https://fetch.spec.whatwg.org/#dom-body-bodyused
@(private)
body_is_used :: proc "contextless" (h: ^js.Host) -> Value {
	if stream, is_stream := host_in(slot(h, B_BODY)^, .Readable); is_stream {
		return slot(stream, RS_DISTURBED)^
	}
	return slot(h, B_USED)^
}

// The body as a stream, which it stays from then on, so all that reads it later goes the same way as the script.
// https://fetch.spec.whatwg.org/#dom-body-body
@(private)
body_stream :: proc "contextless" (d: ^Dom, h: ^js.Host) -> (stream: Value, ok: bool) {
	body := slot(h, B_BODY)^
	if _, is_stream := host_in(body, .Readable); is_stream || body == js.NULL {
		return body, true
	}
	is_used := slot(h, B_USED)^ == js.TRUE
	made := bytes_stream(d, js.NULL if is_used else body) or_return
	slot(made, RS_DISTURBED)^ = js.bool_value(is_used)
	slot(h, B_BODY)^ = js.object_value(made)
	return js.object_value(made), true
}

// A stream with a copy of these bytes in one chunk, or none if there are none
@(private)
bytes_stream :: proc "contextless" (d: ^Dom, body: Value) -> (stream: ^js.Host, ok: bool) {
	vm := &d.vm
	none := js.UNDEFINED
	stream = readable_new(d, 0, none, .None, none, none, none) or_return
	bytes: []u8
	if body != js.NULL {
		bytes = body_bytes(vm, body) or_return
	}
	c := host_at(stream, RS_CONTROLLER)
	if len(bytes) > 0 {
		chunk := bytes_view(vm, bytes) or_return
		source_enqueue(d, c, chunk) or_return
	}
	return stream, source_close(d, c)
}

@(private)
body_bytes :: proc "contextless" (vm: ^VM, body: Value) -> (bytes: []u8, ok: bool) {
	if js.is_string(body) {
		text := js.string_utf8(vm, js.as_string(body)) or_return
		return transmute([]u8)text, true
	}
	bytes, _ = js.vm_bytes(body)
	return bytes, true
}

// Bytes as text, which is always UTF-8 for `fetch`. https://encoding.spec.whatwg.org/#utf-8-decode
@(private)
bytes_text :: proc "contextless" (vm: ^VM, bytes: []u8) -> (text: Value, ok: bool) {
	bytes := bytes
	if len(bytes) >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
		bytes = bytes[3:]
	}
	js.burn(vm, len(bytes) >> 6) or_return
	return text_value(vm, string(bytes))
}

@(private)
Body_As :: enum i32 {
	Text,
	Json,
	Buffer,
	Bytes,
	Blob,
	Call, // not for a script: a request goes to the server
}

// A Request or a Response
@(private)
this_body :: proc "contextless" (vm: ^VM, this: Value) -> (h: ^js.Host, ok: bool) {
	is_host: bool
	h, is_host = js.as_host(this)
	return h, is_host && (what_of(h) == .Request || what_of(h) == .Response) || js.throw_type(vm, "Illegal invocation")
}

@(private)
body_read :: proc "contextless" (vm: ^VM, this: Value, how: Body_As) -> (promise: Value, ok: bool) {
	begin :: proc "contextless" (vm: ^VM, this: Value, how: Body_As) -> (promise: Value, ok: bool) {
		h := this_body(vm, this) or_return
		if body_is_unusable(h) {
			return js.UNDEFINED, js.throw_type(vm, "body stream already read")
		}
		body := slot(h, B_BODY)^
		if _, is_stream := host_in(body, .Readable); is_stream {
			promise = pending(vm) or_return
			return promise, body_collect(of(vm), h, how, promise)
		}
		slot(h, B_USED)^ = js.bool_value(body != js.NULL)
		value := body_as(of(vm), h, body, how) or_return
		return resolved(vm, value)
	}
	return returned(vm, begin(vm, this, how))
}

@(private)
body_as :: proc "contextless" (d: ^Dom, h: ^js.Host, body: Value, how: Body_As) -> (value: Value, ok: bool) {
	if how == .Blob {
		headers, _ := js.as_host(slot(h, B_HEADERS)^)
		return blob_of(d, body, list_in(headers))
	}
	return bytes_as(&d.vm, body, how)
}

// What is known while all of a stream is read: the promise to keep, for what, the chunks so far, whose body it is, and the
// reader
@(private)
L_PROMISE, L_HOW, L_CHUNKS, L_BODY, L_READER :: 0, 1, 2, 3, 4

// Reads a body that is a stream to its end. https://streams.spec.whatwg.org/#readablestreamdefaultreader-read-all-bytes
@(private)
body_collect :: proc "contextless" (d: ^Dom, h: ^js.Host, how: Body_As, promise: Value) -> bool {
	vm := &d.vm
	reader := reader_new(d, host_at(h, B_BODY)) or_return
	chunks := js.array_new(vm)
	(chunks != nil) or_return
	js.keep(vm, js.object_value(chunks))
	list := js.array_of(vm, promise, js.int_value(i32(how)), js.object_value(chunks), js.object_value(h), js.object_value(reader))
	(list != nil) or_return
	return reader_read(d, reader, .All, js.object_value(list))
}

// The next chunk is asked for in a microtask, as a stream with many of them would fill the stack.
@(private)
body_chunk :: proc "contextless" (d: ^Dom, data, chunk: Value) -> bool {
	vm := &d.vm
	list := (^js.Array)(js.as_object(data))
	if !js.is_object(chunk) || js.as_object(chunk).kind != .View || (^js.View)(js.as_object(chunk)).item != .Uint8 {
		error := type_error(vm, "A chunk of the body is not a Uint8Array") or_return
		return js.promise_reject(vm, promise_in(list.items[L_PROMISE]), error)
	}
	bytes, _ := js.vm_bytes(chunk)
	copied := bytes_view(vm, bytes) or_return
	js.array_push(vm, (^js.Array)(js.as_object(list.items[L_CHUNKS])), copied) or_return
	f := after_make(d, .Body_More, data) or_return
	return js.vm_queue_microtask(vm, f, js.UNDEFINED, js.TRUE)
}

@(private)
body_whole :: proc "contextless" (d: ^Dom, data: Value) -> bool {
	vm := &d.vm
	list := (^js.Array)(js.as_object(data))
	chunks := (^js.Array)(js.as_object(list.items[L_CHUNKS]))
	size := 0
	for chunk in chunks.items[:chunks.count] {
		bytes, _ := js.vm_bytes(chunk)
		size += len(bytes)
	}
	js.burn(vm, size >> 6 + int(chunks.count)) or_return
	b: ^js.Buffer
	if chunks.count == 1 { // it is a copy already, and can be large
		b = (^js.View)(js.as_object(chunks.items[0])).buffer
	} else {
		b = js.vm_new_buffer(vm, size) or_return
		js.keep(vm, js.object_value(b))
		at := 0
		for chunk in chunks.items[:chunks.count] {
			bytes, _ := js.vm_bytes(chunk)
			at += copy(b.bytes[at:b.length], bytes)
		}
	}
	h, _ := js.as_host(list.items[L_BODY])
	p, how := promise_in(list.items[L_PROMISE]), Body_As(js.as_int(list.items[L_HOW]))
	value: Value
	fine: bool
	if how == .Call {
		fine = fetch_send(d, h, js.object_value(b), list.items[L_PROMISE])
	} else {
		value, fine = body_as(d, h, js.object_value(b), how)
	}
	if !fine {
		error := js.exception_take(vm) or_return
		return js.promise_reject(vm, p, error)
	}
	return how == .Call || js.promise_resolve(vm, p, value)
}

// A body in the form that a script wants. What it gets is its own.
@(private)
bytes_as :: proc "contextless" (vm: ^VM, body: Value, how: Body_As) -> (value: Value, ok: bool) {
	bytes := body_bytes(vm, body) or_return
	switch how {
	case .Text: return bytes_text(vm, bytes)
	case .Json:
		text := bytes_text(vm, bytes) or_return
		js.keep(vm, text)
		return js.json_read(vm, text)
	case .Buffer, .Bytes:
		b := js.vm_new_buffer(vm, len(bytes)) or_return
		js.keep(vm, js.object_value(b))
		bytes = body_bytes(vm, body) or_return
		copy(b.bytes[:b.length], bytes)
		if how == .Buffer {
			return js.object_value(b), true
		}
		view := js.vm_new_view(vm, .Uint8, b, 0, int(b.length)) or_return
		return js.object_value(view), true
	case .Blob, .Call: // body_as and body_whole
	}
	return
}

@(private)
body_text :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return body_read(vm, this, .Text)
}

@(private)
body_json :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return body_read(vm, this, .Json)
}

@(private)
body_buffer :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return body_read(vm, this, .Buffer)
}

@(private)
body_view :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return body_read(vm, this, .Bytes)
}

@(private)
body_blob :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return body_read(vm, this, .Blob)
}

// -- Request -- https://fetch.spec.whatwg.org/#request-class

@(private, rodata)
MODE_NAMES := [?]string{"cors", "no-cors", "same-origin"} // as Call_Mode has them, and so on
@(private, rodata)
CREDENTIALS_NAMES := [?]string{"same-origin", "include", "omit"}
@(private, rodata)
REDIRECT_NAMES := [?]string{"follow", "error", "manual"}
@(private, rodata)
CACHE_NAMES := [?]string{"default", "no-store", "reload", "no-cache", "force-cache", "only-if-cached"}

// A word of an option, as its place in the list, or `usual`
@(private)
option_word :: proc "contextless" (vm: ^VM, init: Value, name: string, words: []string, usual: Value) -> (which: Value, ok: bool) {
	v := option_get(vm, init, name) or_return
	if v == js.UNDEFINED {
		return usual, true
	}
	s := js.to_string(vm, v) or_return
	text := js.string_utf8(vm, s) or_return
	for word, i in words {
		if word == text {
			return js.int_value(i32(i)), true
		}
	}
	return js.UNDEFINED, js.throw_type(vm, "'%s' is no valid value of '%s'", text, name)
}

// A method as it is sent: the usual ones can be written in small letters. https://fetch.spec.whatwg.org/#concept-method-normalize
@(private)
method_take :: proc "contextless" (vm: ^VM, v: Value) -> (method: Value, ok: bool) {
	s := js.to_string(vm, v) or_return
	text := js.string_utf8(vm, s) or_return
	if !cors.is_token(text) || cors.is_forbidden_method(text) {
		return js.UNDEFINED, js.throw_type(vm, "'%s' is no valid HTTP method", text)
	}
	for one in ([?]string{"GET", "POST", "HEAD", "PUT", "DELETE", "OPTIONS"}) {
		if strings.equal_fold(one, text) {
			return text_value(vm, one)
		}
	}
	return js.string_value(s), true
}

// An address that a script asks for, whole. https://fetch.spec.whatwg.org/#dom-request
@(private)
call_address :: proc "contextless" (d: ^Dom, v: Value) -> (address: Value, ok: bool) {
	vm := &d.vm
	s := js.to_string(vm, v) or_return
	text := js.string_utf8(vm, s) or_return
	buffer: [url.BYTES_MOST]u8
	whole, fine := address_of(d, buffer[:], text)
	if !fine {
		return js.UNDEFINED, js.throw_type(vm, "Failed to parse URL")
	}
	if authority := url.split(whole).authority; host_of(authority) != authority {
		return js.UNDEFINED, js.throw_type(vm, "An address with a name and a password cannot be asked for")
	}
	return text_value(vm, whole)
}

@(private)
request_make :: proc "contextless" (d: ^Dom, args: []Value, proto: ^js.Object = nil) -> (h: ^js.Host, ok: bool) {
	vm := &d.vm
	need(vm, args, 1) or_return
	init := js.arg(args, 1)
	if !js.is_nullish(init) && !js.is_object(init) {
		return nil, js.throw_type(vm, "Argument 2 is not an object")
	}
	has_init := js.is_object(init)
	first := js.int_value(0)
	get := text_value(vm, "GET") or_return
	js.keep(vm, get)
	values := [10]Value{js.NULL, js.FALSE, js.UNDEFINED, js.UNDEFINED, get, first, first, first, first, js.NULL}
	from, is_request := host_in(args[0], .Request)
	fields := js.UNDEFINED
	if is_request {
		for &v, i in values[R_URL:] {
			v = slot(from, R_URL + i)^
		}
		fields = slot(from, B_HEADERS)^
	} else {
		values[R_URL] = call_address(d, args[0]) or_return
		js.keep(vm, values[R_URL])
	}
	given := js.UNDEFINED
	if has_init {
		values[R_MODE] = option_word(vm, init, "mode", MODE_NAMES[:], values[R_MODE]) or_return
		values[R_CREDENTIALS] = option_word(vm, init, "credentials", CREDENTIALS_NAMES[:], values[R_CREDENTIALS]) or_return
		values[R_CACHE] = option_word(vm, init, "cache", CACHE_NAMES[:], values[R_CACHE]) or_return
		values[R_REDIRECT] = option_word(vm, init, "redirect", REDIRECT_NAMES[:], values[R_REDIRECT]) or_return
		if v := option_get(vm, init, "method") or_return; v != js.UNDEFINED {
			values[R_METHOD] = method_take(vm, v) or_return
			js.keep(vm, values[R_METHOD])
		}
		if v := option_get(vm, init, "signal") or_return; v != js.UNDEFINED {
			if _, is_signal := host_in(v, .Signal); !is_signal && v != js.NULL {
				return nil, js.throw_type(vm, "'signal' is no AbortSignal")
			}
			values[R_SIGNAL] = js.keep(vm, v)
		}
		if v := option_get(vm, init, "headers") or_return; v != js.UNDEFINED {
			fields = v
		}
		given = option_get(vm, init, "body") or_return
		js.keep(vm, given)
	}
	headers := headers_new(d, .Request, fields) or_return
	values[B_HEADERS] = js.object_value(headers)
	method := js.string_utf8(vm, js.as_string(values[R_METHOD])) or_return
	has_old := is_request && slot(from, B_BODY)^ != js.NULL && js.is_nullish(given)
	if (!js.is_nullish(given) || has_old) && (method == "GET" || method == "HEAD") {
		return nil, js.throw_type(vm, "Request with GET/HEAD method cannot have body")
	}
	if !js.is_nullish(given) {
		type: Value
		values[B_BODY], type = body_or_stream_take(d, given) or_return
		type_set(vm, headers, type) or_return
		if values[B_BODY] == given && js.is_object(given) { // a stream
			if duplex := option_get(vm, init, "duplex") or_return; duplex == js.UNDEFINED {
				return nil, js.throw_type(vm, "A request with a stream needs 'duplex'")
			}
			option_word(vm, init, "duplex", {"half"}, js.UNDEFINED) or_return
		}
	} else if is_request {
		if body_is_unusable(from) {
			return nil, js.throw_type(vm, "Cannot construct a Request with a Request object that has already been used")
		}
		values[B_BODY] = slot(from, B_BODY)^
		slot(from, B_USED)^ = js.bool_value(values[B_BODY] != js.NULL)
		if stream, is_stream := host_in(values[B_BODY], .Readable); is_stream { // The old one keeps its own, which is used up.
			none := js.UNDEFINED
			t := transform_new(d, {1, none}, {0, none}, none, .Script, none, none, none, none) or_return
			p := pipe_begin(d, stream, host_at(t, TS_WRITABLE), {}, none) or_return
			promise_in(p).is_handled = true
			values[B_BODY] = slot(t, TS_READABLE)^
		}
	}
	if values[R_MODE] == js.int_value(i32(Call_Mode.No_Cors)) {
		if !cors.is_plain_method(method) {
			return nil, js.throw_type(vm, "'%s' is unsupported in no-cors mode", method)
		}
		plain_keep(vm, headers) or_return
	}
	on := proto
	if on == nil {
		on = proto_of(d, .Request) or_return
	}
	h = record_on(d, on, .Request, &RECORD_CLASS, ..values[:]) or_return
	js.keep(vm, js.object_value(h))
	return h, true
}

// The type of a body, if the script has not said another one
@(private)
type_set :: proc "contextless" (vm: ^VM, headers: ^js.Host, type: Value) -> bool {
	if type == js.UNDEFINED {
		return true
	}
	name := text_value(vm, "content-type") or_return
	js.keep(vm, name)
	return pair_find(vm, list_in(headers), js.as_string(name)) >= 0 || js.array_push_all(vm, list_in(headers), name, type)
}

// Only what goes to any server without a question is left. https://fetch.spec.whatwg.org/#concept-headers-guard
@(private)
plain_keep :: proc "contextless" (vm: ^VM, headers: ^js.Host) -> bool {
	list := list_in(headers)
	count := 0
	temps := vm.temps_count
	for i := 0; i + 1 < int(list.count); i += 2 {
		vm.temps_count = temps
		name := js.string_utf8(vm, js.as_string(list.items[i])) or_return
		value := js.string_utf8(vm, js.as_string(list.items[i + 1])) or_return
		if cors.is_plain(name, value) && name != "range" {
			list.items[count], list.items[count + 1] = list.items[i], list.items[i + 1]
			count += 2
		}
	}
	list.count, list.length = u32(count), u32(count)
	return true
}

@(private)
request_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	h := request_make(of(vm), args, proto) or_return
	return js.object_value(h), true
}

@(private)
request_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	d, h := this_record(vm, this, .Request) or_return
	switch what {
	case -1:            return text_value(vm, "half") // `duplex`
	case B_BODY:        return body_stream(d, h)
	case B_USED:        return body_is_used(h), true
	case R_MODE:        return text_value(vm, MODE_NAMES[int_of(h, what)])
	case R_CREDENTIALS: return text_value(vm, CREDENTIALS_NAMES[int_of(h, what)])
	case R_REDIRECT:    return text_value(vm, REDIRECT_NAMES[int_of(h, what)])
	case R_CACHE:       return text_value(vm, CACHE_NAMES[int_of(h, what)])
	case R_SIGNAL:
		if slot(h, what)^ == js.NULL { // there always is one
			signal := signal_new(d) or_return
			slot(h, what)^ = js.object_value(signal)
		}
	}
	return slot(h, what)^, true
}

@(private)
request_clone :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Request) or_return
	return body_clone(d, h, .Request, .Request)
}

// Another one with the same body, of which nobody changes the bytes, and headers of its own
@(private)
body_clone :: proc "contextless" (d: ^Dom, h: ^js.Host, which: Interface, what: What) -> (result: Value, ok: bool) {
	vm := &d.vm
	if body_is_unusable(h) {
		return js.UNDEFINED, js.throw_type(vm, "The body is already used")
	}
	old, _ := js.as_host(slot(h, B_HEADERS)^)
	headers := headers_new(d, .None, slot(h, B_HEADERS)^) or_return
	slot(headers, H_GUARD)^ = slot(old, H_GUARD)^
	from := (^js.Array)(h.user_data)
	made := record_new(d, which, what, &RECORD_CLASS, ..from.items[:from.count]) or_return
	slot(made, B_HEADERS)^ = js.object_value(headers)
	if stream, is_stream := host_in(slot(h, B_BODY)^, .Readable); is_stream { // https://fetch.spec.whatwg.org/#concept-body-clone
		branches := readable_tee(d, stream, true) or_return
		slot(h, B_BODY)^, slot(made, B_BODY)^ = js.object_value(branches[0]), js.object_value(branches[1])
	}
	return js.object_value(made), true
}

// -- Response -- https://fetch.spec.whatwg.org/#response-class

@(private)
response_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	return response_make(of(vm), js.arg(args, 0), js.arg(args, 1), "", proto)
}

@(private)
response_make :: proc "contextless" (d: ^Dom, body, init: Value, type: string, proto: ^js.Object) -> (result: Value, ok: bool) {
	vm := &d.vm
	if !js.is_nullish(init) && !js.is_object(init) {
		return js.UNDEFINED, js.throw_type(vm, "Argument 2 is not an object")
	}
	status, words, fields := i32(200), vm.names[.Empty], js.UNDEFINED
	if js.is_object(init) {
		if v := option_get(vm, init, "status") or_return; v != js.UNDEFINED {
			status = js.to_int32(vm, v) or_return
		}
		if v := option_get(vm, init, "statusText") or_return; v != js.UNDEFINED {
			words = field_value(vm, v) or_return
			js.keep(vm, words)
		}
		fields = option_get(vm, init, "headers") or_return
	}
	if status < 200 || status > 599 {
		return js.UNDEFINED, js.throw_range(vm, "The status is outside of 200 to 599")
	}
	headers := headers_new(d, .None, fields) or_return
	bytes := js.NULL
	if !js.is_nullish(body) {
		if status == 204 || status == 205 || status == 304 {
			return js.UNDEFINED, js.throw_type(vm, "A response with that status cannot have a body")
		}
		usual: Value
		bytes, usual = body_or_stream_take(d, body) or_return
		if type != "" {
			usual = text_value(vm, type) or_return
			js.keep(vm, usual)
		}
		type_set(vm, headers, usual) or_return
	}
	kind := text_value(vm, "default") or_return
	h := record_on(d, proto, .Response, &RECORD_CLASS, bytes, js.FALSE, js.object_value(headers), vm.names[.Empty], js.int_value(status), words, kind, js.FALSE) or_return
	return js.object_value(h), true
}

@(private)
response_json :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	text := js.json_write(vm, args[0]) or_return
	if !js.is_string(text) {
		return js.UNDEFINED, js.throw_type(vm, "The data is not JSON serializable")
	}
	js.keep(vm, text)
	proto := proto_of(of(vm), .Response) or_return
	return response_make(of(vm), text, js.arg(args, 1), "application/json", proto)
}

@(private)
response_error :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	headers := headers_new(d, .Immutable) or_return
	kind := text_value(vm, "error") or_return
	h := record_new(d, .Response, .Response, &RECORD_CLASS, js.NULL, js.FALSE, js.object_value(headers), vm.names[.Empty], js.int_value(0), vm.names[.Empty], kind, js.FALSE) or_return
	return js.object_value(h), true
}

@(private)
response_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	d, h := this_record(vm, this, .Response) or_return
	switch what {
	case -1: // `ok`
		status := int_of(h, S_STATUS)
		return js.bool_value(status >= 200 && status < 300), true
	case B_BODY: return body_stream(d, h)
	case B_USED: return body_is_used(h), true
	}
	return slot(h, what)^, true
}

@(private)
response_clone :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, h := this_record(vm, this, .Response) or_return
	return body_clone(d, h, .Response, .Response)
}

// -- Asking --

// Hands a request to the program. `owner` hears of the answer. Not ok if a script has to be told now, by what was thrown.
@(private)
ask_send :: proc "contextless" (d: ^Dom, c: Call, fields: ^js.Array, body, owner: Value, signal: ^js.Host) -> (serial: u32, ok: bool) {
	vm := &d.vm
	c := c
	place: ^Asked
	for &a in d.asks {
		if a.serial == 0 {
			place = &a
			break
		}
	}
	if place == nil {
		return 0, js.throw_type(vm, "Failed to fetch")
	}
	bytes := 0
	temps := vm.temps_count
	lines: ^js.Buffer
	for pass in 0 ..< 2 {
		at := 0
		for i := 0; i + 1 < int(fields.count); i += 2 {
			vm.temps_count = temps
			name := js.string_utf8(vm, js.as_string(fields.items[i])) or_return
			value := js.string_utf8(vm, js.as_string(fields.items[i + 1])) or_return
			if pass == 0 {
				bytes += len(name) + len(value) + 4
				continue
			}
			at += copy(lines.bytes[at:lines.length], name)
			at += copy(lines.bytes[at:lines.length], ": ")
			for rest := transmute([]u8)value; len(rest) > 0; { // one byte for each character
				r, size := utf8.decode_rune(rest)
				lines.bytes[at] = u8(r)
				at += 1
				rest = rest[max(size, 1):]
			}
			at += copy(lines.bytes[at:lines.length], "\r\n")
		}
		if pass == 0 {
			vm.temps_count = temps
			lines = js.vm_new_buffer(vm, bytes) or_return
			js.keep(vm, js.object_value(lines))
			temps = vm.temps_count
		} else {
			c.fields = string(lines.bytes[:at])
		}
	}
	if body != js.NULL {
		c.body, c.has_body = body_bytes(vm, body) or_return, true
	}
	d.ask_serial = max(d.ask_serial + 1, 1) & 0x3FFF_FFFF // so that it fits into an Int
	c.serial = max(d.ask_serial, 1)
	if len(c.address) > len(BLOB_SCHEME) && c.address[:len(BLOB_SCHEME)] == BLOB_SCHEME {
		blob_ask(d, &c) or_return
	} else if d.hooks.ask == nil || !d.hooks.ask(d.hooks.user_ptr, &c) {
		return 0, js.throw_type(vm, "Failed to fetch")
	}
	place^ = {c.serial, owner, signal}
	return c.serial, true
}

@(private)
window_fetch :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d := of(vm)
	p := js.promise_pending(vm)
	(p != nil) or_return
	result = js.keep(vm, js.object_value(p))
	if !fetch_begin(d, args, result) {
		error := js.exception_take(vm) or_return
		js.keep(vm, error)
		js.promise_reject(vm, p, error) or_return
	}
	return result, true
}

@(private)
fetch_begin :: proc "contextless" (d: ^Dom, args: []Value, owner: Value) -> bool {
	vm := &d.vm
	h := request_make(d, args) or_return
	if signal := host_at(h, R_SIGNAL); signal != nil && signal_is_done(signal) {
		return js.throw(vm, slot(signal, 1)^)
	}
	if _, is_stream := host_in(slot(h, B_BODY)^, .Readable); is_stream {
		if body_is_unusable(h) {
			return js.throw_type(vm, "body stream already read")
		}
		return body_collect(d, h, .Call, owner)
	}
	return fetch_send(d, h, slot(h, B_BODY)^, owner)
}

@(private)
fetch_send :: proc "contextless" (d: ^Dom, h: ^js.Host, body, owner: Value) -> bool {
	vm := &d.vm
	signal := host_at(h, R_SIGNAL)
	if signal != nil && signal_is_done(signal) { // while the body was read
		return js.throw(vm, slot(signal, 1)^)
	}
	c := Call {
		address     = js.string_utf8(vm, js.as_string(slot(h, R_URL)^)) or_return,
		method      = js.string_utf8(vm, js.as_string(slot(h, R_METHOD)^)) or_return,
		mode        = Call_Mode(int_of(h, R_MODE)),
		credentials = Call_Credentials(int_of(h, R_CREDENTIALS)),
		redirect    = Call_Redirect(int_of(h, R_REDIRECT)),
	}
	headers, _ := js.as_host(slot(h, B_HEADERS)^)
	_, ok := ask_send(d, c, list_in(headers), body, owner, signal)
	return ok
}

// Sends something that nobody waits for. False if it was not even begun. https://www.w3.org/TR/beacon/
@(private)
navigator_beacon :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	need(vm, args, 1) or_return
	d := of(vm)
	buffer: [url.BYTES_MOST]u8
	text := js.string_utf8(vm, arg_string(vm, args, 0) or_return) or_return
	address, fine := address_of(d, buffer[:], text)
	if p := url.split(address); !fine || p.scheme != "http" && p.scheme != "https" {
		return js.UNDEFINED, js.throw_type(vm, "That address cannot be asked")
	}
	fields := js.array_new(vm)
	(fields != nil) or_return
	js.keep(vm, js.object_value(fields))
	body := js.NULL
	if v := js.arg(args, 1); !js.is_nullish(v) {
		if _, is_stream := host_in(v, .Readable); is_stream {
			return js.UNDEFINED, js.throw_type(vm, "A beacon cannot have a stream as its body")
		}
		type: Value
		body, type = body_take(d, v) or_return
		if type != js.UNDEFINED {
			name := text_value(vm, "content-type") or_return
			js.array_push_all(vm, fields, name, type) or_return
		}
	}
	if _, sent := ask_send(d, {address = address, method = "POST", mode = .No_Cors, credentials = .Include}, fields, body, js.UNDEFINED, nil); !sent {
		error_forget(vm)
		return js.FALSE, vm.error == .None
	}
	return js.TRUE, true
}

// Gives up what was asked for with a signal. In the middle of a script.
@(private)
asks_abort :: proc "contextless" (d: ^Dom, signal: ^js.Host, reason: Value) -> bool {
	for &a in d.asks {
		if a.serial == 0 || a.signal != signal {
			continue
		}
		one := a
		a = {}
		if d.hooks.ask_stop != nil {
			d.hooks.ask_stop(d.hooks.user_ptr, one.serial)
		}
		js.keep(&d.vm, one.owner)
		if stream, is_stream := host_in(one.owner, .Readable); is_stream {
			source_error(d, host_at(stream, RS_CONTROLLER), reason) or_return
			continue
		}
		js.promise_reject(&d.vm, (^js.Promise)(js.as_object(one.owner)), reason) or_return
	}
	return true
}

@(private)
ask_forget :: proc "contextless" (d: ^Dom, serial: u32) {
	for &a in d.asks {
		if serial != 0 && a.serial == serial {
			a = {}
			if d.hooks.ask_stop != nil {
				d.hooks.ask_stop(d.hooks.user_ptr, serial)
			}
		}
	}
}

@(private)
Arrived :: struct {
	using asked: Asked,
	answer:      ^Answer,
}

// What a server said, or that it did not. Not in the middle of a script.
answered :: proc "contextless" (d: ^Dom, serial: u32, answer: ^Answer) {
	for &a in d.asks {
		if serial == 0 || a.serial != serial {
			continue
		}
		one := Arrived{a, answer}
		if !answer.is_open { // or answer_take puts the stream there
			a = {}
		}
		js.keep(&d.vm, one.owner)
		if caught, threw, ok := guarded(d, answer_take, &one); ok && threw {
			complain(d, caught)
		}
		jobs_run(d)
		return
	}
}

// What to give next to who asked with that serial
answer_wish :: proc "contextless" (d: ^Dom, serial: u32) -> Answer_Wish {
	for &a in d.asks {
		if serial == 0 || a.serial != serial || a.owner == js.UNDEFINED {
			continue
		}
		h, is_host := js.as_host(a.owner)
		if !is_host {
			return .Head
		}
		reader := host_at(h, RS_READER) if what_of(h) == .Readable else nil
		if reader == nil {
			break
		}
		reads := queue_in(reader, RR_REQUESTS)
		if queue_count(reads) > 0 && Read(js.as_int(reads.items[js.as_int(reads.items[0])])) != .All {
			return .More
		}
		break
	}
	return .Whole
}

@(private)
Answer_Piece :: struct {
	stream: Value,
	bytes:  []u8,
	end:    Answer_End,
}

// The next piece of a body whose answer was `is_open`, or its end, or both. Not in the middle of a script.
answer_more :: proc "contextless" (d: ^Dom, serial: u32, bytes: []u8, end: Answer_End) {
	for &a in d.asks {
		if serial == 0 || a.serial != serial {
			continue
		}
		one := Answer_Piece{a.owner, bytes, end}
		if end != .Open {
			a = {}
		}
		js.keep(&d.vm, one.stream)
		if caught, threw, ok := guarded(d, piece_take, &one); ok && threw {
			complain(d, caught)
		}
		jobs_run(d)
		return
	}
}

@(private)
piece_take :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
	vm, one := &d.vm, (^Answer_Piece)(data)
	js.keep(vm, one.stream)
	stream, is_stream := host_in(one.stream, .Readable)
	if !is_stream {
		return true
	}
	c := host_at(stream, RS_CONTROLLER)
	if len(one.bytes) > 0 {
		chunk := bytes_view(vm, one.bytes) or_return
		source_enqueue(d, c, chunk) or_return
	}
	switch one.end {
	case .Open:
	case .Done: return source_close(d, c)
	case .Failed:
		error := type_error(vm, "The answer broke off") or_return
		return source_error(d, c, error)
	}
	return true
}

@(private)
answer_take :: proc "contextless" (d: ^Dom, data: rawptr) -> bool {
	vm, one := &d.vm, (^Arrived)(data)
	js.keep(vm, one.owner)
	if one.owner == js.UNDEFINED {
		return true
	}
	if h, is_host := js.as_host(one.owner); is_host {
		if what_of(h) == .Node {
			return player_answered(d, h, one.serial, one.answer)
		}
		return xhr_answered(d, h, one.serial, one.answer)
	}
	p := (^js.Promise)(js.as_object(one.owner))
	a := one.answer
	if !a.is_there {
		js.throw_type(vm, "Failed to fetch")
		error := js.exception_take(vm) or_return
		js.keep(vm, error)
		return js.promise_reject(vm, p, error)
	}
	is_dark := a.kind == .Opaque || a.kind == .Opaque_Redirect
	headers := headers_new(d, .Immutable) or_return
	body := js.NULL
	comes := false
	if !is_dark {
		fields_read(vm, list_in(headers), a.fields) or_return
	}
	if !is_dark && a.status != 204 && a.status != 205 && a.status != 304 { // https://fetch.spec.whatwg.org/#null-body-status
		comes = a.is_open
		if comes {
			none := js.UNDEFINED
			stream := readable_new(d, 0, none, .Answer, js.int_value(i32(one.serial)), none, none) or_return
			body = js.keep(vm, js.object_value(stream))
		} else {
			b := js.vm_new_buffer(vm, len(a.body)) or_return
			copy(b.bytes[:b.length], a.body)
			body = js.keep(vm, js.object_value(b))
		}
	}
	address := text_value(vm, a.address if !is_dark else "") or_return
	js.keep(vm, address)
	names := [?]string{"basic", "cors", "opaque", "opaqueredirect"}
	kind := text_value(vm, names[a.kind]) or_return
	js.keep(vm, kind)
	status := js.int_value(i32(a.status) if !is_dark else 0)
	h := record_new(d, .Response, .Response, &RECORD_CLASS, body, js.FALSE, js.object_value(headers), address, status, vm.names[.Empty], kind, js.bool_value(a.moved && !is_dark)) or_return
	js.keep(vm, js.object_value(h))
	if a.is_open {
		for &asked in d.asks {
			if asked.serial == one.serial && comes {
				asked.owner = body
			} else if asked.serial == one.serial {
				asked = {}
			}
		}
	}
	return js.promise_resolve(vm, p, js.object_value(h))
}

@(private)
fields_read :: proc "contextless" (vm: ^VM, list: ^js.Array, fields: string) -> bool {
	at := 0
	temps := vm.temps_count
	for name, value in cors.field_next(fields, &at) {
		vm.temps_count = temps
		buffer: [256]u8
		if len(name) > len(buffer) {
			continue
		}
		for c, i in transmute([]u8)name {
			buffer[i] = strings.lower(c)
		}
		a := text_value(vm, string(buffer[:len(name)])) or_return
		js.keep(vm, a)
		b := text_value(vm, value) or_return
		js.array_push_all(vm, list, a, b) or_return
	}
	return true
}

@(private)
asks_open :: proc "contextless" (d: ^Dom) {
	intrinsics.mem_zero(&d.asks, size_of(d.asks))
	d.ask_serial = 0
}

@(private)
asks_mark :: proc "contextless" (d: ^Dom) {
	for a in d.asks {
		if a.serial != 0 {
			js.vm_mark(&d.vm, a.owner)
			if a.signal != nil {
				js.vm_mark(&d.vm, js.object_value(a.signal))
			}
		}
	}
}
