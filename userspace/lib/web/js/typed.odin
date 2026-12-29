#+vet !unused-procedures
package js

import "base:intrinsics"

// Int8Array and the others: buffer.odin says how they stay within their bytes.
// https://262.ecma-international.org/16.0/#sec-typedarray-objects

// Those of arrays that are the same for these are in array.odin.
@(private="file", rodata)
TYPED_METHODS := [?]Method {
	{"copyWithin", typed_copy_within, 2},
	{"fill", typed_fill, 1},
	{"filter", typed_filter, 1},
	{"map", typed_map, 1},
	{"set", typed_set, 1},
	{"slice", typed_slice, 2},
	{"sort", typed_sort, 1},
	{"subarray", typed_subarray, 2},
	{"toReversed", typed_to_reversed, 0},
	{"toSorted", typed_to_sorted, 1},
	{"with", typed_with, 2},
}

@(private="file", rodata)
TYPED_STATICS := [?]Method{{"from", typed_from, 1}, {"of", typed_of, 0}}

@(private="file", rodata)
TYPED_NAMES := [View_Item]string {
	.Int8 = "Int8Array", .Uint8 = "Uint8Array", .Uint8_Clamped = "Uint8ClampedArray", .Int16 = "Int16Array", .Uint16 = "Uint16Array",
	.Int32 = "Int32Array", .Uint32 = "Uint32Array", .Float16 = "Float16Array", .Float32 = "Float32Array", .Float64 = "Float64Array",
	.Big_Int64 = "BigInt64Array", .Big_Uint64 = "BigUint64Array",
}

@(private="file")
Typed_Field :: enum i32 {
	Buffer,
	Byte_Length,
	Byte_Offset,
	Length,
}

@(private)
item_proto :: #force_inline proc "contextless" (item: View_Item) -> Proto {
	return Proto(int(Proto.Int8_Array) + int(item))
}

@(private="file")
item_class :: #force_inline proc "contextless" (vm: ^VM, item: View_Item) -> Value {
	return vm.names[Name(int(Name.Int8_Class) + int(item))]
}

// -- What is made at first use --

/*
All that has to do with bytes is made once a script names any of it, as many scripts do not. Until then there are only
these names in the global object. Nothing here may be half done if there is no memory left: the names lead to what was made
once all of it was.
*/
@(private, rodata)
BUFFER_NAMES := [?]string {
	"ArrayBuffer", "DataView", "TextEncoder", "TextDecoder", "crypto",
	"Int8Array", "Uint8Array", "Uint8ClampedArray", "Int16Array", "Uint16Array", "Int32Array", "Uint32Array", "Float16Array", "Float32Array",
	"Float64Array", "BigInt64Array", "BigUint64Array",
}

@(private)
buffers_announce :: proc "contextless" (vm: ^VM) -> bool {
	for name in BUFFER_NAMES {
		mark := vm.temps_count
		s := string_static(vm, name)
		(s != nil) or_return
		atom := string_atom(vm, s)
		(atom != nil) or_return
		(entry_add(vm, vm.global, string_value(atom), UNDEFINED, HIDDEN + {.Accessor, .Lazy, .Bytes}) != nil) or_return
		vm.temps_count = mark
	}
	return true
}

@(private)
buffers_ready :: proc "contextless" (vm: ^VM) -> bool {
	if vm.has_buffers {
		return true
	}
	mark := vm.temps_count
	defer vm.temps_count = mark
	made: [len(BUFFER_NAMES)]^Object
	for which in Proto.Buffer ..= Proto.Big_Uint64_Array {
		above := vm.protos[.Typed_Array] if which >= .Int8_Array else vm.protos[.Object]
		vm.protos[which] = object_new(vm, Object, .Object, above)
		(vm.protos[which] != nil) or_return
	}
	made[0] = buffer_setup(vm) or_return
	made[1] = data_view_setup(vm) or_return
	made[2] = encoder_setup(vm) or_return
	made[3] = decoder_setup(vm) or_return
	made[4] = crypto_new(vm) or_return
	base := class_make(vm, "TypedArray", typed_refuse, 0, .Typed_Array, TYPED_METHODS[:], TYPED_STATICS[:]) or_return
	proto := vm.protos[.Typed_Array]
	species_add(vm, base) or_return
	typed_share(vm, proto) or_return
	method_share(vm, proto, "values", proto, vm.names[.Iterator]) or_return
	for name, i in ([?]string{"buffer", "byteLength", "byteOffset", "length"}) {
		getter_add(vm, proto, name, typed_get, data = i) or_return
	}
	tag := native_new(vm, vm.names[.To_String_Tag], typed_tag, 0)
	(tag != nil) or_return
	tag.prefix = .Get
	define_accessor(vm, proto, vm.names[.To_String_Tag], object_value(tag), UNDEFINED, {.Configurable}) or_return
	for name, item in TYPED_NAMES {
		f := class_make(vm, name, typed_make, 3, item_proto(item), nil, nil, int(item)) or_return
		f.proto = base
		if item == .Uint8 { // base64.odin
			methods_add(vm, f, BYTES_STATICS[:]) or_return
			methods_add(vm, vm.protos[item_proto(item)], BYTES_METHODS[:]) or_return
		}
		vm.names[Name(int(Name.Int8_Class) + int(item))] = object_value(f)
		size := int_value(1 << ITEM_SHIFTS[item])
		value_add(vm, f, "BYTES_PER_ELEMENT", size) or_return
		value_add(vm, vm.protos[item_proto(item)], "BYTES_PER_ELEMENT", size) or_return
		made[5 + int(item)] = f
	}
	entries: [len(BUFFER_NAMES)]^Entry
	for name, i in BUFFER_NAMES {
		entries[i] = table_find(&vm.global.table, key_of(vm, name) or_return)
	}
	for entry, i in entries {
		if entry != nil && .Bytes in entry.flags { // A script can have taken it away.
			entry.value, entry.flags = object_value(made[i]), HIDDEN
		}
	}
	vm.has_buffers = true
	return true
}

// -- Making one --

// A new one with a buffer of its own, all 0
@(private)
view_new :: proc "contextless" (vm: ^VM, item: View_Item, count: int, proto: ^Object = nil) -> (v: ^View, ok: bool) {
	if count > BUFFER_MOST >> ITEM_SHIFTS[item] {
		return nil, throw_range(vm, "Invalid typed array length: %d", count)
	}
	b := buffer_new(vm, count << ITEM_SHIFTS[item]) or_return
	v = object_new(vm, View, .View, proto if proto != nil else vm.protos[item_proto(item)])
	(v != nil) or_return
	v.buffer, v.length, v.item = b, u32(count), item
	return v, true
}

// https://262.ecma-international.org/16.0/#sec-validatetypedarray
// https://tc39.es/proposal-immutable-arraybuffer/#sec-validatetypedarray
@(private)
view_check :: proc "contextless" (vm: ^VM, this: Value, is_written := false) -> (v: ^View, count: int, ok: bool) {
	if !is_object(this) || as_object(this).kind != .View {
		return nil, 0, throw_type(vm, "this is not a typed array")
	}
	v = (^View)(as_object(this))
	is_there: bool
	count, is_there = view_count(v)
	if !is_there {
		return nil, 0, throw_type(vm, "The typed array is outside the bounds of its buffer")
	}
	return v, count, !is_written || mutable_check(vm, v.buffer)
}

// By a constructor of the script, perhaps, which has to give one with that many items at least.
// https://262.ecma-international.org/16.0/#sec-typedarraycreatefromconstructor
@(private="file")
view_by :: proc "contextless" (vm: ^VM, class: Value, args: []Value, count := 0, is_written := true) -> (v: ^View, ok: bool) {
	made := construct(vm, class, args, class) or_return
	there: int
	v, there = view_check(vm, made, is_written) or_return
	return v, there >= count || throw_type(vm, "The constructor gave a typed array that is too short")
}

@(private="file")
content_check :: proc "contextless" (vm: ^VM, a, b: ^View) -> bool {
	return is_big_item(a.item) == is_big_item(b.item) || throw_type(vm, "Cannot mix BigInt and other types, use explicit conversions")
}

// https://262.ecma-international.org/16.0/#sec-speciesconstructor
@(private)
species_of :: proc "contextless" (vm: ^VM, o, usual: Value) -> (class: Value, ok: bool) {
	class = get_name(vm, o, .Constructor) or_return
	if class == UNDEFINED {
		return usual, true
	}
	if !is_object(class) {
		return UNDEFINED, throw_type(vm, "The constructor property is not an object")
	}
	class = get_name(vm, class, .Species) or_return
	if is_nullish(class) {
		return usual, true
	}
	return class, is_constructor(class) || throw_type(vm, "Symbol.species is not a constructor")
}

// https://262.ecma-international.org/16.0/#typedarray-species-create
@(private="file")
view_species :: proc "contextless" (vm: ^VM, v: ^View, args: []Value, count := 0, is_written := true) -> (made: ^View, ok: bool) {
	class := species_of(vm, object_value(v), item_class(vm, v.item)) or_return
	made = view_by(vm, class, args, count, is_written) or_return
	return made, content_check(vm, made, v)
}

@(private="file")
typed_refuse :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return UNDEFINED, throw_type(vm, "Abstract class TypedArray not directly constructable")
}

// https://262.ecma-international.org/16.0/#sec-typedarray
@(private="file")
typed_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	item := View_Item(as_int(vm.callee.data[0]))
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor %s requires 'new'", TYPED_NAMES[item])
	}
	from := arg(args, 0)
	v: ^View
	if !is_object(from) {
		count := to_size(vm, from, "typed array length") or_return
		proto := proto_for(vm, vm.new_target, item_proto(item)) or_return
		v = view_new(vm, item, count, proto) or_return
		return object_value(v), true
	}
	proto := proto_for(vm, vm.new_target, item_proto(item)) or_return
	#partial switch as_object(from).kind {
	case .Buffer: v = view_over(vm, item, (^Buffer)(as_object(from)), arg(args, 1), arg(args, 2), proto) or_return
	case .View:
		source, count := view_check(vm, from) or_return
		v = view_new(vm, item, count, proto) or_return
		content_check(vm, v, source) or_return
		view_copy(vm, v, 0, source, count) or_return
	case:
		method := get(vm, from, vm.names[.Iterator]) or_return
		if !is_nullish(method) {
			list := iterated(vm, from, method) or_return
			v = view_new(vm, item, int(list.count), proto) or_return
			for i in 0 ..< int(list.count) {
				burn(vm, 1) or_return
				view_store(vm, v, i, list.items[i]) or_return
			}
			break
		}
		count := length_of(vm, from) or_return
		v = view_new(vm, item, count, proto) or_return
		mark := vm.temps_count
		for i in 0 ..< count {
			vm.temps_count = mark
			burn(vm, 1) or_return
			value := get_index(vm, from, i) or_return
			view_store(vm, v, i, value) or_return
		}
	}
	return object_value(v), true
}

// https://262.ecma-international.org/16.0/#sec-initializetypedarrayfromarraybuffer
@(private="file")
view_over :: proc "contextless" (vm: ^VM, item: View_Item, b: ^Buffer, offset_value, length_value: Value, proto: ^Object) -> (v: ^View, ok: bool) {
	shift := ITEM_SHIFTS[item]
	size := 1 << shift
	offset := to_size(vm, offset_value, "offset") or_return
	if offset % size != 0 {
		return nil, throw_range(vm, "start offset of %s should be a multiple of %d", TYPED_NAMES[item], size)
	}
	is_rest := length_value == UNDEFINED
	count := to_size(vm, length_value, "typed array length") or_return
	if b.is_detached {
		return nil, throw_type(vm, "Cannot perform this on a detached ArrayBuffer")
	}
	length := int(b.length)
	is_tracking := is_rest && b.is_resizable
	if is_rest && !is_tracking {
		if length % size != 0 {
			return nil, throw_range(vm, "byte length of %s should be a multiple of %d", TYPED_NAMES[item], size)
		}
		count = (length - offset) >> shift
	}
	if offset > length || count > (length - offset) >> shift {
		return nil, throw_range(vm, "Start offset or length is outside the bounds of the buffer")
	}
	v = object_new(vm, View, .View, proto)
	(v != nil) or_return
	v.buffer, v.offset, v.length, v.item, v.is_tracking = b, u32(offset), u32(count), item, is_tracking
	return v, true
}

// All that an iterator gives, in a list that no script sees
@(private="file")
iterated :: proc "contextless" (vm: ^VM, from, method: Value) -> (list: ^Array, ok: bool) {
	list = array_new(vm)
	(list != nil) or_return
	iterator, next := iterator_open(vm, from, method) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		burn(vm, 1) or_return
		value, done := iterator_next(vm, iterator, next) or_return
		if done {
			return list, true
		}
		array_push(vm, list, value) or_return
	}
}

// https://262.ecma-international.org/16.0/#sec-%typedarray%.from
@(private="file")
typed_from :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	from, f, this_arg := arg(args, 0), arg(args, 1), arg(args, 2)
	if !is_constructor(this) {
		return UNDEFINED, throw_type(vm, "this is not a constructor")
	}
	if f != UNDEFINED {
		callable_check(vm, f) or_return
	}
	method := get(vm, from, vm.names[.Iterator]) or_return
	count: int
	if !is_nullish(method) {
		list := iterated(vm, from, method) or_return
		from, count = object_value(list), int(list.count)
	} else {
		from = object_value(to_object(vm, from) or_return)
		count = length_of(vm, from) or_return
	}
	v := view_by(vm, this, {count_value(count)}, count) or_return
	mark := vm.temps_count
	for i in 0 ..< count {
		vm.temps_count = mark
		burn(vm, 1) or_return
		value := get_index(vm, from, i) or_return
		if f != UNDEFINED {
			value = call(vm, f, this_arg, value, count_value(i)) or_return
		}
		view_store(vm, v, i, value) or_return
	}
	return object_value(v), true
}

// https://262.ecma-international.org/16.0/#sec-%typedarray%.of
@(private="file")
typed_of :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_constructor(this) {
		return UNDEFINED, throw_type(vm, "this is not a constructor")
	}
	v := view_by(vm, this, {count_value(len(args))}, len(args)) or_return
	for value, i in args {
		burn(vm, 1) or_return
		view_store(vm, v, i, value) or_return
	}
	return object_value(v), true
}

// -- What it is --

@(private="file")
typed_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) || as_object(this).kind != .View {
		return UNDEFINED, throw_type(vm, "this is not a typed array")
	}
	v := (^View)(as_object(this))
	count, is_there := view_count(v)
	switch Typed_Field(as_int(vm.callee.data[0])) {
	case .Buffer:      result = object_value(v.buffer)
	case .Byte_Length: result = count_value(count << ITEM_SHIFTS[v.item])
	case .Byte_Offset: result = count_value(int(v.offset) if is_there else 0)
	case .Length:      result = count_value(count)
	}
	return result, true
}

// https://262.ecma-international.org/16.0/#sec-get-%typedarray%.prototype-%symbol.tostringtag%
@(private="file")
typed_tag :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) || as_object(this).kind != .View {
		return UNDEFINED, true
	}
	s := string_static(vm, TYPED_NAMES[(^View)(as_object(this)).item])
	return string_value(s), s != nil
}

/*
What a key means to a typed array. Any that is a number as text belongs to it alone, whether there is such an item or not:
nothing above it is asked, and nothing is put anywhere. The index is -1 for one that cannot be there.
https://262.ecma-international.org/16.0/#sec-canonicalnumericindexstring
*/
@(private)
view_key :: proc "contextless" (vm: ^VM, key: Value) -> (index: int, is_number: bool) {
	if is_int(key) {
		return int(as_int(key)), true
	}
	if !is_string(key) {
		return
	}
	s := as_string(key)
	if .Wide in s.flags || s.length == 0 || s.length > NUMBER_TEXT {
		return
	}
	switch narrow(s)[0] {
	case '0' ..= '9', '-', 'I', 'N':
	case: return
	}
	text := string(narrow(s)[:s.length])
	buffer: [NUMBER_TEXT]u8
	number := string_number(vm, s)
	vm.fuel -= i64(number_text_cost(number))
	return -1, text == "-0" || number_text(buffer[:], number) == text
}

// Whether what it has can change without an assignment, so that nobody can promise that it does not
// https://262.ecma-international.org/16.0/#sec-istypedarrayfixedlength
@(private)
view_changes :: proc "contextless" (o: ^Object) -> bool {
	return o.kind == .View && ((^View)(o).is_tracking || (^View)(o).buffer.is_resizable && !(^View)(o).buffer.is_shared)
}

// -- Moving numbers --

// Puts items of one behind `at` of another. Both have room for them, and are in different buffers, or the items are of the
// same sort.
@(private="file")
view_copy :: proc "contextless" (vm: ^VM, to: ^View, at: int, from: ^View, count: int) -> bool {
	if count <= 0 {
		return true
	}
	target := raw_data(view_bytes(to)[at << ITEM_SHIFTS[to.item]:])
	return items_copy(vm, target, to.item, raw_data(view_bytes(from)), from.item, count)
}

@(private="file")
items_copy :: proc "contextless" (vm: ^VM, to: [^]u8, to_item: View_Item, from: [^]u8, from_item: View_Item, count: int) -> bool {
	if to_item == from_item {
		burn(vm, count << ITEM_SHIFTS[to_item] >> 8) or_return
		intrinsics.mem_copy(to, from, count << ITEM_SHIFTS[to_item])
		return true
	}
	for i in 0 ..< count {
		burn_portion(vm, i, count, 3) or_return
		item_write(&to[i << ITEM_SHIFTS[to_item]], to_item, item_read(&from[i << ITEM_SHIFTS[from_item]], from_item))
	}
	return true
}

// https://262.ecma-international.org/16.0/#sec-%typedarray%.prototype.set
@(private="file")
typed_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) || as_object(this).kind != .View {
		return UNDEFINED, throw_type(vm, "this is not a typed array")
	}
	mutable_check(vm, (^View)(as_object(this)).buffer) or_return
	at := to_index(vm, arg(args, 1), -1, 1 << 53) or_return
	if at < 0 {
		return UNDEFINED, throw_range(vm, "offset is out of bounds")
	}
	v, room := view_check(vm, this) or_return
	from := arg(args, 0)
	if !is_object(from) || as_object(from).kind != .View {
		source := object_value(to_object(vm, from) or_return)
		count := length_of(vm, source) or_return
		if at + count > room {
			return UNDEFINED, throw_range(vm, "offset is out of bounds")
		}
		mark := vm.temps_count
		for i in 0 ..< count {
			vm.temps_count = mark
			burn(vm, 1) or_return
			value := get_index(vm, source, i) or_return
			view_store(vm, v, at + i, value) or_return
		}
		return UNDEFINED, true
	}
	source, count := view_check(vm, from) or_return
	content_check(vm, v, source) or_return
	if at + count > room {
		return UNDEFINED, throw_range(vm, "offset is out of bounds")
	}
	if source.buffer != v.buffer || source.item == v.item {
		view_copy(vm, v, at, source, count) or_return
	} else if count > 0 { // What is written could be read again.
		bytes := count << ITEM_SHIFTS[source.item]
		copied := raw_new(vm, u8, bytes)
		(copied != nil) or_return
		burn(vm, bytes >> 8) or_return
		intrinsics.mem_copy_non_overlapping(copied, raw_data(view_bytes(source)), bytes)
		items_copy(vm, raw_data(view_bytes(v)[at << ITEM_SHIFTS[v.item]:]), v.item, copied, source.item, count) or_return
	}
	return UNDEFINED, true
}

// https://262.ecma-international.org/16.0/#sec-%typedarray%.prototype.slice
@(private="file")
typed_slice :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v, length := view_check(vm, this) or_return
	from := to_place(vm, arg(args, 0), length, 0) or_return
	to := to_place(vm, arg(args, 1), length, length) or_return
	count := max(to - from, 0)
	made := view_species(vm, v, {count_value(count)}, count) or_return
	if count == 0 {
		return object_value(made), true
	}
	_, length = view_check(vm, this) or_return
	there, _ := view_count(made)
	count = min(count, length - from, there)
	if made.item != v.item {
		for i in 0 ..< count {
			burn_portion(vm, i, count, 2) or_return
			bits, _ := view_get(v, from + i)
			view_put(made, i, bits)
		}
	} else if count > 0 {
		source, target := view_bytes(v)[from << ITEM_SHIFTS[v.item]:], view_bytes(made)
		size := count << ITEM_SHIFTS[v.item]
		if made.buffer != v.buffer {
			burn(vm, size >> 8) or_return
			intrinsics.mem_copy_non_overlapping(raw_data(target), raw_data(source), size)
		} else { // One byte after the other, as it says, which can be seen if they overlap.
			for i in 0 ..< size {
				burn_portion(vm, i, size, 5) or_return
				target[i] = source[i]
			}
		}
	}
	return object_value(made), true
}

// The same bytes, with other ends
// https://262.ecma-international.org/16.0/#sec-%typedarray%.prototype.subarray
@(private="file")
typed_subarray :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) || as_object(this).kind != .View {
		return UNDEFINED, throw_type(vm, "this is not a typed array")
	}
	v := (^View)(as_object(this))
	length, _ := view_count(v)
	from := to_place(vm, arg(args, 0), length, 0) or_return
	is_rest := v.is_tracking && arg(args, 1) == UNDEFINED
	to := to_place(vm, arg(args, 1), length, length) or_return
	list := [3]Value{object_value(v.buffer), count_value(int(v.offset) + from << ITEM_SHIFTS[v.item]), count_value(max(to - from, 0))}
	made := view_species(vm, v, list[:2 if is_rest else 3], is_written = false) or_return
	return object_value(made), true
}

// https://262.ecma-international.org/16.0/#sec-%typedarray%.prototype.copywithin
@(private="file")
typed_copy_within :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v, length := view_check(vm, this, is_written = true) or_return
	to := to_place(vm, arg(args, 0), length, 0) or_return
	from := to_place(vm, arg(args, 1), length, 0) or_return
	end := to_place(vm, arg(args, 2), length, length) or_return
	count := min(end - from, length - to)
	if count <= 0 {
		return this, true
	}
	_, length = view_check(vm, this) or_return
	count = min(count, length - from, length - to)
	if count > 0 {
		bytes, shift := view_bytes(v), ITEM_SHIFTS[v.item]
		burn(vm, count << shift >> 8) or_return
		intrinsics.mem_copy(raw_data(bytes[to << shift:]), raw_data(bytes[from << shift:]), count << shift)
	}
	return this, true
}

// https://262.ecma-international.org/16.0/#sec-%typedarray%.prototype.fill
@(private="file")
typed_fill :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v, length := view_check(vm, this, is_written = true) or_return
	bits := item_bits(vm, v.item, arg(args, 0)) or_return
	from := to_place(vm, arg(args, 1), length, 0) or_return
	to := to_place(vm, arg(args, 2), length, length) or_return
	_, length = view_check(vm, this) or_return
	to = min(to, length)
	if from < to {
		shift := ITEM_SHIFTS[v.item]
		bytes := view_bytes(v)[from << shift:to << shift]
		burn(vm, len(bytes) >> 8) or_return
		item_write(raw_data(bytes), v.item, bits)
		for done := 1 << shift; done < len(bytes); done *= 2 { // twice as many each time
			copy(bytes[done:], bytes[:done])
		}
	}
	return this, true
}

// -- With a function --

@(private="file")
typed_map :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v, count := view_check(vm, this) or_return
	f := arg(args, 0)
	callable_check(vm, f) or_return
	made := view_species(vm, v, {count_value(count)}, count) or_return
	mark := vm.temps_count
	for i in 0 ..< count {
		vm.temps_count = mark
		burn(vm, 1) or_return
		value, _ := view_load(vm, v, i)
		(vm.error == .None) or_return
		value = call(vm, f, arg(args, 1), value, count_value(i), this) or_return
		view_store(vm, made, i, value) or_return
	}
	return object_value(made), true
}

@(private="file")
typed_filter :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v, count := view_check(vm, this) or_return
	f := arg(args, 0)
	callable_check(vm, f) or_return
	list := array_new(vm)
	(list != nil) or_return
	mark := vm.temps_count
	for i in 0 ..< count {
		vm.temps_count = mark
		burn(vm, 1) or_return
		value, _ := view_load(vm, v, i)
		(vm.error == .None) or_return
		is_in := call(vm, f, arg(args, 1), value, count_value(i), this) or_return
		if to_boolean(is_in) {
			array_push(vm, list, value) or_return
		}
	}
	vm.temps_count = mark
	made := view_species(vm, v, {count_value(int(list.count))}, int(list.count)) or_return
	for i in 0 ..< int(list.count) {
		burn(vm, 1) or_return
		view_store(vm, made, i, list.items[i]) or_return // nothing that is an object, so no script runs
	}
	return object_value(made), true
}

// -- In order --

// What a view has in order: -0 comes before 0, and NaN last. As whole numbers with the order of the floats:
// https://en.wikipedia.org/wiki/IEEE_754#Comparison_predicates
@(private="file")
numbers_in_order :: proc "contextless" (vm: ^VM, v: ^View, count: int) -> (keys: [^]i64, ok: bool) {
	keys = raw_new(vm, i64, count)
	(keys != nil) or_return
	for i in 0 ..< count {
		burn_portion(vm, i, count, 3) or_return
		bits, _ := view_get(v, i)
		if number := transmute(f64)bits; number != number && !is_big_item(v.item) {
			bits = 0x7FF8 << 48 // One with a sign would come first.
		}
		keys[i] = key_flip(i64(bits), v.item)
	}
	// Heapsort: NIST DADS
	sink :: proc "contextless" (keys: []i64, from: int) {
		at, key := from, keys[from]
		for {
			child := at * 2 + 1
			if child >= len(keys) {
				break
			}
			if child + 1 < len(keys) && keys[child] < keys[child + 1] {
				child += 1
			}
			if key >= keys[child] {
				break
			}
			keys[at] = keys[child]
			at = child
		}
		keys[at] = key
	}
	for i := count / 2 - 1; i >= 0; i -= 1 {
		burn(vm, 1) or_return
		sink(keys[:count], i)
	}
	for end := count - 1; end > 0; end -= 1 {
		burn(vm, 2) or_return // about 100 ns for a million
		keys[0], keys[end] = keys[end], keys[0]
		sink(keys[:end], 0)
	}
	return keys, true
}

// There and back
@(private="file")
key_flip :: #force_inline proc "contextless" (bits: i64, item: View_Item) -> i64 {
	if is_big_item(item) {
		return bits if item == .Big_Int64 else bits ~ min(i64)
	}
	return bits ~ 0x7FFF_FFFF_FFFF_FFFF if bits < 0 else bits
}

// Puts the numbers of `v` into `to` in order, which may be the same one. The function works on a copy, whatever it does to
// both.
// https://262.ecma-international.org/16.0/#sec-%typedarray%.prototype.sort
@(private="file")
sort_into :: proc "contextless" (vm: ^VM, v, to: ^View, count: int, f: Value) -> bool {
	if count < 2 && v == to {
		return true
	}
	if f == UNDEFINED {
		if count > 0 {
			keys := numbers_in_order(vm, v, count) or_return
			for i in 0 ..< count {
				burn_portion(vm, i, count, 3) or_return
				view_put(to, i, u64(key_flip(keys[i], v.item)))
			}
		}
		return true
	}
	list, _, there, _ := sorted(vm, v, count, f, false) or_return
	for i in 0 ..< there {
		burn_portion(vm, i, there, 3) or_return
		bits := item_bits(vm, to.item, list.items[i]) or_return
		view_put(to, i, bits)
	}
	return true
}

@(private="file")
typed_sort :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	order_check(vm, arg(args, 0)) or_return
	v, count := view_check(vm, this, is_written = true) or_return
	return this, sort_into(vm, v, v, count, arg(args, 0))
}

@(private="file")
typed_to_sorted :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	order_check(vm, arg(args, 0)) or_return
	v, count := view_check(vm, this) or_return
	made := view_new(vm, v.item, count) or_return
	return object_value(made), sort_into(vm, v, made, count, arg(args, 0))
}

@(private="file")
typed_to_reversed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v, count := view_check(vm, this) or_return
	made := view_new(vm, v.item, count) or_return
	for i in 0 ..< count {
		burn_portion(vm, i, count, 2) or_return
		bits, _ := view_get(v, count - 1 - i)
		view_put(made, i, bits)
	}
	return object_value(made), true
}

// https://262.ecma-international.org/16.0/#sec-%typedarray%.prototype.with
@(private="file")
typed_with :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v, count := view_check(vm, this) or_return
	at := to_index(vm, arg(args, 0), -count - 1, count) or_return
	at += count if at < 0 else 0
	bits := item_bits(vm, v.item, arg(args, 1)) or_return
	there, _ := view_count(v)
	if at < 0 || at >= there {
		return UNDEFINED, throw_range(vm, "Invalid index")
	}
	made := view_new(vm, v.item, count) or_return
	view_copy(vm, made, 0, v, min(count, there)) or_return
	if there < count { // What is not there any more is undefined: NaN, or an error.
		missing := item_bits(vm, v.item, UNDEFINED) or_return
		for i in there ..< count {
			burn_portion(vm, i - there, count - there, 4) or_return
			view_put(made, i, missing)
		}
	}
	view_put(made, at, bits)
	return object_value(made), true
}