#+vet !unused-procedures
package js

import "base:intrinsics"

// -- Tables --

FEW :: 8 // our choice: up to so many entries are looked at one after the other

@(private="file")
buckets_of :: #force_inline proc "contextless" (t: ^Table) -> [^]u32 {
	return ([^]u32)(t.entries[t.capacity:])
}

// A power of two, so that a hash finds its bucket without a division.
@(private="file")
bucket_count :: #force_inline proc "contextless" (capacity: u32) -> u32 {
	return 1 << (bits_for(capacity) - 1) if capacity > FEW else 0
}

@(private="file")
bucket_of :: #force_inline proc "contextless" (t: ^Table, key: Value) -> ^u32 {
	hash := hash_mix(u64(key)) if !is_big(key) else big_hash(as_big(key))
	return &buckets_of(t)[hash & (bucket_count(t.capacity) - 1)]
}

// Keys are the same if their bits are.
@(private)
table_find :: proc "contextless" (t: ^Table, key: Value) -> ^Entry {
	if t.capacity <= FEW {
		for i in 0 ..< t.count {
			if t.entries[i].key == key {
				return &t.entries[i]
			}
		}
		return nil
	}
	for at := bucket_of(t, key)^; at != 0; {
		entry := &t.entries[at - 1]
		if entry.key == key {
			return entry
		}
		at = entry.next
	}
	return nil
}

// Of the BigInt keys that a Map or Set can have, two are the same if their digits are. The one that is in there, or this one
@(private)
table_big :: proc "contextless" (vm: ^VM, t: ^Table, key: Value) -> (known: Value, ok: bool) {
	b := as_big(key)
	burn(vm, int(b.digit_count) >> 4) or_return // for its hash, now and when the table grows
	few := t.capacity <= FEW
	for at := t.count if few else bucket_of(t, key)^; at != 0; {
		entry := &t.entries[at - 1]
		if is_big(entry.key) && big_equal(vm, as_big(entry.key), b) {
			return entry.key, true
		}
		burn(vm, 1) or_return
		at = at - 1 if few else entry.next
	}
	return key, true
}

// A key that is not in there yet. The entry is where it is until the next one is added.
@(private)
table_add :: proc "contextless" (vm: ^VM, t: ^Table, key, value: Value) -> ^Entry {
	if t.count == t.capacity && !table_grow(vm, t) {
		return nil
	}
	entry := &t.entries[t.count]
	t.count += 1
	t.live += 1
	entry^ = {key = key, value = value}
	if t.capacity > FEW {
		bucket := bucket_of(t, key)
		entry.next, bucket^ = bucket^, t.count
	}
	return entry
}

// More room, or the same again if half of the entries were deleted. Those that are left stay in their order. Once there are
// buckets it is half as much more or a third, in turn: 8, 12, 16, 24, 32. With twice as much each time, a script with many
// objects of the same kind can have half of its memory in room that none of them ever needs.
@(private="file")
table_grow :: proc "contextless" (vm: ^VM, t: ^Table) -> bool {
	capacity := t.capacity
	if t.live * 2 > t.capacity || t.capacity == 0 {
		power := u32(1) << bits_for(t.capacity) // the next one
		capacity = max(power, 4)
		if t.capacity >= FEW && t.capacity == power / 2 {
			capacity = power / 4 * 3
		}
	}
	buckets := int(bucket_count(capacity))
	units := int(capacity) * size_of(Entry) + buckets * size_of(u32)
	raw := raw_new(vm, u8, units)
	if raw == nil {
		return false
	}
	old, old_count := t.entries, t.count
	t.entries, t.capacity, t.count = ([^]Entry)(raw), capacity, 0
	for i in 0 ..< old_count {
		if old[i].key == HOLE {
			continue
		}
		entry := &t.entries[t.count]
		entry^ = old[i]
		t.count += 1
		if buckets > 0 {
			bucket := bucket_of(t, entry.key)
			entry.next, bucket^ = bucket^, t.count
		}
	}
	raw_free(vm, old)
	return true
}

@(private)
table_remove :: proc "contextless" (t: ^Table, entry: ^Entry) {
	index := u32((uintptr(entry) - uintptr(t.entries)) / size_of(Entry)) + 1
	if t.capacity > FEW {
		link := bucket_of(t, entry.key)
		for link^ != index {
			link = &t.entries[link^ - 1].next
		}
		link^ = entry.next
	}
	entry.key, entry.value = HOLE, UNDEFINED
	t.live -= 1
}

// Takes out the deleted entries where it is, for the collector, which must not allocate. What it needs no more of its
// block becomes one of its own, for the sweep that follows to find.
@(private)
table_pack :: proc "contextless" (t: ^Table) {
	count := u32(0)
	for i in 0 ..< t.count {
		if t.entries[i].key != HOLE {
			t.entries[count] = t.entries[i]
			count += 1
		}
	}
	t.count, t.live = count, count
	for t.capacity > 4 && t.live <= t.capacity / 4 {
		t.capacity /= 2
	}
	buckets := int(bucket_count(t.capacity))
	h := header_of(t.entries)
	size := u32((size_of(Header) + int(t.capacity) * size_of(Entry) + buckets * size_of(u32) + GRANULE - 1) / GRANULE)
	if size < h.size {
		rest := (^Header)(uintptr(h) + uintptr(size) * GRANULE)
		rest^ = {size = h.size - size, kind = .Free}
		h.size = size
	}
	if buckets == 0 {
		return
	}
	intrinsics.mem_zero(buckets_of(t), buckets * size_of(u32))
	for i in 0 ..< count {
		bucket := bucket_of(t, t.entries[i].key)
		t.entries[i].next, bucket^ = bucket^, i + 1
	}
}

// -- Properties --

// What an object has under a key itself
@(private)
Found :: struct {
	value: Value,
	flags: Property_Flags,
	entry: ^Entry, // nil if it is in none, such as the items of an array
}

/*
Of the things that an object can be asked here, a Proxy answers none itself: it runs a script. For all others nothing is run
by `find_own`, `find_above`, `own_keys`, `define` and `delete_key`, so what they give stays as it is until something else runs.
Whoever may have a Proxy has to look again after each of them.
*/
@(private)
find_own :: proc "contextless" (vm: ^VM, o: ^Object, key: Value) -> (found: Found, ok: bool) {
	#partial switch o.kind {
	case .Arguments:
		// Behind them are none, but those that have moved to the table.
		a := (^Arguments)(o)
		cell := argument_cell(o, key)
		if is_int(key) && u32(as_int(key)) < a.count && a.items[as_int(key)] != HOLE {
			return {cell.at^ if cell != nil else a.items[as_int(key)], PLAIN, nil}, true
		}
		if cell != nil {
			entry := table_find(&o.table, key)
			return {cell.at^, entry.flags if entry != nil else {}, entry}, entry != nil
		}
	case .Array:
		a := (^Array)(o)
		if is_int(key) {
			index := u32(as_int(key))
			if index < a.count && a.items[index] != HOLE {
				return {a.items[index], item_flags(a), nil}, true
			}
			if .Sparse not_in a.flags {
				return
			}
		} else if key == vm.names[.Length] {
			return {count_value(int(a.length)), {} if .Fixed_Length in a.flags else {.Writable}, nil}, true
		}
	case .Host:
		if (^Host)(o).class != nil {
			if found, ok = host_find(vm, o, key); ok || vm.error != .None {
				return
			}
		}
	case .Module: return module_find(vm, o, key)
	case .View:
		if index, is_number := view_key(vm, key); is_number {
			value, has := view_load(vm, (^View)(o), index)
			return {value = value, flags = view_flags((^View)(o))}, has
		}
	case .Proxy:
		return proxy_find(vm, o, key)
	case .Function:
		if .Proxy in o.flags {
			return proxy_find(vm, o, key)
		}
		if .Has_Fields not_in o.flags && (key == vm.names[.Name] || key == vm.names[.Length] || key == vm.names[.Prototype]) {
			function_fields(vm, (^Function)(o)) or_return
		}
	case .Wrapper:
		if w := (^Wrapper)(o); is_string(w.primitive) {
			s := as_string(w.primitive)
			if key == vm.names[.Length] {
				return {count_value(int(s.length)), {}, nil}, true
			}
			if is_int(key) && int(as_int(key)) < int(s.length) {
				unit := string_unit(vm, unit_at(s, int(as_int(key))))
				return {string_value(unit), {.Enumerable}, nil}, unit != nil
			}
		}
	}
	entry := table_find(&o.table, key)
	if entry == nil {
		return
	}
	if .Lazy in entry.flags {
		method_make(vm, entry) or_return
	}
	return {entry.value, entry.flags, entry}, true
}

/*
Makes the function for an entry of `methods_add`. Few scripts need more than some of the library, and each function that
nobody asks for would take 128 bytes. The flag Accessor is there as well, so whatever takes a shortcut leaves such an
entry to `find_own` and `get_from`, which come here.
*/
@(private)
method_make :: proc "contextless" (vm: ^VM, entry: ^Entry) -> bool {
	if entry.flags & {.Class, .Row, .Bytes, .Family} != {} {
		return lazy_make(vm, entry)
	}
	m := (^Method)(uintptr(entry.value))
	f := native_new(vm, entry.key, m.native, int(m.arity))
	(f != nil) or_return
	bits := transmute(u32)entry.flags
	if data := bits >> METHOD_DATA_SHIFT; data != 0 {
		f.data[0] = int_value(i32(data - 1))
	}
	entry.value = object_value(f)
	entry.flags = transmute(Property_Flags)(bits & (1 << METHOD_DATA_SHIFT - 1)) - {.Accessor, .Lazy}
	return true
}

// Most functions are never asked for their name, length and prototype, so these are only made when they are.
@(private)
function_fields :: proc "contextless" (vm: ^VM, f: ^Function) -> bool {
	if .Has_Fields in f.flags {
		return true
	}
	f.flags += {.Has_Fields}
	name := f.name if f.name != UNDEFINED else vm.names[.Empty]
	if f.prefix != .None || is_symbol(name) {
		name = function_name(vm, f) or_return
	}
	for field in ([2][2]Value{{vm.names[.Length], int_value(i32(f.arity))}, {vm.names[.Name], name}}) {
		if table_find(&f.table, field[0]) == nil {
			(entry_add(vm, f, field[0], field[1], {.Configurable}) != nil) or_return
		}
	}
	if f.is_class && f.code != nil {
		return entry_add(vm, f, vm.names[.Prototype], object_value(f.home), {}) != nil
	}
	is_generator := f.code != nil && .Generator in f.code.traits
	if (f.is_maker || is_generator) && !f.is_class && f.code != nil && table_find(&f.table, vm.names[.Prototype]) == nil {
		proto := object_new(vm, Object, .Object, vm.protos[.Object if !is_generator else .Async_Generator if .Async in f.code.traits else .Generator])
		(proto != nil) or_return
		if !is_generator {
			(entry_add(vm, proto, vm.names[.Constructor], object_value(f), HIDDEN) != nil) or_return
		}
		(entry_add(vm, f, vm.names[.Prototype], object_value(proto), {.Writable}) != nil) or_return
	}
	return true
}

// https://262.ecma-international.org/11.0/#sec-setfunctionname
@(private)
function_name :: proc "contextless" (vm: ^VM, f: ^Function) -> (name: Value, ok: bool) {
	b := builder(vm)
	put_text(&b, "" if f.prefix == .None else "get " if f.prefix == .Get else "set ")
	if is_string(f.name) {
		put_string(&b, as_string(f.name))
	} else if description := (^Symbol)(as_pointer(f.name)).description; is_string(description) {
		put_unit(&b, '[')
		put_string(&b, as_string(description))
		put_unit(&b, ']')
	}
	return builder_done(&b)
}

// Of a key that is not there yet
@(private)
entry_add :: proc "contextless" (vm: ^VM, o: ^Object, key, value: Value, flags: Property_Flags) -> ^Entry {
	entry := table_add(vm, &o.table, key, value)
	if entry != nil {
		entry.flags = flags
		if is_int(key) {
			o.flags += {.Sparse}
		}
	}
	return entry
}

// Where the properties of a value are looked up that is no object. Nil for undefined and null.
@(private)
proto_of :: proc "contextless" (vm: ^VM, v: Value) -> ^Object {
	switch {
	case is_object(v): return as_object(v)
	case is_string(v): return vm.protos[.String]
	case is_number(v): return vm.protos[.Number]
	case is_bool(v):   return vm.protos[.Boolean]
	case is_symbol(v): return vm.protos[.Symbol]
	case is_big(v):    return vm.protos[.Big_Int]
	}
	return nil
}

// For any value and a key as `key_of` and `to_key` make them
// https://262.ecma-international.org/11.0/#sec-ordinaryget
get :: proc "contextless" (vm: ^VM, from: Value, key: Value) -> (value: Value, ok: bool) {
	if is_string(from) {
		s := as_string(from)
		if key == vm.names[.Length] {
			return count_value(int(s.length)), true
		}
		if is_int(key) {
			if int(as_int(key)) >= int(s.length) {
				return UNDEFINED, true
			}
			unit := string_unit(vm, unit_at(s, int(as_int(key))))
			return string_value(unit), unit != nil
		}
	}
	o := proto_of(vm, from)
	if o == nil {
		buffer: [64]u8
		return UNDEFINED, throw_type(vm, "Cannot read properties of %s (reading '%s')", "null" if from == NULL else "undefined", key_text(key, buffer[:]))
	}
	return get_from(vm, o, key, from)
}

// The same, beginning at an object, for a getter that sees `this`
@(private)
get_from :: proc "contextless" (vm: ^VM, from: ^Object, key, this: Value) -> (value: Value, ok: bool) {
	for o := from; o != nil; {
		if o.kind == .Object || o.kind == .Error { // nothing special about them
			entry := table_find(&o.table, key)
			if entry == nil {
				vm.fuel -= 1
				if vm.fuel <= 0 && !fuel_more(vm) {
					return
				}
				o = o.proto
				continue
			}
			if .Lazy in entry.flags {
				method_make(vm, entry) or_return
			}
			if .Accessor not_in entry.flags {
				return keep(vm, entry.value), true
			}
			return accessor_get(vm, entry.value, this)
		}
		if .Proxy in o.flags {
			is_done: bool
			o, value, is_done = proxy_get(vm, o, key, this) or_return
			if is_done {
				return value, true
			}
			continue
		}
		found, has := find_own(vm, o, key)
		if has {
			if .Accessor in found.flags {
				return accessor_get(vm, found.value, this)
			}
			return keep(vm, found.value), true
		}
		if vm.error != .None {
			return
		}
		if o.kind == .View {
			if _, is_number := view_key(vm, key); is_number {
				break
			}
		}
		burn(vm, 1) or_return
		o = o.proto
	}
	return UNDEFINED, true
}

/*
`get` for a key that the object's own table does not have, as with most methods and getters: those are in its class. `hint` is
where the key was in the table that had it the last time. Whatever is special about an object is left to `get`.
*/
@(private)
get_above :: proc "contextless" (vm: ^VM, from: ^Object, key: Value, hint: ^u32) -> (value: Value, ok: bool) {
	#partial switch from.kind {
	case .Object, .Error:
	case .Host: // What is above it hides its names, or it has none.
		if class := (^Host)(from).class; class != nil && class.find != nil && (!class.names_behind || is_int(key)) {
			return get_from(vm, from, key, object_value(from))
		}
	case:
		return get_from(vm, from, key, object_value(from))
	}
	for o := from.proto; o != nil && o.kind == .Object; o = o.proto {
		burn(vm, 1) or_return
		t := &o.table
		at := hint^
		if at >= t.count || t.entries[at].key != key {
			entry := table_find(t, key)
			if entry == nil {
				continue
			}
			at = u32((uintptr(entry) - uintptr(t.entries)) / size_of(Entry))
			hint^ = at
		}
		entry := &t.entries[at]
		if .Lazy in entry.flags {
			break
		}
		if .Accessor in entry.flags {
			return accessor_get(vm, entry.value, object_value(from))
		}
		return keep(vm, entry.value), true
	}
	return get_from(vm, from, key, object_value(from))
}

@(private="file")
accessor_get :: proc "contextless" (vm: ^VM, accessor, this: Value) -> (value: Value, ok: bool) {
	getter := (^Accessor)(as_pointer(accessor)).get
	if getter == UNDEFINED {
		return UNDEFINED, true
	}
	return call(vm, getter, this)
}

get_name :: proc "contextless" (vm: ^VM, from: Value, name: Name) -> (value: Value, ok: bool) {
	return get(vm, from, vm.names[name])
}

get_index :: proc "contextless" (vm: ^VM, from: Value, #any_int index: int) -> (value: Value, ok: bool) {
	if is_array(from) {
		if a := (^Array)(as_object(from)); index < int(a.count) && a.items[index] != HOLE {
			return keep(vm, a.items[index]), true
		}
	} else if is_object(from) && as_object(from).kind == .View && !is_big_item((^View)(as_object(from)).item) {
		if item, has := view_load(vm, (^View)(as_object(from)), index); has {
			return item, true
		}
	}
	key := index_key(vm, index) or_return
	return get(vm, from, key)
}

@(private)
index_key :: proc "contextless" (vm: ^VM, index: int) -> (key: Value, ok: bool) {
	if index >= 0 && index < 1 << 31 {
		return int_value(i32(index)), true
	}
	return to_key(vm, float_value(f64(index)))
}

// What cannot be done to an object. Code in strict mode gets a TypeError for it, and other code nothing, but it can ask:
// `done` is false.
@(private)
refuse :: proc "contextless" (vm: ^VM, strict: bool, format: string, args: ..any) -> (done: bool, ok: bool) {
	return false, !strict || throw_type(vm, format, ..args)
}

/*
https://262.ecma-international.org/11.0/#sec-ordinarysetwithowndescriptor
When it cannot be done, code in strict mode gets a TypeError and other code nothing, as its PutValue says:
https://262.ecma-international.org/11.0/#sec-putvalue
*/
set :: proc "contextless" (vm: ^VM, to: Value, key, value: Value, strict := true) -> bool {
	o := proto_of(vm, to)
	if o == nil {
		buffer: [64]u8
		return throw_type(vm, "Cannot set properties of %s (setting '%s')", "null" if to == NULL else "undefined", key_text(key, buffer[:]))
	}
	_, ok := set_from(vm, o, to, key, value, strict)
	return ok
}

// The same, beginning at an object, with the one that gets the value as `this`
@(private)
set_from :: proc "contextless" (vm: ^VM, begin: ^Object, this, key, value: Value, strict: bool) -> (done: bool, ok: bool) {
	buffer: [64]u8
	from := begin
	o := as_object(this) if is_object(this) else nil
	if o == from && is_array_like(o) && is_int(key) {
		if a := (^Array)(o); u32(as_int(key)) < a.count && .Frozen not_in a.flags && a.items[as_int(key)] != HOLE {
			a.items[as_int(key)] = value
			if cell := argument_cell(o, key); cell != nil {
				cell.at^ = value
			}
			return true, true
		}
	}
	found: Found
	has: bool
	for {
		if .Proxy in from.flags {
			is_done: bool
			from, is_done, done = proxy_set(vm, from, this, key, value, strict) or_return
			if is_done {
				return done, true
			}
		}
		if from.kind == .Module { // even if there is no such name in it, and it is only above the object
			return refuse(vm, strict, "Cannot assign to read only property '%s' of object", key_text(key, buffer[:]))
		}
		if o == from && o.kind == .Host {
			taken := host_put(vm, o, key, value) or_return
			if taken {
				return true, true
			}
			if class := (^Host)(o).class; class != nil && class.is_fixed && is_int(key) && as_int(key) >= 0 {
				return refuse(vm, strict, "Cannot assign to read only property '%s' of object", key_text(key, buffer[:]))
			}
		}
		if from.kind == .View {
			if index, is_number := view_key(vm, key); is_number {
				if (^View)(from).buffer.is_immutable { // whether there is such an item or not
					return refuse(vm, strict, "Cannot assign to read only property '%s' of object", key_text(key, buffer[:]))
				}
				if o == from {
					return true, view_store(vm, (^View)(o), index, value)
				}
				if count, _ := view_count((^View)(from)); index < 0 || index >= count {
					return true, true
				}
			}
		}
		found, has = find_own(vm, from, key)
		if has {
			if found.entry == nil && o == from && o.kind == .Host { // The host has it and did not take the new value.
				found.flags -= {.Writable}
			}
			break
		}
		(vm.error == .None) or_return
		is_end: bool
		behind: ^Object
		found, has, is_end, behind = find_above(vm, from.proto, key)
		(vm.error == .None) or_return
		if is_end { // at a typed array, which can be the one that gets the value
			for from = from.proto; from.kind != .View; {
				from = from.proto
			}
			if (^View)(from).buffer.is_immutable {
				return refuse(vm, strict, "Cannot assign to read only property '%s' of object", key_text(key, buffer[:]))
			}
			if o == from {
				index, _ := view_key(vm, key)
				return true, view_store(vm, (^View)(o), index, value)
			}
			return true, true
		}
		if behind == nil {
			found.entry = nil
			break
		}
		from = behind
	}
	if has {
		if .Accessor in found.flags {
			return accessor_set(vm, found.value, this, key, value, strict)
		}
		if .Writable not_in found.flags {
			return refuse(vm, strict, "Cannot assign to read only property '%s' of object", key_text(key, buffer[:]))
		}
	}
	if o == nil {
		return refuse(vm, strict, "Cannot create property '%s' on a primitive value", key_text(key, buffer[:]))
	}
	is_proxy := .Proxy in o.flags || o.kind == .Module
	if o != from {
		found, has = find_own(vm, o, key)
		(vm.error == .None) or_return
		if has && (.Accessor in found.flags || .Writable not_in found.flags) {
			return refuse(vm, strict, "Cannot assign to read only property '%s' of object", key_text(key, buffer[:]))
		}
	}
	if is_proxy {
		if has {
			return descriptor_apply(vm, o, key, {given = {.Value}, value = value}, strict)
		}
		return define_own(vm, o, key, value, PLAIN, strict)
	}
	if has && found.entry != nil {
		found.entry.value = value
		if cell := argument_cell(o, key); cell != nil {
			cell.at^ = value
		}
		return true, true
	}
	index, is_index := u32(0), false
	if o.kind == .Array {
		a := (^Array)(o)
		if key == vm.names[.Length] {
			return array_length_set(vm, a, value, strict)
		}
		index, is_index = array_index(key)
		if is_index && index < a.count && a.items[index] != HOLE {
			a.items[index] = value
			return true, true
		}
	}
	if (o.kind == .Host || o.kind == .View) && o != from {
		return define_own(vm, o, key, value, PLAIN, strict)
	}
	if o.kind == .Arguments && is_int(key) && (.Closed not_in o.flags || o != from && has) {
		return define_own(vm, o, key, value, PLAIN, strict)
	}
	if .Closed in o.flags || is_index && .Fixed_Length in o.flags && index >= (^Array)(o).length {
		return refuse(vm, strict, "Cannot add property %s, object is not extensible", key_text(key, buffer[:]))
	}
	if is_index {
		return true, array_put(vm, (^Array)(o), int(index), value)
	}
	if o.kind == .Function {
		function_fields(vm, (^Function)(o)) or_return // they come first
	}
	return true, entry_add(vm, o, key, value, PLAIN) != nil
}

@(private)
is_array_like :: #force_inline proc "contextless" (o: ^Object) -> bool {
	return o.kind == .Array || o.kind == .Arguments
}

/*
What the objects from there up have under a key. At the end of the search are typed arrays, for keys that are numbers: what
they do not have is not there, and is not put anywhere either. A Proxy ends it too, and a module, which nothing can be put into:
it is `behind`, and has to be asked for what the caller wants to do.
*/
@(private)
find_above :: proc "contextless" (vm: ^VM, from: ^Object, key: Value) -> (found: Found, has, is_end: bool, behind: ^Object) {
	for o := from; o != nil; o = o.proto {
		if .Proxy in o.flags || o.kind == .Module {
			return {}, false, false, o
		}
		if found, has = find_own(vm, o, key); has || vm.error != .None {
			return
		}
		if o.kind == .View {
			if _, is_number := view_key(vm, key); is_number {
				return {}, false, true, nil
			}
		}
		burn(vm, 1) or_break // which has set VM.error
	}
	return
}

@(private="file")
accessor_set :: proc "contextless" (vm: ^VM, accessor, this, key, value: Value, strict: bool) -> (done: bool, ok: bool) {
	setter := (^Accessor)(as_pointer(accessor)).set
	if setter == UNDEFINED {
		buffer: [64]u8
		return refuse(vm, strict, "Cannot set property %s of object which has only a getter", key_text(key, buffer[:]))
	}
	call(vm, setter, this, value) or_return
	return true, true
}
set_name :: proc "contextless" (vm: ^VM, to: Value, name: Name, value: Value) -> bool {
	return set(vm, to, vm.names[name], value)
}

set_index :: proc "contextless" (vm: ^VM, to: Value, #any_int index: int, value: Value) -> bool {
	key := index_key(vm, index) or_return
	return set(vm, to, key, value)
}

/*
Puts a property there without a look at setters or what is above, as literals and classes do. What is there already is
replaced if it may be, where an attribute that is not given is the one of `flags`.
https://262.ecma-international.org/11.0/#sec-validateandapplypropertydescriptor
*/
define :: proc "contextless" (vm: ^VM, o: ^Object, key, value: Value, flags := PLAIN) -> bool {
	_, ok := define_own(vm, o, key, value, flags, true)
	return ok
}

@(private)
define_own :: proc "contextless" (vm: ^VM, o: ^Object, key, value: Value, flags: Property_Flags, strict: bool) -> (done: bool, ok: bool) {
	buffer: [64]u8
	if .Proxy in o.flags {
		d := Descriptor{given = {.Enumerable, .Configurable}, flags = flags & PLAIN}
		if .Accessor in flags {
			a := (^Accessor)(as_pointer(value))
			d.given += {.Get, .Set}
			d.getter, d.setter = a.get, a.set
		} else {
			d.given += {.Writable, .Value}
			d.value = value
		}
		return descriptor_apply(vm, o, key, d, strict)
	}
	if o.kind == .Host && .Accessor not_in flags {
		taken := host_put(vm, o, key, value) or_return
		if taken {
			return true, true
		}
		if class := (^Host)(o).class; class != nil && class.is_fixed && is_int(key) && as_int(key) >= 0 {
			return refuse(vm, strict, "Cannot define property: %s", key_text(key, buffer[:]))
		}
	}
	if o.kind == .View {
		// https://262.ecma-international.org/16.0/#sec-typedarray-defineownproperty
		// What an immutable one has already is no change, which `descriptor_apply` has seen.
		if index, is_number := view_key(vm, key); is_number {
			if count, _ := view_count((^View)(o)); index < 0 || index >= count || flags != PLAIN || (^View)(o).buffer.is_immutable {
				return refuse(vm, strict, "Cannot define property: %s", key_text(key, buffer[:]))
			}
			return true, view_store(vm, (^View)(o), index, value)
		}
	}
	if o.kind == .Arguments && is_int(key) {
		arguments_spill(vm, (^Arguments)(o)) or_return
	}
	found, has := find_own(vm, o, key)
	(vm.error == .None) or_return
	is_list := o.kind == .Array
	index, is_index := array_index(key)
	is_index &&= is_list
	if has {
		same := value == found.value && flags == found.flags
		if o.kind == .Module && .Accessor not_in flags {
			same = same_value(vm, value, found.value) && flags == found.flags
		}
		only_value := .Writable in found.flags && .Accessor not_in flags && flags - {.Writable} == found.flags - {.Writable}
		if .Configurable not_in found.flags && !same && !only_value {
			return refuse(vm, strict, "Cannot redefine property: %s", key_text(key, buffer[:]))
		}
		switch {
		case found.entry != nil:
			found.entry.value, found.entry.flags = value, flags
			// https://262.ecma-international.org/11.0/#sec-arguments-exotic-objects-defineownproperty-p-desc
			if cell := argument_cell(o, key); cell != nil {
				if .Accessor not_in flags {
					cell.at^ = value
				}
				if .Writable not_in flags {
					argument_untie(o, key)
				}
			}
		case is_index && flags == found.flags:
			(^Array)(o).items[index] = value
		case is_index: // The table has what is not as the others.
			(entry_add(vm, o, key, value, flags) != nil) or_return
			(^Array)(o).items[index] = HOLE
			o.flags += {.Sparse}
		case is_list:
			done, ok = array_length_set(vm, (^Array)(o), value, strict)
			if .Writable not_in flags && vm.error <= .Thrown {
				o.flags += {.Fixed_Length} // even if an item that cannot be deleted was in the way
			}
			return
		case: // a character of a String or its length, or what a host has
			if !same {
				return refuse(vm, strict, "Cannot redefine property: %s", key_text(key, buffer[:]))
			}
		}
		return true, true
	}
	if .Closed in o.flags || is_index && .Fixed_Length in o.flags && index >= (^Array)(o).length {
		return refuse(vm, strict, "Cannot define property %s, object is not extensible", key_text(key, buffer[:]))
	}
	if is_index && flags == PLAIN {
		return true, array_put(vm, (^Array)(o), int(index), value)
	}
	if o.kind == .Function {
		function_fields(vm, (^Function)(o)) or_return
	}
	(entry_add(vm, o, key, value, flags) != nil) or_return
	if is_index {
		o.flags += {.Sparse}
		(^Array)(o).length = max((^Array)(o).length, index + 1)
	}
	return true, true
}

// Puts a getter or setter there, or both. One that is there already, and is not given, stays.
define_accessor :: proc "contextless" (vm: ^VM, o: ^Object, key: Value, getter, setter: Value, flags := HIDDEN) -> bool {
	if .Proxy in o.flags {
		d := Descriptor{given = {.Enumerable, .Configurable}, flags = flags & PLAIN, getter = getter, setter = setter}
		d.given += {.Get} if getter != UNDEFINED else {}
		d.given += {.Set} if setter != UNDEFINED else {}
		_, ok := descriptor_apply(vm, o, key, d, true)
		return ok
	}
	accessor := (^Accessor)(block_new(vm, .Accessor, size_of(Accessor)))
	if accessor == nil {
		return false
	}
	accessor.get, accessor.set = getter, setter
	if found, has := find_own(vm, o, key); has && .Accessor in found.flags {
		old := (^Accessor)(as_pointer(found.value))
		accessor.get = old.get if getter == UNDEFINED else getter
		accessor.set = old.set if setter == UNDEFINED else setter
	}
	return define(vm, o, key, pointer_value(.Internal, accessor), flags - {.Writable} + {.Accessor})
}

// https://262.ecma-international.org/11.0/#sec-ordinarydelete
delete_key :: proc "contextless" (vm: ^VM, from: ^Object, key: Value, strict: bool) -> (deleted: bool, ok: bool) {
	o := from
	if .Proxy in o.flags {
		is_done: bool
		o, is_done, deleted = proxy_delete(vm, o, key, strict) or_return
		if is_done {
			return deleted, true
		}
	}
	taken: bool
	taken, deleted = host_remove(vm, o, key) or_return
	if deleted {
		return true, true
	}
	found: Found
	has: bool
	if o.kind == .Module { // not what is in it, which may be nothing yet
		module_touch(vm, o, key) or_return
		has = table_find(&o.table, key) != nil
	} else if found, has = find_own(vm, o, key); vm.error != .None {
		return
	}
	if !has {
		return true, true
	}
	if taken || .Configurable not_in found.flags || found.entry == nil && !is_array_like(o) {
		buffer: [64]u8
		return false, !strict || throw_type(vm, "Cannot delete property '%s' of object", key_text(key, buffer[:]))
	}
	argument_untie(o, key)
	if found.entry != nil {
		table_remove(&o.table, found.entry)
	} else {
		(^Array)(o).items[as_int(key)] = HOLE
	}
	return true, true
}

// False, with an error in the VM, if a host, a Proxy or a deferred module cannot say.
has_key :: proc "contextless" (vm: ^VM, from: ^Object, key: Value) -> bool {
	for o := from; o != nil; o = o.proto {
		if .Proxy in o.flags {
			is_done, has, ok: bool
			o, is_done, has, ok = proxy_has(vm, o, key)
			if !ok || is_done {
				return has
			}
		}
		if o.kind == .Module {
			return module_touch(vm, o, key) && table_find(&o.table, key) != nil // It has nothing above.
		}
		if _, has := find_own(vm, o, key); has || vm.error != .None {
			return has
		}
		if o.kind == .View {
			if _, is_number := view_key(vm, key); is_number {
				return false
			}
		}
		if !burn(vm, 1) { // which has set VM.error
			break
		}
	}
	return false
}

@(private)
Own :: enum u8 {
	Strings, // that are enumerable
	All_Strings,
	Everything, // that is enumerable, symbols too. A Proxy also gives the others: whoever wants these looks at each of them
	Symbols,
	All,
}

// The keys of the object itself, whole numbers first and in order. Whole numbers are strings unless
// `as_keys`.
// https://262.ecma-international.org/11.0/#sec-ordinaryownpropertykeys
own_keys :: proc "contextless" (vm: ^VM, o: ^Object, what: Own, as_keys := false) -> (list: ^Array, ok: bool) {
	if .Proxy in o.flags {
		return proxy_keys(vm, o, what, as_keys)
	}
	if o.kind == .Module {
		return module_keys(vm, o, what, as_keys)
	}
	is_all := what == .All_Strings || what == .All
	list = array_new(vm)
	(list != nil) or_return
	if o.kind == .Function && what != .Strings {
		function_fields(vm, (^Function)(o)) or_return
	}
	mark := vm.temps_count
	if what != .Symbols {
		theirs := host_keys(vm, o, is_all) or_return
		mark = vm.temps_count
		if theirs != nil {
			for v in theirs.items[:theirs.count] {
				if is_int(v) {
					array_push(vm, list, v) or_return
				}
			}
		}
		items := 0
		if is_array_like(o) {
			items = int((^Array)(o).count)
		} else if o.kind == .Wrapper && is_string((^Wrapper)(o).primitive) {
			items = int(as_string((^Wrapper)(o).primitive).length)
		} else if o.kind == .View {
			items, _ = view_count((^View)(o))
		}
		for i in 0 ..< items {
			if is_array_like(o) && (^Array)(o).items[i] == HOLE {
				continue
			}
			array_push(vm, list, int_value(i32(i))) or_return
		}
		burn(vm, int(o.table.count) >> 2) or_return // They can all be deleted.
		numbers := 0 if .Sparse in o.flags else list.count
		for i in 0 ..< o.table.count {
			entry := &o.table.entries[i]
			if _, is_index := array_index(entry.key); is_index && (is_all || .Enumerable in entry.flags) {
				array_push(vm, list, entry.key) or_return
			}
		}
		numbers_sort(list.items[numbers:list.count])
		burn(vm, int(list.count - numbers) >> 1) or_return
		if !as_keys {
			for i in 0 ..< list.count {
				if is_int(list.items[i]) {
					list.items[i] = number_string(vm, list.items[i]) or_return
				}
				vm.temps_count = mark
			}
		}
		if theirs != nil {
			for i in 0 ..< theirs.count {
				if v := theirs.items[i]; is_string(v) {
					vm.temps_count = mark
					key := to_key(vm, v) or_return // an atom, as all others
					if is_string(key) && table_find(&o.table, key) == nil && !host_hides(vm, o, key) {
						array_push(vm, list, key) or_return
					}
					(vm.error == .None) or_return
				}
			}
		}
		if is_all && (o.kind == .Array || o.kind == .Wrapper) {
			if _, has := find_own(vm, o, vm.names[.Length]); has {
				array_push(vm, list, vm.names[.Length]) or_return
			}
		}
		for i in 0 ..< o.table.count {
			entry := &o.table.entries[i]
			if _, is_index := array_index(entry.key); is_string(entry.key) && !is_index && (is_all || .Enumerable in entry.flags) {
				array_push(vm, list, entry.key) or_return
			}
		}
	}
	if what == .Symbols || what == .Everything || what == .All {
		for i in 0 ..< o.table.count {
			if entry := &o.table.entries[i]; is_symbol(entry.key) && !is_private(entry.key) && (what != .Everything || .Enumerable in entry.flags) {
				array_push(vm, list, entry.key) or_return
			}
		}
	}
	vm.fuel -= i64(list.count)
	return list, true
}

// Heapsort: NIST DADS. Few objects have many keys that are indices, which are strings from 1 << 31 on.
@(private="file")
numbers_sort :: proc "contextless" (keys: []Value) {
	index :: proc "contextless" (key: Value) -> u32 {
		i, _ := array_index(key)
		return i
	}
	sink :: proc "contextless" (keys: []Value, from: int) {
		at := from
		for {
			child := at * 2 + 1
			if child >= len(keys) {
				return
			}
			if child + 1 < len(keys) && index(keys[child]) < index(keys[child + 1]) {
				child += 1
			}
			if index(keys[at]) >= index(keys[child]) {
				return
			}
			keys[at], keys[child] = keys[child], keys[at]
			at = child
		}
	}
	for i := len(keys) / 2 - 1; i >= 0; i -= 1 {
		sink(keys, i)
	}
	for end := len(keys) - 1; end > 0; end -= 1 {
		keys[0], keys[end] = keys[end], keys[0]
		sink(keys[:end], 0)
	}
}

// Of the properties that `Object.assign` and `{...o}` take over
// https://262.ecma-international.org/11.0/#sec-copydataproperties
@(private)
copy_properties :: proc "contextless" (vm: ^VM, into: ^Object, from: Value, except: ^Array, by_set: bool) -> bool {
	if is_nullish(from) {
		return true
	}
	source := to_object(vm, from) or_return
	keys := own_keys(vm, source, .Everything, true) or_return
	mark := vm.temps_count
	next: for i in 0 ..< keys.count {
		vm.temps_count = mark
		key := keys.items[i]
		if except != nil {
			for j in 0 ..< except.count {
				if except.items[j] == key {
					continue next
				}
			}
		}
		found, has := find_own(vm, source, key) // a getter before may have taken it away
		if !has || .Enumerable not_in found.flags {
			(vm.error == .None) or_return
			continue
		}
		value := get(vm, object_value(source), key) or_return
		if by_set {
			set(vm, object_value(into), key, value) or_return
		} else {
			define(vm, into, key, value) or_return
		}
	}
	return burn(vm, int(keys.count))
}

// False if the chain would be a circle, or the object is not extensible.
// https://262.ecma-international.org/11.0/#sec-ordinarysetprototypeof
set_proto :: proc "contextless" (vm: ^VM, o, proto: ^Object) -> bool {
	_, ok := proto_set_own(vm, o, proto, true)
	return ok
}

@(private)
proto_set_own :: proc "contextless" (vm: ^VM, from, proto: ^Object, strict: bool) -> (done: bool, ok: bool) {
	o := from
	if .Proxy in o.flags {
		is_done: bool
		o, is_done, done = proxy_proto_set(vm, o, proto, strict) or_return
		if is_done {
			return done, true
		}
	}
	if o.proto == proto {
		return true, true
	}
	if o == vm.protos[.Object] { // https://262.ecma-international.org/11.0/#sec-immutable-prototype-exotic-objects
		return refuse(vm, strict, "Cannot set the prototype of Object.prototype")
	}
	if .Closed in o.flags {
		return refuse(vm, strict, "Cannot set the prototype of an object that is not extensible")
	}
	// Behind a Proxy nobody looks, so there can be a circle through one. All that goes up from an object pays for each step.
	for p := proto; p != nil; p = p.proto {
		if p == o {
			return refuse(vm, strict, "Cyclic __proto__ value")
		}
		burn(vm, 1) or_return
	}
	o.proto = proto
	return true, true
}

// https://262.ecma-international.org/11.0/#sec-ordinarygetprototypeof
@(private)
proto_own :: proc "contextless" (vm: ^VM, o: ^Object) -> (proto: ^Object, ok: bool) {
	if .Proxy in o.flags {
		proto = proxy_proto(vm, o) or_return
	} else {
		proto = o.proto
	}
	if proto != nil {
		keep_block(vm, proto)
	}
	return proto, true
}

// https://262.ecma-international.org/11.0/#sec-ordinaryisextensible
@(private)
is_extensible :: proc "contextless" (vm: ^VM, o: ^Object) -> (is: bool, ok: bool) {
	if .Proxy in o.flags {
		return proxy_is_extensible(vm, o)
	}
	return .Closed not_in o.flags, true
}

// https://262.ecma-international.org/11.0/#sec-ordinarypreventextensions
@(private)
extensions_prevent :: proc "contextless" (vm: ^VM, from: ^Object, strict: bool) -> (done: bool, ok: bool) {
	o := from
	if .Proxy in o.flags {
		is_done: bool
		o, is_done, done = proxy_close(vm, o, strict) or_return
		if is_done {
			return done, true
		}
	}
	if host_changes(o) || view_changes(o) {
		return refuse(vm, strict, "Cannot prevent extensions of this object")
	}
	o.flags += {.Closed}
	return true, true
}

// For a message: a name, or what a symbol says about itself
@(private)
key_text :: proc "contextless" (key: Value, buffer: []u8) -> string {
	switch {
	case is_int(key):    return integer_text(buffer, i64(as_int(key)))
	case is_string(key): return string_text(as_string(key), buffer)
	case is_symbol(key):
		if s := (^Symbol)(as_pointer(key)); is_string(s.description) {
			return string_text(as_string(s.description), buffer)
		}
		return "Symbol()"
	}
	return ""
}

// -- Arrays --

ITEMS_MOST  :: 1 << 26 // our choice: one next to the other
FAR         :: 1 << 16 // our choice: an item so far behind the last one is an entry of the table, not to waste memory
LENGTH_MOST :: 1 << 32 - 1 // https://262.ecma-international.org/11.0/#sec-array-exotic-objects

/*
The items of an array are plain values next to each other. One that is not as the others, because it has a getter or other
attributes, or is far behind them, is an entry of the table under its index. `Sparse` says that there are such, and there is a
hole at its place, so whatever takes a shortcut to `items` finds nothing there and asks `find_own`.
*/
@(private)
item_flags :: #force_inline proc "contextless" (a: ^Array) -> Property_Flags {
	if .Sealed not_in a.flags {
		return PLAIN
	}
	return {.Enumerable} if .Frozen in a.flags else {.Writable, .Enumerable}
}

// Whole numbers above those that are keys as they are, are strings and still count.
// https://262.ecma-international.org/11.0/#array-index
@(private)
array_index :: proc "contextless" (key: Value) -> (index: u32, ok: bool) {
	if is_int(key) {
		return u32(as_int(key)), true
	}
	if !is_string(key) || as_string(key).length != 10 || .Wide in as_string(key).flags {
		return
	}
	number := 0
	for i in 0 ..< 10 {
		digit := narrow(as_string(key))[i]
		if digit < '0' || digit > '9' || i == 0 && digit == '0' {
			return
		}
		number = number * 10 + int(digit - '0')
	}
	return u32(number), number < LENGTH_MOST
}

array_new :: proc "contextless" (vm: ^VM, room := 0) -> ^Array {
	a := object_new(vm, Array, .Array, vm.protos[.Array])
	if a != nil && room > 0 && !array_room(vm, a, room) {
		return nil
	}
	return a
}

@(private)
array_room :: proc "contextless" (vm: ^VM, a: ^Array, count: int) -> bool {
	if count <= int(a.capacity) {
		return true
	}
	if count > ITEMS_MOST {
		return throw_range(vm, "Invalid array length")
	}
	capacity := max(count, int(a.count) + int(a.count) / 2, 4)
	items := raw_new(vm, Value, capacity)
	(items != nil) or_return
	copy(items[:a.count], a.items[:a.count])
	raw_free(vm, a.items)
	a.items, a.capacity = items, u32(capacity)
	return true
}

// All of them or, if the memory is full, none: for lists whose items belong together.
array_push_all :: proc "contextless" (vm: ^VM, a: ^Array, values: ..Value) -> bool {
	array_room(vm, a, int(a.length) + len(values)) or_return
	for v in values {
		array_push(vm, a, v) or_return
	}
	return true
}

array_push :: proc "contextless" (vm: ^VM, a: ^Array, value: Value) -> bool {
	if a.length == a.count && a.count < a.capacity {
		a.items[a.count] = value
		a.count += 1
		a.length += 1
		return true
	}
	return array_put(vm, a, int(a.length), value)
}

// Of an index that has nothing yet. Whatever is between the last item and this one stays empty.
@(private)
array_put :: proc "contextless" (vm: ^VM, a: ^Array, index: int, value: Value) -> bool {
	if index >= int(a.count) + FAR {
		if index >= LENGTH_MOST {
			return throw_range(vm, "Invalid array length")
		}
		key := index_key(vm, index) or_return
		(entry_add(vm, a, key, value, PLAIN) != nil) or_return
		a.flags += {.Sparse}
		a.length = max(a.length, u32(index) + 1)
		return true
	}
	array_room(vm, a, index + 1) or_return
	for int(a.count) < index {
		a.items[a.count] = HOLE
		a.count += 1
	}
	a.items[index] = value
	a.count = max(a.count, u32(index) + 1)
	a.length = max(a.length, a.count)
	return true
}

// Converts it twice, as the specification has it.
@(private)
to_array_length :: proc "contextless" (vm: ^VM, v: Value) -> (length: u32, ok: bool) {
	length = u32(to_int32(vm, v) or_return)
	number := to_number(vm, v) or_return
	return length, f64(length) == number || throw_range(vm, "Invalid array length")
}

// https://262.ecma-international.org/11.0/#sec-arraysetlength
@(private)
array_length_set :: proc "contextless" (vm: ^VM, a: ^Array, value: Value, strict: bool) -> (done: bool, ok: bool) {
	length := to_array_length(vm, value) or_return

	if length != a.length && .Fixed_Length in a.flags { // looked at again: the conversion may have run anything
		return refuse(vm, strict, "Cannot assign to read only property 'length' of object")
	}
	least := length // behind the last item that has to stay
	if length < a.length && .Sparse in a.flags {
		for entry in a.table.entries[:a.table.count] {
			if index, is_index := array_index(entry.key); is_index && index >= least && .Configurable not_in entry.flags {
				least = index + 1
			}
		}
		for i in 0 ..< a.table.count {
			entry := &a.table.entries[i]
			if index, is_index := array_index(entry.key); is_index && index >= least {
				table_remove(&a.table, entry)
			}
		}
		burn(vm, int(a.table.count) >> 2) or_return
	}
	if .Sealed in a.flags {
		for i := a.count; i > least; i -= 1 {
			if a.items[i - 1] != HOLE {
				least = i
			}
		}
	}
	a.length = least
	a.count = min(a.count, least)
	if least != length {
		return refuse(vm, strict, "Cannot delete property '%d' of object", least - 1)
	}
	return true, true
}
array_of :: proc "contextless" (vm: ^VM, values: ..Value) -> ^Array {
	a := array_new(vm, len(values))
	if a != nil {
		copy(a.items[:len(values)], values)
		a.count, a.length = u32(len(values)), u32(len(values))
	}
	return a
}

// Takes items out, and puts others in their place, which are holes at first. The caller knows that they are there: if they
// are not, nothing is moved.
@(private)
array_shift :: proc "contextless" (vm: ^VM, a: ^Array, from, remove, insert: int) -> bool {
	count := int(a.count)
	if from < 0 || remove < 0 || from + remove > count {
		return throw_range(vm, "Invalid array length")
	}
	array_room(vm, a, count - remove + insert) or_return
	intrinsics.mem_copy(&a.items[from + insert], &a.items[from + remove], (count - from - remove) * size_of(Value))
	for i in 0 ..< insert {
		a.items[from + i] = HOLE
	}
	a.count = u32(count - remove + insert)
	a.length = a.count
	vm.fuel -= i64((count - from) >> 5)
	return true
}