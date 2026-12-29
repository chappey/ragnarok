package js

/*
From the tree to instructions for a stack machine. An instruction is a u32: its Op, and above that a signed operand of
24 bits. A few have more words behind them.

Each function has its variables in slots of a frame, and its operands on top of them. All that a statement needs for
longer than an expression, such as the iterator of a loop, has a slot too. So between statements there are no operands,
and a jump out of a statement has nothing to take away.

A function is not compiled with the script, but when it is called for the first time: most of those of a page never are.
When the script is read each one goes through here all the same, without anything being made, as its mistakes are those of
the script. That also finds the variables that it needs of the functions around it, and where those are is all that is
kept until then, with its place in the source. Only what is called right where it is written is compiled at once.
*/

Op :: enum u8 {
	// In the order of Token, from Add on
	Add, Subtract, Multiply, Divide, Remainder, Power, Shift_Left, Shift_Right, Shift_Right_Zero, Bit_And, Bit_Or, Bit_Xor,
	Less, Greater, Less_Equal, Greater_Equal, Equal, Not_Equal, Strict_Equal, Strict_Not_Equal, In, Instance_Of,
	Constant, // index
	Int, // the number
	Undefined, Null, True, False,
	Pop, Dup,
	Dup_2, // the upper two
	Roll, // n: takes the one below n others to the top
	Pick, // n: puts a copy of the one below n others on top
	Insert, // n: puts a copy of the top below n others
	Nip, // n: drops n from below the top
	Get_Local, Get_Local_Checked, Set_Local, Set_Local_Checked, Put_Local, // slot. Put takes the value away, Set does not. Checked ones have the name in a word
	Holes, // slot, and a word: how many
	Get_Cell, Get_Cell_Checked, Set_Cell, Set_Cell_Checked, // index
	Close, // slot: the cells of variables from here on
	Get_Global, Get_Global_Maybe, // name, and two words for a hint. Maybe: no error, for typeof
	Set_Global, // name
	Define_Lexical, Define_Constant, Put_Lexical, Define_Var, Define_Function, // name
	Throw_Constant, // name
	Get_Property, Get_Method, Set_Property, // name, and a word for a hint. Method: object -> function object
	Get_Index, Get_Index_Method, Set_Index,
	Delete_Property, // name
	Delete_Index,
	Super_Base, // slot: puts the prototype of the object of the method there, or null
	Get_Super, // the same slot: this key -> value
	Set_Super, // the same slot: this key value -> value
	New_Object,
	New_Array, // how many values are on the stack
	Array_Push, Array_Hole, Array_Spread, // array ... -> array
	Add_Items, // index of Values: array or object, the same
	Define_Field, // name: object value -> object
	Define_Index, // object key value -> object
	Define_Method, // Method_Flags: object key function -> object
	Set_Proto, // object value -> object
	To_Key, // 1 if only an object, as others can be converted twice. value -> key
	Set_Name, // key function -> the same, but it has the name now, if it had none
	Set_Home, // n: the function on top belongs to the object below n others
	New_Private, // description -> name
	Get_Private, Get_Private_Method, // object name -> value, and a word for a hint. Method: -> function object
	Set_Private, // object name value -> value
	Define_Private, // Method_Flags: object name value -> object
	Has_Private, // name object -> whether it is there
	Copy_Properties, // object source -> object
	Object_Rest, // source keys -> object
	Closure, // index
	New_Class, // index, and Class_Flags: a superclass if there is one -> constructor prototype
	Call, New, // how many arguments: function this arguments -> result
	Call_Spread, New_Spread, // function this array -> result
	Tail_Call, Tail_Call_Spread, // the same as without Tail, but nothing is left to do then except to return the result
	Super_Class, // -> constructor undefined
	Super_Call, Super_Call_Spread,
	Set_This, // slot of this, checked to be empty
	Set_This_Cell,
	New_Target, Callee, Import_Meta,
	Import, // 1 if it is deferred: what is asked for, and options or undefined -> promise
	Return,
	Negate, To_Number, Not, Bit_Not, Increment, Decrement, Typeof,
	Increment_Local, Decrement_Local, // slot
	Template, // how many: strings and values -> string
	Regexp, // index of the pattern, and two words: of the flags, and of the last object that it made
	Check_Object, // for a pattern: nothing has no properties
	To_Object,
	Eval, // so many arguments, or -1 if they are in an array: f, this, arguments, scope -> f, this, arguments. A call follows
	Can_Define, // name, and a Global_Kind: throws if it cannot be a global variable
	Define_Inside, // name, cell of the object that has it, whether it is a function on the stack: a variable of an `eval`
	Delete_Global, // name
	With_Find, // name: object -> the object if a `with` for it has that name, or undefined
	With_This, // object -> it, or undefined if it is what an `eval` has its variables in
	With_Check, // name, how many are above the object: asks it for the name again. Strict code throws if it has lost that
	Jump, Loop, // target
	Jump_If_False, Jump_If_True, Loop_If_True, // these take the value away
	Jump_If_False_Keep, Jump_If_True_Keep, Jump_If_Value_Keep, Jump_If_Defined_Keep, // these only if they do not jump
	Jump_If_Value, // looks at the value `word` places below the top, and leaves all as it is
	Iter_Open, // slot: iterable ->
	Iter_Next, // slot, and a word: target when it is done. -> value
	Iter_Step, // slot -> value, or undefined
	Iter_Rest, // slot -> array
	Iter_Close, // slot
	Iter_Abandon, // slot: the same, but something was thrown already
	For_In_Open, // slot: object ->
	For_In_Next, // slot, and a word: target when it is done. -> key
	Throw_Place, // whether it was the result of a call: what cannot be written or deleted
	Throw,
	Rethrow, // the same, but it counts as thrown where it was before
	// Of a function that can stop: coroutine.odin says how it goes on
	Start_Generator, // gives the caller an object for the rest of the function
	Yield, // and a word: where it goes on. value -> value
	Yield_Inner, // slot, and a word, the same: an object that an iterator gave
	Inner_Call, // slot, and a word: where to return if the iterator cannot. value -> what the iterator says to it
	Inner_Result, // slot, and two words: where it goes on when the iterator is done, and where it returns. object -> object or value
	Finish, // Return, but for these
	Await_Inner, // slot, and a word: where it goes on. value ->: that is what the inner iterator is told to return
	Iter_Open_Async, // slot. value ->
	Iter_Call, // slot. -> what `next` of the iterator gives
	Iter_Result, // slot, and a word: where to go when it is done. object -> value
	Iter_Close_Async, // slot, and a word: where to go if there is nothing to call. -> what `return` of the iterator gives
	Iter_Closed, // object ->
	Await, // value -> value. A Throw is behind it, for the case that it has to throw that
	Dispose_Add, // slot, and a word: whether it is an `await using`. value -> value. dispose.odin says what is in the slots
	Dispose, // slot, and a word: where to go when nothing is left. -> value that is awaited
	Dispose_Failed, // slot: what that has thrown ->
	Export, // slot, and a word: which of the cells of the module is this variable
}

// What an Op does to the number of operands. Those with 100 differ, and say it themselves.
@(private="file", rodata)
EFFECT := [Op]i8 {
	.Add ..= .Instance_Of = -1,
	.Constant ..= .False = 1,
	.Pop = -1, .Dup = 1, .Dup_2 = 2, .Roll = 0, .Pick = 1, .Insert = 1, .Nip = 100,
	.Get_Local = 1, .Get_Local_Checked = 1, .Set_Local = 0, .Set_Local_Checked = 0, .Put_Local = -1, .Holes = 0,
	.Get_Cell = 1, .Get_Cell_Checked = 1, .Set_Cell = 0, .Set_Cell_Checked = 0, .Close = 0,
	.Get_Global = 1, .Get_Global_Maybe = 1, .Set_Global = 0, .Define_Lexical = 0, .Define_Constant = 0, .Put_Lexical = -1,
	.Define_Var = 0, .Define_Function = -1, .Throw_Constant = 0,
	.Get_Property = 0, .Get_Method = 1, .Set_Property = -1, .Get_Index = -1, .Get_Index_Method = 0, .Set_Index = -2,
	.Delete_Property = 0, .Delete_Index = -1, .Super_Base = 0, .Get_Super = -1, .Set_Super = -2,
	.New_Object = 1, .New_Array = 100, .Array_Push = -1, .Array_Hole = 0, .Array_Spread = -1, .Add_Items = 0,
	.Define_Field = -1, .Define_Index = -2, .Define_Method = -2, .Set_Proto = -1,
	.To_Key = 0, .Set_Name = 0, .Set_Home = 0, .New_Private = 1, .Get_Private = -1, .Get_Private_Method = 0, .Set_Private = -2,
	.Define_Private = -2, .Has_Private = -1,
	.Copy_Properties = -1, .Object_Rest = -1,
	.Closure = 1, .New_Class = 100, .Call = 100, .New = 100, .Call_Spread = -2, .New_Spread = -2,
	.Tail_Call = 100, .Tail_Call_Spread = -2,
	.Super_Class = 2, .Super_Call = 100, .Super_Call_Spread = -2, .Set_This = 0, .Set_This_Cell = 0,
	.New_Target = 1, .Callee = 1, .Import_Meta = 1, .Import = -1, .Return = -1,
	.Negate ..= .Typeof = 0, .Increment_Local = 0, .Decrement_Local = 0,
	.Template = 100, .Regexp = 1, .Check_Object = 0, .To_Object = 0, .With_Find = 0, .With_Check = 0, .With_This = 0, .Eval = -1, .Can_Define = 0, .Define_Inside = 100, .Delete_Global = 1,
	.Jump = 0, .Loop = 0, .Jump_If_False = -1, .Jump_If_True = -1, .Loop_If_True = -1,
	.Jump_If_False_Keep ..= .Jump_If_Defined_Keep = -1, .Jump_If_Value = 0,
	.Iter_Open = -1, .Iter_Next = 1, .Iter_Step = 1, .Iter_Rest = 1, .Iter_Close = 0, .Iter_Abandon = 0,
	.For_In_Open = -1, .For_In_Next = 1, .Throw_Place = 0, .Throw = -1, .Rethrow = -1,
	.Start_Generator = 0, .Yield = 0, .Yield_Inner = 0, .Inner_Call = 0, .Inner_Result = 0, .Finish = -1, .Await = 0, .Export = 0,
	.Dispose_Add = 0, .Dispose = 1, .Dispose_Failed = -1,
	.Await_Inner = 0, .Iter_Open_Async = -1, .Iter_Call = 1, .Iter_Result = 0, .Iter_Close_Async = 1, .Iter_Closed = -1,
}

@(private)
Class_Flag :: enum u32 {
	Has_Super,
	Is_Named_Below, // Its name is the key below all that is on the stack for it.
}

@(private)
Global_Kind :: enum u32 {
	Var,
	Function,
	Lexical,
}

@(private)
Method_Flag :: enum u8 {
	Getter,
	Setter,
	Enumerable,
	Fixed, // a private method, which cannot be replaced
}

OPERAND_MOST :: 1 << 23 - 1

@(private="file")
Buffer :: struct($T: typeid) {
	items:           [^]T,
	count, capacity: int,
}

@(private)
Local_Kind :: enum u8 {
	Var,
	Let,
	Const,
	Function_Name, // that of a function expression, in itself. Writing to it does nothing.
}

@(private)
Local :: struct {
	name:      Value,
	slot:      i32, // -1 is `this`
	kind:      Local_Kind,
	ready:     bool, // whatever comes from here on runs after its declaration
	is_in:     Local_In,
	withs:     u8, // so many `with` are around its declaration
}

@(private)
Local_In :: enum u8 {
	None,
	Switch, // which can jump over a declaration
	Block, // a function of one
	Block_Once, // the same, but a generator, async or strict, so no other can have its name
	Caught, // the lone name behind a `catch`, which a `var` may share
}

@(private="file")
is_of_block :: proc "contextless" (l: ^Local) -> bool {
	return l.is_in == .Block || l.is_in == .Block_Once
}

#assert(size_of(Local) == 16) // Each function that waits to be compiled has some.

@(private="file")
Control_Kind :: enum u8 {
	Block,
	Loop,
	Switch,
	Finally,
}

// Something that a jump can lead out of
@(private="file")
Control :: struct {
	before:    ^Control,
	kind:      Control_Kind,
	iterates:  bool, // there is an iterator at `slot`, which has to be closed
	awaits:    bool, // and it is an async one
	labels:    ^Node,
	from:      int, // its first instruction
	slot:      int, // of a Finally: first the value that is thrown or returned, and then which exit it is
	breaks:    int, // the last of the jumps to its end, or -1. Each has the one before as its operand
	continues: int, // to its next round, or to the finally block
}

// A way through a finally block to somewhere else
@(private="file")
Exit :: struct {
	owner:  ^Control,
	kind:   Node_Kind,
	target: ^Control,
}

// Where a jump out of the statements inside a loop closes its iterator. What that throws is thrown outside of them, though the
// instructions are in the middle.
@(private="file")
Gap :: struct {
	from, to: int,
	loop:     int, // `Control.from`
}

// The hidden variable of a class that has the function for its fields
@(private="file")
INITIALIZER :: Value(u64(Tag.Int) << TAG_SHIFT)

// Which exit it is that leads out of a Finally: 0 if nothing happened
@(private)
THROWN_EXIT :: 1

@(private="file")
FIRST_EXIT :: 2

@(private="file")
Scope :: struct {
	locals:   int,
	slot:     int,
	captures: int,
}

// A function while it is compiled
@(private="file")
Unit :: struct {
	c:          ^Compiler,
	parent:     ^Unit,
	node:       ^Node,
	insts:      Buffer(u32),
	constants:  Buffer(Value),
	captures:   Buffer(Capture),
	handlers:   Buffer(Handler),
	lines:      Buffer(Line),
	exits:      Buffer(Exit),
	gaps:       Buffer(Gap),
	locals:     int, // where its own begin
	slot, slots: int,
	depth, stack: int,
	captured:   int, // how often an inner function took a variable of this one
	params:     i32, // so many slots at the start are parameters
	written:    bool, // one of those may be, by this function or a closure
	leaks:      bool, // `arguments` gets somewhere where it could be written to
	control:    ^Control,
	labels:     ^Node, // in front of the statement that comes next
	result:     int, // slot of the value of a script
	is_global:  bool, // what is declared now is outside of all functions and blocks
	is_eval:    bool, // but not what `let`, `const` and `class` declare
	has_result: bool, // the last expression gives one
	scans:      bool, // for mistakes and names only: nothing is made
	vars:       i32, // which `with` has the variables that an `eval` in it declares. 0: they are global
	in_params:  bool, // its parameters are compiled now
	disposal:   int, // the slots of the `using` declarations of the scope that is compiled, if it has any
	guards:     int, // so many statements around this one have something to do when it returns or throws
	named:      [2]i32, // where among the locals its parameters begin and end
	takes:      Name_Map, // of `captures`, if there are more than a few
	lexicals:   Name_Map, // what let, const and class declare for the whole function, once that was asked often
	asked:      u32, // how often it was
}

Compiler :: struct {
	vm:     ^VM,
	p:      ^Parser,
	locals: Buffer(Local), // of all functions that are open
	needed: Buffer(Local), // by the function that is scanned, from those around it
	needs:  Name_Map, // of `needed`, if there are more than a few
	known:  []Local, // what a function that is compiled later needs of those around it. Only the outermost can be one.
	around: Name_Map, // of `known`, the same, once it was asked for more than a few
	asked:  int, // for so many
	index:  Name_Map, // of the first `indexed` locals: which is the last of that name
	older:  Buffer(i32), // for each of those the one before it with the same name, or -1
	indexed: int,
	source: ^Source,
	from:   u32, // where in it is what is compiled
	withs:  int, // so many `with` are around that, also in the functions outside
	evals:  bool, // there is a direct `eval` in the function that is scanned
}

@(private="file")
fail :: proc "contextless" (u: ^Unit, why: string, name := UNDEFINED) {
	if p := u.c.p; !p.failed {
		lexer_fail(p, why, name)
		p.why_at = int(u.c.from)
	}
}

@(private="file")
add :: proc "contextless" (u: ^Unit, b: ^Buffer($T), item: T) {
	if b.count == b.capacity {
		capacity := max(b.capacity * 2, 16)
		items := raw_new(u.c.vm, T, capacity)
		if items == nil {
			fail(u, "")
			b.count = 0 // what is there is not used any more
			if b.capacity == 0 {
				return
			}
		} else {
			copy(items[:b.count], b.items[:b.count])
			raw_free(u.c.vm, b.items)
			b.items, b.capacity = items, capacity
		}
	}
	b.items[b.count] = item
	b.count += 1
}

// The same items in a block that is not larger than they need
@(private="file")
finish :: proc "contextless" (u: ^Unit, b: ^Buffer($T)) -> [^]T {
	items := raw_new(u.c.vm, T, max(b.count, 1))
	if items == nil {
		fail(u, "")
	} else {
		copy(items[:b.count], b.items[:b.count])
	}
	raw_free(u.c.vm, b.items)
	return items
}

// The cells of a frame are a list from its last variable to its first, so many of them are found in that order.
@(private="file")
captures_finish :: proc "contextless" (u: ^Unit, b: ^Buffer(Capture)) -> [^]Capture {
	items := finish(u, b)
	if items == nil {
		return nil
	}
	for &c, i in items[:b.count] {
		c.to = u32(i)
	}
	if b.count <= FEW_NAMES {
		return items
	}
	sink :: proc "contextless" (items: []Capture, from: int) { // The top of the heap is the smallest.
		at := from
		for {
			least := at
			for child in at * 2 + 1 ..= at * 2 + 2 {
				if child < len(items) && items[child].index < items[least].index {
					least = child
				}
			}
			if least == at {
				return
			}
			items[at], items[least] = items[least], items[at]
			at = least
		}
	}
	for i := b.count / 2 - 1; i >= 0; i -= 1 {
		sink(items[:b.count], i)
	}
	for end := b.count - 1; end > 0; end -= 1 {
		items[0], items[end] = items[end], items[0]
		sink(items[:end], 0)
	}
	return items
}

@(private="file")
word :: proc "contextless" (u: ^Unit, value: int) {
	if !u.scans {
		add(u, &u.insts, u32(value))
	}
}

@(private="file")
grow :: proc "contextless" (u: ^Unit, by: int) {
	u.depth += by
	u.stack = max(u.stack, u.depth)
}

@(private="file")
emit :: proc "contextless" (u: ^Unit, op: Op, operand := 0) {
	if operand > OPERAND_MOST || operand < -OPERAND_MOST {
		fail(u, "Script is too large")
	}
	word(u, int(u32(op) | u32(i32(operand)) << 8))
	if effect := int(EFFECT[op]); effect != 100 {
		grow(u, effect)
	}
}

@(private="file")
emit_effect :: proc "contextless" (u: ^Unit, op: Op, operand, effect: int) {
	emit(u, op, operand)
	grow(u, effect)
}

@(private="file")
constant :: proc "contextless" (u: ^Unit, value: Value) -> int {
	if u.scans {
		return 0
	}
	for i in max(u.constants.count - 256, 0) ..< u.constants.count {
		if u.constants.items[i] == value {
			return i
		}
	}
	add(u, &u.constants, value)
	return u.constants.count - 1
}

@(private="file")
emit_value :: proc "contextless" (u: ^Unit, value: Value) {
	if is_int(value) && abs(int(as_int(value))) <= OPERAND_MOST {
		emit(u, .Int, int(as_int(value)))
	} else {
		emit(u, .Constant, constant(u, value))
	}
}

@(private="file")
emit_name :: proc "contextless" (u: ^Unit, op: Op, name: Value) {
	emit(u, op, constant(u, name))
	#partial switch op {
	case .Get_Property, .Get_Method, .Set_Property:
		word(u, 0)
	case .Get_Global, .Get_Global_Maybe:
		word(u, 0)
		word(u, 0)
	}
}

// For a[b], or a.#b
@(private="file")
emit_index :: proc "contextless" (u: ^Unit, n: ^Node, op: Op) {
	if !has_private_name(n) {
		emit(u, op)
		return
	}
	#partial switch op {
	case .Set_Index:
		emit(u, .Set_Private)
		return
	case .Get_Index_Method: emit(u, .Get_Private_Method)
	case: emit(u, .Get_Private)
	}
	word(u, 0)
}

@(private="file")
line_set :: proc "contextless" (u: ^Unit, from: u32) {
	u.c.from = from
	if u.scans {
		return
	}
	if count := u.lines.count; count > 0 && int(u.lines.items[count - 1].inst) == u.insts.count {
		u.lines.items[count - 1].from = from // Nothing was for the last one.
	} else if count == 0 || u.lines.items[count - 1].from != from {
		add(u, &u.lines, Line{u32(u.insts.count), from})
	}
}

// -- Jumps --

// To somewhere that `land` says later. Those that lead to the same place are a chain.
@(private="file")
jump :: proc "contextless" (u: ^Unit, op: Op, chain: ^int) {
	at := u.insts.count
	emit(u, op, chain^)
	chain^ = at
}

@(private="file")
land :: proc "contextless" (u: ^Unit, chain: int) {
	for at := chain; at >= 0 && at < u.insts.count; {
		before := int(i32(u.insts.items[at]) >> 8)
		u.insts.items[at] = u.insts.items[at] & 0xFF | u32(u.insts.count) << 8
		at = before
	}
}

@(private="file")
control_begin :: proc "contextless" (u: ^Unit, c: ^Control, kind: Control_Kind) {
	c^ = {before = u.control, kind = kind, labels = u.labels, from = u.insts.count, breaks = -1, continues = -1}
	u.labels = nil
	u.control = c
}

@(private="file")
control_end :: proc "contextless" (u: ^Unit) {
	c := u.control
	u.control = c.before
	land(u, c.breaks)
}

// Many ways may lead to the same place: each `yield` can return.
@(private="file")
exit_add :: proc "contextless" (u: ^Unit, exit: Exit) -> int {
	for i in max(u.exits.count - 16, 0) ..< u.exits.count {
		if u.exits.items[i] == exit {
			return i
		}
	}
	add(u, &u.exits, exit)
	return u.exits.count - 1
}

@(private="file")
return_emit :: proc "contextless" (u: ^Unit) {
	emit(u, .Finish if u.node.traits & {.Generator, .Async} != {} else .Return)
}

// The value that the function returns. A call that gives it is the last thing that strict code does, so it needs no frame of
// its own: https://262.ecma-international.org/11.0/#sec-isintailposition
@(private="file")
return_value :: proc "contextless" (u: ^Unit, n: ^Node) {
	if u.guards == 0 && u.node.traits & {.Strict, .Generator, .Async} == {.Strict} {
		tail_mark(u, n)
	}
	expression(u, n)
}

// https://262.ecma-international.org/11.0/#sec-static-semantics-hascallintailposition
@(private="file")
tail_mark :: proc "contextless" (u: ^Unit, n: ^Node) {
	if !nested(u.c.p) {
		return
	}
	at := n
	for {
		#partial switch at.kind {
		case .Call:
			at.flags += {.Tail}
			return
		case .Conditional:
			tail_mark(u, at.b)
			at = at.c
		case .Logical:
			at = at.b
		case .Sequence:
			at = at.a
			for at.next != nil {
				at = at.next
			}
		case .Optional_Chain:
			at = at.a
		case:
			return
		}
	}
}

// Leads out of all statements up to the target, or out of the function if that is nil. Then the value that is returned
// is on the stack.
@(private="file")
leave :: proc "contextless" (u: ^Unit, kind: Node_Kind, target: ^Control) {
	depth := u.depth
	defer u.depth = depth - (1 if kind == .Return else 0)
	for c := u.control; c != target; c = c.before {
		u.c.vm.fuel -= 1
		if c.iterates {
			from := u.insts.count
			iterator_close_emit(u, c.slot, c.awaits)
			add(u, &u.gaps, Gap{from, u.insts.count, c.from})
		}
		if c.kind == .Finally {
			if kind == .Return {
				emit(u, .Put_Local, c.slot)
			}
			emit(u, .Int, exit_add(u, {c, kind, target}) + FIRST_EXIT)
			emit(u, .Put_Local, c.slot + 1)
			jump(u, .Jump, &c.continues)
			return
		}
	}
	if kind == .Return {
		return_emit(u)
	} else {
		jump(u, .Jump, &target.breaks if kind == .Break else &target.continues)
	}
}

@(private="file")
iterator_close_emit :: proc "contextless" (u: ^Unit, slot: int, awaits: bool) {
	if !awaits {
		emit(u, .Iter_Close, slot)
		return
	}
	nothing := async_close_emit(u, slot)
	emit(u, .Iter_Closed)
	word_land(u, nothing)
}

// Up to the result. Gives the word for the case that there is nothing to call.
// https://262.ecma-international.org/11.0/#sec-asynciteratorclose
@(private="file")
async_close_emit :: proc "contextless" (u: ^Unit, slot: int) -> int {
	grow(u, 2) // for the call
	grow(u, -2)
	emit(u, .Iter_Close_Async, slot)
	nothing := u.insts.count
	word(u, 0)
	await_emit(u)
	return nothing
}

// -- Variables --

@(private="file")
slot_new :: proc "contextless" (u: ^Unit, count := 1) -> int {
	slot := u.slot
	u.slot += count
	u.slots = max(u.slots, u.slot)
	return slot
}

@(private="file")
scope_begin :: proc "contextless" (u: ^Unit) -> Scope {
	return {u.c.locals.count, u.slot, u.captured}
}

@(private="file")
close_captured :: proc "contextless" (u: ^Unit, s: Scope) {
	if u.captured != s.captures {
		emit(u, .Close, s.slot)
	}
}

@(private="file")
scope_end :: proc "contextless" (u: ^Unit, s: Scope) {
	close_captured(u, s)
	locals_cut(u.c, s.locals)
	u.slot = s.slot
}

// The last one of the name among those locals
@(private="file")
local_find :: proc "contextless" (u: ^Unit, name: Value, from: int, to: int) -> ^Local {
	c := u.c
	near := max(from, to - FEW_NAMES)
	for i := to - 1; i >= near; i -= 1 {
		if l := &c.locals.items[i]; l.name == name {
			return l
		}
	}
	if near == from {
		return nil
	}
	for c.indexed < near {
		at := name_add(c.vm, &c.index, c.locals.items[c.indexed].name)
		if at == nil {
			fail(u, "")
			return nil
		}
		c.older.count = c.indexed
		add(u, &c.older, i32(at^))
		if c.p.failed {
			return nil
		}
		at^ = c.indexed
		c.indexed += 1
	}
	at := name_at(c.vm, &c.index, name)
	if at == nil {
		return nil
	}
	steps := 0
	i := at^
	for ; i >= near; i = int(c.older.items[i]) {
		steps += 1
	}
	c.vm.fuel -= i64(steps >> 4)
	return &c.locals.items[i] if i >= from else nil
}

// Takes away all locals but the first ones.
@(private="file")
locals_cut :: proc "contextless" (c: ^Compiler, count: int) {
	for c.indexed > count {
		c.indexed -= 1
		if at := name_at(c.vm, &c.index, c.locals.items[c.indexed].name); at != nil {
			at^ = int(c.older.items[c.indexed])
		}
	}
	c.locals.count = min(count, c.locals.count)
}

@(private="file")
compiler_free :: proc "contextless" (c: ^Compiler) {
	raw_free(c.vm, c.locals.items)
	raw_free(c.vm, c.needed.items)
	raw_free(c.vm, c.older.items)
	names_free(c.vm, &c.index)
	names_free(c.vm, &c.around)
	names_free(c.vm, &c.needs)
}

// What a function that is compiled later needs of those around it
@(private="file")
around_known :: proc "contextless" (u: ^Unit, name: Value) -> ^Local {
	c := u.c
	c.asked += 1
	if len(c.known) <= FEW_NAMES || c.asked <= FEW_NAMES { // The text of an `eval` can use any of them, but uses few.
		c.vm.fuel -= i64(len(c.known) >> 6)
		for &known in c.known {
			if known.name == name {
				return &known
			}
		}
		return nil
	}
	if c.around.size == 0 { // only the outermost function has any
		for known, i in c.known {
			at := name_add(c.vm, &c.around, known.name)
			if at == nil {
				fail(u, "")
				return nil
			}
			at^ = i
		}
	}
	at := name_at(c.vm, &c.around, name)
	return &c.known[at^] if at != nil else nil
}

@(private="file")
declare :: proc "contextless" (u: ^Unit, s: Scope, name: Value, kind: Local_Kind) -> ^Local {
	if found := local_find(u, name, s.locals, u.c.locals.count); found != nil {
		if found.kind == .Var && kind == .Var {
			return found
		}
		fail(u, "Identifier has already been declared: '", name)
	}
	add(u, &u.c.locals, Local{name = name, slot = i32(slot_new(u)), kind = kind, ready = kind == .Var, withs = u8(u.c.withs)})
	if u.c.p.failed {
		@(static) nobody: Local
		return &nobody
	}
	return &u.c.locals.items[u.c.locals.count - 1]
}

// All names in a target
@(private="file")
declare_names :: proc "contextless" (u: ^Unit, s: Scope, target: ^Node, kind: Local_Kind, in_switch: bool) {
	if target == nil || u.c.p.failed {
		return
	}
	#partial switch target.kind {
	case .Name:
		u.c.from = target.from
		if u.is_global && !u.is_eval {
			line_set(u, target.from)
			emit_name(u, .Define_Constant if kind == .Const else .Define_Lexical, target.value)
		} else {
			declare(u, s, target.value, kind).is_in = .Switch if in_switch else .None
		}
	case .Default, .Rest: declare_names(u, s, target.a, kind, in_switch)
	case .Property: declare_names(u, s, target.b, kind, in_switch)
	case .Object_Pattern, .Array_Pattern:
		for item := target.a; item != nil; item = item.next {
			declare_names(u, s, item, kind, in_switch)
		}
	}
}

// Let, const, class and the functions of a block. All of them are there from its beginning.
// https://262.ecma-international.org/11.0/#sec-blockdeclarationinstantiation
@(private="file")
declare_block :: proc "contextless" (u: ^Unit, s: Scope, statements: ^Node, in_switch := false, is_body := false) {
	first := u.slot
	for n := statements; n != nil; n = n.next {
		if n.kind == .Declare && n.token != .Var {
			for d := n.a; d != nil; d = d.next {
				declare_names(u, s, d.a, .Const if n.token == .Const else .Let, in_switch)
			}
		} else if n.kind == .Class && .Statement in n.flags {
			name := Node{kind = .Name, value = n.value, from = n.from}
			declare_names(u, s, &name, .Let, in_switch)
		}
	}
	if u.slot > first {
		emit(u, .Holes, first)
		word(u, u.slot - first)
	}
	for n := statements; n != nil; n = n.next {
		if n.kind == .Function && .Statement in n.flags && !u.is_global {
			if is_body {
				declare(u, s, n.value, .Var)
				continue
			}
			// https://262.ecma-international.org/11.0/#sec-block-duplicates-allowed-static-semantics
			once := .Strict in u.node.traits || n.traits & {.Generator, .Async} != {}
			u.c.from = n.from
			if known := local_find(u, n.value, s.locals, u.c.locals.count); known != nil && (once || known.is_in == .Block_Once) {
				fail(u, "Identifier has already been declared: '", n.value)
				return
			}
			declare(u, s, n.value, .Var).is_in = .Block_Once if once else .Block
		}
	}
	if is_body && .Program in u.node.traits && u.c.p.goal == .Module {
		exports_emit(u)
	}
	for n := statements; n != nil; n = n.next {
		if n.kind == .Function && .Statement in n.flags {
			function_emit(u, n, shown_name(u, n.value))
			if u.is_global && u.is_eval {
				eval_var_emit(u, n.value, true)
			} else if u.is_global {
				emit_name(u, .Define_Function, n.value)
			} else {
				store(u, n.value, false, true)
			}
		}
	}
}

@(private="file")
Found_In :: enum u8 {
	Global, // or nowhere
	Local,
	Cell,
}

@(private="file")
Place :: struct {
	found:   Found_In,
	index:   int,
	checked: bool, // it may be before its declaration
	kind:    Local_Kind,
	is_in:   Local_In,
	withs:   int, // as in Local
}

@(private="file")
resolve :: proc "contextless" (u: ^Unit, name: Value) -> (p: Place) {
	if l := local_find(u, name, u.locals, u.c.locals.count); l != nil {
		return {.Local, int(l.slot), !l.ready || l.is_in == .Switch, l.kind, l.is_in, int(l.withs)}
	}
	index, l := capture(u, name, u.locals)
	if l == nil {
		if u.scans {
			needed_add(u, name)
		}
		return
	}
	return {.Cell, index, !l.ready || l.is_in == .Switch, l.kind, l.is_in, int(l.withs)}
}

// A variable of a function around this one, whose locals end where those of this one begin
@(private="file")
capture :: proc "contextless" (u: ^Unit, name: Value, end: int) -> (index: int, l: ^Local) {
	if u.parent == nil {
		l = around_known(u, name)
		return int(l.slot) if l != nil else 0, l
	}
	l = local_find(u, name, u.parent.locals, end)
	c: Capture
	c.is_local = true // A literal leaves out what is in a bit_field.
	if l != nil {
		c.index = l.slot
		u.parent.captured += 1
		u.parent.written |= l.slot < u.parent.params
		u.parent.leaks |= name == u.c.vm.names[.Arguments]
	} else {
		index, l = capture(u.parent, name, u.parent.locals)
		if l == nil {
			return
		}
		c = {index = i32(index)}
	}
	if u.scans {
		return 0, l
	}
	if u.captures.count <= FEW_NAMES {
		for i in 0 ..< u.captures.count {
			if u.captures.items[i] == c {
				return i, l
			}
		}
		add(u, &u.captures, c)
		return u.captures.count - 1, l
	}
	for i := int(u.takes.count); i <= u.captures.count; i += 1 { // the ones that are not in there yet, and this one
		take := u.captures.items[i] if i < u.captures.count else c
		at := name_add(u.c.vm, &u.takes, int_value(take.index * 2 + i32(take.is_local)))
		if at == nil {
			fail(u, "")
			return
		}
		if i == u.captures.count && at^ >= 0 {
			return at^, l
		}
		at^ = i
	}
	add(u, &u.captures, c)
	return u.captures.count - 1, l
}

@(private="file")
load :: proc "contextless" (u: ^Unit, name: Value, maybe := false, from: u32 = 0) {
	place := resolve(u, name)
	switch place.found {
	case .Global:
		if from != 0 && !maybe { // Most errors of a page are that something is missing.
			line_set(u, from)
		}
		emit_name(u, .Get_Global_Maybe if maybe else .Get_Global, name)
	case .Local:
		u.leaks |= name == u.c.vm.names[.Arguments]
		emit_checked(u, .Get_Local, .Get_Local_Checked, place, name)
	case .Cell:
		emit_checked(u, .Get_Cell, .Get_Cell_Checked, place, name)
	}
}

/*
Inside of a `with`, a name can be a property of its object, which is only known when it is used. So what reads or writes one
first looks into the objects of all `with` between here and the declaration, and has one of those or undefined on the stack,
which is an object of the kind that Get_Property and the like take, or says that the name is what it would be without them.
The objects are in hidden variables, which functions take with them as any other. Their name is a number, from -1 down, as
those of a class are from 0 up.
https://262.ecma-international.org/11.0/#sec-object-environment-records
*/
@(private="file")
is_in_with :: proc "contextless" (u: ^Unit, name: Value) -> bool {
	return u.c.withs > 0 && resolve(u, name).withs < u.c.withs
}

@(private="file")
with_name :: proc "contextless" (at: int) -> Value {
	return int_value(i32(-at))
}

@(private="file")
with_declare :: proc "contextless" (u: ^Unit, s: Scope) -> (slot: int) {
	u.c.withs += 1
	l := declare(u, s, with_name(u.c.withs), .Const)
	l.ready = true
	return int(l.slot)
}

// -> object or undefined. Only if `is_in_with`
@(private="file")
with_find :: proc "contextless" (u: ^Unit, name: Value) {
	end := -1
	last := resolve(u, name).withs
	for at := u.c.withs; at > last; at -= 1 {
		load(u, with_name(at))
		emit_name(u, .With_Find, name)
		if at > last + 1 {
			jump(u, .Jump_If_Defined_Keep, &end)
		}
	}
	land(u, end)
}

// What is between finding a name and using it can take it away.
// https://262.ecma-international.org/11.0/#sec-object-environment-records-getbindingvalue-n-s
@(private="file")
with_check :: proc "contextless" (u: ^Unit, name: Value, above: int) {
	emit_name(u, .With_Check, name)
	word(u, above)
}

// Reads a name of the script. `load` is for those that no `with` can have.
@(private="file")
name_load :: proc "contextless" (u: ^Unit, name: Value, maybe := false, from: u32 = 0) {
	if !is_in_with(u, name) {
		load(u, name, maybe, from)
		return
	}
	with_find(u, name)
	name_get(u, name, maybe, from)
}

// object or undefined -> value
@(private="file")
name_get :: proc "contextless" (u: ^Unit, name: Value, maybe := false, from: u32 = 0) {
	found, done := -1, -1
	jump(u, .Jump_If_Defined_Keep, &found)
	load(u, name, maybe, from)
	jump(u, .Jump, &done)
	land(u, found)
	with_check(u, name, 0)
	emit_name(u, .Get_Property, name)
	land(u, done)
}

// object or undefined, value -> value
@(private="file")
name_put :: proc "contextless" (u: ^Unit, name: Value) {
	found, done := -1, -1
	jump(u, .Jump_If_Value, &found)
	word(u, 1)
	store(u, name, false, false)
	emit_effect(u, .Nip, 1, -1)
	jump(u, .Jump, &done)
	land(u, found)
	grow(u, 1)
	with_check(u, name, 1)
	emit_name(u, .Set_Property, name)
	land(u, done)
}

@(private="file")
emit_checked :: proc "contextless" (u: ^Unit, plain, checked: Op, place: Place, name: Value) {
	emit(u, checked if place.checked else plain, place.index)
	if place.checked {
		word(u, constant(u, name))
	}
}

// Puts what is on the stack into a variable. `begins`: this is its declaration.
@(private="file")
store :: proc "contextless" (u: ^Unit, name: Value, begins, pops: bool) {
	place := resolve(u, name)
	if place.found == .Local && begins {
		if l := local_find(u, name, u.locals, u.c.locals.count); l != nil {
			l.ready = true
		}
		place.checked = false
	}
	if !begins && place.found != .Global {
		if place.kind == .Const || place.kind == .Function_Name && .Strict in u.node.traits {
			emit_name(u, .Throw_Constant, name)
		}
		if place.kind == .Const || place.kind == .Function_Name {
			if pops {
				emit(u, .Pop)
			}
			return
		}
	}
	switch place.found {
	case .Global:
		if begins && pops {
			emit_name(u, .Put_Lexical, name)
			return
		}
		emit_name(u, .Set_Global, name)
	case .Local:
		u.written |= place.index < int(u.params)
		if pops && !place.checked {
			emit(u, .Put_Local, place.index)
			return
		}
		emit_checked(u, .Set_Local, .Set_Local_Checked, place, name)
	case .Cell:
		emit_checked(u, .Set_Cell, .Set_Cell_Checked, place, name)
	}
	if pops {
		emit(u, .Pop)
	}
}

// -- Functions --

// Compiles a function and puts it on the stack.
@(private="file")
function_emit :: proc "contextless" (u: ^Unit, node: ^Node, name: Value) {
	if u.scans {
		inner_scan(u, node)
		grow(u, 1)
	} else if code := function_compile(u.c, u, node, name if name != NAME_BELOW else UNDEFINED); code != nil {
		emit(u, .Closure, constant(u, pointer_value(.Internal, code)))
	} else {
		emit(u, .Undefined)
	}
	if name == NAME_BELOW {
		emit(u, .Set_Name)
	}
}

@(private="file")
function_compile :: proc "contextless" (c: ^Compiler, parent: ^Unit, node: ^Node, name: Value) -> ^Code {
	if c.p.failed || !nested(c.p) {
		return nil
	}
	if .Lazy in node.traits {
		return function_later(parent, node, name)
	}
	code := (^Code)(block_new(c.vm, .Code, size_of(Code)))
	if code == nil {
		lexer_fail(c.p, "")
		return nil
	}
	u: Unit // as in inner_scan
	u.c, u.parent, u.node = c, parent, node
	code.name = name
	code.source, code.from, code.to = c.source, node.from, u32(node.to)
	unit_run(&u, code)
	return nil if c.p.failed else code
}

// Fills a Code that has a name and a source.
@(private="file")
unit_run :: proc "contextless" (u: ^Unit, code: ^Code) {
	c, node := u.c, u.node
	withs := c.withs
	defer c.withs = withs
	u.locals = c.locals.count
	code.traits = node.traits
	if .Arrow in node.traits {
		code.traits -= {.Has_Arguments}
	} else if node.traits & {.Has_Eval, .Program} == {.Has_Eval} {
		code.traits += {.Has_Arguments}
	}
	line_set(u, node.from)
	if .Arrow not_in node.traits {
		add(u, &c.locals, Local{name = c.vm.names[.This], slot = -1, kind = .Const, ready = .Derived not_in node.traits})
	}
	if .Program in node.traits {
		program_body(u, code)
	} else {
		function_body(u, code)
	}
	locals_cut(c, u.locals)
	names_free(c.vm, &u.takes)
	names_free(c.vm, &u.lexicals)
	raw_free(c.vm, u.exits.items)
	raw_free(c.vm, u.gaps.items)
	if u.scans {
		return
	}

	code.inst_count, code.constant_count = u32(u.insts.count), u32(u.constants.count)
	code.capture_count, code.handler_count, code.line_count = u32(u.captures.count), u32(u.handlers.count), u32(u.lines.count)
	code.insts = finish(u, &u.insts)
	code.constants = finish(u, &u.constants)
	code.captures = captures_finish(u, &u.captures)
	code.handlers = finish(u, &u.handlers)
	code.lines = finish(u, &u.lines)
	if code.traits & {.Has_Arguments, .Simple_Parameters, .Strict} == {.Has_Arguments, .Simple_Parameters} && (u.written || u.leaks) {
		code.traits += {.Maps_Arguments}
	}
	code.slots, code.stack = u32(u.slots), u32(u.stack)
}

// -- Functions that are compiled when they are called --

@(private)
lazy_names :: proc "contextless" (lazy: ^Lazy) -> []Local {
	return ([^]Local)(uintptr(lazy) + size_of(Lazy))[:lazy.count]
}

// Finds the mistakes in a function, and what it needs of those around it, which may not be read to their ends yet.
@(private)
function_scan :: proc "contextless" (p: ^Parser, node: ^Node) -> ^Lazy {
	c := p.compiler
	locals_cut(c, 0)
	names_free(c.vm, &c.needs)
	c.needed.count, c.withs, c.evals = 0, p.withs, false
	code: Code
	u := Unit{c = c, node = node, scans = true}
	unit_run(&u, &code)
	if p.failed {
		return nil
	}
	bytes := raw_new(p.vm, u8, size_of(Lazy) + (c.needed.count + 1) * size_of(Local)) // one more for a constructor
	if bytes == nil {
		fail(&u, "")
		return nil
	}
	lazy := (^Lazy)(bytes)
	lazy.count, lazy.arity, lazy.withs = u32(c.needed.count), code.arity, u8(p.withs)
	lazy.around = p.state + ({.Eval} if c.evals else {})
	copy(lazy_names(lazy), c.needed.items[:c.needed.count])
	return lazy
}

@(private="file")
later_scan :: #force_no_inline proc "contextless" (u: ^Unit, node: ^Node) {
	around_find(u, node)
}

// A function inside of one that is scanned
@(private="file")
inner_scan :: proc "contextless" (u: ^Unit, node: ^Node) {
	if .Lazy in node.traits {
		later_scan(u, node)
		return
	}
	if nested(u.c.p) {
		unused: Code
		inner: Unit // A literal would be made beside it first, and functions can be deep in each other.
		inner.c, inner.parent, inner.node, inner.scans = u.c, u, node, true
		unit_run(&inner, &unused)
	}
}

@(private="file")
needed_add :: proc "contextless" (u: ^Unit, name: Value) {
	needed, needs := &u.c.needed, &u.c.needs
	if needed.count <= FEW_NAMES {
		#reverse for l in needed.items[:needed.count] {
			if l.name == name {
				return
			}
		}
		add(u, needed, Local{name = name})
		return
	}
	for i := int(needs.count); i <= needed.count; i += 1 {
		at := name_add(u.c.vm, needs, needed.items[i].name if i < needed.count else name)
		if at == nil {
			fail(u, "")
			return
		}
		if i == needed.count && at^ >= 0 {
			return
		}
		at^ = i
	}
	add(u, needed, Local{name = name})
}

@(private="file")
private_check :: proc "contextless" (u: ^Unit, name: Value) {
	if is_string(name) && as_string(name).length > 0 && unit_at(as_string(name), 0) == '#' {
		fail(u, "Private field must be declared in an enclosing class: '", name)
	}
}

// Looks for what a function needs that is scanned already. What is found nowhere is global.
@(private="file")
around_find :: proc "contextless" (u: ^Unit, node: ^Node) -> (inner: Unit) {
	if .Has_Initializer in node.traits {
		node.lazy.count += 1
		names := lazy_names(node.lazy)
		names[len(names) - 1].name = INITIALIZER
	}
	inner = Unit{c = u.c, parent = u, node = node, locals = u.c.locals.count, scans = u.scans}
	if .Eval in node.lazy.around {
		if !u.scans {
			around_all(&inner, node)
			return
		}
		u.c.evals = true
	}
	count := u32(0)
	names := lazy_names(node.lazy)
	if !burn(u.c.vm, len(names) << 2) { // Each function around has to find them as well.
		fail(u, "")
		return
	}
	for l in names {
		place := resolve(&inner, l.name)
		if place.found == .Global {
			if !u.scans {
				private_check(u, l.name)
			}
			continue
		}
		names[count] = {name = l.name, slot = i32(place.index), kind = place.kind, ready = !place.checked, withs = u8(place.withs)}
		count += 1
	}
	node.lazy.count = count
	if u.scans {
		raw_free(u.c.vm, node.lazy)
		node.lazy = nil
	}
	return
}

// The same for a function with a direct `eval`, whose text can name any variable.
@(private="file")
around_all :: #force_no_inline proc "contextless" (inner: ^Unit, node: ^Node) {
	c := inner.c
	for l in lazy_names(node.lazy) {
		if resolve(inner, l.name).found == .Global {
			private_check(inner, l.name)
		}
	}
	names: Buffer(Local)
	seen: Name_Set
	for i := inner.locals - 1; i >= 0; i -= 1 {
		around_add(inner, &names, &seen, c.locals.items[i].name)
	}
	for l in c.known {
		around_add(inner, &names, &seen, l.name)
	}
	names_free(c.vm, &seen.more)
	if !burn(c.vm, names.count >> 2) { // Each call of `eval` has all of them.
		fail(inner, "")
	}
	bytes := raw_new(c.vm, u8, size_of(Lazy) + names.count * size_of(Local))
	if bytes == nil {
		fail(inner, "")
		return
	}
	lazy := (^Lazy)(bytes)
	lazy^ = node.lazy^
	lazy.count = u32(names.count)
	copy(lazy_names(lazy), names.items[:names.count])
	raw_free(c.vm, names.items)
	raw_free(c.vm, node.lazy)
	node.lazy = lazy
}

@(private="file")
around_add :: proc "contextless" (inner: ^Unit, names: ^Buffer(Local), seen: ^Name_Set, name: Value) {
	if _, has := set_has(inner.c.vm, seen, name); has || inner.c.p.failed {
		return
	}
	if !set_add(inner.c.vm, seen, name) {
		fail(inner, "")
		return
	}
	if place := resolve(inner, name); place.found != .Global {
		add(inner, names, Local{name, i32(place.index), place.kind, !place.checked, place.is_in, u8(place.withs)})
	}
}

/*
What a direct `eval` needs to compile its text: a function that is never called, with all variables that there are at the
call. The text is compiled as if it was inside of that. `state` is from `eval_note`.
https://262.ecma-international.org/11.0/#sec-performeval
*/
@(private="file")
eval_scope_emit :: proc "contextless" (u: ^Unit, state: Value) {
	c := u.c
	c.evals = true
	if u.scans {
		grow(u, 1)
		return
	}
	lazy := (^Lazy)(raw_new(c.vm, Lazy, 1))
	if lazy == nil {
		fail(u, "")
		return
	}
	lazy.withs, lazy.vars = u8(c.withs), u8(u.vars)
	lazy.around = transmute(bit_set[Around_Flag; u8])u8(as_int(state)) + {.Eval}
	if u.in_params {
		lazy.around += {.In_Parameters}
	}
	around := u
	for around.parent != nil && (.Arrow in around.node.traits) {
		around = around.parent
	}
	if .Derived in around.node.traits {
		lazy.around += {.In_Derived}
	}
	if .Has_Initializer in around.node.traits {
		lazy.around += {.Has_Initializer}
	}
	node := Node{kind = .Function, value = UNDEFINED, from = c.from, lazy = lazy}
	node.traits = {.Arrow, .Lazy} + u.node.traits & {.Strict}
	code := function_later(u, &node, c.vm.names[.Empty])
	if code == nil {
		return
	}
	emit(u, .Closure, constant(u, pointer_value(.Internal, code)))
}

// The Code of a function that is compiled when it is called
@(private="file")
function_later :: proc "contextless" (u: ^Unit, node: ^Node, name: Value) -> ^Code {
	inner := around_find(u, node)
	code := (^Code)(block_new(u.c.vm, .Code, size_of(Code)))
	if code == nil {
		fail(u, "")
		return nil
	}
	code.name, code.traits, code.arity = name, node.traits, node.lazy.arity
	code.source, code.from, code.to = u.c.source, node.from, u32(node.to)
	code.lazy = node.lazy
	code.lazy.is_named = node.value != UNDEFINED && .Statement not_in node.flags
	code.capture_count = u32(inner.captures.count)
	names_free(u.c.vm, &inner.takes)
	code.captures = captures_finish(u, &inner.captures)
	return nil if u.c.p.failed else code
}

// There is no collection while something is compiled, so it is due before that if there may not be enough for so many bytes of
// source and names that are around it. All that is needed has to be held.
@(private)
compile_room :: proc "contextless" (vm: ^VM, bytes, names: int) {
	if need := u32(bytes + names * 8 + 1024) / GRANULE * 12; vm.frontier + need > vm.limit && vm.compiling == 0 && vm.temps_count <= TEMPS_MOST {
		collect(vm)
	}
}

// Compiles a function that is called for the first time. It was right when it was read with the script, so this only fails
// for lack of memory, fuel or stack. Then it stays as it is.
@(private)
code_compile :: proc "contextless" (vm: ^VM, code: ^Code) -> bool {
	lazy := code.lazy
	span := int(code.to) - int(lazy.at)
	burn(vm, 1 + span >> 1) or_return
	compile_room(vm, span, int(lazy.count))
	temps := vm.temps_count
	vm.compiling += 1
	defer {
		vm.compiling -= 1
		vm.temps_count = temps
	}
	p := Parser{vm = vm, source = source_text(code.source)[:code.to], is_known = true}
	c := Compiler{vm = vm, p = &p, source = code.source}
	p.compiler = &c
	p.is_module = code.source.module != nil
	p.at, p.begun, p.withs, p.strict, p.state = int(lazy.at), true, int(lazy.withs), .Strict in code.traits, lazy.around & {.In_Function, .In_Method, .In_Field}
	outside := Node{kind = .Function}
	p.function = &outside
	node: ^Node
	begun := p
	for {
		if .Eval_Vars in code.traits {
			eval_add(&p, code.from)
			p.again = false
		}
		next(&p)
		p.called_at = p.start + 1
		if .Arrow in code.traits {
			node = assign_parse(&p)
		} else {
			node = node_new(&p, .Function)
			node.traits = code.traits - {.Lazy}
			node.value = code.name if lazy.is_named else UNDEFINED
			function_rest_parse(&p, node, true)
		}
		parse_again(&p, &begun) or_break
	}
	made: Code
	if !p.failed {
		if node.kind != .Function || .Lazy in node.traits {
			lexer_fail(&p, "Internal error: a function is another one now")
		} else {
			node.traits += code.traits - {.Lazy}
			c.withs = int(lazy.withs)
			c.known = lazy_names(lazy)
			u := Unit{c = &c, node = node}
			unit_run(&u, &made)
		}
	}
	compiler_free(&c)
	parser_free(&p)
	if p.failed {
		return throw_error(vm, .Syntax_Error, "%s", p.why) // if it is not for one of those
	}
	made.header, made.name, made.source, made.from, made.to = code.header, code.name, code.source, code.from, code.to
	made.captures, made.capture_count = code.captures, code.capture_count
	code^ = made
	raw_free(vm, lazy)
	return true
}

@(private="file")
program_body :: proc "contextless" (u: ^Unit, code: ^Code) {
	if u.c.p.goal == .Module {
		module_body(u)
		return
	}
	u.is_eval = u.c.p.goal == .Eval
	u.has_result = true
	u.is_global = !u.is_eval || .Strict not_in code.traits
	if u.is_eval {
		u.vars = i32(u.c.p.vars)
	} else {
		for _ in 0 ..< u.c.p.withs { // objects that the host gives as arguments
			with_declare(u, scope_begin(u))
			code.params += 1
		}
	}
	u.result = slot_new(u)
	scope := scope_begin(u)
	if u.is_eval && u.is_global {
		eval_vars_check(u)
	} else if u.is_global {
		globals_check(u)
	}
	for name := u.node.c; name != nil; name = name.next {
		if !u.is_global {
			declare(u, scope, name.value, .Var)
		} else if u.is_eval {
			if .Hoisted not_in name.flags || eval_can_hoist(u, name.value) {
				eval_var_emit(u, name.value, false)
			}
		} else if .Hoisted not_in name.flags || is_free(u, name.value) {
			emit_name(u, .Define_Var, name.value)
		}
	}
	declare_block(u, scope, u.node.b, is_body = true)
	u.is_global = false
	statements(u, u.node.b)
	emit(u, .Get_Local, u.result)
	emit(u, .Return)
}

/*
A module is an async function without a name. It begins when it is linked, and stops as a generator does once its variables and functions
are there. It goes on when it is run.
https://262.ecma-international.org/16.0/#sec-source-text-module-record-initialize-environment steps 18 to 24
https://262.ecma-international.org/16.0/#sec-source-text-module-record-execute-module
*/
@(private="file")
module_body :: proc "contextless" (u: ^Unit) {
	scope := scope_begin(u)
	for name := u.node.c; name != nil; name = name.next {
		declare(u, scope, name.value, .Var)
	}
	declare_block(u, scope, u.node.b, is_body = true)
	emit(u, .Start_Generator)
	scope_statements(u, u.node.b)
	emit(u, .Undefined)
	emit(u, .Finish)
}

// The variables that a module exports get the cells that others may have already. From the first to the last, so that each is the
// uppermost when it comes.
@(private="file")
exports_emit :: proc "contextless" (u: ^Unit) {
	m := u.c.p.module
	cells := raw_new(u.c.vm, i32, u.slot) // which one a slot has, or 0
	if cells == nil || !burn(u.c.vm, u.slot >> 3) {
		fail(u, "")
		return
	}
	for &e in m.exports[:m.export_count] {
		if e.request == OWN {
			l := local_find(u, e.from, u.locals, u.c.locals.count)
			if l == nil {
				fail(u, "Internal error: an export is not there")
				return
			}
			e.from, e.cell = UNDEFINED, u32(l.slot)
			cells[l.slot] = 1
		}
	}
	for &cell, slot in cells[:u.slot] {
		if cell != 0 {
			emit(u, .Export, slot)
			word(u, int(m.cell_count))
			cell = i32(m.cell_count)
			m.cell_count += 1
		}
	}
	for &e in m.exports[:m.export_count] {
		if e.request == OWN {
			e.cell = u32(cells[e.cell])
		}
	}
	raw_free(u.c.vm, cells)
}

// What a function or class of a module is called that is only exported as `default`
@(private="file")
shown_name :: proc "contextless" (u: ^Unit, name: Value) -> Value {
	return name if name != u.c.vm.names[.Default_Export] else u.c.vm.names[.Default]
}

// What a `var` of the text of a sloppy `eval` meets on its way out to the function or script that it belongs to
@(private="file")
eval_meets :: proc "contextless" (u: ^Unit, name: Value) -> (l: ^Local, is_mistake: bool) {
	known := around_known(u, name)
	if known == nil || i32(known.withs) < u.vars || u.vars == 0 && known.kind == .Function_Name {
		return
	}
	is_lexical := (known.kind != .Var || is_of_block(known)) && known.is_in != .Caught
	return known, is_lexical || .In_Parameters in u.c.p.around
}

// https://262.ecma-international.org/11.0/#sec-evaldeclarationinstantiation steps 3 to 13, before anything is declared
@(private="file")
eval_vars_check :: proc "contextless" (u: ^Unit) {
	check :: proc "contextless" (u: ^Unit, name: Value, function: bool) {
		if _, is_mistake := eval_meets(u, name); is_mistake || is_lexical_name(u, name) {
			fail(u, "Identifier has already been declared: '", name)
		} else if u.vars == 0 {
			emit_name(u, .Can_Define, name)
			word(u, int(Global_Kind.Function if function else Global_Kind.Var))
		}
	}
	for n := u.node.b; n != nil && !u.c.p.failed; n = n.next {
		if n.kind == .Function && .Statement in n.flags {
			u.c.from = n.from
			check(u, n.value, true)
		}
	}
	for name := u.node.c; name != nil && !u.c.p.failed; name = name.next {
		if .Hoisted not_in name.flags {
			u.c.from = name.from
			check(u, name.value, false)
		}
	}
}

// Nothing is declared if one of the names cannot be.
// https://262.ecma-international.org/11.0/#sec-globaldeclarationinstantiation steps 5 to 12
@(private="file")
globals_check :: proc "contextless" (u: ^Unit) {
	check :: proc "contextless" (u: ^Unit, name: Value, from: u32, kind: Global_Kind) {
		line_set(u, from)
		emit_name(u, .Can_Define, name)
		word(u, int(kind))
	}
	lexicals :: proc "contextless" (u: ^Unit, target: ^Node) {
		#partial switch target.kind {
		case .Name: check(u, target.value, target.from, .Lexical)
		case .Default, .Rest: lexicals(u, target.a)
		case .Property: lexicals(u, target.b)
		case .Object_Pattern, .Array_Pattern:
			for item := target.a; item != nil; item = item.next {
				lexicals(u, item)
			}
		}
	}
	for n := u.node.b; n != nil; n = n.next {
		if n.kind == .Declare && n.token != .Var {
			for d := n.a; d != nil; d = d.next {
				lexicals(u, d.a)
			}
		} else if .Statement in n.flags && (n.kind == .Class || n.kind == .Function) {
			check(u, n.value, n.from, .Lexical if n.kind == .Class else .Function)
		}
	}
	for name := u.node.c; name != nil; name = name.next {
		if .Hoisted not_in name.flags {
			check(u, name.value, name.from, .Var)
		}
	}
}

// A function of a block is only declared outside of it if that is no mistake.
@(private="file")
eval_can_hoist :: proc "contextless" (u: ^Unit, name: Value) -> bool {
	_, is_mistake := eval_meets(u, name)
	return !is_mistake && is_free(u, name)
}

// Declares a variable that was checked, with the function on the stack as its value if it is one.
@(private="file")
eval_var_emit :: proc "contextless" (u: ^Unit, name: Value, function: bool) {
	if l, _ := eval_meets(u, name); l != nil && l.is_in != .Caught {
		if function {
			index, _ := capture(u, name, u.locals)
			emit(u, .Set_Cell, index)
			emit(u, .Pop)
		}
		return
	}
	if u.vars == 0 {
		emit_name(u, .Define_Function if function else .Define_Var, name)
		return
	}
	emit_effect(u, .Define_Inside, constant(u, name), -1 if function else 0)
	index, _ := capture(u, with_name(int(u.vars)), u.locals)
	word(u, index)
	word(u, int(function))
}

@(private="file")
function_body :: proc "contextless" (u: ^Unit, code: ^Code) {
	node := u.node
	names := &u.c.vm.names
	if node.traits & {.Has_Initializer, .Derived} == {.Has_Initializer} {
		initializer_emit(u)
	}
	// The parameters come first, as the caller puts them there
	// https://262.ecma-international.org/11.0/#sec-functiondeclarationinstantiation
	has_defaults := false
	for param := node.a; param != nil; param = param.next {
		if param.kind == .Rest {
			code.traits += {.Has_Rest}
			break
		}
		code.params += 1
		has_defaults |= param.kind == .Default
		code.arity += 0 if has_defaults else 1
	}
	slot_new(u, int(code.params))
	u.params = i32(code.params)
	code.traits += {.Simple_Parameters}
	for param := node.a; param != nil; param = param.next {
		if param.kind != .Name {
			code.traits -= {.Simple_Parameters}
		}
	}
	if .Has_Rest in code.traits {
		code.rest_slot = u32(slot_new(u))
	}
	if node.value != UNDEFINED && .Statement not_in node.flags && node.traits & {.Arrow, .Method, .Class} == {} {
		add(u, &u.c.locals, Local{name = node.value, slot = i32(slot_new(u)), kind = .Function_Name, ready = true, withs = u8(u.c.withs)})
		emit(u, .Callee)
		emit(u, .Put_Local, u.slot - 1)
	}
	if .Eval_Vars in node.traits {
		with_declare(u, scope_begin(u))
		u.vars = i32(u.c.withs)
	}
	u.in_params = true
	body := scope_begin(u)
	// From the first parameter on that something is computed for, they are only there one after the other. Until then their
	// variables are empty, so they are not where the caller has put the values.
	scoped := u32(0)
	for param := node.a; param != nil && !computes(param); param = param.next {
		scoped += 1
	}
	is_scoped := scoped < code.params + u32(.Has_Rest in code.traits)
	if .Has_Arguments in code.traits && !param_named(u, names[.Arguments]) && (is_scoped || is_free(u, names[.Arguments])) {
		code.arguments_slot = u32(slot_new(u))
		add(u, &u.c.locals, Local{name = names[.Arguments], slot = i32(code.arguments_slot), ready = true, withs = u8(u.c.withs)})
	} else {
		code.traits -= {.Has_Arguments}
	}
	index := u32(0)
	first := u.slot
	u.named = i32(u.c.locals.count)
	for param := node.a; param != nil; param = param.next {
		target := param_target(param)
		if target.kind == .Name && index < scoped {
			add(u, &u.c.locals, Local{name = target.value, slot = i32(index), ready = true, withs = u8(u.c.withs)})
		} else if index >= scoped {
			before := u.c.locals.count
			declare_names(u, body, target, .Var, false)
			for i in before ..< u.c.locals.count {
				u.c.locals.items[i].ready = false
			}
		} else {
			declare_names(u, body, target, .Var, false)
			first = u.slot
		}
		index += 1
	}
	u.named[1] = i32(u.c.locals.count)
	if u.slot > first {
		emit(u, .Holes, first)
		word(u, u.slot - first)
	}
	index = 0
	for param := node.a; param != nil; param = param.next {
		target := param.a if param.kind == .Rest else param
		if target.kind != .Name || index >= scoped {
			emit(u, .Get_Local, int(index))
			if index >= scoped || param_target(param).kind != .Name {
				pattern(u, target, true)
			} else {
				default_emit(u, target)
				emit(u, .Put_Local, int(index))
			}
		}
		index += 1
	}
	u.in_params = false
	if is_scoped {
		// Closures among the parameters do not see the variables of the body, so those are others: step 28.
		// https://262.ecma-international.org/11.0/#sec-functiondeclarationinstantiation
		body = scope_begin(u)
		params_redeclare_check(u)
		for name := node.c; name != nil && !u.c.p.failed; name = name.next {
			is_param := name.value == names[.Arguments] && .Has_Arguments in code.traits || is_param_name(u, name.value)
			if .Hoisted not_in name.flags && is_param && local_find(u, name.value, body.locals, u.c.locals.count) == nil {
				load(u, name.value)
				emit(u, .Put_Local, int(declare(u, body, name.value, .Var).slot))
			}
		}
	}
	if .Generator in node.traits {
		emit(u, .Start_Generator)
	}
	if .Lone_Expression in node.flags {
		return_value(u, node.b)
		return_emit(u)
		return
	}
	for name := node.c; name != nil; name = name.next {
		if .Hoisted not_in name.flags || is_free(u, name.value) {
			declare(u, body, name.value, .Var)
		}
	}
	declare_block(u, body, node.b, is_body = true)
	scope_statements(u, node.b)
	emit(u, .Undefined)
	return_emit(u)
}

// Whether a parameter needs something to be computed that may refer to the others, or that may have closures
@(private="file")
computes :: proc "contextless" (n: ^Node) -> bool {
	#partial switch n.kind {
	case .Rest: return computes(n.a)
	case .Default: return !is_plain(n.b) || computes(n.a)
	case .Property: return .Computed in n.flags && !is_plain(n.a) || computes(n.b)
	case .Object_Pattern, .Array_Pattern:
		for item := n.a; item != nil; item = item.next {
			if computes(item) {
				return true
			}
		}
	}
	return false
}

// A value that is written out, and the same whenever it is made
@(private="file")
is_plain :: proc "contextless" (n: ^Node) -> bool {
	#partial switch n.kind {
	case .Number, .String, .Null, .True, .False, .Regexp: return true
	case .Array, .Object: return n.a == nil
	case .Unary: return (n.token == .Subtract || n.token == .Not || n.token == .Void) && n.a.kind == .Number
	}
	return false
}

@(private="file")
target_has :: proc "contextless" (target: ^Node, name: Value) -> bool {
	#partial switch target.kind {
	case .Name: return target.value == name
	case .Default, .Rest: return target_has(target.a, name)
	case .Property: return target_has(target.b, name)
	case .Object_Pattern, .Array_Pattern:
		for item := target.a; item != nil; item = item.next {
			if target_has(item, name) {
				return true
			}
		}
	}
	return false
}

@(private="file")
param_named :: proc "contextless" (u: ^Unit, name: Value) -> bool {
	for param := u.node.a; param != nil; param = param.next {
		if target_has(param, name) {
			return true
		}
	}
	return false
}

// The same, once they are among the locals
@(private="file")
is_param_name :: proc "contextless" (u: ^Unit, name: Value) -> bool {
	return u.named[1] > u.named[0] && !u.c.p.failed && local_find(u, name, int(u.named[0]), int(u.named[1])) != nil
}

// What let, const or class of the whole function declares cannot be a parameter as well.
// https://262.ecma-international.org/11.0/#sec-function-definitions-static-semantics-early-errors
@(private="file")
params_redeclare_check :: proc "contextless" (u: ^Unit) {
	for i in u.locals ..< u.c.locals.count {
		if name := u.c.locals.items[i].name; is_param_name(u, name) && is_lexical_name(u, name) {
			fail(u, "Identifier has already been declared: '", name)
			return
		}
	}
}

// No parameter, let, const or class of the whole function has this name, so a function of a block can be a variable too:
// https://262.ecma-international.org/11.0/#sec-web-compat-functiondeclarationinstantiation
@(private="file")
is_free :: proc "contextless" (u: ^Unit, name: Value) -> bool {
	return !is_param_name(u, name) && !is_lexical_name(u, name)
}

@(private="file")
is_lexical_name :: proc "contextless" (u: ^Unit, name: Value) -> bool {
	OFTEN :: 8 // our choice
	u.asked += 1
	if u.asked <= OFTEN || u.c.p.failed {
		return !u.c.p.failed && declares(u.node.b, name)
	}
	if u.asked == OFTEN + 1 && !lexicals_add(u.c.vm, &u.lexicals, u.node.b) {
		fail(u, "")
	}
	return name_at(u.c.vm, &u.lexicals, name) != nil
}

// What let, const and class among the statements declare. False if there is no memory.
@(private="file")
lexicals_add :: proc "contextless" (vm: ^VM, m: ^Name_Map, statements: ^Node) -> bool {
	target_add :: proc "contextless" (vm: ^VM, m: ^Name_Map, target: ^Node) -> bool {
		#partial switch target.kind {
		case .Name:
			at := name_add(vm, m, target.value)
			(at != nil) or_return
			at^ = 0
		case .Default, .Rest: return target_add(vm, m, target.a)
		case .Property: return target_add(vm, m, target.b)
		case .Object_Pattern, .Array_Pattern:
			for item := target.a; item != nil; item = item.next {
				target_add(vm, m, item) or_return
			}
		}
		return true
	}
	for n := statements; n != nil; n = n.next {
		if n.kind == .Class && .Statement in n.flags {
			name := Node{kind = .Name, value = n.value}
			target_add(vm, m, &name) or_return
		} else if n.kind == .Declare && n.token != .Var {
			for d := n.a; d != nil; d = d.next {
				target_add(vm, m, d.a) or_return
			}
		}
	}
	return true
}

// Whether one of the statements is a let, const or class of this name
@(private="file")
declares :: proc "contextless" (statements: ^Node, name: Value) -> bool {
	for n := statements; n != nil; n = n.next {
		if n.kind == .Class && .Statement in n.flags && n.value == name {
			return true
		}
		if n.kind == .Declare && n.token != .Var {
			for d := n.a; d != nil; d = d.next {
				if target_has(d.a, name) {
					return true
				}
			}
		}
	}
	return false
}

// Gives the function of a block to the variable of the whole function, where its declaration stands.
@(private="file")
hoisted_emit :: proc "contextless" (u: ^Unit, name: Value) {
	if !is_free(u, name) {
		return
	}
	for end := u.c.locals.count; !u.c.p.failed; {
		l := local_find(u, name, u.locals, end)
		if l == nil {
			break
		}
		if is_of_block(l) || l.kind != .Var { // It can only have the name of what is caught around it.
			end = int((uintptr(l) - uintptr(u.c.locals.items)) / size_of(Local))
			continue
		}
		slot := int(l.slot)
		load(u, name)
		emit(u, .Put_Local, slot)
		return
	}
	if .Program in u.node.traits && u.is_eval {
		if eval_can_hoist(u, name) {
			load(u, name)
			if l, _ := eval_meets(u, name); l == nil && u.vars == 0 {
				emit_name(u, .Set_Global, name)
				emit(u, .Pop)
			} else {
				eval_var_emit(u, name, true)
			}
		}
	} else if .Program in u.node.traits {
		load(u, name)
		emit_name(u, .Set_Global, name)
		emit(u, .Pop)
	}
}

// The name or pattern of a parameter
@(private="file")
param_target :: proc "contextless" (param: ^Node) -> ^Node {
	target := param
	for target.kind == .Default || target.kind == .Rest {
		target = target.a
	}
	return target
}

// -- Statements --

@(private="file")
statements :: proc "contextless" (u: ^Unit, first: ^Node) {
	for n := first; n != nil && !u.c.p.failed; n = n.next {
		statement(u, n)
	}
}

@(private="file")
block :: proc "contextless" (u: ^Unit, first: ^Node) {
	scope := scope_begin(u)
	declare_block(u, scope, first)
	scope_statements(u, first)
	scope_end(u, scope)
}

// All statements of a scope, which may have a `using` among them
@(private="file")
scope_statements :: proc "contextless" (u: ^Unit, first: ^Node) {
	for n := first; n != nil; n = n.next {
		if .Using in n.flags {
			statements_disposed(u, first)
			return
		}
	}
	statements(u, first)
}

@(private="file")
statements_disposed :: #force_no_inline proc "contextless" (u: ^Unit, first: ^Node) {
	awaits := false
	for n := first; n != nil; n = n.next {
		awaits |= n.flags >= {.Using, .Awaits}
	}
	d: Disposal
	disposal_begin(u, &d, awaits)
	statements(u, first)
	disposal_end(u, &d)
}

// What a scope with a `using` is in. It ends as if there was a `finally`, but with instructions of our own in that.
@(private="file")
Disposal :: struct {
	using control: Control,
	exits, first:  int, // of what is in it
	outer:         int, // `Unit.disposal` around it
	is_async:      bool, // there is an `await using`
}

@(private="file")
disposal_begin :: proc "contextless" (u: ^Unit, d: ^Disposal, is_async: bool) {
	control_begin(u, d, .Finally)
	d.slot = slot_new(u, SCOPE_SLOTS)
	emit(u, .Undefined)
	emit(u, .Put_Local, d.slot + 2)
	d.exits, d.first, d.outer, d.is_async = u.exits.count, u.insts.count, u.disposal, is_async
	u.disposal = d.slot
	u.guards += 1
}

@(private="file")
disposal_end :: proc "contextless" (u: ^Unit, d: ^Disposal) {
	u.guards -= 1
	u.disposal = d.outer
	level := d.slot + SCOPE_SLOTS
	finally_begin(u, d, d.first, level)
	top := u.insts.count
	emit(u, .Dispose, d.slot)
	done := u.insts.count
	word(u, 0)
	if d.is_async {
		from := u.insts.count
		await_emit(u)
		to := u.insts.count
		emit(u, .Pop)
		emit(u, .Loop, top)
		handler(u, from, to, u.insts.count, level)
		grow(u, 1)
		emit(u, .Dispose_Failed, d.slot)
		emit(u, .Loop, top)
	} else {
		grow(u, -1) // It never gets there.
	}
	word_land(u, done)
	finally_end(u, d, d.exits)
}

// The value on the stack is what is declared, and has to be disposed of when the scope ends.
@(private="file")
using_emit :: proc "contextless" (u: ^Unit, declare: ^Node) {
	if .Using in declare.flags {
		emit(u, .Dispose_Add, u.disposal)
		word(u, int(.Awaits in declare.flags))
	}
}

@(private="file")
statement :: proc "contextless" (u: ^Unit, n: ^Node) {
	if !nested(u.c.p) {
		return
	}
	line_set(u, n.from)
	#partial switch n.kind {
	case .If, .For, .For_In, .For_Of, .While, .Do, .With, .Switch, .Try: result_clear(u)
	}
	if n.kind != .Labelled && n.kind != .For && n.kind != .For_In && n.kind != .For_Of && n.kind != .While && n.kind != .Do && u.labels != nil {
		// Only `break` can name the label of anything but a loop
		// https://262.ecma-international.org/11.0/#sec-labelled-statements
		c: Control
		control_begin(u, &c, .Block)
		scope := scope_begin(u)
		statement(u, n)
		control_end(u)
		close_captured(u, scope)
		return
	}
	#partial switch n.kind {
	case .Empty:
	case .Expression:
		if !u.has_result {
			discard(u, n.a)
		} else {
			expression(u, n.a)
			emit(u, .Put_Local, u.result)
		}
	case .Declare:
		for d := n.a; d != nil; d = d.next {
			line_set(u, d.from)
			if d.b == nil {
				if n.token == .Var {
					continue
				}
				emit(u, .Undefined)
			} else if n.token == .Var && d.a.kind == .Name && is_in_with(u, d.a.value) {
				with_find(u, d.a.value)
				expression(u, d.b, d.a.value)
				name_put(u, d.a.value)
				emit(u, .Pop)
				continue
			} else {
				expression(u, d.b, shown_name(u, d.a.value) if d.a.kind == .Name else UNDEFINED)
			}
			using_emit(u, n)
			if n.token != .Var {
				pattern(u, d.a, true)
			} else if d.a.kind == .Name {
				store(u, d.a.value, false, true)
			} else {
				pattern(u, d.a, false)
			}
		}
	case .Function: // is there from the beginning of the block
		if .Hoisted in n.flags {
			hoisted_emit(u, n.value)
		}
	case .Class:
		class_emit(u, n, shown_name(u, n.value))
		store(u, n.value, true, true)
	case .Block:
		block(u, n.a)
	case .If:
		if_emit(u, n)
	case .For:
		for_emit(u, n)
	case .For_In, .For_Of:
		for_each_emit(u, n)
	case .With: // https://262.ecma-international.org/11.0/#sec-with-statement
		expression(u, n.a)
		line_set(u, n.from)
		emit(u, .To_Object)
		scope := scope_begin(u)
		emit(u, .Put_Local, with_declare(u, scope))
		statement(u, n.d)
		u.c.withs -= 1
		scope_end(u, scope)
	case .While, .Do:
		c: Control
		control_begin(u, &c, .Loop)
		scope := scope_begin(u)
		start := -1
		if n.kind == .While {
			jump(u, .Jump, &start)
		}
		top := u.insts.count
		statement(u, n.d)
		land(u, c.continues)
		close_captured(u, scope)
		land(u, start)
		line_set(u, n.a.from)
		expression(u, n.a)
		emit(u, .Loop_If_True, top)
		control_end(u)
		close_captured(u, scope)
	case .Return:
		if n.a == nil {
			emit(u, .Undefined)
		} else {
			return_value(u, n.a)
			if u.node.traits & {.Generator, .Async} == {.Generator, .Async} {
				await_emit(u)
			}
		}
		leave(u, .Return, nil)
	case .Throw:
		expression(u, n.a)
		line_set(u, n.from)
		emit(u, .Throw)
	case .Break, .Continue:
		target := u.control
		for ; target != nil; target = target.before {
			if target.kind == .Finally || n.kind == .Continue && target.kind != .Loop {
				continue
			}
			if n.value == HOLE {
				if target.kind != .Block {
					break
				}
				continue
			}
			label := target.labels
			for label != nil && label.value != n.value {
				label = label.b
			}
			if label != nil {
				break
			}
		}
		if target == nil {
			if n.value != HOLE {
				fail(u, "Undefined label '", n.value)
			} else {
				fail(u, "Illegal break statement" if n.kind == .Break else "Illegal continue statement: no surrounding iteration statement")
			}
			return
		}
		leave(u, n.kind, target)
	case .Labelled:
		if label_find(u, n.value) {
			fail(u, "Label has already been declared: '", n.value)
			return
		}
		n.b = u.labels
		u.labels = n
		statement(u, n.a)
		u.labels = nil
	case .Try:
		try_emit(u, n)
	case .Switch:
		switch_emit(u, n)
	case .Field:
		field_emit(u, n)
	}
	if u.depth != 0 && !u.c.p.failed { // a mistake of ours, which must not get to the interpreter
		fail(u, "Internal error: operands are left")
	}
}

// https://262.ecma-international.org/11.0/#sec-labelled-statements-static-semantics-containsduplicatelabels
@(private="file")
label_find :: proc "contextless" (u: ^Unit, name: Value) -> bool {
	labels := u.labels
	for c := u.control;; c = c.before {
		for label := labels; label != nil; label = label.b {
			if label.value == name {
				return true
			}
		}
		if c == nil {
			return false
		}
		u.c.vm.fuel -= 1
		labels = c.labels
	}
}

// Statements that have others in them give undefined if none of those gives a value, and not what was there before.
// https://262.ecma-international.org/11.0/#sec-updateempty
@(private="file")
result_clear :: proc "contextless" (u: ^Unit) {
	if u.has_result {
		emit(u, .Undefined)
		emit(u, .Put_Local, u.result)
	}
}

@(private="file")
if_emit :: proc "contextless" (u: ^Unit, first: ^Node) {
	end := -1
	for n := first; n != nil; n = n.c {
		if n.kind != .If {
			statement(u, n)
			break
		}
		line_set(u, n.from)
		other := -1
		expression(u, n.a)
		jump(u, .Jump_If_False, &other)
		statement(u, n.b)
		if n.c != nil {
			jump(u, .Jump, &end)
		}
		land(u, other)
	}
	land(u, end)
}

// The condition is at the end, so that there is one jump in each round
// https://262.ecma-international.org/11.0/#sec-for-statement
@(private="file")
for_emit :: proc "contextless" (u: ^Unit, n: ^Node) {
	labels := u.labels // of the loop, not of what is in front of it
	u.labels = nil
	scope := scope_begin(u)
	is_lexical := false
	is_using := n.a != nil && .Using in n.a.flags
	d: Disposal
	if n.a != nil && n.a.kind == .Declare {
		if n.a.token != .Var {
			is_lexical = true
			first := u.slot
			for d := n.a.a; d != nil; d = d.next {
				declare_names(u, scope, d.a, .Const if n.a.token == .Const else .Let, false)
			}
			emit(u, .Holes, first)
			word(u, u.slot - first)
		}
		if is_using {
			disposal_begin(u, &d, .Awaits in n.a.flags)
		}
		statement(u, n.a)
		if is_lexical {
			close_captured(u, scope) // The first round has its own too.
		}
	} else if n.a != nil {
		discard(u, n.a)
	}
	u.labels = labels
	c: Control
	control_begin(u, &c, .Loop)
	start := -1
	if n.b != nil {
		jump(u, .Jump, &start)
	}
	top := u.insts.count
	statement(u, n.d)
	land(u, c.continues)
	// Each round has its own variables: closures keep those that they have.
	// https://262.ecma-international.org/11.0/#sec-createperiterationenvironment
	if is_lexical && .Closures in n.flags {
		emit(u, .Close, scope.slot)
	} else {
		close_captured(u, scope)
	}
	if n.c != nil {
		line_set(u, n.c.from)
		discard(u, n.c)
	}
	land(u, start)
	if n.b != nil {
		line_set(u, n.b.from)
		expression(u, n.b)
		emit(u, .Loop_If_True, top)
	} else {
		emit(u, .Loop, top)
	}
	control_end(u)
	if is_using {
		disposal_end(u, &d)
	}
	scope_end(u, scope)
}

// https://262.ecma-international.org/11.0/#sec-for-in-and-for-of-statements
@(private="file")
for_each_emit :: proc "contextless" (u: ^Unit, n: ^Node) {
	labels := u.labels
	u.labels = nil
	scope := scope_begin(u)
	is_lexical := n.a.kind == .Declare && n.a.token != .Var
	target := n.a.a.a if n.a.kind == .Declare else n.a
	kind := Local_Kind.Const if n.a.token == .Const else .Let
	if n.a.kind == .Declare && n.a.a.b != nil { // for (var a = 1 in b), of old scripts
		statement(u, n.a)
	}
	if is_lexical { // the names are there while the object is found, but without a value
		first := u.slot
		declare_names(u, scope, target, kind, false)
		emit(u, .Holes, first)
		word(u, u.slot - first)
	}
	expression(u, n.b)
	if is_lexical {
		scope_end(u, scope)
	}
	is_of := n.kind == .For_Of
	slot := slot_new(u, 2)
	is_async := .Awaits in n.flags
	emit(u, .Iter_Open_Async if is_async else .Iter_Open if is_of else .For_In_Open, slot)
	u.labels = labels
	c: Control
	control_begin(u, &c, .Loop)
	c.slot = slot
	round := scope_begin(u)
	top := u.insts.count
	if is_async {
		grow(u, 2) // for the call
		grow(u, -2)
		emit(u, .Iter_Call, slot)
		await_emit(u)
	}
	emit(u, .Iter_Result if is_async else .Iter_Next if is_of else .For_In_Next, slot)
	done := u.insts.count
	word(u, 0)
	from := u.insts.count
	if is_lexical {
		first := u.slot
		declare_names(u, round, target, kind, false)
		if target.kind != .Name && u.slot > first {
			emit(u, .Holes, first)
			word(u, u.slot - first)
		}
	}
	c.awaits = is_async
	c.iterates = is_of // only the body can leave it while it runs
	is_using := .Using in n.a.flags
	d: Disposal
	if is_using {
		disposal_begin(u, &d, .Awaits in n.a.flags)
		using_emit(u, n.a)
	}
	pattern(u, target, is_lexical)
	u.guards += int(is_of)
	statement(u, n.d)
	u.guards -= int(is_of)
	if is_using {
		disposal_end(u, &d)
	}
	land(u, c.continues)
	scope_end(u, round)
	emit(u, .Loop, top)
	to := u.insts.count
	c.iterates = false
	if is_of {
		if c.breaks >= 0 {
			control_end(u)
			close_captured(u, round)
			iterator_close_emit(u, slot, is_async)
			c.breaks = -1
			jump(u, .Jump, &c.breaks)
		} else {
			u.control = c.before
		}
		handler(u, from, to, u.insts.count, round.slot)
		grow(u, 1)
		if is_async { // What was thrown counts, and not what closing throws.
			thrown := slot_new(u)
			emit(u, .Put_Local, thrown)
			closing := u.insts.count
			nothing := async_close_emit(u, slot)
			after := -1
			end := u.insts.count
			jump(u, .Jump, &after)
			handler(u, closing, end, u.insts.count, u.slot)
			land(u, after)
			emit(u, .Pop)
			word_land(u, nothing)
			emit(u, .Get_Local, thrown)
		} else {
			emit(u, .Iter_Abandon, slot)
		}
		emit(u, .Rethrow)
		land(u, c.breaks)
	} else {
		control_end(u)
		close_captured(u, round)
	}
	if done < u.insts.count {
		u.insts.items[done] = u32(u.insts.count)
	}
	scope_end(u, scope)
}

@(private="file")
handler :: proc "contextless" (u: ^Unit, from, to, target, slot: int) {
	if u.scans {
		return
	}
	first := u.gaps.count
	for first > 0 && u.gaps.items[first - 1].from >= from {
		first -= 1
	}
	at := from
	for i in first ..= u.gaps.count {
		end, next := to, to
		if i < u.gaps.count {
			gap := u.gaps.items[i]
			if gap.loop >= from {
				continue
			}
			end, next = gap.from, gap.to
		}
		if end > at {
			add(u, &u.handlers, Handler{u32(at), u32(end), u32(target), u32(slot)})
		}
		at = next
	}
}

// https://262.ecma-international.org/11.0/#sec-try-statement
@(private="file")
try_emit :: proc "contextless" (u: ^Unit, n: ^Node) {
	scope := scope_begin(u)
	c: Control
	is_program := u.has_result
	if n.d != nil {
		control_begin(u, &c, .Finally)
		c.slot = slot_new(u, 3 if is_program else 2)
	}
	exits := u.exits.count
	level := u.slot
	first := u.insts.count
	u.guards += 1
	block(u, n.a)
	u.guards -= 1
	if n.c != nil {
		after := -1
		to := u.insts.count
		jump(u, .Jump, &after)
		handler(u, first, to, u.insts.count, level)
		grow(u, 1)
		inner := scope_begin(u)
		result_clear(u)
		if n.b != nil {
			declare_names(u, inner, n.b, .Let, false)
			if n.b.kind == .Name && !u.c.p.failed {
				u.c.locals.items[u.c.locals.count - 1].is_in = .Caught
			}
			pattern(u, n.b, true)
		} else {
			emit(u, .Pop)
		}
		u.guards += int(n.d != nil)
		block(u, n.c.a)
		u.guards -= int(n.d != nil)
		scope_end(u, inner)
		land(u, after)
	}
	if n.d != nil {
		finally_begin(u, &c, first, level)
		if u.captured != scope.captures {
			emit(u, .Close, level)
		}
		if is_program { // What it gives counts only if it leads somewhere else.
			emit(u, .Get_Local, u.result)
			emit(u, .Put_Local, c.slot + 2)
			result_clear(u)
		}
		block(u, n.d)
		if is_program {
			emit(u, .Get_Local, c.slot + 2)
			emit(u, .Put_Local, u.result)
		}
		finally_end(u, &c, exits)
	}
	scope_end(u, scope)
}

// All ways out of what is between `first` and here lead behind this, with the first two slots of the Control set. The cells of
// variables from `level` on are closed if something was thrown.
@(private="file")
finally_begin :: proc "contextless" (u: ^Unit, c: ^Control, first, level: int) {
	to := u.insts.count
	u.control = c.before
	emit(u, .Int, 0)
	emit(u, .Put_Local, c.slot + 1)
	jump(u, .Jump, &c.continues)
	handler(u, first, to, u.insts.count, level)
	grow(u, 1)
	emit(u, .Put_Local, c.slot)
	emit(u, .Int, THROWN_EXIT)
	emit(u, .Put_Local, c.slot + 1)
	land(u, c.continues)
}

// Goes on with what was to happen before. `exits` is how many there were in front of the statement.
@(private="file")
finally_end :: proc "contextless" (u: ^Unit, c: ^Control, exits: int) {
	is_exit :: proc "contextless" (u: ^Unit, slot, exit: int) -> int {
		other := -1
		emit(u, .Get_Local, slot)
		emit(u, .Int, exit)
		emit(u, .Strict_Equal)
		jump(u, .Jump_If_False, &other)
		return other
	}
	for i := exits; i < u.exits.count; i += 1 {
		exit := u.exits.items[i]
		if exit.owner != c {
			continue
		}
		u.exits.items[i].owner = nil // another statement may have its Control at the same address
		other := is_exit(u, c.slot + 1, i + FIRST_EXIT)
		if exit.kind == .Return {
			emit(u, .Get_Local, c.slot)
		}
		leave(u, exit.kind, exit.target)
		land(u, other)
	}
	other := is_exit(u, c.slot + 1, THROWN_EXIT)
	emit(u, .Get_Local, c.slot)
	emit(u, .Rethrow)
	land(u, other)
}

// https://262.ecma-international.org/11.0/#sec-switch-statement
@(private="file")
switch_emit :: proc "contextless" (u: ^Unit, n: ^Node) {
	scope := scope_begin(u)
	slot := slot_new(u)
	expression(u, n.a)
	emit(u, .Put_Local, slot)
	c: Control
	control_begin(u, &c, .Switch)
	inner := scope_begin(u)
	// All clauses are one block, whose functions may be in any of them.
	for clause := n.b; clause != nil; clause = clause.next {
		declare_block(u, inner, clause.b, true)
	}
	for clause := n.b; clause != nil; clause = clause.next {
		if clause.a != nil {
			chain := -1
			line_set(u, clause.from)
			emit(u, .Get_Local, slot)
			expression(u, clause.a)
			emit(u, .Strict_Equal)
			jump(u, .Jump_If_True, &chain)
			clause.value = int_value(i32(chain))
		}
	}
	other := -1
	jump(u, .Jump, &other)
	has_default := false
	for clause := n.b; clause != nil; clause = clause.next {
		if clause.a != nil {
			land(u, int(as_int(clause.value)))
		} else {
			land(u, other)
			has_default = true
		}
		statements(u, clause.b)
	}
	if !has_default {
		land(u, other)
	}
	control_end(u)
	scope_end(u, scope)
}

// -- Patterns --

// What is on the stack, or another value if that is undefined
@(private="file")
default_emit :: proc "contextless" (u: ^Unit, n: ^Node) {
	end := -1
	jump(u, .Jump_If_Defined_Keep, &end)
	expression(u, n.b, n.a.value if n.a.kind == .Name && .Parens not_in n.a.flags else UNDEFINED)
	land(u, end)
}

// Takes the value from the stack and puts it, or parts of it, where the target says
// https://262.ecma-international.org/11.0/#sec-destructuring-assignment
// https://262.ecma-international.org/11.0/#sec-destructuring-binding-patterns
@(private="file")
pattern :: proc "contextless" (u: ^Unit, target: ^Node, begins: bool) {
	if !nested(u.c.p) {
		return
	}
	#partial switch target.kind {
	case .Name:
		if !begins && is_in_with(u, target.value) {
			with_find(u, target.value)
			emit(u, .Roll, 1)
			name_put(u, target.value)
			emit(u, .Pop)
			return
		}
		store(u, target.value, begins, true)
	case .Default:
		default_emit(u, target)
		pattern(u, target.a, begins)
	case .Member:
		expression(u, target.a)
		emit(u, .Roll, 1)
		emit_name(u, .Set_Property, target.value)
		emit(u, .Pop)
	case .Index:
		expression(u, target.a)
		expression(u, target.b)
		emit(u, .Roll, 2)
		emit_index(u, target, .Set_Index)
		emit(u, .Pop)
	case .Super_Member, .Super_Index:
		base := super_place(u, target)
		emit(u, .Roll, 2)
		emit(u, .Set_Super, base)
		emit(u, .Pop)
	case .Call:
		call_place(u, target)
		emit(u, .Pop)
		emit(u, .Pop)
	case .Object_Pattern:
		object_pattern(u, target, begins)
	case .Array_Pattern:
		slot := slot_new(u, 2)
		emit(u, .Iter_Open, slot)
		c: Control // that a `yield` in the pattern can lead out of
		control_begin(u, &c, .Block)
		c.iterates, c.slot = true, slot
		from := u.insts.count
		for item := target.a; item != nil; item = item.next {
			#partial switch item.kind {
			case .Hole:
				emit(u, .Iter_Step, slot)
				emit(u, .Pop)
			case .Rest:
				below, base := member_begin(u, item.a, begins)
				emit(u, .Iter_Rest, slot)
				part_store(u, item.a, begins, below, base)
			case:
				below, base := member_begin(u, item, begins)
				emit(u, .Iter_Step, slot)
				part_store(u, item, begins, below, base)
			}
		}
		to := u.insts.count
		control_end(u)
		emit(u, .Iter_Close, slot)
		end := -1
		jump(u, .Jump, &end)
		// What throws in between leaves the statement, so nothing else has to be on the stack.
		depth := u.depth
		handler(u, from, to, u.insts.count, u.slot)
		u.depth = 0
		grow(u, 1)
		emit(u, .Iter_Abandon, slot)
		emit(u, .Rethrow)
		u.depth = depth
		land(u, end)
	}
}

// What says where a part of a pattern goes, if that is a member or can be one. It is found before the value is, and stays below that.
// https://262.ecma-international.org/11.0/#sec-runtime-semantics-keyeddestructuringassignmentevaluation, step 1
@(private="file")
member_begin :: proc "contextless" (u: ^Unit, part: ^Node, begins: bool) -> (below, base: int) {
	target := part.a if part.kind == .Default else part
	#partial switch target.kind {
	case .Name:
		if !begins && is_in_with(u, target.value) {
			with_find(u, target.value)
			return 1, 0
		}
	case .Member:
		expression(u, target.a)
		return 1, 0
	case .Index:
		expression(u, target.a)
		expression(u, target.b)
		return 2, 0
	case .Super_Member, .Super_Index:
		base = super_place(u, target)
		return 2, base
	}
	return 0, 0
}

// Takes the value of the part from the stack, and what member_begin put there.
@(private="file")
part_store :: proc "contextless" (u: ^Unit, part: ^Node, begins: bool, below, base: int) {
	if below == 0 {
		pattern(u, part, begins)
		return
	}
	if part.kind == .Default {
		default_emit(u, part)
	}
	place_store(u, part.a if part.kind == .Default else part, base)
	emit(u, .Pop)
}

@(private="file")
object_pattern :: proc "contextless" (u: ^Unit, target: ^Node, begins: bool) {
	emit(u, .Check_Object)
	// The rest needs to know which keys were taken. A slot has those that are computed.
	has_rest := false
	for item := target.a; item != nil; item = item.next {
		has_rest |= item.kind == .Rest
	}
	first := u.slot
	for item := target.a; item != nil; item = item.next {
		if item.kind == .Rest {
			below, base := member_begin(u, item.a, begins)
			emit(u, .Pick, below)
			at := first
			count := 0
			for taken := target.a; taken != item; taken = taken.next {
				if .Computed in taken.flags {
					emit(u, .Get_Local, at)
					at += 1
				} else {
					emit_value(u, taken.a.value)
				}
				count += 1
			}
			emit_effect(u, .New_Array, count, 1 - count)
			emit(u, .Object_Rest)
			part_store(u, item.a, begins, below, base)
			break
		}
		// The key is found first, then where the value goes, and then the value.
		// https://262.ecma-international.org/11.0/#sec-runtime-semantics-propertydestructuringassignmentevaluation
		if .Computed in item.flags {
			expression(u, item.a)
			emit(u, .To_Key)
			if has_rest {
				emit(u, .Set_Local, slot_new(u))
			}
			below, base := member_begin(u, item.b, begins)
			emit(u, .Pick, below + 1)
			emit(u, .Pick, below + 1)
			emit(u, .Get_Index)
			part_store(u, item.b, begins, below, base)
			emit(u, .Pop)
		} else {
			below, base := member_begin(u, item.b, begins)
			emit(u, .Pick, below)
			key_get(u, item.a)
			part_store(u, item.b, begins, below, base)
		}
	}
	emit(u, .Pop)
}

@(private="file")
key_get :: proc "contextless" (u: ^Unit, key: ^Node) {
	if name, ok := key_static(u, key); ok {
		emit_name(u, .Get_Property, name)
	}
}

// As a name for `expression`: that of a key that is only known when it runs. It is right below on the stack then.
NAME_BELOW :: HOLE

// The name that a key gives to a function
// https://262.ecma-international.org/11.0/#sec-setfunctionname
@(private="file")
key_name :: proc "contextless" (u: ^Unit, key: Value) -> Value {
	if !is_int(key) {
		return key
	}
	name, _ := number_string(u.c.vm, key)
	return name
}

// A key that is written out
@(private="file")
key_static :: proc "contextless" (u: ^Unit, key: ^Node) -> (name: Value, ok: bool) {
	name, ok = to_key(u.c.vm, key.value)
	if !ok {
		fail(u, "")
	}
	return
}

// -- Expressions --

// Puts its value on the stack. A function without a name gets the one that is given.
@(private="file")
expression :: proc "contextless" (u: ^Unit, n: ^Node, name := UNDEFINED) {
	if !nested(u.c.p) {
		return
	}
	#partial switch n.kind {
	case .Number, .String: emit_value(u, n.value)
	case .Name:
		if n.value == u.c.vm.names[.Undefined] {
			if resolve(u, n.value).found == .Global && u.c.withs == 0 {
				emit(u, .Undefined)
				return
			}
		}
		name_load(u, n.value, from = n.from)
	case .This:  load(u, u.c.vm.names[.This])
	case .Null:  emit(u, .Null)
	case .True:  emit(u, .True)
	case .False: emit(u, .False)
	case .New_Target: emit(u, .New_Target)
	case .Import_Meta: emit(u, .Import_Meta)
	case .Import_Call:
		expression(u, n.a)
		if n.b != nil {
			expression(u, n.b)
		} else {
			emit(u, .Undefined)
		}
		emit(u, .Import, int(.Deferred in n.flags))
	case .Template:
		count := 0
		for part := n.a; part != nil; part = part.next {
			expression(u, part)
			count += 1
		}
		if count == 1 {
			return
		}
		emit_effect(u, .Template, count, 1 - count)
	case .Template_Object:
		emit(u, .Constant, constant(u, template_object(u, n)))
	case .Regexp:
		emit(u, .Regexp, constant(u, n.value))
		word(u, constant(u, n.b.value))
		add(u, &u.constants, HOLE) // for what it is compiled to
		word(u, u.constants.count - 1)
	case .Function:
		function_emit(u, n, n.value if n.value != UNDEFINED else name)
	case .Class:
		class_emit(u, n, n.value if n.value != UNDEFINED else name)
	case .Array:  array_emit(u, n)
	case .Object: object_emit(u, n)
	case .Unary:  unary_emit(u, n)
	case .Update: update_emit(u, n)
	case .Assign: assign_emit(u, n, false)
	case .Logical:
		// a || b || c || ... leans to the left and can be long.
		links := chain_begin(u, n, .Logical)
		expression(u, links.a)
		for at := links;; at = at.next {
			end := -1
			jump(u, .Jump_If_True_Keep if at.token == .Or else .Jump_If_False_Keep if at.token == .And else .Jump_If_Value_Keep, &end)
			expression(u, at.b)
			land(u, end)
			if at == n {
				break
			}
		}
	case .Conditional:
		// So does a ? b : c ? d : ..., to the right.
		end := -1
		at := n
		for at.kind == .Conditional {
			other := -1
			expression(u, at.a)
			jump(u, .Jump_If_False, &other)
			expression(u, at.b)
			jump(u, .Jump, &end)
			grow(u, -1)
			land(u, other)
			at = at.c
		}
		expression(u, at)
		land(u, end)
	case .Sequence:
		for item := n.a; item != nil; item = item.next {
			if item.next != nil {
				discard(u, item)
			} else {
				expression(u, item)
			}
		}
	case .Super_Member, .Super_Index:
		slot := u.slot
		line_set(u, n.from)
		emit(u, .Get_Super, super_place(u, n))
		u.slot = slot
	case .Binary, .Member, .Index, .Call:
		chain_emit(u, n)
	case .New:
		expression(u, n.a)
		emit(u, .Undefined)
		call_emit(u, n.b, n.from, .New, .New_Spread)
	case .Super_Call:
		super_call(u, n)
	case .Await:
		expression(u, n.a)
		line_set(u, n.from)
		await_emit(u)
	case .Yield, .Yield_All:
		yield_emit(u, n)
	case .Private_Name:
		if resolve(u, n.value).found == .Global && !u.scans {
			fail(u, "Private field must be declared in an enclosing class: '", n.value)
		}
		load(u, n.value)
	case .Optional_Chain:
		optional_emit(u, n.a)
	case:
		fail(u, "Unexpected token")
		grow(u, 1)
	}
}

/*
https://262.ecma-international.org/11.0/#sec-generator-function-definitions-runtime-semantics-evaluation

What comes behind the instruction that stops is for the case that the generator has to throw there, and then for a return,
which takes the operands away that the expression around this one has.
*/
@(private="file")
yield_emit :: proc "contextless" (u: ^Unit, n: ^Node) {
	from := n.from
	if n.a != nil {
		expression(u, n.a)
	} else {
		emit(u, .Undefined)
	}
	line_set(u, from)
	is_async := .Async in u.node.traits
	if n.kind == .Yield {
		if is_async {
			await_emit(u)
		}
		emit(u, .Yield)
		on := u.insts.count
		word(u, 0)
		emit(u, .Throw)
		grow(u, 1)
		if is_async { // what the generator is told to return
			await_emit(u)
		}
		yield_return(u)
		word_land(u, on)
		return
	}
	slot := u.slot
	slot_new(u, 3) // an iterator, and with what the generator goes on: a Resume
	defer u.slot = slot
	emit(u, .Iter_Open_Async if is_async else .Iter_Open, slot)
	emit(u, .Int, int(Resume.Next))
	emit(u, .Put_Local, slot + 2)
	emit(u, .Undefined)
	top := u.insts.count
	grow(u, 2) // for the call
	grow(u, -2)
	emit(u, .Inner_Call, slot)
	cannot := u.insts.count
	word(u, 0)
	if is_async {
		await_emit(u)
	}
	emit(u, .Inner_Result, slot)
	done := u.insts.count
	word(u, 0)
	word(u, 0)
	emit(u, .Yield_Inner, slot)
	word(u, top)
	if is_async {
		emit(u, .Await_Inner, slot)
		word(u, top)
	}
	word_land(u, cannot)
	if is_async {
		await_emit(u)
	}
	word_land(u, done + 1)
	yield_return(u)
	word_land(u, done)
}

@(private="file")
await_emit :: proc "contextless" (u: ^Unit) {
	emit(u, .Await)
	emit(u, .Throw)
	grow(u, 1)
}

@(private="file")
yield_return :: proc "contextless" (u: ^Unit) {
	depth := u.depth
	if depth > 1 {
		emit_effect(u, .Nip, depth - 1, 1 - depth)
	}
	leave(u, .Return, nil)
	u.depth = depth
}

// A word that says where to go on
@(private="file")
word_land :: proc "contextless" (u: ^Unit, at: int) {
	if at < u.insts.count {
		u.insts.items[at] = u32(u.insts.count)
	}
}

// For its effect only
@(private="file")
discard :: proc "contextless" (u: ^Unit, n: ^Node) {
	if n.kind == .Update && n.a.kind == .Name {
		if place := resolve(u, n.a.value); place.found == .Local && place.withs == u.c.withs && !place.checked && (place.kind == .Var || place.kind == .Let) {
			u.written |= place.index < int(u.params)
			emit(u, .Increment_Local if n.token == .Plus_Plus else .Decrement_Local, place.index)
			return
		}
		prefix := n^
		prefix.flags += {.Prefix}
		update_emit(u, &prefix)
		emit(u, .Pop)
		return
	}
	if n.kind == .Assign {
		assign_emit(u, n, true)
		return
	}
	expression(u, n)
	emit(u, .Pop)
}

/*
a + b + c, or a.b().c().d: these lean to the left, and there can be thousands of links. So they are not followed by
recursion, but down to the innermost with a link back in `next`, which nodes that are no items do not use, and up again.
*/
@(private="file")
chain_begin :: proc "contextless" (u: ^Unit, n: ^Node, only := Node_Kind.None) -> ^Node {
	at := n
	for {
		inner := at.a
		if only != .None && inner.kind != only {
			return at
		}
		if only == .None && inner.kind != .Binary && inner.kind != .Member && inner.kind != .Index && inner.kind != .Call {
			return at
		}
		inner.next = at
		at = inner
	}
}

@(private="file")
chain_emit :: proc "contextless" (u: ^Unit, n: ^Node, short: ^int = nil, last_called := false) {
	at := chain_begin(u, n)
	is_method := at.kind == .Call && base_emit(u, at.a)
	if at.kind != .Call {
		// Reading an item of `arguments` changes nothing there, unless that is a function that is called with it as `this`.
		leaks := u.leaks
		expression(u, at.a)
		is_called := at.next.kind == .Call if at != n else last_called
		if at.a.kind == .Name && (at.kind == .Member || at.kind == .Index) && !is_called {
			u.leaks = leaks
		}
	}
	for !u.c.p.failed {
		if .Optional in at.flags && short != nil {
			short_emit(u, 2 if is_method else 1, short)
		}
		called := at.next.kind == .Call if at != n else last_called
		#partial switch at.kind {
		case .Binary:
			expression(u, at.b)
			line_set(u, at.from)
			emit(u, .Has_Private if at.a.kind == .Private_Name else Op(int(at.token) - int(Token.Add)))
		case .Member:
			line_set(u, at.from)
			emit_name(u, .Get_Method if called else .Get_Property, at.value)
		case .Index:
			expression(u, at.b)
			line_set(u, at.from)
			emit_index(u, at, .Get_Index_Method if called else .Get_Index)
		case .Call:
			if !is_method {
				emit(u, .Undefined)
			}
			if .Tail in at.flags {
				call_emit(u, at.b, at.from, .Tail_Call, .Tail_Call_Spread, at.value)
			} else {
				call_emit(u, at.b, at.from, .Call, .Call_Spread, at.value)
			}
		}
		if at == n {
			return
		}
		is_method = called && (at.kind == .Member || at.kind == .Index)
		at = at.next
	}
}

// What is called, if it is not a link itself. True if `this` is there too.
@(private="file")
base_emit :: proc "contextless" (u: ^Unit, n: ^Node) -> bool {
	if n.kind == .Super_Member || n.kind == .Super_Index {
		expression(u, n)
		load(u, u.c.vm.names[.This])
		return true
	}
	if n.kind == .Optional_Chain && (n.a.kind == .Member || n.a.kind == .Index) { // (a?.b)() has the a too
		optional_emit(u, n.a, true)
		return true
	}
	if n.kind == .Name && is_in_with(u, n.value) { // Then the object is `this`.
		with_find(u, n.value)
		found, done := -1, -1
		jump(u, .Jump_If_Defined_Keep, &found)
		load(u, n.value, from = n.from)
		emit(u, .Undefined)
		jump(u, .Jump, &done)
		grow(u, -1)
		land(u, found)
		with_check(u, n.value, 0)
		emit_name(u, .Get_Method, n.value)
		emit(u, .With_This)
		land(u, done)
		return true
	}
	expression(u, n)
	return false
}

// a?.b.c: when a is nothing, all of it is undefined.
// https://262.ecma-international.org/11.0/#sec-optional-chains
@(private="file")
optional_emit :: proc "contextless" (u: ^Unit, chain: ^Node, is_called := false) {
	short, end := -1, -1
	depth := u.depth
	chain_emit(u, chain, &short, is_called)
	jump(u, .Jump, &end)
	land(u, short)
	u.depth = depth
	emit(u, .Undefined)
	if is_called {
		emit(u, .Undefined)
	}
	land(u, end)
}

// Goes to the end of the chain, without what it has on the stack, if the lowest of its `count` values is nothing
@(private="file")
short_emit :: proc "contextless" (u: ^Unit, count: int, short: ^int) {
	go_on := -1
	jump(u, .Jump_If_Value, &go_on)
	word(u, count - 1)
	for _ in 0 ..< count {
		emit(u, .Pop)
	}
	jump(u, .Jump, short)
	grow(u, count)
	land(u, go_on)
}

// The strings of a tagged template. It is made only once, so a function can keep what it made of it.
// https://262.ecma-international.org/11.0/#sec-gettemplateobject
@(private="file")
template_object :: proc "contextless" (u: ^Unit, n: ^Node) -> Value {
	vm := u.c.vm
	if u.scans {
		return UNDEFINED
	}
	cooked, raw := array_new(vm), array_new(vm)
	ok := cooked != nil && raw != nil
	for part := n.a; part != nil && ok; part = part.next {
		ok = array_push(vm, cooked, part.value) && array_push(vm, raw, part.a.value)
	}
	if !ok || entry_add(vm, cooked, vm.names[.Raw], object_value(raw), {}) == nil {
		fail(u, "")
		return UNDEFINED
	}
	cooked.flags += {.Closed, .Sealed, .Frozen, .Fixed_Length}
	raw.flags += {.Closed, .Sealed, .Frozen, .Fixed_Length}
	return object_value(cooked)
}

// The arguments, behind a function and its `this`, and the call. With `...` in them they go into an array first.
// `from` is where it says that it goes wrong: its arguments can have calls in them, and be on other lines.
@(private="file")
call_emit :: proc "contextless" (u: ^Unit, first: ^Node, from: u32, plain, spread: Op, eval_state := UNDEFINED) {
	count := 0
	has_spread := false
	for a := first; a != nil; a = a.next {
		has_spread |= a.kind == .Spread
		count += 1
	}
	if has_spread {
		if first.token == .Super { // of the constructor that a class gets by itself, which runs no iterator
			expression(u, first.a)
		} else {
			items_emit(u, first)
		}
		line_set(u, from)
		if is_int(eval_state) {
			eval_scope_emit(u, eval_state)
			emit(u, .Eval, -1)
		}
		emit(u, spread)
		return
	}
	for a := first; a != nil; a = a.next {
		expression(u, a)
	}
	line_set(u, from)
	if is_int(eval_state) {
		eval_scope_emit(u, eval_state)
		emit(u, .Eval, count)
	}
	emit_effect(u, plain, count, -1 - count)
}

@(private="file")
array_emit :: proc "contextless" (u: ^Unit, n: ^Node) {
	items_emit(u, n.a)
}

@(private="file")
items_emit :: proc "contextless" (u: ^Unit, first: ^Node) {
	AT_ONCE :: 32 // our choice: values on the stack
	count := 0
	item := first
	for item != nil && count < AT_ONCE && item.kind != .Hole && item.kind != .Spread && item.kind != .Items {
		expression(u, item)
		item = item.next
		count += 1
	}
	emit_effect(u, .New_Array, count, 1 - count)
	for ; item != nil; item = item.next {
		#partial switch item.kind {
		case .Hole:
			emit(u, .Array_Hole)
		case .Items:
			constants_emit(u, item)
		case .Spread:
			expression(u, item.a)
			emit(u, .Array_Spread)
		case:
			expression(u, item)
			emit(u, .Array_Push)
		}
	}
}

@(private="file")
constants_emit :: proc "contextless" (u: ^Unit, n: ^Node) {
	if u.scans {
		values_free(u.c.vm, n.values) // It is read again.
		n.values = nil
		return
	}
	emit(u, .Add_Items, constant(u, pointer_value(.Internal, n.values)))
}

// https://262.ecma-international.org/11.0/#sec-object-initializer
@(private="file")
object_emit :: proc "contextless" (u: ^Unit, n: ^Node) {
	emit(u, .New_Object)
	for item := n.a; item != nil && !u.c.p.failed; item = item.next {
		line_set(u, item.from)
		if item.kind == .Items {
			constants_emit(u, item)
			continue
		}
		if item.kind == .Spread {
			expression(u, item.a)
			emit(u, .Copy_Properties)
			continue
		}
		if item.flags & {.Getter, .Setter, .Method} != {} {
			method_emit(u, item, {.Enumerable})
			continue
		}
		if .Computed in item.flags {
			expression(u, item.a)
			emit(u, .To_Key)
			expression(u, item.b, NAME_BELOW)
			emit(u, .Define_Index)
			continue
		}
		name, _ := key_static(u, item.a)
		sets_proto := name == u.c.vm.names[.Proto] && .Short not_in item.flags
		expression(u, item.b, key_name(u, name) if !sets_proto else UNDEFINED)
		if sets_proto {
			// https://262.ecma-international.org/11.0/#sec-__proto__-property-names-in-object-initializers
			emit(u, .Set_Proto)
		} else {
			emit_name(u, .Define_Field, name)
		}
	}
}

@(private="file")
method_emit :: proc "contextless" (u: ^Unit, item: ^Node, flags: bit_set[Method_Flag; u8]) {
	name := UNDEFINED
	if .Computed in item.flags {
		expression(u, item.a)
	} else {
		name, _ = key_static(u, item.a)
		emit_value(u, name)
	}
	function_emit(u, item.b, key_name(u, name))
	all := flags
	if .Getter in item.flags {
		all += {.Getter}
	}
	if .Setter in item.flags {
		all += {.Setter}
	}
	emit(u, .Define_Method, int(transmute(u8)all))
}

// https://262.ecma-international.org/13.0/#sec-runtime-semantics-classdefinitionevaluation
@(private="file")
class_emit :: proc "contextless" (u: ^Unit, n: ^Node, name: Value) {
	scope := scope_begin(u)
	if n.value != UNDEFINED {
		l := declare(u, scope, n.value, .Const)
		emit(u, .Holes, int(l.slot))
		word(u, 1)
	}
	if n.a != nil {
		expression(u, n.a)
	}
	for private := n.d.c if n.d != nil else nil; private != nil && !u.c.p.failed; private = private.next {
		emit_name(u, .New_Private, private.value)
		emit(u, .Put_Local, int(declare(u, scope, private.value, .Var).slot))
	}
	if .Has_Initializer in n.b.traits {
		declare(u, scope, INITIALIZER, .Var)
	}
	code: ^Code
	if u.scans {
		inner_scan(u, n.b)
	} else if code = function_compile(u.c, u, n.b, name if name != NAME_BELOW else UNDEFINED); code == nil && !u.scans {
		return
	}
	emit_effect(u, .New_Class, constant(u, pointer_value(.Internal, code)), 1 if n.a != nil else 2)
	how: bit_set[Class_Flag; u32]
	if n.a != nil {
		how += {.Has_Super}
	}
	if name == NAME_BELOW {
		how += {.Is_Named_Below}
	}
	word(u, int(transmute(u32)how))
	for member := n.c; member != nil && !u.c.p.failed; member = member.next {
		line_set(u, member.from)
		if member.value != UNDEFINED { // it waits in a variable
			if member.b == nil {
				expression(u, member.a)
				emit(u, .To_Key)
			} else {
				function_emit(u, member.b, member.a.value)
				emit(u, .Set_Home, 1 if .Static in member.flags else 0)
			}
			emit(u, .Put_Local, int(declare(u, scope, member.value, .Var).slot))
		} else if .Static in member.flags {
			emit(u, .Roll, 1)
			method_emit(u, member, {})
			emit(u, .Roll, 1)
		} else {
			method_emit(u, member, {})
		}
	}
	if .Has_Initializer in n.b.traits {
		function_emit(u, n.d.a, n.d.a.value)
		emit(u, .Set_Home)
		emit(u, .Put_Local, int(local_slot(u, INITIALIZER)))
	}
	emit(u, .Pop)
	if n.value != UNDEFINED {
		slot := int(local_slot(u, n.value))
		emit(u, .Set_Local, slot)
	}
	if n.d != nil && n.d.b != nil {
		emit(u, .Dup)
		function_emit(u, n.d.b, n.d.b.value)
		emit(u, .Set_Home)
		emit(u, .Roll, 1)
		emit_effect(u, .Call, 0, -1)
		emit(u, .Pop)
	}
	scope_end(u, scope)
}

// Gives a new object its fields: https://262.ecma-international.org/13.0/#sec-initializeinstanceelements
@(private="file")
initializer_emit :: proc "contextless" (u: ^Unit) {
	load(u, INITIALIZER)
	load(u, u.c.vm.names[.This])
	emit_effect(u, .Call, 0, -1)
	emit(u, .Pop)
}

// https://262.ecma-international.org/13.0/#sec-definefield
@(private="file")
field_emit :: proc "contextless" (u: ^Unit, n: ^Node) {
	if n.a == nil {
		discard(u, n.b)
		return
	}
	load(u, u.c.vm.names[.This])
	name := UNDEFINED
	is_private := n.a.kind == .Private_Name
	if is_private {
		name = n.a.value
		load(u, name)
	} else if .Computed in n.flags {
		load(u, n.value)
	} else {
		name, _ = key_static(u, n.a)
	}
	switch {
	case is_private && n.value != UNDEFINED: load(u, n.value) // a method
	case n.b != nil: expression(u, n.b, NAME_BELOW if .Computed in n.flags else key_name(u, name))
	case: emit(u, .Undefined)
	}
	switch {
	case is_private:
		how: bit_set[Method_Flag; u8]
		if .Getter in n.flags {
			how = {.Getter}
		} else if .Setter in n.flags {
			how = {.Setter}
		} else if n.value != UNDEFINED {
			how = {.Fixed}
		}
		emit(u, .Define_Private, int(transmute(u8)how))
	case .Computed in n.flags: emit(u, .Define_Index)
	case: emit_name(u, .Define_Field, name)
	}
	emit(u, .Pop)
}

@(private="file")
local_slot :: proc "contextless" (u: ^Unit, name: Value) -> i32 {
	l := local_find(u, name, u.locals, u.c.locals.count)
	return l.slot if l != nil else 0
}

// this key, and where they are looked for: what comes after this can change the prototype.
// https://262.ecma-international.org/11.0/#sec-makesuperpropertyreference
@(private="file")
super_place :: proc "contextless" (u: ^Unit, n: ^Node) -> (base: int) {
	load(u, u.c.vm.names[.This])
	if n.kind == .Super_Member {
		emit_value(u, n.value)
	} else {
		expression(u, n.b)
	}
	base = slot_new(u)
	emit(u, .Super_Base, base)
	return
}

// https://262.ecma-international.org/11.0/#sec-super-keyword-runtime-semantics-evaluation
@(private="file")
super_call :: proc "contextless" (u: ^Unit, n: ^Node) {
	around := u
	for around.parent != nil && (.Arrow in around.node.traits) {
		around = around.parent
	}
	p := u.c.p
	is_eval := .In_Derived in p.around && .Program in around.node.traits // in the text of one
	if .Derived not_in around.node.traits && !is_eval {
		fail(u, "'super' keyword unexpected here")
		return
	}
	emit(u, .Super_Class)
	call_emit(u, n.b, n.from, .Super_Call, .Super_Call_Spread)
	place := resolve(u, u.c.vm.names[.This])
	emit(u, .Set_This if place.found == .Local else .Set_This_Cell, place.index)
	if .Has_Initializer in (p.around if is_eval else {}) || .Has_Initializer in around.node.traits {
		initializer_emit(u)
	}
}

@(private="file")
name_delete :: proc "contextless" (u: ^Unit, name: Value) {
	if resolve(u, name).found == .Global {
		emit_name(u, .Delete_Global, name)
	} else {
		emit(u, .False)
	}
}

@(private="file")
unary_emit :: proc "contextless" (u: ^Unit, n: ^Node) {
	#partial switch n.token {
	case .Typeof:
		if n.a.kind == .Name {
			name_load(u, n.a.value, true)
		} else {
			expression(u, n.a)
		}
		emit(u, .Typeof)
		return
	case .Delete:
		target := n.a
		if target.kind == .Optional_Chain && (target.a.kind == .Member || target.a.kind == .Index) { // delete a?.b.c
			target = target.a
			short, end := -1, -1
			depth := u.depth
			#partial switch target.a.kind {
			case .Member, .Index, .Call: chain_emit(u, target.a, &short)
			case: expression(u, target.a)
			}
			if .Optional in target.flags {
				short_emit(u, 1, &short)
			}
			delete_emit(u, target)
			jump(u, .Jump, &end)
			land(u, short)
			u.depth = depth
			emit(u, .True)
			land(u, end)
			return
		}
		if target.kind == .Super_Member || target.kind == .Super_Index {
			// https://262.ecma-international.org/11.0/#sec-delete-operator-runtime-semantics-evaluation
			load(u, u.c.vm.names[.This])
			if target.kind == .Super_Index {
				discard(u, target.b)
			}
			emit(u, .Throw_Place)
			return
		}
		if target.kind == .Member || target.kind == .Index {
			expression(u, target.a)
			delete_emit(u, target)
			return
		}
		if target.kind == .Name { // only a property of the global object can go, or one of a `with`
			if !is_in_with(u, target.value) {
				name_delete(u, target.value)
				return
			}
			with_find(u, target.value)
			found, done := -1, -1
			jump(u, .Jump_If_Defined_Keep, &found)
			name_delete(u, target.value)
			jump(u, .Jump, &done)
			land(u, found)
			emit_name(u, .Delete_Property, target.value)
			land(u, done)
			return
		}
		expression(u, target)
		emit(u, .Pop)
		emit(u, .True)
		return
	case .Subtract:
		if n.a.kind == .Number && is_number(n.a.value) {
			emit_value(u, number_value(-as_number(n.a.value)))
			return
		}
	}
	expression(u, n.a)
	#partial switch n.token {
	case .Not:      emit(u, .Not)
	case .Bit_Not:  emit(u, .Bit_Not)
	case .Add:      emit(u, .To_Number)
	case .Subtract: emit(u, .Negate)
	case .Void:
		emit(u, .Pop)
		emit(u, .Undefined)
	}
}

@(private="file")
delete_emit :: proc "contextless" (u: ^Unit, target: ^Node) {
	if target.kind == .Member {
		emit_name(u, .Delete_Property, target.value)
	} else {
		expression(u, target.b)
		emit(u, .Delete_Index)
	}
}

// Reads a member for something that writes it afterwards. What says where it is stays below its value.
@(private="file")
place_load :: proc "contextless" (u: ^Unit, n: ^Node) -> (below, base: int) {
	#partial switch n.kind {
	case .Name:
		if is_in_with(u, n.value) {
			with_find(u, n.value)
			emit(u, .Dup)
			name_get(u, n.value, from = n.from)
			return 1, 0
		}
		load(u, n.value)
		return 0, 0
	case .Member:
		expression(u, n.a)
		emit(u, .Dup)
		emit_name(u, .Get_Property, n.value)
		return 1, 0
	case .Index:
		expression(u, n.a)
		expression(u, n.b)
		if n.b.kind != .Number && n.b.kind != .String && n.b.kind != .Private_Name {
			emit(u, .To_Key, 1)
		}
		emit(u, .Dup_2)
		emit_index(u, n, .Get_Index)
		return 2, 0
	case .Super_Member, .Super_Index:
		base = super_place(u, n)
		if n.kind == .Super_Index {
			emit(u, .To_Key)
		}
		emit(u, .Dup_2)
		emit(u, .Get_Super, base)
		return 2, base
	}
	fail(u, "Invalid left-hand side in assignment")
	return 0, 0
}

// Leaves the value there and takes away what says where it is. `base` is that of `super`.
@(private="file")
place_store :: proc "contextless" (u: ^Unit, n: ^Node, base: int) {
	#partial switch n.kind {
	case .Name:
		if is_in_with(u, n.value) {
			name_put(u, n.value)
		} else {
			store(u, n.value, false, false)
		}
	case .Member: emit_name(u, .Set_Property, n.value)
	case .Index:  emit_index(u, n, .Set_Index)
	case .Super_Member, .Super_Index: emit(u, .Set_Super, base)
	}
}

/*
f() = 1 throws when it runs, and f() was called by then: old pages have that in code that they never reach.
https://262.ecma-international.org/16.0/#sec-static-semantics-assignmenttargettype
*/
@(private="file")
call_place :: proc "contextless" (u: ^Unit, call: ^Node) {
	expression(u, call)
	line_set(u, call.from)
	emit(u, .Throw_Place, 1)
}

// https://262.ecma-international.org/11.0/#sec-update-expressions
@(private="file")
update_emit :: proc "contextless" (u: ^Unit, n: ^Node) {
	op := Op.Increment if n.token == .Plus_Plus else .Decrement
	slot := u.slot
	defer u.slot = slot
	if n.a.kind == .Call {
		call_place(u, n.a)
		return
	}
	below, base := place_load(u, n.a)
	if .Prefix in n.flags {
		emit(u, op)
		place_store(u, n.a, base)
		return
	}
	emit(u, .To_Number, 1) // 1: a BigInt stays one
	emit(u, .Insert, below)
	emit(u, op)
	place_store(u, n.a, base)
	emit(u, .Pop)
}

// https://262.ecma-international.org/11.0/#sec-assignment-operators
@(private="file")
assign_emit :: proc "contextless" (u: ^Unit, n: ^Node, pops: bool) {
	target := n.a
	name := target.value if target.kind == .Name else UNDEFINED
	given := name if .Parens not_in target.flags else UNDEFINED // to a function without a name
	slot := u.slot
	defer u.slot = slot
	if target.kind == .Call {
		call_place(u, target)
		if pops {
			emit(u, .Pop)
		}
		return
	}
	base := 0
	switch {
	case n.token == .Assign:
		#partial switch target.kind {
		case .Name:
			if !is_in_with(u, name) {
				expression(u, n.b, given)
				line_set(u, n.from)
				store(u, name, false, pops)
				return
			}
			with_find(u, name)
			expression(u, n.b, given)
		case .Member:
			expression(u, target.a)
			expression(u, n.b)
		case .Index:
			expression(u, target.a)
			expression(u, target.b)
			expression(u, n.b)
		case .Super_Member, .Super_Index:
			base = super_place(u, target)
			expression(u, n.b)
		case: // a pattern
			expression(u, n.b)
			if !pops {
				emit(u, .Dup)
			}
			pattern(u, target, false)
			return
		}
		line_set(u, n.from)
		place_store(u, target, base)
	case n.token >= .And_Assign:
		below: int
		below, base = place_load(u, target)
		end, done := -1, -1
		jump(u, .Jump_If_True_Keep if n.token == .Or_Assign else .Jump_If_False_Keep if n.token == .And_Assign else .Jump_If_Value_Keep, &end)
		expression(u, n.b, given)
		place_store(u, target, base)
		if below == 0 {
			land(u, end)
			break
		}
		jump(u, .Jump, &done)
		land(u, end)
		grow(u, below)
		emit_effect(u, .Nip, below, -below)
		land(u, done)
	case:
		_, base = place_load(u, target)
		expression(u, n.b)
		line_set(u, n.from)
		emit(u, Op(int(n.token) - int(Token.Add_Assign)))
		place_store(u, target, base)
	}
	if pops {
		emit(u, .Pop)
	}
}

// The code of a script, or nil. What is wrong is in the parser then.
@(private)
compile :: proc "contextless" (vm: ^VM, p: ^Parser, source: ^Source) -> ^Code {
	vm.compiling += 1
	defer vm.compiling -= 1
	temps := vm.temps_count
	c := Compiler{vm = vm, p = p, source = source}
	p.compiler = &c
	begun := p^
	program := parse_program(p)
	for parse_again(p, &begun) {
		program = parse_program(p)
	}
	code: ^Code
	if !p.failed {
		locals_cut(&c, 0)
		c.withs = p.withs if p.goal == .Eval else 0
		c.known = p.names
		code = function_compile(&c, nil, program, vm.names[.Empty])
	}
	compiler_free(&c)
	parser_free(p)
	vm.temps_count = temps
	return code
}