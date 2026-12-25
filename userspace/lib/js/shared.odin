#+vet !unused-procedures
package js

import "base:intrinsics"

/*
SharedArrayBuffer: a Buffer that is marked so. https://262.ecma-international.org/17.0/#sec-sharedarraybuffer-objects

Nothing takes its bytes away and it only grows, so most of what buffer.odin guards against cannot happen here. There is one
thread, and no other VM can have the same bytes.
*/

/*
Adds the name SharedArrayBuffer, which is not there otherwise, and nothing else leads to one. It is for the host to say, as a
second thread that counts in such a buffer is a clock precise enough to read what is in the caches of the processor. So
browsers only have it in pages that are kept apart from all others:
https://html.spec.whatwg.org/multipage/browsers.html#coop-same-origin-plus-coep
*/
vm_define_shared_buffer :: proc "contextless" (vm: ^VM) -> bool {
	return family_add(vm, "SharedArrayBuffer", shared_make_all)
}

@(private="file", rodata)
SHARED_METHODS := [?]Method{{"grow", shared_grow, 1}, {"slice", shared_slice, 2}}

@(private="file")
Shared_Field :: enum i32 {
	Byte_Length,
	Growable,
	Max_Byte_Length,
}

@(private="file", rodata)
SHARED_FIELDS := [Shared_Field]string{.Byte_Length = "byteLength", .Growable = "growable", .Max_Byte_Length = "maxByteLength"}

@(private="file")
shared_make_all :: proc "contextless" (vm: ^VM) -> (made: Value, ok: bool) {
	proto := plain_new(vm)
	(proto != nil) or_return
	vm.protos[.Shared_Buffer] = proto
	f := class_make(vm, "SharedArrayBuffer", shared_make, 1, .Shared_Buffer, SHARED_METHODS[:]) or_return
	vm.names[.Shared_Class] = object_value(f)
	species_add(vm, f) or_return
	for name, field in SHARED_FIELDS {
		getter_add(vm, proto, name, shared_get, data = int(field)) or_return
	}
	return object_value(f), tag_add(vm, proto, "SharedArrayBuffer")
}

@(private="file")
this_shared :: proc "contextless" (vm: ^VM, this: Value) -> (b: ^Buffer, ok: bool) {
	if !is_object(this) || as_object(this).kind != .Buffer || !(^Buffer)(as_object(this)).is_shared {
		return nil, throw_type(vm, "Receiver is not a SharedArrayBuffer")
	}
	return (^Buffer)(as_object(this)), true
}

// https://262.ecma-international.org/17.0/#sec-sharedarraybuffer-length
@(private="file")
shared_make :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if vm.new_target == UNDEFINED {
		return UNDEFINED, throw_type(vm, "Constructor SharedArrayBuffer requires 'new'")
	}
	length := to_size(vm, arg(args, 0), "array buffer length") or_return
	most := most_read(vm, arg(args, 1)) or_return
	if most >= 0 && length > most {
		return UNDEFINED, throw_range(vm, "Invalid array buffer max length")
	}
	proto := proto_for(vm, vm.new_target, .Shared_Buffer) or_return
	b := buffer_new(vm, length, most, proto) or_return
	b.is_shared = true
	return object_value(b), true
}

@(private="file")
shared_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	b := this_shared(vm, this) or_return
	switch Shared_Field(as_int(vm.callee.data[0])) {
	case .Byte_Length:     result = count_value(int(b.length))
	case .Growable:        result = bool_value(b.is_resizable)
	case .Max_Byte_Length: result = count_value(int(b.most))
	}
	return result, true
}

// https://262.ecma-international.org/17.0/#sec-sharedarraybuffer.prototype.grow
@(private="file")
shared_grow :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	b := this_shared(vm, this) or_return
	if !b.is_resizable {
		return UNDEFINED, throw_type(vm, "The SharedArrayBuffer is not growable")
	}
	length := to_size(vm, arg(args, 0), "array buffer length") or_return
	if length < int(b.length) || length > int(b.most) {
		return UNDEFINED, throw_range(vm, "Invalid array buffer length")
	}
	b.length = u32(length) // The bytes are there from the start, and 0.
	return UNDEFINED, true
}

// https://262.ecma-international.org/17.0/#sec-sharedarraybuffer.prototype.slice
@(private="file")
shared_slice :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	b := this_shared(vm, this) or_return
	length := int(b.length)
	from := to_place(vm, arg(args, 0), length, 0) or_return
	to := to_place(vm, arg(args, 1), length, length) or_return
	count := max(to - from, 0)
	class := species_of(vm, this, vm.names[.Shared_Class]) or_return
	made := construct(vm, class, {count_value(count)}, class) or_return
	into := this_shared(vm, made) or_return
	if into.bytes != nil && into.bytes == b.bytes || into == b || int(into.length) < count {
		return UNDEFINED, throw_type(vm, "The species constructor gave the wrong SharedArrayBuffer")
	}
	if count > 0 {
		burn(vm, count >> 8) or_return
		intrinsics.mem_copy_non_overlapping(into.bytes, b.bytes[from:], count)
	}
	return made, true
}

// For structuredClone: another one with the same bytes. Nil if it can grow, as each notes for itself how long it is, or if
// there is no memory.
// https://html.spec.whatwg.org/multipage/structured-data.html#structuredserializeinternal
@(private)
shared_again :: proc "contextless" (vm: ^VM, b: ^Buffer) -> ^Buffer {
	if b.is_resizable {
		return nil
	}
	made := object_new(vm, Buffer, .Buffer, vm.protos[.Shared_Buffer])
	if made != nil {
		made.bytes, made.length, made.most, made.is_shared = b.bytes, b.length, b.most, true
	}
	return made
}