#+vet !unused-procedures
package js

import "base:intrinsics"
import "base:runtime"
import "lib:checksum"
import "lib:strconv"
import "lib:text/utf8"

// https://262.ecma-international.org/11.0/#sec-ecmascript-language-types-string-type
STRING_MOST  :: 1 << 28 // our choice: characters. The specification only wants an integer that is exact
SLICE_LEAST  :: 24 // our choice: shorter ones are copied, and do not keep a long one alive
ATOM_DELETED :: 1 // in place of a pointer

@(private)
narrow :: #force_inline proc "contextless" (s: ^String) -> [^]u8 {
	return ([^]u8)(s.data)
}

@(private)
wide :: #force_inline proc "contextless" (s: ^String) -> [^]u16 {
	return ([^]u16)(s.data)
}

unit_at :: #force_inline proc "contextless" (s: ^String, index: int) -> u16 {
	return wide(s)[index] if .Wide in s.flags else u16(narrow(s)[index])
}

// Of ASCII, whose length is that of the text. The characters are for the caller to fill in.
@(private)
string_reserve :: proc "contextless" (vm: ^VM, length: int, is_wide: bool) -> ^String {
	if length > STRING_MOST {
		throw_range(vm, "Invalid string length")
		return nil
	}
	s := (^String)(block_new(vm, .String, size_of(String) + (length * 2 if is_wide else length)))
	if s != nil {
		s.data = rawptr(uintptr(s) + size_of(String))
		s.length = u32(length)
		if is_wide {
			s.flags += {.Wide}
		}
	}
	return s
}

@(private)
is_ascii :: proc "contextless" (text: string) -> bool {
	for c in transmute([]u8)text {
		if c >= 0x80 {
			return false
		}
	}
	return true
}

// From UTF-8. What is none becomes U+FFFD, but see `rune_next` for `halves`.
string_new :: proc "contextless" (vm: ^VM, text: string, halves := false) -> ^String {
	if is_ascii(text) {
		if len(text) == 1 && vm.characters[text[0]] != nil {
			return vm.characters[text[0]]
		}
		s := string_reserve(vm, len(text), false)
		if s != nil {
			copy(narrow(s)[:len(text)], text)
		}
		return s
	}
	units := 0
	for rest := text; rest != ""; {
		c := rune_next(&rest, halves)
		units += 2 if c > 0xFFFF else 1
	}
	s := string_reserve(vm, units, true)
	if s == nil {
		return nil
	}
	at := 0
	for rest := text; rest != ""; {
		at += units_put(wide(s)[at:], rune_next(&rest, halves))
	}
	return s
}

// The first character, or U+FFFD in place of a byte that begins none. A script can evaluate a string that has half a pair of
// surrogates in it, which UTF-8 cannot say. `string_utf8` writes that as if it could, and with `halves` it is read again.
@(private)
rune_next :: proc "contextless" (text: ^string, halves := false) -> rune {
	c, size := utf8.decode_rune(transmute([]u8)text^)
	if size == 0 && halves && len(text) >= 3 && text[0] == 0xED && text[1] >= 0xA0 && text[1] < 0xC0 && text[2] & 0xC0 == 0x80 {
		c, size = 0xD000 | rune(text[1] & 0x3F) << 6 | rune(text[2] & 0x3F), 3
	}
	if size == 0 {
		c, size = 0xFFFD, 1
	}
	text^ = text[size:]
	return c
}

@(private)
units_put :: proc "contextless" (into: [^]u16, c: rune) -> int {
	if c <= 0xFFFF {
		into[0] = u16(c)
		return 1
	}
	into[0] = 0xD800 + u16((c - 0x10000) >> 10)
	into[1] = 0xDC00 + u16((c - 0x10000) & 0x3FF)
	return 2
}

// A text of the program itself, in ASCII, which is not copied
@(private)
string_static :: proc "contextless" (vm: ^VM, text: string) -> ^String {
	s := (^String)(block_new(vm, .String, size_of(String)))
	if s != nil {
		s.data, s.length = raw_data(text), u32(len(text))
	}
	return s
}

// The character at a place that is there. A pair of surrogates is one.
// https://262.ecma-international.org/11.0/#sec-ecmascript-language-types-string-type
@(private)
rune_at :: proc "contextless" (s: ^String, index: int) -> (c: rune, units: int) {
	c = rune(unit_at(s, index))
	if c >= 0xD800 && c < 0xDC00 && index + 1 < int(s.length) {
		if low := rune(unit_at(s, index + 1)); low >= 0xDC00 && low < 0xE000 {
			return 0x10000 + (c - 0xD800) << 10 + (low - 0xDC00), 2
		}
	}
	return c, 1
}

/*
A string as UTF-8. If it is ASCII, that is the string itself, valid as long as it is; otherwise it is put into the
buffer, and cut if it does not fit. `string_bytes` says how much it takes.
*/
string_text :: proc "contextless" (s: ^String, buffer: []u8, halves := false) -> string {
	if .Wide not_in s.flags {
		return string(narrow(s)[:s.length])
	}
	count := 0
	for at := 0; at < int(s.length); {
		c, units := rune_at(s, at)
		bytes, size := utf8.encode_rune(0xFFFD if !halves && c >= 0xD800 && c < 0xE000 else c)
		if count + size > len(buffer) {
			break
		}
		count += copy(buffer[count:], bytes[:size])
		at += units
	}
	return string(buffer[:count])
}

// The same in memory of the VM, which is noted, so it stays until the native returns.
string_utf8 :: proc "contextless" (vm: ^VM, s: ^String, halves := false) -> (text: string, ok: bool) {
	keep(vm, string_value(s))
	if .Wide not_in s.flags {
		return string_text(s, nil), true
	}
	// It is walked twice, which takes a while if it is long
	for at := 0; at < int(s.length); at += PORTION {
		burn_portion(vm, at, int(s.length), 1) or_return
	}
	size := string_bytes(s)
	if size == 0 {
		return "", true
	}
	bytes := raw_new(vm, u8, size)
	(bytes != nil) or_return
	return string_text(s, bytes[:size], halves), true
}

// 0 if it needs no buffer
string_bytes :: proc "contextless" (s: ^String) -> (count: int) {
	if .Wide in s.flags {
		for at := 0; at < int(s.length); {
			c, units := rune_at(s, at)
			_, size := utf8.encode_rune(c)
			count += size
			at += units
		}
	}
	return
}

@(private)
string_slice :: proc "contextless" (vm: ^VM, s: ^String, from, to: int) -> ^String {
	length := to - from
	if length == int(s.length) {
		return s
	}
	if length <= 0 {
		return as_string(vm.names[.Empty])
	}
	if length == 1 {
		return string_unit(vm, unit_at(s, from))
	}
	is_wide := .Wide in s.flags
	if length < SLICE_LEAST {
		if is_wide { // One that only has ASCII is kept as such, or a number would not be found as a key
			units := wide(s)[from:to]
			has_wide := false
			for unit in units {
				has_wide ||= unit >= 0x80
			}
			if !has_wide {
				part := string_reserve(vm, length, false)
				if part != nil {
					for unit, i in units {
						narrow(part)[i] = u8(unit)
					}
				}
				return part
			}
		}
		part := string_reserve(vm, length, is_wide)
		if part != nil {
			size := 2 if is_wide else 1
			intrinsics.mem_copy_non_overlapping(part.data, rawptr(uintptr(s.data) + uintptr(from * size)), length * size)
		}
		return part
	}
	part := (^String)(block_new(vm, .String, size_of(String)))
	if part != nil {
		part.data = rawptr(uintptr(s.data) + uintptr(from * (2 if is_wide else 1)))
		part.owner = s.owner if s.owner != nil else &s.header
		part.length = u32(length)
		part.flags = s.flags & {.Wide}
	}
	return part
}

string_unit :: proc "contextless" (vm: ^VM, unit: u16) -> ^String {
	if unit < 0x80 {
		return vm.characters[unit]
	}
	s := string_reserve(vm, 1, true)
	if s != nil {
		wide(s)[0] = unit
	}
	return s
}

// Copies characters to where there is room for them, and makes them wider if need be.
@(private)
units_copy :: proc "contextless" (into: rawptr, is_wide: bool, at: int, s: ^String) {
	count := int(s.length)
	if !is_wide {
		intrinsics.mem_copy_non_overlapping(rawptr(uintptr(into) + uintptr(at)), s.data, count)
	} else if .Wide in s.flags {
		intrinsics.mem_copy_non_overlapping(rawptr(uintptr(into) + uintptr(at * 2)), s.data, count * 2)
	} else {
		units := ([^]u16)(into)[at:]
		for i in 0 ..< count {
			units[i] = u16(narrow(s)[i])
		}
	}
}

// What is built by adding to its end again and again is only copied when its block is full, which is then made
// larger by half.
string_join :: proc "contextless" (vm: ^VM, a, b: ^String) -> ^String {
	if a.length == 0 {
		return b
	}
	if b.length == 0 {
		return a
	}
	is_wide := .Wide in a.flags || .Wide in b.flags
	size := 2 if is_wide else 1
	length := int(a.length) + int(b.length)
	owner := a.owner
	if owner != nil && owner.kind == .Raw && is_wide == (.Wide in a.flags) {
		start := uintptr(a.data) - uintptr(owner) - size_of(Header)
		if start + uintptr(int(a.length) * size) == uintptr(owner.extra) &&
		   int(owner.extra) + int(b.length) * size <= (int(owner.size) - 1) * GRANULE {
			s := (^String)(block_new(vm, .String, size_of(String)))
			if s == nil {
				return nil
			}
			units_copy(a.data, is_wide, int(a.length), b)
			owner.extra += u32(int(b.length) * size)
			s.data, s.owner, s.length = a.data, owner, u32(length)
			s.flags = a.flags & {.Wide}
			return s
		}
	}
	if length < SLICE_LEAST * 2 || length > STRING_MOST {
		s := string_reserve(vm, length, is_wide)
		if s != nil {
			units_copy(s.data, is_wide, 0, a)
			units_copy(s.data, is_wide, int(a.length), b)
		}
		return s
	}
	raw := raw_new(vm, u8, (length + length / 2) * size)
	if raw == nil {
		return nil
	}
	units_copy(raw, is_wide, 0, a)
	units_copy(raw, is_wide, int(a.length), b)
	return string_adopt(vm, raw, length, is_wide)
}

@(private)
string_adopt :: proc "contextless" (vm: ^VM, raw: rawptr, length: int, is_wide: bool) -> ^String {
	s := (^String)(block_new(vm, .String, size_of(String)))
	if s != nil {
		s.data, s.owner, s.length = raw, header_of(raw), u32(length)
		s.owner.extra = u32(length * 2 if is_wide else length)
		if is_wide {
			s.flags += {.Wide}
		}
	}
	return s
}

string_equal :: proc "contextless" (vm: ^VM, a, b: ^String) -> bool {
	if a == b {
		return true
	}
	if a.length != b.length || a.atom != nil && b.atom != nil {
		return a.atom == b.atom && a.atom != nil
	}
	return units_equal(vm, a, 0, b)
}

// If b stands in a at that place, which has room for it
@(private)
units_equal :: proc "contextless" (vm: ^VM, a: ^String, at: int, b: ^String) -> bool {
	count := int(b.length)
	if a.flags & {.Wide} == b.flags & {.Wide} {
		vm.fuel -= i64(count >> 8)
		size := 2 if .Wide in a.flags else 1
		return runtime.memory_equal(rawptr(uintptr(a.data) + uintptr(at * size)), b.data, count * size)
	}
	for i in 0 ..< count {
		if unit_at(a, at + i) != unit_at(b, i) {
			vm.fuel -= i64(i >> 5)
			return false
		}
	}
	vm.fuel -= i64(count >> 5)
	return true
}

// By their units, as the language orders them: -1, 0 or 1
// https://262.ecma-international.org/11.0/#sec-abstract-relational-comparison
string_compare :: proc "contextless" (vm: ^VM, a, b: ^String) -> int {
	for i in 0 ..< int(min(a.length, b.length)) {
		x, y := unit_at(a, i), unit_at(b, i)
		if x != y {
			vm.fuel -= i64(i >> 5)
			return -1 if x < y else 1
		}
	}
	vm.fuel -= i64(min(a.length, b.length) >> 5)
	return int(a.length > b.length) - int(a.length < b.length)
}

// Where a string is in another, from there on, or -1. For parts that nearly are there it takes long.
@(private)
string_find :: proc "contextless" (vm: ^VM, text, part: ^String, from: int) -> (at: int, ok: bool) {
	last := int(text.length) - int(part.length)
	if part.length == 0 {
		return from if from <= last else -1, true
	}
	first := unit_at(part, 0)
	for i in from ..= last {
		if unit_at(text, i) == first {
			if units_equal(vm, text, i, part) {
				return i, burn(vm, (i - from) & 0xFFFF >> 5)
			}
			burn(vm, 1) or_return
		}
		if (i - from) & 0xFFFF == 0xFFFF {
			burn(vm, 1 << 11) or_return
		}
	}
	return -1, burn(vm, max(last - from, 0) & 0xFFFF >> 5)
}

@(private)
string_hash :: proc "contextless" (s: ^String) -> u32 {
	if s.hash == 0 { // FNV-1a, but over units
		hash := checksum.FNV32
		if .Wide in s.flags {
			for unit in wide(s)[:s.length] {
				hash = (hash ~ u32(unit)) * checksum.FNV32_PRIME
			}
		} else {
			for unit in narrow(s)[:s.length] {
				hash = (hash ~ u32(unit)) * checksum.FNV32_PRIME
			}
		}
		s.hash = max(hash, 1)
	}
	return s.hash
}

// The one string with this text that is used as a key. Nil if there is no memory.
@(private)
string_atom :: proc "contextless" (vm: ^VM, s: ^String) -> ^String {
	if s.atom != nil {
		return s.atom
	}
	hash := string_hash(s)
	vm.fuel -= i64(s.length >> 4)
	if (vm.atom_count + 1) * 4 > vm.atom_capacity * 3 && !atoms_grow(vm) {
		return nil
	}
	mask := vm.atom_capacity - 1
	free := -1
	for at := hash & mask;; at = (at + 1) & mask {
		found := vm.atoms[at]
		if found == nil {
			if free < 0 {
				free = int(at)
				vm.atom_count += 1
			}
			vm.atoms[free] = s
			s.atom = s
			return s
		}
		if uintptr(found) == ATOM_DELETED {
			if free < 0 {
				free = int(at)
			}
		} else if found.hash == hash && found.length == s.length && units_equal(vm, found, 0, s) {
			s.atom = found
			return found
		}
	}
}

// The atom of a text of a script. Most were there before, so a string is only made if there is none.
@(private)
atom_new :: proc "contextless" (vm: ^VM, text: string, halves := false) -> ^String {
	if is_ascii(text) && vm.atom_capacity > 0 {
		s := String{data = raw_data(text), length = u32(len(text))}
		hash := string_hash(&s)
		mask := vm.atom_capacity - 1
		for at := hash & mask; vm.atoms[at] != nil; at = (at + 1) & mask {
			found := vm.atoms[at]
			if uintptr(found) != ATOM_DELETED && found.hash == hash && found.length == s.length && units_equal(vm, found, 0, &s) {
				vm.fuel -= i64(s.length >> 4)
				return found
			}
		}
	}
	s := string_new(vm, text, halves)
	return string_atom(vm, s) if s != nil else nil
}

@(private="file")
atoms_grow :: proc "contextless" (vm: ^VM) -> bool {
	live := u32(0)
	for i in 0 ..< vm.atom_capacity {
		live += u32(uintptr(vm.atoms[i]) > ATOM_DELETED)
	}
	capacity := max(vm.atom_capacity, 1024)
	for live * 2 >= capacity {
		capacity *= 2
	}
	table := raw_new(vm, ^String, int(capacity)) // may collect, and take some out of the old one
	if table == nil {
		return false
	}
	count := u32(0)
	for i in 0 ..< vm.atom_capacity {
		s := vm.atoms[i]
		if uintptr(s) <= ATOM_DELETED {
			continue
		}
		at := s.hash & (capacity - 1)
		for table[at] != nil {
			at = (at + 1) & (capacity - 1)
		}
		table[at] = s
		count += 1
	}
	raw_free(vm, vm.atoms)
	vm.atoms, vm.atom_capacity, vm.atom_count = table, capacity, count
	return true
}

// A key from a text of the host or of the program itself
key_of :: proc "contextless" (vm: ^VM, text: string) -> (key: Value, ok: bool) {
	s := string_new(vm, text)
	if s == nil {
		return
	}
	return key_from_string(vm, s)
}

/*
Every key is in one form, so that two are the same if their bits are: an Int for the names of items, which are the whole
numbers from 0 to 2^31 - 1 in their shortest form, an atom for any other string, or a Symbol.
https://262.ecma-international.org/11.0/#sec-object-type
*/
@(private)
key_from_string :: proc "contextless" (vm: ^VM, s: ^String) -> (key: Value, ok: bool) {
	if s.length > 0 && s.length <= 10 && .Wide not_in s.flags && narrow(s)[0] <= '9' && narrow(s)[0] >= '0' {
		if number, is_whole := strconv.parse_u64(string(narrow(s)[:s.length])); is_whole {
			if number < 1 << 31 && (narrow(s)[0] != '0' || s.length == 1) {
				return int_value(i32(number)), true
			}
		}
	}
	atom := string_atom(vm, s)
	return string_value(atom), atom != nil
}

// -- Building --

// Text of a length that is not known before
@(private)
Builder :: struct {
	vm:       ^VM,
	raw:      rawptr,
	temp:     int, // where it is noted, so that it stays while it grows
	count:    int, // characters
	capacity: int, // bytes
	is_wide:  bool,
	failed:   bool,
}

@(private)
builder :: proc "contextless" (vm: ^VM, bytes := 48) -> Builder {
	b := Builder{vm = vm, temp = vm.temps_count, capacity = bytes}
	b.raw = raw_new(vm, u8, bytes)
	b.failed = b.raw == nil
	return b
}

// Room for so many more characters, wide ones if any is
@(private="file")
builder_room :: proc "contextless" (b: ^Builder, count: int, is_wide: bool) -> bool {
	if b.failed {
		return false
	}
	becomes_wide := b.is_wide || is_wide
	need := (b.count + count) * (2 if becomes_wide else 1)
	if need <= b.capacity && becomes_wide == b.is_wide {
		return true
	}
	if b.vm == nil { // It writes to memory that is not of a VM, and that is all there is.
		b.failed = true
		return false
	}
	if b.count + count > STRING_MOST {
		throw_range(b.vm, "Invalid string length")
		b.failed = true
		return false
	}
	capacity := max(need + need / 2, b.capacity)
	raw := raw_new(b.vm, u8, capacity)
	if raw == nil {
		b.failed = true
		return false
	}
	old := String{data = b.raw, length = u32(b.count), flags = {.Wide} if b.is_wide else {}}
	units_copy(raw, becomes_wide, 0, &old)
	raw_free(b.vm, b.raw)
	if b.temp < TEMPS_MOST {
		b.vm.temps[b.temp] = header_of(raw)
	}
	b.raw, b.capacity, b.is_wide = raw, capacity, becomes_wide
	return true
}

@(private)
put_unit :: proc "contextless" (b: ^Builder, unit: u16) {
	if !builder_room(b, 1, unit >= 0x80) {
		return
	}
	if b.is_wide {
		([^]u16)(b.raw)[b.count] = unit
	} else {
		([^]u8)(b.raw)[b.count] = u8(unit)
	}
	b.count += 1
}

@(private)
put_rune :: proc "contextless" (b: ^Builder, c: rune) {
	units: [2]u16
	for i in 0 ..< units_put(&units[0], c) {
		put_unit(b, units[i])
	}
}

@(private)
put_string :: proc "contextless" (b: ^Builder, s: ^String) {
	if builder_room(b, int(s.length), .Wide in s.flags) {
		units_copy(b.raw, b.is_wide, b.count, s)
		b.count += int(s.length)
	}
}

@(private)
put_part :: proc "contextless" (b: ^Builder, s: ^String, from, to: int) {
	if to > from {
		is_wide := .Wide in s.flags
		part := String{data = rawptr(uintptr(s.data) + uintptr(from * (2 if is_wide else 1))), length = u32(to - from)}
		part.flags = s.flags & {.Wide}
		put_string(b, &part)
	}
}

// Only ASCII, all of it at once
@(private)
put_narrow :: proc "contextless" (b: ^Builder, text: string) {
	s := String{data = raw_data(text), length = u32(len(text))}
	put_string(b, &s)
}

// In UTF-8
@(private)
put_text :: proc "contextless" (b: ^Builder, text: string, halves := false) {
	for rest := text; rest != ""; {
		put_rune(b, rune_next(&rest, halves))
	}
}

@(private)
builder_done :: proc "contextless" (b: ^Builder) -> (v: Value, ok: bool) {
	if b.failed {
		return
	}
	s: ^String
	if b.count == 0 {
		s = as_string(b.vm.names[.Empty])
	} else {
		s = string_adopt(b.vm, b.raw, b.count, b.is_wide)
	}
	return string_value(s), s != nil
}