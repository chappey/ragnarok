package js

import "base:intrinsics"

// structuredClone: a copy of a value with all that is in it, where what was the same object, or a circle, is so again
// https://html.spec.whatwg.org/multipage/structured-data.html#dom-structuredclone

@(private="file", rodata)
CLONE_METHODS := [?]Method{{"structuredClone", structured_clone, 1}}

@(private)
clone_setup :: proc "contextless" (vm: ^VM) -> bool {
	return methods_add(vm, vm.global, CLONE_METHODS[:])
}

// The specification goes into each object as it finds it. Here they wait in a list, as they can be as deep as they want. Only
// getters that change other parts of the value can tell the difference.
@(private="file")
Cloner :: struct {
	vm:   ^VM,
	seen: ^Object, // its table has the copy of each object
	open: ^Array, // objects whose copies are still empty, each with its copy
}

structured_clone :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if len(args) == 0 {
		return UNDEFINED, throw_type(vm, "structuredClone needs a value")
	}
	return clone(vm, args[0], arg(args, 1))
}

// For the host, in a native: the copy is noted, so it stays until that returns.
clone :: proc "contextless" (vm: ^VM, v: Value, options := UNDEFINED) -> (result: Value, ok: bool) {
	c := Cloner{vm = vm}
	c.seen = plain_new(vm)
	(c.seen != nil) or_return
	c.open = array_new(vm)
	(c.open != nil) or_return
	moved := transfers_read(&c, options) or_return
	result = value_clone(&c, v) or_return
	mark := vm.temps_count
	for c.open.count > 0 {
		vm.temps_count = mark
		from, to := keep(vm, c.open.items[c.open.count - 2]), keep(vm, c.open.items[c.open.count - 1])
		c.open.count -= 2
		c.open.length = c.open.count
		content_clone(&c, as_object(from), as_object(to)) or_return
	}
	// The scripts are through, but may have moved one of them themselves.
	for from in moved.items[:moved.count] {
		if (^Buffer)(as_object(from)).is_detached {
			return UNDEFINED, clone_refuse(vm, "A detached ArrayBuffer")
		}
	}
	for from in moved.items[:moved.count] {
		buffer_move((^Buffer)(as_object(from)), (^Buffer)(as_object(table_find(&c.seen.table, from).value)))
	}
	return result, true
}

// The buffers that are not copied but moved. Their copies have nothing in them until all else is done.
// https://html.spec.whatwg.org/multipage/structured-data.html#structuredserializewithtransfer
@(private="file")
transfers_read :: proc "contextless" (c: ^Cloner, options: Value) -> (moved: ^Array, ok: bool) {
	vm := c.vm
	moved = array_new(vm)
	(moved != nil) or_return
	if is_nullish(options) {
		return moved, true
	}
	if !is_object(options) {
		return nil, throw_type(vm, "The options are not an object")
	}
	list := get(vm, options, key_of(vm, "transfer") or_return) or_return
	if list == UNDEFINED {
		return moved, true
	}
	iterator, next := iterator_open(vm, list) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		burn(vm, 1) or_return
		v, done := iterator_next(vm, iterator, next) or_return
		if done {
			break
		}
		array_push(vm, moved, v) or_return
	}
	for v in moved.items[:moved.count] {
		vm.temps_count = mark
		if !vm_can_detach(v) || table_find(&c.seen.table, v) != nil {
			return nil, clone_refuse(vm, "A value in the transfer list")
		}
		into := buffer_new(vm, 0) or_return
		(table_add(vm, &c.seen.table, v, object_value(into)) != nil) or_return
	}
	return moved, true
}

@(private="file")
clone_refuse :: proc "contextless" (vm: ^VM, what: string) -> bool {
	return throw_named(vm, "DataCloneError", "%s could not be cloned", what)
}

// The copy of an object is empty at first, but for what no script can see being made.
// https://html.spec.whatwg.org/multipage/structured-data.html#structuredserializeinternal
@(private="file")
value_clone :: proc "contextless" (c: ^Cloner, v: Value) -> (copy: Value, ok: bool) {
	vm := c.vm
	burn(vm, 1) or_return
	if is_symbol(v) {
		return UNDEFINED, clone_refuse(vm, "A symbol")
	}
	if !is_object(v) {
		return v, true
	}
	if entry := table_find(&c.seen.table, v); entry != nil {
		return entry.value, true
	}
	o := as_object(v)
	made: ^Object
	has_more := false
	#partial switch o.kind {
	case .Object, .Arguments:
		made = plain_new(vm)
		has_more = true
	case .Array:
		a := array_new(vm)
		(a != nil) or_return
		a.length = (^Array)(o).length
		made = a
		has_more = true
	case .Map, .Set:
		made = object_new(vm, Map, o.kind, vm.protos[.Map if o.kind == .Map else .Set])
		has_more = true
	case .Date, .Wrapper:
		primitive := (^Wrapper)(o).primitive
		if is_symbol(primitive) {
			return UNDEFINED, clone_refuse(vm, "A symbol")
		}
		proto := Proto.Date if o.kind == .Date else .String if is_string(primitive) else .Boolean if is_bool(primitive) else .Big_Int if is_big(primitive) else .Number
		w := object_new(vm, Wrapper, o.kind, vm.protos[proto])
		(w != nil) or_return
		w.primitive = primitive
		made = w
	case .Regexp:
		b := builder(vm, 16)
		for letter, flag in REGEXP_LETTERS {
			if flag in (^Regexp)(o).how {
				put_unit(&b, u16(letter))
			}
		}
		flags := builder_done(&b) or_return
		made = regexp_new(vm, as_string((^Regexp)(o).source), as_string(flags), vm.protos[.Regexp]) or_return
	case .Error:
		made = error_clone(vm, o) or_return
		has_more = true
	case .Buffer:
		b := (^Buffer)(o)
		if b.is_detached {
			return UNDEFINED, clone_refuse(vm, "A detached ArrayBuffer")
		}
		if b.is_shared {
			made = shared_again(vm, b)
			if made == nil && vm.error == .None {
				return UNDEFINED, clone_refuse(vm, "A SharedArrayBuffer that can grow")
			}
			break
		}
		if b.is_immutable { // Nobody can tell that both have the same bytes.
			into := buffer_new(vm, 0) or_return
			into.bytes, into.length, into.most, into.is_immutable = b.bytes, b.length, b.most, true
			made = into
			break
		}
		into := buffer_new(vm, int(b.length), int(b.most) if b.is_resizable else -1) or_return
		burn(vm, int(b.length) >> 8) or_return
		intrinsics.mem_copy_non_overlapping(into.bytes, b.bytes, int(b.length))
		made = into
	case .View, .Data_View:
		from := (^View)(o)
		if _, is_there := view_count(from); !is_there {
			return UNDEFINED, clone_refuse(vm, "A view outside the bounds of its buffer")
		}
		buffer := value_clone(c, object_value(from.buffer)) or_return
		v := object_new(vm, View, o.kind, vm.protos[.Data_View if o.kind == .Data_View else item_proto(from.item)])
		(v != nil) or_return
		v.buffer, v.offset, v.length = (^Buffer)(as_object(buffer)), from.offset, from.length
		v.item, v.is_tracking = from.item, from.is_tracking
		made = v
	case:
		return UNDEFINED, clone_refuse(vm, "A function" if o.kind == .Function else "An object of this class")
	}
	(made != nil) or_return
	copy = object_value(made)
	(table_add(vm, &c.seen.table, v, copy) != nil) or_return
	return copy, !has_more || array_push_all(vm, c.open, v, copy)
}
@(private="file")
content_clone :: proc "contextless" (c: ^Cloner, from, to: ^Object) -> bool {
	vm := c.vm
	mark := vm.temps_count
	#partial switch from.kind {
	case .Map, .Set:
		// What is in there now, as the name of an error can be a getter that changes this Map
		content := &(^Map)(from).content
		list := array_new(vm, int(content.live) * 2)
		(list != nil) or_return
		for entry in content.entries[:content.count] {
			if entry.key != HOLE {
				array_push_all(vm, list, entry.key, entry.value) or_return
			}
		}
		mark = vm.temps_count
		for i := u32(0); i < list.count; i += 2 {
			vm.temps_count = mark
			key := value_clone(c, list.items[i]) or_return
			value := value_clone(c, list.items[i + 1]) or_return
			map_put(vm, to, key, value) or_return
		}
		return true
	case .Error:
		key := key_of(vm, "cause") or_return
		if found, has := find_own(vm, from, key); has && .Accessor not_in found.flags {
			cause := value_clone(c, keep(vm, found.value)) or_return // as a getter in it can take it away
			(entry_add(vm, to, key, cause, HIDDEN) != nil) or_return
		}
		return true
	}
	keys := own_keys(vm, from, .Strings, true) or_return
	mark = vm.temps_count
	for i in 0 ..< keys.count {
		vm.temps_count = mark
		key := keys.items[i]
		if found, has := find_own(vm, from, key); !has || .Enumerable not_in found.flags { // a getter before took it away
			(vm.error == .None) or_return
			continue
		}
		v := get(vm, object_value(from), key) or_return
		value := value_clone(c, v) or_return
		define(vm, to, key, value) or_return
	}
	return true
}

@(private="file")
error_clone :: proc "contextless" (vm: ^VM, o: ^Object) -> (made: ^Object, ok: bool) {
	name := get_name(vm, object_value(o), .Name) or_return
	text := string_atom(vm, to_string(vm, name) or_return)
	(text != nil) or_return
	proto := Proto.Error
	// Not an AggregateError, whose list would be missing
	for which in ([?]Proto{.Type_Error, .Range_Error, .Reference_Error, .Syntax_Error, .Uri_Error, .Eval_Error}) {
		if entry := table_find(&vm.protos[which].table, vm.names[.Name]); entry != nil && entry.value == string_value(text) {
			proto = which
		}
	}
	error := error_object_new(vm, vm.protos[proto])
	(error != nil) or_return
	error.stack = get(vm, object_value(o), key_of(vm, "stack") or_return) or_return
	made = error
	if found, has := find_own(vm, o, vm.names[.Message]); has && .Accessor not_in found.flags {
		s := to_string(vm, keep(vm, found.value)) or_return
		(entry_add(vm, made, vm.names[.Message], string_value(s), HIDDEN) != nil) or_return
	}
	return made, true
}