#+vet !unused-procedures
package js

/*
Private names, such as #x, of ES2022: https://262.ecma-international.org/13.0/#sec-private-names

One is a symbol that is made each time the class is, in a variable that only code in the class can name. So what it leads to
is an entry in the table of the object like any other, which all that shows the keys of an object leaves out.
*/

@(private)
private_new :: proc "contextless" (vm: ^VM, description: Value) -> (name: Value, ok: bool) {
	s := (^Symbol)(block_new(vm, .Symbol, size_of(Symbol)))
	(s != nil) or_return
	s.description = description
	s.flags += {.Private}
	return pointer_value(.Symbol, s), true
}

@(private="file")
private_find :: proc "contextless" (vm: ^VM, from, name: Value, what: string) -> (entry: ^Entry, ok: bool) {
	entry = table_find(&as_object(from).table, name) if is_object(from) else nil
	if entry == nil {
		buffer: [64]u8
		throw_type(vm, "Cannot %s private member %s of an object whose class did not declare it", what, key_text(name, buffer[:]))
	}
	return entry, entry != nil
}

// https://262.ecma-international.org/13.0/#sec-privateget
@(private)
private_get :: proc "contextless" (vm: ^VM, from, name: Value, hint: ^u32) -> (value: Value, ok: bool) {
	entry := private_find(vm, from, name, "read") or_return
	if .Accessor not_in entry.flags {
		hint^ = u32((uintptr(entry) - uintptr(as_object(from).table.entries)) / size_of(Entry))
		return entry.value, true
	}
	getter := (^Accessor)(as_pointer(entry.value)).get
	if getter == UNDEFINED {
		buffer: [64]u8
		return UNDEFINED, throw_type(vm, "'%s' was defined without a getter", key_text(name, buffer[:]))
	}
	return call(vm, getter, from)
}

// https://262.ecma-international.org/13.0/#sec-privateset
@(private)
private_set :: proc "contextless" (vm: ^VM, to, name, value: Value) -> bool {
	entry := private_find(vm, to, name, "write") or_return
	buffer: [64]u8
	if .Accessor in entry.flags {
		setter := (^Accessor)(as_pointer(entry.value)).set
		if setter == UNDEFINED {
			return throw_type(vm, "'%s' was defined without a setter", key_text(name, buffer[:]))
		}
		call(vm, setter, to, value) or_return
		return true
	}
	if .Writable not_in entry.flags {
		return throw_type(vm, "Private method '%s' is not writable", key_text(name, buffer[:]))
	}
	entry.value = value
	return true
}

// https://262.ecma-international.org/13.0/#sec-privatefieldadd and #sec-privatemethodoraccessoradd. An object can get here
// twice, if the constructor above returns one that it has returned before.
@(private)
private_define :: proc "contextless" (vm: ^VM, o: ^Object, name, value: Value, how: bit_set[Method_Flag; u8]) -> bool {
	is_accessor := how & {.Getter, .Setter} != {}
	entry := table_find(&o.table, name)
	accessor: ^Accessor
	if entry != nil && is_accessor && .Accessor in entry.flags {
		accessor = (^Accessor)(as_pointer(entry.value))
		if (accessor.get if .Getter in how else accessor.set) != UNDEFINED {
			accessor = nil
		}
	}
	if entry != nil && accessor == nil {
		buffer: [64]u8
		return throw_type(vm, "Cannot initialize %s twice on the same object", key_text(name, buffer[:]))
	}
	if entry == nil && .Closed in o.flags { // since the 2025 meetings: https://github.com/tc39/proposal-nonextensible-applies-to-private
		return throw_type(vm, "Cannot define private field on a non-extensible object")
	}
	if !is_accessor {
		return entry_add(vm, o, name, value, {} if .Fixed in how else {.Writable}) != nil
	}
	if accessor == nil {
		accessor = (^Accessor)(block_new(vm, .Accessor, size_of(Accessor)))
		(accessor != nil) or_return
		(entry_add(vm, o, name, pointer_value(.Internal, accessor), {.Accessor}) != nil) or_return
	}
	if .Getter in how {
		accessor.get = value
	} else {
		accessor.set = value
	}
	return true
}

// For the program around: what it keeps at an object, where no script sees it. `name` is from `hidden_name`, and has to be
// marked by whoever has it.

hidden_name :: proc "contextless" (vm: ^VM) -> (name: Value, ok: bool) {
	return private_new(vm, UNDEFINED)
}

hidden_get :: proc "contextless" (o: ^Object, name: Value) -> Value {
	entry := table_find(&o.table, name)
	return entry.value if entry != nil else UNDEFINED
}

hidden_set :: proc "contextless" (vm: ^VM, o: ^Object, name, value: Value) -> bool {
	if entry := table_find(&o.table, name); entry != nil {
		entry.value = value
		return true
	}
	return entry_add(vm, o, name, value, {.Writable}) != nil
}
