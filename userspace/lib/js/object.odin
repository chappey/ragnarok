#+vet !unused-procedures
package js

import "base:intrinsics"

// -- Tables --

FEW :: 8 // our choice: up to so many entries are looked at one after the other

@(private="file")
buckets_of :: #force_inline proc "contextless" (t: ^Table) -> [^]u32 {
	return ([^]u32)(t.entries[t.capacity:])
}

@(private="file")
bucket_of :: #force_inline proc "contextless" (t: ^Table, key: Value) -> ^u32 {
	return &buckets_of(t)[hash_mix(u64(key)) & (t.capacity - 1)]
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

// Twice the room, or the same again if half of the entries were deleted. Those that are left stay in their order.
@(private="file")
table_grow :: proc "contextless" (vm: ^VM, t: ^Table) -> bool {
	capacity := max(t.capacity, 2)
	if t.live * 2 > t.capacity || t.capacity == 0 {
		capacity = max(t.capacity * 2, 4)
	}
	buckets := int(capacity) if capacity > FEW else 0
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
	buckets := int(t.capacity) if t.capacity > FEW else 0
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
				return {a.items[index], {.Enumerable} if .Frozen in a.flags else PLAIN, nil}, true
			}
			return
		}
		if key == vm.names[.Length] {
			return {count_value(int(a.length)), {} if .Frozen in a.flags else {.Writable}, nil}, true
		}
	case .Function:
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
	fields := [2][2]Value{{vm.names[.Length], int_value(i32(f.arity))}, {vm.names[.Name], f.name if f.name != UNDEFINED else vm.names[.Empty]}}
	for field in fields {
		if table_find(&f.table, field[0]) == nil {
			(entry_add(vm, f, field[0], field[1], {.Configurable}) != nil) or_return
		}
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

// Of a key that is not there yet
@(private)
entry_add :: proc "contextless" (vm: ^VM, o: ^Object, key, value: Value, flags: Property_Flags) -> ^Entry {
	entry := table_add(vm, &o.table, key, value)
	if entry != nil {
		entry.flags = flags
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
	for o := from; o != nil; o = o.proto {
		if o.kind == .Object || o.kind == .Error { // nothing special about them
			entry := table_find(&o.table, key)
			if entry == nil {
				vm.fuel -= 1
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
		vm.fuel -= 1
	}
	return UNDEFINED, true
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

/*
https://262.ecma-international.org/11.0/#sec-ordinarysetwithowndescriptor
When it cannot be done, code in strict mode gets a TypeError and other code nothing, as its PutValue says:
https://262.ecma-international.org/11.0/#sec-putvalue
*/
set :: proc "contextless" (vm: ^VM, to: Value, key, value: Value, strict := true) -> bool {
	buffer: [64]u8
	if !is_object(to) {
		proto := proto_of(vm, to)
		if proto == nil {
			return throw_type(vm, "Cannot set properties of %s (setting '%s')", "null" if to == NULL else "undefined", key_text(key, buffer[:]))
		}
		if entry := entry_above(vm, proto, key); entry != nil && .Accessor in entry.flags {
			return accessor_set(vm, entry.value, to, key, value, strict)
		}
		(vm.error == .None) or_return
		return !strict || throw_type(vm, "Cannot create property '%s' on a primitive value", key_text(key, buffer[:]))
	}
	return set_from(vm, as_object(to), to, key, value, strict)
}

@(private)
set_from :: proc "contextless" (vm: ^VM, from: ^Object, this, key, value: Value, strict: bool) -> bool {
	buffer: [64]u8
	if !is_object(this) {
		return !strict || throw_type(vm, "Cannot create property '%s' on a primitive value", key_text(key, buffer[:]))
	}
	o := as_object(this)
	if o == from && is_array_like(o) && is_int(key) {
		if a := (^Array)(o); u32(as_int(key)) < a.count && .Frozen not_in a.flags && a.items[as_int(key)] != HOLE {
			a.items[as_int(key)] = value
			if cell := argument_cell(o, key); cell != nil {
				cell.at^ = value
			}
			return true
		}
	}
	found, has := find_own(vm, from, key)
	if !has {
		if vm.error != .None {
			return false
		}
		if entry := entry_above(vm, from.proto, key); entry != nil {
			found, has = {entry.value, entry.flags, nil}, true
		}
		(vm.error == .None) or_return
	}
	if has {
		if .Accessor in found.flags {
			return accessor_set(vm, found.value, this, key, value, strict)
		}
		if .Writable not_in found.flags {
			return !strict || throw_type(vm, "Cannot assign to read only property '%s' of object", key_text(key, buffer[:]))
		}
		if o != from {
			found, has = find_own(vm, o, key)
		}
		if has && found.entry != nil {
			found.entry.value = value
			if cell := argument_cell(o, key); cell != nil {
				cell.at^ = value
			}
			return true
		}
	}
	if o.kind == .Array && (is_int(key) || key == vm.names[.Length]) {
		return array_set(vm, (^Array)(o), key, value, strict)
	}
	if o.kind == .Arguments && is_int(key) {
		return define(vm, o, key, value)
	}
	if .Closed in o.flags {
		return !strict || throw_type(vm, "Cannot add property %s, object is not extensible", key_text(key, buffer[:]))
	}
	return entry_add(vm, o, key, value, PLAIN) != nil
}

@(private)
is_array_like :: #force_inline proc "contextless" (o: ^Object) -> bool {
	return o.kind == .Array || o.kind == .Arguments
}

// The entry for a key in the objects from there up. Items of arrays, which are always plain, do not matter.
@(private="file")
entry_above :: proc "contextless" (vm: ^VM, from: ^Object, key: Value) -> ^Entry {
	for o := from; o != nil; o = o.proto {
		if entry := table_find(&o.table, key); entry != nil {
			if .Lazy in entry.flags && !method_make(vm, entry) {
				return nil
			}
			return entry
		}
		vm.fuel -= 1
	}
	return nil
}

@(private="file")
accessor_set :: proc "contextless" (vm: ^VM, accessor, this, key, value: Value, strict: bool) -> bool {
	setter := (^Accessor)(as_pointer(accessor)).set
	if setter == UNDEFINED {
		buffer: [64]u8
		return !strict || throw_type(vm, "Cannot set property %s of object which has only a getter", key_text(key, buffer[:]))
	}
	_, ok := call(vm, setter, this, value)
	return ok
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
	buffer: [64]u8
	if o.kind == .Arguments && is_int(key) {
		arguments_spill(vm, (^Arguments)(o)) or_return
	}
	if o.kind == .Array && (is_int(key) || key == vm.names[.Length]) {
		if .Accessor in flags {
			return throw_type(vm, "Cannot define an accessor for the array item %s", key_text(key, buffer[:]))
		}
		return array_set(vm, (^Array)(o), key, value, true)
	}
	found, has := find_own(vm, o, key)
	if vm.error != .None {
		return false
	}
	if has {
		same := value == found.value && flags == found.flags
		only_value := .Writable in found.flags && .Accessor not_in flags && flags - {.Writable} == found.flags - {.Writable}
		if found.entry == nil || .Configurable not_in found.flags && !same && !only_value {
			return throw_type(vm, "Cannot redefine property: %s", key_text(key, buffer[:]))
		}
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
		return true
	}
	if .Closed in o.flags {
		return throw_type(vm, "Cannot define property %s, object is not extensible", key_text(key, buffer[:]))
	}
	return entry_add(vm, o, key, value, flags) != nil
}

// Puts a getter or setter there, or both. One that is there already, and is not given, stays.
define_accessor :: proc "contextless" (vm: ^VM, o: ^Object, key: Value, getter, setter: Value, flags := HIDDEN) -> bool {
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
delete_key :: proc "contextless" (vm: ^VM, o: ^Object, key: Value, strict: bool) -> (deleted: bool, ok: bool) {
	found, has := find_own(vm, o, key)
	if vm.error != .None {
		return
	}
	if !has {
		return true, true
	}
	if .Configurable not_in found.flags {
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

has_key :: proc "contextless" (vm: ^VM, from: ^Object, key: Value) -> bool {
	for o := from; o != nil; o = o.proto {
		if _, has := find_own(vm, o, key); has {
			return true
		}
		vm.fuel -= 1
	}
	return false
}

@(private)
Own :: enum u8 {
	Strings, // that are enumerable
	All_Strings,
	Everything, // that is enumerable, symbols too
	Symbols,
}

// The keys of the object itself, whole numbers first and in order. Whole numbers are strings unless
// `as_keys`.
// https://262.ecma-international.org/11.0/#sec-ordinaryownpropertykeys
@(private)
own_keys :: proc "contextless" (vm: ^VM, o: ^Object, what: Own, as_keys := false) -> (list: ^Array, ok: bool) {
	list = array_new(vm)
	(list != nil) or_return
	if o.kind == .Function && what != .Strings {
		function_fields(vm, (^Function)(o)) or_return
	}
	mark := vm.temps_count
	if what != .Symbols {
		items := 0
		if is_array_like(o) {
			items = int((^Array)(o).count)
		} else if o.kind == .Wrapper && is_string((^Wrapper)(o).primitive) {
			items = int(as_string((^Wrapper)(o).primitive).length)
		}
		for i in 0 ..< items {
			if is_array_like(o) && (^Array)(o).items[i] == HOLE {
				continue
			}
			array_push(vm, list, int_value(i32(i))) or_return
		}
		numbers := list.count
		for i in 0 ..< o.table.count {
			if entry := &o.table.entries[i]; is_int(entry.key) && (what == .All_Strings || .Enumerable in entry.flags) {
				array_push(vm, list, entry.key) or_return
			}
		}
		numbers_sort(list.items[numbers:list.count])
		if !as_keys {
			for i in 0 ..< list.count {
				list.items[i] = number_string(vm, list.items[i]) or_return
				vm.temps_count = mark
			}
		}
		if what == .All_Strings && (o.kind == .Array || o.kind == .Wrapper) {
			if _, has := find_own(vm, o, vm.names[.Length]); has {
				array_push(vm, list, vm.names[.Length]) or_return
			}
		}
		for i in 0 ..< o.table.count {
			if entry := &o.table.entries[i]; is_string(entry.key) && (what == .All_Strings || .Enumerable in entry.flags) {
				array_push(vm, list, entry.key) or_return
			}
		}
	}
	if what == .Symbols || what == .Everything {
		for i in 0 ..< o.table.count {
			if entry := &o.table.entries[i]; is_symbol(entry.key) && !is_private(entry.key) && (what == .Symbols || .Enumerable in entry.flags) {
				array_push(vm, list, entry.key) or_return
			}
		}
	}
	vm.fuel -= i64(list.count)
	return list, true
}

// Heapsort: NIST DADS. Few objects have many keys that are numbers.
@(private="file")
numbers_sort :: proc "contextless" (keys: []Value) {
	sink :: proc "contextless" (keys: []Value, from: int) {
		at := from
		for {
			child := at * 2 + 1
			if child >= len(keys) {
				return
			}
			if child + 1 < len(keys) && as_int(keys[child]) < as_int(keys[child + 1]) {
				child += 1
			}
			if as_int(keys[at]) >= as_int(keys[child]) {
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
@(private)
set_proto :: proc "contextless" (vm: ^VM, o, proto: ^Object) -> bool {
	if o.proto == proto {
		return true
	}
	if .Closed in o.flags {
		return throw_type(vm, "Cannot set the prototype of an object that is not extensible")
	}
	for p := proto; p != nil; p = p.proto {
		if p == o {
			return throw_type(vm, "Cyclic __proto__ value")
		}
		vm.fuel -= 1
	}
	o.proto = proto
	return true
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

ITEMS_MOST :: 1 << 26 // our choice: also a length without that many items cannot be used up by one line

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
@(private)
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

// Whatever is between the last item and this one stays empty.
@(private)
array_put :: proc "contextless" (vm: ^VM, a: ^Array, index: int, value: Value) -> bool {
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

// Of a key that is an index or the length
// https://262.ecma-international.org/11.0/#sec-array-exotic-objects-defineownproperty-p-desc
@(private="file")
array_set :: proc "contextless" (vm: ^VM, a: ^Array, key, value: Value, strict: bool) -> bool {
	if .Frozen in a.flags || .Closed in a.flags && is_int(key) && (u32(as_int(key)) >= a.count || a.items[as_int(key)] == HOLE) {
		buffer: [64]u8
		return !strict || throw_type(vm, "Cannot assign to '%s' of an array that is not extensible", key_text(key, buffer[:]))
	}
	if is_int(key) {
		return array_put(vm, a, int(as_int(key)), value)
	}
	number := to_number(vm, value) or_return
	if number < 0 || number > ITEMS_MOST || f64(u32(number)) != number {
		return throw_range(vm, "Invalid array length")
	}
	a.length = u32(number)
	a.count = min(a.count, a.length)
	return true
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