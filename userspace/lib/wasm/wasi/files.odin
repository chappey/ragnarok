package wasi

import "base:intrinsics"
import "lib:ipc"
import "lib:strings"

/*
Files and folders. A file that is there is read and changed on the disk, a part at a time. One that is made or emptied is
in memory, and gets to the disk as a whole when it is closed or synced: nobody who follows it ever sees half of it, and
nothing at all if the module fails before.
*/

BLOCK_BYTES :: ipc.FILE_BYTES // what one Write takes
GAP_MOST    :: 64 << 20 // our choice: zeros that one call puts behind a file on the disk
SIZE_MOST   :: u64(max(i64)) // of a file, as #fd_seek has no way to say more

@(private)
Folder :: struct { // that the caller has given
	files:  ^ipc.Files,
	name:   string,
	opened: int, // the node that is open there, plus 1
	at:     u64, // where in it the bytes are from that are in the channel
	count:  int, // and how many, or 0
}

@(private)
Fd :: struct {
	kind:               enum u8 {
		Closed,
		Input,
		Output,
		Error,
		Folder,
		File,
	},
	readable, writable: bool,
	given:              bool, // it is one of the folders that the caller has given
	flags:              u16, // #fdflags
	node:               int,
	folder:             int, // if it is given
	offset:             u64,
}

// A file or folder that is open, however often.
@(private)
Node :: struct {
	users:      int, // 0: none, and the rest means nothing
	folder:     int,
	path:       [ipc.PATH_BYTES_MOST]u8, // in there
	path_count: int,
	is_folder:  bool,
	staged:     bool, // all of it is in blocks, as it is new
	dirty:      bool, // and there is something in there that is not on the disk
	gone:       bool, // it was removed
	first:      u16, // block, plus 1
	last:       u16, // the block that was used last, plus 1, and its number, as most use the same or the next one
	last_index: int,
	size:       u64,
	modified:   i64,
}

@(private)
FLAG_APPEND :: 1 // #fdflags.append
@(private)
FLAG_NONBLOCK :: 4 // #fdflags.nonblock
@(private)
FLAGS_SYNC :: 2 | 16 // #fdflags.dsync and .sync: what is written is on the disk before the call returns
@(private)
FLAGS :: FLAG_APPEND | FLAG_NONBLOCK | FLAGS_SYNC | 8 // and #fdflags.rsync, which asks for nothing more here

@(private)
File_Type :: enum u8 { // #filetype
	Unknown,
	Block_Device,
	Character_Device,
	Directory,
	Regular_File,
}

// Gives the module a folder that it finds under that name. False if there are too many.
folder_give :: proc "contextless" (w: ^Wasi, files: ^ipc.Files, name: string) -> bool {
	fd, node := fd_new(w), node_new(w)
	if w.folder_count == len(w.folders) || fd < 0 || node < 0 {
		return false
	}
	number := w.folder_count
	for f, i in w.folders[:w.folder_count] {
		if f.files == files { // the same under one more name
			number = i
			break
		}
	}
	w.folders[w.folder_count] = {files = files, name = name}
	w.nodes[node] = {users = 1, folder = number, is_folder = true}
	w.fds[fd] = {kind = .Folder, given = true, node = node, folder = w.folder_count}
	w.folder_count += 1
	return true
}

// The end of the module: keeps what it has written and not closed, or drops it.
finish :: proc "contextless" (w: ^Wasi, keep: bool) -> (error: Errno) {
	for &n in w.nodes {
		if n.users > 0 && keep {
			if e := node_keep(w, &n); error == .Success {
				error = e
			}
		}
		n.users = 0
	}
	return
}

// -- Places in the lists --

@(private)
fd_new :: proc "contextless" (w: ^Wasi) -> int {
	for &fd, i in w.fds {
		if fd.kind == .Closed {
			return i
		}
	}
	return -1
}

@(private)
node_new :: proc "contextless" (w: ^Wasi) -> int {
	for &n, i in w.nodes {
		if n.users == 0 {
			return i
		}
	}
	return -1
}

@(private)
fd_find :: proc "contextless" (w: ^Wasi, number: u64) -> (fd: ^Fd, error: Errno) {
	if number >= FDS_MOST || w.fds[number].kind == .Closed {
		return nil, .Badf
	}
	return &w.fds[number], .Success
}

@(private)
file_find :: proc "contextless" (w: ^Wasi, number: u64) -> (fd: ^Fd, n: ^Node, error: Errno) {
	fd = fd_find(w, number) or_return
	#partial switch fd.kind {
	case .File:   return fd, &w.nodes[fd.node], .Success
	case .Folder: return nil, nil, .Isdir
	}
	return nil, nil, .Spipe
}

@(private)
folder_find :: proc "contextless" (w: ^Wasi, number: u64) -> (n: ^Node, error: Errno) {
	fd := fd_find(w, number) or_return
	return &w.nodes[fd.node], .Success if fd.kind == .Folder else .Notdir
}

@(private)
node_path :: proc "contextless" (n: ^Node) -> string {
	return string(n.path[:n.path_count])
}

@(private)
node_number :: proc "contextless" (w: ^Wasi, n: ^Node) -> int {
	return int(uintptr(n) - uintptr(&w.nodes)) / size_of(Node)
}

// -- The disk --

@(private)
disk_call :: proc "contextless" (w: ^Wasi, folder: int, op: ipc.Fs_Op, path := "") -> Errno {
	f := &w.folders[folder]
	f.opened, f.count = 0, 0 // the channel is for something else now
	return errno_of(ipc.fs_call(f.files, op, path))
}

// Has the disk look at the file of a node, if it does not anyway.
@(private)
node_open :: proc "contextless" (w: ^Wasi, n: ^Node) -> Errno {
	f := &w.folders[n.folder]
	number := node_number(w, n) + 1
	if f.opened == number {
		return .Success
	}
	if n.gone {
		return .Io
	}
	disk_call(w, n.folder, .Open, node_path(n)) or_return
	c := f.files.channel
	if bool(c.is_directory) != n.is_folder {
		return .Io
	}
	f.opened = number
	if !n.is_folder {
		n.size, n.modified = c.size, c.modified
	}
	return .Success
}

@(private)
node_read :: proc "contextless" (w: ^Wasi, n: ^Node, offset: u64, into: []u8) -> (count: int, error: Errno) {
	for count < len(into) && offset + u64(count) < n.size {
		at := offset + u64(count)
		start := at / BLOCK_BYTES * BLOCK_BYTES
		from: []u8
		if n.staged {
			from = block_find(w, n, int(at / BLOCK_BYTES))
		} else {
			node_open(w, n) or_return
			f := &w.folders[n.folder]
			if f.count == 0 || f.at != start {
				f.count = 0
				data, failed := ipc.fs_read(f.files, start)
				if failed != .None {
					f.opened = 0
					return 0, errno_of(failed)
				}
				f.at, f.count = start, len(data)
			}
			from = f.files.channel.data.bytes[:f.count]
		}
		from = from[:min(u64(len(from)), n.size - start)] if n.size > start else nil
		if u64(len(from)) <= at - start { // somebody else has made it shorter meanwhile
			return 0, .Io
		}
		count += copy(into[count:], from[at - start:])
	}
	return
}

// -- Files in memory --

// The block of a file with that number, which has to be there.
@(private)
block_find :: proc "contextless" (w: ^Wasi, n: ^Node, index: int) -> []u8 {
	if n.last == 0 || n.last_index > index {
		n.last, n.last_index = n.first, 0
	}
	for n.last_index < index {
		n.last = w.next[n.last - 1]
		n.last_index += 1
	}
	return w.blocks[(int(n.last) - 1) * BLOCK_BYTES:][:BLOCK_BYTES]
}

@(private)
blocks_of :: proc "contextless" (size: u64) -> int {
	return int(min(size / BLOCK_BYTES + u64(size % BLOCK_BYTES != 0), BLOCKS_MOST + 1))
}

// Makes a file in memory longer, with zeros, or shorter. Nothing has changed if there is no room.
@(private)
node_resize :: proc "contextless" (w: ^Wasi, n: ^Node, size: u64) -> Errno {
	have, want := blocks_of(n.size), blocks_of(size)
	if want > have {
		free := 0
		for at := w.free; at != 0 && free < want - have; at = w.next[at - 1] {
			free += 1
		}
		if free < want - have {
			return .Nospc
		}
		link := &n.first
		if have > 0 {
			block_find(w, n, have - 1)
			link = &w.next[n.last - 1]
		}
		for _ in have ..< want {
			block := w.free
			w.free = w.next[block - 1]
			w.next[block - 1] = 0
			intrinsics.mem_zero(&w.blocks[(int(block) - 1) * BLOCK_BYTES], BLOCK_BYTES)
			link^ = block
			link = &w.next[block - 1]
		}
	} else if size < n.size {
		link := &n.first
		if want > 0 {
			last := block_find(w, n, want - 1)
			rest := last[(size - 1) % BLOCK_BYTES + 1:]
			intrinsics.mem_zero(raw_data(rest), len(rest)) // for when it gets longer again
			link = &w.next[n.last - 1]
		} else {
			n.last = 0
		}
		blocks_free(w, link)
	}
	n.size = size
	return .Success
}

@(private)
blocks_free :: proc "contextless" (w: ^Wasi, link: ^u16) {
	at := link^
	link^ = 0
	for at != 0 {
		next := w.next[at - 1]
		w.next[at - 1], w.free = w.free, at
		at = next
	}
}

// -- Files on the disk --

// Before a change, which depends on how long the file is by now
@(private)
node_look :: proc "contextless" (w: ^Wasi, n: ^Node) -> Errno {
	return node_open(w, n) if !n.staged else .Success
}

// Changes a file where it is, and says how much of that was done. Without `data` it writes that many zeros.
@(private)
disk_write :: proc "contextless" (w: ^Wasi, n: ^Node, offset: u64, data: []u8, zeros: u64 = 0) -> (done: u64, error: Errno) {
	f := &w.folders[n.folder]
	c := f.files.channel
	for count := max(u64(len(data)), zeros); done < count; {
		part := int(min(count - done, BLOCK_BYTES))
		if data == nil {
			intrinsics.mem_zero(&c.data.bytes[0], part)
		} else {
			copy(c.data.bytes[:part], data[done:])
		}
		c.offset, c.count = offset + done, u32(part)
		disk_call(w, n.folder, .Write_At, node_path(n)) or_return
		done += u64(part)
		n.size = max(n.size, offset + done)
	}
	n.modified = ipc.now_unix()
	return
}

@(private)
disk_resize :: proc "contextless" (w: ^Wasi, n: ^Node, size: u64) -> Errno {
	if size > n.size {
		if size - n.size > GAP_MOST {
			return .Fbig
		}
		_, error := disk_write(w, n, n.size, nil, size - n.size)
		return error
	}
	f := &w.folders[n.folder]
	f.opened, f.count = 0, 0 // as in disk_call
	errno_of(ipc.fs_truncate(f.files, node_path(n), size)) or_return
	n.size, n.modified = size, ipc.now_unix()
	return .Success
}

@(private)
node_write :: proc "contextless" (w: ^Wasi, n: ^Node, offset: u64, data: []u8) -> (count: u64, error: Errno) {
	node_look(w, n) or_return
	end := offset + u64(len(data))
	if end < offset || end > SIZE_MOST {
		return 0, .Fbig
	}
	if !n.staged {
		if n.gone {
			return 0, .Io
		}
		if offset > n.size {
			disk_resize(w, n, offset) or_return
		}
		return disk_write(w, n, offset, data)
	}
	if end > n.size {
		node_resize(w, n, end) or_return
	}
	for done := 0; done < len(data); {
		at := offset + u64(done)
		done += copy(block_find(w, n, int(at / BLOCK_BYTES))[at % BLOCK_BYTES:], data[done:])
	}
	n.dirty, n.modified = true, ipc.now_unix()
	return u64(len(data)), .Success
}

// Puts what is new in a file on the disk, in place of the one before.
@(private)
node_keep :: proc "contextless" (w: ^Wasi, n: ^Node) -> Errno {
	if !n.dirty || n.gone {
		return .Success
	}
	disk_call(w, n.folder, .Create, node_path(n)) or_return
	c := w.folders[n.folder].files.channel
	for at := u64(0); at < n.size; at += BLOCK_BYTES {
		c.count = u32(copy(c.data.bytes[:], block_find(w, n, int(at / BLOCK_BYTES))[:min(n.size - at, BLOCK_BYTES)]))
		if error := disk_call(w, n.folder, .Write); error != .Success {
			disk_call(w, n.folder, .Forget)
			return error
		}
	}
	disk_call(w, n.folder, .Keep) or_return
	n.dirty = false
	return .Success
}

// -- Paths --

@(private)
Path :: struct {
	folder:  int,
	bytes:   [ipc.PATH_BYTES_MOST]u8,
	count:   int,
	slashed: bool, // it ends in a slash or in `.`, so it can only be a folder
}

@(private)
path_text :: proc "contextless" (p: ^Path) -> string {
	return string(p.bytes[:p.count])
}

/*
Where a path from a folder leads. It can never get out of that folder: not with `..`, and not with a path from the top,
which means nothing here. The service behind the connection would refuse both as well, see Security 3.3.
*/
// [doc:security#3]
@(private)
path_read :: proc "contextless" (w: ^Wasi, fd, at, count: u64, p: ^Path) -> Errno {
	n := folder_find(w, fd) or_return
	text := span(w, at, count) or_return
	if len(text) == 0 {
		return .Noent
	}
	if text[0] == '/' {
		return .Notcapable
	}
	p.folder = n.folder
	p.count = copy(p.bytes[:], node_path(n))
	least := p.count
	for i := 0; i < len(text); {
		end := i
		for end < len(text) && text[end] != '/' {
			if text[end] == 0 {
				return .Ilseq
			}
			end += 1
		}
		name := string(text[i:end])
		i = end + 1
		p.slashed = end < len(text) || name == "." || name == ".."
		switch name {
		case "", ".":
		case "..":
			if p.count == least {
				return .Notcapable
			}
			for p.count > least && p.bytes[p.count - 1] != '/' {
				p.count -= 1
			}
			if p.count > least { // the slash as well
				p.count -= 1
			}
		case:
			if ipc.name_units(string(name)) > ipc.NAME_UNITS_MOST || p.count + 1 + len(name) > len(p.bytes) {
				return .Nametoolong
			}
			if p.count > 0 {
				p.bytes[p.count] = '/'
				p.count += 1
			}
			p.count += copy(p.bytes[p.count:], name)
		}
	}
	return .Success
}

// The file at a path if it is open, as then there may be more to it than the disk knows.
@(private)
path_node :: proc "contextless" (w: ^Wasi, p: ^Path) -> ^Node {
	for &n in w.nodes {
		if n.users > 0 && !n.is_folder && !n.gone && n.folder == p.folder && strings.equal_fold(node_path(&n), path_text(p)) {
			return &n
		}
	}
	return nil
}

@(private)
path_writable :: proc "contextless" (w: ^Wasi, p: ^Path) -> Errno {
	return .Success if w.folders[p.folder].files.writable else .Rofs
}

// How much of `path` is `folder` and the slash behind it, or 0 if it does not lie in there.
@(private)
path_within :: proc "contextless" (path, folder: string) -> int {
	if len(path) > len(folder) && path[len(folder)] == '/' && strings.equal_fold(path[:len(folder)], folder) {
		return len(folder) + 1
	}
	return 0
}

// What is on the disk there
@(private)
path_look :: proc "contextless" (w: ^Wasi, p: ^Path) -> (is_folder: bool, error: Errno) {
	disk_call(w, p.folder, .Open, path_text(p)) or_return
	return bool(w.folders[p.folder].files.channel.is_directory), .Success
}

@(private)
path_open :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #path_open
	CREATE, DIRECTORY, EXCLUSIVE, TRUNCATE :: 1, 2, 4, 8 // #oflags
	p: Path
	path_read(w, v[0], v[2], v[3], &p) or_return
	flags := v[4]
	if flags &~ (CREATE | DIRECTORY | EXCLUSIVE | TRUNCATE) != 0 || v[7] &~ FLAGS != 0 || flags & CREATE != 0 && flags & DIRECTORY != 0 {
		return .Inval // the last, as nothing here can make a folder
	}
	fd := Fd{kind = .File, readable = v[5] & RIGHT_READ != 0, writable = v[5] & RIGHT_WRITE != 0, flags = u16(v[7])}
	number, place := fd_new(w), node_new(w)
	if number < 0 || place < 0 {
		return .Mfile
	}
	span(w, v[8], 4) or_return
	n := path_node(w, &p)
	if n == nil {
		// Not in use yet, so it is still free if this fails.
		n = &w.nodes[place]
		n^ = {folder = p.folder, path = p.bytes, path_count = p.count}
		is_folder, error := path_look(w, &p)
		if error == .Noent && flags & CREATE != 0 {
			if p.slashed {
				return .Inval
			}
			path_writable(w, &p) or_return
			parent := p
			for parent.count > 0 && parent.bytes[parent.count - 1] != '/' {
				parent.count -= 1
			}
			parent.count = max(parent.count - 1, 0)
			if !(path_look(w, &parent) or_return) {
				return .Notdir
			}
			n.staged, n.dirty, n.modified = true, true, ipc.now_unix()
			flags &~= EXCLUSIVE
		} else {
			if error != .Success {
				return error
			}
			c := w.folders[p.folder].files.channel
			n.is_folder, n.size, n.modified = is_folder, c.size, c.modified
		}
	}
	if flags & CREATE != 0 && flags & EXCLUSIVE != 0 {
		return .Exist
	}
	if n.is_folder {
		if flags & TRUNCATE != 0 || (fd.writable && flags & DIRECTORY == 0) {
			return .Isdir
		}
		fd = {kind = .Folder}
	} else {
		if flags & DIRECTORY != 0 || p.slashed {
			return .Notdir
		}
		if fd.writable || flags & TRUNCATE != 0 {
			path_writable(w, &p) or_return
		}
		if flags & TRUNCATE != 0 {
			if n.staged {
				node_resize(w, n, 0) or_return
			}
			n.staged, n.dirty, n.size, n.modified = true, true, 0, ipc.now_unix()
		}
	}
	n.users += 1
	fd.node = node_number(w, n)
	w.fds[number] = fd
	return set(w, v[8], u32(number))
}

@(private)
path_create_directory :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #path_create_directory
	p: Path
	path_read(w, v[0], v[1], v[2], &p) or_return
	if p.count == 0 || path_node(w, &p) != nil {
		return .Exist
	}
	path_writable(w, &p) or_return
	return disk_call(w, p.folder, .Make_Directory, path_text(&p))
}

@(private)
path_remove_directory :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #path_remove_directory
	p: Path
	path_read(w, v[0], v[1], v[2], &p) or_return
	path_writable(w, &p) or_return
	if p.count == 0 {
		return .Inval
	}
	if path_node(w, &p) != nil || !(path_look(w, &p) or_return) {
		return .Notdir
	}
	return disk_call(w, p.folder, .Remove, path_text(&p))
}

@(private)
path_unlink_file :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #path_unlink_file
	p: Path
	path_read(w, v[0], v[1], v[2], &p) or_return
	path_writable(w, &p) or_return
	n := path_node(w, &p)
	is_folder, error := path_look(w, &p)
	if error == .Success {
		if is_folder || p.slashed {
			return .Isdir if is_folder else .Notdir
		}
		error = disk_call(w, p.folder, .Remove, path_text(&p))
	}
	if n != nil && p.slashed {
		return .Notdir
	}
	if n != nil && (error == .Success || error == .Noent) { // it may never have been on the disk
		n.gone = true
		return .Success
	}
	return error
}

// What has the new name already goes first, so for a moment there is neither. #path_rename
@(private)
path_rename :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno {
	from, to: Path
	path_read(w, v[0], v[1], v[2], &from) or_return
	path_read(w, v[3], v[4], v[5], &to) or_return
	if from.folder != to.folder {
		return .Xdev
	}
	path_writable(w, &from) or_return
	if from.count == 0 || to.count == 0 || path_within(path_text(&to), path_text(&from)) > 0 {
		return .Inval // the folder that was given, or a folder into itself: nothing may be removed for that
	}
	if n := path_node(w, &from); n != nil {
		node_keep(w, n) or_return
	}
	is_folder := path_look(w, &from) or_return
	c := w.folders[from.folder].files.channel
	size, modified := c.size, c.modified
	if !is_folder && (from.slashed || to.slashed) {
		return .Notdir
	}
	if path_text(&from) == path_text(&to) {
		return .Success
	}
	for &n in w.nodes { // each that is open in there needs room for its new path
		within := path_within(node_path(&n), path_text(&from))
		if n.users > 0 && !n.gone && n.folder == from.folder && within > 0 && to.count + 1 + n.path_count - within > len(n.path) {
			return .Nametoolong
		}
	}
	if !strings.equal_fold(path_text(&from), path_text(&to)) {
		old := path_node(w, &to)
		if old != nil && is_folder {
			return .Notdir
		}
		other, error := path_look(w, &to)
		if error == .Success {
			if other != is_folder {
				return .Isdir if other else .Notdir
			}
			if c.size == size && c.modified == modified && !(is_ascii(path_text(&from)) && is_ascii(path_text(&to))) {
				return .Exist // it may be the same one: only the volume knows the case of letters outside ASCII
			}
			disk_call(w, to.folder, .Remove, path_text(&to)) or_return
		} else if error != .Noent {
			return error
		}
		if old != nil {
			old.gone = true
		}
	}
	f := &w.folders[from.folder]
	f.opened, f.count = 0, 0
	errno_of(ipc.fs_move(f.files, path_text(&from), path_text(&to))) or_return
	for &n in w.nodes {
		if n.users > 0 && !n.gone && n.folder == from.folder {
			node_move(&n, path_text(&from), path_text(&to))
		}
	}
	return .Success
}

@(private)
is_ascii :: proc "contextless" (text: string) -> bool {
	for i in 0 ..< len(text) {
		if text[i] >= 0x80 {
			return false
		}
	}
	return true
}

// What is open keeps being that file or folder, also if a folder around it has another name now.
@(private)
node_move :: proc "contextless" (n: ^Node, from, to: string) {
	within := path_within(node_path(n), from)
	if within == 0 && !strings.equal_fold(node_path(n), from) {
		return
	}
	rest: [ipc.PATH_BYTES_MOST]u8
	count := copy(rest[:], n.path[within:n.path_count]) if within > 0 else 0
	n.path_count = copy(n.path[:], to)
	if within > 0 {
		n.path[n.path_count] = '/'
		n.path_count += 1 + copy(n.path[n.path_count + 1:], rest[:count])
	}
}

@(private)
path_readlink :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #path_readlink
	p: Path
	path_read(w, v[0], v[1], v[2], &p) or_return
	if path_node(w, &p) == nil {
		path_look(w, &p) or_return
	}
	return .Inval // the file systems here have no links, so whatever is there is none
}

// -- What a file is: #filestat --

@(private)
filestat_set :: proc "contextless" (w: ^Wasi, at: u64, type: File_Type, folder: int, path: string, size: u64, modified: i64) -> Errno {
	bytes := span(w, at, 64) or_return
	intrinsics.mem_zero(raw_data(bytes), len(bytes))
	set(w, at, u64(folder + 1)) or_return
	set(w, at + 8, path_hash(folder, path)) or_return // the disks have no such number
	set(w, at + 16, u8(type)) or_return
	set(w, at + 24, u64(1)) or_return
	set(w, at + 32, size) or_return
	time := u64(max(modified, 0)) * 1_000_000_000
	set(w, at + 40, time) or_return
	set(w, at + 48, time) or_return
	return set(w, at + 56, time)
}

@(private)
path_filestat_get :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #path_filestat_get
	p: Path
	path_read(w, v[0], v[2], v[3], &p) or_return
	if n := path_node(w, &p); n != nil {
		return filestat_set(w, v[4], .Regular_File, n.folder, node_path(n), n.size, n.modified) if !p.slashed else .Notdir
	}
	is_folder := path_look(w, &p) or_return
	if p.slashed && !is_folder {
		return .Notdir
	}
	c := w.folders[p.folder].files.channel
	return filestat_set(w, v[4], .Directory if is_folder else .Regular_File, p.folder, path_text(&p), c.size, c.modified)
}

@(private)
fd_filestat_get :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_filestat_get
	fd := fd_find(w, v[0]) or_return
	if fd.kind != .File && fd.kind != .Folder {
		return filestat_set(w, v[1], stream_type(w, fd), -1, "", 0, 0)
	}
	n := &w.nodes[fd.node]
	return filestat_set(w, v[1], .Directory if n.is_folder else .Regular_File, n.folder, node_path(n), n.size, n.modified)
}

// A C library writes each line at once to a device for characters, and in larger pieces to anything else.
@(private)
stream_type :: proc "contextless" (w: ^Wasi, fd: ^Fd) -> File_Type {
	return .Character_Device if w.streams.terminal && fd.kind != .Input else .Unknown
}

@(private)
fd_filestat_set_size :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_filestat_set_size
	return size_set(w, v[0], v[1], also_less = true)
}

@(private)
fd_allocate :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_allocate
	end := v[1] + v[2]
	return size_set(w, v[0], end, also_less = false) if end >= v[1] else .Overflow
}

@(private)
size_set :: proc "contextless" (w: ^Wasi, fd, size: u64, also_less: bool) -> Errno {
	file, n := file_find(w, fd) or_return
	if !file.writable {
		return .Badf
	}
	if size > SIZE_MOST {
		return .Fbig
	}
	node_look(w, n) or_return
	if size == n.size || (size < n.size && !also_less) {
		return .Success
	}
	if !n.staged {
		return disk_resize(w, n, size) if !n.gone else .Io
	}
	node_resize(w, n, size) or_return
	n.dirty, n.modified = true, ipc.now_unix()
	return .Success
}

// -- What is open --

@(private)
RIGHT_READ :: 1 << 1 // #rights.fd_read
@(private)
RIGHT_WRITE :: 1 << 6 // #rights.fd_write
// #rights: what makes sense for a file, but for those two, and for a folder
@(private)
RIGHTS_FILE :: 1 << 0 | 1 << 2 | 1 << 3 | 1 << 4 | 1 << 5 | 1 << 7 | 1 << 8 | 1 << 21 | 1 << 22 | 1 << 27
@(private)
RIGHTS_FOLDER :: 1 << 9 | 1 << 10 | 1 << 13 | 1 << 14 | 1 << 15 | 1 << 16 | 1 << 17 | 1 << 18 | 1 << 19 | 1 << 21 | 1 << 25 | 1 << 26

@(private)
fd_fdstat_get :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_fdstat_get, #fdstat
	fd := fd_find(w, v[0]) or_return
	bytes := span(w, v[1], 24) or_return
	intrinsics.mem_zero(raw_data(bytes), len(bytes))
	type := stream_type(w, fd)
	rights, inherited := u64(RIGHT_READ if fd.readable else 0) | u64(RIGHT_WRITE if fd.writable else 0), u64(0)
	#partial switch fd.kind {
	case .File: type, rights = .Regular_File, rights | RIGHTS_FILE
	case .Folder:
		type, rights = .Directory, RIGHTS_FOLDER
		inherited = RIGHTS_FOLDER | RIGHTS_FILE | RIGHT_READ | RIGHT_WRITE
	}
	set(w, v[1], u8(type)) or_return
	set(w, v[1] + 2, fd.flags) or_return
	set(w, v[1] + 8, rights) or_return
	return set(w, v[1] + 16, inherited)
}

@(private)
fd_fdstat_set_flags :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_fdstat_set_flags
	fd := fd_find(w, v[0]) or_return
	if v[1] &~ FLAGS != 0 {
		return .Inval
	}
	fd.flags = u16(v[1])
	return .Success
}

@(private)
fd_prestat_get :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_prestat_get, #prestat
	fd := fd_find(w, v[0]) or_return
	if !fd.given {
		return .Badf
	}
	set(w, v[1], u32(0)) or_return
	return set(w, v[1] + 4, u32(len(w.folders[fd.folder].name)))
}

@(private)
fd_prestat_dir_name :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_prestat_dir_name
	fd := fd_find(w, v[0]) or_return
	if !fd.given {
		return .Badf
	}
	into := span(w, v[1], v[2]) or_return
	name := w.folders[fd.folder].name
	if len(into) < len(name) {
		return .Nametoolong
	}
	copy(into, name)
	return .Success
}

@(private)
fd_advise :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_advise
	file_find(w, v[0]) or_return
	return .Success // it is only advice
}

@(private)
fd_close :: proc "contextless" (w: ^Wasi, v: []u64) -> (error: Errno) { // #fd_close
	fd := fd_find(w, v[0]) or_return
	if fd.kind == .File || fd.kind == .Folder {
		n := &w.nodes[fd.node]
		if n.users == 1 {
			error = node_keep(w, n)
			blocks_free(w, &n.first)
			if f := &w.folders[n.folder]; f.opened == fd.node + 1 {
				f.opened, f.count = 0, 0
			}
		}
		n.users -= 1
	}
	fd^ = {}
	return
}

@(private)
fd_renumber :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_renumber
	from := fd_find(w, v[0]) or_return
	to := fd_find(w, v[1]) or_return
	if from == to {
		return .Success
	}
	error := fd_close(w, v[1:])
	to^, from^ = from^, {}
	return error
}

@(private)
fd_sync :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_sync, #fd_datasync
	fd := fd_find(w, v[0]) or_return
	return node_keep(w, &w.nodes[fd.node]) if fd.kind == .File else .Success
}

@(private)
fd_seek :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_seek, #whence
	fd, n := file_find(w, v[0]) or_return
	from := u64(0)
	switch v[2] {
	case 0:
	case 1: from = fd.offset
	case 2: from = n.size
	case: return .Inval
	}
	at := i64(from) + i64(v[1])
	if at < 0 {
		return .Inval
	}
	fd.offset = u64(at)
	return set(w, v[3], fd.offset)
}

@(private)
fd_tell :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_tell
	fd, _ := file_find(w, v[0]) or_return
	return set(w, v[1], fd.offset)
}

// -- Reading and writing --

@(private)
fd_read :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_read
	fd := fd_find(w, v[0]) or_return
	if fd.kind == .Folder {
		return .Isdir
	}
	if !fd.readable {
		return .Badf
	}
	if fd.kind == .Input {
		return input_read(w, fd, v)
	}
	count := file_read(w, &w.nodes[fd.node], v, fd.offset) or_return
	fd.offset += count
	return set(w, v[3], u32(count))
}

@(private)
fd_pread :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_pread
	fd, n := file_find(w, v[0]) or_return
	if !fd.readable {
		return .Badf
	}
	count := file_read(w, n, v, v[3]) or_return
	return set(w, v[4], u32(count))
}

@(private)
file_read :: proc "contextless" (w: ^Wasi, n: ^Node, v: []u64, offset: u64) -> (count: u64, error: Errno) {
	vectors_check(w, v[1], v[2]) or_return
	if offset > SIZE_MOST {
		return
	}
	for i in 0 ..< v[2] {
		into := vector(w, v[1], i) or_return
		done := node_read(w, n, offset + count, into) or_return
		count += u64(done)
		if done < len(into) {
			break
		}
	}
	return
}

// Waits until there is something, and takes only that.
@(private)
input_read :: proc "contextless" (w: ^Wasi, fd: ^Fd, v: []u64) -> Errno {
	vectors_check(w, v[1], v[2]) or_return
	s := &w.streams
	total := 0
	for i in 0 ..< v[2] {
		into := vector(w, v[1], i) or_return
		for len(into) > 0 {
			count, _, over := s.read(s.user_ptr, into)
			total += count
			into = into[count:]
			if count > 0 {
				continue
			}
			if over || total > 0 {
				return set(w, v[3], u32(total))
			}
			if fd.flags & FLAG_NONBLOCK != 0 {
				return .Again
			}
			s.flush(s.user_ptr)
			ipc.wake_wait()
		}
	}
	return set(w, v[3], u32(total))
}

@(private)
fd_write :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_write
	fd := fd_find(w, v[0]) or_return
	if !fd.writable {
		return .Badf if fd.kind != .Folder else .Isdir
	}
	if fd.kind != .File {
		vectors_check(w, v[1], v[2]) or_return
		total := u64(0)
		for i in 0 ..< v[2] {
			data := vector(w, v[1], i) or_return
			w.streams.write(w.streams.user_ptr, fd.kind == .Error, data)
			total += u64(len(data))
		}
		if w.streams.terminal {
			w.streams.flush(w.streams.user_ptr)
		}
		return set(w, v[3], u32(total))
	}
	n := &w.nodes[fd.node]
	if fd.flags & FLAG_APPEND != 0 {
		node_look(w, n) or_return // which may find another size
		fd.offset = n.size
	}
	count := file_write(w, fd, v, fd.offset) or_return
	fd.offset += count
	return set(w, v[3], u32(count))
}

@(private)
fd_pwrite :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #fd_pwrite
	fd, _ := file_find(w, v[0]) or_return
	if !fd.writable {
		return .Badf
	}
	count := file_write(w, fd, v, v[3]) or_return
	return set(w, v[4], u32(count))
}

@(private)
file_write :: proc "contextless" (w: ^Wasi, fd: ^Fd, v: []u64, offset: u64) -> (count: u64, error: Errno) {
	vectors_check(w, v[1], v[2]) or_return
	n := &w.nodes[fd.node]
	for i in 0 ..< v[2] {
		data := vector(w, v[1], i) or_return
		if len(data) == 0 {
			continue
		}
		done, e := node_write(w, n, offset + count, data)
		count += done
		if e != .Success {
			return count, e if count == 0 else .Success // what was written until then counts
		}
	}
	return count, node_keep(w, n) if fd.flags & FLAGS_SYNC != 0 else .Success
}

/*
What is in a folder, from a place on that the last call told of. First come `.` and `..`, which many programs expect, and
then what the disk has, so a file that was made and not closed yet is missing. #fd_readdir, #dirent
*/
@(private)
fd_readdir :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno {
	n := folder_find(w, v[0]) or_return
	into := span(w, v[1], v[2]) or_return
	node_open(w, n) or_return
	f := &w.folders[n.folder]
	c := f.files.channel
	used := 0
	for name, i in ([2]string{".", ".."}) {
		if v[3] <= u64(i) && used < len(into) {
			used += entry_put(into[used:], u64(i) + 1, path_hash(n.folder, node_path(n)), name, true)
		}
	}
	c.offset = max(v[3], 2) - 2
	for used < len(into) {
		if error := ipc.fs_call(f.files, .Next); error != .None {
			if error == .Not_Found {
				break
			}
			f.opened = 0
			return errno_of(error)
		}
		name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		used += entry_put(into[used:], c.offset + 2, path_hash(n.folder, node_path(n), name), name, bool(c.is_directory))
	}
	return set(w, v[4], u32(used))
}

// As much as there is room for: the module sees that something is missing, and asks for it again with more room.
@(private)
entry_put :: proc "contextless" (into: []u8, next, inode: u64, name: string, is_folder: bool) -> (count: int) {
	entry := Entry{next, inode, u32(len(name)), .Directory if is_folder else .Regular_File}
	count = copy(into, ([^]u8)(&entry)[:size_of(Entry)])
	return count + copy(into[count:], name)
}

@(private)
Entry :: struct {
	next, inode: u64,
	name_count:  u32,
	type:        File_Type,
}
#assert(size_of(Entry) == 24)
