#+vet !unused-procedures
package lib_pdf

import "base:intrinsics"
import "lib:dsa"

/*
Encrypted files, 7.6: the standard security handler of revisions 2 to 4. MD5 and RC4 are both broken, so they are only
here, for reading what others have written. That a file asks its reader not to print or copy (Table 22) is not enforced.
*/

@(private)
Crypt_Method :: enum u8 {
	None,
	Rc4,
	Aes,
}

@(private)
Crypt :: struct {
	is_on:          bool,
	streams:        Crypt_Method,
	strings:        Crypt_Method,
	clear_metadata: bool, // it is not encrypted, so that others find it
	key:            [16]u8,
	key_bytes:      int,
	filters:        Value, // by name, for streams that ask for a certain one. 7.6.5
	password:       string, // while the file is opened
}

// What a password is checked against. Table 21
@(private)
Handler :: struct {
	revision:       int,
	owner, user:    [32]u8,
	permissions:    [4]u8,
	id:             [256]u8, // our choice: most have 16 bytes
	id_bytes:       int,
	clear_metadata: bool,
}

// Gets ready to read an encrypted file. None also if it is not encrypted.
@(private)
crypt_open :: proc "contextless" (d: ^Document, trailer: Value) -> Error {
	d.crypt = {password = d.crypt.password}
	dict := get(d, trailer, "Encrypt")
	if dict.kind == .None {
		return .None
	}
	version := integer(get(d, dict, "V"))
	h := Handler{revision = integer(get(d, dict, "R"))}
	if !name_is(get(d, dict, "Filter"), "Standard") || h.revision < 2 || h.revision > 4 {
		return .Unknown_Encryption
	}
	c := Crypt{password = d.crypt.password}
	lengths := [2]int{5, 5} // to try, as Table 20 and Table 25 say different things about it, and files do as well
	switch version {
	case 1: c.streams, c.strings = .Rc4, .Rc4
	case 2, 3:
		c.streams, c.strings = .Rc4, .Rc4
		lengths[0] = integer(get(d, dict, "Length"), 40) / 8
	case 4:
		c.filters = hold(d, get(d, dict, "CF"))
		known, also_known: bool
		c.streams, known = crypt_method(d, c.filters, get(d, dict, "StmF"))
		c.strings, also_known = crypt_method(d, c.filters, get(d, dict, "StrF"))
		if !known || !also_known {
			return .Unknown_Encryption
		}
		lengths[0] = 16
		if c.streams != .Aes && c.strings != .Aes {
			length := integer(get(d, get(d, c.filters, "StdCF"), "Length"), 16)
			lengths[1] = length if length < 40 else length / 8
		}
		clear := get(d, dict, "EncryptMetadata")
		h.clear_metadata = clear.kind == .Bool && !is_true(clear)
	case: return .Unknown_Encryption
	}
	c.clear_metadata = h.clear_metadata
	if string_copy(get(d, dict, "O"), h.owner[:]) < 32 || string_copy(get(d, dict, "U"), h.user[:]) < 16 {
		return .Damaged
	}
	permissions := u32(i64(integer(get(d, dict, "P")))) // some write it without a sign
	h.permissions = transmute([4]u8)permissions
	at := 0
	id, _ := item_get(d, get(d, trailer, "ID"), &at)
	h.id_bytes = string_copy(id, h.id[:])

	typed := transmute([]u8)c.password
	latin: [32]u8 // the same as others write it, who do not have UTF-8
	latin_bytes := latin_make(c.password, latin[:])
	for password in ([3][]u8{nil, typed, latin[:latin_bytes]}) {
		for length in lengths {
			c.key_bytes = clamp(length, 5, 16) if h.revision > 2 else 5
			ok: bool
			if c.key, ok = password_check(&h, password, c.key_bytes); ok {
				c.is_on = true
				d.crypt = c
				return .None
			}
		}
	}
	return .Encrypted
}

// Not known if it is a way that nobody here has heard of.
@(private)
crypt_method :: proc "contextless" (d: ^Document, filters, name: Value) -> (method: Crypt_Method, known: bool) {
	if name.kind == .None || name_is(name, "Identity") {
		return .None, true
	}
	how := get(d, get_named(d, filters, name), "CFM")
	switch {
	case name_is(how, "V2"):    return .Rc4, true
	case name_is(how, "AESV2"): return .Aes, true
	}
	return
}

// The bytes of a string, up to as many as there is room for.
@(private)
string_copy :: proc "contextless" (v: Value, into: []u8) -> (count: int) {
	at := 0
	for count < len(into) {
		into[count] = string_byte(v, &at) or_break
		count += 1
	}
	return
}

// Turns the UTF-8 letters that Latin-1 has into one byte each. 0 if there are others.
@(private)
latin_make :: proc "contextless" (text: string, into: []u8) -> (count: int) {
	for i := 0; i < len(text) && count < len(into); i += 1 {
		c := text[i]
		if c >= 0x80 {
			if c != 0xC2 && c != 0xC3 || i + 1 == len(text) || text[i + 1] & 0xC0 != 0x80 {
				return 0
			}
			i += 1
			c = c << 6 | text[i] & 0x3F
		}
		into[count] = c
		count += 1
	}
	return
}

// -- Passwords, 7.6.3 --

@(rodata)
@(private)
PASSWORD_END := [32]u8 {
	0x28, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41, 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
	0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80, 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A,
}

@(private)
password_fill :: proc "contextless" (password: []u8) -> (full: [32]u8) {
	count := copy(full[:], password)
	copy(full[count:], PASSWORD_END[:])
	return
}

// Whether it is the password of the user, or else that of the owner. Algorithms 6 and 7
@(private)
password_check :: proc "contextless" (h: ^Handler, password: []u8, key_bytes: int) -> (key: [16]u8, ok: bool) {
	full := password_fill(password)
	if key, ok = user_check(h, &full, key_bytes); ok {
		return
	}
	owner := md5(full[:])
	if h.revision >= 3 {
		for _ in 0 ..< 50 {
			owner = md5(owner[:])
		}
	}
	full = h.owner
	rc4_rounds(owner[:key_bytes], full[:], h.revision, 19, -1)
	return user_check(h, &full, key_bytes)
}

@(private)
user_check :: proc "contextless" (h: ^Handler, password: ^[32]u8, key_bytes: int) -> (key: [16]u8, ok: bool) {
	// Algorithm 2
	none := [4]u8{0xFF, 0xFF, 0xFF, 0xFF}
	id := h.id[:h.id_bytes]
	key = md5(password[:], h.owner[:], h.permissions[:], id, none[:4 if h.revision >= 4 && h.clear_metadata else 0])
	if h.revision >= 3 {
		for _ in 0 ..< 50 {
			key = md5(key[:key_bytes])
		}
	}
	// Algorithm 4, and 5 for the newer ones
	full := PASSWORD_END
	count := 32
	if h.revision >= 3 {
		sum := md5(PASSWORD_END[:], id)
		count = copy(full[:], sum[:])
	}
	rc4_rounds(key[:key_bytes], full[:count], h.revision, 0, 1)
	return key, string(full[:count]) == string(h.user[:count])
}

// RC4 again and again, from revision 3 on with a key that changes with the number of the round.
@(private)
rc4_rounds :: proc "contextless" (key, data: []u8, revision, first, step: int) {
	rounds := 20 if revision >= 3 else 1
	for i in 0 ..< rounds {
		changed: [16]u8
		for k, n in key {
			changed[n] = k ~ u8(first + i * step) if rounds > 1 else k
		}
		r: Rc4
		rc4_begin(&r, changed[:len(key)])
		rc4_apply(&r, data, data)
	}
}

// -- Strings and streams --

// The key for all that is in one object. 7.6.2, algorithm 1
@(private)
object_key :: proc "contextless" (d: ^Document, owner: Object_Id, method: Crypt_Method) -> (key: [16]u8, bytes: int) {
	c := &d.crypt
	number, generation := owner.number, owner.generation
	id := [9]u8{u8(number), u8(number >> 8), u8(number >> 16), u8(generation), u8(generation >> 8), 's', 'A', 'l', 'T'}
	return md5(c.key[:c.key_bytes], id[:9 if method == .Aes else 5]), min(c.key_bytes + 5, 16)
}

/*
A string without its encryption. That one is in the arena, so whoever wants it puts the arena back. Any other is
returned as it is. None if there is no room.
*/
@(private)
string_open :: proc "contextless" (d: ^Document, v: Value) -> Value {
	if !d.crypt.is_on || d.crypt.strings == .None || v.owner.number == 0 || !is_text(v) {
		return v
	}
	bytes := dsa.arena_reserve(&d.arena, max(len(v.data), 1), 16)
	if bytes == nil || !charge(d, 2 * len(v.data) + 1024) {
		return {}
	}
	bytes = bytes[:string_copy(v, bytes)]
	key, key_bytes := object_key(d, v.owner, d.crypt.strings)
	if d.crypt.strings == .Rc4 {
		r: Rc4
		rc4_begin(&r, key[:key_bytes])
		rc4_apply(&r, bytes, bytes)
	} else {
		if len(bytes) < 32 {
			return {kind = .Bytes}
		}
		a: Aes
		aes_begin(&a, &key, bytes[:16])
		bytes = bytes[16:len(bytes) &~ 15]
		aes_apply(&a, bytes, bytes)
		bytes = bytes[:padding_cut(bytes)]
	}
	return {kind = .Bytes, data = bytes}
}

// How the bytes of a stream are encrypted.
@(private)
stream_method :: proc "contextless" (d: ^Document, v: Value) -> Crypt_Method {
	c := &d.crypt
	if !c.is_on || v.owner.number == 0 {
		return .None
	}
	// 7.4.10. The key is the usual one, as Table 25 has it, though the text of 7.4.10 says otherwise.
	filter, parameters := get(d, v, "Filter"), get(d, v, "DecodeParms")
	at := 0
	if filter.kind == .Array {
		filter, _ = item_get(d, filter, &at)
	}
	if name_is(filter, "Crypt") {
		at = 0
		if parameters.kind == .Array {
			parameters, _ = item_get(d, parameters, &at)
		}
		method, _ := crypt_method(d, c.filters, get(d, parameters, "Name"))
		return method
	}
	if c.clear_metadata && name_is(get(d, v, "Type"), "Metadata") {
		return .None
	}
	return c.streams
}

// The stage in front of all filters
@(private)
Unseal :: struct {
	bytes:  []u8, // what is left
	is_aes: bool,
	rc4:    Rc4,
	aes:    Aes,
	out:    [STAGE_BYTES]u8,
}
#assert(STAGE_BYTES % 16 == 0)

@(private)
unseal_add :: proc "contextless" (d: ^Document, s: ^Stream, owner: Object_Id, method: Crypt_Method, bytes: []u8) -> bool {
	stage := stage_new(d, Unseal)
	if stage == nil {
		return false
	}
	key, key_bytes := object_key(d, owner, method)
	stage.bytes, stage.is_aes = bytes, method == .Aes
	if !stage.is_aes {
		rc4_begin(&stage.rc4, key[:key_bytes])
	} else if len(bytes) < 32 {
		stage.bytes = nil
	} else {
		aes_begin(&stage.aes, &key, bytes[:16])
		stage.bytes = bytes[16:len(bytes) &~ 15] // blocks are whole, whatever the file says
	}
	s.source = {unseal_next, stage}
	return true
}

@(private)
unseal_next :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	u := (^Unseal)(user_ptr)
	count := min(len(u.bytes), len(u.out))
	if count == 0 {
		return nil
	}
	if u.is_aes {
		aes_apply(&u.aes, u.bytes[:count], u.out[:count])
	} else {
		rc4_apply(&u.rc4, u.bytes[:count], u.out[:count])
	}
	u.bytes = u.bytes[count:]
	if u.is_aes && len(u.bytes) == 0 {
		count = padding_cut(u.out[:count])
	}
	return u.out[:count]
}

// The length without what fills up the last block: 1 to 16 bytes that say how many they are. If they do not, all counts.
@(private)
padding_cut :: proc "contextless" (bytes: []u8) -> int {
	last := int(bytes[len(bytes) - 1])
	return len(bytes) - last if last >= 1 && last <= 16 else len(bytes)
}

// -- MD5, RFC 1321 --

@(private)
md5 :: proc "contextless" (parts: ..[]u8) -> [16]u8 {
	state := [4]u32{0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476}
	block: [64]u8
	total := 0
	for part in parts {
		for c in part {
			block[total % 64] = c
			total += 1
			if total % 64 == 0 {
				md5_block(&state, transmute([16]u32)block)
			}
		}
	}
	filled := total % 64
	block[filled] = 0x80
	intrinsics.mem_zero(&block[filled + 1] if filled < 63 else &block[0], 63 - filled)
	if filled >= 56 {
		md5_block(&state, transmute([16]u32)block)
		block = {}
	}
	words := transmute([16]u32)block
	words[14], words[15] = u32(total) << 3, u32(total >> 29)
	md5_block(&state, words)
	return transmute([16]u8)state
}

@(private)
md5_block :: proc "contextless" (state: ^[4]u32, words: [16]u32) {
	a, b, c, d := state[0], state[1], state[2], state[3]
	for sine, i in MD5_SINES {
		mixed: u32
		k: int
		switch i / 16 {
		case 0: mixed, k = b & c | ~b & d, i
		case 1: mixed, k = b & d | c & ~d, 5 * i + 1
		case 2: mixed, k = b ~ c ~ d, 3 * i + 5
		case 3: mixed, k = c ~ (b | ~d), 7 * i
		}
		sum := a + mixed + words[k % 16] + sine
		turn := u32(MD5_TURNS[i / 16][i % 4])
		a, d, c, b = d, c, b, b + (sum << turn | sum >> (32 - turn))
	}
	state^ += {a, b, c, d}
}

@(rodata)
@(private)
MD5_TURNS := [4][4]u8{{7, 12, 17, 22}, {5, 9, 14, 20}, {4, 11, 16, 23}, {6, 10, 15, 21}}

// The whole part of 2^32 * |sin(i + 1)|. Section 3.4
@(rodata)
@(private)
MD5_SINES := [64]u32 {
	0xD76AA478, 0xE8C7B756, 0x242070DB, 0xC1BDCEEE, 0xF57C0FAF, 0x4787C62A, 0xA8304613, 0xFD469501,
	0x698098D8, 0x8B44F7AF, 0xFFFF5BB1, 0x895CD7BE, 0x6B901122, 0xFD987193, 0xA679438E, 0x49B40821,
	0xF61E2562, 0xC040B340, 0x265E5A51, 0xE9B6C7AA, 0xD62F105D, 0x02441453, 0xD8A1E681, 0xE7D3FBC8,
	0x21E1CDE6, 0xC33707D6, 0xF4D50D87, 0x455A14ED, 0xA9E3E905, 0xFCEFA3F8, 0x676F02D9, 0x8D2A4C8A,
	0xFFFA3942, 0x8771F681, 0x6D9D6122, 0xFDE5380C, 0xA4BEEA44, 0x4BDECFA9, 0xF6BB4B60, 0xBEBFBC70,
	0x289B7EC6, 0xEAA127FA, 0xD4EF3085, 0x04881D05, 0xD9D4D039, 0xE6DB99E5, 0x1FA27CF8, 0xC4AC5665,
	0xF4292244, 0x432AFF97, 0xAB9423A7, 0xFC93A039, 0x655B59C3, 0x8F0CCC92, 0xFFEFF47D, 0x85845DD1,
	0x6FA87E4F, 0xFE2CE6E0, 0xA3014314, 0x4E0811A1, 0xF7537E82, 0xBD3AF235, 0x2AD7D2BB, 0xEB86D391,
}

// -- RC4, which was never published by who made it. RFC 6229 has numbers to test it with --

@(private)
Rc4 :: struct {
	table: [256]u8,
	i, j:  u8,
}

@(private)
rc4_begin :: proc "contextless" (r: ^Rc4, key: []u8) {
	for &entry, i in r.table {
		entry = u8(i)
	}
	j := u8(0)
	for i in 0 ..< 256 {
		j += r.table[i] + key[i % len(key)]
		r.table[i], r.table[j] = r.table[j], r.table[i]
	}
	r.i, r.j = 0, 0
}

@(private)
rc4_apply :: proc "contextless" (r: ^Rc4, from, into: []u8) {
	i, j := r.i, r.j
	for c, n in from {
		i += 1
		a := r.table[i]
		j += a
		b := r.table[j]
		r.table[i], r.table[j] = b, a
		into[n] = c ~ r.table[a + b]
	}
	r.i, r.j = i, j
}

// -- AES-128 in CBC mode, as 7.6.2 has it. lib:crypto has none, as no protocol here wants it --

@(private)
Block :: #simd[2]u64

// Intel SDM Vol. 1, 12.13 "Intel AES-NI Overview"
@(private = "file", default_calling_convention = "none")
foreign _ {
	@(link_name = "llvm.x86.aesni.aesenclast")
	aesenclast :: proc(state, round_key: Block) -> Block ---
	@(link_name = "llvm.x86.aesni.aesdec")
	aesdec :: proc(state, round_key: Block) -> Block ---
	@(link_name = "llvm.x86.aesni.aesdeclast")
	aesdeclast :: proc(state, round_key: Block) -> Block ---
	@(link_name = "llvm.x86.aesni.aesimc")
	aesimc :: proc(round_key: Block) -> Block ---
}

@(private)
Aes :: struct {
	rounds: [11]Block, // of the equivalent inverse cipher. FIPS 197, 5.3.5
	before: Block, // what the next block is mixed with
}

@(private, enable_target_feature = "aes")
aes_begin :: proc "contextless" (a: ^Aes, key: ^[16]u8, first: []u8) {
	// FIPS 197, 5.2 "KeyExpansion()", with words as the bytes lie in memory
	w: [44]u32
	first_words := transmute([4]u32)key^
	copy(w[:], first_words[:])
	constant := u32(1)
	for i in 4 ..< len(w) {
		t := w[i - 1]
		if i % 4 == 0 {
			t = t >> 8 | t << 24
			// AESENCLAST does SubWord. With four equal columns its ShiftRows changes nothing.
			columns, added := [4]u32{t, t, t, t}, [4]u32{constant, 0, 0, 0}
			t = (transmute([4]u32)aesenclast(transmute(Block)columns, transmute(Block)added))[0]
			constant = (constant << 1 ~ (constant >> 7) * 0x1B) & 0xFF
		}
		w[i] = w[i - 4] ~ t
	}
	keys := transmute([11]Block)w
	a.rounds[0], a.rounds[10] = keys[10], keys[0]
	for i in 1 ..< 10 {
		a.rounds[i] = aesimc(keys[10 - i])
	}
	a.before = intrinsics.unaligned_load((^Block)(raw_data(first)))
}

// Whole blocks only. Both can be the same bytes.
@(private, enable_target_feature = "aes")
aes_apply :: proc "contextless" (a: ^Aes, from, into: []u8) {
	for at := 0; at < len(from); at += 16 {
		given := intrinsics.unaligned_load((^Block)(&from[at]))
		x := given ~ a.rounds[0]
		for round in a.rounds[1:10] {
			x = aesdec(x, round)
		}
		intrinsics.unaligned_store((^Block)(&into[at]), aesdeclast(x, a.rounds[10]) ~ a.before)
		a.before = given
	}
}