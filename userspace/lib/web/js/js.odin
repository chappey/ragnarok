#+vet !unused-procedures
/*
JavaScript, as in ECMA-262, 11th edition (ES2020): https://262.ecma-international.org/11.0/, with the fields and private
names of classes from the 13th: https://262.ecma-international.org/13.0/, and `using` from the draft after the 17th. What of the
library is from a later one says so.

A script is compiled to instructions of our own, which are data, and `run` in execute.odin goes through those. No machine
code is made: Security 4.1. Everything a script has is in memory that the caller gives to `vm_init`, with a garbage
collector inside (heap.odin). A script is hostile: `VM.fuel` ends it when it runs too long, and there are limits for how
deep it can go.

SharedArrayBuffer is only there if the host says so, with `vm_define_shared_buffer`, as threads that share one make a precise
clock. `Atomics.wait` throws unless the host can wait (`VM.on_wait`), as a page must not hold up its window.

Modules are in module.odin, and `import()` needs a host that fetches them (`VM.on_import`). `eval` and `new Function` are there, but the
host has to allow them (`VM.can_evaluate`).
*/
// [doc:security#4]
package js

import "base:intrinsics"
import "lib:math"

MEMORY_BYTES_LEAST :: 256 * 1024 // what is there from the start takes about a quarter of it
FUEL               :: 50_000_000 // our choice, for a start: roughly one for each call and round of a loop
STACK_BYTES        :: 128 * 1024 // our choice, for a start: half of what a program has

Error :: enum u8 {
	None,
	Thrown, // `VM.exception` is what, and a script can catch it
	// No script can catch these.
	Timeout,
	Out_Of_Memory,
}

error_text :: proc "contextless" (error: Error) -> string {
	@(static, rodata) texts := [Error]string {
		.None           = "",
		.Thrown         = "Uncaught exception",
		.Timeout        = "Script ran for too long",
		.Out_Of_Memory  = "Out of memory",
	}
	return texts[error]
}

Console_Level :: enum u8 {
	Log,
	Info,
	Debug,
	Warn,
	Error,
}

// Gets each line that a script writes to the console. The text is gone when it returns.
Console_Proc :: #type proc "contextless" (user_ptr: rawptr, level: Console_Level, text: string)

// The time in milliseconds since 1970, in UTC
Clock_Proc :: #type proc "contextless" (user_ptr: rawptr) -> i64

/*
Is asked when a script has used up its fuel, and returns more of it, or 0 to end the script. It can happen in the middle of
anything, so the VM must not be used in it, nor what is on its heap.

A host that gives portions of 200,000 and looks at the clock here can stay usable while a script runs an endless loop. With
17 MiB of memory most portions take 1 to 30 ms, whatever a script does, and the worst that were found 65. Two things are
done at one go: a collection, which takes longer with more memory (up to 0.15 s in 64 MiB), and what the host itself is
called for.
*/
Fuel_Proc :: #type proc "contextless" (user_ptr: rawptr) -> i64

// Fills all of it with bytes that nobody can guess, or returns false.
Random_Proc :: #type proc "contextless" (user_ptr: rawptr, into: []u8) -> bool

// Waits that long, for Atomics.wait, and nothing else of the program goes on: no other thread can end it before. So a host
// with a window has none. False ends the script, as if it had run too long.
Wait_Proc :: #type proc "contextless" (user_ptr: rawptr, milliseconds: f64) -> bool

// A script asks for a module with `import()`. The host notes that, and does nothing else with the VM before it has returned: later it
// calls `vm_import_run` or `vm_import_fail` with the promise, which it has to keep by `vm_retain`. `from` is the base of the script,
// and `owner` the number that it was given. What a script evaluates has those of that script.
// False only if there is no memory for the note.
Import_Proc :: #type proc "contextless" (vm: ^VM, user_ptr: rawptr, from: Value, owner: u32, specifier, promise: Value) -> (ok: bool)

// Keys and other values that are used by the engine itself
Name :: enum u8 {
	Empty,
	Args, Arguments, Async, Constructor, Default, Done, Eval, Get, Length, Message, Name, Next, Of, Proto, Prototype, Return, Set,
	Static, Target, Meta, This, To_String, Value, Value_Of,
	Undefined, Null, True, False, Boolean, Number, String, Symbol, Object, Function, Big_Int, // also what typeof says
	Index, Input, Groups, Last_Index, Source, Raw, Writable, Enumerable, Configurable, To_Json, Then, Resolve, Join, Exec, Flags, Size,
	Has, Add, Private_Constructor, Throw, Callee, As, From, Defer, Using, Default_Export, Stack_Trace_Limit,
	// With Get, Set and Has the traps of a Proxy
	Apply, Construct, Define_Property, Delete_Property, Get_Own_Property_Descriptor, Get_Prototype_Of, Is_Extensible, Own_Keys,
	Prevent_Extensions, Set_Prototype_Of,
	// Symbols
	Iterator, Async_Iterator, To_Primitive, Has_Instance, To_String_Tag, Species, Is_Concat_Spreadable, Match, Match_All, Replace,
	Search, Split, Dispose, Async_Dispose, Unscopables,
	// Functions
	Array_Values, Array_Class, Poison, Generator_Next, Iterator_Class, Helper_Next, Promise_Class, Promise_Then, Regexp_Class, Error_Class, Buffer_Class, Shared_Class, Module_Source_Class,
	Temporal, // the object, once there is one
	Intl, // the same, and what belongs to it
	Intl_Fallback, Number_Format_Class, Date_Time_Format_Class,
	Int8_Class, Uint8_Class, Uint8_Clamped_Class, Int16_Class, Uint16_Class, Int32_Class, Uint32_Class, Float16_Class, Float32_Class,
	Float64_Class, Big_Int64_Class, Big_Uint64_Class, // in the order of View_Item
}

@(private="file", rodata)
NAMES := #partial [Name]string {
	.Empty = "", .Args = "args", .Arguments = "arguments", .Async = "async", .Constructor = "constructor", .Default = "default",
	.Done = "done", .Eval = "eval", .Get = "get", .Length = "length", .Message = "message", .Name = "name", .Next = "next", .Of = "of",
	.Proto = "__proto__", .Prototype = "prototype", .Return = "return", .Set = "set", .Static = "static", .Target = "target", .Meta = "meta",
	.This = "this", .To_String = "toString", .Value = "value", .Value_Of = "valueOf",
	.Undefined = "undefined", .Null = "null", .True = "true", .False = "false", .Boolean = "boolean", .Number = "number",
	.String = "string", .Symbol = "symbol", .Object = "object", .Function = "function", .Big_Int = "bigint",
	.Index = "index", .Input = "input", .Groups = "groups", .Last_Index = "lastIndex", .Source = "source", .Raw = "raw", .Writable = "writable",
	.Enumerable = "enumerable", .Configurable = "configurable", .To_Json = "toJSON", .Then = "then", .Resolve = "resolve",
	.Join = "join", .Exec = "exec", .Flags = "flags", .Size = "size", .Has = "has", .Add = "add", .Private_Constructor = "#constructor", .Throw = "throw",
	.Callee = "callee", .As = "as", .From = "from", .Defer = "defer", .Using = "using", .Default_Export = "*default*", // which no name in a script can be
	.Stack_Trace_Limit = "stackTraceLimit",
	.Apply = "apply", .Construct = "construct", .Define_Property = "defineProperty", .Delete_Property = "deleteProperty",
	.Get_Own_Property_Descriptor = "getOwnPropertyDescriptor", .Get_Prototype_Of = "getPrototypeOf", .Is_Extensible = "isExtensible",
	.Own_Keys = "ownKeys", .Prevent_Extensions = "preventExtensions", .Set_Prototype_Of = "setPrototypeOf",
	.Iterator = "Symbol.iterator", .Async_Iterator = "Symbol.asyncIterator", .To_Primitive = "Symbol.toPrimitive", .Has_Instance = "Symbol.hasInstance",
	.To_String_Tag = "Symbol.toStringTag", .Species = "Symbol.species", .Is_Concat_Spreadable = "Symbol.isConcatSpreadable",
	.Match = "Symbol.match", .Match_All = "Symbol.matchAll", .Replace = "Symbol.replace", .Search = "Symbol.search", .Split = "Symbol.split",
	.Dispose = "Symbol.dispose", .Async_Dispose = "Symbol.asyncDispose", .Unscopables = "Symbol.unscopables",
}

// The prototypes that are there from the start
Proto :: enum u8 {
	Object,
	Function,
	Array,
	String,
	Number,
	Boolean,
	Symbol,
	Big_Int,
	Regexp,
	Map,
	Set,
	Weak_Map,
	Weak_Set,
	Weak_Ref,
	Finalization_Registry,
	Promise,
	Date,
	Iterator, // of arrays
	Map_Iterator,
	Set_Iterator,
	String_Iterator,
	Regexp_Iterator,
	Iterator_Base, // of all iterators
	Iterator_Helper,
	Iterator_Wrap,
	Generator,
	Generator_Function,
	Async_Function,
	Async_Iterator_Base,
	Async_Generator,
	Async_Generator_Function,
	Url,
	Url_Params,
	Buffer, // From here to Duration_Format they are made when they are needed: up to Big_Uint64_Array by buffers_ready.
	Data_View,
	Text_Encoder,
	Text_Decoder,
	Typed_Array, // of all those that follow, in the order of View_Item
	Int8_Array,
	Uint8_Array,
	Uint8_Clamped_Array,
	Int16_Array,
	Uint16_Array,
	Int32_Array,
	Uint32_Array,
	Float16_Array,
	Float32_Array,
	Float64_Array,
	Big_Int64_Array,
	Big_Uint64_Array,
	Shared_Buffer, // made by shared_make_all
	Disposable_Stack, // these two by stack_class_make
	Async_Disposable_Stack,
	Module_Source, // made by vm_module_source_class
	Duration, // made by temporal_make, up to Zoned_Date_Time
	Instant,
	Plain_Date, // these in the order of Kind
	Plain_Time,
	Plain_Date_Time,
	Plain_Year_Month,
	Plain_Month_Day,
	Zoned_Date_Time,
	Number_Format, // made by intl_make, up to Duration_Format
	Plural_Rules,
	Collator,
	Date_Time_Format,
	List_Format,
	Relative_Time_Format,
	Locale,
	Display_Names,
	Segmenter,
	Segments,
	Segment_Iterator,
	Duration_Format,
	Error,
	Type_Error,
	Range_Error,
	Reference_Error,
	Syntax_Error,
	Uri_Error,
	Eval_Error,
	Aggregate_Error,
	Suppressed_Error,
}

VM :: struct {
	// For the caller to set at any time between two calls
	fuel:             i64, // goes down while a script runs, which ends at 0, unless on_fuel gives more
	on_fuel:          Fuel_Proc, // or nil
	fuel_user_ptr:    rawptr,
	stack_bytes:      int, // how much of the program's own stack a script may take: at least 16 KiB less than there is
	console:          Console_Proc, // or nil
	console_user_ptr: rawptr,
	clock:            Clock_Proc, // or nil: then it is always 1970
	clock_user_ptr:   rawptr,
	random_bytes:     Random_Proc, // or nil: then crypto throws
	random_user_ptr:  rawptr,
	get_subtle:       Native_Proc, // the getter of `crypto.subtle`, or nil: then there is none
	on_import:        Import_Proc, // or nil: then every import() fails
	import_user_ptr:  rawptr,
	on_wait:          Wait_Proc, // or nil: then Atomics.wait throws
	wait_user_ptr:    rawptr,
	utc_offset:       int, // minutes that local time is ahead of UTC, for all dates, if there is no zone
	zone:             Zone, // of the user, by `zone_set`
	host_roots:       proc "contextless" (vm: ^VM, user_ptr: rawptr), // or nil, as the next two. host.odin
	host_sweep:       proc "contextless" (vm: ^VM, user_ptr: rawptr),
	host_error:       proc "contextless" (vm: ^VM, user_ptr: rawptr, name, message: string) -> (v: Value, ok: bool), // or nil. A DOMException
	on_uncaught:      proc "contextless" (vm: ^VM, user_ptr: rawptr, caught: Caught), // from a job. Without it, vm_drain_microtasks ends with it
	host_due:         bool, // the host set it in a native, and wants `on_host_due` right after it
	on_host_due:      proc "contextless" (vm: ^VM, user_ptr: rawptr) -> bool, // it can call scripts. False as in a native
	host_user_ptr:    rawptr, // for all of these
	can_evaluate:     bool, // text that a script has made itself, with `eval` and `new Function`. Off at first
	modules_most:     u32, // that the host may have at a time, up to 65,535

	// Of what went wrong, until the next call
	error:            Error,
	exception:        Value,
	error_line:       u32, // 0 if it is not known. `vm_error_name` says of what
	error_column:     u32,

	heap:             [^]u8,
	granules:         u32, // that are there
	on_more:          proc "contextless" (vm: ^VM, user_ptr: rawptr, bytes: int) -> int, // or nil: more memory right behind the heap, at least that much, and how much it is. 0 if there is none
	frontier:         u32, // blocks have been made up to here
	limit:            u32, // how far that may go before there is a collection
	bins:             [BINS]u32, // free blocks by size
	bins_used:        u64, // of those below SMALL_MOST
	gray:             u32, // marked blocks that were not looked into yet
	ready:            u32, // entries of a WeakMap whose key was just marked, as `entry_index` counts
	weak:             ^Weak, // what was marked that refers to something without keeping it
	job_count:        u32, // which job runs, for WeakRef
	registries:       ^Finalization_Registry, // that have to call their functions, the first one
	registries_last:  ^Finalization_Registry, // the same, only there if that is
	used:             u32, // granules that were in use after the last collection
	collections:      u32,
	phase:            Phase, // of a collection that runs
	compiling:        int,
	temps:            [TEMPS_MOST]^Header,
	temps_count:      int,

	stack_end:        uintptr, // of the program: where recursion has to stop
	stack:            [^]Value,
	stack_size:       int,
	top:              int,
	frames:           [^]Frame,
	frames_most:      int,
	frame_count:      int,
	depth:            int, // calls from natives
	missing:          Value, // the name of the last property that was not there. It is only compared and shown while its code runs,
	missing_at:       int, // and this is where on the stack it should be
	error_place:      Place, // of the error. It stays after that was caught, as a `finally` throws it again
	caught:           Value, // what was caught last, which that place is of
	open_cells:       ^Cell,
	callee:           ^Function, // the native that runs
	new_target:       Value, // of that, or UNDEFINED if it was not called with new

	atoms:            [^]^String,
	atom_capacity:    u32,
	atom_count:       u32,
	characters:       [128]^String,
	names:            [Name]Value,
	last_match:       Last_Match,
	protos:           [Proto]^Object,

	global:           ^Object, // that of `scope`
	scope:            ^Scope, // the global variables of whatever has none of its own
	builtins:         u32, // so many entries of `global` are from the engine and the classes of the host, see `vm_builtins_end`
	jobs:             ^Array, // that wait for vm_drain_microtasks
	jobs_done:        u32, // of those
	is_draining:      bool, // they run
	rejections:       ^Array, // promises for vm_rejection_next
	waiters:          ^Array, // of Atomics.waitAsync, or nil. atomics.odin
	retained:         ^Array, // by the host
	modules:          ^Array, // for the host, by their Module_Id, or nil
	module_stamp:     u32, // of the last search through modules
	async_order:      u32, // of the last module that had to wait
	evaluating:       bool, // modules, and one can run a script
	classes:          ^Object, // the constructor of each Class that is made, or nil
	has_buffers:      bool, // buffers_ready is through
	random:           math.Random, // for Math.random
	joins:            ^Join, // on the stack of the program
}

/*
Makes everything that is there before a script runs. All of `memory` belongs to the VM from then on, and has to stay where
it is, as the VM itself. A sixteenth of it is for the variables of functions that run. False if it is too small.
A host that sets `VM.on_more` after this can begin with little: it is asked for more, which has to follow what is there.
*/
vm_init :: proc "contextless" (vm: ^VM, memory: []u8, seed: u64 = 0) -> bool {
	intrinsics.mem_zero(vm, size_of(VM))
	if len(memory) < MEMORY_BYTES_LEAST {
		return false
	}
	SLOTS_PER_FRAME :: 12 // our choice: a function that calls itself can go as deep as the stack is, most of the time
	start := (uintptr(raw_data(memory)) + GRANULE - 1) &~ (GRANULE - 1)
	end := uintptr(raw_data(memory)) + uintptr(len(memory))
	vm.stack_size = min(len(memory) / 16 / size_of(Value), 1 << 17)
	vm.stack = ([^]Value)(start)
	start += uintptr(vm.stack_size * size_of(Value))
	vm.frames_most = vm.stack_size / SLOTS_PER_FRAME
	vm.frames = ([^]Frame)(start)
	start = (start + uintptr(vm.frames_most * size_of(Frame)) + GRANULE - 1) &~ (GRANULE - 1)
	vm.heap = ([^]u8)(start)
	vm.granules = u32(min((end - start) / GRANULE, uintptr(GRANULES_MOST)))
	vm.frontier = 1
	vm.limit = vm.granules / 2
	vm.fuel, vm.stack_bytes, vm.modules_most = FUEL, STACK_BYTES, MODULES_MOST
	vm.random.state = seed
	return setup(vm)
}

@(private="file")
setup :: proc "contextless" (vm: ^VM) -> bool {
	for &c, i in vm.characters {
		c = string_reserve(vm, 1, false)
		(c != nil) or_return
		narrow(c)[0] = u8(i)
		vm.temps_count = 0
	}
	for text, name in NAMES {
		s := string_static(vm, text)
		(s != nil) or_return
		if name >= .Iterator && name <= .Unscopables {
			symbol := (^Symbol)(block_new(vm, .Symbol, size_of(Symbol)))
			(symbol != nil) or_return
			symbol.description = string_value(s)
			vm.names[name] = pointer_value(.Symbol, symbol)
		} else if name < .Iterator {
			atom := string_atom(vm, s)
			(atom != nil) or_return
			vm.names[name] = string_value(atom)
		}
		vm.temps_count = 0
	}
	for word in RESERVED {
		s := string_static(vm, word.text)
		(s != nil) or_return
		atom := string_atom(vm, s)
		(atom != nil) or_return
		atom.extra = u32(word.token)
		// It has to stay, or the next one with this text would be a name.
		array_keep(vm, string_value(atom)) or_return
		vm.temps_count = 0
	}
	builtins_setup(vm) or_return
	vm.temps_count = 0
	return true
}

// Keeps something for as long as the VM is there.
@(private="file")
array_keep :: proc "contextless" (vm: ^VM, v: Value) -> bool {
	if vm.retained == nil {
		vm.retained = array_new(vm)
		(vm.retained != nil) or_return
	}
	return array_push(vm, vm.retained, v)
}

// Ready for a call from the host. What went wrong before does not matter any more.
@(private)
enter :: proc "contextless" (vm: ^VM) {
	no_collection(vm)
	if vm.depth == 0 {
		here: u8 = ---
		vm.stack_end = uintptr(&here) - uintptr(vm.stack_bytes)
		vm.error, vm.exception, vm.caught, vm.error_place, vm.error_line, vm.error_column = .None, UNDEFINED, UNDEFINED, {}, 0, 0
	}
}

// Forgets what was noted since `temps`, but not the result.
@(private)
leave :: proc "contextless" (vm: ^VM, temps: int, result := UNDEFINED) -> (value: Value, error: Error) {
	if vm.depth == 0 {
		vm.job_count += 1
	}
	error_tell(vm)
	vm.temps_count = temps if vm.depth > 0 else 0
	return keep(vm, result), vm.error
}

/*
Runs a script. The result is the value of its last expression. `name` and the number of its first line are for errors.

`base` is a string, the address that names in `import()` count from, or UNDEFINED if that is `name`.

The result, like any Value that the host gets or makes, stays as it is until the next `vm_eval`, `vm_call` or
`vm_drain_microtasks` returns. After that it is only there if something that the VM keeps refers to it, or `vm_retain` was
told. A host that makes hundreds of them between two calls sets `VM.temps_count` back itself, as natives do (heap.odin).
*/
vm_eval :: proc "contextless" (vm: ^VM, source: string, name := "", line: u32 = 1, owner: u32 = 0, scope: ^Scope = nil, base := UNDEFINED) -> (result: Value, error: Error) {
	enter(vm)
	temps := vm.temps_count
	keep(vm, base)
	scope := scope if scope != nil else vm.scope
	f := function_from_source(vm, source, name, line, owner = owner, scope = scope, base = base)
	if f != nil {
		result, _ = call(vm, object_value(f), object_value(scope.global))
	}
	return leave(vm, temps, result)
}

// What a text is
@(private)
Goal :: enum u8 {
	Script,
	Eval, // https://262.ecma-international.org/11.0/#sec-performeval
	Function, // one in parentheses, and nothing else
	Module, // https://262.ecma-international.org/16.0/#prod-Module
}

// Base and owner of the script that runs, as for `vm_eval`, or UNDEFINED and 0. For a text that the host runs later for that script
vm_origin_running :: proc "contextless" (vm: ^VM) -> (base: Value, owner: u32) {
	if vm.frame_count == 0 {
		return UNDEFINED, 0
	}
	code := vm.frames[vm.frame_count - 1].function.code
	if code == nil || code.source == nil {
		return UNDEFINED, 0
	}
	return code.source.base, code.source.owner
}

// A script as a function, or nil if something is wrong with it, which was thrown then. A Function has its
// body behind `brace`: whatever else the text is, it is none if there are others or it ends earlier. `around` is what a direct
// `eval` is in. `module` gets what the text of one says about others. Without a `base`, that of `eval` and `new Function` is the one of the
// script that runs, along with its owner, and any other text counts from its name.
@(private)
function_from_source :: proc "contextless" (vm: ^VM, text, name: string, line: u32, goal := Goal.Script, brace := 0, scopes := 0, around: ^Function = nil, module: ^Module = nil, owner: u32 = 0, scope: ^Scope = nil, base := UNDEFINED) -> ^Function {
	if len(text) >= 1 << 31 {
		abort(vm, .Out_Of_Memory)
		return nil
	}
	if !burn(vm, len(text) >> 2) {
		return nil
	}
	temps := vm.temps_count
	compile_room(vm, len(text), int(around.code.lazy.count) if around != nil else 0)
	source := source_new(vm, text, name, line)
	if source == nil {
		return nil
	}
	source.owner = owner
	if base != UNDEFINED {
		source.base = base
	} else if goal == .Eval || goal == .Function {
		if of, number := vm_origin_running(vm); of != UNDEFINED {
			source.base, source.owner = of, number
		}
	}
	if scope != nil {
		source.scope = scope
	} else if around != nil {
		source.scope = around.code.source.scope
	}
	p := Parser{vm = vm, source = source_text(source), goal = goal, brace = brace, withs = scopes}
	if module != nil {
		source.module, module.source = module, source
		p.module, p.is_module, p.strict = module, true, true
	}
	if around != nil {
		lazy := around.code.lazy
		p.withs, p.vars, p.around, p.names = int(lazy.withs), int(lazy.vars), lazy.around, lazy_names(lazy)
		p.state = lazy.around & {.In_Function, .In_Method, .In_Field}
		p.strict = .Strict in around.code.traits
	}
	code := compile(vm, &p, source)
	if code == nil {
		if vm.error == .None {
			buffer: [64]u8
			if p.why_name == UNDEFINED {
				throw_error(vm, .Syntax_Error, "%s", p.why)
			} else {
				throw_error(vm, .Syntax_Error, "%s%s'", p.why, key_text(p.why_name, buffer[:]))
			}
			if vm.error == .Thrown {
				place := Place{source, u32(p.why_at)}
				trace_take(vm, (^Error_Object)(as_object(vm.exception)), place)
				vm.error_place = place
			}
		}
		vm.temps_count = temps
		return nil
	}
	vm.temps_count = temps
	keep(vm, pointer_value(.Internal, code))
	f := closure_new(vm, code, nil)
	if f == nil || around == nil {
		return f
	}
	// It finds its variables where the function around it would.
	count := int(around.code.capture_count)
	cells := raw_new(vm, ^Cell, count)
	if cells == nil {
		return nil
	}
	copy(cells[:count], around.cells[:count])
	vm.fuel -= i64(count >> 3)
	f.cells, f.home, f.data[0] = cells, around.home, around.data[0]
	code.capture_count = around.code.capture_count // So many are marked. It is the only function with this code.
	return f
}

/*
Makes a function from its body, as for `onclick="..."` in a page. This is for text of the page, so it does not need
`can_evaluate`. `name` and `params` are names that the host has chosen, but nothing that is in the body can get out of it.
`source_name` and `line` say where the body begins, for errors, and `base` is as for `vm_eval`.

What the body does not declare itself is looked for in `scopes` before the global variables, from the last to the first. HTML
wants the document, the form that the element belongs to, and the element. One that is no object, such as the form of an
element without one, is passed over. `scope` has the global variables, or nil for those of the page.
https://html.spec.whatwg.org/multipage/webappapis.html#getting-the-current-value-of-the-event-handler
*/
vm_function :: proc "contextless" (vm: ^VM, name: string, params: []string, body: string, source_name := "", line: u32 = 1, scope: ^Scope = nil, base := UNDEFINED, scopes: ..Value) -> (result: Value, error: Error) {
	enter(vm)
	temps := vm.temps_count
	if len(scopes) > WITHS_MOST {
		throw_error(vm, .Range_Error, "Too many scopes")
		return leave(vm, temps, UNDEFINED)
	}
	keep(vm, base)
	for scope in scopes {
		keep(vm, scope)
	}
	list := builder(vm)
	for param, i in params {
		put_text(&list, "," if i > 0 else "")
		put_text(&list, param)
	}
	if head, ok := builder_done(&list); ok {
		if text := string_new(vm, body); text != nil {
			result, _ = function_from_text(vm, {}, name, as_string(head), text, source_name, line - 2, scope if scope != nil else vm.scope, base, ..scopes) // The line can wrap.
		}
	}
	return leave(vm, temps, result)
}

// Calls a function of a script from outside. A native uses `call`.
vm_call :: proc "contextless" (vm: ^VM, f, this: Value, args: ..Value) -> (result: Value, error: Error) {
	enter(vm)
	temps := vm.temps_count
	result, _ = call(vm, f, this, ..args)
	return leave(vm, temps, result)
}

// Runs what waits for promises, and what that leads to, until nothing is left. An event loop does this after each call.
// The functions of a FinalizationRegistry are called here too. What one of them throws is returned, and the rest is left for
// the next time.
vm_drain_microtasks :: proc "contextless" (vm: ^VM) -> Error {
	if vm.evaluating { // A module calls the host, which calls this. A job could go on with modules that are gone through now.
		return .None
	}
	enter(vm)
	temps := vm.temps_count
	vm.depth += 1 // What it tells the host can call back.
	jobs_run(vm)
	vm.depth -= 1
	_, error := leave(vm, temps)
	return error
}

// For a native that has called a function of a script, as the host does with those that listen to an event: if no other
// script waits below it, what waits for promises comes next. https://html.spec.whatwg.org/multipage/webappapis.html#clean-up-after-running-script
vm_checkpoint :: proc "contextless" (vm: ^VM) -> bool {
	if vm.frame_count > 0 || vm.is_draining || vm.evaluating || vm.error != .None {
		return vm.error == .None
	}
	temps := vm.temps_count
	defer vm.temps_count = temps
	return jobs_run(vm)
}

// The global object, whose properties are the global variables
vm_global :: proc "contextless" (vm: ^VM) -> Value {
	return object_value(vm.global)
}

// A property of any value but undefined and null. A getter may run.
vm_get_prop :: proc "contextless" (vm: ^VM, from: Value, name: string) -> (value: Value, error: Error) {
	enter(vm)
	temps := vm.temps_count
	keep(vm, from) // It may be the exception, which nothing else has any more.
	if key, ok := key_of(vm, name); ok {
		vm.depth += 1
		value, _ = get(vm, from, key)
		vm.depth -= 1
	}
	error_tell(vm)
	vm.temps_count = temps
	return keep(vm, value), vm.error
}

vm_set_prop :: proc "contextless" (vm: ^VM, to: Value, name: string, value: Value) -> Error {
	enter(vm)
	temps := vm.temps_count
	defer vm.temps_count = temps
	keep(vm, to)
	keep(vm, value)
	if key, ok := key_of(vm, name); ok {
		vm.depth += 1
		set(vm, to, key, value)
		vm.depth -= 1
	}
	error_tell(vm)
	return vm.error
}

// A function of the host as a property of an object, or of the global one if that is nil. In the procedure,
// `vm.callee.user_ptr` is what is given here.
vm_define_native :: proc "contextless" (vm: ^VM, on: ^Object, name: string, native: Native_Proc, arity := 0, user_ptr: rawptr = nil) -> (f: ^Function, ok: bool) {
	temps := vm.temps_count
	defer vm.temps_count = temps
	key := key_of(vm, name) or_return
	f = native_new(vm, key, native, arity)
	(f != nil) or_return
	f.user_ptr = user_ptr
	return f, define(vm, on if on != nil else vm.global, key, object_value(f), HIDDEN)
}

// A property of an object that runs the host when it is read or written. Without `setter` it cannot be written.
vm_define_accessor :: proc "contextless" (vm: ^VM, on: ^Object, name: string, getter: Native_Proc, setter: Native_Proc = nil, user_ptr: rawptr = nil) -> bool {
	temps := vm.temps_count
	defer vm.temps_count = temps
	key := key_of(vm, name) or_return
	values: [2]Value
	for native, i in ([2]Native_Proc{getter, setter}) {
		if native != nil {
			f := native_new(vm, key, native, i)
			(f != nil) or_return
			f.user_ptr = user_ptr
			f.prefix = .Get if i == 0 else .Set
			values[i] = object_value(f)
		}
	}
	return define_accessor(vm, on, key, values[0], values[1], HIDDEN + {.Enumerable})
}

// Keeps a value until `vm_release` gets what is returned here, or 0 if there is no memory.
vm_retain :: proc "contextless" (vm: ^VM, v: Value) -> (slot: u32) {
	keep(vm, v)
	list := vm.retained
	for item, i in list.items[:list.count] {
		if item == HOLE {
			list.items[i] = v
			return u32(i)
		}
	}
	return list.count - 1 if array_push(vm, list, v) else 0
}

vm_retained :: proc "contextless" (vm: ^VM, slot: u32) -> Value {
	return vm.retained.items[slot] if slot > 0 && slot < vm.retained.count else UNDEFINED
}

vm_release :: proc "contextless" (vm: ^VM, slot: u32) {
	if int(slot) >= len(RESERVED) && slot < vm.retained.count {
		vm.retained.items[slot] = HOLE
	}
}

// Frees what nothing refers to any more. This happens by itself when memory is needed.
vm_gc :: proc "contextless" (vm: ^VM) {
	if vm.temps_count <= TEMPS_MOST {
		collect(vm)
	}
}

// Bytes of the heap that are in use, some of them for what the next collection frees
vm_used :: proc "contextless" (vm: ^VM) -> int {
	return int(vm.frontier) * GRANULE
}

// What went wrong, for a person: `TypeError: x is not a function`
vm_error_text :: proc "contextless" (vm: ^VM, buffer: []u8) -> string {
	if vm.error != .Thrown {
		return error_text(vm.error)
	}
	v, place, line, column := vm.exception, vm.error_place, vm.error_line, vm.error_column
	enter(vm) // or nothing would run
	temps := vm.temps_count
	defer vm.temps_count = temps
	keep(vm, v)
	text := error_text(.Thrown)
	if s, ok := to_string(vm, v); ok {
		text = string_text(s, buffer)
		text = string(buffer[:copy(buffer, text)])
	}
	vm.error, vm.exception, vm.error_place, vm.error_line, vm.error_column = .Thrown, v, place, line, column
	return text
}
