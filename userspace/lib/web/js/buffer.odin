#+vet !unused-procedures
package js

import "base:intrinsics"

/*
ArrayBuffer, and DataView: bytes, and numbers anywhere in them. typed.odin has the arrays over the same bytes.
https://262.ecma-international.org/16.0/#sec-arraybuffer-objects

A script can shrink a buffer, or take its bytes away, in whatever it runs while something works on them: the valueOf of an
argument, a comparison, a constructor. So that this can never lead out of the bytes:

- The bytes of a buffer are one block that never moves or gets smaller. One that can be resized has the room for its largest
  size from the start. What is taken away stays where it is, for a collection to find.
- Nobody notes how many items a view has: `view_count` says what is there now, and that there are none if the buffer became
  too small. `view_load` and `view_store` ask it each time.
- `view_bytes` and `Buffer.bytes` are only read once all arguments are converted and all constructors have run. From there
  to the last use, no script runs.

The first bytes of a number are its lowest, as in the processor, unless a DataView is asked for the other order. Of a NaN
only that it is one is kept: any bits that say so are read as the same NaN, which is what makes other bits safe as Value.
*/
Buffer :: struct {
	using object: Object,
	bytes:        [^]u8, // nil if there are none
	length:       u32,
	most:         u32, // that it can be resized to
	is_resizable: bool,
	is_detached:  bool, // its bytes are now those of another one
	is_shared:    bool, // a SharedArrayBuffer: shared.odin. It never loses its bytes nor gets smaller
	is_immutable: bool, // from when it is made on. Whoever writes for a script has to ask, as `view_put` does not
}

// An array of numbers or BigInts in a buffer, or a DataView
View :: struct {
	using object: Object,
	buffer:       ^Buffer,
	offset:       u32, // in bytes, a multiple of the size of an item
	length:       u32, // in items, but see `view_count`
	item:         View_Item, // Uint8 for a DataView
	is_tracking:  bool, // as long as the buffer is, whatever that becomes
}

// In the order of their prototypes and constructors, from Int8_Array and Int8_Class on
View_Item :: enum u8 {
	Int8,
	Uint8,
	Uint8_Clamped,
	Int16,
	Uint16,
	Int32,
	Uint32,
	Float16,
	Float32,
	Float64,
	Big_Int64,
	Big_Uint64,
}

BUFFER_MOST :: 1 << 31 - 1 // our choice: then each index that is there is an Int as a key

@(private, rodata)
ITEM_SHIFTS := [View_Item]u8 {
	.Int8 = 0, .Uint8 = 0, .Uint8_Clamped = 0, .Int16 = 1, .Uint16 = 1, .Int32 = 2, .Uint32 = 2, .Float16 = 1, .Float32 = 2, .Float64 = 3,
	.Big_Int64 = 3, .Big_Uint64 = 3,
}

// -- For the host --

// All 0. Throws if there is no room, which a script can catch.
vm_new_buffer :: proc "contextless" (vm: ^VM, length: int) -> (b: ^Buffer, ok: bool) {
	if length < 0 {
		return nil, throw_range(vm, "Invalid array buffer length")
	}
	buffers_ready(vm) or_return
	return buffer_new(vm, length)
}

// An array over a part of a buffer that is there: `offset` is a multiple of the size of an item.
vm_new_view :: proc "contextless" (vm: ^VM, item: View_Item, b: ^Buffer, offset, count: int) -> (v: ^View, ok: bool) {
	shift := ITEM_SHIFTS[item]
	if offset < 0 || count < 0 || offset & (1 << shift - 1) != 0 || offset > int(b.length) || count > (int(b.length) - offset) >> shift {
		return nil, throw_range(vm, "Invalid typed array length")
	}
	v = object_new(vm, View, .View, vm.protos[item_proto(item)])
	(v != nil) or_return
	v.buffer, v.offset, v.length, v.item = b, u32(offset), u32(count), item
	return v, true
}

// The bytes of a buffer or of what a view shows, as they are until a script runs or something is made in the VM. False if it
// is neither.
vm_bytes :: proc "contextless" (v: Value) -> (bytes: []u8, ok: bool) {
	if !is_object(v) {
		return
	}
	#partial switch as_object(v).kind {
	case .Buffer:
		b := (^Buffer)(as_object(v))
		return b.bytes[:b.length], true
	case .View, .Data_View: return view_bytes((^View)(as_object(v))), true
	}
	return
}

vm_can_detach :: proc "contextless" (v: Value) -> bool {
	return is_buffer(v) && !(^Buffer)(as_object(v)).is_detached && !(^Buffer)(as_object(v)).is_immutable
}

// Takes the bytes away, as when they are sent to somebody else. False if it is no buffer that can lose them.
// https://262.ecma-international.org/16.0/#sec-detacharraybuffer
vm_detach :: proc "contextless" (v: Value) -> bool {
	if !is_buffer(v) || (^Buffer)(as_object(v)).is_immutable {
		return false
	}
	buffer_detach((^Buffer)(as_object(v)))
	return true
}

// -- Making them --

@(private)
is_buffer :: proc "contextless" (v: Value) -> bool {
	return is_object(v) && as_object(v).kind == .Buffer && !(^Buffer)(as_object(v)).is_shared
}

@(private)
buffer_new :: proc "contextless" (vm: ^VM, length: int, most := -1, proto: ^Object = nil) -> (b: ^Buffer, ok: bool) {
	size := max(length, most)
	bytes: [^]u8
	if size > 0 {
		if size <= BUFFER_MOST {
			bytes = raw_try(vm, size)
		}
		if bytes == nil {
			return nil, throw_range(vm, "Array buffer allocation failed")
		}
	}
	b = object_new(vm, Buffer, .Buffer, proto if proto != nil else vm.protos[.Buffer])
	(b != nil) or_return
	b.bytes, b.length, b.most, b.is_resizable = bytes, u32(length), u32(size), most >= 0
	return b, true
}

// The block is left to the collector.
@(private)
buffer_detach :: proc "contextless" (b: ^Buffer) {
	b.bytes, b.length, b.most, b.is_detached = nil, 0, 0, true
}

// Gives the bytes of one to another that has none.
@(private)
buffer_move :: proc "contextless" (from, to: ^Buffer) {
	to.bytes, to.length, to.most, to.is_resizable = from.bytes, from.length, from.most, from.is_resizable
	buffer_detach(from)
}

@(private)
PORTION :: 1 << 14

// Fuel for a loop over many items, before every so many of them: the host may only wait for a part of it. An item takes as
// long as 1 / 2^share instructions.
@(private)
burn_portion :: #force_inline proc "contextless" (vm: ^VM, at, count: int, share: uint) -> bool {
	return at & (PORTION - 1) != 0 || burn(vm, min(count - at, PORTION) >> share + 1)
}

// Like a length, but what cannot be one is a mistake.
// https://262.ecma-international.org/16.0/#sec-toindex
@(private)
to_size :: proc "contextless" (vm: ^VM, v: Value, what: string) -> (size: int, ok: bool) {
	if is_int(v) && as_int(v) >= 0 {
		return int(as_int(v)), true
	}
	if v == UNDEFINED {
		return 0, true
	}
	f := to_number(vm, v) or_return
	if f != f {
		return 0, true
	}
	if f <= -1 || f >= 1 << 53 {
		return 0, throw_range(vm, "Invalid %s", what)
	}
	return int(f), true
}

// -- ArrayBuffer --

@(private="file", rodata)
BUFFER_METHODS := [?]Method {
	{"resize", buffer_resize, 1}, // 15th edition, with the two that transfer
	{"slice", buffer_slice, 2},
	{"sliceToImmutable", buffer_slice_immutable, 2}, // https://tc39.es/proposal-immutable-arraybuffer/, with the one below
	{"transfer", buffer_transfer, 0},
	{"transferToFixedLength", buffer_transfer_fixed, 0},
	{"transferToImmutable", buffer_transfer_immutable, 0},
}

@(private="file", rodata)
BUFFER_STATICS := [?]Method{{"isView", buffer_is_view, 1}}

@(private="file")
Buffer_Field :: enum i32 {
	Byte_Length,
	Detached,
	Immutable,
	Max_Byte_Length,
	Resizable,
}

@(private="file", rodata)
BUFFER_FIELDS := [Buffer_Field]string {
	.Byte_Length = "byteLength", .Detached = "detached", .Immutable = "immutable", .Max_Byte_Length = "maxByteLength",
	.Resizable = "resizable",
}

@(private)
buffer_setup :: proc "contextless" (vm: ^VM) -> (f: ^Function, ok: bool) {
	f = class_make(vm, "ArrayBuffer", buffer_make, 1, .Buffer, BUFFER_METHODS[:], BUFFER_STATICS[:]) or_return
	vm.names[.Buffer_Class] = object_value(f)
	species_add(vm, f) or_return
	for name, field in BUFFER_FIELDS {
		getter_add(vm, vm.protos[.Buffer], name, buffer_get, data = int(field)) or_return
	}
	return f, tag_add(vm, vm.protos[.Buffer], "ArrayBuffer")
}

@(private="file")
this_buffer :: proc "contextless" (vm: ^VM, this: Value) -> (b: ^Buffer, ok: bool) {
	if !is_buffer(this) {
		return nil, throw_type(vm, "Receiver is not an ArrayBuffer")
	}
	return (^Buffer)(as_object(this)), true
}

@(private="file")
attached_check :: proc "contextless" (vm: ^VM, b: ^Buffer) -> bool {
	return !b.is_detached || throw_type(vm, "Cannot perform this on a detached ArrayBuffer")
}

// Before the arguments are converted, and for any number of bytes, also none
@(private)
mutable_check :: proc "contextless" (vm: ^VM, b: ^Buffer) -> bool {
	return !b.is_immutable || throw_type(vm, "Cannot change an immutable ArrayBuffer")
}

// How long it may become, or -1 if that is not said
// https://262.ecma-international.org/16.0/#sec-getarraybuffermaxbytelengthoption
@(private)
most_read :: proc "contextless" (vm: ^VM, options: Value) -> (most: int, ok: bool) {
	if !is_object(options) {
		return -1, true
	}
	v := get(vm, options, key_of(vm, BUFFER_FIELDS[.Max_Byte_Length]) or_return) or_return
	if v == UNDEFINED {
		return -1, true
	}
	return to_size(vm, v, "array buffer max length")
}

// https://262.ecma-international.org/16.0/#sec-arraybuffer-length
@(private="file")
buffer_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor ArrayBuffer requires 'new'")
	}
	length := to_size(vm, arg(args, 0), "array buffer length") or_return
	most := most_read(vm, arg(args, 1)) or_return
	if most >= 0 && length > most {
		return UNDEFINED, throw_range(vm, "Invalid array buffer max length")
	}
	proto := proto_for(vm, vm.new_target, .Buffer) or_return
	b := buffer_new(vm, length, most, proto) or_return
	return object_value(b), true
}

@(private="file")
buffer_is_view :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := arg(args, 0)
	return bool_value(is_object(v) && (as_object(v).kind == .View || as_object(v).kind == .Data_View)), true
}

@(private="file")
buffer_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	b := this_buffer(vm, this) or_return
	switch Buffer_Field(as_int(vm.callee.data[0])) {
	case .Byte_Length:     result = count_value(int(b.length))
	case .Detached:        result = bool_value(b.is_detached)
	case .Immutable:       result = bool_value(b.is_immutable)
	case .Max_Byte_Length: result = count_value(int(b.most))
	case .Resizable:       result = bool_value(b.is_resizable)
	}
	return result, true
}

// https://262.ecma-international.org/16.0/#sec-arraybuffer.prototype.slice
@(private="file")
buffer_slice :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	b := this_buffer(vm, this) or_return
	attached_check(vm, b) or_return
	length := int(b.length)
	from := to_place(vm, arg(args, 0), length, 0) or_return
	to := to_place(vm, arg(args, 1), length, length) or_return
	count := max(to - from, 0)
	class := species_of(vm, this, vm.names[.Buffer_Class]) or_return
	made := construct(vm, class, {count_value(count)}, class) or_return
	into := this_buffer(vm, made) or_return
	attached_check(vm, into) or_return
	mutable_check(vm, into) or_return
	if into == b || int(into.length) < count {
		return UNDEFINED, throw_type(vm, "The species constructor gave the wrong ArrayBuffer")
	}
	attached_check(vm, b) or_return
	count = min(count, int(b.length) - from) // It may be shorter now.
	if count > 0 {
		burn(vm, count >> 8) or_return
		intrinsics.mem_copy_non_overlapping(into.bytes, b.bytes[from:], count)
	}
	return made, true
}

// Unlike `slice` it asks for no constructor, and what became too short meanwhile is a mistake.
// https://tc39.es/proposal-immutable-arraybuffer/#sec-arraybuffer.prototype.slicetoimmutable
@(private="file")
buffer_slice_immutable :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	b := this_buffer(vm, this) or_return
	attached_check(vm, b) or_return
	length := int(b.length)
	from := to_place(vm, arg(args, 0), length, 0) or_return
	to := to_place(vm, arg(args, 1), length, length) or_return
	attached_check(vm, b) or_return
	if to > int(b.length) {
		return UNDEFINED, throw_range(vm, "The ArrayBuffer became too short")
	}
	count := max(to - from, 0)
	made := buffer_new(vm, count) or_return
	if count > 0 {
		burn(vm, count >> 8) or_return
		intrinsics.mem_copy_non_overlapping(made.bytes, b.bytes[from:], count)
	}
	made.is_immutable = true
	return object_value(made), true
}

// What is cut off is 0 when it comes back.
// https://262.ecma-international.org/16.0/#sec-arraybuffer.prototype.resize
@(private="file")
buffer_resize :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	b := this_buffer(vm, this) or_return
	if !b.is_resizable {
		return UNDEFINED, throw_type(vm, "The ArrayBuffer is not resizable")
	}
	length := to_size(vm, arg(args, 0), "array buffer length") or_return
	attached_check(vm, b) or_return
	if length > int(b.most) {
		return UNDEFINED, throw_range(vm, "Invalid array buffer length")
	}
	cut := int(b.length) - length
	if cut > 0 {
		burn(vm, cut >> 8) or_return
		intrinsics.mem_zero(b.bytes[length:], cut)
	}
	b.length = u32(length)
	return UNDEFINED, true
}

// https://262.ecma-international.org/16.0/#sec-arraybuffercopyanddetach
@(private="file")
transferred :: proc "contextless" (vm: ^VM, this: Value, args: []Value, is_fixed: bool, is_immutable := false) -> (result: Value, ok: bool) {
	b := this_buffer(vm, this) or_return
	length := int(b.length)
	if arg(args, 0) != UNDEFINED {
		length = to_size(vm, args[0], "array buffer length") or_return
	}
	attached_check(vm, b) or_return
	mutable_check(vm, b) or_return
	most := int(b.most) if b.is_resizable && !is_fixed else -1
	if most >= 0 && length > most {
		return UNDEFINED, throw_range(vm, "Invalid array buffer length")
	}
	if length == int(b.length) && (most >= 0) == b.is_resizable {
		made := buffer_new(vm, 0) or_return
		buffer_move(b, made)
		made.is_immutable = is_immutable
		return object_value(made), true
	}
	made := buffer_new(vm, length, most) or_return
	count := min(length, int(b.length))
	burn(vm, count >> 8) or_return
	if count > 0 {
		intrinsics.mem_copy_non_overlapping(made.bytes, b.bytes, count)
	}
	buffer_detach(b)
	made.is_immutable = is_immutable
	return object_value(made), true
}

@(private="file")
buffer_transfer :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return transferred(vm, this, args, false)
}

@(private="file")
buffer_transfer_fixed :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return transferred(vm, this, args, true)
}

// https://tc39.es/proposal-immutable-arraybuffer/#sec-arraybuffer.prototype.transfertoimmutable
@(private="file")
buffer_transfer_immutable :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return transferred(vm, this, args, true, is_immutable = true)
}

// -- What a view shows --

// How many items there are now. Not `is_there` if the buffer has become too small or was taken away.
// https://262.ecma-international.org/16.0/#sec-istypedarrayoutofbounds
@(private)
view_count :: #force_inline proc "contextless" (v: ^View) -> (count: int, is_there: bool) {
	b := v.buffer
	shift := ITEM_SHIFTS[v.item]
	if b.is_detached || v.offset > b.length {
		return
	}
	room := int(b.length - v.offset) >> shift
	if v.is_tracking {
		return room, true
	}
	if int(v.length) > room {
		return
	}
	return int(v.length), true
}

// Good until a script runs. See above.
@(private)
view_bytes :: proc "contextless" (v: ^View) -> []u8 {
	count, _ := view_count(v)
	return v.buffer.bytes[v.offset:][:count << ITEM_SHIFTS[v.item]] if count > 0 else nil
}

// The attributes of each item
@(private)
view_flags :: #force_inline proc "contextless" (v: ^View) -> Property_Flags {
	return {.Enumerable} if v.buffer.is_immutable else PLAIN
}

// Not `has` either if there is no memory for a BigInt, which is in `VM.error` then.
@(private)
view_load :: proc "contextless" (vm: ^VM, v: ^View, index: int) -> (value: Value, has: bool) {
	bits := view_get(v, index) or_return
	return item_value(vm, v.item, bits)
}

// The bits of `item_read`
@(private)
view_get :: #force_inline proc "contextless" (v: ^View, index: int) -> (bits: u64, has: bool) {
	count, _ := view_count(v)
	if index < 0 || index >= count {
		return
	}
	return item_read(&v.buffer.bytes[int(v.offset) + index << ITEM_SHIFTS[v.item]], v.item), true
}

// Converts the value, which may run a script, and puts it there if that place is still there.
// https://262.ecma-international.org/16.0/#sec-typedarraysetelement
@(private)
view_store :: proc "contextless" (vm: ^VM, v: ^View, index: int, value: Value) -> bool {
	bits := item_bits(vm, v.item, value) or_return
	view_put(v, index, bits)
	return true
}

@(private)
view_put :: proc "contextless" (v: ^View, index: int, bits: u64) {
	if count, _ := view_count(v); index >= 0 && index < count {
		item_write(&v.buffer.bytes[int(v.offset) + index << ITEM_SHIFTS[v.item]], v.item, bits)
	}
}

// -- Numbers and their bytes --

// Whether it is made of BigInts. Those and numbers never become each other.
// https://262.ecma-international.org/11.0/#sec-isbigintelementtype
@(private)
is_big_item :: #force_inline proc "contextless" (item: View_Item) -> bool {
	return item >= .Big_Int64
}

// From the bits of `item_read`. All of a NaN are replaced: some would be a Value of another sort.
@(private)
item_value :: #force_inline proc "contextless" (vm: ^VM, item: View_Item, bits: u64) -> (v: Value, ok: bool) {
	if is_big_item(item) {
		return big_from_bits(vm, bits, item == .Big_Int64)
	}
	number := transmute(f64)bits
	return int_value(i32(number)) if item < .Uint32 else number_value(number), true
}

// For `item_write`. This can run a script.
@(private)
item_bits :: proc "contextless" (vm: ^VM, item: View_Item, v: Value) -> (bits: u64, ok: bool) {
	if is_big_item(item) {
		big := to_big(vm, v) or_return
		return big_low(as_big(big)), true
	}
	number := f64(as_int(v)) if is_int(v) else to_number(vm, v) or_return
	return transmute(u64)number, true
}

@(private="file")
bytes_read :: #force_inline proc "contextless" ($T: typeid, at: rawptr, swapped: bool) -> T {
	bits := intrinsics.unaligned_load((^T)(at))
	return intrinsics.byte_swap(bits) if swapped else bits
}

@(private="file")
bytes_write :: #force_inline proc "contextless" (at: rawptr, bits: $T, swapped: bool) {
	intrinsics.unaligned_store((^T)(at), intrinsics.byte_swap(bits) if swapped else bits)
}

// What an item is, whatever its sort: the bits of an f64, or a BigInt modulo 2^64
// https://262.ecma-international.org/16.0/#sec-rawbytestonumeric
@(private)
item_read :: proc "contextless" (at: rawptr, item: View_Item, swapped := false) -> u64 {
	if is_big_item(item) {
		return bytes_read(u64, at, swapped)
	}
	return transmute(u64)number_read(at, item, swapped)
}

@(private="file")
number_read :: #force_inline proc "contextless" (at: rawptr, item: View_Item, swapped: bool) -> f64 {
	#partial switch item {
	case .Int8:                  return f64((^i8)(at)^)
	case .Uint8, .Uint8_Clamped: return f64((^u8)(at)^)
	case .Int16:                 return f64(i16(bytes_read(u16, at, swapped)))
	case .Uint16:                return f64(bytes_read(u16, at, swapped))
	case .Int32:                 return f64(i32(bytes_read(u32, at, swapped)))
	case .Uint32:                return f64(bytes_read(u32, at, swapped))
	case .Float16:               return half_read(bytes_read(u16, at, swapped))
	case .Float32:               return f64(transmute(f32)bytes_read(u32, at, swapped))
	case .Float64:               return transmute(f64)bytes_read(u64, at, swapped)
	}
	return 0
}

// https://262.ecma-international.org/16.0/#sec-numerictorawbytes
@(private)
item_write :: proc "contextless" (at: rawptr, item: View_Item, bits: u64, swapped := false) {
	number := transmute(f64)bits
	switch item {
	case .Int8, .Uint8:   (^u8)(at)^ = u8(u32(wrap_i32(number)) & 0xFF)
	case .Uint8_Clamped:  (^u8)(at)^ = u8(round_even(clamp(number, 0, 255))) if number > 0 else 0
	case .Int16, .Uint16: bytes_write(at, u16(u32(wrap_i32(number)) & 0xFFFF), swapped)
	case .Int32, .Uint32: bytes_write(at, u32(wrap_i32(number)), swapped)
	case .Float16:        bytes_write(at, half_bits(number), swapped)
	case .Float32:        bytes_write(at, transmute(u32)f32(number) if number == number else 0x7FC0_0000, swapped)
	case .Float64:        bytes_write(at, bits if number == number else 0x7FF8 << 48, swapped)
	case .Big_Int64, .Big_Uint64: bytes_write(at, bits, swapped)
	}
}

// Of a number from 0 to 2^52, to the even one if it is in the middle
@(private="file")
round_even :: proc "contextless" (number: f64) -> i64 {
	whole := i64(number)
	rest := number - f64(whole)
	return whole + 1 if rest > 0.5 || rest == 0.5 && whole & 1 == 1 else whole
}

/*
IEEE 754 binary16: a sign, 5 bits of exponent and 10 of fraction. Odin's f16 would go through an f32, and round twice.
https://en.wikipedia.org/wiki/Half-precision_floating-point_format
*/
@(private)
half_bits :: proc "contextless" (number: f64) -> u16 {
	if number != number {
		return 0x7E00
	}
	bits := transmute(u64)number
	sign := u16(bits >> 63) << 15
	size := abs(number)
	if size >= 65520 { // from the middle between the largest one and what would be next
		return sign | 0x7C00
	}
	exponent := max(int(bits >> 52 & 0x7FF) - 1023, -14)
	// The fraction as a whole number. One that is rounded up to the next exponent is right as well.
	scale := transmute(f64)(u64(1023 + 10 - exponent) << 52)
	fraction := u16(round_even(size * scale))
	return sign | u16(exponent + 14) << 10 + fraction
}

@(private="file")
half_read :: proc "contextless" (bits: u16) -> f64 {
	exponent, fraction := int(bits >> 10 & 0x1F), f64(bits & 0x3FF)
	number: f64
	switch exponent {
	case 0:  number = fraction / (1 << 24)
	case 31: number = transmute(f64)u64((0x7FF0 if fraction == 0 else 0x7FF8) << 48)
	case:    number = (fraction + 1024) * transmute(f64)(u64(1023 + exponent - 25) << 52)
	}
	return -number if bits >> 15 == 1 else number
}

@(private)
half_round :: proc "contextless" (number: f64) -> f64 {
	return half_read(half_bits(number))
}

// -- DataView --
// https://262.ecma-international.org/16.0/#sec-dataview-objects

@(private="file", rodata)
DATA_GETS := [View_Item]Method {
	.Int8 = {"getInt8", data_get, 1}, .Uint8 = {"getUint8", data_get, 1}, .Uint8_Clamped = {}, .Int16 = {"getInt16", data_get, 1},
	.Uint16 = {"getUint16", data_get, 1}, .Int32 = {"getInt32", data_get, 1}, .Uint32 = {"getUint32", data_get, 1},
	.Float16 = {"getFloat16", data_get, 1}, .Float32 = {"getFloat32", data_get, 1}, .Float64 = {"getFloat64", data_get, 1},
	.Big_Int64 = {"getBigInt64", data_get, 1}, .Big_Uint64 = {"getBigUint64", data_get, 1},
}

@(private="file", rodata)
DATA_SETS := [View_Item]Method {
	.Int8 = {"setInt8", data_set, 2}, .Uint8 = {"setUint8", data_set, 2}, .Uint8_Clamped = {}, .Int16 = {"setInt16", data_set, 2},
	.Uint16 = {"setUint16", data_set, 2}, .Int32 = {"setInt32", data_set, 2}, .Uint32 = {"setUint32", data_set, 2},
	.Float16 = {"setFloat16", data_set, 2}, .Float32 = {"setFloat32", data_set, 2}, .Float64 = {"setFloat64", data_set, 2},
	.Big_Int64 = {"setBigInt64", data_set, 2}, .Big_Uint64 = {"setBigUint64", data_set, 2},
}

@(private)
data_view_setup :: proc "contextless" (vm: ^VM) -> (f: ^Function, ok: bool) {
	f = class_make(vm, "DataView", data_view_make, 1, .Data_View, nil) or_return
	proto := vm.protos[.Data_View]
	for item in View_Item {
		if item != .Uint8_Clamped {
			methods_add(vm, proto, ([^]Method)(&DATA_GETS[item])[:1], int(item)) or_return
			methods_add(vm, proto, ([^]Method)(&DATA_SETS[item])[:1], int(item)) or_return
		}
	}
	for name, i in ([?]string{"buffer", "byteLength", "byteOffset"}) {
		getter_add(vm, proto, name, data_view_get, data = i) or_return
	}
	return f, tag_add(vm, proto, "DataView")
}

// https://262.ecma-international.org/16.0/#sec-dataview-buffer-byteoffset-bytelength
@(private="file")
data_view_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor DataView requires 'new'")
	}
	if !is_object(arg(args, 0)) || as_object(args[0]).kind != .Buffer {
		return UNDEFINED, throw_type(vm, "First argument to DataView constructor must be an ArrayBuffer")
	}
	b := (^Buffer)(as_object(args[0]))
	offset := to_size(vm, arg(args, 1), "offset") or_return
	attached_check(vm, b) or_return
	if offset > int(b.length) {
		return UNDEFINED, throw_range(vm, "Start offset is outside the bounds of the buffer")
	}
	length := 0
	size := int(b.length) // only for which error it is: it is asked again below
	is_rest := arg(args, 2) == UNDEFINED
	if is_rest {
		length = size - offset
	} else {
		length = to_size(vm, args[2], "DataView length") or_return
		if offset + length > size {
			return UNDEFINED, throw_range(vm, "Invalid DataView length")
		}
	}
	proto := proto_for(vm, vm.new_target, .Data_View) or_return
	attached_check(vm, b) or_return
	is_tracking := is_rest && b.is_resizable
	if offset > int(b.length) || !is_tracking && offset + length > int(b.length) { // looked at again
		return UNDEFINED, throw_range(vm, "Invalid DataView length")
	}
	v := object_new(vm, View, .Data_View, proto)
	(v != nil) or_return
	v.buffer, v.offset, v.length, v.item, v.is_tracking = b, u32(offset), u32(0 if is_tracking else length), .Uint8, is_tracking
	return object_value(v), true
}

@(private="file")
this_data :: proc "contextless" (vm: ^VM, this: Value) -> (v: ^View, ok: bool) {
	if !is_object(this) || as_object(this).kind != .Data_View {
		return nil, throw_type(vm, "Receiver is not a DataView")
	}
	return (^View)(as_object(this)), true
}

@(private="file")
data_view_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := this_data(vm, this) or_return
	which := as_int(vm.callee.data[0])
	if which == 0 {
		return object_value(v.buffer), true
	}
	count, is_there := view_count(v)
	return count_value(count if which == 1 else int(v.offset) if is_there else 0), true
}

// Where the bytes of a number are, after everything is converted
@(private="file")
data_at :: proc "contextless" (vm: ^VM, v: ^View, index: int) -> (at: rawptr, item: View_Item, ok: bool) {
	item = View_Item(as_int(vm.callee.data[0]))
	count, is_there := view_count(v)
	if !is_there {
		return nil, item, throw_type(vm, "The DataView is outside the bounds of its buffer")
	}
	if index + 1 << ITEM_SHIFTS[item] > count {
		return nil, item, throw_range(vm, "Offset is outside the bounds of the DataView")
	}
	return &v.buffer.bytes[int(v.offset) + index], item, true
}

// https://262.ecma-international.org/16.0/#sec-getviewvalue
@(private="file")
data_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := this_data(vm, this) or_return
	index := to_size(vm, arg(args, 0), "offset") or_return
	at, item := data_at(vm, v, index) or_return
	return item_value(vm, item, item_read(at, item, !to_boolean(arg(args, 1))))
}

// https://262.ecma-international.org/16.0/#sec-setviewvalue
@(private="file")
data_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := this_data(vm, this) or_return
	mutable_check(vm, v.buffer) or_return
	index := to_size(vm, arg(args, 0), "offset") or_return
	bits := item_bits(vm, View_Item(as_int(vm.callee.data[0])), arg(args, 1)) or_return
	at, item := data_at(vm, v, index) or_return
	item_write(at, item, bits, !to_boolean(arg(args, 2)))
	return UNDEFINED, true
}