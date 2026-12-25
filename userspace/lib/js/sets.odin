#+vet !unused-procedures
package js

import "lib:math"

// The methods of Set that take another one, or anything with a size, `has` and `keys` as it has.
// https://262.ecma-international.org/17.0/#sec-properties-of-the-set-prototype-object

@(private="file", rodata)
RELATION_METHODS := [?]Method {
	{"difference", set_difference, 1},
	{"intersection", set_intersection, 1},
	{"isDisjointFrom", set_is_disjoint, 1},
	{"isSubsetOf", set_is_subset, 1},
	{"isSupersetOf", set_is_superset, 1},
	{"symmetricDifference", set_symmetric_difference, 1},
	{"union", set_union, 1},
}

@(private)
relations_setup :: proc "contextless" (vm: ^VM) -> bool {
	return methods_add(vm, vm.protos[.Set], RELATION_METHODS[:], int(Kind.Set))
}

// What a method was called on, and the other one with what was read from it. Both are among the arguments, which keep them.
@(private="file")
Relation :: struct {
	content:   ^Table,
	other:     Value,
	has, keys: Value,
	size:      f64, // that it claims to have
}

// https://262.ecma-international.org/17.0/#sec-getsetrecord
@(private="file")
relation_begin :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (r: Relation, ok: bool) {
	r.content = this_map(vm, this) or_return
	r.other = arg(args, 0)
	if !is_object(r.other) {
		return r, throw_type(vm, "The other set is not an object")
	}
	size := get_name(vm, r.other, .Size) or_return
	r.size = to_number(vm, size) or_return
	if r.size != r.size {
		return r, throw_type(vm, "The size of the other set is not a number")
	}
	r.size = math.trunc(r.size)
	if r.size < 0 {
		return r, throw_range(vm, "The size of the other set is negative")
	}
	r.has = get_name(vm, r.other, .Has) or_return
	callable_check(vm, r.has) or_return
	r.keys = get(vm, r.other, key_of(vm, "keys") or_return) or_return
	return r, callable_check(vm, r.keys)
}

@(private="file")
relation_has :: proc "contextless" (vm: ^VM, r: Relation, key: Value) -> (has: bool, ok: bool) {
	has = to_boolean(call(vm, r.has, r.other, key) or_return)
	return has, true
}

@(private="file")
relation_keys :: proc "contextless" (vm: ^VM, r: Relation) -> (iterator, next: Value, ok: bool) {
	iterator = call(vm, r.keys, r.other) or_return
	if !is_object(iterator) {
		throw_type(vm, "The keys of the other set are not an iterator")
		return
	}
	next = iterator_direct(vm, iterator) or_return
	return iterator, next, true
}

// The next of them, in the form that this table has
@(private="file")
key_next :: proc "contextless" (vm: ^VM, iterator, next: Value, asked: ^Table) -> (key: Value, done: bool, ok: bool) {
	key, done = iterator_next(vm, iterator, next) or_return
	key = keep(vm, map_key(vm, asked, key) or_return)
	return key, done, true
}

@(private="file")
set_new :: proc "contextless" (vm: ^VM, from: ^Table = nil) -> (made: ^Map, ok: bool) {
	made = object_new(vm, Map, .Set, vm.protos[.Set])
	(made != nil) or_return
	if from != nil {
		mark := vm.temps_count
		for i in 0 ..< from.count {
			vm.temps_count = mark
			burn(vm, 1) or_return
			if key := from.entries[i].key; key != HOLE {
				map_put(vm, made, key, UNDEFINED) or_return
			}
		}
	}
	return made, true
}

// https://262.ecma-international.org/17.0/#sec-set.prototype.union
@(private="file")
set_union :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := relation_begin(vm, this, args) or_return
	iterator, next := relation_keys(vm, r) or_return
	made := set_new(vm, r.content) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		key, done := key_next(vm, iterator, next, &made.content) or_return
		if done {
			return object_value(made), true
		}
		map_put(vm, made, key, UNDEFINED) or_return
	}
}

// https://262.ecma-international.org/17.0/#sec-set.prototype.symmetricdifference
@(private="file")
set_symmetric_difference :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := relation_begin(vm, this, args) or_return
	iterator, next := relation_keys(vm, r) or_return
	made := set_new(vm, r.content) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		key, done := key_next(vm, iterator, next, r.content) or_return
		if done {
			return object_value(made), true
		}
		if table_find(r.content, key) == nil {
			map_put(vm, made, key, UNDEFINED) or_return
		} else if entry := table_find(&made.content, map_key(vm, &made.content, key) or_return); entry != nil {
			table_remove(&made.content, entry)
		}
	}
}

// https://262.ecma-international.org/17.0/#sec-set.prototype.difference
@(private="file")
set_difference :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := relation_begin(vm, this, args) or_return
	by_key := f64(r.content.live) <= r.size
	made := set_new(vm, r.content) or_return
	if by_key {
		mark := vm.temps_count
		for i in 0 ..< made.content.count { // Nothing is added to it.
			vm.temps_count = mark
			if key := made.content.entries[i].key; relation_has(vm, r, key) or_return {
				table_remove(&made.content, &made.content.entries[i])
			}
		}
		return object_value(made), true
	}
	iterator, next := relation_keys(vm, r) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		key, done := key_next(vm, iterator, next, &made.content) or_return
		if done {
			return object_value(made), true
		}
		if entry := table_find(&made.content, key); entry != nil {
			table_remove(&made.content, entry)
		}
	}
}

// https://262.ecma-international.org/17.0/#sec-set.prototype.intersection
@(private="file")
set_intersection :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := relation_begin(vm, this, args) or_return
	made := set_new(vm) or_return
	if f64(r.content.live) <= r.size {
		w: Entries
		mark := vm.temps_count
		for {
			vm.temps_count = mark
			key := entries_next(vm, r, &w) or_return
			if key == HOLE {
				return object_value(made), true
			}
			if relation_has(vm, r, key) or_return {
				map_put(vm, made, key, UNDEFINED) or_return
			}
		}
	}
	iterator, next := relation_keys(vm, r) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		key, done := key_next(vm, iterator, next, r.content) or_return
		if done {
			return object_value(made), true
		}
		if table_find(r.content, key) != nil {
			map_put(vm, made, key, UNDEFINED) or_return
		}
	}
}

// Going through a set that the other one may change in between
@(private="file")
Entries :: struct {
	index, order: u32,
}

// HOLE at the end. The key is kept, as it may be taken out of the set while it is looked at.
@(private="file")
entries_next :: proc "contextless" (vm: ^VM, r: Relation, w: ^Entries) -> (key: Value, ok: bool) {
	burn(vm, 1) or_return
	entry := table_next(vm, r.content, &w.index, &w.order)
	return keep(vm, entry.key) if entry != nil else HOLE, true
}

// Whether the other one has all of these keys, or none of them if that is what is wanted
@(private="file")
all_are :: proc "contextless" (vm: ^VM, r: Relation, wanted: bool) -> (are: bool, ok: bool) {
	w: Entries
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		key := entries_next(vm, r, &w) or_return
		if key == HOLE {
			return true, true
		}
		if (relation_has(vm, r, key) or_return) != wanted {
			return false, true
		}
	}
}

// The same with the keys of the other one, which are asked for in this one
@(private="file")
all_of_other_are :: proc "contextless" (vm: ^VM, r: Relation, wanted: bool) -> (are: bool, ok: bool) {
	iterator, next := relation_keys(vm, r) or_return
	mark := vm.temps_count
	for {
		vm.temps_count = mark
		key, done := key_next(vm, iterator, next, r.content) or_return
		if done {
			return true, true
		}
		if (table_find(r.content, key) != nil) != wanted {
			return false, iterator_close(vm, iterator)
		}
	}
}

// https://262.ecma-international.org/17.0/#sec-set.prototype.isdisjointfrom
@(private="file")
set_is_disjoint :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := relation_begin(vm, this, args) or_return
	are: bool
	if f64(r.content.live) <= r.size {
		are = all_are(vm, r, false) or_return
	} else {
		are = all_of_other_are(vm, r, false) or_return
	}
	return bool_value(are), true
}

// https://262.ecma-international.org/17.0/#sec-set.prototype.issubsetof
@(private="file")
set_is_subset :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := relation_begin(vm, this, args) or_return
	if f64(r.content.live) > r.size {
		return FALSE, true
	}
	are := all_are(vm, r, true) or_return
	return bool_value(are), true
}

// https://262.ecma-international.org/17.0/#sec-set.prototype.issupersetof
@(private="file")
set_is_superset :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	r := relation_begin(vm, this, args) or_return
	if f64(r.content.live) < r.size {
		return FALSE, true
	}
	are := all_of_other_are(vm, r, true) or_return
	return bool_value(are), true
}
