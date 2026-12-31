#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:filepath"
import "lib:fmt"
import "lib:strings"
import "lib:sys"
import "lib:text/utf8"

/*
Files: requests of a client to the service of one volume, FAT or exFAT. Client and service share a Fs_Channel and take
turns. Each client has at most one file or folder open for reading and one new file being written. Services 3
*/
// [doc:services/03#3]

PATH_BYTES_MOST :: 1024 // our choice
NAME_UNITS_MOST :: 255 // UTF-16 units, on FAT32 and exFAT
NAME_BYTES_MOST :: 3 * NAME_UNITS_MOST // in UTF-8: a character of four bytes is two units
FILE_BYTES      :: 64 * 1024 // the most that one Read or Write moves

Fs_Op :: enum u32 {
	None,
	Open, // the file or folder at `path`
	Next, // reads the entry at `offset` of the open folder, and sets `offset` to the one after it
	Read, // up to `count` bytes of the open file, from `offset`
	Create, // begins a new file for `path`. A file already there stays until Keep
	Write, // appends `count` bytes of `data` to the new file: FILE_BYTES in all chunks but the last
	Patch, // overwrites `count` bytes of the new file, from `offset`
	Keep, // puts the new file in place, dated `modified`
	Forget, // drops the new file
	Remove, // the file or empty folder at `path`
	Rename, // `path` to `name`, in the same folder
	Make_Directory, // at `path`
	Move, // `path`, with everything in it, to the path in the first `count` bytes of `data`
	Write_At, // writes `count` bytes of `data` into the file at `path`, in place. `offset` is at most the file's size
	Truncate, // cuts the file at `path` to `offset` bytes. A shorter file stays as it is
	Reopen, // opens `path` only if it still matches `opened`, see fs_call
	Room, // returns the volume's bytes in `size`, the free ones in `offset`, and those of a cluster in `count`
	Check, // begins or continues a check of the whole volume, and returns a Fs_Check in `data`. `count` 1 stops it
	Repair, // as Check, then fixes what can be fixed without losing data
}

Fs_Error :: enum u32 {
	None,
	No_Volume, // the partition has no FAT or exFAT volume. From init: no volume is writable
	Not_Found, // for Next: the end of the folder
	Broken, // the disk failed or the volume is damaged
	Refused, // not writable, not allowed, or not a valid name
	Exists,
	Not_Empty,
	Full,
	Busy, // the file is being written, the client or the service has no room for another new file, or the caller gave up
	No_Memory, // from init, when starting or connecting something
	Not_Open, // the open or new file is gone: it was replaced, or the service restarted
}

// Tells whether a path still leads to the same file or folder.
Fs_Identity :: struct {
	size:     u64,
	modified: i64,
	contents: u64, // chosen by the service. Differs for a replacement even if size and time are equal
}

Fs_Channel :: struct #align (4096) {
	turn:         Turn,
	op:           Fs_Op,
	error:        Fs_Error,
	count:        u32, // bytes wanted by Read, and in the response the bytes read
	offset:       u64,
	size:         u64, // response to Open and Next
	is_directory: b32,
	path_count:   u32,
	name_count:   u32, // response to Next, or set for Rename
	path:         [PATH_BYTES_MOST]u8,
	name:         [NAME_BYTES_MOST]u8,
	modified:     i64, // Unix seconds, UTC. 0: unknown after Open and Next, the current time for Keep and Make_Directory
	generation:   u64, // rises with each change at or below the client's root, see fs_watch
	watches:      b32, // by the client: wake it when `generation` rises
	// The last Open, for Reopen. Kept here because the channel outlives the service.
	opened:            Fs_Identity,
	opened_path_count: u32,
	opened_path:       [PATH_BYTES_MOST]u8,
	data:         File_Data,
}
#assert(offset_of(Fs_Channel, data) == 4096)

File_Data :: struct #align (4096) {
	bytes: [FILE_BYTES]u8,
}

fs_error_text :: proc "contextless" (error: Fs_Error) -> string {
	@(static, rodata) texts := [Fs_Error]string {
		.None      = "",
		.No_Volume = "No FAT or exFAT volume there",
		.Not_Found = "Not found",
		.Broken    = "The volume is damaged or the disk failed",
		.Refused   = "Nothing can be changed there, or have that name",
		.Exists    = "Something has that name already",
		.Not_Empty = "The folder is not empty",
		.Full      = "There is no room left",
		.Busy      = "Another program is writing there, or too many files at once",
		.No_Memory = "Not enough memory",
		.Not_Open  = "The file was replaced, or its volume restarted",
	}
	return texts[error] if error <= max(Fs_Error) else texts[.Broken] // shared memory can hold any value
}

// Whether a path cannot leave the folder it is appended to: names separated by single slashes, none of them "." or
// "..". The empty path is the folder itself. Security 3.3 [doc:security#3]
path_is_below :: proc "contextless" (path: string) -> bool {
	start := 0
	for end in 0 ..= len(path) {
		if end < len(path) && path[end] != '/' {
			continue
		}
		if name := path[start:end]; name == "." || name == ".." || (name == "" && path != "") {
			return false
		}
		start = end + 1
	}
	return true
}

// Splits the first name off `path`. False once `path` is empty.
path_next :: proc "contextless" (path: ^string) -> (name: string, ok: bool) {
	if path^ == "" {
		return
	}
	rest := path^
	end := 0
	for end < len(rest) && rest[end] != '/' {
		end += 1
	}
	path^ = rest[min(end + 1, len(rest)):]
	return rest[:end], true
}

// The length of a name in UTF-16 units, as volumes count it. The limit is NAME_UNITS_MOST.
name_units :: proc "contextless" (name: string) -> (count: int) {
	for c in name {
		count += 1 if c < 0x10000 else 2
	}
	return
}

// Cuts a name to at most `units` UTF-16 units, never within a character.
name_cut :: proc "contextless" (name: string, units: int) -> string {
	left := units
	for c, at in name {
		left -= 1 if c < 0x10000 else 2
		if left < 0 {
			return name[:at]
		}
	}
	return name
}

// Makes an alternative to a name that is taken: number 2 of "a.txt" is "a-2.txt", and number 1 the name itself. Cuts the
// part before the number so that the result, plus `room` units for the caller to append, fits into NAME_UNITS_MOST.
name_numbered :: proc "contextless" (into: ^[NAME_BYTES_MOST]u8, name: string, number: int, room := 0) -> string {
	dot := len(name) - len(filepath.ext(name))
	digits: [16]u8
	behind := fmt.bprintf(digits[:], "-%i", number) if number > 1 else ""
	left := NAME_UNITS_MOST - room - len(behind)
	if name_units(name[dot:]) >= left { // too long for an extension: cut it like the rest
		dot = len(name)
	}
	return fmt.bprintf(into[:], "%s%s%s", name_cut(name[:dot], left - name_units(name[dot:])), behind, name[dot:])
}

/*
An arena for up to NAMES_MOST file names. It grows by blocks, as most names take about 20 bytes but any may take
NAME_BYTES_MOST. Names stay in place until names_clear, which keeps the blocks for reuse.
*/
Names :: struct {
	parts: [5][^]u8, // NAMES_LEAST bytes in the first, and twice as many in each next one
	at:    int, // the block being filled
	used:  int, // bytes used in it
}
NAMES_MOST  :: 4096
NAMES_LEAST :: 128 << 10
#assert(NAMES_LEAST * 31 >= (NAMES_MOST + 5) * NAME_BYTES_MOST) // each block may waste the space of one name at its end

names_clear :: proc "contextless" (n: ^Names) {
	n.at, n.used = 0, 0
}

// The bytes of all blocks allocated so far.
names_memory :: proc "contextless" (n: ^Names) -> (bytes: int) {
	for part, i in n.parts {
		bytes += NAMES_LEAST << uint(i) if part != nil else 0
	}
	return
}

names_add :: proc "contextless" (n: ^Names, name: string) -> string {
	count := min(len(name), NAME_BYTES_MOST)
	if n.used + count > NAMES_LEAST << uint(n.at) {
		n.at, n.used = n.at + 1, 0
	}
	if n.parts[n.at] == nil {
		n.parts[n.at] = memory_new(NAMES_LEAST << uint(n.at))
	}
	at := n.parts[n.at][n.used:]
	n.used += copy(at[:count], name)
	return string(at[:count])
}

// -- The client --

// A connection to one volume.
Files :: struct {
	id:       u32,
	volume:   u32, // the partition's number
	writable: bool,
	peer:     sys.Handle,
	region:   sys.Handle,
	channel:  ^Fs_Channel, // nil: not connected
}

files_open :: proc "contextless" (m: ^Message) -> Files {
	return {id = m.id, volume = m.volume, writable = bool(m.writable), peer = m.peer, region = m.region, channel = connect(Fs_Channel, m)}
}

files_close :: proc "contextless" (f: ^Files) {
	connection_close(f.channel, size_of(Fs_Channel) / sys.PAGE_BYTES, f.region, f.peer)
	f^ = {}
}

// Closes a connection and tells init, which frees its slot. files_close alone is for one that init has ended.
files_leave :: proc "contextless" (f: ^Files) {
	if f.channel != nil {
		g_start.request.id = f.id
		request(.Close)
		files_close(f)
	}
}

/*
Sends one request and waits for its response. If the service crashes, init restarts it, and the new one has nothing open:
Read and Next then reopen the same file and try once more. If it was replaced meanwhile, they return Not_Open, so that
nobody takes that for the end of the file. All other requests return Broken. Services 3.9
*/
// [doc:services/03#3]
fs_call :: proc "contextless" (f: ^Files, op: Fs_Op, path := "", name := "", modified: i64 = 0) -> Fs_Error {
	c := f.channel
	if c == nil || (op != .Read && op != .Next) {
		return fs_call_once(f, op, path, name, modified)
	}
	offset, count := c.offset, c.count // the service may overwrite them before it crashes
	error := fs_call_once(f, op)
	if error != .Not_Open {
		return error
	}
	error = fs_call_once(f, .Reopen, string(c.opened_path[:min(c.opened_path_count, PATH_BYTES_MOST)]))
	if error != .None {
		return .Busy if error == .Busy else .Not_Open // Busy: g_fs_wait gave up, and the file may still be the same
	}
	c.offset, c.count = offset, count
	return fs_call_once(f, op)
}

/*
Called instead of sleeping while a volume has not responded since `since_us`, so that a program's window survives a disk
that hangs. It has to sleep until the next event, and may handle whatever does not use the connection g_fs_waited.
Returning false gives up: a request that only reads then returns Busy, and any other goes on waiting. The next request on
that connection first waits for the late response. nil: only sleep. Services 3.14
*/
// [doc:services/03#3]
g_fs_wait: proc "contextless" (since_us: u64) -> bool
g_fs_waited: Files // the connection that g_fs_wait is called for

// Whether an operation leaves the volume as it is, so that a caller can give it up.
fs_only_reads :: proc "contextless" (op: Fs_Op) -> bool {
	return op == .Open || op == .Reopen || op == .Next || op == .Read || op == .Room
}

/*
Returns Busy while a request that was given up has no response yet, and drops that response once it is there. Call this
or fs_await before writing to the channel: until then the service may still write there, and could overwrite the target of
a Move or the bytes of a Write.
*/
fs_free :: proc "contextless" (f: ^Files) -> Fs_Error {
	if f.channel == nil {
		return .Broken
	}
	#partial switch intrinsics.atomic_load(&f.channel.turn) {
	case .Requested: return .Busy
	case .Responded: intrinsics.atomic_compare_exchange_strong(&f.channel.turn, Turn.Responded, Turn.Idle)
	}
	return .None
}

// As fs_free, but waits for the late response. Busy if g_fs_wait gives that up as well.
fs_await :: proc "contextless" (f: ^Files) -> (error: Fs_Error) {
	error = fs_free(f)
	if error != .Busy || g_fs_wait == nil {
		return
	}
	for since := now_us(); error == .Busy; error = fs_free(f) {
		g_fs_waited = f^
		if !g_fs_wait(since) {
			error = fs_free(f)
			break
		}
	}
	sys.event_raise(g_start.wake) // the wait may have consumed an event meant for the main loop
	return
}

@(private)
fs_call_once :: proc "contextless" (f: ^Files, op: Fs_Op, path := "", name := "", modified: i64 = 0) -> Fs_Error {
	fs_await(f) or_return
	fs_begin(f, op, path, name, modified) or_return
	since := now_us() if g_fs_wait != nil else 0
	for fs_busy(f) {
		g_fs_waited = f^
		if g_fs_wait == nil {
			sys.event_wait(g_start.wake)
		} else if !g_fs_wait(since) && fs_only_reads(op) && fs_busy(f) {
			sys.event_raise(g_start.wake)
			return .Busy
		}
	}
	sys.event_raise(g_start.wake) // as in fs_await
	return fs_end(f)
}

// Moves a file or folder. Both paths start at what the client was given.
fs_move :: proc "contextless" (f: ^Files, from, to: string) -> Fs_Error {
	if f.channel == nil || len(to) > PATH_BYTES_MOST {
		return .Refused
	}
	fs_await(f) or_return
	f.channel.count = u32(copy(f.channel.data.bytes[:], to))
	return fs_call(f, .Move, from)
}

// Overwrites part of a file in place, or appends to it. Not atomic: a power cut can leave part of the bytes written.
// Services 3.8 [doc:services/03#3]
fs_write_at :: proc "contextless" (f: ^Files, path: string, offset: u64, bytes: []u8) -> Fs_Error {
	fs_await(f) or_return
	for done := 0; done < len(bytes); {
		count := copy(f.channel.data.bytes[:], bytes[done:])
		f.channel.offset, f.channel.count = offset + u64(done), u32(count)
		fs_call(f, .Write_At, path) or_return
		done += count
	}
	return .None
}

Fs_Room :: struct {
	total, free: u64, // bytes
	unit:        u64, // bytes of a cluster: files and folders take whole ones
}

// Returns the size of a volume and its free space. Refused unless init allows it for this connection (Message.room), and
// for a volume that is never written. What is open stays open. Services 3.10 [doc:services/03#3]
fs_room :: proc "contextless" (f: ^Files) -> (room: Fs_Room, error: Fs_Error) {
	fs_call(f, .Room) or_return
	c := f.channel
	return {c.size, min(c.offset, c.size), max(u64(c.count), 1)}, .None
}

// The findings of a Check so far, and what Repair has done. Services 3.11, 3.12 [doc:services/03#3]
Fs_Check :: struct {
	state:       Fs_Check_State,
	place_count: u32, // of `places`
	done, all:   u64, // clusters, for a progress bar: not exact
	files, folders: u64,
	unit:        u64, // bytes of a cluster
	lost:        u64, // clusters marked as used that belong to no file
	bad:         u64, // clusters marked as bad, which is not damage
	free:        u64, // clusters of a file that are marked as free
	shared:      u64, // clusters that belong to more than one file
	damaged:     u64, // files and folders that cannot be read as a whole
	tails:       u64, // files with clusters past their end, which is harmless
	is_marked:   b32, // the volume is marked dirty: a change was interrupted
	// What Repair would do, or why it cannot:
	pieces:      u32, // files that it would make from the lost clusters
	pairs:       u32, // files with two names, of which it would remove one. See Twice
	problem:     Fs_Problem,
	// What Repair did:
	made:        u32, // files made from lost clusters
	made_in:     u32, // the number in their folder's name, found-<number>
	is_cleared:  b32, // it removed the dirty mark
	removed_count: u32,
	removed:     [CHECK_PAIRS]Fs_Place,
	places:      [CHECK_PLACES]Fs_Place,
}
#assert(size_of(Fs_Check) <= FILE_BYTES)

CHECK_PLACES :: 16 // our choice: more than anybody reads
CHECK_PAIRS :: 4 // our choice: one power cut leaves at most one
CHECK_PATH_BYTES :: 256 // our choice: a longer path loses its start

Fs_Check_State :: enum u32 {
	Going,
	Sound,
	Lost, // the only fault is lost clusters
	Damaged, // other faults too, so the count of lost clusters cannot be trusted
	Changed, // the volume was written meanwhile, which voids the result
}

// Why Repair cannot recover the lost clusters
Fs_Problem :: enum u32 {
	None,
	No_Room, // for the folder found-<number>
	Too_Many, // files to make, or folders with such a name
	No_Memory,
}

Fs_Place :: struct {
	kind:  Fs_Place_Kind,
	count: [2]u32, // bytes in each `path`
	path:  [2][CHECK_PATH_BYTES]u8, // from the root of the volume. The second only for Shared and Twice
}

Fs_Place_Kind :: enum u32 {
	Entry, // a folder with an invalid entry
	Chain, // a file or folder with a broken cluster chain
	Deep, // a folder nested too deeply to check
	Free, // its clusters are marked as free, so a new file would overwrite them
	Shared, // two files that share clusters
	Twice, // one file with two names, as after a power cut during a move. Repair keeps the first
}

// Runs one step of a check, so that other clients get their turn between two steps. Call it while `state` is Going.
// Only for a client with a whole volume. Busy while a file is being written, or another program checks the volume.
fs_check :: proc "contextless" (f: ^Files, stop := false) -> (check: ^Fs_Check, error: Fs_Error) {
	fs_await(f) or_return
	f.channel.count = 1 if stop else 0
	fs_call(f, .Check) or_return
	return (^Fs_Check)(&f.channel.data), .None
}

// As fs_check, but also repairs, and blocks all other writes until it is done. Show the user the result of fs_check first.
fs_repair :: proc "contextless" (f: ^Files) -> (check: ^Fs_Check, error: Fs_Error) {
	fs_call(f, .Repair) or_return
	return (^Fs_Check)(&f.channel.data), .None
}

// Cuts a file in place. A file that is shorter already stays as it is.
fs_truncate :: proc "contextless" (f: ^Files, path: string, size: u64) -> Fs_Error {
	fs_await(f) or_return
	f.channel.offset = size
	return fs_call(f, .Truncate, path)
}

// Sends a request without waiting. Call fs_end for the result once fs_busy returns false.
fs_begin :: proc "contextless" (f: ^Files, op: Fs_Op, path := "", name := "", modified: i64 = 0) -> Fs_Error {
	c := f.channel
	if c == nil {
		return .Broken
	}
	if len(path) > PATH_BYTES_MOST || len(name) > NAME_BYTES_MOST {
		return .Refused
	}
	fs_free(f) or_return
	c.op = op
	c.path_count = u32(copy(c.path[:], path))
	if op == .Keep || op == .Make_Directory {
		c.modified = modified // always, as the date of the last Open is still there
	}
	if op == .Rename {
		c.name_count = u32(copy(c.name[:], name))
	}
	if op == .Open {
		c.opened_path_count = u32(copy(c.opened_path[:], path))
	}
	if _, ok := intrinsics.atomic_compare_exchange_strong(&c.turn, Turn.Idle, Turn.Requested); !ok {
		return .Broken
	}
	sys.event_raise(f.peer)
	return .None
}

fs_busy :: proc "contextless" (f: ^Files) -> bool {
	return intrinsics.atomic_load(&f.channel.turn) == .Requested
}

fs_end :: proc "contextless" (f: ^Files) -> Fs_Error {
	c := f.channel
	error := c.error
	_, responded := intrinsics.atomic_compare_exchange_strong(&c.turn, Turn.Responded, Turn.Idle)
	return error if responded else .Broken
}

// Reads up to `bytes` of the open file from `offset`. Empty at its end. `data` is in the channel: the next call overwrites it.
fs_read :: proc "contextless" (f: ^Files, offset: u64, bytes := FILE_BYTES) -> (data: []u8, error: Fs_Error) {
	fs_await(f) or_return
	c := f.channel
	c.offset, c.count = offset, u32(bytes)
	error = fs_call(f, .Read)
	return c.data.bytes[:min(c.count, FILE_BYTES)] if error == .None else nil, error
}

// Reads the open file from its start until `into` is full or the file ends. After an error, `count` bytes are valid.
fs_load :: proc "contextless" (f: ^Files, into: []u8) -> (count: int, error: Fs_Error) {
	for count < len(into) {
		data := fs_read(f, u64(count), min(len(into) - count, FILE_BYTES)) or_return
		if len(data) == 0 {
			break
		}
		count += copy(into[count:], data)
	}
	return
}

// Fills `into` from the open file at `offset`, or fails. `files` is a ^Files, passed as a rawptr because this is the read
// callback of the readers for .zip, .docx and .xlsx.
fs_fill :: proc "contextless" (files: rawptr, offset: u64, into: []u8) -> bool {
	for done := 0; done < len(into); {
		data, error := fs_read((^Files)(files), offset + u64(done), min(len(into) - done, FILE_BYTES))
		if error != .None || len(data) == 0 {
			return false
		}
		done += copy(into[done:], data)
	}
	return true
}

// Asks the service to wake this program when anything at or below what it was given changes. Pass `seen` to fs_changed.
fs_watch :: proc "contextless" (f: ^Files) -> (seen: u64) {
	if f.channel == nil {
		return 0
	}
	intrinsics.atomic_store(&f.channel.watches, true)
	return intrinsics.atomic_load(&f.channel.generation)
}

// Whether anything changed since `seen`, which it updates. The open file may be replaced by then: Read returns Not_Open,
// so Open it again.
fs_changed :: proc "contextless" (f: ^Files, seen: ^u64) -> bool {
	if f.channel == nil {
		return false
	}
	now := intrinsics.atomic_load(&f.channel.generation)
	changed := now != seen^
	seen^ = now
	return changed
}

// -- The service --

CLIENTS_MOST :: 64 // our choice

@(private)
Fs_Client :: struct {
	using files: Files,
	single:      bool, // `root` is one file, not a folder
	room:        bool, // it may use Room
	root_count:  int,
	root:        [PATH_BYTES_MOST]u8, // the client is confined to this path and what is below
	making:      [PATH_BYTES_MOST]u8, // the path of its last Create, for Keep, which comes without one
	making_count: int,
}

@(private)
g_clients: [CLIENTS_MOST]Fs_Client

// Handles one request that fs_request_handle allowed. `path` starts at the root of the volume. For Move `name` is the
// target, also from the root.
Fs_Handler :: #type proc "contextless" (client: int, c: ^Fs_Channel, op: Fs_Op, path, name: string) -> Fs_Error

// The main loop of a file system service. Calls `gone` when a client disconnects.
fs_serve :: proc "contextless" (handler: Fs_Handler, gone: proc "contextless" (client: int)) -> ! {
	for {
		for m in message_pop() {
			#partial switch m.kind {
			case .Connect:
				if m.service == .Files {
					fs_client_add(m)
				}
			case .Disconnect:
				for &client, i in g_clients {
					if client.channel != nil && client.id == m.id {
						gone(i)
						files_close(&client.files)
					}
				}
			}
		}
		for &client, i in g_clients {
			c := client.channel
			if c == nil || intrinsics.atomic_load(&c.turn) != .Requested {
				continue
			}
			fs_respond(&client, fs_request_handle(&client, i, handler))
		}
		wake_wait()
	}
}

@(private)
fs_client_add :: proc "contextless" (m: ^Message) {
	for &client in g_clients {
		if client.channel != nil {
			continue
		}
		files := files_open(m)
		if files.channel == nil {
			break
		}
		client = {files = files, single = bool(m.single), room = bool(m.room)}
		client.root_count = copy(client.root[:], m.text[:min(m.text_count, PATH_BYTES_MOST)])
		// The service has crashed and this is its next run, which does not know what the client had open.
		if m.restored {
			fs_tell(&client) // the crash may have come between a change and its fs_tell
			if intrinsics.atomic_load(&client.channel.turn) == .Requested {
				op := intrinsics.volatile_load(&client.channel.op)
				fs_respond(&client, .Not_Open if op == .Read || op == .Next else .Broken) // fs_call repeats these two
			}
		}
		return
	}
	connection_drop(m)
}

// Completes an Open or Reopen: `found` is what is at the path now.
fs_opened :: proc "contextless" (c: ^Fs_Channel, op: Fs_Op, found: Fs_Identity, is_directory: bool) -> Fs_Error {
	if op == .Reopen {
		return .None if intrinsics.volatile_load(&c.opened) == found else .Not_Open
	}
	c.opened = found
	c.size, c.modified, c.is_directory, c.offset = found.size, found.modified, b32(is_directory), 0
	return .None
}

@(private)
fs_respond :: proc "contextless" (client: ^Fs_Client, error: Fs_Error) {
	client.channel.error = error
	intrinsics.atomic_store(&client.channel.turn, .Responded)
	sys.event_raise(client.peer)
}

// Checks a request against the client's rights and root, passes it to `handler`, and tells watching clients of the change.
@(private)
fs_request_handle :: proc "contextless" (client: ^Fs_Client, number: int, handler: Fs_Handler) -> Fs_Error {
	@(static) path: [PATH_BYTES_MOST]u8
	@(static) name: [PATH_BYTES_MOST]u8 // for Move, a path as well
	c := client.channel
	op := intrinsics.volatile_load(&c.op)
	#partial switch op {
	case .None, .Open, .Reopen, .Next, .Read:
	case .Room:
		if !client.room {
			return .Refused
		}
	case .Check, .Repair: // both report paths from the whole volume
		if client.single || client.root_count > 0 || op == .Repair && !client.writable {
			return .Refused
		}
	case:
		if !client.writable || op > max(Fs_Op) {
			return .Refused
		}
	}
	// Check private copies, as the client can still change the channel. Its paths are appended to its root.
	at := copy(path[:], client.root[:client.root_count])
	given := int(min(intrinsics.volatile_load(&c.path_count), PATH_BYTES_MOST))
	if given > 0 {
		if client.single || at + 1 + given > len(path) {
			return .Refused
		}
		if at > 0 {
			path[at] = '/'
			at += 1
		}
		first := at
		at += copy(path[at:], c.path[:given])
		if !path_is_below(string(path[first:at])) {
			return .Refused
		}
	}
	name_count := 0
	#partial switch op {
	case .Rename: name_count = copy(name[:], c.name[:min(intrinsics.volatile_load(&c.name_count), NAME_BYTES_MOST)])
	case .Move:
		count := int(intrinsics.volatile_load(&c.count))
		name_count = copy(name[:], client.root[:client.root_count])
		if name_count > 0 && name_count < len(name) {
			name[name_count] = '/'
			name_count += 1
		}
		if count < 1 || count > len(name) - name_count {
			return .Refused
		}
		first := name_count
		name_count += copy(name[name_count:], c.data.bytes[:count])
		if !path_is_below(string(name[first:name_count])) {
			return .Refused
		}
	}
	if at == 0 || (at == client.root_count && !client.single) {
		#partial switch op {
		case .Create, .Remove, .Rename, .Make_Directory, .Move, .Write_At, .Truncate: return .Refused // never the root itself
		}
	}
	if client.single && (op == .Rename || op == .Move) {
		return .Refused
	}
	error := handler(number, c, op, string(path[:at]), string(name[:name_count]))
	if error == .None {
		#partial switch op {
		case .Create:
			client.making_count = copy(client.making[:], path[:at])
		case .Repair:
			fs_change_tell("") // Repair can change any path
		case .Keep:
			fs_change_tell(string(client.making[:client.making_count]))
		case .Remove, .Make_Directory, .Write_At, .Truncate:
			fs_change_tell(string(path[:at]))
		case .Move:
			fs_change_tell(string(path[:at]))
			fs_change_tell(string(name[:name_count]))
		case .Rename:
			fs_change_tell(string(path[:at]))
			for at > 0 && path[at - 1] != '/' {
				at -= 1
			}
			if at + name_count <= len(path) {
				fs_change_tell(string(path[:at + copy(path[at:], name[:name_count])]))
			}
		}
	}
	return error
}

// Tells the clients whose root is above or below the changed path. Others must not learn that something happens elsewhere
// on the volume. Security 3.3 [doc:security#3]
@(private)
fs_change_tell :: proc "contextless" (path: string) {
	for &client in g_clients {
		root := string(client.root[:client.root_count])
		if client.channel != nil && (path_covers(root, path) || path_covers(path, root)) {
			fs_tell(&client)
		}
	}
}

@(private)
fs_tell :: proc "contextless" (client: ^Fs_Client) {
	intrinsics.atomic_add(&client.channel.generation, 1)
	if intrinsics.atomic_load(&client.channel.watches) {
		sys.event_raise(client.peer)
	}
}

// Whether `path` is `above` or below it, ignoring case. Any two characters outside ASCII count as equal, since only the
// volume knows its up-case table: a client may be told of a change that is not its own, but never misses one. It compares
// characters and not bytes, as the two cases of a letter can differ in length: Ⱥ takes two bytes and ⱥ three.
@(private)
path_covers :: proc "contextless" (above, path: string) -> bool {
	if above == "" {
		return true
	}
	rest := path
	for wanted in above {
		if rest == "" {
			return false
		}
		given, count := utf8.decode_rune(transmute([]u8)rest)
		if wanted < 0x80 || given < 0x80 {
			if wanted >= 0x80 || given >= 0x80 || strings.lower(u8(wanted)) != strings.lower(u8(given)) {
				return false
			}
		}
		rest = rest[count:]
	}
	return rest == "" || rest[0] == '/'
}

// -- The disk below a service --

g_block: ^Block_Channel
@(private)
g_block_notify, g_block_arrived: sys.Handle

// Connects to the disk channel among the messages that init sent before the service started.
block_open :: proc "contextless" () -> bool {
	for m in message_pop() {
		if m.kind == .Connect && m.service == .Block {
			return block_connect(m)
		}
	}
	return false
}

block_connect :: proc "contextless" (m: ^Message) -> bool {
	g_block, g_block_notify, g_block_arrived = connect(Block_Channel, m), m.peer, m.arrived
	return g_block != nil
}

// Reads or writes `count` blocks from `first`. `at` is the byte offset in the channel's data.
block_move :: proc "contextless" (op: Block_Op, first: u64, count: u32, at: int) -> bool {
	b := g_block
	for intrinsics.atomic_load(&b.turn) == .Requested { // a request of the service's previous run
		sys.event_wait(g_block_arrived)
	}
	b.op, b.first, b.count, b.at = op, first, count, u32(at)
	intrinsics.atomic_store(&b.turn, .Requested)
	sys.event_raise(g_block_notify)
	for intrinsics.atomic_load(&b.turn) == .Requested {
		sys.event_wait(g_block_arrived)
	}
	return bool(b.ok)
}
