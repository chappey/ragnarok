package wasm

import "base:intrinsics"

/*
Two or three instructions that often follow each other are done by one handler, which saves the jumps between them. The
words stay as they are, and only the number of the first instruction changes. So a branch to the second one still finds it
whole, and nobody has to know where branches go.

Which ones are worth it was counted in programs that compute, sort, hash, and call.
*/

@(private) FUSED      :: 0x1800 // the first number of those
@(private) FUSED_MOST :: 0x800
@(private) OPS        :: FUSED + FUSED_MOST

@(private)
FUSIONS :: 4096 // a power of two, and twice as many as there can be, so that looking one up is quick

@(private)
Fusion :: struct {
	key: u64, // the numbers of the instructions, 0: none
	op:  u16,
}

@(private)
g_fusions: [FUSIONS]Fusion
@(private)
g_fused: int
@(private)
g_begins: [FUSED]u8 // how many instructions the longest one has that begins with this, or 0: most need no search

@(private)
fusion_find :: proc "contextless" (key: u64) -> ^Fusion {
	at := key * 0x9E3779B97F4A7C15 >> 52 // 2^64 divided by the golden ratio spreads keys that are close together
	for g_fusions[at].key != 0 && g_fusions[at].key != key {
		at = (at + 1) % FUSIONS
	}
	return &g_fusions[at]
}
#assert(FUSIONS == 1 << (64 - 52) && FUSIONS >= 2 * FUSED_MOST)

/*
In a key: the results in between are operands of the module's stack that the next instruction takes. As those are taken
only once, nobody misses them in their slots. A copy does not count as taking one: local.tee leaves it there.
*/
@(private)
TEMPORARY :: 1 << 63

@(private)
fusion_key :: proc "contextless" (a, b, c: u16) -> u64 {
	return u64(a) | u64(b) << 16 | u64(c) << 32
}

// The slot that an instruction with FIRST or SECOND would read. After a copy that can be the one it was copied from.
@(private)
held_slot :: proc "contextless" (w: Word) -> u16 {
	if w.op & SECOND != 0 {
		return w.a if op_is_store(int(w.op)) else w.c
	}
	return w.b
}

// The number of the instruction that does those, or 0.
@(private)
fusion_op :: proc "contextless" (key: u64, is_temporary: bool) -> u16 {
	if is_temporary {
		if f := fusion_find(key | TEMPORARY); f.key != 0 {
			return f.op
		}
	}
	return fusion_find(key).op
}

// Goes through the instructions of a function that is complete. Its slots from `locals` on are the module's stack.
@(private)
function_fuse :: proc "contextless" (words: []Word, locals: int) {
	for at := 0; at < len(words); {
		second := at + instruction_words(words, at)
		if second >= len(words) {
			return
		}
		a := words[at]
		if g_begins[a.op] == 0 {
			at = second
			continue
		}
		third := second + instruction_words(words, second)
		b := words[second]
		is_temporary := int(a.a) >= locals && held_slot(b) == a.a
		if third < len(words) && g_begins[a.op] == 3 {
			if op := fusion_op(fusion_key(a.op, b.op, words[third].op), is_temporary && int(b.a) >= locals && held_slot(words[third]) == b.a); op != 0 {
				words[at].op = op
				at = third + instruction_words(words, third)
				continue
			}
		}
		if op := fusion_op(fusion_key(a.op, b.op, 0), is_temporary); op != 0 {
			words[at].op = op
			at = third
			continue
		}
		at = second
	}
}

@(private)
instruction_words :: proc "contextless" (words: []Word, at: int) -> int {
	op := int(words[at].op) &~ HOLDS
	form, code := op & FORMS, op & 0xFF
	if op < int(Code.I32_Load) || form == 0 && op >= int(Op.Sat_I32_F32_S) {
		#partial switch Op(op) {
		case .Const_Long, .Br, .Br_If, .Br_If_Not, .Call, .Call_Import, .Select, .Ref_Func, .Memory_Init, .Data_Drop: return 2
		case .Global_Get, .Global_Set, .Global_Get_Import, .Global_Set_Import, .Table_Get ..= .Elem_Drop: return 2
		case .Call_Indirect: return 3
		case .Br_Table:      return 3 + int(words[at + 1].value)
		}
		return 1
	}
	if code <= int(Code.I64_Store32) {
		return 1 if form == 0 else 2
	}
	switch form {
	case 0, SHORT: return 1
	case BRANCH_LONG, BRANCH_LONG_NOT: return 3
	}
	return 2
}

/*
One instruction that neither jumps nor divides, as part of a handler. All that depends on OP is known to the compiler.
Without KEEPS the result is only held, as nobody will look for it in its slot. False: an address was out of bounds.
*/
@(private)
step :: #force_inline proc "contextless" ($OP: int, $KEEPS: bool, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, held: ^u64, held_float: ^Float) -> bool {
	CODE :: Code(OP & 0xFF)
	OWN :: OP &~ HOLDS
	IS_FIRST :: OP & FIRST != 0
	IS_SECOND :: OP & SECOND != 0
	#no_bounds_check {
		when OWN == int(Op.Copy) || OWN == int(Op.Const) {
			held^ = operand(IS_FIRST, .I64, ip[0].b, fp, held^, held_float^) when OWN == int(Op.Copy) else u64(ip[0].halves[1])
			when KEEPS {
				fp[ip[0].a] = held^
			}
		} else when OWN == int(Op.Copy_Float) {
			value := operand(IS_FIRST, .F64, ip[0].b, fp, held^, held_float^)
			when KEEPS {
				fp[ip[0].a] = value
			}
			held_float^ = float_hold(.F64, value)
		} else when CODE <= .I64_Store32 {
			at := address_of(OP & FORMS, IS_FIRST, ip, fp, held^)
			BYTES :: 1 when CODE == .I32_Load8_U || CODE == .I32_Store8 else 8 when CODE == .I64_Load || CODE == .F64_Load || CODE == .I64_Store || CODE == .F64_Store else 4
			if at + BYTES > size {
				return false
			}
			when CODE == .I32_Load8_U {
				value := u64(memory[at])
			} else when CODE == .I32_Load {
				value := u64(intrinsics.unaligned_load((^u32)(memory[at:])))
			} else when CODE == .I64_Load || CODE == .F64_Load {
				value := intrinsics.unaligned_load((^u64)(memory[at:]))
			} else when CODE == .F64_Store {
				intrinsics.unaligned_store((^u64)(memory[at:]), operand(IS_SECOND, .F64, ip[0].a, fp, held^, held_float^))
			} else when CODE == .I64_Store {
				intrinsics.unaligned_store((^u64)(memory[at:]), operand(IS_SECOND, .I64, ip[0].a, fp, held^, held_float^))
			} else when CODE == .I32_Store {
				intrinsics.unaligned_store((^u32)(memory[at:]), u32(operand(IS_SECOND, .I64, ip[0].a, fp, held^, held_float^)))
			} else when CODE == .I32_Store8 {
				memory[at] = u8(operand(IS_SECOND, .I64, ip[0].a, fp, held^, held_float^))
			} else {
				#panic("step does not have this one")
			}
			when CODE < .I32_Store {
				when KEEPS {
					fp[ip[0].a] = value
				}
				when CODE == .F64_Load {
					held_float^ = float_hold(.F64, value)
				} else {
					held^ = value
				}
			}
		} else {
			FROM :: Value_Type.F64 when CODE >= .F64_Add && CODE <= .F64_Copysign else Value_Type.I64
			first := operand(IS_FIRST, FROM, ip[0].b, fp, held^, held_float^)
			value := binary_value(CODE, first, operand_second(OP & FORMS, IS_SECOND, FROM, ip, fp, held^, held_float^))
			when KEEPS {
				fp[ip[0].a] = value
			}
			when FROM == .F64 {
				held_float^ = float_hold(.F64, value)
			} else {
				held^ = value
			}
		}
	}
	return true
}

@(private)
fused :: proc "contextless" ($A, $B, $C: int, $KEEPS: bool) -> Handler {
	return proc "preserve/none" (vm: ^Machine, ip: [^]Word, fp: [^]u64, memory: [^]u8, size: u64, fuel: int, jumps: ^Handlers, top: [^]Frame, held: u64, held_float: Float) -> Trap {
		WORDS_A :: 1 when A & FORMS == 0 || A & FORMS == SHORT && A & 0xFF > int(Code.I64_Store32) else 2
		WORDS_B :: 1 when B & FORMS == 0 || B & FORMS == SHORT && B & 0xFF > int(Code.I64_Store32) else 2
		LAST :: B when C == 0 else C
		OWN :: LAST &~ HOLDS
		IS_HELD :: LAST & FIRST != 0
		TAKES_C :: C & HOLDS != 0
		#no_bounds_check {
			held, held_float := held, held_float
			if !step(A, KEEPS, ip, fp, memory, size, &held, &held_float) {
				return #must_tail stop_bounds(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
			}
			at := ip[WORDS_A:]
			when C != 0 {
				if !step(B, KEEPS || !TAKES_C, at, fp, memory, size, &held, &held_float) {
					return #must_tail stop_bounds(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
				}
				at = at[WORDS_B:]
			}
			when OWN == int(Op.Return_One) {
				value := operand(IS_HELD, .I64, at[0].b, fp, held, held_float)
				fp[0] = value
				below := top[-1:]
				frame := &below[0]
				next := frame.ip
				return #must_tail jumps.at[next[0].op](vm, next, frame.fp, memory, size, fuel, jumps, below, value, held_float)
			} else when OWN == int(Op.Br_If) || OWN == int(Op.Br_If_Not) || OWN >= BRANCH {
				when OWN < BRANCH {
					TARGET :: 1
					goes := (u32(operand(IS_HELD, .I32, at[0].b, fp, held, held_float)) != 0) == (OWN == int(Op.Br_If))
				} else {
					CODE :: Code(LAST & 0xFF)
					FORMED :: (LAST & FORMS - BRANCH) % BRANCH
					TARGET :: 2 when FORMED == LONG else 1
					FROM :: Value_Type.F64 when CODE >= .F64_Eq else Value_Type.I64
					first := operand(IS_HELD, FROM, at[0].b, fp, held, held_float)
					second := operand_second(FORMED, LAST & SECOND != 0, FROM, at, fp, held, held_float)
					goes := (binary_value(CODE, first, second) != 0) == (LAST & FORMS < BRANCH_NOT)
				}
				next := at[TARGET + 1:]
				if goes {
					if fuel <= 0 {
						return #must_tail stop_fuel(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
					}
					next = at[TARGET + at[TARGET].offset:]
					return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel - 1, jumps, top, held, held_float)
				}
				return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel, jumps, top, held, held_float)
			} else {
				if !step(LAST, true, at, fp, memory, size, &held, &held_float) {
					return #must_tail stop_bounds(vm, ip, fp, memory, size, fuel, jumps, top, held, held_float)
				}
				next := at[1 when LAST & FORMS == 0 || LAST & FORMS == SHORT && LAST & 0xFF > int(Code.I64_Store32) else 2:]
				return #must_tail jumps.at[next[0].op](vm, next, fp, memory, size, fuel, jumps, top, held, held_float)
			}
		}
	}
}
#assert((BRANCH_NOT - BRANCH) % BRANCH == 0 && (BRANCH_LONG - BRANCH) % BRANCH == LONG)

@(private)
fuse_one :: proc "contextless" ($A, $B, $C: int) {
	fuse_put(fusion_key(u16(A), u16(B), u16(C)), fused(A, B, C, true))
	when B & HOLDS != 0 && B &~ HOLDS != int(Op.Copy) && B &~ HOLDS != int(Op.Copy_Float) && (C == 0 || C & HOLDS != 0) {
		fuse_put(fusion_key(u16(A), u16(B), u16(C)) | TEMPORARY, fused(A, B, C, false))
	}
}

@(private)
fuse_put :: #force_no_inline proc "contextless" (key: u64, handler: Handler) {
	f := fusion_find(key)
	if f.key == 0 && g_fused < FUSED_MOST {
		f^ = {key, u16(FUSED + g_fused)}
		g_handlers.at[FUSED + g_fused] = handler
		g_fused += 1
		g_begins[u16(key)] = max(g_begins[u16(key)], u8(3) if key &~ TEMPORARY >> 32 != 0 else 2)
	}
}

// B and C say what they find in a register, and A is there for each way.
@(private)
fuse :: proc {
	fuse_two,
	fuse_three,
}

@(private)
fuse_two :: proc "contextless" ($A, $B: int) {
	fuse_three(A, B, 0)
}

@(private)
fuse_three :: proc "contextless" ($A, $B, $C: int) {
	CODE :: Code(A & 0xFF)
	fuse_one(A, B, C)
	when A != int(Op.Const) {
		fuse_one(A + FIRST, B, C)
	}
	when A & FORMS == 0 && CODE >= .I32_Store {
		fuse_one(A + SECOND, B, C)
	}
}

// B takes the result of A, as the first operand or as the second.
@(private)
fuse_either :: proc "contextless" ($A, $B: int) {
	fuse(A, B + FIRST)
	fuse(A, B + SECOND)
}

@(private)
fusions_fill :: proc "contextless" () {
	COPY, COPY_FLOAT, CONST, RETURN :: int(Op.Copy), int(Op.Copy_Float), int(Op.Const), int(Op.Return_One)
	IF, IF_NOT :: int(Op.Br_If), int(Op.Br_If_Not)
	ADD, SUB, MUL, AND, OR, XOR :: int(Code.I32_Add), int(Code.I32_Sub), int(Code.I32_Mul), int(Code.I32_And), int(Code.I32_Or), int(Code.I32_Xor)
	SHL, SHR, ROTL :: int(Code.I32_Shl), int(Code.I32_Shr_U), int(Code.I32_Rotl)
	EQ, NE, LT_S, LT_U, GT_S :: int(Code.I32_Eq), int(Code.I32_Ne), int(Code.I32_Lt_S), int(Code.I32_Lt_U), int(Code.I32_Gt_S)
	LOAD, LOAD_8, STORE, STORE_8 :: int(Code.I32_Load), int(Code.I32_Load8_U), int(Code.I32_Store), int(Code.I32_Store8)
	ADD_64, MUL_64, XOR_64, OR_64, SHL_64, SHR_64 :: int(Code.I64_Add), int(Code.I64_Mul), int(Code.I64_Xor), int(Code.I64_Or), int(Code.I64_Shl), int(Code.I64_Shr_U)
	LOAD_64, STORE_64 :: int(Code.I64_Load), int(Code.I64_Store)
	LOAD_F, STORE_F, ADD_F, SUB_F, MUL_F, LT_F :: int(Code.F64_Load), int(Code.F64_Store), int(Code.F64_Add), int(Code.F64_Sub), int(Code.F64_Mul), int(Code.F64_Lt)

	// Three: an element of an array, and a sum of products
	fuse(SHL + SHORT, ADD + LONG + FIRST, LOAD + FIRST)
	fuse(SHL + SHORT, ADD + FIRST, LOAD + FIRST)
	fuse(SHL + SHORT, ADD + SECOND, LOAD + FIRST)
	fuse(LOAD_F, MUL_F + SECOND, ADD_F + SECOND)
	fuse(LOAD_F, MUL_F + FIRST, ADD_F + SECOND)
	fuse(ROTL + SHORT, XOR + SECOND, XOR + SECOND)
	fuse(CONST, STORE_8 + SECOND, ADD)

	fuse(COPY, COPY)
	fuse(COPY, COPY + FIRST)
	fuse(COPY, ADD + SHORT)
	fuse(COPY, ADD + SHORT + FIRST)
	fuse(COPY, LOAD)
	fuse(COPY, LOAD + FIRST)
	fuse(COPY, RETURN + FIRST)
	fuse(COPY, SHL_64 + SHORT + FIRST)
	fuse(COPY, SHR_64 + SHORT + FIRST)
	fuse_either(COPY, ADD)
	fuse_either(COPY, XOR)
	fuse_either(COPY, AND)
	fuse(COPY, CONST)
	fuse(COPY, IF)
	fuse(COPY, IF + FIRST)
	fuse(COPY, IF_NOT)
	fuse(COPY, IF_NOT + FIRST)
	fuse(COPY, NE + BRANCH)
	fuse(COPY, NE + BRANCH_SHORT)
	fuse(COPY, EQ + BRANCH_SHORT)
	fuse(COPY, NE + BRANCH_SHORT + FIRST)
	fuse(COPY, NE + BRANCH_LONG + FIRST)
	fuse(COPY, LT_S + BRANCH_SHORT + FIRST)
	fuse(COPY, LT_S + BRANCH_LONG + FIRST)
	fuse_either(COPY, NE + BRANCH)
	fuse(CONST, COPY)
	fuse(CONST, CONST)
	fuse(CONST, STORE + SECOND)
	fuse(CONST, STORE_8 + SECOND)
	fuse(CONST, STORE_64 + SECOND)

	fuse(ADD + SHORT, COPY)
	fuse(ADD + SHORT, COPY + FIRST)
	fuse(ADD + SHORT, ADD + SHORT)
	fuse(ADD + SHORT, ADD + SHORT + FIRST)
	fuse(ADD + SHORT, SHL + SHORT + FIRST)
	fuse(ADD + SHORT, AND + SHORT)
	fuse(ADD + SHORT, AND + SHORT + FIRST)
	fuse(ADD + SHORT, LOAD)
	fuse(ADD + SHORT, LOAD + FIRST)
	fuse(ADD + SHORT, LOAD_8 + FIRST)
	fuse(ADD + SHORT, LOAD_64 + FIRST)
	fuse(ADD + SHORT, LOAD_F + FIRST)
	fuse(ADD + SHORT, IF + FIRST)
	fuse(ADD + SHORT, NE + BRANCH_SHORT + FIRST)
	fuse(ADD + SHORT, NE + BRANCH_LONG + FIRST)
	fuse(ADD + SHORT, NE + BRANCH)
	fuse_either(ADD + SHORT, NE + BRANCH)
	fuse_either(ADD + SHORT, LT_S + BRANCH)
	fuse_either(ADD + SHORT, LT_U + BRANCH)
	fuse_either(ADD + SHORT, ADD)
	fuse(ADD, COPY)
	fuse(ADD, COPY + FIRST)
	fuse(ADD, RETURN + FIRST)
	fuse(ADD, ADD + SHORT)
	fuse(ADD, ADD + SHORT + FIRST)
	fuse(ADD, ADD + LONG)
	fuse(ADD, MUL + SHORT + FIRST)
	fuse(ADD, ROTL + SHORT + FIRST)
	fuse(ADD, LOAD + FIRST)
	fuse(ADD, LOAD_8 + FIRST)
	fuse(ADD, LOAD_F + FIRST)
	fuse(ADD, LT_S + BRANCH_LONG + FIRST)
	fuse_either(ADD, ADD)
	fuse_either(ADD, LT_S + BRANCH)
	fuse_either(ADD, LT_U + BRANCH)
	fuse(ADD + LONG, LOAD + FIRST)
	fuse(ADD + LONG, LOAD_8 + FIRST)
	fuse(ADD + LONG, LOAD_F + FIRST)
	fuse(ADD + LONG, RETURN + FIRST)
	fuse(MUL + SHORT, ADD + SHORT + FIRST)
	fuse_either(MUL + SHORT, ADD)
	fuse_either(MUL, ADD)
	fuse_either(SUB, NE + BRANCH)

	fuse(SHL + SHORT, ADD + LONG + FIRST)
	fuse(SHL + SHORT, SHR + SHORT)
	fuse_either(SHL + SHORT, ADD)
	fuse_either(SHL + SHORT, XOR)
	fuse_either(SHL + SHORT, OR)
	fuse(SHR + SHORT, AND + SHORT + FIRST)
	fuse_either(SHR + SHORT, XOR)
	fuse_either(SHR + SHORT, OR)
	fuse_either(SHR + SHORT, ADD)
	fuse(ROTL + SHORT, ROTL + SHORT)
	fuse_either(ROTL + SHORT, XOR)
	fuse_either(ROTL + SHORT, ADD)
	fuse(XOR, SHR + SHORT)
	fuse(XOR, ROTL + SHORT)
	fuse(XOR, ROTL + SHORT + FIRST)
	fuse(XOR, AND + SHORT + FIRST)
	fuse_either(XOR, XOR)
	fuse_either(XOR, ADD)
	fuse_either(XOR, AND)
	fuse_either(AND, XOR)
	fuse_either(AND, OR)
	fuse_either(AND, ADD)
	fuse_either(OR, ADD)
	fuse(AND + SHORT, SHL + SHORT + FIRST)
	fuse(AND + SHORT, XOR + SHORT + FIRST)
	fuse(AND + SHORT, ADD + LONG + FIRST)
	fuse(AND + SHORT, IF + FIRST)
	fuse(AND + SHORT, IF_NOT + FIRST)
	fuse(AND + SHORT, NE + BRANCH_SHORT + FIRST)
	fuse(AND + SHORT, EQ + BRANCH_SHORT + FIRST)
	fuse_either(AND + SHORT, ADD)

	fuse(LOAD, COPY)
	fuse(LOAD, LOAD)
	fuse(LOAD, LOAD + FIRST)
	fuse(LOAD, STORE + SECOND)
	fuse(LOAD, ADD + SHORT)
	fuse(LOAD, ADD + SHORT + FIRST)
	fuse(LOAD, ROTL + SHORT + FIRST)
	fuse(LOAD, IF + FIRST)
	fuse(LOAD, IF_NOT + FIRST)
	fuse_either(LOAD, ADD)
	fuse_either(LOAD, XOR)
	fuse_either(LOAD, LT_S + BRANCH)
	fuse_either(LOAD, GT_S + BRANCH)
	fuse_either(LOAD, EQ + BRANCH)
	fuse_either(LOAD, NE + BRANCH)
	fuse(LOAD_8, STORE_8 + SECOND)
	fuse(LOAD_8, IF + FIRST)
	fuse(LOAD_8, IF_NOT + FIRST)
	fuse(LOAD_8, EQ + BRANCH_SHORT + FIRST)
	fuse(LOAD_8, NE + BRANCH_SHORT + FIRST)
	fuse_either(LOAD_8, ADD)
	fuse_either(LOAD_8, NE + BRANCH)
	fuse(LOAD_64, STORE_64 + SECOND)
	fuse(STORE, ADD + SHORT)
	fuse(STORE, COPY)
	fuse(STORE, LOAD)
	fuse(STORE, STORE)
	fuse(STORE_8, ADD + SHORT)
	fuse(STORE_8, ADD)
	fuse(STORE_64, ADD + SHORT)
	fuse(ADD + SHORT, STORE + FIRST)
	fuse(ADD + SHORT, STORE + SECOND)
	fuse(ADD, STORE + SECOND)
	fuse(XOR, STORE + SECOND)

	fuse(XOR_64, SHR_64 + SHORT + FIRST)
	fuse(XOR_64, MUL_64 + LONG + FIRST)
	fuse_either(XOR_64, XOR_64)
	fuse_either(SHR_64 + SHORT, XOR_64)
	fuse_either(SHR_64 + SHORT, OR_64)
	fuse_either(SHL_64 + SHORT, XOR_64)
	fuse_either(SHL_64 + SHORT, OR_64)
	fuse_either(ADD_64, XOR_64)
	fuse_either(ADD_64, ADD_64)
	fuse_either(MUL_64, ADD_64)

	fuse(LOAD_F, LOAD_F)
	fuse(LOAD_F, ADD + SHORT)
	fuse_either(LOAD_F, MUL_F)
	fuse_either(LOAD_F, ADD_F)
	fuse(MUL_F, MUL_F)
	fuse(MUL_F, COPY_FLOAT)
	fuse_either(MUL_F, ADD_F)
	fuse_either(MUL_F, SUB_F)
	fuse(ADD_F, COPY_FLOAT + FIRST)
	fuse(ADD_F, ADD + SHORT)
	fuse(ADD_F, STORE_F + SECOND)
	fuse(ADD_F, LT_F + BRANCH_LONG + FIRST)
	fuse_either(ADD_F, MUL_F)
	fuse_either(ADD_F, ADD_F)
	fuse_either(ADD_F, SUB_F)
	fuse_either(SUB_F, ADD_F)
	fuse_either(SUB_F, MUL_F)
	fuse(COPY_FLOAT, MUL_F)
	fuse_either(COPY_FLOAT, MUL_F)
}
