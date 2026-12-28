package js

/*
Which names there are, for the parser and the compiler. Nearly all functions have a few, which are compared one after the other.
But a script can have as many as it likes, and nobody can stop it while it is compiled. So what is more than a few is found by
its hash. A name is an atom or a small number, so equal ones are the same bits.
*/

FEW_NAMES :: 16 // our choice

@(private)
Name_Entry :: struct {
	name: Value, // NO_NAME: free
	at:   int,
}

@(private)
Name_Map :: struct {
	entries: [^]Name_Entry,
	size:    u32, // 0, or a power of two
	count:   u32,
}

@(private="file")
NO_NAME :: Value(0) // the number 0, which is no name

// Its entry, or the free one that is for it. There always is one.
@(private="file")
name_entry :: proc "contextless" (vm: ^VM, m: ^Name_Map, name: Value) -> ^Name_Entry {
	mask := u64(m.size - 1)
	at := (u64(name) * 0x9E37_79B9_7F4A_7C15) >> 32 & mask
	steps := 0
	for m.entries[at].name != name && m.entries[at].name != NO_NAME {
		at = (at + 1) & mask
		steps += 1
	}
	vm.fuel -= i64(1 + steps >> 4) // There are many steps if somebody has chosen the names for that.
	return &m.entries[at]
}

// Where the number of the name is, or nil
@(private)
name_at :: proc "contextless" (vm: ^VM, m: ^Name_Map, name: Value) -> ^int {
	if m.size == 0 {
		return nil
	}
	entry := name_entry(vm, m, name)
	return &entry.at if entry.name == name else nil
}

// Adds the name if it is not there. The number of a new one is -1, which counts as not there once more names come. nil if there
// is no memory.
@(private)
name_add :: proc "contextless" (vm: ^VM, m: ^Name_Map, name: Value) -> (at: ^int) {
	if m.count >= m.size >> 1 {
		size := max(m.size * 2, FEW_NAMES * 4)
		entries := raw_new(vm, Name_Entry, int(size))
		if entries == nil || !burn(vm, int(size) >> 3) {
			return nil
		}
		for &entry in entries[:size] {
			entry.name = NO_NAME
		}
		before := m^
		m^ = {entries, size, 0}
		for entry in before.entries[:before.size] {
			if entry.name != NO_NAME && entry.at >= 0 {
				name_entry(vm, m, entry.name)^ = entry
				m.count += 1
			}
		}
		raw_free(vm, before.entries)
	}
	entry := name_entry(vm, m, name)
	if entry.name == NO_NAME {
		entry^ = {name, -1}
		m.count += 1
	}
	return &entry.at
}

@(private)
names_free :: proc "contextless" (vm: ^VM, m: ^Name_Map) {
	raw_free(vm, m.entries)
	m^ = {}
}

// Names without a number, of which most have only a few
@(private)
Name_Set :: struct {
	few:   [FEW_NAMES]Value,
	from:  [FEW_NAMES]u32, // where in the source it is
	count: int, // of those
	more:  Name_Map,
}

@(private)
set_has :: proc "contextless" (vm: ^VM, s: ^Name_Set, name: Value) -> (from: u32, has: bool) {
	for few, i in s.few[:s.count] {
		if few == name {
			return s.from[i], true
		}
	}
	at := name_at(vm, &s.more, name)
	return u32(at^) if at != nil else 0, at != nil
}

// False if there is no memory.
@(private)
set_add :: proc "contextless" (vm: ^VM, s: ^Name_Set, name: Value, from: u32 = 0) -> bool {
	if s.count < len(s.few) {
		s.few[s.count], s.from[s.count] = name, from
		s.count += 1
		return true
	}
	at := name_add(vm, &s.more, name)
	if at != nil {
		at^ = int(from)
	}
	return at != nil
}