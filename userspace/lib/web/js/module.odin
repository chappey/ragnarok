#+vet !unused-procedures
package js

import "base:intrinsics"

/*
Modules: https://262.ecma-international.org/16.0/#sec-modules, with `await` outside of functions.

The host finds them and fetches their text, as only it knows what an address is. What it does for a page:

	`vm_module_read` for the first one. That runs nothing. It says what is wrong with the text, as `vm_eval` does.
	`vm_module_request` for each of the others that it asks for. The host finds out which module that is, reads it if it has not
	yet, and tells it with `vm_module_set_request`. They may ask for each other in a circle.
	`vm_module_run` for the first one, once all are there. It puts them together and runs those that did not run yet.

If a text cannot be fetched or read, the host does not run what asks for it, and nothing of all that runs. If a module asks for
a name that another does not export, `vm_module_run` finds out before anything runs, and its promise is rejected with a
SyntaxError. `vm_error_place` says where an error was made.

A Module_Id is a number and never a pointer. The VM keeps the module for it until `vm_module_release`. After that it is there for as
long as something else needs it: another module that asks for it, a function in it that somebody has, or an `await` in it that goes
on later. So the host can release all of them right after it has run them, or keep them to give the same one again.

`import defer * as` and `import.defer()` give another namespace object, which runs the module once somebody asks it for a property:
https://tc39.es/proposal-defer-import-eval/. The host notices nothing of that. It fetches and reads such a module as any other. If the
same one is asked for in both ways, these are two requests with the same text.

`import source x` and `import.source()` ask for an object that stands for the text of a module, which neither links nor runs it:
https://tc39.es/proposal-source-phase-imports/. No script has one, and there are no other modules here, so both give a SyntaxError.

`with {type: "css"}` and `with {type: "text"}` ask for something else than a script, and `Module_Request.type` and `vm_import_type` say so. The
host makes what it is, and `vm_module_value` a module around that. The same text asked for as two types is two requests. (Limit: `json` is
refused, as one that is no script was.)

Nothing here follows the modules by calling itself, as there can be thousands in a row: each has fields that lead the way back.
*/

Module_Id :: distinct u32 // 0: none. The upper half says which one it is of those that had the same place

@(private)
Module_State :: enum u8 {
	Unlinked,
	Linking,
	Linked, // Its functions and variables are there.
	Evaluating,
	Evaluating_Async, // it waits for itself or for another one
	Evaluated, // or something was thrown
}

// What somebody wants of a module
@(private)
Import_Phase :: enum u8 {
	Evaluation,
	Defer,
	Source,
}

// What a module is, by its import attribute `type`. https://html.spec.whatwg.org/multipage/webappapis.html#module-type-from-module-request
Module_Type :: enum u8 {
	Script,
	Css,
	Text,
	Other, // nobody knows it, so nothing can be imported as one
}

// What a module of a value has as its text
@(private="file")
VALUE_SOURCE :: "export default import.meta.value"

// https://262.ecma-international.org/16.0/#sec-source-text-module-records. It is its namespace object as well: `import * as` gives it.
// Its properties are there once somebody needs them, and are Accessors for whoever does not ask the kind, though each is a Cell.
Module :: struct {
	using object:  Object,
	source:        ^Source, // or nil if it is no script
	function:      ^Function, // all of its text, until it is linked
	body:          ^Coroutine, // that, stopped once its variables and functions are there, until it runs
	requests:      [^]Requested,
	imports:       [^]Imported, // which are the variables that its function has from outside, in this order
	exports:       [^]Exported,
	stars:         [^]u32, // requests of which it exports all
	cells:         [^]^Cell, // its own variables that it exports
	index:         Name_Map, // of `exports`, if there are more than a few
	itself:        ^Cell, // for those that import all of it, or nil
	deferred:      ^Cell, // the same for `import defer`, with a Module that has nothing but its properties and `defers`
	defers:        ^Module, // in that one: which it runs
	needs:         ^Array, // while it is run: the modules that come before it, or nil if these are the ones of `requests`
	request_count: u32,
	import_count:  u32,
	export_count:  u32,
	star_count:    u32,
	cell_count:    u32,
	state:         Module_State,
	has_await:     bool, // outside of its functions
	has_deferred:  bool, // requests
	is_named:      bool, // its properties are there
	is_broken:     bool, // it cannot be linked, and `error` says why
	has_error:     bool, // what it has thrown, or one that it needs, is in `error`
	fatal:         Error, // instead of that, if it was ended
	error:         Value,
	promise:       ^Promise, // for whoever runs it
	meta:          ^Object, // `import.meta`, or nil until it is asked for
	// While modules are gone through
	above:         ^Module, // the one that led here
	later:         ^Module, // the next one in a list
	below:         ^Module, // the one before in the stack of those that are evaluated
	next:          u32, // the request or parent to look at
	stamp:         u32, // `VM.module_stamp` when it was seen last
	seen_name:     Value, // and for which name
	order:         u32, // when it was reached
	ancestor:      u32, // the least `order` that it leads to
	// Of those that wait
	pending:       u32, // so many that it needs are not through
	async_order:   u32, // when it began to wait: 0 if it does not, ORDER_DONE if it is through
	root:          ^Module, // of the circle that it is in
	parents:       ^Array, // those that wait for it, or nil
}

@(private="file")
ORDER_DONE :: max(u32)

@(private)
Requested :: struct {
	specifier: Value, // as it is in the text
	module:    ^Module, // or nil until the host says which
	at:        u32, // in the source
	phase:     Import_Phase,
	type:      Module_Type,
}

@(private)
Imported :: struct {
	name:    Value, // in the other module, or HOLE for all of it, or for its source
	request: u32,
	at:      u32,
}

@(private)
Exported :: struct {
	name:    Value,
	from:    Value, // what it is called in the other module, or HOLE for all of that
	request: u32, // or OWN
	using _: struct #raw_union {
		at:   u32, // in the source
		cell: u32, // if it is its own
	},
}

@(private)
OWN :: max(u32)

// -- For the host --

MODULES_MOST :: 2048 // our choice, for a start

/*
Reads the text of a module, which runs nothing. The error is a SyntaxError in `VM.exception`, as from `vm_eval`, a RangeError if the host has
`VM.modules_most` already, or one of memory and fuel. `name` and `line` are for errors.
*/
vm_module_read :: proc "contextless" (vm: ^VM, source: string, name := "", line: u32 = 1, owner: u32 = 0) -> (module: Module_Id, error: Error) {
	enter(vm)
	temps := vm.temps_count
	module, _ = module_make(vm, source, name, line, owner)
	_, error = leave(vm, temps)
	return module if error == .None else 0, error
}

@(private="file")
module_make :: proc "contextless" (vm: ^VM, source, name: string, line, owner: u32) -> (module: Module_Id, ok: bool) {
	m := object_new(vm, Module, .Module, nil)
	(m != nil) or_return
	m.function = function_from_source(vm, source, name, line, .Module, module = m, owner = owner)
	(m.function != nil) or_return
	id := handle_add(vm, &vm.modules, object_value(m), int(vm.modules_most), "Too many modules") or_return
	return Module_Id(id), true
}

// A module that exports a value as `default`, and nothing else. Only its own text can see its `import.meta`, where that waits until it runs.
// https://262.ecma-international.org/16.0/#sec-create-default-export-synthetic-module
vm_module_value :: proc "contextless" (vm: ^VM, value: Value, name := "") -> (module: Module_Id, error: Error) {
	enter(vm)
	temps := vm.temps_count
	keep(vm, value)
	if meta := object_new(vm, Object, .Object, nil); meta != nil && entry_add(vm, meta, vm.names[.Value], value, PLAIN) != nil {
		if id, ok := module_make(vm, VALUE_SOURCE, name, 1, 0); ok {
			module, module_at(vm, id).meta = id, meta
		}
	}
	_, error = leave(vm, temps)
	return module if error == .None else 0, error
}

// What an `import()` wants its module to be
vm_import_type :: proc "contextless" (promise: Value) -> Module_Type {
	return (^Promise)(as_object(promise)).type
}

// The type that a name stands for, and false if it is one that is refused like an attribute that nobody knows.
@(private)
module_type_of :: proc "contextless" (name: ^String) -> (type: Module_Type, ok: bool) {
	buffer: [32]u8
	if name.length > 8 {
		return .Other, true
	}
	switch string_text(name, buffer[:]) {
	case "css":  return .Css, true
	case "text": return .Text, true
	case "json": return .Other, false
	}
	return .Other, true
}

// One of the others that a module asks for. Each is there once for each phase and type that it is asked for in, in the order of the text.
Module_Request :: struct {
	specifier:    Value, // a string
	line, column: u32,
	type:         Module_Type,
}

vm_module_request_count :: proc "contextless" (vm: ^VM, module: Module_Id) -> int {
	m := module_at(vm, module)
	return int(m.request_count) if m != nil else 0
}

vm_module_request :: proc "contextless" (vm: ^VM, module: Module_Id, #any_int index: int) -> (request: Module_Request) {
	if m := module_at(vm, module); m != nil && index >= 0 && index < int(m.request_count) {
		r := m.requests[index]
		request.specifier, request.type = r.specifier, r.type
		request.line, request.column = place_find(vm, {m.source, r.at})
	}
	return
}

// Says which module it is. False if there is none of these, or it is too late.
vm_module_set_request :: proc "contextless" (vm: ^VM, module: Module_Id, #any_int index: int, requested: Module_Id) -> bool {
	m, to := module_at(vm, module), module_at(vm, requested)
	if m == nil || to == nil || index < 0 || index >= int(m.request_count) || m.state != .Unlinked {
		return false
	}
	m.requests[index].module = to
	m.is_broken, m.error = false, UNDEFINED
	return true
}

/*
Runs a module and all that it needs, each of them once, however often this is called. The promise is fulfilled when the last one is
through, which can be at once, and rejected with what the first one has thrown: `vm_promise_look` says. The same error comes again
each time. It counts as handled, so `vm_rejection_next` does not tell the host what it has here.

The error is only for lack of fuel or memory. A module that ran then does not go on, and all that need it are rejected the next
time. If they were only being put together, that begins again.

If a script runs already, this waits for its end, as all that is in a job.
*/
vm_module_run :: proc "contextless" (vm: ^VM, module: Module_Id) -> (promise: Value, error: Error) {
	enter(vm)
	temps := vm.temps_count
	p: ^Promise
	if m := module_at(vm, module); m == nil {
		throw_type(vm, "There is no such module")
	} else {
		keep(vm, object_value(m))
		p = module_begin(vm, m) if vm.depth == 0 else module_put_off(vm, m)
	}
	if vm.error == .Thrown {
		if e, ok := exception_take(vm); ok {
			p, _ = promise_rejected(vm, e)
		}
	}
	return leave(vm, temps, object_value(p) if p != nil else UNDEFINED)
}

/*
Runs a module that a script has asked for with `import()`, and all that it needs. The promise that the script has gets its namespace
object, or what was thrown. After `import.defer()` only that runs which cannot wait until the script needs it.
https://262.ecma-international.org/16.0/#sec-ContinueDynamicImport
*/
vm_import_run :: proc "contextless" (vm: ^VM, module: Module_Id, promise: Value) -> (error: Error) {
	enter(vm)
	temps := vm.temps_count
	keep(vm, promise)
	if m := module_at(vm, module); m != nil {
		keep(vm, object_value(m))
		p := (^Promise)(as_object(promise))
		switch p.phase {
		case .Evaluation:
			if made := module_begin(vm, m); made != nil {
				keep(vm, object_value(made))
				if done, ok := native_with(vm, import_done, 1, object_value(m)); ok {
					promise_wait(vm, made, done, UNDEFINED, p)
				}
			}
		case .Defer: import_defer(vm, m, p)
		case .Source:
			buffer: [128]u8
			throw_error(vm, .Syntax_Error, SOURCE_WHY, string_text(as_string(m.source.name), buffer[:]))
			if why, ok := exception_take(vm); ok {
				promise_reject(vm, p, why)
			}
		}
	}
	_, error = leave(vm, temps)
	return
}

// It could not be fetched or read. Without a reason it says that alone, and which one did not come if there is an `address`.
vm_import_fail :: proc "contextless" (vm: ^VM, promise: Value, reason := UNDEFINED, address := "") -> (error: Error) {
	enter(vm)
	temps := vm.temps_count
	keep(vm, promise)
	keep(vm, reason)
	reason := reason
	if reason == UNDEFINED {
		throw_type(vm, "Failed to fetch dynamically imported module%s%s", ": " if address != "" else "", address)
		reason, _ = exception_take(vm)
	}
	if vm.error == .None {
		promise_reject(vm, (^Promise)(as_object(promise)), reason)
	}
	_, error = leave(vm, temps)
	return
}

@(private="file")
import_done :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	result = vm.callee.data[0]
	if m := (^Module)(as_object(result)); !m.is_named {
		return namespace_ready(vm, m, false)
	}
	return result, true
}

// Runs what has an `await` outside of functions, with all that it needs: whoever asks for a property later on cannot wait for that.
// https://tc39.es/proposal-defer-import-eval/#sec-ContinueDynamicImport
@(private="file")
import_defer :: proc "contextless" (vm: ^VM, m: ^Module, promise: ^Promise) -> bool {
	if !module_prepare(vm, m) {
		error := exception_take(vm) or_return
		return promise_reject(vm, promise, error)
	}
	namespace := namespace_ready(vm, m, true) or_return
	list := array_new(vm)
	(list != nil) or_return
	vm.module_stamp += 1
	_ = deferred_walk(vm, m, list) or_return
	if list.count == 0 {
		return promise_resolve(vm, promise, namespace)
	}
	all := promise_new(vm)
	(all != nil) or_return
	state := array_of(vm, object_value(all), int_value(i32(list.count)))
	(state != nil) or_return
	settled := native_with(vm, import_settled, 2, object_value(state)) or_return
	done := native_with(vm, import_done, 1, namespace) or_return
	promise_wait(vm, all, done, UNDEFINED, promise) or_return
	mark := vm.temps_count
	for v in list.items[:list.count] {
		vm.temps_count = mark
		one := module_evaluate(vm, (^Module)(as_object(v)))
		(one != nil) or_return
		promise_wait(vm, one, UNDEFINED, UNDEFINED, as_object(settled)) or_return
	}
	return true
}

// One of those that `import_defer` waits for is through: the first that has thrown decides, or else the last one.
// https://tc39.es/proposal-defer-import-eval/#sec-safe-perform-promise-all
@(private="file")
import_settled :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	state := (^Array)(as_object(vm.callee.data[0]))
	all := (^Promise)(as_object(state.items[0]))
	if arg(args, 1) != TRUE {
		return UNDEFINED, promise_reject(vm, all, arg(args, 0))
	}
	left := as_int(state.items[1]) - 1
	state.items[1] = int_value(left)
	return UNDEFINED, left > 0 || promise_resolve(vm, all, UNDEFINED)
}

// https://262.ecma-international.org/16.0/#sec-evaluate-import-call. nil if it throws, which only what ends the script does.
@(private)
import_begin :: proc "contextless" (vm: ^VM, source: ^Source, specifier, options: Value, phase: Import_Phase) -> ^Promise {
	p := promise_new(vm)
	if p == nil {
		return nil
	}
	p.phase = phase
	ask :: proc "contextless" (vm: ^VM, source: ^Source, p: ^Promise, specifier, options: Value) -> bool {
		s := to_string(vm, specifier) or_return
		keep(vm, string_value(s))
		if options != UNDEFINED {
			if !is_object(options) {
				return throw_type(vm, "The second argument of import() must be an object")
			}
			with := get(vm, options, key_of(vm, "with") or_return) or_return
			if with != UNDEFINED {
				if !is_object(with) {
					return throw_type(vm, "The 'with' of import() must be an object")
				}
				p.type = attributes_read(vm, with) or_return
			}
		}
		if vm.on_import == nil {
			return throw_type(vm, "import() is not possible here")
		}
		return vm.on_import(vm, vm.import_user_ptr, source.name, source.owner, string_value(s), object_value(p))
	}
	if !ask(vm, source, p, specifier, options) {
		error, ok := exception_take(vm)
		if !ok || !promise_reject(vm, p, error) {
			return nil
		}
	}
	return p
}

// What the object in `with` of an `import()` says. https://262.ecma-international.org/16.0/#sec-evaluate-import-call step 11
@(private="file")
attributes_read :: proc "contextless" (vm: ^VM, with: Value) -> (type: Module_Type, ok: bool) {
	keys := own_keys(vm, as_object(with), .Strings) or_return
	keep(vm, object_value(keys))
	name := key_of(vm, "type") or_return
	is_known := true
	for key in keys.items[:keys.count] {
		value := get(vm, with, key) or_return
		if !is_string(value) {
			return .Other, throw_type(vm, "The value of an import attribute must be a string")
		}
		if key != name {
			is_known = false
			continue
		}
		may_be: bool
		type, may_be = module_type_of(as_string(value))
		is_known &&= may_be && type != .Other
	}
	return type, is_known || throw_type(vm, "These import attributes are not supported")
}

// https://262.ecma-international.org/16.0/#sec-meta-properties-runtime-semantics-evaluation, with
// https://html.spec.whatwg.org/multipage/webappapis.html#hostgetimportmetaproperties: `url` is the name that the host gave.
@(private)
import_meta :: proc "contextless" (vm: ^VM, source: ^Source) -> ^Object {
	m := source.module
	if m.meta == nil {
		o := object_new(vm, Object, .Object, nil)
		if o == nil {
			return nil
		}
		if key, ok := key_of(vm, "url"); !ok || entry_add(vm, o, key, source.name, PLAIN) == nil {
			return nil
		}
		m.meta = o
	}
	return m.meta
}

/*
The class above all that `import source` can give, which no global name leads to: a host with modules that have a source object puts the
class of these below it. It is made when it is asked for first.
https://tc39.es/proposal-source-phase-imports/#sec-%25abstractmodulesource%25-intrinsic-object
*/
vm_module_source_class :: proc "contextless" (vm: ^VM) -> (class: Value, error: Error) {
	make :: proc "contextless" (vm: ^VM) -> bool {
		proto := plain_new(vm)
		(proto != nil) or_return
		vm.protos[.Module_Source] = proto
		f := class_make(vm, "AbstractModuleSource", module_source_refuse, 0, .Module_Source, nil) or_return
		keep(vm, object_value(f))
		tag := native_new(vm, vm.names[.To_String_Tag], nothing, 0) // what an object that is no source gets, and there are no others
		(tag != nil) or_return
		tag.prefix = .Get
		define_accessor(vm, proto, vm.names[.To_String_Tag], object_value(tag), UNDEFINED, {.Configurable}) or_return
		vm.names[.Module_Source_Class] = object_value(f)
		return true
	}
	enter(vm)
	temps := vm.temps_count
	if vm.names[.Module_Source_Class] == UNDEFINED {
		make(vm)
	}
	return leave(vm, temps, vm.names[.Module_Source_Class])
}

@(private="file")
module_source_refuse :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return UNDEFINED, throw_type(vm, "Abstract class AbstractModuleSource not directly constructable")
}

// The host does not need it any more.
vm_module_release :: proc "contextless" (vm: ^VM, module: Module_Id) {
	handle_drop(vm.modules, u32(module))
}

// What a promise is by now, without running anything. Of any other value it says that this is its own result.
vm_promise_look :: proc "contextless" (vm: ^VM, promise: Value) -> (state: Promise_State, value: Value) {
	if !is_object(promise) || as_object(promise).kind != .Promise {
		return .Fulfilled, promise
	}
	p := (^Promise)(as_object(promise))
	return p.state, p.value
}

// Where an error was made: the name of the script, which may be put into the buffer, line and column. All of it is empty for
// what is no error, or if nobody knows. For what a promise was rejected with, as `vm_error_name` is only for what ends a call.
vm_error_place :: proc "contextless" (vm: ^VM, error: Value, buffer: []u8) -> (name: string, line, column: u32) {
	if !is_object(error) || as_object(error).kind != .Error {
		return
	}
	e := (^Error_Object)(as_object(error))
	if e.steps == 0 || e.trace[0].source == nil {
		return
	}
	line, column = place_find(vm, e.trace[0])
	return string_text(as_string(e.trace[0].source.name), buffer), line, column
}

// -- Numbers for the host --

@(private="file")
HANDLE_VALUES :: 2 // what it stands for, and how often its place was taken

// A number that stands for a value and keeps it, until it is dropped.
@(private)
handle_add :: proc "contextless" (vm: ^VM, list: ^^Array, value: Value, most: int, why: string) -> (id: u32, ok: bool) {
	if list^ == nil {
		list^ = array_new(vm)
		(list^ != nil) or_return
	}
	a := list^
	at := 0
	for at < int(a.count) && a.items[at] != HOLE {
		at += HANDLE_VALUES
	}
	index := at / HANDLE_VALUES
	if index >= min(most, 0xFFFF) {
		return 0, throw_range(vm, why)
	}
	if at == int(a.count) {
		array_push_all(vm, a, HOLE, int_value(0)) or_return
	}
	turn := (as_int(a.items[at + 1]) + 1) & 0xFFFF
	a.items[at], a.items[at + 1] = value, int_value(turn)
	return u32(turn) << 16 | u32(index + 1), true
}

@(private="file")
handle_find :: proc "contextless" (a: ^Array, id: u32) -> (at: int, ok: bool) {
	at = (int(id & 0xFFFF) - 1) * HANDLE_VALUES
	if a == nil || at < 0 || at >= int(a.count) {
		return
	}
	return at, a.items[at] != HOLE && u32(as_int(a.items[at + 1])) == id >> 16
}

@(private)
handle_at :: proc "contextless" (a: ^Array, id: u32) -> Value {
	at, ok := handle_find(a, id)
	return a.items[at] if ok else HOLE
}

@(private)
handle_drop :: proc "contextless" (a: ^Array, id: u32) {
	if at, ok := handle_find(a, id); ok {
		a.items[at] = HOLE
	}
}

@(private)
module_at :: proc "contextless" (vm: ^VM, id: Module_Id) -> ^Module {
	v := handle_at(vm.modules, u32(id))
	return (^Module)(as_object(v)) if v != HOLE else nil
}

// -- Linking --

@(private="file")
Linker :: struct {
	vm:     ^VM,
	work:   ^Array, // modules, each with a name that is looked for
	seen:   ^Array, // the same, of those that were
	naming: ^Array, // modules whose properties somebody will need
}

@(private="file")
linker_make :: proc "contextless" (vm: ^VM) -> (l: Linker, ok: bool) {
	l = {vm, array_new(vm), array_new(vm), array_new(vm)}
	return l, l.work != nil && l.seen != nil && l.naming != nil
}

/*
Finds what each module imports, and makes the variables and functions of all. Nothing of a script runs. If something is missing, all
are as before.
https://262.ecma-international.org/16.0/#sec-moduledeclarationlinking
*/
@(private="file")
module_link :: proc "contextless" (vm: ^VM, root: ^Module) -> bool {
	if root.state != .Unlinked {
		return true
	}
	l := linker_make(vm) or_return
	mark := vm.temps_count
	ok := true
	first, last: ^Module // so that each comes after those that it needs
	root.state, root.next, root.above = .Linking, 0, nil
	at := root
	for at != nil && ok {
		if at.next < at.request_count {
			r := &at.requests[at.next]
			at.next += 1
			if ok = burn(vm, 1); !ok {
				break
			}
			if r.module == nil {
				buffer: [128]u8
				ok = throw_at(vm, {at.source, r.at}, .Type_Error, "Failed to load module '%s'", string_text(as_string(r.specifier), buffer[:]))
			} else if r.module.state == .Unlinked && r.phase != .Source {
				r.module.state, r.module.next, r.module.above = .Linking, 0, at
				at = r.module
			}
			continue
		}
		at.later = nil
		if last == nil {
			first = at
		} else {
			last.later = at
		}
		last = at
		at = at.above
		last.above = nil
	}
	for m := first; m != nil && ok; m = m.later {
		vm.temps_count = mark
		ok = cells_make(vm, m)
	}
	for m := first; m != nil && ok; m = m.later {
		vm.temps_count = mark
		ok = module_bind(&l, m)
	}
	vm.temps_count = mark
	ok = ok && names_make_all(&l)
	for m := first; m != nil && ok; m = m.later {
		vm.temps_count = mark
		body: Value
		if body, ok = call(vm, object_value(m.function), UNDEFINED); ok { // as far as Start_Generator
			m.body = (^Coroutine)(as_object(body))
		}
	}
	for at != nil {
		above := at.above
		at.state, at.above = .Unlinked, nil
		at = above
	}
	for m := first; m != nil; {
		later := m.later
		m.later = nil
		if ok {
			raw_free(vm, m.imports)
			m.state, m.function, m.imports, m.import_count = .Linked, nil, nil, 0
		} else {
			m.state, m.body = .Unlinked, nil
		}
		m = later
	}
	return ok
}

// The variables that a module exports, before there is anything in them. Others can take them from here, also in a circle.
@(private="file")
cells_make :: proc "contextless" (vm: ^VM, m: ^Module) -> bool {
	cells := raw_new(vm, ^Cell, int(m.cell_count))
	(cells != nil) or_return
	m.cells = cells
	m.is_named = false // or the properties would stay those of a try before, which has failed later on
	if m.deferred != nil {
		(^Module)(as_object(m.deferred.closed)).is_named = false
	}
	mark := vm.temps_count
	for i in 0 ..< m.cell_count {
		vm.temps_count = mark
		cells[i] = cell_new(vm, HOLE)
		(cells[i] != nil) or_return
	}
	return burn(vm, int(m.cell_count) >> 2)
}

// One that is on no stack
@(private)
cell_new :: proc "contextless" (vm: ^VM, value: Value) -> ^Cell {
	cell := (^Cell)(block_new(vm, .Cell, size_of(Cell)))
	if cell != nil {
		cell.at, cell.closed = &cell.closed, value
	}
	return cell
}

// https://262.ecma-international.org/16.0/#sec-source-text-module-record-initialize-environment steps 1 to 7
@(private="file")
module_bind :: proc "contextless" (l: ^Linker, m: ^Module) -> bool {
	vm := l.vm
	mark := vm.temps_count
	for i in 0 ..< m.export_count {
		vm.temps_count = mark
		if e := m.exports[i]; e.request != OWN && e.from != HOLE {
			_ = export_need(l, m, m, e.name, m.requests[e.request], e.at) or_return
		}
	}
	if m.import_count == 0 {
		return true
	}
	f := m.function
	cells := raw_new(vm, ^Cell, int(m.import_count))
	(cells != nil) or_return
	f.cells, f.code.capture_count = cells, m.import_count // So many are marked. It is the only function with this code.
	mark = vm.temps_count
	for i in 0 ..< m.import_count {
		vm.temps_count = mark
		each := m.imports[i]
		r := m.requests[each.request]
		switch {
		case r.phase == .Source: return source_refuse(vm, m, r) // So nothing that is linked has such a request.
		case each.name == HOLE:  cells[i] = module_itself(l, r.module, r.phase == .Defer) or_return
		case:                    cells[i] = export_need(l, m, r.module, each.name, r, each.at) or_return
		}
	}
	return true
}

@(private="file")
SOURCE_WHY :: "There is no source object for the module '%s'"

// https://tc39.es/proposal-source-phase-imports/#sec-source-text-module-record-getmodulesource
@(private="file")
source_refuse :: proc "contextless" (vm: ^VM, m: ^Module, r: Requested) -> bool {
	buffer: [128]u8
	return throw_at(vm, {m.source, r.at}, .Syntax_Error, SOURCE_WHY, string_text(as_string(r.specifier), buffer[:]))
}

// What `from` exports under a name that a module needs, or a SyntaxError at the place where that says so
@(private="file")
export_need :: proc "contextless" (l: ^Linker, m, from: ^Module, name: Value, r: Requested, at: u32) -> (cell: ^Cell, ok: bool) {
	is_ambiguous: bool
	cell, is_ambiguous = export_resolve(l, from, name) or_return
	if cell != nil && !is_ambiguous {
		return cell, true
	}
	buffers: [2][80]u8
	specifier, text := string_text(as_string(r.specifier), buffers[0][:]), key_text(name, buffers[1][:])
	why := "The requested module '%s' contains conflicting star exports for name '%s'" if is_ambiguous else "The requested module '%s' does not provide an export named '%s'"
	return nil, throw_at(l.vm, {m.source, at}, .Syntax_Error, why, specifier, text)
}

@(private="file")
export_find :: proc "contextless" (vm: ^VM, m: ^Module, name: Value) -> ^Exported {
	if m.index.size > 0 {
		at := name_at(vm, &m.index, name)
		return &m.exports[at^] if at != nil else nil
	}
	for &e in m.exports[:m.export_count] {
		if e.name == name {
			return &e
		}
	}
	return nil
}

/*
The variable that a module exports under a name, or nil. A name leads to one other place at most, but `export *` to many, which all have to
agree. A place that was seen gives nothing the second time.
https://262.ecma-international.org/16.0/#sec-resolveexport
*/
@(private="file")
export_resolve :: proc "contextless" (l: ^Linker, from: ^Module, name: Value) -> (cell: ^Cell, is_ambiguous: bool, ok: bool) {
	vm := l.vm
	vm.module_stamp += 1
	stamp := vm.module_stamp
	l.work.count, l.work.length, l.seen.count, l.seen.length = 0, 0, 0, 0
	array_push_all(vm, l.work, object_value(from), name) or_return
	next: for l.work.count > 0 {
		burn(vm, 1) or_return
		m, key := (^Module)(as_object(l.work.items[l.work.count - 2])), l.work.items[l.work.count - 1]
		l.work.count -= 2
		l.work.length = l.work.count
		if m.stamp == stamp {
			if m.seen_name == key {
				continue
			}
			burn(vm, int(l.seen.count) >> 4) or_return
			for i := 0; i < int(l.seen.count); i += 2 {
				if l.seen.items[i] == object_value(m) && l.seen.items[i + 1] == key {
					continue next
				}
			}
		}
		m.stamp, m.seen_name = stamp, key
		array_push_all(vm, l.seen, object_value(m), key) or_return
		e := export_find(vm, m, key)
		if e == nil {
			if key != vm.names[.Default] {
				for i in 0 ..< m.star_count {
					array_push_all(vm, l.work, object_value(m.requests[m.stars[i]].module), key) or_return
				}
			}
			continue
		}
		if e.request != OWN && e.from != HOLE {
			array_push_all(vm, l.work, object_value(m.requests[e.request].module), e.from) or_return
			continue
		}
		found: ^Cell
		if e.request == OWN {
			found = m.cells[e.cell]
		} else {
			r := m.requests[e.request]
			if r.phase == .Source { // in a circle, where that one comes later
				return nil, false, source_refuse(vm, m, r)
			}
			found = module_itself(l, r.module, r.phase == .Defer) or_return
		}
		if cell != nil && cell != found {
			return nil, true, true
		}
		cell = found
	}
	return cell, false, true
}

// A variable with the namespace object of a module, or the deferred one, which gets its properties before anybody sees it.
@(private="file")
module_itself :: proc "contextless" (l: ^Linker, m: ^Module, is_deferred: bool) -> (cell: ^Cell, ok: bool) {
	place := &m.deferred if is_deferred else &m.itself
	if place^ == nil {
		o := m
		if is_deferred {
			o = object_new(l.vm, Module, .Module, nil)
			(o != nil) or_return
			o.defers = m
		}
		place^ = cell_new(l.vm, object_value(o))
		(place^ != nil) or_return
	}
	if !(^Module)(as_object(place^.closed)).is_named {
		array_push(l.vm, l.naming, place^.closed) or_return
	}
	return place^, true
}

// The same object with its properties, of a module that is linked
@(private="file")
namespace_ready :: proc "contextless" (vm: ^VM, m: ^Module, is_deferred: bool) -> (namespace: Value, ok: bool) {
	l := linker_make(vm) or_return
	cell := module_itself(&l, m, is_deferred) or_return
	names_make_all(&l) or_return // also of those that it exports with `export * as`, which nobody has needed before
	return cell.closed, true
}

@(private="file")
names_make_all :: proc "contextless" (l: ^Linker) -> bool {
	mark := l.vm.temps_count
	for l.naming.count > 0 {
		l.vm.temps_count = mark
		l.naming.count -= 1
		l.naming.length = l.naming.count
		if m := (^Module)(as_object(l.naming.items[l.naming.count])); !m.is_named {
			names_make(l, m) or_return
		}
	}
	return true
}

/*
The properties of a namespace object: all names that the module exports, also those of `export *`, but for those that mean two things.
https://262.ecma-international.org/16.0/#sec-getmodulenamespace
https://262.ecma-international.org/16.0/#sec-modulenamespacecreate

A name that only one module has cannot be ambiguous, so it is only looked for there. Otherwise a library that is put together
from hundreds of modules would take that many steps for each of its names.
*/
@(private="file")
names_make :: proc "contextless" (l: ^Linker, m: ^Module) -> bool {
	vm := l.vm
	if m.defers != nil {
		return names_copy(l, m)
	}
	seen, list, walk, pairs := plain_new(vm), array_new(vm), array_new(vm), array_new(vm)
	(seen != nil && list != nil && walk != nil && pairs != nil) or_return
	mark := vm.temps_count
	vm.module_stamp += 1
	stamp := vm.module_stamp
	m.stamp, m.seen_name = stamp, HOLE
	array_push(vm, walk, object_value(m)) or_return
	for i := 0; i < int(walk.count); i += 1 {
		vm.temps_count = mark
		w := (^Module)(as_object(walk.items[i]))
		burn(vm, 1 + int(w.export_count + w.star_count)) or_return
		for e in w.exports[:w.export_count] {
			if w != m && e.name == vm.names[.Default] {
				continue
			}
			if entry := table_find(&seen.table, e.name); entry != nil {
				list.items[as_int(entry.value) + 1] = HOLE
				continue
			}
			(entry_add(vm, seen, e.name, int_value(i32(list.count)), {}) != nil) or_return
			array_push_all(vm, list, e.name, object_value(w)) or_return
		}
		for star in w.stars[:w.star_count] {
			if other := w.requests[star].module; other.stamp != stamp {
				other.stamp, other.seen_name = stamp, HOLE
				array_push(vm, walk, object_value(other)) or_return
			}
		}
	}
	for i := 0; i < int(list.count); i += 2 {
		vm.temps_count = mark
		from := m if list.items[i + 1] == HOLE else (^Module)(as_object(list.items[i + 1]))
		if cell, _ := export_resolve(l, from, list.items[i]) or_return; cell != nil {
			array_push_all(vm, pairs, list.items[i], pointer_value(.Internal, cell)) or_return
		}
	}
	pairs_sort(vm, pairs) or_return
	m.table = {}
	for i := 0; i < int(pairs.count); i += 2 {
		vm.temps_count = mark
		(entry_add(vm, m, pairs.items[i], pairs.items[i + 1], {.Writable, .Enumerable, .Accessor}) != nil) or_return
	}
	return names_end(vm, m, "Module")
}

// What a deferred namespace object has: the same names as the other one, but for `then`. A promise asks for that one, and must neither
// run the module nor find anything.
@(private="file")
names_copy :: proc "contextless" (l: ^Linker, m: ^Module) -> bool {
	vm, from := l.vm, m.defers
	if !from.is_named {
		names_make(l, from) or_return
	}
	burn(vm, int(from.table.count)) or_return
	m.table = {}
	mark := vm.temps_count
	for i in 0 ..< from.table.count {
		vm.temps_count = mark
		if entry := from.table.entries[i]; .Accessor in entry.flags && entry.key != vm.names[.Then] {
			(entry_add(vm, m, entry.key, entry.value, entry.flags) != nil) or_return
		}
	}
	return names_end(vm, m, "Deferred Module")
}

@(private="file")
names_end :: proc "contextless" (vm: ^VM, m: ^Module, tag: string) -> bool {
	s := string_static(vm, tag)
	(s != nil && entry_add(vm, m, vm.names[.To_String_Tag], string_value(s), {}) != nil) or_return
	m.flags += {.Closed}
	m.is_named = true
	return true
}

// By the names, in the order of their UTF-16 units. Heapsort: NIST DADS
@(private="file")
pairs_sort :: proc "contextless" (vm: ^VM, pairs: ^Array) -> bool {
	is_before :: proc "contextless" (vm: ^VM, a, b: Value) -> bool {
		if is_string(a) && is_string(b) {
			return string_compare(vm, as_string(a), as_string(b)) < 0
		}
		buffers: [2][16]u8 // One is a whole number, and nothing that is as long as this can begin with it and be before it.
		return key_text(a, buffers[0][:]) < key_text(b, buffers[1][:])
	}
	sink :: proc "contextless" (vm: ^VM, items: [][2]Value, from: int) {
		at := from
		for {
			most := at
			for child in at * 2 + 1 ..= at * 2 + 2 {
				if child < len(items) && is_before(vm, items[most][0], items[child][0]) {
					most = child
				}
			}
			if most == at {
				return
			}
			items[at], items[most] = items[most], items[at]
			at = most
		}
	}
	items := ([^][2]Value)(pairs.items)[:pairs.count / 2]
	burn(vm, len(items) * 2) or_return
	for i := len(items) / 2 - 1; i >= 0; i -= 1 {
		sink(vm, items, i)
	}
	for end := len(items) - 1; end > 0; end -= 1 {
		items[0], items[end] = items[end], items[0]
		sink(vm, items[:end], 0)
	}
	return true
}

// -- What a namespace object is asked --
// https://262.ecma-international.org/16.0/#sec-module-namespace-exotic-objects

@(private)
is_module :: #force_inline proc "contextless" (o: ^Object) -> bool {
	return o.kind == .Module
}

/*
Comes before all that depends on what a module exports. A deferred namespace object runs its module now if it did not run yet, and
throws what that has thrown, each time. Nobody can wait here, so it also throws if something of it would have to, or runs already.
Symbols and `then` are no names of exports for it. HOLE stands for all keys.
https://tc39.es/proposal-defer-import-eval/#sec-EnsureDeferredNamespaceEvaluation
*/
@(private)
module_touch :: proc "contextless" (vm: ^VM, o: ^Object, key: Value) -> bool {
	m := (^Module)(o).defers
	if m == nil || is_symbol(key) || key == vm.names[.Then] {
		return true
	}
	if module_is_through(m) {
		failed := m if m.has_error else module_root(m)
		return !failed.has_error || module_throw(vm, failed)
	}
	mark := vm.temps_count
	defer vm.temps_count = mark
	keep(vm, object_value(o))
	keep(vm, key)
	vm.module_stamp += 1
	if is_ready := deferred_walk(vm, m, nil) or_return; !is_ready {
		return throw_type(vm, "Cannot run a deferred module now, as it or one that it needs runs already or has to wait")
	}
	p := module_evaluate(vm, m)
	return p != nil && (p.state != .Rejected || throw(vm, p.value))
}

// Throws for a variable that has nothing yet.
@(private)
module_find :: proc "contextless" (vm: ^VM, o: ^Object, key: Value) -> (found: Found, ok: bool) {
	module_touch(vm, o, key) or_return
	entry := table_find(&o.table, key)
	if entry == nil {
		return
	}
	if .Accessor not_in entry.flags { // the symbol
		return {entry.value, entry.flags, entry}, true
	}
	value := (^Cell)(as_pointer(entry.value)).at^
	if value == HOLE {
		return {}, hole_throw(vm, key)
	}
	return {value, {.Writable, .Enumerable}, nil}, true
}

// Strings and then symbols, the first in the order that they have. Whoever only wants those that are enumerable asks for each what
// it is, and cannot know that of a variable that has nothing yet.
@(private)
module_keys :: proc "contextless" (vm: ^VM, o: ^Object, what: Own, as_keys: bool) -> (list: ^Array, ok: bool) {
	module_touch(vm, o, HOLE) or_return
	list = array_new(vm)
	(list != nil) or_return
	mark := vm.temps_count
	burn(vm, int(o.table.count)) or_return
	for i in 0 ..< o.table.count {
		vm.temps_count = mark
		entry := o.table.entries[i]
		if .Accessor not_in entry.flags {
			if what == .Symbols || what == .All {
				array_push(vm, list, entry.key) or_return
			}
			continue
		}
		if what == .Symbols {
			continue
		}
		if what == .Strings || what == .Everything {
			module_find(vm, o, entry.key) or_return
		}
		key := entry.key
		if is_int(key) && !as_keys {
			key = number_string(vm, key) or_return
		}
		array_push(vm, list, key) or_return
	}
	return list, true
}

// -- Running --

// A SyntaxError and the like at a place where nothing runs
@(private)
throw_at :: proc "contextless" (vm: ^VM, place: Place, proto: Proto, format: string, args: ..any) -> bool {
	throw_error(vm, proto, format, ..args)
	if vm.error == .Thrown {
		trace_take(vm, (^Error_Object)(as_object(vm.exception)), place)
		vm.error_place = place
	}
	return false
}

@(private="file")
promise_rejected :: proc "contextless" (vm: ^VM, error: Value) -> (p: ^Promise, ok: bool) {
	p = promise_new(vm)
	(p != nil) or_return
	p.is_handled = true
	return p, promise_reject(vm, p, error)
}

// Links a module. If that is not possible, it throws the same error each time.
@(private="file")
module_prepare :: proc "contextless" (vm: ^VM, m: ^Module) -> bool {
	if m.is_broken {
		return throw(vm, m.error)
	}
	if module_link(vm, m) {
		return true
	}
	if vm.error == .Thrown {
		m.is_broken, m.error = true, vm.exception
	}
	return false
}

// The promise for a module that is linked and run, or nil if that ended the script.
@(private="file")
module_begin :: proc "contextless" (vm: ^VM, m: ^Module) -> ^Promise {
	if module_prepare(vm, m) {
		return module_evaluate(vm, m)
	}
	error, has := exception_take(vm)
	if !has {
		return nil
	}
	p, ok := promise_rejected(vm, error)
	return p if ok else nil
}

// The same, in a job
@(private="file")
module_put_off :: proc "contextless" (vm: ^VM, m: ^Module) -> ^Promise {
	p := promise_new(vm)
	if p == nil {
		return nil
	}
	p.is_handled = true
	return p if job_add(vm, .Module, object_value(m), object_value(p), UNDEFINED) else nil
}

@(private)
module_job :: proc "contextless" (vm: ^VM, m: ^Module, p: ^Promise) -> bool {
	keep(vm, object_value(m))
	keep(vm, object_value(p))
	made := module_begin(vm, m)
	return made != nil && promise_wait(vm, made, UNDEFINED, UNDEFINED, p)
}

// https://262.ecma-international.org/16.0/#sec-moduleevaluation
@(private="file")
module_evaluate :: proc "contextless" (vm: ^VM, from: ^Module) -> ^Promise {
	m := module_root(from) if from.state >= .Evaluating_Async else from
	if m.fatal != .None {
		if module_throw(vm, m); vm.error != .Thrown {
			return nil
		}
		m.error, _ = exception_take(vm)
		m.fatal = .None
		m.promise, _ = promise_rejected(vm, m.error)
	}
	if m.promise != nil {
		return m.promise
	}
	p := promise_new(vm)
	if p == nil {
		return nil
	}
	p.is_handled = true
	m.promise = p
	ok := true
	switch {
	case m.state == .Linked:
		was_evaluating := vm.evaluating // A module that runs can lead to a deferred one.
		vm.evaluating = true
		ok = modules_run(vm, m)
		vm.evaluating = was_evaluating
	case m.has_error: ok = module_throw(vm, m) // Another one has needed it before.
	}
	if !ok {
		error, has := exception_take(vm)
		if !has || !promise_reject(vm, p, error) {
			return nil
		}
	} else if m.state == .Evaluated && !promise_resolve(vm, p, UNDEFINED) {
		return nil
	}
	return p
}

// The first one that was reached of a circle. What has thrown is none.
@(private="file")
module_root :: proc "contextless" (m: ^Module) -> ^Module {
	return m.root if m.root != nil else m
}

// Whether nothing of its circle runs or waits any more
// https://tc39.es/proposal-defer-import-eval/#sec-IsModuleSCCEvaluated
@(private="file")
module_is_through :: proc "contextless" (m: ^Module) -> bool {
	return module_root(m).state == .Evaluated
}

/*
Goes through a module that is linked and all that it needs, as far as they are not through. `VM.module_stamp` is a new one, or the one of
a walk before that this goes on with.

With `found`, it gets those that have an `await` outside of functions. What these need comes with them.
https://tc39.es/proposal-defer-import-eval/#sec-GatherAsynchronousTransitiveDependencies

Without it, the result is whether all of them can run at once, from the first to the last.
https://tc39.es/proposal-defer-import-eval/#sec-ReadyForSyncExecution
*/
@(private="file")
deferred_walk :: proc "contextless" (vm: ^VM, from: ^Module, found: ^Array) -> (is_ready: bool, ok: bool) {
	work := array_of(vm, object_value(from))
	(work != nil) or_return
	for work.count > 0 {
		burn(vm, 1) or_return
		work.count -= 1
		work.length = work.count
		m := (^Module)(as_object(work.items[work.count]))
		if m.stamp == vm.module_stamp || module_is_through(m) {
			continue
		}
		m.stamp = vm.module_stamp
		switch {
		case found == nil:
			if m.state != .Linked || m.has_await {
				return false, true
			}
		case m.state == .Evaluating:
			continue
		case m.has_await:
			array_push(vm, found, object_value(m)) or_return
			continue
		}
		for i := m.request_count; i > 0; i -= 1 { // so that the first one is on top
			array_push(vm, work, object_value(m.requests[i - 1].module)) or_return
		}
	}
	return true, true
}

// The modules that have to run before one that has deferred requests
// https://tc39.es/proposal-defer-import-eval/#sec-innermoduleevaluation
@(private="file")
needs_find :: proc "contextless" (vm: ^VM, m: ^Module) -> bool {
	list := array_new(vm)
	(list != nil) or_return
	vm.module_stamp += 1
	mark := vm.temps_count
	for r in m.requests[:m.request_count] {
		vm.temps_count = mark
		if r.phase == .Defer {
			_ = deferred_walk(vm, r.module, list) or_return
		} else {
			array_push(vm, list, object_value(r.module)) or_return
		}
	}
	m.needs = list
	return true
}

// What a module that did not come through gives to those that need it
@(private="file")
module_throw :: proc "contextless" (vm: ^VM, m: ^Module) -> bool {
	if m.fatal == .None {
		return throw(vm, m.error)
	}
	return throw_error(vm, .Error, "A module that is needed was ended: %s", error_text(m.fatal))
}

/*
Runs a module after those that it needs, in the order in which it asks for them. One that waits holds up those that need it and no
others. Modules that need each other in a circle are done together: this is the algorithm of Tarjan for strongly connected components,
https://262.ecma-international.org/16.0/#sec-innermoduleevaluation, with a list through the modules in place of each of its stacks.
*/
@(private="file")
modules_run :: proc "contextless" (vm: ^VM, root: ^Module) -> bool {
	reach :: proc "contextless" (m, above: ^Module, open: ^^Module, order: ^u32) {
		order^ += 1
		m.state, m.order, m.ancestor, m.pending, m.next = .Evaluating, order^, order^, 0, 0
		m.above, m.below, open^ = above, open^, m
	}
	go_on :: proc "contextless" (vm: ^VM, m: ^Module, open: ^^Module, order: ^u32) -> (next: ^Module, ok: bool) {
		burn(vm, 1) or_return
		if m.has_deferred && m.needs == nil {
			needs_find(vm, m) or_return
		}
		if m.next < (m.needs.count if m.needs != nil else m.request_count) {
			needed := (^Module)(as_object(m.needs.items[m.next])) if m.needs != nil else m.requests[m.next].module
			if needed.state == .Linked {
				reach(needed, m, open, order)
				return needed, true // It comes here again when that is through.
			}
			m.next += 1
			if needed.has_error {
				return nil, module_throw(vm, needed)
			}
			if needed.state == .Evaluating {
				m.ancestor = min(m.ancestor, needed.ancestor)
			} else {
				needed = module_root(needed)
				if needed.has_error {
					return nil, module_throw(vm, needed)
				}
			}
			if needed.async_order != 0 && needed.async_order != ORDER_DONE {
				if needed.parents == nil {
					needed.parents = array_new(vm)
					(needed.parents != nil) or_return
				}
				array_push(vm, needed.parents, object_value(m)) or_return
				m.pending += 1
			}
			return m, true
		}
		m.needs = nil
		if m.pending > 0 || m.has_await {
			vm.async_order += 1
			m.async_order = vm.async_order
			if m.pending == 0 {
				module_execute_async(vm, m) or_return
			}
		} else {
			module_execute(vm, m) or_return
		}
		if m.ancestor == m.order {
			for {
				one := open^
				open^, one.below = one.below, nil
				one.state = .Evaluated if one.async_order == 0 else .Evaluating_Async
				one.root = m
				if one == m {
					break
				}
			}
		}
		next = m.above
		m.above = nil
		return next, true
	}

	mark := vm.temps_count
	open: ^Module // those whose circle is not known yet, the last one first
	order: u32
	reach(root, nil, &open, &order)
	for m := root; m != nil; {
		vm.temps_count = mark
		next, ok := go_on(vm, m, &open, &order)
		if !ok {
			for one := open; one != nil; {
				below := one.below
				module_end(vm, one)
				one.below, one.above = nil, nil
				one = below
			}
			return false
		}
		m = next
	}
	return true
}

// Notes what has ended a module, which is still in the VM.
@(private="file")
module_end :: proc "contextless" (vm: ^VM, m: ^Module) {
	m.state, m.has_error, m.body, m.needs, m.async_order = .Evaluated, true, nil, nil, ORDER_DONE
	if vm.error == .Thrown {
		m.error = vm.exception
	} else {
		m.fatal = vm.error
	}
}

// Runs the text up to its end or its first `await`. The promise is for what it gives.
@(private="file")
body_run :: proc "contextless" (vm: ^VM, m: ^Module, waiting: ^Module) -> (p: ^Promise, ok: bool) {
	c := m.body
	keep(vm, object_value(c))
	p = promise_new(vm)
	(p != nil) or_return
	p.is_handled = true
	c.waiting, m.body = p, nil
	if waiting != nil {
		promise_wait(vm, p, UNDEFINED, UNDEFINED, waiting) or_return
	}
	_, ok = coroutine_run(vm, c, .Next, UNDEFINED, false)
	return
}

@(private="file")
module_execute :: proc "contextless" (vm: ^VM, m: ^Module) -> bool {
	p := body_run(vm, m, nil) or_return
	return p.state == .Fulfilled || throw(vm, p.value)
}

// https://262.ecma-international.org/16.0/#sec-execute-async-module
@(private="file")
module_execute_async :: proc "contextless" (vm: ^VM, m: ^Module) -> bool {
	p, ok := body_run(vm, m, m)
	if !ok && p != nil { // It could not even begin.
		error := exception_take(vm) or_return
		return promise_reject(vm, p, error)
	}
	return ok
}

// A module that waited for something is through. Now those can run that only waited for it, in the order in which they began to.
// https://262.ecma-international.org/16.0/#sec-async-module-execution-fulfilled
@(private)
module_settled :: proc "contextless" (vm: ^VM, m: ^Module, is_fulfilled: bool, value: Value) -> bool {
	if m.state == .Evaluated {
		return true
	}
	keep(vm, object_value(m)) // The host can have released all of them.
	if !is_fulfilled {
		throw(vm, value)
		return module_reject(vm, m)
	}
	module_through(vm, m) // If that ends the script, none of the others may wait for ever.
	first := parents_ready(vm, m)
	vm.evaluating = true
	defer vm.evaluating = false
	mark := vm.temps_count
	for one := first; one != nil; {
		vm.temps_count = mark
		later := one.later
		keep(vm, object_value(one))
		if later != nil {
			keep(vm, object_value(later)) // and that those behind it
		}
		one.later = nil
		switch {
		case one.state == .Evaluated: // something that it needs has thrown since
		case vm.error != .None: module_reject(vm, one) // which nothing can go on with
		case one.has_await:
			if !module_execute_async(vm, one) {
				module_reject(vm, one)
			}
		case module_execute(vm, one):
			module_through(vm, one)
		case:
			module_reject(vm, one)
		}
		one = later
	}
	return vm.error == .None
}

@(private="file")
module_through :: proc "contextless" (vm: ^VM, m: ^Module) -> bool {
	m.state, m.async_order = .Evaluated, ORDER_DONE
	return m.promise == nil || promise_resolve(vm, m.promise, UNDEFINED)
}

// Those that now wait for nothing more, as a list through `later`
// https://262.ecma-international.org/16.0/#sec-gather-available-ancestors
@(private="file")
parents_ready :: proc "contextless" (vm: ^VM, from: ^Module) -> (first: ^Module) {
	last: ^Module
	at := from // In the list each is looked at after those before it.
	count := 0
	for at != nil {
		if at == from || !at.has_await {
			if at.parents != nil {
				vm.fuel -= i64(at.parents.count) // Whoever runs one of them next asks whether there is any left.
				for v in at.parents.items[:at.parents.count] {
					p := (^Module)(as_object(v))
					if p.pending == 0 || p.state != .Evaluating_Async || module_root(p).has_error {
						continue
					}
					p.pending -= 1
					if p.pending == 0 {
						p.later = nil
						if last == nil {
							first = p
						} else {
							last.later = p
						}
						last = p
						count += 1
					}
				}
				at.parents = nil
			}
		}
		at = first if at == from else at.later
	}
	return list_sort(first, count)
}

// By `async_order`. Merge sort through the lists: NIST DADS
@(private="file")
list_sort :: proc "contextless" (from: ^Module, count: int) -> (first: ^Module) {
	first = from
	for size := 1; size < count; size *= 2 {
		rest := first
		first = nil
		tail := &first
		for rest != nil {
			a, b := rest, rest
			for _ in 0 ..< size {
				b = b.later if b != nil else nil
			}
			a_left, b_left := size, size
			for a_left > 0 && a != nil && a != b || b_left > 0 && b != nil {
				takes_a := a_left > 0 && a != nil && (b_left == 0 || b == nil || a.async_order < b.async_order)
				taken := a if takes_a else b
				if takes_a {
					a, a_left = a.later, a_left - 1
				} else {
					b, b_left = b.later, b_left - 1
				}
				tail^ = taken
				tail = &taken.later
			}
			rest = b
		}
		tail^ = nil
	}
	return
}

// What was thrown, or what has ended the script, also ends all modules that wait for this one.
// https://262.ecma-international.org/16.0/#sec-async-module-execution-rejected
@(private)
module_reject :: proc "contextless" (vm: ^VM, from: ^Module) -> bool {
	error, fatal := vm.exception, vm.error
	thrown := fatal == .Thrown
	if thrown {
		keep(vm, error)
		exception_take(vm)
	}
	ended :: proc "contextless" (m, above: ^Module, error: Value, fatal: Error) {
		m.state, m.has_error, m.body, m.async_order, m.next, m.above = .Evaluated, true, nil, ORDER_DONE, 0, above
		m.error, m.fatal = error, fatal
	}
	fatal = .None if thrown else fatal
	ended(from, nil, error, fatal)
	for m := from; m != nil; {
		vm.fuel -= 1
		if m.parents != nil && m.next < m.parents.count {
			p := (^Module)(as_object(m.parents.items[m.next]))
			m.next += 1
			if p.state != .Evaluated {
				ended(p, m, error, fatal)
				m = p
			}
			continue
		}
		if m.promise != nil && vm.error == .None {
			promise_reject(vm, m.promise, error)
		}
		m, m.above, m.parents = m.above, nil, nil
	}
	return vm.error == .None
}

// The variable of an exported name is on the stack from now on, or in the Coroutine. `at` is above all others that are open.
@(private)
cell_tie :: proc "contextless" (vm: ^VM, cell: ^Cell, at: ^Value) {
	cell.at, cell.closed = at, UNDEFINED
	cell.next, vm.open_cells = vm.open_cells, cell
}
