#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:sys"

/*
Streams of bytes between programs. A tool reads one pipe and writes another, and has nothing else: no
path, no disk, no other tool. Services 7
*/

PIPE_BYTES       :: 64 * 1024
TITLE_BYTES_MOST :: 1100 // a path with its partition

/*
One file after another. The writer names a file, writes it and says that it ended; it begins the next
one only once the reader has left this one. Counts of bytes only rise, and a byte is at its count
modulo PIPE_BYTES. Each side only ever writes its own half.
*/
Pipe :: struct #align (4096) {
	// By the writer
	written:    u64,
	file:       u32, // number of the current file, from 1
	ended:      u32, // number of the last one that is complete
	last:       b32, // no more follow
	name_count: u32,
	names:      b32, // there can be several files, so output says which
	name:       [TITLE_BYTES_MOST]u8,
	raw:        b32, // what is written is for a screen of `columns` and `rows` that it has for itself. See tool.screen_take
	// By the reader
	read:       u64,
	left:       u32, // number of the last file it is done with, complete or not
	quit:       b32, // it wants nothing more
	columns, rows: u32, // of the screen that it could lend, or 0
	data:       Pipe_Data,
}
#assert(offset_of(Pipe, data) == 4096)

Pipe_Data :: struct #align (4096) {
	bytes: [PIPE_BYTES]u8,
}

// One side of a pipe, as its message brought it.
Pipe_End :: struct {
	pipe:   ^Pipe, // nil: there is none
	peer:   sys.Handle,
	region: sys.Handle,
	// Our own, as the other side can write what it likes there
	count:  u64, // bytes put in, or taken out
	file:   u32, // the one that is being written
}

pipe_open :: proc "contextless" (end: ^Pipe_End, m: ^Message) {
	pipe_close(end)
	end^ = {pipe = connect(Pipe, m), peer = m.peer, region = m.region}
}

pipe_close :: proc "contextless" (end: ^Pipe_End) {
	if end.pipe != nil {
		sys.region_unmap(end.pipe, size_of(Pipe) / sys.PAGE_BYTES)
	}
	sys.handle_close(end.region)
	sys.handle_close(end.peer)
	end^ = {}
}

// What there is to read, up to the end of the ring. Not ok if the writer miscounts.
pipe_look :: proc "contextless" (end: ^Pipe_End) -> (data: []u8, ok: bool) {
	ready := intrinsics.atomic_load(&end.pipe.written) - end.count
	if ready > PIPE_BYTES {
		return
	}
	at := int(end.count % PIPE_BYTES)
	return end.pipe.data.bytes[at:min(at + int(ready), PIPE_BYTES)], true
}

// Gives back the first bytes of that.
pipe_take :: proc "contextless" (end: ^Pipe_End, count: int) {
	end.count += u64(count)
	intrinsics.atomic_store(&end.pipe.read, end.count)
	sys.event_raise(end.peer)
}

// Begins another file, once the reader is done with the one before. False if it wants no more.
pipe_file :: proc "contextless" (end: ^Pipe_End, name: string) -> bool {
	p := end.pipe
	for intrinsics.atomic_load(&p.left) < end.file {
		if intrinsics.atomic_load(&p.quit) {
			return false
		}
		wake_wait()
	}
	end.count = intrinsics.atomic_load(&p.read) // what it did not read of that one is dropped
	p.written = end.count
	p.name_count = u32(copy(p.name[:], name))
	end.file += 1
	intrinsics.atomic_store(&p.file, end.file)
	sys.event_raise(end.peer)
	return true
}

// Adds as much to the file as there is room for. Not ok if nobody wants more of it.
pipe_put :: proc "contextless" (end: ^Pipe_End, data: []u8) -> (count: int, ok: bool) {
	p := end.pipe
	used := end.count - intrinsics.atomic_load(&p.read)
	if intrinsics.atomic_load(&p.quit) || intrinsics.atomic_load(&p.left) >= end.file || used > PIPE_BYTES {
		return
	}
	for used < PIPE_BYTES && count < len(data) {
		at := int(end.count % PIPE_BYTES)
		n := copy(p.data.bytes[at:min(at + int(PIPE_BYTES - used), PIPE_BYTES)], data[count:])
		count += n
		used += u64(n)
		end.count += u64(n)
	}
	if count > 0 {
		intrinsics.atomic_store(&p.written, end.count)
		sys.event_raise(end.peer)
	}
	return count, true
}

// Adds all of it, and waits for room. False if nobody wants more of the file.
pipe_write :: proc "contextless" (end: ^Pipe_End, data: []u8) -> bool {
	for done := 0; done < len(data); {
		count := pipe_put(end, data[done:]) or_return
		done += count
		if count == 0 {
			wake_wait()
		}
	}
	return true
}

// The file is complete. `last`: and no other follows.
pipe_end :: proc "contextless" (end: ^Pipe_End, last := false) {
	intrinsics.atomic_store(&end.pipe.ended, end.file)
	intrinsics.atomic_store(&end.pipe.last, b32(last))
	sys.event_raise(end.peer)
}

has :: proc "contextless" (letters: string, letter: u8) -> bool {
	for i in 0 ..< len(letters) {
		if letters[i] == letter {
			return true
		}
	}
	return false
}
