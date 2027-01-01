#+vet !unused-procedures
package js

import "base:intrinsics"

/*
A value of the language in 64 bits. A number is an f64 with all its bits inverted. No operation of the processor makes a
NaN whose upper 16 bits are 0xFFF9 or more, so inverted, all that is below 7 << 48 is free: 16 bits of tag, and 48 of a
pointer or a small number. This way the zero value is `undefined`.

A whole number that fits in an i32 can be in either form, Int or f64: arithmetic on the first is a lot faster where
floats are emulated.
*/
Value :: distinct u64

Tag :: enum u64 {
	Special, // the constants below
	Object,
	String,
	Symbol,
	Big_Int, // bigint.odin
	Internal, // Cell, Accessor, Code or Scope: never seen by a script
	Int,
}

TAG_SHIFT    :: 48
NUMBER_LEAST :: Value(7 << TAG_SHIFT)
POINTER_MASK :: 1 << TAG_SHIFT - 1

UNDEFINED :: Value(0)
NULL      :: Value(1)
FALSE     :: Value(2)
TRUE      :: Value(3)
HOLE      :: Value(4) // nothing at all: a variable before its declaration, an item an array lacks, a deleted key

// Only in Values
ARRAY_BEGINS  :: Value(5)
OBJECT_BEGINS :: Value(6)

tag_of :: #force_inline proc "contextless" (v: Value) -> u64 {
	return u64(v) >> TAG_SHIFT
}

is_object :: #force_inline proc "contextless" (v: Value) -> bool {
	return tag_of(v) == u64(Tag.Object)
}

is_string :: #force_inline proc "contextless" (v: Value) -> bool {
	return tag_of(v) == u64(Tag.String)
}

is_symbol :: #force_inline proc "contextless" (v: Value) -> bool {
	return tag_of(v) == u64(Tag.Symbol)
}

is_int :: #force_inline proc "contextless" (v: Value) -> bool {
	return tag_of(v) == u64(Tag.Int)
}

is_number :: #force_inline proc "contextless" (v: Value) -> bool {
	return v >= Value(u64(Tag.Int) << TAG_SHIFT)
}

is_bool :: #force_inline proc "contextless" (v: Value) -> bool {
	return v == TRUE || v == FALSE
}

is_nullish :: #force_inline proc "contextless" (v: Value) -> bool {
	return v <= NULL
}

is_callable :: proc "contextless" (v: Value) -> bool {
	return is_object(v) && as_object(v).kind == .Function
}

// Not checked: the caller knows the tag.
as_pointer :: #force_inline proc "contextless" (v: Value) -> rawptr {
	return rawptr(uintptr(u64(v) & POINTER_MASK))
}

as_object :: #force_inline proc "contextless" (v: Value) -> ^Object {
	return (^Object)(as_pointer(v))
}

as_string :: #force_inline proc "contextless" (v: Value) -> ^String {
	return (^String)(as_pointer(v))
}

as_int :: #force_inline proc "contextless" (v: Value) -> i32 {
	return i32(u32(v))
}

// Of anything that is_number
as_number :: #force_inline proc "contextless" (v: Value) -> f64 {
	return f64(as_int(v)) if is_int(v) else transmute(f64)~u64(v)
}

pointer_value :: #force_inline proc "contextless" (tag: Tag, pointer: rawptr) -> Value {
	return Value(u64(tag) << TAG_SHIFT | u64(uintptr(pointer)))
}

object_value :: #force_inline proc "contextless" (o: ^Object) -> Value {
	return pointer_value(.Object, o)
}

string_value :: #force_inline proc "contextless" (s: ^String) -> Value {
	return pointer_value(.String, s)
}

bool_value :: #force_inline proc "contextless" (b: bool) -> Value {
	return TRUE if b else FALSE
}

int_value :: #force_inline proc "contextless" (i: i32) -> Value {
	return Value(u64(Tag.Int) << TAG_SHIFT | u64(u32(i)))
}

// For the result of an operation on numbers, whose NaN is one of the processor's
float_value :: #force_inline proc "contextless" (f: f64) -> Value {
	return Value(~transmute(u64)f)
}

// Any f64 at all, in the shorter form if there is one
number_value :: proc "contextless" (f: f64) -> Value {
	if f != f {
		return float_value(transmute(f64)u64(0x7FF8 << TAG_SHIFT))
	}
	if whole, ok := whole_i32(f); ok {
		return int_value(whole)
	}
	return float_value(f)
}

count_value :: #force_inline proc "contextless" (count: int) -> Value {
	return int_value(i32(count)) if count >= -1 << 31 && count < 1 << 31 else float_value(f64(count))
}

// False for -0, which an i32 does not have
whole_i32 :: #force_inline proc "contextless" (f: f64) -> (whole: i32, ok: bool) {
	if !(f >= -(1 << 31) && f <= 1 << 31 - 1) {
		return
	}
	whole = i32(f)
	return whole, f64(whole) == f && (whole != 0 || transmute(u64)f == 0)
}

// -- What is on the heap --

Kind :: enum u8 {
	Free,
	Raw, // items, characters or code that belong to one of the others, which marks what is in them
	String,
	Symbol,
	Cell,
	Accessor,
	Code,
	Values,
	Source,
	Scope,
	Big_Int,
	// From here on it is an Object.
	Object,
	Array,
	Arguments,
	Function,
	Error,
	Wrapper,
	Proxy, // proxy.odin. One that can be called is a Function
	Date, // a Wrapper around its time
	Map,
	Set,
	Weak_Map,
	Weak_Set,
	Weak_Ref,
	Finalization_Registry,
	Regexp,
	Promise,
	Iterator,
	Iterator_Helper, // iterator.odin
	From_Async, // from_async.odin. No script ever has it
	Disposable_Stack, // dispose.odin. That of a scope no script ever has
	Async_Disposable_Stack,
	Generator,
	Async_Generator,
	Coroutine, // an async function that waits. No script ever has it
	Host,
	Module, // module.odin
	Url,
	Url_Params,
	Buffer, // buffer.odin, with the next two
	View, // Int8Array and the others
	Data_View,
	Text_Encoder,
	Text_Decoder,
	Duration, // of Temporal, up to Zoned_Date_Time
	Instant,
	Plain_Date,
	Plain_Time,
	Plain_Date_Time,
	Plain_Year_Month,
	Plain_Month_Day,
	Zoned_Date_Time,
	Number_Format, // of Intl, from here on: intl_number.odin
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
}

Flag :: enum u16 {
	Marked,
	Wide, // String: of UTF-16 units, not of ASCII
	Read_Only, // Cell: a const. Object: what JSON.rawJSON made
	Closed, // Object: takes no new properties
	Sealed, // Array: none of its items can be deleted
	Frozen, // Array: nor can any of them change
	Fixed_Length, // Array: nor its length
	Sparse, // Object: some of its table's keys may be numbers, which are then items of an array that are not with the others
	Has_Fields, // Function: name, length and prototype are among its properties
	Private, // Symbol: a #name, which only code in its class can use as a key
	Registered, // Symbol: of Symbol.for, which anyone can ask for again
	Held_Weakly, // Object: is or was the key or target of something weak
	Proxy, // Object: what is asked of it runs a script. See proxy.odin
	Negative, // Big_Int: below 0
	Variables, // Object: those that an `eval` has declared, which no script may get
	Awaited, // while collecting: `link` leads to the entries of WeakMaps that have it as their key
}

// In front of each block of the heap
Header :: struct {
	size:  u32, // in granules, with this
	link:  u32, // the next gray block while collecting, the next free one if it is free
	kind:  Kind,
	flags: bit_set[Flag; u16],
	using _: struct #raw_union {
		extra:       u32, // String: which keyword it is. Raw: the bytes that strings use of it
		tag:         u32, // Host: for the host
		digit_count: u32, // Big_Int: of those behind this
	},
}

#assert(size_of(Header) == GRANULE)

/*
Characters, which never change. Those in ASCII take a byte each and are an Odin string as they are, others are UTF-16 as
in the specification. They follow the String itself, or are part of what `owner` holds: a slice does not copy, and
something put behind a string that ends where the used part of its owner ends does not either.
https://262.ecma-international.org/11.0/#sec-ecmascript-language-types-string-type
*/
String :: struct {
	using header: Header,
	data:         rawptr,
	owner:        ^Header, // or nil
	atom:         ^String, // the one string with this text that is a key, or nil if not known yet
	length:       u32, // in characters
	hash:         u32, // or 0 if not known yet
}

Symbol :: struct {
	using header: Header,
	description:  Value,
}

// A variable that a closure has: on the stack while its function runs, in its Coroutine while that is suspended, and in the
// cell afterwards
Cell :: struct {
	using header: Header,
	at:           ^Value,
	closed:       Value, // or, if `at` is in a Coroutine, the block of its values, which this keeps alive
	next:         ^Cell, // of those still on the stack, from the top down
}

Accessor :: struct {
	using header: Header,
	get, set:     Value,
}

Property_Flag :: enum u32 {
	Writable,
	Enumerable,
	Configurable,
	Accessor, // the value is an Accessor
	Lazy, // and so is this one not: it points to a Method, whose function is made when it is asked for. See method_make
	Class, // with Lazy: to a Class
	Row, // with Lazy: to an Accessor_Row
	Bytes, // with Lazy: it is among BUFFER_NAMES
	Family, // with Lazy: to a Family_Proc
}

Property_Flags :: bit_set[Property_Flag; u32]

PLAIN  :: Property_Flags{.Writable, .Enumerable, .Configurable}
HIDDEN :: Property_Flags{.Writable, .Configurable} // as built-in methods are

Entry :: struct {
	key:   Value, // HOLE once deleted
	value: Value,
	next:  u32, // in the same bucket, + 1
	using _: struct #raw_union {
		flags: Property_Flags, // of a property
		order: u32, // of an entry in a Map or Set
		wait:  u32, // of an entry in a WeakMap, while collecting: the next one that waits, as `entry_index` counts
	},
}

// Keys in the order in which they came, with buckets once there are more than a few
Table :: struct {
	entries:  [^]Entry, // and behind them the buckets
	count:    u32, // with the deleted ones
	live:     u32,
	capacity: u32,
	order:    u32, // of the next entry
}

Object :: struct {
	using header: Header,
	proto:        ^Object,
	table:        Table,
}

// Items from `count` up to `length` are not there.
Array :: struct {
	using object: Object,
	items:        [^]Value,
	count:        u32,
	capacity:     u32,
	length:       u32,
}

// arguments.odin
Arguments :: struct {
	using array: Array,
	cells:       [^]^Cell, // of the parameters that the first items are tied to, each of them or nil
	mapped:      u32, // so many
}

/*
A procedure of the host. `args` has as many values as were given; `arg` reads one that may be missing. When it returns
false, it has called one of the throw_* procedures, or something that it called returned false.
*/
Native_Proc :: #type proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool)

Function :: struct {
	using object: Object,
	code:         ^Code, // or nil if it is native
	cells:        [^]^Cell,
	native:       Native_Proc,
	is_class:     bool, // can only be called with new
	is_maker:     bool, // can be called with new
	resumes:      Resume, // of a native one: it does not run, but goes on with a generator
	arity:        u16,
	prefix:       Name_Prefix,
	name:         Value, // or the symbol that it is under
	home:         ^Object, // where `super` begins to look
	data:         [2]Value, // of a native one: whatever it needs. Of an arrow function, [0] is new.target
	user_ptr:     rawptr,
}

// What a script sees in front of the name
Name_Prefix :: enum u8 {
	None,
	Get,
	Set,
}

// What a function that is suspended goes on with: a value, or something that is thrown there, or a return
Resume :: enum u8 {
	None,
	Next,
	Throw,
	Return,
}

Wrapper :: struct {
	using object: Object,
	primitive:    Value,
}

Map :: struct { // and Set
	using object: Object,
	content:      Table,
}

// Something that refers to others without keeping them: a WeakMap, WeakSet, WeakRef or FinalizationRegistry
Weak :: struct {
	using object: Object,
	next:         ^Weak, // that was marked, while collecting
}

Weak_Map :: struct { // and WeakSet
	using weak: Weak,
	content:    Table,
}

Weak_Ref :: struct {
	using weak: Weak,
	target:     Value, // UNDEFINED once it is gone
	job:        u32, // the last one that has seen the target, which has to stay until that is through
}

Finalization_Registry :: struct {
	using weak: Weak,
	cleanup:    Value,
	cells:      [^]Registry_Cell,
	count:      u32,
	capacity:   u32,
	later:      ^Finalization_Registry, // the next one in `VM.registries`
	is_queued:  bool,
}

Registry_Cell :: struct {
	target: Value, // HOLE once it is gone
	token:  Value, // UNDEFINED if it is gone, or there was none
	held:   Value,
}

Regexp :: struct {
	using object: Object,
	source:       Value,
	how:          Regexp_Flags,
	program:      [^]u32,
	length:       u32, // of the program, in words
	groups:       u32,
	registers:    u32,
	names:        ^Array, // of groups, or nil
}

// What the last match was, for RegExp.$1 and the like
Last_Match :: struct {
	text:   ^String, // or nil if there was none yet
	input:  ^String, // the same, unless a script has set it
	groups: u32, // with the whole match as the first
	ends:   [11][2]i32, // the match, the first nine groups, and the last group
}

Promise_State :: enum u8 {
	Pending,
	Fulfilled,
	Rejected,
}

Promise :: struct {
	using object: Object,
	state:        Promise_State,
	is_handled:   bool, // something waited for it
	is_reported:  bool, // the host was told that nothing did
	phase:        Import_Phase, // of `import()`, for `vm_import_run`
	type:         Module_Type, // the same, for the host
	value:        Value,
	reactions:    ^Array,
}

Iterator_Kind :: enum u8 {
	Values,
	Keys,
	Entries,
}

Iterator :: struct {
	using object: Object,
	target:       Value, // UNDEFINED once it is done
	index:        u32,
	order:        u32, // of the entry before, in a Map or Set
	what:         Iterator_Kind,
	source:       Proto, // whose `next` goes on with it
}

Coroutine_State :: enum u8 {
	Start, // nothing but its parameters was evaluated yet
	Suspended,
	Running,
	Awaiting,
	Ending, // an async generator that is done, but for what a return gives, which is awaited
	Done,
}

/*
A function that can stop in the middle and go on later, and what a script has of it. While it runs, its variables are on the
stack like those of any other, with this in place of the function. While it does not, they are in `values`, and so are
those that closures have: such a Cell points there.
*/
Coroutine :: struct {
	using object: Object,
	function:     ^Function,
	values:       [^]Value, // `this`, its slots and its operands, with room for as many as there can be
	cells:        ^Cell, // from the top down, as `VM.open_cells`
	waiting:      ^Object, // for what it gives: the Promise of an async function, or an Array of all calls of an async generator
	first:        u32, // of those calls that was not answered
	count:        u32, // of the values, or 0 while it runs
	pc:           u32, // the instruction where it stopped
	state:        Coroutine_State,
	flat:         bool, // whoever goes on with it wants the value, without an object around it
	wrapped:      bool, // but it gave an object with the value, from an iterator that it passes on
}

// Something of the host, such as an element of a page
Host :: struct {
	using object: Object,
	user_data:    rawptr,
	class:        ^Host_Class, // or nil. host.odin
}

Url :: struct {
	using object: Object,
	href:         Value, // in ASCII
	parts:        Url_Parts,
	params:       ^Url_Params, // or nil
}

// Where the parts of an address end or begin in it. One that is not there begins where the next one does.
Url_Parts :: struct {
	scheme_end:            u32, // at the colon
	user, password:        u32, // where they begin: behind the slashes, and at the colon in between
	host, port, path:      u32, // where they begin. In front of the host there may be an @, and the port has its colon
	query, fragment:       u32, // where they begin, with ? and #
}

Url_Params :: struct {
	using object: Object,
	list:         ^Array, // names and values in turn
	url:          ^Url, // or nil
}

Code_Flag :: enum u8 {
	Arrow,
	Strict,
	Has_Rest,
	Has_Arguments,
	Class, // a constructor of a class
	Derived, // of one that extends another
	Method, // cannot be called with new
	Program,
	Has_Initializer, // a constructor of a class with fields, which runs that for each new object
	Generator,
	Async,
	Simple_Parameters, // each is only a name
	Maps_Arguments, // `arguments` is tied to them
	Lazy, // not compiled yet: there is only what `Lazy` has
	Has_Eval, // calls `eval` directly, in itself or in an arrow function of it
	Eval_Vars, // and that can give it new variables: they are in an object, as for a `with` around all but its name. A Program with it is one itself
}

// Where in the source something is, for what a function that is compiled later, or the text of an `eval`, may contain
Around_Flag :: enum u8 {
	Eval, // there is a direct `eval` in it, so it needs all variables around it
	In_Function, // so there is new.target
	In_Method, // so there is `super`
	In_Derived, // and it can be called
	Has_Initializer, // and gives fields to the object then
	In_Field, // of a class, where `arguments` is a mistake
	In_Parameters, // whose names an `eval` cannot declare again
}

Code :: struct {
	using header: Header,
	insts:        [^]u32,
	constants:    [^]Value,
	captures:     [^]Capture,
	handlers:     [^]Handler,
	lines:        [^]Line,
	source:       ^Source,
	lazy:         ^Lazy, // until it is called for the first time
	from, to:     u32, // the part of it that is this function. `to` is 0 if no script has written it
	name:         Value,
	inst_count:   u32,
	constant_count, capture_count, handler_count, line_count: u32,
	params:       u32, // without the rest
	slots:        u32, // parameters and all other variables
	stack:        u32, // on top of those
	rest_slot, arguments_slot: u32,
	arity:        u16,
	traits:       bit_set[Code_Flag; u16],
}

// What a function needs to be compiled later, with the variables of the functions around it behind this. Where those are is
// known once the function around it is compiled: the captures lead to cells in the same order.
Lazy :: struct {
	at:       u32, // where its parameters begin, or all of an arrow function
	count:    u32, // variables
	arity:    u16,
	is_named: bool, // it can call itself by its name
	withs:    u8, // so many are around it
	vars:     u8, // of the text of an `eval`: which of those has the new variables of the function, or 0 for global ones
	around:   bit_set[Around_Flag; u8],
}

// What a run of constants in an array or object literal is made from, with `count` of them behind this. An array or object in
// it is ARRAY_BEGINS or OBJECT_BEGINS and how many items it has, and then those. An item of an object is a key and a value.
Values :: struct {
	using header: Header,
	count, items: u32, // Items are those of the literal itself, not of what is in it.
}

@(private)
values_of :: #force_inline proc "contextless" (v: ^Values) -> []Value {
	return ([^]Value)(uintptr(v) + size_of(Values))[:v.count]
}

Capture :: struct {
	index:   i32, // a slot of the function around it, or one of its captures
	using _: bit_field u32 {
		to:       u32  | 31, // which cell of the function it is. Those of many are sorted by where they are from.
		is_local: bool | 1,
	},
}

// What goes on at `target` if something is thrown between `from` and `to`. Inner ones come first.
Handler :: struct {
	from, to, target: u32,
	slot:             u32, // cells of variables from here on are closed
}

// From this instruction on, up to the next of these, all is for what begins at `from` in the source.
Line :: struct {
	inst, from: u32,
}

// The block of something that `raw_new` made
header_of :: #force_inline proc "contextless" (raw: rawptr) -> ^Header {
	return (^Header)(uintptr(raw) - size_of(Header))
}

header_value :: #force_inline proc "contextless" (v: Value) -> ^Header {
	return (^Header)(as_pointer(v))
}

// A key that no script can get hold of
@(private)
is_private :: proc "contextless" (key: Value) -> bool {
	return is_symbol(key) && .Private in header_value(key).flags
}

is_array :: #force_inline proc "contextless" (v: Value) -> bool {
	return is_object(v) && as_object(v).kind == .Array
}

arg :: #force_inline proc "contextless" (args: []Value, index: int) -> Value {
	return args[index] if index < len(args) else UNDEFINED
}

@(private)
hash_mix :: #force_inline proc "contextless" (x: u64) -> u32 {
	return u32(x * 0x9E37_79B9_7F4A_7C15 >> 32)
}

@(private)
bits_for :: #force_inline proc "contextless" (n: u32) -> u32 {
	return 32 - intrinsics.count_leading_zeros(n)
}
