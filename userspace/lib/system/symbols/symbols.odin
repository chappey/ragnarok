#+vet !unused-procedures
/*
The names of the procedures of a program, by where each begins, so that a crash can be told in words. meta/ makes a table
for each program, as release builds have nothing else that knows them. Nothing in a table is trusted. Services 92
*/
// [doc:services/92#92]
package symbols

PROGRAM_BASE  :: 0x4000_0000_0000 // where every program is, as meta/ links them
NAME_BYTES    :: 160 // our choice: longer ones are cut
MAGIC         :: "names 1\n"
HEADER_BYTES  :: len(MAGIC) + 4 // and behind it where the code ends, as a u32

/*
Behind the header stands for each procedure, in the order of their places: how far it begins behind the one before, how many
bytes its name has in common with that of the one before, how many more there are, and those. Numbers are unsigned
LEB128, as in modules of WebAssembly. Neighbors are often of one package, so names take little more than half of their room.
*/
Table :: struct {
	bytes: []u8,
	end:   u32, // of the code
}

open :: proc "contextless" (bytes: []u8) -> (t: Table, ok: bool) {
	if len(bytes) < HEADER_BYTES || string(bytes[:len(MAGIC)]) != MAGIC {
		return
	}
	for i in 0 ..< 4 {
		t.end |= u32(bytes[len(MAGIC) + i]) << uint(i * 8)
	}
	t.bytes = bytes[HEADER_BYTES:]
	return t, true
}

// The procedure that a place in the image belongs to, and how far into it that is. The name is in the buffer.
find :: proc "contextless" (t: Table, at: u64, buffer: ^[NAME_BYTES]u8) -> (name: string, into: u32, ok: bool) {
	if at >= u64(t.end) {
		return
	}
	next: [NAME_BYTES]u8
	begin, length := u64(0), 0
	for i := 0; i < len(t.bytes); {
		step := number_take(t.bytes, &i) or_return
		same := number_take(t.bytes, &i) or_return
		more := number_take(t.bytes, &i) or_return
		if int(same) > length || int(same) + int(more) > NAME_BYTES || int(more) > len(t.bytes) - i {
			return "", 0, false
		}
		if begin + u64(step) > at {
			break
		}
		begin += u64(step)
		length = int(same) + copy(next[same:], t.bytes[i:][:more])
		i += int(more)
		ok = true
	}
	return string(buffer[:copy(buffer[:], next[:length])]), u32(at - begin), ok
}

@(private)
number_take :: proc "contextless" (bytes: []u8, at: ^int) -> (value: u32, ok: bool) {
	for shift := uint(0); shift < 28 && at^ < len(bytes); shift += 7 {
		b := bytes[at^]
		at^ += 1
		value |= u32(b & 0x7F) << shift
		if b < 0x80 {
			return value, true
		}
	}
	return
}

// -- Making one --

Writer :: struct {
	into:   []u8,
	count:  int,
	last:   [NAME_BYTES]u8,
	length: int,
	at:     u32,
}

// Each procedure needs at most this much.
ENTRY_BYTES :: 4 + 2 + 2 + NAME_BYTES

begin :: proc "contextless" (w: ^Writer, into: []u8, code_end: u32) {
	w^ = {into = into, count = copy(into, MAGIC)}
	for i in 0 ..< uint(4) {
		into[w.count] = u8(code_end >> (i * 8))
		w.count += 1
	}
}

// The places have to rise. False if there is no room.
add :: proc "contextless" (w: ^Writer, full: string, at: u32) -> bool {
	if len(w.into) - w.count < ENTRY_BYTES || at < w.at {
		return false
	}
	name := full[:min(len(full), NAME_BYTES)]
	same := 0
	for same < min(len(name), w.length) && name[same] == w.last[same] {
		same += 1
	}
	number_put(w, at - w.at)
	number_put(w, u32(same))
	number_put(w, u32(len(name) - same))
	w.count += copy(w.into[w.count:], name[same:])
	w.length, w.at = copy(w.last[:], name), at
	return true
}

@(private)
number_put :: proc "contextless" (w: ^Writer, value: u32) {
	value := value
	for {
		w.into[w.count] = u8(value & 0x7F) | (0x80 if value >= 0x80 else 0)
		w.count += 1
		value >>= 7
		if value == 0 {
			return
		}
	}
}
