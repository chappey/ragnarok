package doom

import "lib:ipc"

/*
A WAD: a header, lumps of bytes, and a directory that says where each of them is and what it is called. All of it
is in memory, and nobody promises that it is a good one. The Unofficial DOOM Specs 1.666, chapter 2:
https://www.gamers.org/dEngine/doom/spec/uds.1666.txt
*/

Name :: distinct [8]u8 // in capitals, with zeroes behind

Wad_Header :: struct #packed {
	magic:     [4]u8, // IWAD, or PWAD for one that only changes another
	count:     i32le, // of the lumps
	directory: i32le, // where it begins
}
#assert(size_of(Wad_Header) == 12)

Wad_Entry :: struct #packed {
	at, size: i32le,
	name:     Name,
}
#assert(size_of(Wad_Entry) == 16)

Lump :: struct {
	name:  Name,
	bytes: []u8, // empty for a mark, such as the name of a level in front of its lumps
}

Wad :: struct {
	lumps: []Lump, // in the order of the directory, which has a meaning
}

// Takes the directory apart, once. `wrong` says what is the matter with it.
wad_open :: proc "contextless" (wad: ^Wad, bytes: []u8) -> (wrong: string) {
	if len(bytes) < size_of(Wad_Header) {
		return "This is not a WAD"
	}
	header := (^Wad_Header)(raw_data(bytes))^
	switch string(header.magic[:]) {
	case "IWAD":
	case "PWAD": return "This WAD only changes another one, which does not work yet"
	case:        return "This is not a WAD"
	}
	at, count := int(header.directory), int(header.count)
	if at < 0 || count <= 0 || at > len(bytes) || count > (len(bytes) - at) / size_of(Wad_Entry) {
		return "The WAD is cut off: its directory is not all there"
	}
	entries := ([^]Wad_Entry)(raw_data(bytes[at:]))[:count]
	wad.lumps = ([^]Lump)(ipc.memory_new(count * size_of(Lump)))[:count]
	for entry, i in entries {
		from, size := int(entry.at), int(entry.size)
		lump := &wad.lumps[i]
		lump.name = name_clean(entry.name)
		if size == 0 {
			continue // where it is means nothing then
		}
		if from < 0 || size < 0 || from > len(bytes) || size > len(bytes) - from {
			return "The WAD is damaged: a lump is not all inside of it"
		}
		lump.bytes = bytes[from:][:size]
	}
	return ""
}

// The last one of that name, as others with it can only have been put there to replace it. The lumps of a level
// are not found like this: every level has the same.
lump_find :: proc "contextless" (wad: ^Wad, name: string) -> (lump: ^Lump, ok: bool) {
	wanted: Name
	copy(wanted[:], name)
	wanted = name_clean(wanted)
	#reverse for &other in wad.lumps {
		if other.name == wanted {
			return &other, true
		}
	}
	return
}

// A lump as a table of what it consists of, without a rest that is too small. It can begin anywhere, so T must be
// one that can too.
lump_table :: proc "contextless" (lump: ^Lump, $T: typeid) -> []T where align_of(T) == 1 {
	return ([^]T)(raw_data(lump.bytes))[:len(lump.bytes) / size_of(T)]
}

// Some have small letters, and some have something behind the first zero.
name_clean :: proc "contextless" (name: Name) -> (clean: Name) {
	for c, i in name {
		if c == 0 {
			break
		}
		clean[i] = c - 32 if c >= 'a' && c <= 'z' else c
	}
	return
}
