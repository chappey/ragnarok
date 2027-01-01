#+vet !unused-procedures
package js

import "base:intrinsics"

/*
Where something is in the source of a script, for the console, for window.onerror, and for the `stack` of an error, which
many sites send home.

An instruction only knows a place in the text. Lines and columns are counted when somebody asks, as most errors are caught
and nobody does. The script has no other way to its own source than Function.prototype.toString, so what is kept here
tells it nothing new.
*/

// Functions in the `stack` of an error, our choice. The first is what Error.stackTraceLimit is at the start, as in V8.
TRACE_USUAL :: 10
TRACE_MOST  :: 200

// A script as it was given, in UTF-8 behind this. All that was compiled from it shares it, and compiles from it later.
Source :: struct {
	using header: Header,
	name:         Value, // where it is from, as the host says: an address, or ""
	base:         Value, // what names in `import()` count from: its name if the host says nothing else
	line:         u32, // the number of its first line. For a function of the host that is not in the page, and so 0 or 2^32 - 1
	length:       u32,
	owner:        u32, // a number of the host, for `VM.on_import`. What a script evaluates has the one of that script
	module:       ^Module, // that it is the text of, or nil
	scope:        ^Scope, // where its global variables are
	marks:        [SOURCE_MARKS]Mark, // at equal distances from its beginning, as far as `place_find` has come
	mark_count:   u32,
}

SOURCE_MARKS :: 16 // our choice

// How many lines end in front of a place in the text, and where the one that it is in begins
@(private)
Mark :: struct {
	lines, from: u32,
}

Place :: struct {
	source: ^Source, // or nil if it is not known
	at:     u32,
}

// A function that ran when the error was made, and where it was
Trace_Step :: struct {
	using place: Place,
	name:        Value,
}

// Whatever `new Error` makes. Its text is only put together when a script reads `stack`.
Error_Object :: struct {
	using object: Object,
	trace:        [^]Trace_Step, // or nil
	steps:        u32,
	stack:        Value, // UNDEFINED until somebody asks
}

@(private)
source_text :: #force_inline proc "contextless" (s: ^Source) -> string {
	return string(([^]u8)(uintptr(s) + size_of(Source))[:s.length])
}

@(private)
source_new :: proc "contextless" (vm: ^VM, text, name: string, line: u32) -> ^Source {
	of := string_new(vm, name)
	if of == nil {
		return nil
	}
	s := (^Source)(block_new(vm, .Source, size_of(Source) + len(text)))
	if s != nil {
		s.name, s.base, s.line, s.length, s.scope = string_value(of), string_value(of), line, u32(len(text)), vm.scope
		intrinsics.mem_copy_non_overlapping(rawptr(uintptr(s) + size_of(Source)), raw_data(text), len(text))
		vm.fuel -= i64(len(text) >> 6)
	}
	return s
}

// Of the instruction before `pc`, which is the one that runs
@(private)
code_place :: proc "contextless" (code: ^Code, pc: int) -> Place {
	low, high := 0, int(code.line_count)
	for low < high {
		middle := (low + high) / 2
		if int(code.lines[middle].inst) < pc {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return {code.source, code.lines[low - 1].from if low > 0 else code.from}
}

// Both begin at 1. A column is a UTF-16 unit, as in all browsers.
// https://262.ecma-international.org/11.0/#sec-line-terminators
@(private)
place_find :: proc "contextless" (vm: ^VM, place: Place) -> (line, column: u32) {
	if place.source == nil {
		return
	}
	s := place.source
	text := source_text(s)
	text = text[:min(int(place.at), len(text))]
	// An error has up to TRACE_MOST places in its trace, and a page can make thousands of them. So this begins at the last mark
	// in front of the place, and leaves more of them on its way.
	step := int(s.length) / SOURCE_MARKS + 1
	begin := min(len(text) / step, int(s.mark_count))
	lines, from := u32(0), 0
	if begin > 0 {
		lines, from = s.marks[begin - 1].lines, int(s.marks[begin - 1].from)
	}
	next := (begin + 1) * step if begin == int(s.mark_count) else max(int)
	begin *= step
	vm.fuel -= i64((len(text) - begin) >> 5)
	for i in begin ..< len(text) {
		if i == next {
			s.marks[s.mark_count] = {lines, u32(from)}
			s.mark_count += 1
			next += step
		}
		switch text[i] {
		case '\n':
		case '\r':
			if i + 1 < int(place.source.length) && source_text(place.source)[i + 1] == '\n' {
				continue
			}
		case 0xA8, 0xA9: // U+2028 or U+2029
			if i < 2 || text[i - 1] != 0x80 || text[i - 2] != 0xE2 {
				continue
			}
		case: continue
		}
		lines += 1
		from = i + 1
	}
	line = s.line + lines
	column = 1
	for c in transmute([]u8)text[from:] {
		if c & 0xC0 != 0x80 {
			column += 2 if c >= 0xF0 else 1
		}
	}
	return
}

@(private)
error_object_new :: proc "contextless" (vm: ^VM, proto: ^Object) -> ^Error_Object {
	e := object_new(vm, Error_Object, .Error, proto)
	if e != nil {
		e.stack = UNDEFINED
	}
	return e
}

// The global object of the script that has made an error, or UNDEFINED if that is not known
vm_error_global :: proc "contextless" (v: Value) -> Value {
	if !is_object(v) || as_object(v).kind != .Error {
		return UNDEFINED
	}
	e := (^Error_Object)(as_object(v))
	return object_value(e.trace[0].source.scope.global) if e.steps > 0 && e.trace[0].source != nil else UNDEFINED
}

// Notes which functions run. `first` goes in front of them, if it is somewhere. The error has to be kept by something.
@(private)
trace_take :: proc "contextless" (vm: ^VM, e: ^Error_Object, first := Place{}) -> bool {
	temps := vm.temps_count
	defer vm.temps_count = temps
	steps := steps_take(vm, vm.frame_count, first) or_return
	if len(steps) > 0 {
		e.trace, e.steps = raw_data(steps), u32(len(steps))
	}
	return true
}

// A script can set how many are noted. Whatever is no number stands for none, as in V8.
// https://v8.dev/docs/stack-trace-api
@(private="file")
steps_most :: proc "contextless" (vm: ^VM) -> int {
	class := vm.names[.Error_Class]
	if !is_object(class) {
		return TRACE_USUAL // The VM is still being made.
	}
	entry := table_find(&as_object(class).table, vm.names[.Stack_Trace_Limit])
	if entry == nil || .Accessor in entry.flags || !is_number(entry.value) {
		return 0
	}
	most := as_number(entry.value)
	return int(clamp(most, 0, TRACE_MOST)) if most == most else 0
}

// The functions below frame `top`, the innermost first. Only vm.temps keeps the steps.
@(private="file")
steps_take :: proc "contextless" (vm: ^VM, top: int, first := Place{}) -> (steps: []Trace_Step, ok: bool) {
	begun := 1 if first.source != nil else 0
	count := min(top + begun, steps_most(vm))
	if count == 0 {
		return nil, true
	}
	room := raw_new(vm, Trace_Step, count)
	if room == nil {
		return
	}
	steps = room[:count]
	if begun > 0 {
		steps[0] = {first, UNDEFINED}
	}
	for i in begun ..< count {
		frame := &vm.frames[top - 1 - (i - begun)]
		steps[i] = {code_place(frame.function.code, frame.pc), frame.function.code.name}
	}
	return steps, true
}

// Something was thrown, or the script ended, in the function on top. It is noted once, as others are left after it.
@(private)
error_note :: proc "contextless" (vm: ^VM) {
	if vm.error_place.source != nil {
		return
	}
	frame := &vm.frames[vm.frame_count - 1]
	place := code_place(frame.function.code, frame.pc)
	defer vm.error_place = place // at last, as the memory can end here
	if vm.error != .Thrown || !is_object(vm.exception) || as_object(vm.exception).kind != .Error {
		return
	}
	// One that the engine has made does not have it yet: only here it is sure that each frame says where it is.
	if e := (^Error_Object)(as_object(vm.exception)); e.trace == nil && e.stack == UNDEFINED {
		vm.top = frame.base + int(frame.function.code.slots)
		trace_take(vm, e)
	}
}

// Tells the host.
@(private)
error_tell :: proc "contextless" (vm: ^VM) {
	if vm.error != .None && vm.error_place.source != nil {
		vm.error_line, vm.error_column = place_find(vm, vm.error_place)
	}
}

// The name that the host gave to the script in which something went wrong, or "" if it is not known. It may be put into the
// buffer, and is there until the VM is used again.
vm_error_name :: proc "contextless" (vm: ^VM, buffer: []u8) -> string {
	return "" if vm.error_place.source == nil else string_text(as_string(vm.error_place.source.name), buffer)
}

/*
What a script reads as `stack`. No edition has it, but all browsers do. It is a property of the prototype as proposed, and
the text is as in V8, which has a pattern that most programs that read it know.
https://tc39.es/proposal-error-stack-accessor/#sec-get-error.prototype.stack
*/
@(private)
error_stack :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) {
		return UNDEFINED, throw_type(vm, "Error.prototype.stack called on non-object")
	}
	if as_object(this).kind != .Error {
		return UNDEFINED, true
	}
	e := (^Error_Object)(as_object(this))
	if e.stack != UNDEFINED {
		return e.stack, true
	}
	head := error_to_string(vm, this, nil) or_return // It may run a script, which reads this as well.
	if e.stack != UNDEFINED {
		return e.stack, true
	}
	e.stack = steps_text(vm, as_string(head), e.trace[:e.steps]) or_return
	return e.stack, true
}

// Both have to be kept by something.
@(private="file")
steps_text :: proc "contextless" (vm: ^VM, head: ^String, steps: []Trace_Step) -> (text: Value, ok: bool) {
	b := builder(vm)
	put_string(&b, head)
	for step in steps {
		burn(vm, 1) or_return
		put_text(&b, "\n    at ")
		is_named := is_string(step.name) && as_string(step.name).length > 0
		if is_named {
			put_string(&b, as_string(step.name))
			put_text(&b, " (")
		}
		if name := as_string(step.source.name); name.length > 0 {
			put_string(&b, name)
		} else {
			put_text(&b, "<anonymous>")
		}
		line, column := place_find(vm, step)
		for n in ([2]u32{line, column}) {
			buffer: [NUMBER_TEXT]u8
			put_unit(&b, ':')
			put_text(&b, integer_text(buffer[:], i64(n)))
		}
		if is_named {
			put_unit(&b, ')')
		}
	}
	return builder_done(&b)
}

/*
Gives an object the `stack` of an error, without the functions down to the one in the second argument. Libraries call it
in the constructors of their errors, so that the text begins where one was made.

An error notes its functions again and keeps the getter that it inherits: the text costs more than all else, and most are
never read. Any other object gets a text of its own, as proposed for engines where that is a plain property.
https://tc39.es/proposal-error-capturestacktrace/#sec-error.capturestacktrace
*/
@(private)
error_capture_stack_trace :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	v := arg(args, 0)
	if !is_object(v) {
		return UNDEFINED, throw_type(vm, "Error.captureStackTrace called on non-object")
	}
	o := as_object(v)
	if !(is_extensible(vm, o) or_return) {
		return UNDEFINED, throw_type(vm, "Cannot define property stack, object is not extensible")
	}
	top := vm.frame_count
	if limit := arg(args, 1); is_callable(limit) { // One that does not run hides all, as in V8.
		for top > 0 {
			top -= 1
			if vm.frames[top].function == (^Function)(as_object(limit)) {
				break
			}
		}
	}
	key := key_of(vm, "stack") or_return
	if o.kind == .Error && top > 0 {
		_, has := find_own(vm, o, key)
		(vm.error == .None) or_return
		if !has {
			e := (^Error_Object)(o)
			steps := steps_take(vm, top) or_return
			e.trace, e.steps, e.stack = raw_data(steps), u32(len(steps)), UNDEFINED
			return UNDEFINED, true
		}
	}
	head := error_to_string(vm, v, nil) or_return
	steps := steps_take(vm, top) or_return
	text := steps_text(vm, as_string(head), steps) or_return
	return UNDEFINED, define(vm, o, key, text, HIDDEN)
}

// Whoever sets it gets a property of the object itself. Only a string can be set, also where nothing is given.
// https://tc39.es/proposal-error-stack-accessor/#sec-set-error.prototype.stack
@(private)
error_stack_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	if !is_object(this) || this == object_value(vm.protos[.Error]) {
		return UNDEFINED, throw_type(vm, "Cannot set the stack of this value")
	}
	v := arg(args, 0)
	if !is_string(v) {
		return UNDEFINED, throw_type(vm, "The stack of an error must be a string")
	}
	key := key_of(vm, "stack") or_return
	_, has := find_own(vm, as_object(this), key)
	(vm.error == .None) or_return
	if has {
		return UNDEFINED, set(vm, this, key, v)
	}
	return UNDEFINED, define(vm, as_object(this), key, v)
}