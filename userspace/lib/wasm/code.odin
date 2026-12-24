package wasm

/*
The instructions as they are in a module: https://www.w3.org/TR/2025/CRD-wasm-core-2-20250616/#index-of-instructions
*/
Code :: enum u8 {
	Unreachable         = 0x00,
	Nop                 = 0x01,
	Block               = 0x02,
	Loop                = 0x03,
	If                  = 0x04,
	Else                = 0x05,
	End                 = 0x0B,
	Br                  = 0x0C,
	Br_If               = 0x0D,
	Br_Table            = 0x0E,
	Return              = 0x0F,
	Call                = 0x10,
	Call_Indirect       = 0x11,
	Drop                = 0x1A,
	Select              = 0x1B,
	Select_Typed        = 0x1C,
	Local_Get           = 0x20,
	Local_Set           = 0x21,
	Local_Tee           = 0x22,
	Global_Get          = 0x23,
	Global_Set          = 0x24,
	Table_Get           = 0x25,
	Table_Set           = 0x26,
	I32_Load            = 0x28,
	I64_Load            = 0x29,
	F32_Load            = 0x2A,
	F64_Load            = 0x2B,
	I32_Load8_S         = 0x2C,
	I32_Load8_U         = 0x2D,
	I32_Load16_S        = 0x2E,
	I32_Load16_U        = 0x2F,
	I64_Load8_S         = 0x30,
	I64_Load8_U         = 0x31,
	I64_Load16_S        = 0x32,
	I64_Load16_U        = 0x33,
	I64_Load32_S        = 0x34,
	I64_Load32_U        = 0x35,
	I32_Store           = 0x36,
	I64_Store           = 0x37,
	F32_Store           = 0x38,
	F64_Store           = 0x39,
	I32_Store8          = 0x3A,
	I32_Store16         = 0x3B,
	I64_Store8          = 0x3C,
	I64_Store16         = 0x3D,
	I64_Store32         = 0x3E,
	Memory_Size         = 0x3F,
	Memory_Grow         = 0x40,
	I32_Const           = 0x41,
	I64_Const           = 0x42,
	F32_Const           = 0x43,
	F64_Const           = 0x44,
	I32_Eqz             = 0x45,
	I32_Eq              = 0x46,
	I32_Ne              = 0x47,
	I32_Lt_S            = 0x48,
	I32_Lt_U            = 0x49,
	I32_Gt_S            = 0x4A,
	I32_Gt_U            = 0x4B,
	I32_Le_S            = 0x4C,
	I32_Le_U            = 0x4D,
	I32_Ge_S            = 0x4E,
	I32_Ge_U            = 0x4F,
	I64_Eqz             = 0x50,
	I64_Eq              = 0x51,
	I64_Ne              = 0x52,
	I64_Lt_S            = 0x53,
	I64_Lt_U            = 0x54,
	I64_Gt_S            = 0x55,
	I64_Gt_U            = 0x56,
	I64_Le_S            = 0x57,
	I64_Le_U            = 0x58,
	I64_Ge_S            = 0x59,
	I64_Ge_U            = 0x5A,
	F32_Eq              = 0x5B,
	F32_Ne              = 0x5C,
	F32_Lt              = 0x5D,
	F32_Gt              = 0x5E,
	F32_Le              = 0x5F,
	F32_Ge              = 0x60,
	F64_Eq              = 0x61,
	F64_Ne              = 0x62,
	F64_Lt              = 0x63,
	F64_Gt              = 0x64,
	F64_Le              = 0x65,
	F64_Ge              = 0x66,
	I32_Clz             = 0x67,
	I32_Ctz             = 0x68,
	I32_Popcnt          = 0x69,
	I32_Add             = 0x6A,
	I32_Sub             = 0x6B,
	I32_Mul             = 0x6C,
	I32_Div_S           = 0x6D,
	I32_Div_U           = 0x6E,
	I32_Rem_S           = 0x6F,
	I32_Rem_U           = 0x70,
	I32_And             = 0x71,
	I32_Or              = 0x72,
	I32_Xor             = 0x73,
	I32_Shl             = 0x74,
	I32_Shr_S           = 0x75,
	I32_Shr_U           = 0x76,
	I32_Rotl            = 0x77,
	I32_Rotr            = 0x78,
	I64_Clz             = 0x79,
	I64_Ctz             = 0x7A,
	I64_Popcnt          = 0x7B,
	I64_Add             = 0x7C,
	I64_Sub             = 0x7D,
	I64_Mul             = 0x7E,
	I64_Div_S           = 0x7F,
	I64_Div_U           = 0x80,
	I64_Rem_S           = 0x81,
	I64_Rem_U           = 0x82,
	I64_And             = 0x83,
	I64_Or              = 0x84,
	I64_Xor             = 0x85,
	I64_Shl             = 0x86,
	I64_Shr_S           = 0x87,
	I64_Shr_U           = 0x88,
	I64_Rotl            = 0x89,
	I64_Rotr            = 0x8A,
	F32_Abs             = 0x8B,
	F32_Neg             = 0x8C,
	F32_Ceil            = 0x8D,
	F32_Floor           = 0x8E,
	F32_Trunc           = 0x8F,
	F32_Nearest         = 0x90,
	F32_Sqrt            = 0x91,
	F32_Add             = 0x92,
	F32_Sub             = 0x93,
	F32_Mul             = 0x94,
	F32_Div             = 0x95,
	F32_Min             = 0x96,
	F32_Max             = 0x97,
	F32_Copysign        = 0x98,
	F64_Abs             = 0x99,
	F64_Neg             = 0x9A,
	F64_Ceil            = 0x9B,
	F64_Floor           = 0x9C,
	F64_Trunc           = 0x9D,
	F64_Nearest         = 0x9E,
	F64_Sqrt            = 0x9F,
	F64_Add             = 0xA0,
	F64_Sub             = 0xA1,
	F64_Mul             = 0xA2,
	F64_Div             = 0xA3,
	F64_Min             = 0xA4,
	F64_Max             = 0xA5,
	F64_Copysign        = 0xA6,
	I32_Wrap_I64        = 0xA7,
	I32_Trunc_F32_S     = 0xA8,
	I32_Trunc_F32_U     = 0xA9,
	I32_Trunc_F64_S     = 0xAA,
	I32_Trunc_F64_U     = 0xAB,
	I64_Extend_I32_S    = 0xAC,
	I64_Extend_I32_U    = 0xAD,
	I64_Trunc_F32_S     = 0xAE,
	I64_Trunc_F32_U     = 0xAF,
	I64_Trunc_F64_S     = 0xB0,
	I64_Trunc_F64_U     = 0xB1,
	F32_Convert_I32_S   = 0xB2,
	F32_Convert_I32_U   = 0xB3,
	F32_Convert_I64_S   = 0xB4,
	F32_Convert_I64_U   = 0xB5,
	F32_Demote_F64      = 0xB6,
	F64_Convert_I32_S   = 0xB7,
	F64_Convert_I32_U   = 0xB8,
	F64_Convert_I64_S   = 0xB9,
	F64_Convert_I64_U   = 0xBA,
	F64_Promote_F32     = 0xBB,
	I32_Reinterpret_F32 = 0xBC,
	I64_Reinterpret_F64 = 0xBD,
	F32_Reinterpret_I32 = 0xBE,
	F64_Reinterpret_I64 = 0xBF,
	I32_Extend8_S       = 0xC0,
	I32_Extend16_S      = 0xC1,
	I64_Extend8_S       = 0xC2,
	I64_Extend16_S      = 0xC3,
	I64_Extend32_S      = 0xC4,
	Ref_Null            = 0xD0,
	Ref_Is_Null         = 0xD1,
	Ref_Func            = 0xD2,
	More                = 0xFC, // a number of its own follows, see More_Code
	Vector              = 0xFD, // the same, and all of those are v128
}

More_Code :: enum u32 {
	I32_Trunc_Sat_F32_S,
	I32_Trunc_Sat_F32_U,
	I32_Trunc_Sat_F64_S,
	I32_Trunc_Sat_F64_U,
	I64_Trunc_Sat_F32_S,
	I64_Trunc_Sat_F32_U,
	I64_Trunc_Sat_F64_S,
	I64_Trunc_Sat_F64_U,
	Memory_Init,
	Data_Drop,
	Memory_Copy,
	Memory_Fill,
	Table_Init,
	Elem_Drop,
	Table_Copy,
	Table_Grow,
	Table_Size,
	Table_Fill,
}

@(private)
code_is_known :: proc "contextless" (code: Code) -> bool {
	switch u8(code) {
	case 0x00 ..= 0x05, 0x0B ..= 0x11, 0x1A ..= 0x1C, 0x20 ..= 0x26, 0x28 ..= 0xC4, 0xD0 ..= 0xD2, 0xFC: return true
	}
	return false
}

/*
Our own instructions, which `translate.odin` makes and `execute.odin` runs: one Word, and more for some. Those of the
module that work on numbers and on memory keep their number, with a Form on top for where their operands come from. The
others are here, where the module has numbers for what has become something else.

  op, a, b, c    a is the slot for the result, b and c those of the operands, unless it says otherwise below
*/
@(private)
Op :: enum u16 {
	Bad,
	Copy, // a <- b
	Copy_Float, // the same for what will mostly be used as a float
	Const, // a <- c << 16 | b
	Const_Signed, // the same with its sign in 64 bits
	Const_Long, // a <- the next word
	Br, // to: the next word says how far from itself, and so it is below
	Br_If, // b
	Br_If_Not, // b
	Br_Table, // b; the next word is a count, and one more than that follow
	Return,
	Return_One, // b
	Return_One_Float, // b
	Return_Many, // c from b on
	Call, // with its values from b on; the next word is the Func
	Call_Import, // the same; the next word is the number of the function
	Call_Indirect, // the same with c as the place in a table; the next word is the type, and then the table
	Select, // a <- c if b, or else the slot b of the next word
	Unreachable,
	Global_Get, // a; the next word is the Global
	Global_Set, // b
	Global_Get_Import, // a; the next word is a number
	Global_Set_Import, // b
	Ref_Func, // a; the next word is a number
	Move, // c slots from b on to a and on. They may overlap if a is below b
	Memory_Size, // a
	Memory_Grow, // a <- b
	Memory_Copy, // to a, from b, c bytes
	Memory_Fill, // at a, with b, c bytes
	Memory_Init, // to a, from b, c bytes; the next word is the segment
	Data_Drop, // the next word
	Sat_I32_F32_S = 0xD0, // More_Code from here on
	Sat_I32_F32_U,
	Sat_I32_F64_S,
	Sat_I32_F64_U,
	Sat_I64_F32_S,
	Sat_I64_F32_U,
	Sat_I64_F64_S,
	Sat_I64_F64_U,
	Table_Get, // a <- b; the next word is the table, as in all below
	Table_Set, // at b, c
	Table_Size, // a
	Table_Grow, // a <- with b, by c
	Table_Fill, // at a, with b, c elements
	Table_Copy, // to a, from b, c elements; from the table in the upper half of the next word
	Table_Init, // the same, from the segment there
	Elem_Drop, // the next word
	Switch_Back, // the caller is another module
	Finish, // so is the host
}

// Added to a Code
@(private) SHORT           :: 0x100 // c is a number itself, with its sign
@(private) LONG            :: 0x200 // the next word is the second operand
@(private) BRANCH          :: 0x300 // a comparison and a Br_If in one. a is of no use
@(private) BRANCH_SHORT    :: 0x400
@(private) BRANCH_LONG     :: 0x500
@(private) BRANCH_NOT      :: 0x600 // of floats: goes there if the comparison is false, which for NaN is not the same as the opposite one
@(private) BRANCH_LONG_NOT :: 0x700
@(private) FAR             :: 0x100 // of memory: the next word is the offset, and not c
@(private) FIXED           :: 0x200 // the next word is the whole address, and b nothing
@(private) FORMS           :: 0x700

// Added to any that can read an operand from the register where the last result is, and not from its slot. b and c still
// say which slot that is.
@(private) FIRST  :: 0x800 // the first operand, an address, or a condition: b
@(private) SECOND :: 0x1000 // the second one, c, or what is stored, a
@(private) HOLDS  :: FIRST | SECOND
#assert(BRANCH + SHORT == BRANCH_SHORT && BRANCH + LONG == BRANCH_LONG && BRANCH_NOT + LONG - SHORT == BRANCH_LONG_NOT)

@(private)
Word :: struct #raw_union {
	using _: struct {
		op, a, b, c: u16,
	},
	value:   u64,
	offset:  int, // in words, from this one
	func:    ^Func,
	global:  ^Global,
	halves:  [2]u32, // the upper one is b and c
}
#assert(size_of(Word) == 8)
#assert(max(Op) <= Op(0xFF) && u16(Op.Data_Drop) < u16(Code.I32_Load) && u16(Op.Sat_I32_F32_S) > u16(Code.I64_Extend32_S))
