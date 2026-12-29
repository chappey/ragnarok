package js

import "base:intrinsics"

/*
A value as bytes, for another VM or for a file, with all that `clone` can copy but a SharedArrayBuffer. It is always a copy that
is packed, so no script runs meanwhile. After the serialization of https://html.spec.whatwg.org/multipage/structured-data.html

	u32 number of objects, the value, and then each object: u32 bytes of it, u8 kind, and what it has

Objects are numbered in the order in which they are found, and a value that is one only has the number. So nothing here
goes as deep as the value does. Numbers are little endian. `unpack` takes no byte for granted, as a file can be damaged.
*/

@(private="file")
Pack_Tag :: enum u8 {Undefined, Null, False, True, Number, Text, Wide_Text, Big_Int, Negative_Big_Int, Object, Hole}

@(private="file")
Pack_Kind :: enum u8 {Object, Array, Map, Set, Date, Wrapper, Regexp, Error, Buffer, View, Data_View}

// In place of how long a buffer can become, which is never as much
@(private="file") MOST_FIXED     :: max(u32)
@(private="file") MOST_IMMUTABLE :: max(u32) - 1

@(private="file", rodata)
PACK_KINDS := #partial [Kind]Pack_Kind {
	.Object = .Object, .Array = .Array, .Map = .Map, .Set = .Set, .Date = .Date, .Wrapper = .Wrapper, .Regexp = .Regexp, .Error = .Error,
	.Buffer = .Buffer, .View = .View, .Data_View = .Data_View,
}

@(private="file", rodata)
ERROR_PROTOS := [?]Proto{.Error, .Type_Error, .Range_Error, .Reference_Error, .Syntax_Error, .Uri_Error, .Eval_Error}

@(private="file")
Packer :: struct {
	vm:    ^VM,
	into:  []u8,
	count: int, // of what there is to write, also if `into` is too small for it
	seen:  ^Object, // its table has the number of each object
	order: ^Array, // the objects by their numbers
}

// How many bytes it takes. They are only all in `into` if there are no more than that, so nil asks for the size.
pack :: proc "contextless" (vm: ^VM, v: Value, into: []u8) -> (count: int, ok: bool) {
	p := Packer{vm = vm, into = into}
	copied := keep(vm, clone(vm, v) or_return)
	p.seen = plain_new(vm)
	(p.seen != nil) or_return
	keep(vm, object_value(p.seen))
	p.order = array_new(vm)
	(p.order != nil) or_return
	keep(vm, object_value(p.order))
	put(&p, u32(0))
	value_pack(&p, copied) or_return
	for i := 0; i < int(p.order.count); i += 1 {
		at := p.count
		put(&p, u32(0))
		object_pack(&p, as_object(p.order.items[i])) or_return
		put_at(&p, at, u32(p.count - at - 4))
	}
	put_at(&p, 0, u32(p.order.count))
	if p.count > 1 << 31 {
		return 0, throw_range(vm, "The value is too large to be sent or kept")
	}
	return p.count, true
}

@(private="file")
put_at :: proc "contextless" (p: ^Packer, at: int, number: $T) {
	if at + size_of(T) <= len(p.into) {
		intrinsics.unaligned_store((^T)(&p.into[at]), number)
	}
}

@(private="file")
put :: proc "contextless" (p: ^Packer, number: $T) {
	put_at(p, p.count, number)
	p.count += size_of(T)
}

@(private="file")
put_bytes :: proc "contextless" (p: ^Packer, from: rawptr, count: int) -> bool {
	if count > 0 && p.count + count <= len(p.into) {
		intrinsics.mem_copy_non_overlapping(&p.into[p.count], from, count)
	}
	p.count += count
	return burn(p.vm, count >> 8)
}

@(private="file")
value_pack :: proc "contextless" (p: ^Packer, v: Value) -> bool {
	vm := p.vm
	burn(vm, 1) or_return
	switch {
	case v == HOLE:      put(p, Pack_Tag.Hole)
	case v == UNDEFINED: put(p, Pack_Tag.Undefined)
	case v == NULL:      put(p, Pack_Tag.Null)
	case v == FALSE:     put(p, Pack_Tag.False)
	case v == TRUE:      put(p, Pack_Tag.True)
	case is_string(v):
		s := as_string(v)
		put(p, Pack_Tag.Wide_Text if .Wide in s.flags else Pack_Tag.Text)
		put(p, s.length)
		return put_bytes(p, s.data, int(s.length) * (2 if .Wide in s.flags else 1))
	case is_big(v):
		b := as_big(v)
		put(p, Pack_Tag.Negative_Big_Int if .Negative in b.flags else Pack_Tag.Big_Int)
		put(p, b.digit_count)
		return put_bytes(p, rawptr(uintptr(b) + size_of(Big_Int)), int(b.digit_count) * 4)
	case is_object(v):
		entry := table_find(&p.seen.table, v)
		if entry == nil {
			entry = table_add(vm, &p.seen.table, v, int_value(i32(p.order.count)))
			(entry != nil) or_return
			number := entry.value
			array_push(vm, p.order, v) or_return
			put(p, Pack_Tag.Object)
			put(p, u32(as_int(number)))
			return true
		}
		put(p, Pack_Tag.Object)
		put(p, u32(as_int(entry.value)))
	case is_number(v):
		put(p, Pack_Tag.Number)
		put(p, as_number(v))
	case: return throw_named(vm, "DataCloneError", "A symbol could not be cloned")
	}
	return true
}

@(private="file")
table_pack :: proc "contextless" (p: ^Packer, t: ^Table) -> bool {
	put(p, t.live)
	for entry in t.entries[:t.count] {
		if entry.key != HOLE {
			value_pack(p, entry.key) or_return
			value_pack(p, entry.value) or_return
		}
	}
	return true
}

@(private="file")
object_pack :: proc "contextless" (p: ^Packer, o: ^Object) -> bool {
	put(p, PACK_KINDS[o.kind])
	#partial switch o.kind {
	case .Object: return table_pack(p, &o.table)
	case .Map, .Set: return table_pack(p, &(^Map)(o).content)
	case .Array:
		a := (^Array)(o)
		put(p, a.length)
		put(p, a.count)
		for v in a.items[:a.count] {
			value_pack(p, v) or_return
		}
		return table_pack(p, &o.table)
	case .Date, .Wrapper: return value_pack(p, (^Wrapper)(o).primitive)
	case .Regexp:
		r := (^Regexp)(o)
		put(p, r.how)
		return value_pack(p, r.source)
	case .Error:
		number := u8(0)
		for proto, i in ERROR_PROTOS {
			if o.proto == p.vm.protos[proto] {
				number = u8(i)
			}
		}
		put(p, number)
		value_pack(p, (^Error_Object)(o).stack) or_return
		return table_pack(p, &o.table)
	case .Buffer:
		b := (^Buffer)(o)
		if b.is_shared {
			return throw_named(p.vm, "DataCloneError", "A SharedArrayBuffer could not be cloned")
		}
		put(p, b.length)
		put(p, b.most if b.is_resizable else MOST_IMMUTABLE if b.is_immutable else MOST_FIXED)
		return put_bytes(p, b.bytes, int(b.length))
	case .View, .Data_View:
		v := (^View)(o)
		value_pack(p, object_value(v.buffer)) or_return
		put(p, v.offset)
		put(p, v.length)
		put(p, v.item)
		put(p, v.is_tracking)
	}
	return true
}

// -- And back --

@(private="file")
Unpacker :: struct {
	vm:   ^VM,
	from: []u8, // what is still to be read
	made: ^Array, // the objects by their numbers
}

// Throws a DataCloneError if that is not what `pack` has written. The result is noted, so it stays until the native returns.
unpack :: proc "contextless" (vm: ^VM, from: []u8) -> (v: Value, ok: bool) {
	buffers_ready(vm) or_return
	p := Unpacker{vm = vm, from = from}
	count := take(&p, u32) or_return
	if int(count) > len(from) { // each takes some of it
		return UNDEFINED, damaged(vm)
	}
	p.made = array_new(vm, int(count))
	(p.made != nil) or_return
	keep(vm, object_value(p.made))
	root := p.from
	value_skip(&p) or_return
	objects := p.from
	// First all of them empty, as each can have any other
	mark := vm.temps_count
	for _ in 0 ..< count {
		vm.temps_count = mark
		one := record_take(&p) or_return
		made := object_make(&one) or_return
		array_push(vm, p.made, object_value(made)) or_return
	}
	p.from = objects
	for i in 0 ..< int(count) {
		vm.temps_count = mark
		one := record_take(&p) or_return
		object_fill(&one, as_object(p.made.items[i])) or_return
	}
	vm.temps_count = mark
	p.from = root
	return keep(vm, value_take(&p) or_return), true
}

@(private="file")
damaged :: proc "contextless" (vm: ^VM) -> bool {
	return throw_named(vm, "DataCloneError", "What was kept of a value is damaged")
}

@(private="file")
take :: proc "contextless" (p: ^Unpacker, $T: typeid) -> (number: T, ok: bool) {
	bytes := take_bytes(p, size_of(T)) or_return
	return intrinsics.unaligned_load((^T)(raw_data(bytes))), true
}

@(private="file")
take_bytes :: proc "contextless" (p: ^Unpacker, count: int) -> (bytes: []u8, ok: bool) {
	if count > len(p.from) {
		return nil, damaged(p.vm)
	}
	bytes = p.from[:count]
	p.from = p.from[count:]
	return bytes, burn(p.vm, 1 + count >> 8)
}

// The part of one object
@(private="file")
record_take :: proc "contextless" (p: ^Unpacker) -> (one: Unpacker, ok: bool) {
	size := take(p, u32) or_return
	return {vm = p.vm, from = take_bytes(p, int(size)) or_return, made = p.made}, true
}

@(private="file")
tag_take :: proc "contextless" (p: ^Unpacker) -> (tag: Pack_Tag, ok: bool) {
	number := take(p, u8) or_return
	if number > u8(max(Pack_Tag)) {
		return .Undefined, damaged(p.vm)
	}
	return Pack_Tag(number), true
}

@(private="file")
value_skip :: proc "contextless" (p: ^Unpacker) -> bool {
	switch tag_take(p) or_return {
	case .Undefined, .Null, .False, .True, .Hole:
	case .Number: _ = take_bytes(p, 8) or_return
	case .Text: _ = take_bytes(p, int(take(p, u32) or_return)) or_return
	case .Wide_Text: _ = take_bytes(p, 2 * int(take(p, u32) or_return)) or_return
	case .Big_Int, .Negative_Big_Int: _ = take_bytes(p, 4 * int(take(p, u32) or_return)) or_return
	case .Object: _ = take_bytes(p, 4) or_return
	}
	return true
}

// `items`: it can be missing, as an item of an array.
@(private="file")
value_take :: proc "contextless" (p: ^Unpacker, items := false) -> (v: Value, ok: bool) {
	vm := p.vm
	tag := tag_take(p) or_return
	switch tag {
	case .Undefined: return UNDEFINED, true
	case .Null:      return NULL, true
	case .False:     return FALSE, true
	case .True:      return TRUE, true
	case .Hole:      return HOLE, items || damaged(vm)
	case .Number:    return number_value(take(p, f64) or_return), true
	case .Text, .Wide_Text:
		length := int(take(p, u32) or_return)
		is_wide := tag == .Wide_Text
		bytes := take_bytes(p, length * 2 if is_wide else length) or_return
		if !is_wide && !is_ascii(string(bytes)) {
			return UNDEFINED, damaged(vm)
		}
		s := string_reserve(vm, length, is_wide)
		(s != nil) or_return
		intrinsics.mem_copy_non_overlapping(s.data, raw_data(bytes), len(bytes))
		return string_value(s), true
	case .Big_Int, .Negative_Big_Int:
		count := int(take(p, u32) or_return)
		bytes := take_bytes(p, count * 4) or_return
		return big_from_digits(vm, bytes, tag == .Negative_Big_Int)
	case .Object:
		number := take(p, u32) or_return
		if number >= p.made.count {
			return UNDEFINED, damaged(vm)
		}
		return p.made.items[number], true
	}
	return
}

// Of its kind, but without what may refer to others
@(private="file")
object_make :: proc "contextless" (p: ^Unpacker) -> (o: ^Object, ok: bool) {
	vm := p.vm
	number := take(p, u8) or_return
	if number > u8(max(Pack_Kind)) {
		return nil, damaged(vm)
	}
	switch kind := Pack_Kind(number); kind {
	case .Object: o = plain_new(vm)
	case .Array:  o = array_new(vm)
	case .Map:    o = object_new(vm, Map, .Map, vm.protos[.Map])
	case .Set:    o = object_new(vm, Map, .Set, vm.protos[.Set])
	case .Date, .Wrapper:
		primitive := value_take(p) or_return
		if is_object(primitive) || is_nullish(primitive) || kind == .Date && !is_number(primitive) {
			return nil, damaged(vm)
		}
		keep(vm, primitive)
		proto := Proto.Date if kind == .Date else .String if is_string(primitive) else .Boolean if is_bool(primitive) else .Big_Int if is_big(primitive) else .Number
		w := object_new(vm, Wrapper, .Date if kind == .Date else .Wrapper, vm.protos[proto])
		(w != nil) or_return
		w.primitive = primitive
		o = w
	case .Regexp:
		how := take(p, Regexp_Flags) or_return
		source := value_take(p) or_return
		if !is_string(source) {
			return nil, damaged(vm)
		}
		keep(vm, source)
		letters := builder(vm, 16)
		for letter, flag in REGEXP_LETTERS {
			if flag in how {
				put_unit(&letters, u16(letter))
			}
		}
		o = regexp_new(vm, as_string(source), as_string(builder_done(&letters) or_return), vm.protos[.Regexp]) or_return
	case .Error:
		which := take(p, u8) or_return
		if int(which) >= len(ERROR_PROTOS) {
			return nil, damaged(vm)
		}
		o = error_object_new(vm, vm.protos[ERROR_PROTOS[which]])
	case .Buffer:
		length, most := int(take(p, u32) or_return), take(p, u32) or_return
		bytes := take_bytes(p, length) or_return
		is_resizable := most < MOST_IMMUTABLE
		if is_resizable && int(most) < length {
			return nil, damaged(vm)
		}
		b := buffer_new(vm, length, int(most) if is_resizable else -1) or_return
		copy(b.bytes[:b.length], bytes)
		b.is_immutable = most == MOST_IMMUTABLE
		o = b
	case .View, .Data_View:
		value_skip(p) or_return
		offset, length, item := take(p, u32) or_return, take(p, u32) or_return, take(p, u8) or_return
		tracking := take(p, u8) or_return
		if item > u8(max(View_Item)) || tracking > 1 || kind == .Data_View && item != u8(View_Item.Uint8) || offset & (1 << ITEM_SHIFTS[View_Item(item)] - 1) != 0 {
			return nil, damaged(vm)
		}
		empty := buffer_new(vm, 0) or_return
		keep(vm, object_value(empty))
		v := object_new(vm, View, .View if kind == .View else .Data_View, vm.protos[.Data_View if kind == .Data_View else item_proto(View_Item(item))])
		(v != nil) or_return
		v.buffer, v.offset, v.length, v.item, v.is_tracking = empty, offset, length, View_Item(item), tracking == 1
		o = v
	}
	return o, o != nil
}

@(private="file")
object_fill :: proc "contextless" (p: ^Unpacker, o: ^Object) -> bool {
	vm := p.vm
	_ = take(p, u8) or_return
	#partial switch o.kind {
	case .Object: return table_fill(p, o, PLAIN)
	case .Array:
		a := (^Array)(o)
		length, count := take(p, u32) or_return, take(p, u32) or_return
		if count > length || int(length) >= LENGTH_MOST || int(count) > len(p.from) {
			return damaged(vm)
		}
		array_room(vm, a, int(count)) or_return
		mark := vm.temps_count
		for _ in 0 ..< count {
			vm.temps_count = mark
			a.items[a.count] = value_take(p, items = true) or_return
			a.count += 1
			a.length = a.count
		}
		table_fill(p, o, PLAIN) or_return
		if a.length > length {
			return damaged(vm)
		}
		a.length = length
	case .Map, .Set:
		entries := take(p, u32) or_return
		mark := vm.temps_count
		for _ in 0 ..< entries {
			vm.temps_count = mark
			key := keep(vm, value_take(p) or_return)
			value := keep(vm, value_take(p) or_return)
			map_put(vm, o, key, value) or_return
		}
	case .Error:
		_ = take(p, u8) or_return
		(^Error_Object)(o).stack = value_take(p) or_return
		return table_fill(p, o, HIDDEN)
	case .View, .Data_View:
		v := (^View)(o)
		buffer := value_take(p) or_return
		if !is_buffer(buffer) {
			return damaged(vm)
		}
		b := (^Buffer)(as_object(buffer))
		room := int(b.most if b.is_resizable else b.length)
		if int(v.offset) + int(v.length) << ITEM_SHIFTS[v.item] > room || v.is_tracking && !b.is_resizable {
			return damaged(vm)
		}
		v.buffer = b
	}
	return true
}

@(private="file")
table_fill :: proc "contextless" (p: ^Unpacker, o: ^Object, flags: Property_Flags) -> bool {
	vm := p.vm
	entries := take(p, u32) or_return
	mark := vm.temps_count
	for _ in 0 ..< entries {
		vm.temps_count = mark
		key := value_take(p) or_return
		if is_string(key) {
			keep(vm, key)
			atom := string_atom(vm, as_string(key))
			(atom != nil) or_return
			key = to_key(vm, string_value(atom)) or_return
		} else if !is_int(key) || as_int(key) < 0 {
			return damaged(vm)
		}
		keep(vm, key)
		value := keep(vm, value_take(p) or_return)
		define(vm, o, key, value, flags) or_return
	}
	return true
}