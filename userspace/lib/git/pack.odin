#+vet !unused-procedures
package git

import "lib:compress/inflate"

/*
Packs: many objects in one file, with an index beside it that is sorted by their names. Most of them are kept
as what they have different from another one. gitformat-pack(5)
*/

Pack :: struct {
	name:       [64]u8, // without its ending: git's own names have 45
	name_count: int,
	count:      u32, // of objects
	fan:        [256]u32, // how many of them have a first byte that is not above this one
	is_checked: bool, // these two are known, and its header was right
}

@(private)
FAN_AT :: 8 // behind the magic number and the version
@(private)
NAMES_AT :: FAN_AT + 256 * 4

// One delta on the way to an object
@(private)
Step :: struct {
	at:   u64, // its compressed bytes in the pack
	size: u64, // when unpacked
}

@(private)
Entry :: struct {
	type: u8, // as in the pack
	size: u64, // of the object or the delta, when unpacked
	at:   u64, // where the compressed bytes begin
	back: u64, // for OFS_DELTA: how far before this is what it is made from
	base: Id, // for REF_DELTA: the name of that
}

@(private)
OFS_DELTA :: 6
@(private)
REF_DELTA :: 7

// Finds the names of all packs.
@(private)
packs_open :: proc "contextless" (s: ^Store) -> Error {
	at: u64
	for {
		found, more, error := s.host.list(DIR + "/objects/pack", &at)
		if error == .Missing || (error == .None && !more) {
			return .None
		}
		if error != .None {
			return error
		}
		n := len(found.name) - len(".idx")
		if n <= 0 || n > len(s.packs[0].name) || found.name[n:] != ".idx" || found.is_folder || !is_path(found.name) {
			continue
		}
		if s.pack_count == PACKS_MOST {
			return .Too_Many
		}
		p := &s.packs[s.pack_count]
		p.name_count = copy(p.name[:], found.name[:n])
		s.pack_count += 1
	}
}

// Reads the first part of an index, before anything is looked for in it.
@(private)
pack_begin :: proc "contextless" (s: ^Store, number: int) -> Error {
	p := &s.packs[number]
	if p.is_checked {
		return .None
	}
	head: [NAMES_AT]u8
	path: [PATH_BYTES_MOST]u8
	if count := s.host.load(pack_path(p, ".idx", &path), 0, head[:]) or_return; count < len(head) {
		return .Damaged
	}
	if string(head[:4]) != "\xFFtOc" || big_u32(head[4:]) != 2 { // the first version, which git does not write any more
		s.pack_skipped, p.is_checked = true, true
		return .None
	}
	last := u32(0)
	for &f, i in p.fan {
		f = big_u32(head[FAN_AT + 4 * i:])
		if f < last {
			return .Damaged
		}
		last = f
	}
	if count := s.host.load(pack_path(p, ".pack", &path), 0, head[:12]) or_return; count < 12 {
		return .Damaged
	}
	version := big_u32(head[4:])
	if string(head[:4]) != "PACK" || version < 2 || version > 3 || big_u32(head[8:]) != last {
		return .Damaged
	}
	p.count, p.is_checked = last, true
	s.object_count += u64(last)
	return .None
}

@(private)
packs_begin :: proc "contextless" (s: ^Store) -> Error {
	for i in 0 ..< s.pack_count {
		pack_begin(s, i) or_return
	}
	return .None
}

@(private)
pack_path :: proc "contextless" (p: ^Pack, ending: string, path: ^[PATH_BYTES_MOST]u8) -> string {
	n := copy(path[:], DIR + "/objects/pack/")
	n += copy(path[n:], p.name[:p.name_count])
	n += copy(path[n:], ending)
	return string(path[:n])
}

// The bytes of a pack or its index from a place to the end of the chunk that this is in, and none behind the end of the
// file. They stay until many other chunks were read.
@(private)
chunk_at :: proc "contextless" (s: ^Store, file: u32, offset: u64) -> (bytes: []u8, error: Error) {
	block := offset / CHUNK_BYTES
	from := int(offset % CHUNK_BYTES)
	s.clock += 1
	c, number := &s.chunks[0], 0 // the one that was used longest ago
	for &other, i in s.chunks {
		if other.used > 0 && other.file == file && other.block == block {
			other.used = s.clock
			return other.bytes[min(from, len(other.bytes)):], .None
		}
		if other.used < c.used {
			c, number = &other, i
		}
	}
	if s.chunk_memory == nil {
		s.chunk_memory = take(s, CHUNKS * CHUNK_BYTES) or_return
	}
	room := s.chunk_memory[number * CHUNK_BYTES:][:CHUNK_BYTES]
	c.used = 0
	path: [PATH_BYTES_MOST]u8
	count := s.host.load(pack_path(&s.packs[file / 2], ".idx" if file & 1 == 1 else ".pack", &path), block * CHUNK_BYTES, room) or_return
	c^ = {room[:count], file, block, s.clock}
	return c.bytes[min(from, count):], .None
}

// -- The index --

@(private)
index_read :: proc "contextless" (s: ^Store, number: int, offset: u64, into: []u8) -> Error {
	for done := 0; done < len(into); {
		bytes := chunk_at(s, u32(2 * number + 1), offset + u64(done)) or_return
		if len(bytes) == 0 {
			return .Damaged
		}
		done += copy(into[done:], bytes)
	}
	return .None
}

@(private)
index_id :: proc "contextless" (s: ^Store, number: int, at: u32) -> (id: Id, error: Error) {
	error = index_read(s, number, NAMES_AT + u64(at) * ID_BYTES, id[:])
	return
}

// The first object of a pack whose name is not below this one.
@(private)
index_find :: proc "contextless" (s: ^Store, number: int, id: ^Id) -> (at: u32, error: Error) {
	p := &s.packs[number]
	low := p.fan[id[0] - 1] if id[0] > 0 else 0
	high := p.fan[id[0]]
	for low < high {
		middle := low + (high - low) / 2
		other := index_id(s, number, middle) or_return
		if compare_bytes(string(other[:]), string(id[:])) < 0 {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low, .None
}

// Where an object begins in its pack.
@(private)
index_offset :: proc "contextless" (s: ^Store, number: int, at: u32) -> (offset: u64, error: Error) {
	count := u64(s.packs[number].count)
	table := NAMES_AT + count * (ID_BYTES + 4) // behind the names and their CRC-32
	b: [8]u8
	index_read(s, number, table + u64(at) * 4, b[:4]) or_return
	value := big_u32(b[:])
	if value & (1 << 31) == 0 {
		return u64(value), .None
	}
	index_read(s, number, table + count * 4 + u64(value &~ (1 << 31)) * 8, b[:]) or_return
	return u64(big_u32(b[:])) << 32 | u64(big_u32(b[4:])), .None
}

@(private)
pack_find :: proc "contextless" (s: ^Store, number: int, id: ^Id) -> (offset: u64, found: bool, error: Error) {
	pack_begin(s, number) or_return
	at := index_find(s, number, id) or_return
	if at >= s.packs[number].count {
		return
	}
	if other := index_id(s, number, at) or_return; other != id^ {
		return
	}
	offset = index_offset(s, number, at) or_return
	return offset, true, .None
}

// -- Objects in a pack --

// The bytes of a pack, one by one
@(private)
Bytes :: struct {
	s:     ^Store,
	file:  u32,
	at:    u64,
	error: Error,
}

@(private)
byte_next :: proc "contextless" (b: ^Bytes) -> u8 {
	bytes, error := chunk_at(b.s, b.file, b.at)
	if error != .None || len(bytes) == 0 {
		b.error = error if error != .None else .Damaged
		return 0
	}
	b.at += 1
	return bytes[0]
}

@(private)
entry_read :: proc "contextless" (s: ^Store, number: int, offset: u64) -> (e: Entry, error: Error) {
	b := Bytes{s = s, file = u32(2 * number), at = offset}
	c := byte_next(&b)
	e.type, e.size = c >> 4 & 7, u64(c & 15)
	for shift := uint(4); c & 0x80 != 0; shift += 7 {
		if shift > 53 {
			return e, .Damaged
		}
		c = byte_next(&b)
		e.size |= u64(c & 0x7F) << shift
	}
	switch e.type {
	case 1 ..= 4:
	case OFS_DELTA:
		c = byte_next(&b)
		e.back = u64(c & 0x7F)
		for c & 0x80 != 0 {
			if e.back >= 1 << 54 {
				return e, .Damaged
			}
			c = byte_next(&b)
			e.back = (e.back + 1) << 7 | u64(c & 0x7F)
		}
	case REF_DELTA:
		for &v in e.base {
			v = byte_next(&b)
		}
	case:
		return e, b.error if b.error != .None else .Damaged
	}
	e.at = b.at
	return e, b.error
}

@(private)
WORK_BYTES_MOST :: 4 << 30 // our choice, for one object: some seconds, as each of many deltas can make much out of little

// Puts an object together: first the one that is whole, and then one delta after the other, each of which says how to
// make the next out of the last.
@(private)
pack_read :: proc "contextless" (s: ^Store, number: int, from: u64) -> (kind: Kind, data: []u8, error: Error) {
	offset := from
	depth := 0
	e: Entry
	for {
		e = entry_read(s, number, offset) or_return
		if e.type <= 4 {
			break
		}
		if depth == DEEP_MOST {
			return .None, nil, .Too_Deep
		}
		s.chain[depth] = {at = e.at, size = e.size}
		depth += 1
		if e.type == OFS_DELTA {
			if e.back == 0 || e.back > offset {
				return .None, nil, .Damaged
			}
			offset -= e.back
		} else { // a pack on a disk has all that its objects are made from
			found: bool
			if offset, found = pack_find(s, number, &e.base) or_return; !found {
				return .None, nil, .Damaged
			}
		}
	}
	data = room_fit(s, 0, e.size) or_return
	pack_inflate_begin(s, number, e.at, e.size)
	count := 0
	for chunk in inflate.decode_next(&s.inflater.decoder) {
		count += copy(data[count:], chunk)
	}
	inflate_check(s, e.size) or_return
	work := 0
	#reverse for step, i in s.chain[:depth] {
		data = delta_apply(s, number, step, data, (depth - i) & 1) or_return
		if work += len(data); work > WORK_BYTES_MOST {
			return .None, nil, .Too_Large
		}
	}
	return Kind(e.type), data, .None
}

// Makes an object in one of the two rooms out of `base`, which is in the other one.
@(private)
delta_apply :: proc "contextless" (s: ^Store, number: int, step: Step, base: []u8, side: int) -> (data: []u8, error: Error) {
	if step.size > OBJECT_BYTES_MOST {
		return nil, .Too_Large
	}
	pack_inflate_begin(s, number, step.at, step.size)
	d := Delta{decoder = &s.inflater.decoder}
	before := delta_size(&d)
	size := delta_size(&d)
	if d.is_over || before != u64(len(base)) {
		return nil, s.inflater.error if s.inflater.error != .None else .Damaged
	}
	data = room_fit(s, side, size) or_return
	count := 0
	for {
		c := delta_byte(&d)
		if d.is_over {
			break
		}
		if c & 0x80 == 0 { // bytes that come with it. None of them is for later versions
			left := int(c)
			if left == 0 || left > len(data) - count {
				return nil, .Damaged
			}
			for left > 0 {
				if d.at == len(d.chunk) && !delta_more(&d) {
					return nil, s.inflater.error if s.inflater.error != .None else .Damaged
				}
				part := copy(data[count:count + left], d.chunk[d.at:])
				d.at, count, left = d.at + part, count + part, left - part
			}
			continue
		}
		offset, bytes := 0, 0 // of each only the bytes that are not 0
		for i in uint(0) ..< 7 {
			if c & (1 << i) == 0 {
				continue
			}
			if value := int(delta_byte(&d)); i < 4 {
				offset |= value << (8 * i)
			} else {
				bytes |= value << (8 * (i - 4))
			}
		}
		bytes = 0x10000 if bytes == 0 else bytes
		if d.is_over || offset + bytes > len(base) || bytes > len(data) - count {
			return nil, s.inflater.error if s.inflater.error != .None else .Damaged
		}
		count += copy(data[count:], base[offset:offset + bytes])
	}
	inflate_check(s, step.size) or_return
	return data, .None if count == len(data) else .Damaged
}

// The bytes of a delta, as they are unpacked
@(private)
Delta :: struct {
	decoder: ^inflate.Decoder,
	chunk:   []u8,
	at:      int,
	is_over: bool, // more was wanted than there is
}

@(private)
delta_more :: proc "contextless" (d: ^Delta) -> bool {
	ok: bool
	d.chunk, ok = inflate.decode_next(d.decoder)
	d.at = 0
	d.is_over |= !ok
	return ok
}

@(private)
delta_byte :: #force_inline proc "contextless" (d: ^Delta) -> u8 {
	if d.at == len(d.chunk) && !delta_more(d) {
		return 0
	}
	d.at += 1
	return d.chunk[d.at - 1]
}

// Seven bits at a time, the least first.
@(private)
delta_size :: proc "contextless" (d: ^Delta) -> (size: u64) {
	for shift := uint(0); shift < 63; shift += 7 {
		c := delta_byte(d)
		size |= u64(c & 0x7F) << shift
		if c & 0x80 == 0 {
			return
		}
	}
	d.is_over = true
	return
}

// -- Unpacking --

@(private)
Inflater :: struct {
	decoder:    inflate.Decoder,
	store:      ^Store,
	file:       u32, // as in Chunk
	at:         u64,
	input:      [16 * 1024]u8, // of a loose object
	path:       [80]u8, // of that
	path_count: int,
	error:      Error, // of the disk
}

@(private)
pack_inflate_begin :: proc "contextless" (s: ^Store, number: int, at, size: u64) {
	f := &s.inflater
	f.store, f.file, f.at, f.error = s, u32(2 * number), at, .None
	inflate.decode_begin(&f.decoder, .Zlib, nil, int(size), pack_more, f)
}

@(private)
pack_more :: proc "contextless" (user_ptr: rawptr) -> []u8 {
	f := (^Inflater)(user_ptr)
	bytes, error := chunk_at(f.store, f.file, f.at)
	if error != .None {
		f.error = error
		return nil
	}
	f.at += u64(len(bytes))
	return bytes
}

// Whether it all came, and as much as it should be.
@(private)
inflate_check :: proc "contextless" (s: ^Store, size: u64) -> Error {
	f := &s.inflater
	if f.error != .None {
		return f.error
	}
	return .None if f.decoder.error == .None && u64(f.decoder.written) == size else .Damaged
}

// One of the two rooms with as many bytes as an object has. What was in it is lost.
@(private)
room_fit :: proc "contextless" (s: ^Store, side: int, size: u64) -> (room: []u8, error: Error) {
	if size > OBJECT_BYTES_MOST {
		return nil, .Too_Large
	}
	r := &s.rooms[side]
	if r^ == nil || u64(len(r)) < size {
		if r^ != nil {
			s.host.give(r^)
			r^ = nil
		}
		r^ = take(s, min(max(int(size) * 3 / 2, 1 << 20), OBJECT_BYTES_MOST)) or_return
	}
	return r[:size], .None
}
