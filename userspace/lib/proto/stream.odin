#+vet !unused-procedures
package proto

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
	// By the reader
	read:       u64,
	left:       u32, // number of the last file it is done with, complete or not
	quit:       b32, // it wants nothing more
	data:       Pipe_Data,
}
#assert(offset_of(Pipe, data) == 4096)

Pipe_Data :: struct #align (4096) {
	bytes: [PIPE_BYTES]u8,
}

has :: proc "contextless" (letters: string, letter: u8) -> bool {
	for i in 0 ..< len(letters) {
		if letters[i] == letter {
			return true
		}
	}
	return false
}
