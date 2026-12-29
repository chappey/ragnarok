package wasm

/*
Checks a function and turns it into our own instructions, in one pass over its bytes.

The check is the algorithm of the specification, with its two stacks:
https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#validation-algorithm

A module describes a machine with a stack, where `local.get 1; local.get 2; i32.add; local.set 3` are four instructions.
Ours has slots instead: the locals first, and behind them one for each place on that stack. So the same is one
instruction, `I32_Add 3, 1, 2`. For that, an operand that is only a local or a constant is not put on the stack at first,
but remembered, and whatever takes it reads it from where it is. Before a branch goes somewhere, or another function
gets it, it does go to its place.
*/

// How many operands from the top may be such ones. Then it costs little to look through them, whatever the module does.
@(private)
WINDOW :: 16 // our choice

@(private)
Operand :: struct {
	type:  Value_Type,
	from:  enum u8 {
		Stack, // it is in its place
		Local,
		Constant,
	},
	local: u16,
	value: u64,
}

@(private)
Control :: struct {
	kind:            enum u8 {
		Block,
		Loop,
		If,
		Else,
		Function,
	},
	unreachable:     bool, // from here on, as the specification has it
	dead:            bool, // nothing in it can ever run, so it gives no instructions
	params, results: []Value_Type,
	height:          int, // operands below it
	start:           int, // of a loop
	patches:         int, // the last word with a branch to its end, each of which has the one before it. 0: none
	otherwise:       int, // the word with the branch of an `if` to its `else`
	sets:            int, // Translator.set_count where it begins
	stub:            int, // for Br_Table: where what goes there moves the operands first
}

@(private)
HELD_NONE :: -1

// The slots with the same bits as `held` and `held_float` there, or HELD_NONE
@(private)
Held :: struct {
	number, float: [2]int,
}

@(private)
Translator :: struct {
	m:             ^Module,
	r:             Reader,
	func:          ^Func,
	operands:      [^]Operand,
	controls:      [^]Control,
	locals:        [^]Value_Type,
	singles:       [^]Value_Type, // for a block that names no type but only one result, by how deep it is
	sets:          [^]u16, // locals that were NOT_SET, and are set until the end of a block
	set_count:     int,
	words:         [^]Word,
	count:         int, // of operands
	count_most:    int,
	control_count: int,
	local_count:   int,
	word_count:    int,
	word_most:     int,
	last:          int, // the last instruction, if its result can go elsewhere, or -1
	live:          bool, // what comes now can run
	full:          bool, // there were more words than room
	held:          Held, // what the registers of execute.odin have at this point
	held_before:   Held, // the same in front of the last instruction
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#valid-func
@(private)
function_translate :: proc "contextless" (t: ^Translator, f: ^Func) -> Error {
	t.func = f
	t.count, t.count_most, t.control_count, t.set_count, t.live = 0, 0, 0, 0, true
	label_put(t)
	t.local_count = copy(t.locals[:SLOTS_MOST], f.type.params)
	groups := read_count(&t.r) // a range would read it again each time
	total := u64(0)
	for _ in 0 ..< groups { // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-local
		count := read_u32(&t.r)
		type := read_value_type(t.m, &t.r) or_return
		if u32(type) & NOT_NULL != 0 {
			type = Value_Type(u32(type) | NOT_SET)
		}
		total += u64(count)
		if total <= u64(SLOTS_MOST - len(f.type.params)) {
			for &local in t.locals[t.local_count:][:count] {
				local = type
			}
			t.local_count += int(count)
		}
	}
	if t.r.failed || total > u64(max(u32)) {
		return .Malformed
	}
	if total > u64(SLOTS_MOST - len(f.type.params)) {
		return .Too_Large
	}
	f.zeroes = u32(t.local_count - len(f.type.params))
	control_push(t, .Function, {results = f.type.results}) or_return
	for t.control_count > 0 {
		error := instruction_translate(t)
		if t.r.failed { // then what it says of a number that could not be read means nothing
			return .Malformed
		}
		if error != .None {
			return error
		}
	}
	f.slots = u32(max(t.local_count + t.count_most, len(f.type.results), 1))
	return .None
}

// -- Putting instructions together --

@(private)
word_put :: proc "contextless" (t: ^Translator, w: Word) {
	if !t.live {
		return
	}
	if t.word_count >= t.word_most {
		t.full = true
		return
	}
	t.words[t.word_count] = w
	t.word_count += 1
}

@(private)
emit_number :: proc "contextless" (t: ^Translator, op: int, a := 0, b := 0, c := 0) {
	t.last = -1
	held := t.held
	t.held_before = held
	op := op
	first, second, result := op_classes(op)
	if slot := a if op_is_store(op) else c; second != .None && slot_is_held(&held, slot, second) {
		op |= SECOND
	} else if first != .None && slot_is_held(&held, b, first) {
		op |= FIRST
	}
	word_put(t, {value = u64(u16(op)) | u64(u16(a)) << 16 | u64(u16(b)) << 32 | u64(u16(c)) << 48})
	if result == .None {
		return
	}
	slot_change(t, a)
	if result != .Unknown {
		into := &t.held.float if result == .Float else &t.held.number
		is_copy := op &~ HOLDS == int(Op.Copy) || op &~ HOLDS == int(Op.Copy_Float)
		into^ = {a, b if is_copy && a != b else HELD_NONE}
	}
}

// Where a branch from elsewhere can arrive: nothing is known of the registers there, and what comes before stays as it is.
@(private)
label_put :: proc "contextless" (t: ^Translator) {
	t.last, t.held = -1, {HELD_NONE, HELD_NONE}
}

@(private)
slot_is_held :: proc "contextless" (held: ^Held, slot: int, class: Class) -> bool {
	at := held.float if class == .Float else held.number
	return at[0] == slot || at[1] == slot
}

// Something else is in a slot now.
@(private)
slot_change :: proc "contextless" (t: ^Translator, slot: int) {
	for &at in t.held.number {
		at = at if at != slot else HELD_NONE
	}
	for &at in t.held.float {
		at = at if at != slot else HELD_NONE
	}
}

@(private)
Class :: enum u8 {
	None,
	Unknown, // of a result that no register has
	Number,
	Float,
}

@(private)
class_of :: proc "contextless" (type: Value_Type) -> Class {
	return .Float if type == .F32 || type == .F64 else .Number
}

@(private)
op_is_store :: proc "contextless" (op: int) -> bool {
	return op & 0xFF >= int(Code.I32_Store) && op & 0xFF <= int(Code.I64_Store32)
}

/*
Which operands an instruction can take from a register, and whether it writes the slot `a`. This has to say the same as
handlers_fill, and as what each handler gives to the next one.
*/
@(private)
op_classes :: proc "contextless" (op: int) -> (first, second, result: Class) {
	form, code := op & FORMS, Code(op & 0xFF)
	if op < int(Code.I32_Load) || form == 0 && op >= int(Op.Sat_I32_F32_S) {
		#partial switch Op(op) {
		case .Copy:                                return .Number, .None, .Number
		case .Copy_Float:                          return .Float, .None, .Float
		case .Const, .Const_Signed, .Const_Long:   return .None, .None, .Number
		case .Br_If, .Br_If_Not, .Return_One:      return .Number, .None, .None
		case .Return_One_Float:                    return .Float, .None, .None
		case .Global_Set, .Global_Set_Import:      return .Number, .None, .None
		case .Select:                              return .Number, .None, .Number
		case .Global_Get, .Global_Get_Import:      return .None, .None, .Number
		case .Sat_I32_F32_S ..= .Sat_I64_F64_U:    return .None, .None, .Number
		case .Ref_Func, .Memory_Size, .Memory_Grow, .Table_Get, .Table_Size, .Table_Grow: return .None, .None, .Unknown
		}
		return
	}
	if code <= .I64_Store32 {
		at := Class.Number if form != FIXED else .None
		class := memory_shapes[code - .I32_Load].type
		if op_is_store(op) {
			return at, class_of(class), .None
		}
		return at, .None, class_of(class)
	}
	from, two, to := number_types(code)
	first, result = class_of(from), class_of(to) if form < BRANCH else .None
	second = first if two && (form == 0 || form == BRANCH || form == BRANCH_NOT) else .None
	return
}

@(private)
emit :: proc "contextless" (t: ^Translator, op: Op, a := 0, b := 0, c := 0) {
	emit_number(t, int(op), a, b, c)
}

@(private)
emit_value :: proc "contextless" (t: ^Translator, value: u64) {
	word_put(t, {value = value})
}

// The same for one that gives an operand, in `a`, which is put on the stack. With `long`, the word `value` follows.
@(private)
emit_result :: proc "contextless" (t: ^Translator, op: int, type: Value_Type, b := 0, c := 0, long := false, value := u64(0)) -> Error {
	at := t.word_count
	emit_number(t, op, t.local_count + t.count, b, c)
	if long {
		emit_value(t, value)
	}
	t.last = at if t.live && !t.full else -1
	return operand_push(t, {type = type})
}

@(private)
emit_copy :: proc "contextless" (t: ^Translator, to, from: int, type: Value_Type) {
	emit(t, .Copy_Float if class_of(type) == .Float else .Copy, to, from)
}

// Puts a constant in a slot.
@(private)
emit_constant :: proc "contextless" (t: ^Translator, slot: int, value: u64) {
	low := u32(value)
	switch value {
	case u64(low):      emit(t, .Const, slot, int(low & 0xFFFF), int(low >> 16))
	case u64(i32(low)): emit(t, .Const_Signed, slot, int(low & 0xFFFF), int(low >> 16))
	case:
		emit(t, .Const_Long, slot)
		emit_value(t, value)
	}
}

// -- Operands --

@(private)
operand_push :: proc "contextless" (t: ^Translator, o: Operand) -> Error {
	if t.local_count + t.count >= SLOTS_MOST {
		return .Too_Large
	}
	t.operands[t.count] = o
	t.count += 1
	t.count_most = max(t.count_most, t.count)
	if t.count > WINDOW {
		operand_settle(t, t.count - 1 - WINDOW)
	}
	return .None
}

// Puts an operand in its own place.
@(private)
operand_settle :: proc "contextless" (t: ^Translator, index: int) {
	o := &t.operands[index]
	switch o.from {
	case .Stack:
	case .Local:    emit_copy(t, t.local_count + index, int(o.local), o.type)
	case .Constant: emit_constant(t, t.local_count + index, o.value)
	}
	o.from = .Stack
}

@(private)
operands_settle :: proc "contextless" (t: ^Translator, count: int) {
	for i in max(t.count - count, t.count - WINDOW, 0) ..< t.count {
		operand_settle(t, i)
	}
}

@(private)
type_fits :: proc "contextless" (have, want: Value_Type) -> bool {
	return have == want || have == .Unknown || want == .Unknown || type_matches(have, want)
}

@(private)
operand_pop :: proc "contextless" (t: ^Translator, want := Value_Type.Unknown) -> (o: Operand, error: Error) {
	control := &t.controls[t.control_count - 1]
	if t.count == control.height {
		return {type = want}, .None if control.unreachable else .Type_Mismatch
	}
	t.count -= 1
	o = t.operands[t.count]
	return o, .None if type_fits(o.type, want) else .Type_Mismatch
}

// The slot of the operand that operand_pop has just returned.
@(private)
operand_slot :: proc "contextless" (t: ^Translator, o: Operand) -> int {
	if o.from == .Local {
		return int(o.local)
	}
	if o.from == .Constant {
		emit_constant(t, t.local_count + t.count, o.value)
	}
	return t.local_count + t.count
}

@(private)
slot_pop :: proc "contextless" (t: ^Translator, want: Value_Type) -> (slot: int, error: Error) {
	return operand_slot(t, operand_pop(t, want) or_return), .None
}

// Three i32, as the bulk instructions take them.
@(private)
slots_pop :: proc "contextless" (t: ^Translator, first, second, third: Value_Type) -> (slots: [3]int, error: Error) {
	slots.z = slot_pop(t, third) or_return
	slots.y = slot_pop(t, second) or_return
	slots.x = slot_pop(t, first) or_return
	return
}

@(private)
types_pop :: proc "contextless" (t: ^Translator, types: []Value_Type) -> Error {
	#reverse for type in types {
		operand_pop(t, type) or_return
	}
	return .None
}

@(private)
types_push :: proc "contextless" (t: ^Translator, types: []Value_Type) -> Error {
	for type in types {
		operand_push(t, {type = type}) or_return
	}
	return .None
}

// What a function gives. If that is one result, it is held as well: see return_from and func_enter.
@(private)
results_push :: proc "contextless" (t: ^Translator, types: []Value_Type) -> Error {
	label_put(t)
	if len(types) == 1 {
		into := &t.held.float if class_of(types[0]) == .Float else &t.held.number
		into[0] = t.local_count + t.count
	}
	return types_push(t, types)
}

// -- Blocks --

@(private)
control_push :: proc "contextless" (t: ^Translator, kind: type_of(Control{}.kind), type: Func_Type) -> Error {
	if t.control_count == CONTROLS_MOST {
		return .Too_Large
	}
	t.controls[t.control_count] = {kind = kind, dead = !t.live, params = type.params, results = type.results, height = t.count, start = t.word_count, sets = t.set_count}
	t.control_count += 1
	return types_push(t, type.params)
}

// Goes through the types at the end of a block, and leaves only what was below it.
@(private)
control_check :: proc "contextless" (t: ^Translator) -> Error {
	control := &t.controls[t.control_count - 1]
	operands_settle(t, len(control.results))
	types_pop(t, control.results) or_return
	return .None if t.count == control.height else .Type_Mismatch
}

// What was set for the first time in a block may not be behind it, or in the `else`.
// https://webassembly.github.io/spec/core/appendix/algorithm.html
@(private)
sets_end :: proc "contextless" (t: ^Translator, control: ^Control) {
	for t.set_count > control.sets {
		t.set_count -= 1
		local := &t.locals[t.sets[t.set_count]]
		local^ = Value_Type(u32(local^) | NOT_SET)
	}
}

@(private)
control_dies :: proc "contextless" (t: ^Translator) {
	control := &t.controls[t.control_count - 1]
	t.count, control.unreachable, t.live = control.height, true, false
	label_put(t)
}

// What a branch to a block brings along: to the start of a loop its parameters, and to the end of others their results.
@(private)
control_types :: proc "contextless" (control: ^Control) -> []Value_Type {
	return control.params if control.kind == .Loop else control.results
}

@(private)
control_at :: proc "contextless" (t: ^Translator, depth: u32) -> (control: ^Control, error: Error) {
	if int(depth) >= t.control_count {
		return nil, .Bad_Index
	}
	return &t.controls[t.control_count - 1 - int(depth)], .None
}

// The word that says where a branch goes. If that is further on, it is filled in at the end of the block.
@(private)
target_put :: proc "contextless" (t: ^Translator, control: ^Control) {
	at := t.word_count
	if control.kind == .Loop {
		emit_value(t, u64(control.start - at))
		return
	}
	emit_value(t, u64(control.patches))
	if t.live && !t.full {
		control.patches = at
	}
}

@(private)
patches_end :: proc "contextless" (t: ^Translator, control: ^Control) {
	t.last = -1
	if control.patches != 0 || !t.live {
		label_put(t)
	}
	for at := control.patches; at != 0; {
		next := int(t.words[at].value)
		t.words[at].offset = t.word_count - at
		at = next
	}
	control.patches = 0
}

// The same for one word.
@(private)
patch :: proc "contextless" (t: ^Translator, at: int) {
	label_put(t)
	if at != 0 && !t.full {
		t.words[at].offset = t.word_count - at
	}
}

// Whether a branch only has to go there: what it brings is where the block wants it. Else there is something to do first.
@(private)
is_direct :: proc "contextless" (t: ^Translator, control: ^Control) -> bool {
	count := len(control_types(control))
	return control.kind != .Function && (count == 0 || t.count - count == control.height)
}

// Goes to a block with the operands on top, which stay there for whatever comes behind. More than one of them, or all
// if is_direct, are in their places already.
@(private)
branch_put :: proc "contextless" (t: ^Translator, control: ^Control) {
	count := len(control_types(control))
	from, to := t.local_count + t.count - count, t.local_count + control.height
	top := t.operands[max(t.count - 1, 0)]
	slot := int(top.local) if top.from == .Local else from
	if control.kind == .Function {
		switch count {
		case 0: emit(t, .Return)
		case 1:
			if top.from == .Constant {
				emit_constant(t, from, top.value)
			}
			emit(t, .Return_One_Float if class_of(control.results[0]) == .Float else .Return_One, 0, slot)
		case: emit(t, .Return_Many, 0, from, count)
		}
		return
	}
	if !is_direct(t, control) {
		switch {
		case count > 1:            emit(t, .Move, to, from, count)
		case top.from == .Constant: emit_constant(t, to, top.value)
		case:                       emit_copy(t, to, slot, top.type)
		}
	}
	emit(t, .Br)
	target_put(t, control)
}

// What br, br_if and br_table have in common: the operands that the block wants are on top, and stay there.
@(private)
branch_check :: proc "contextless" (t: ^Translator, control: ^Control) -> Error {
	types := control_types(control)
	if t.live && (len(types) > 1 || is_direct(t, control)) {
		operands_settle(t, len(types))
	}
	have := t.controls[t.control_count - 1]
	#reverse for type, i in types {
		at := t.count - len(types) + i
		if at < have.height {
			if !have.unreachable {
				return .Type_Mismatch
			}
			break
		}
		if !type_fits(t.operands[at].type, type) {
			return .Type_Mismatch
		}
	}
	return .None
}

// What a br_if or an `if` looks at. If a comparison has just been made for it alone, the branch does that itself.
@(private)
Condition :: struct {
	op, not: int,
	b, c:    int,
	long:    bool, // `value` is in the word behind it
	value:   u64,
}

@(private)
condition_pop :: proc "contextless" (t: ^Translator) -> (condition: Condition, error: Error) {
	o := operand_pop(t, .I32) or_return
	if o.from == .Stack && t.last >= 0 && int(t.words[t.last].a) == t.local_count + t.count {
		w := t.words[t.last]
		code, form := Code(w.op & 0xFF), int(w.op) & FORMS
		if form <= LONG && code >= .I32_Eq && code <= .F64_Ge && code != .I64_Eqz {
			value := t.words[t.last + 1].value if form == LONG else 0
			t.word_count, t.last, t.held = t.last, -1, t.held_before
			op := int(code) + form + BRANCH
			not := form + BRANCH + int(code_opposite(code)) if code < .F32_Eq else (BRANCH_NOT if form == 0 else BRANCH_LONG_NOT) + int(code)
			return {op, not, int(w.b), int(w.c), form == LONG, value}, .None
		}
	}
	return {int(Op.Br_If), int(Op.Br_If_Not), operand_slot(t, o), 0, false, 0}, .None
}

@(private)
condition_put :: proc "contextless" (t: ^Translator, condition: Condition, op: int) {
	emit_number(t, op, 0, condition.b, condition.c)
	if condition.long {
		emit_value(t, condition.value)
	}
}

// The comparison of integers that is true when this one is not
@(private)
code_opposite :: proc "contextless" (code: Code) -> Code {
	#partial switch code {
	case .I32_Eq: return .I32_Ne
	case .I32_Ne: return .I32_Eq
	case .I64_Eq: return .I64_Ne
	case .I64_Ne: return .I64_Eq
	case .I32_Lt_S ..= .I32_Ge_U: return Code(u8(code) ~ 6) // lt and ge, gt and le differ by these two bits
	case .I64_Lt_S ..= .I64_Ge_U: return Code((u8(code) - 11) ~ 6 + 11)
	}
	return code
}
#assert(u8(Code.I32_Lt_S) ~ 6 == u8(Code.I32_Ge_S) && u8(Code.I32_Gt_U) ~ 6 == u8(Code.I32_Le_U) && u8(Code.I64_Lt_S) - 11 == u8(Code.I32_Lt_S))

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-blocktype
@(private)
read_block_type :: proc "contextless" (t: ^Translator) -> (type: Func_Type, error: Error) {
	r := &t.r
	if r.at >= len(r.bytes) {
		return {}, .Malformed
	}
	switch byte := r.bytes[r.at]; byte {
	case 0x40: r.at += 1
	case 0x41 ..= 0x7F:
		single := t.singles[t.control_count:][:1]
		single[0] = read_value_type(t.m, r) or_return
		type.results = single
	case:
		index := read_signed(r, 33)
		if index < 0 || int(index) >= len(t.m.types) {
			return {}, .Malformed if r.failed else .Bad_Index
		}
		type = t.m.types[index]
	}
	return
}

// -- One instruction --

@(private)
instruction_translate :: proc "contextless" (t: ^Translator) -> Error {
	r, m := &t.r, t.m
	code := Code(read_byte(r))
	if r.failed {
		return .Malformed
	}
	#partial switch code {
	case .Unreachable: // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#valid-instr-control
		emit(t, .Unreachable)
		control_dies(t)
	case .Nop:
	case .Block, .Loop:
		type := read_block_type(t) or_return
		operands_settle(t, WINDOW)
		types_pop(t, type.params) or_return
		if code == .Loop {
			label_put(t)
		}
		return control_push(t, .Block if code == .Block else .Loop, type)
	case .If:
		type := read_block_type(t) or_return
		condition := condition_pop(t) or_return
		operands_settle(t, WINDOW) // which changes nothing that the condition looks at: those are above, or locals
		types_pop(t, type.params) or_return
		condition_put(t, condition, condition.not)
		at := t.word_count
		emit_value(t, 0)
		live := t.live
		control_push(t, .If, type) or_return
		t.controls[t.control_count - 1].otherwise = at if live else 0
	case .Else:
		control := &t.controls[t.control_count - 1]
		if control.kind != .If {
			return .Malformed
		}
		control_check(t) or_return
		sets_end(t, control)
		emit(t, .Br)
		target_put(t, control)
		patch(t, control.otherwise)
		control.kind, control.otherwise, control.unreachable, t.live = .Else, 0, false, !control.dead
		return types_push(t, control.params)
	case .End:
		control := t.controls[t.control_count - 1]
		control_check(t) or_return
		sets_end(t, &control)
		if control.kind == .If { // without an `else`, the parameters are the results
			if len(control.params) != len(control.results) {
				return .Type_Mismatch
			}
			for type, i in control.params {
				if !type_matches(type, control.results[i]) {
					return .Type_Mismatch
				}
			}
			patch(t, control.otherwise)
		}
		if control.kind == .Function {
			types_push(t, control.results) or_return
			branch_put(t, &control)
			t.control_count -= 1
			return .None
		}
		patches_end(t, &control)
		t.control_count -= 1
		t.live = !control.dead
		return types_push(t, control.results)
	case .Br:
		control := control_at(t, read_u32(r)) or_return
		branch_check(t, control) or_return
		branch_put(t, control)
		control_dies(t)
	case .Br_If:
		control := control_at(t, read_u32(r)) or_return
		condition := condition_pop(t) or_return
		branch_check(t, control) or_return
		if is_direct(t, control) {
			condition_put(t, condition, condition.op)
			target_put(t, control)
		} else {
			condition_put(t, condition, condition.not)
			at := t.word_count
			emit_value(t, 0)
			branch_put(t, control)
			patch(t, at if t.live else 0)
		}
		// What stays has the types that the block wants, also where nothing was known of it.
		types := control_types(control)
		if t.controls[t.control_count - 1].unreachable {
			types_pop(t, types) or_return
			return types_push(t, types)
		}
		for type, i in types {
			t.operands[t.count - len(types) + i].type = type
		}
	case .Br_Table: return br_table_translate(t)
	case .Return:
		control := &t.controls[0]
		branch_check(t, control) or_return
		branch_put(t, control)
		control_dies(t)
	case .Call:
		index := read_u32(r)
		if int(index) >= len(m.funcs) {
			return .Bad_Index
		}
		own := int(index) - m.imported[.Func]
		type := func_type(m, int(index))
		operands_settle(t, len(type.params))
		types_pop(t, type.params) or_return
		emit(t, .Call if own >= 0 else .Call_Import, 0, t.local_count + t.count)
		word_put(t, {func = &m.own_funcs[own]} if own >= 0 else {value = u64(index)})
		return results_push(t, type.results)
	case .Call_Indirect:
		index := read_type_index(m, r) or_return
		table := read_u32(r)
		if int(table) >= len(m.table_types) {
			return .Bad_Index
		}
		if type_class(m.table_types[table].value_type) != .Func_Ref {
			return .Type_Mismatch
		}
		place := slot_pop(t, .I32) or_return
		type := m.types[index]
		operands_settle(t, len(type.params))
		types_pop(t, type.params) or_return
		emit(t, .Call_Indirect, 0, t.local_count + t.count, place)
		emit_value(t, u64(index))
		emit_value(t, u64(table))
		return results_push(t, type.results)
	case .Drop: // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#valid-instr-parametric
		operand_pop(t) or_return
	case .Select, .Select_Typed:
		type := Value_Type.Unknown
		if code == .Select_Typed {
			if read_u32(r) != 1 {
				return .Invalid if !r.failed else .Malformed
			}
			type = read_value_type(m, r) or_return
		}
		condition := slot_pop(t, .I32) or_return
		second := operand_pop(t, type) or_return
		second_slot := operand_slot(t, second)
		first := operand_pop(t, type) or_return
		first_slot := operand_slot(t, first)
		if code == .Select {
			if is_reference(first.type) || is_reference(second.type) || !type_fits(first.type, second.type) {
				return .Type_Mismatch
			}
			type = first.type if first.type != .Unknown else second.type
		}
		return emit_result(t, int(Op.Select), type, condition, first_slot, long = true, value = u64(second_slot))
	case .Local_Get: // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#valid-instr-variable
		index := read_u32(r)
		if int(index) >= t.local_count {
			return .Bad_Index
		}
		if u32(t.locals[index]) & NOT_SET != 0 {
			return .Invalid
		}
		return operand_push(t, {type = t.locals[index], from = .Local, local = u16(index)})
	case .Local_Set, .Local_Tee:
		index := int(read_u32(r))
		if index >= t.local_count {
			return .Bad_Index
		}
		return local_set(t, index, code == .Local_Tee)
	case .Global_Get, .Global_Set:
		index := read_u32(r)
		if int(index) >= len(m.global_types) {
			return .Bad_Index
		}
		g := m.global_types[index]
		own := int(index) - m.imported[.Global]
		more := u64(uintptr(&m.own_globals[own])) if own >= 0 else u64(index)
		if code == .Global_Set {
			if !g.mutable {
				return .Invalid
			}
			slot := slot_pop(t, g.type) or_return
			emit(t, .Global_Set if own >= 0 else .Global_Set_Import, 0, slot)
			emit_value(t, more)
			return .None
		}
		return emit_result(t, int(Op.Global_Get if own >= 0 else Op.Global_Get_Import), g.type, long = true, value = more)
	case .Table_Get, .Table_Set: // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#valid-instr-table
		table := read_u32(r)
		if int(table) >= len(m.table_types) {
			return .Bad_Index
		}
		type := m.table_types[table].value_type
		if code == .Table_Get {
			at := slot_pop(t, .I32) or_return
			return emit_result(t, int(Op.Table_Get), type, at, long = true, value = u64(table))
		}
		value := slot_pop(t, type) or_return
		at := slot_pop(t, .I32) or_return
		emit(t, .Table_Set, 0, at, value)
		emit_value(t, u64(table))
	case .I32_Load ..= .I64_Store32: return memory_translate(t, code)
	case .Memory_Size, .Memory_Grow: // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#valid-instr-memory
		if read_byte(r) != 0 {
			return .Malformed
		}
		if !m.has_memory {
			return .Bad_Index
		}
		if code == .Memory_Size {
			return emit_result(t, int(Op.Memory_Size), .I32)
		}
		by := slot_pop(t, .I32) or_return
		return emit_result(t, int(Op.Memory_Grow), .I32, by)
	case .I32_Const: return operand_push(t, {type = .I32, from = .Constant, value = u64(u32(read_signed(r, 32)))})
	case .I64_Const: return operand_push(t, {type = .I64, from = .Constant, value = u64(read_signed(r, 64))})
	case .F32_Const: return operand_push(t, {type = .F32, from = .Constant, value = read_float(r, u32)})
	case .F64_Const: return operand_push(t, {type = .F64, from = .Constant, value = read_float(r, u64)})
	case .I32_Eqz ..= .I64_Extend32_S: return number_translate(t, code)
	case .Ref_Null: // https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#valid-instr-ref
		type := read_heap_type(m, r, true) or_return
		return operand_push(t, {type = type, from = .Constant})
	case .Ref_Is_Null:
		o := operand_pop(t) or_return
		if o.type != .Unknown && !is_reference(o.type) {
			return .Type_Mismatch
		}
		return emit_result(t, SHORT + int(Code.I64_Eq), .I32, operand_slot(t, o), 0)
	case .Ref_Func:
		index := read_u32(r)
		if int(index) >= len(m.funcs) || m.declared[index / 64] & (1 << (index % 64)) == 0 {
			return .Bad_Index
		}
		return emit_result(t, int(Op.Ref_Func), func_reference(m, int(index)), long = true, value = u64(index))
	case .More: return more_translate(t)
	case .Vector: return .Unsupported
	case: return .Malformed
	}
	return .None
}

@(private)
local_set :: proc "contextless" (t: ^Translator, index: int, keep: bool) -> Error {
	type := Value_Type(u32(t.locals[index]) &~ NOT_SET)
	o := operand_pop(t, type) or_return
	if t.locals[index] != type {
		t.locals[index] = type
		t.sets[t.set_count] = u16(index)
		t.set_count += 1
	}
	// Those further down that still mean what the local had until now
	used := false
	for other in t.operands[max(t.count - WINDOW, 0):t.count] {
		used |= other.from == .Local && int(other.local) == index
	}
	is_last := o.from == .Stack && t.last >= 0 && int(t.words[t.last].a) == t.local_count + t.count
	if used {
		// The last instruction can wait until those are where they belong, as it has nothing to do with their places.
		first, second: Word
		count := t.word_count - t.last
		if is_last {
			first = t.words[t.last]
			if count == 2 {
				second = t.words[t.last + 1]
			}
			t.word_count, t.held = t.last, t.held_before
		}
		for i in max(t.count - WINDOW, 0) ..< t.count {
			if other := &t.operands[i]; other.from == .Local && int(other.local) == index {
				operand_settle(t, i)
			}
		}
		if is_last {
			at := t.word_count
			emit_number(t, int(first.op) &~ HOLDS, int(first.a), int(first.b), int(first.c))
			if count == 2 {
				word_put(t, second)
			}
			t.last = at if t.live && !t.full else -1
			is_last = t.last >= 0
		}
	}
	if is_last {
		result_move(t, t.local_count + t.count, index)
		t.last = -1
		return operand_push(t, {type = type, from = .Local, local = u16(index)}) if keep else .None
	}
	switch {
	case o.from == .Constant:                       emit_constant(t, index, o.value)
	case o.from == .Local && int(o.local) == index:
	case:                                           emit_copy(t, index, operand_slot(t, o), type)
	}
	if !keep {
		return .None
	}
	o.type = type
	return operand_push(t, o)
}

// Has the last instruction put its result somewhere else.
@(private)
result_move :: proc "contextless" (t: ^Translator, from, to: int) {
	t.words[t.last].a = u16(to)
	is_number, is_float := t.held.number[0] == from, t.held.float[0] == from
	slot_change(t, from)
	slot_change(t, to)
	if is_number {
		t.held.number[0] = to
	}
	if is_float {
		t.held.float[0] = to
	}
}

@(private)
br_table_translate :: proc "contextless" (t: ^Translator) -> Error {
	r := &t.r
	count := read_count(r)
	index := slot_pop(t, .I32) or_return
	// All of them take the same number of operands, which the last one tells. So look at that one first.
	start := r.at
	for _ in 0 ..< count {
		read_u32(r)
	}
	usual := control_at(t, read_u32(r)) or_return
	if r.failed {
		return .Malformed
	}
	end := r.at
	arity := len(control_types(usual))
	operands_settle(t, arity)
	r.at = start
	emit(t, .Br_Table, 0, index)
	emit_value(t, u64(count))
	first := t.word_count
	for _ in 0 ..= count {
		depth := read_u32(r)
		control := control_at(t, depth) or_return
		if len(control_types(control)) != arity {
			return .Type_Mismatch
		}
		branch_check(t, control) or_return
		if is_direct(t, control) {
			target_put(t, control)
		} else {
			emit_value(t, u64(depth)) // until there is a stub for it
		}
	}
	if t.live && !t.full {
		r.at = start
		for i in 0 ..= count {
			control := control_at(t, read_u32(r)) or_return
			if is_direct(t, control) {
				continue
			}
			if control.stub < first {
				control.stub = t.word_count
				label_put(t)
				branch_put(t, control)
			}
			t.words[first + i].offset = control.stub - (first + i)
		}
	}
	r.at = end
	control_dies(t)
	return .None
}

@(private)
Shape :: struct {
	type: Value_Type,
	log2: u8, // of the bytes
}

// Of the loads and stores, in the order of their numbers
@(private, rodata)
memory_shapes := [?]Shape {
	{.I32, 2}, {.I64, 3}, {.F32, 2}, {.F64, 3}, {.I32, 0}, {.I32, 0}, {.I32, 1}, {.I32, 1}, {.I64, 0}, {.I64, 0}, {.I64, 1}, {.I64, 1}, {.I64, 2}, {.I64, 2},
	{.I32, 2}, {.I64, 3}, {.F32, 2}, {.F64, 3}, {.I32, 0}, {.I32, 1}, {.I64, 0}, {.I64, 1}, {.I64, 2},
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-memarg
@(private)
memory_translate :: proc "contextless" (t: ^Translator, code: Code) -> Error {
	shape := memory_shapes[code - .I32_Load]
	align, offset := read_u32(&t.r), read_u32(&t.r)
	if align >= 32 || t.r.failed {
		return .Malformed
	}
	if !t.m.has_memory {
		return .Bad_Index
	}
	if align > u32(shape.log2) {
		return .Invalid
	}
	value: int
	is_store := code >= .I32_Store
	if is_store {
		value = slot_pop(t, shape.type) or_return
	}
	address := operand_pop(t, .I32) or_return
	form, slot, more := 0, 0, u64(offset)
	if address.from == .Constant {
		form, more = FIXED, more + address.value
	} else {
		slot = operand_slot(t, address)
		form = 0 if offset <= 0xFFFF else FAR
	}
	short := int(offset) if form == 0 else 0
	if !is_store {
		return emit_result(t, form + int(code), shape.type, slot, short, long = form != 0, value = more)
	}
	emit_number(t, form + int(code), value, slot, short)
	if form != 0 {
		emit_value(t, more)
	}
	return .None
}

// What an instruction for numbers takes and gives, all of them in the order of their numbers.
// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#valid-instr-numeric
@(private)
number_types :: proc "contextless" (code: Code) -> (from: Value_Type, two: bool, to: Value_Type) {
	#partial switch code {
	case .I32_Eqz:                return .I32, false, .I32
	case .I32_Eq ..= .I32_Ge_U:   return .I32, true, .I32
	case .I64_Eqz:                return .I64, false, .I32
	case .I64_Eq ..= .I64_Ge_U:   return .I64, true, .I32
	case .F32_Eq ..= .F32_Ge:     return .F32, true, .I32
	case .F64_Eq ..= .F64_Ge:     return .F64, true, .I32
	case .I32_Clz ..= .I32_Popcnt: return .I32, false, .I32
	case .I32_Add ..= .I32_Rotr:  return .I32, true, .I32
	case .I64_Clz ..= .I64_Popcnt: return .I64, false, .I64
	case .I64_Add ..= .I64_Rotr:  return .I64, true, .I64
	case .F32_Abs ..= .F32_Sqrt:  return .F32, false, .F32
	case .F32_Add ..= .F32_Copysign: return .F32, true, .F32
	case .F64_Abs ..= .F64_Sqrt:  return .F64, false, .F64
	case .F64_Add ..= .F64_Copysign: return .F64, true, .F64
	case .I32_Wrap_I64:           return .I64, false, .I32
	case .I32_Trunc_F32_S, .I32_Trunc_F32_U, .I32_Reinterpret_F32: return .F32, false, .I32
	case .I32_Trunc_F64_S, .I32_Trunc_F64_U: return .F64, false, .I32
	case .I64_Extend_I32_S, .I64_Extend_I32_U: return .I32, false, .I64
	case .I64_Trunc_F32_S, .I64_Trunc_F32_U: return .F32, false, .I64
	case .I64_Trunc_F64_S, .I64_Trunc_F64_U, .I64_Reinterpret_F64: return .F64, false, .I64
	case .F32_Convert_I32_S, .F32_Convert_I32_U, .F32_Reinterpret_I32: return .I32, false, .F32
	case .F32_Convert_I64_S, .F32_Convert_I64_U: return .I64, false, .F32
	case .F32_Demote_F64:         return .F64, false, .F32
	case .F64_Convert_I32_S, .F64_Convert_I32_U: return .I32, false, .F64
	case .F64_Convert_I64_S, .F64_Convert_I64_U, .F64_Reinterpret_I64: return .I64, false, .F64
	case .F64_Promote_F32:        return .F32, false, .F64
	case .I32_Extend8_S, .I32_Extend16_S: return .I32, false, .I32
	case .I64_Extend8_S ..= .I64_Extend32_S: return .I64, false, .I64
	}
	return
}

// Whether both operands can change places
@(private)
is_commutative :: proc "contextless" (code: Code) -> bool {
	#partial switch code {
	case .I32_Eq, .I32_Ne, .I32_Add, .I32_Mul, .I32_And, .I32_Or, .I32_Xor, .I64_Eq, .I64_Ne, .I64_Add, .I64_Mul, .I64_And, .I64_Or, .I64_Xor: return true
	}
	return false
}

@(private)
number_translate :: proc "contextless" (t: ^Translator, code: Code) -> Error {
	from, two, to := number_types(code)
	if !two {
		o := operand_pop(t, from) or_return
		#partial switch code {
		case .I32_Eqz, .I64_Eqz: // the same as a comparison with 0, and after another one, the opposite of that
			if o.from == .Stack && t.last >= 0 && int(t.words[t.last].a) == t.local_count + t.count && code == .I32_Eqz {
				w := &t.words[t.last]
				if have := Code(w.op & 0xFF); int(w.op) & FORMS < BRANCH && have >= .I32_Eq && have <= .I64_Ge_U && have != .I64_Eqz {
					w.op = w.op &~ 0xFF | u16(code_opposite(have))
					return operand_push(t, {type = .I32}) // which it was before, so `last` stays
				}
			}
			return emit_result(t, SHORT + int(Code.I32_Eq if code == .I32_Eqz else Code.I64_Eq), .I32, operand_slot(t, o), 0)
		case .I32_Reinterpret_F32, .I64_Reinterpret_F64, .F32_Reinterpret_I32, .F64_Reinterpret_I64: // the bits stay
			o.type = to
			return operand_push(t, o)
		}
		return emit_result(t, int(code), to, operand_slot(t, o))
	}
	second := operand_pop(t, from) or_return
	above := t.count
	first := operand_pop(t, from) or_return
	if first.from == .Constant && second.from != .Constant && is_commutative(code) {
		slot := int(second.local) if second.from == .Local else t.local_count + above
		return binary_put(t, code, to, slot, first.value)
	}
	if second.from == .Constant {
		return binary_put(t, code, to, operand_slot(t, first), second.value)
	}
	slot := int(second.local) if second.from == .Local else t.local_count + above
	return emit_result(t, int(code), to, operand_slot(t, first), slot)
}

// One whose second operand is a constant
@(private)
binary_put :: proc "contextless" (t: ^Translator, code: Code, to: Value_Type, slot: int, value: u64) -> Error {
	from, _, _ := number_types(code)
	number := i64(value) if from == .I64 else i64(i32(u32(value)))
	if (from == .I32 || from == .I64) && number == i64(i16(number)) {
		return emit_result(t, SHORT + int(code), to, slot, int(u16(i16(number))))
	}
	return emit_result(t, LONG + int(code), to, slot, long = true, value = value)
}

// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-instr-memory
// https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#binary-instr-table
@(private)
more_translate :: proc "contextless" (t: ^Translator) -> Error {
	r, m := &t.r, t.m
	code := More_Code(read_u32(r))
	if r.failed || code > max(More_Code) {
		return .Malformed
	}
	switch code {
	case .I32_Trunc_Sat_F32_S ..= .I64_Trunc_Sat_F64_U:
		b := slot_pop(t, .F64 if u32(code) & 2 != 0 else .F32) or_return
		return emit_result(t, int(Op.Sat_I32_F32_S) + int(code), .I64 if code >= .I64_Trunc_Sat_F32_S else .I32, b)
	case .Memory_Init, .Data_Drop:
		index := read_u32(r)
		if code == .Memory_Init {
			if read_byte(r) != 0 || r.failed {
				return .Malformed
			}
			if !m.has_memory {
				return .Bad_Index
			}
		}
		if m.data_count < 0 { // it has to be known here how many there are, though they only follow later
			return .Malformed
		}
		if int(index) >= m.data_count {
			return .Bad_Index
		}
		if code == .Data_Drop {
			emit(t, .Data_Drop)
		} else {
			slots := slots_pop(t, .I32, .I32, .I32) or_return
			emit(t, .Memory_Init, slots.x, slots.y, slots.z)
		}
		emit_value(t, u64(index))
	case .Memory_Copy, .Memory_Fill:
		zero := read_byte(r)
		if code == .Memory_Copy {
			zero |= read_byte(r)
		}
		if zero != 0 || r.failed {
			return .Malformed
		}
		if !m.has_memory {
			return .Bad_Index
		}
		slots := slots_pop(t, .I32, .I32, .I32) or_return
		emit(t, .Memory_Copy if code == .Memory_Copy else .Memory_Fill, slots.x, slots.y, slots.z)
	case .Table_Init:
		segment, table := read_u32(r), read_u32(r)
		if int(table) >= len(m.table_types) || int(segment) >= len(m.elements) {
			return .Bad_Index
		}
		if !type_matches(m.elements[segment].type, m.table_types[table].value_type) {
			return .Type_Mismatch
		}
		slots := slots_pop(t, .I32, .I32, .I32) or_return
		emit(t, .Table_Init, slots.x, slots.y, slots.z)
		emit_value(t, u64(table) | u64(segment) << 32)
	case .Elem_Drop:
		segment := read_u32(r)
		if int(segment) >= len(m.elements) {
			return .Bad_Index
		}
		emit(t, .Elem_Drop)
		emit_value(t, u64(segment))
	case .Table_Copy:
		to, from := read_u32(r), read_u32(r)
		if int(to) >= len(m.table_types) || int(from) >= len(m.table_types) {
			return .Bad_Index
		}
		if !type_matches(m.table_types[from].value_type, m.table_types[to].value_type) {
			return .Type_Mismatch
		}
		slots := slots_pop(t, .I32, .I32, .I32) or_return
		emit(t, .Table_Copy, slots.x, slots.y, slots.z)
		emit_value(t, u64(to) | u64(from) << 32)
	case .Table_Grow, .Table_Size, .Table_Fill:
		table := read_u32(r)
		if int(table) >= len(m.table_types) {
			return .Bad_Index
		}
		type := m.table_types[table].value_type
		#partial switch code {
		case .Table_Size: return emit_result(t, int(Op.Table_Size), .I32, long = true, value = u64(table))
		case .Table_Grow:
			by := slot_pop(t, .I32) or_return
			value := slot_pop(t, type) or_return
			return emit_result(t, int(Op.Table_Grow), .I32, value, by, long = true, value = u64(table))
		}
		slots := slots_pop(t, .I32, type, .I32) or_return
		emit(t, .Table_Fill, slots.x, slots.y, slots.z)
		emit_value(t, u64(table))
	}
	return .None
}
