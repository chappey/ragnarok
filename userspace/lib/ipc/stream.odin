#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:sys"

/*
Pipes between programs. A tool reads its input from one and writes its output to another. It has no access to files unless
it was given some. Services 7
*/
// [doc:services/07#7]

PIPE_BYTES       :: 64 * 1024
TITLE_BYTES_MOST :: 1100 // a path with its partition

/*
A ring buffer that carries one file after another. The writer names a file, writes it and marks its end, and begins the
next one only when the reader has left this one. `written` and `read` only rise: byte n is at n modulo PIPE_BYTES. Each
field has one writer.
*/
Pipe :: struct #align (4096) {
	// By the writer
	written:    u64,
	file:       u32, // the number of the current file, from 1
	ended:      u32, // the number of the last complete file
	last:       b32, // no file follows
	name_count: u32,
	names:      b32, // several files may come, so tools print a file's name with its output
	name:       [TITLE_BYTES_MOST]u8,
	raw:        b32, // the writer has taken the whole screen of `columns` and `rows`, see screen_take in lib:system/utility
	// By the reader
	read:       u64,
	left:       u32, // the number of the last file that the reader is done with, complete or not
	quit:       b32, // the reader takes no more files
	columns, rows: u32, // the size of the screen that a writer can take. 0: none
	data:       Pipe_Data,
}
#assert(offset_of(Pipe, data) == 4096)

Pipe_Data :: struct #align (4096) {
	bytes: [PIPE_BYTES]u8,
}

// One side of a pipe.
Pipe_End :: struct {
	pipe:   ^Pipe, // nil: not connected
	peer:   sys.Handle,
	region: sys.Handle,
	// Private copies, as the other side can overwrite everything in the pipe
	count:  u64, // bytes written or read
	file:   u32, // the number of the file being written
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

// Returns the bytes ready to read, up to the end of the ring, without taking them. Not ok if `written` is impossible.
pipe_look :: proc "contextless" (end: ^Pipe_End) -> (data: []u8, ok: bool) {
	ready := intrinsics.atomic_load(&end.pipe.written) - end.count
	if ready > PIPE_BYTES {
		return
	}
	at := int(end.count % PIPE_BYTES)
	return end.pipe.data.bytes[at:min(at + int(ready), PIPE_BYTES)], true
}

// Takes the first `count` bytes that pipe_look returned, which frees their space for the writer.
pipe_take :: proc "contextless" (end: ^Pipe_End, count: int) {
	end.count += u64(count)
	intrinsics.atomic_store(&end.pipe.read, end.count)
	sys.event_raise(end.peer)
}

// Begins the next file. Waits until the reader has left the one before. False if the reader has quit.
pipe_file :: proc "contextless" (end: ^Pipe_End, name: string) -> bool {
	p := end.pipe
	for intrinsics.atomic_load(&p.left) < end.file {
		if intrinsics.atomic_load(&p.quit) {
			return false
		}
		wake_wait()
	}
	end.count = intrinsics.atomic_load(&p.read) // drops what the reader left of the last file
	p.written = end.count
	p.name_count = u32(copy(p.name[:], name))
	end.file += 1
	intrinsics.atomic_store(&p.file, end.file)
	sys.event_raise(end.peer)
	return true
}

// Writes as much of `data` as there is room for. Not ok if the reader has left the file.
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

// Writes all of `data`, waiting for room. False if the reader has left the file.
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

// Marks the file as complete. `last`: no other file follows.
pipe_end :: proc "contextless" (end: ^Pipe_End, last := false) {
	intrinsics.atomic_store(&end.pipe.ended, end.file)
	intrinsics.atomic_store(&end.pipe.last, b32(last))
	sys.event_raise(end.peer)
}
