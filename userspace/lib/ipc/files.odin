#+vet !unused-procedures
package ipc

import "base:intrinsics"
import "lib:fmt"
import "lib:strings"
import "lib:sys"

/*
Files: a client sends requests to the service of a volume. Both write the same page, by turns. The
service keeps what the client has open. Services 3
*/

PATH_BYTES_MOST :: 1024 // our choice
NAME_UNITS_MOST :: 255 // of UTF-16, on FAT32 and exFAT
NAME_BYTES_MOST :: 3 * NAME_UNITS_MOST // of UTF-8: what takes four bytes there is two units
FILE_BYTES      :: 64 * 1024 // what one Read or Write moves

Fs_Op :: enum u32 {
	None,
	Open, // the file or folder at `path`
	Next, // the next entry of the open folder from the place `offset` on, which then is the place after it
	Read, // `count` bytes of the open file from `offset` on
	Create, // a file at `path`, in place of one that is there
	Write, // add the first `count` bytes of `data` to it: FILE_BYTES, or less in the last chunk
	Patch, // write the first `count` bytes of `data` over what was written to it, from `offset` on
	Keep, // its end: from now on it is there. Or
	Forget, // everything is as it was
	Remove, // the file or empty folder at `path`
	Rename, // what is at `path`, to `name` in the same folder
	Make_Directory, // an empty one at `path`
	Move, // what is at `path`, to the path that is the first `count` bytes of `data`, with all in it
	Write_At, // the first `count` bytes of `data` into the file at `path` itself, from `offset` on, which is its end at most
	Truncate, // cuts the file at `path` to `offset` bytes, or fewer if it has fewer
	Reopen, // the file or folder at `path`, if it still is what `opened` says, see fs_call
	Room, // how many bytes the volume has, in `size`, how many are free, in `offset`, and how many it gives at a time, in `count`
	Check, // goes on with looking over the whole volume for damage, or begins. `data` then has a Fs_Check. With `count` 1: stop
	Repair, // the same, and then puts right what can be without losing anything
}

Fs_Error :: enum u32 {
	None,
	No_Volume, // the partition holds no volume that the service reads; from init: none can be written, for what needs one
	Not_Found, // or, after Next, the end of the folder
	Broken, // the disk failed or the volume is damaged
	Refused, // nothing can be written there or have that name
	Exists, // something has that name already
	Not_Empty,
	Full,
	Busy, // that file is being written, or the client already writes one, or too many are being written there
	No_Memory, // from init: for what was to be started or connected
	Not_Open, // what was open to read or to write is not any more: another file took its name, or the service started again
}

// Tells a file or folder from another that has its path later.
Fs_Identity :: struct {
	size:     u64, // as in the channel
	modified: i64,
	contents: u64, // other ones have another number, also if size and time are the same
}

Fs_Channel :: struct #align (4096) {
	turn:         Turn,
	op:           Fs_Op,
	error:        Fs_Error,
	count:        u32, // of a Read; in the response, what there was
	offset:       u64,
	size:         u64, // the response to Open and Next
	is_directory: b32,
	path_count:   u32,
	name_count:   u32, // in the response to Next, and for Rename
	path:         [PATH_BYTES_MOST]u8,
	name:         [NAME_BYTES_MOST]u8,
	// Seconds since 1970 in UTC. In the response to Open and Next 0 is not known; for Keep and Make_Directory it is now.
	modified:     i64,
	generation:   u64, // rises when something at or below what the client was given has changed, see fs_watch
	watches:      b32, // by the client: it wants to be woken then
	// What the last Open has found, and by which path. They outlive the service, for Reopen.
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
	return texts[error] if error <= max(Fs_Error) else texts[.Broken] // it may come from outside
}

// True for a path that can only lead down from wherever it is put: names with a slash between them, and
// none of them empty, "." or "..". Security 3.3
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

// Takes the first name off a path of names with a slash between them. False once there is none.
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

// How long a name is on a volume, which is what counts against NAME_UNITS_MOST.
name_units :: proc "contextless" (name: string) -> (count: int) {
	for c in name {
		count += 1 if c < 0x10000 else 2
	}
	return
}

// The start of a name that has so many units at most, up to a whole character.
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

// A name for what may not take the place of something: "a-2.txt" is the second for "a.txt". The part in front of the
// number is cut if the volume could not take the name otherwise, with `room` for more units behind it.
name_numbered :: proc "contextless" (into: ^[NAME_BYTES_MOST]u8, name: string, number: int, room := 0) -> string {
	dot := len(name)
	for i := len(name) - 1; i > 0; i -= 1 {
		if name[i] == '.' {
			dot = i
			break
		}
	}
	digits: [16]u8
	behind := fmt.bprintf(digits[:], "-%i", number) if number > 1 else ""
	left := NAME_UNITS_MOST - room - len(behind)
	if name_units(name[dot:]) >= left { // that is no ending of a file
		dot = len(name)
	}
	return fmt.bprintf(into[:], "%s%s%s", name_cut(name[:dot], left - name_units(name[dot:])), behind, name[dot:])
}

/*
Many names one after another, as lists of files have them: most take 20 bytes or so, and none of them 765. What names_add
returns stays where it is until names_clear, which keeps the memory. For up to NAMES_MOST names.
*/
Names :: struct {
	parts: [5][^]u8, // of NAMES_LEAST bytes, and each has twice as many as the one before
	at:    int, // the part that is being filled
	used:  int, // bytes of that
}
NAMES_MOST  :: 4096
NAMES_LEAST :: 128 << 10
#assert(NAMES_LEAST * 31 >= (NAMES_MOST + 5) * NAME_BYTES_MOST) // all parts, each with room left for a name that did not fit

names_clear :: proc "contextless" (n: ^Names) {
	n.at, n.used = 0, 0
}

// What it has taken so far.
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

// A connection to one volume, as its message told.
Files :: struct {
	id:       u32,
	volume:   u32,
	writable: bool,
	peer:     sys.Handle,
	region:   sys.Handle,
	channel:  ^Fs_Channel, // nil: there is none
}

files_open :: proc "contextless" (m: ^Message) -> Files {
	return {id = m.id, volume = m.volume, writable = bool(m.writable), peer = m.peer, region = m.region, channel = connect(Fs_Channel, m)}
}

files_close :: proc "contextless" (f: ^Files) {
	connection_close(f.channel, size_of(Fs_Channel) / sys.PAGE_BYTES, f.region, f.peer)
	f^ = {}
}

// Gives a connection back for good, so that there is room for others.
files_leave :: proc "contextless" (f: ^Files) {
	if f.channel != nil {
		g_start.request.id = f.id
		request(.Close)
		files_close(f)
	}
}

/*
One request and its response. A service that ends meanwhile is started again, and responds Broken. It knows nothing of
what was open, so a Read or Next opens that once more and goes on, but only if it is still the same. If not, that is
Not_Open, and never what an end looks like. Services 3.9
*/
fs_call :: proc "contextless" (f: ^Files, op: Fs_Op, path := "", name := "", modified: i64 = 0) -> Fs_Error {
	c := f.channel
	if c == nil || (op != .Read && op != .Next) {
		return fs_call_once(f, op, path, name, modified)
	}
	offset, count := c.offset, c.count // a service that ended in the middle may have written there
	error := fs_call_once(f, op)
	if error != .Not_Open {
		return error
	}
	if fs_call_once(f, .Reopen, string(c.opened_path[:min(c.opened_path_count, PATH_BYTES_MOST)])) != .None {
		return .Not_Open
	}
	c.offset, c.count = offset, count
	return fs_call_once(f, op)
}

/*
What a program does while a volume has not responded since `since_us`, so that a disk that hangs does not stop its window:
sleep until anything happens, and take in what needs no volume. The connection in use has to stay as it is. False gives up,
which only what changes nothing can: that is Busy. What is asked for next on this connection first waits until the volume has
responded after all, in the same way. nil: only sleep. Services 3.14
*/
g_fs_wait: proc "contextless" (since_us: u64) -> bool
g_fs_waited: Files // the connection that it is called for

// Whether nothing on the volume changes by it, so that it can be given up.
fs_only_reads :: proc "contextless" (op: Fs_Op) -> bool {
	return op == .Open || op == .Reopen || op == .Next || op == .Read || op == .Room
}

/*
Busy until a request that was given up has its response, which is thrown away here. Until then the service may still write
to the channel. So whoever puts something there before fs_begin asks this first: else a late response could take the place
of the path that a file is moved to, or of the bytes that go into it.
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

// The same, but it waits for that response as for any other. Busy if that was given up as well.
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
	sys.event_raise(g_start.wake) // whatever else that was for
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
	sys.event_raise(g_start.wake) // whatever else that was for
	return fs_end(f)
}

// Gives a file or folder another place on the volume, or in what the client was given of it.
fs_move :: proc "contextless" (f: ^Files, from, to: string) -> Fs_Error {
	if f.channel == nil || len(to) > PATH_BYTES_MOST {
		return .Refused
	}
	fs_await(f) or_return
	f.channel.count = u32(copy(f.channel.data.bytes[:], to))
	return fs_call(f, .Move, from)
}

// Writes over a part of a file, or on at its end. It is no whole new file as with Create: if the power goes in the
// middle, a part of it is there. Services 3.8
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

// How much there is on a volume, for whoever has all of it.
Fs_Room :: struct {
	total, free: u64, // bytes
	unit:        u64, // whatever takes room takes a multiple of that
}

// Nobody else learns that, and neither does anybody of a volume that is never written: that is Refused. It changes
// nothing about what is open. Services 3.10
fs_room :: proc "contextless" (f: ^Files) -> (room: Fs_Room, error: Fs_Error) {
	fs_call(f, .Room) or_return
	c := f.channel
	return {c.size, min(c.offset, c.size), max(u64(c.count), 1)}, .None
}

// What was found on a volume so far, and what Repair has done there. Services 3.11, 3.12
Fs_Check :: struct {
	state:       Fs_Check_State,
	place_count: u32,
	done, all:   u64, // clusters looked at, about
	files, folders: u64,
	unit:        u64, // bytes of a cluster
	lost:        u64, // clusters that are taken, and nothing leads there
	bad:         u64, // those among them that the disk is said not to keep, which is as it should be
	free:        u64, // clusters that something leads to, and that are marked as free
	shared:      u64, // clusters that something led to before
	damaged:     u64, // folders and files of which not all can be known
	tails:       u64, // files whose chain of clusters goes on behind their end, which harms nothing
	is_marked:   b32, // a change to the volume did not come to its end
	// What Repair would do, or could not:
	pieces:      u32, // files that it makes of the lost clusters
	pairs:       u32, // of two names for the same file, one goes. The places say which: Twice
	problem:     Fs_Problem,
	// What it did:
	made:        u32, // files, of lost clusters
	made_in:     u32, // the folder for them is found-<this>
	is_cleared:  b32, // the volume is not marked any more
	removed_count: u32,
	removed:     [CHECK_PAIRS]Fs_Place,
	places:      [CHECK_PLACES]Fs_Place,
}
#assert(size_of(Fs_Check) <= FILE_BYTES)

CHECK_PLACES :: 16 // our choice: more than anybody reads
CHECK_PAIRS :: 4 // our choice: one power cut leaves one at most
CHECK_PATH_BYTES :: 256 // our choice: a longer path is cut at its start

Fs_Check_State :: enum u32 {
	Going,
	Sound,
	Lost, // only clusters that nothing leads to
	Damaged, // more than that, so nobody can be sure which clusters are lost
	Changed, // somebody wrote to the volume meanwhile, so nothing is known
}

// Why Repair leaves lost clusters as they are
Fs_Problem :: enum u32 {
	None,
	No_Room, // for the folder
	Too_Many, // files, or folders of that name
	No_Memory,
}

Fs_Place :: struct {
	kind:  Fs_Place_Kind,
	count: [2]u32,
	path:  [2][CHECK_PATH_BYTES]u8, // from the top of the volume. The second is for Shared
}

Fs_Place_Kind :: enum u32 {
	Entry, // a folder with an entry that makes no sense
	Chain, // a file or folder whose clusters are not all there
	Deep, // a folder too far down to look into
	Free, // its clusters are marked as free, so the next file takes them
	Shared, // two that have the same clusters
	Twice, // that too, but only the names differ, as when the power goes while a file is moved. The first one stays
}

// One step of it, after which others get their turn. It is over once `state` is not Going. Only for whoever has a whole
// volume. Busy while a file is being written there, or if another program is looking.
fs_check :: proc "contextless" (f: ^Files, stop := false) -> (check: ^Fs_Check, error: Fs_Error) {
	fs_await(f) or_return
	f.channel.count = 1 if stop else 0
	fs_call(f, .Check) or_return
	return (^Fs_Check)(&f.channel.data), .None
}

// The same, but it changes the volume, and nobody else can until it is over. Ask the user first, with what fs_check says.
fs_repair :: proc "contextless" (f: ^Files) -> (check: ^Fs_Check, error: Fs_Error) {
	if f.channel == nil {
		return nil, .Broken
	}
	fs_call(f, .Repair) or_return
	return (^Fs_Check)(&f.channel.data), .None
}

fs_truncate :: proc "contextless" (f: ^Files, path: string, size: u64) -> Fs_Error {
	fs_await(f) or_return
	f.channel.offset = size
	return fs_call(f, .Truncate, path)
}

// The same for whoever cannot wait: fs_begin, and once fs_busy says no, fs_end.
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
		c.modified = modified // or else what the last Open found would still be there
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

// The next chunk of the open file, from `offset` on; empty at its end. It stays until the next call.
fs_read :: proc "contextless" (f: ^Files, offset: u64, bytes := FILE_BYTES) -> (data: []u8, error: Fs_Error) {
	fs_await(f) or_return
	c := f.channel
	c.offset, c.count = offset, u32(bytes)
	error = fs_call(f, .Read)
	return c.data.bytes[:min(c.count, FILE_BYTES)] if error == .None else nil, error
}

// Reads the file that is open from its start, until `into` is full or the file ends. If there is an error, what
// came before it is there.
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

// Reads all of `into` from the file that is open, from `offset` on, or fails. It is what the readers of `.zip`, `.docx` and
// `.xlsx` call for their bytes, so the ^Files comes as a rawptr.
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

// Saves a file of at most FILE_BYTES as a whole, or leaves what was there.
fs_save :: proc "contextless" (f: ^Files, path, text: string) -> Fs_Error {
	fs_call(f, .Create, path) or_return
	f.channel.count = u32(copy(f.channel.data.bytes[:], text))
	if error := fs_call(f, .Write); error != .None {
		fs_call(f, .Forget)
		return error
	}
	return fs_call(f, .Keep)
}
// Has the service wake this program when the file changes, or something in the folder. `seen` is for fs_changed.
fs_watch :: proc "contextless" (f: ^Files) -> (seen: u64) {
	if f.channel == nil {
		return 0
	}
	intrinsics.atomic_store(&f.channel.watches, true)
	return intrinsics.atomic_load(&f.channel.generation)
}

// Whether something has changed since the last time that this said so. What was open may be another file by now, or
// gone: a Read of that is Not_Open, so Open it again.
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
	single:      bool,
	room:        bool, // it may ask how much there is
	root_count:  int,
	root:        [PATH_BYTES_MOST]u8, // what the client is confined to
	making:      [PATH_BYTES_MOST]u8, // the path of its last Create, which a Keep does not say again
	making_count: int,
}

@(private)
g_clients: [CLIENTS_MOST]Fs_Client

// Handles one request: with `path` from the top of the volume, and data in the channel.
Fs_Handler :: #type proc "contextless" (client: int, c: ^Fs_Channel, op: Fs_Op, path, name: string) -> Fs_Error

// Serves whoever init connects, for ever. `gone` is told of a client that left.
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
		// A request to the one before us: what it knew of this client is gone.
		if m.restored {
			fs_tell(&client) // it may have ended between a change and telling of it
			if intrinsics.atomic_load(&client.channel.turn) == .Requested {
				op := intrinsics.volatile_load(&client.channel.op)
				fs_respond(&client, .Not_Open if op == .Read || op == .Next else .Broken) // those two can be done again
			}
		}
		return
	}
	connection_drop(m)
}

// The response to Open and Reopen, once the service has found what is at the path.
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
	case .Check, .Repair: // tells names from everywhere
		if client.single || client.root_count > 0 || op == .Repair && !client.writable {
			return .Refused
		}
	case:
		if !client.writable || op > max(Fs_Op) {
			return .Refused
		}
	}
	// Our own copies, as the client can still write there. What it asks for goes behind its root.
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
		case .Create, .Remove, .Rename, .Make_Directory, .Move, .Write_At, .Truncate: return .Refused // its root itself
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
			fs_change_tell("") // it can be anywhere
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

// Tells of a change to all clients that could see it anyway, and to nobody else: that something happens elsewhere
// on the volume is not theirs to know. Security 3.3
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

// Whether `path` is `above` or below it. The case of letters makes no difference on these volumes; of those that are
// not ASCII only the length is compared, so a client may be told of too much, but never of too little.
@(private)
path_covers :: proc "contextless" (above, path: string) -> bool {
	if above == "" {
		return true
	}
	if len(path) < len(above) || (len(path) > len(above) && path[len(above)] != '/') {
		return false
	}
	for i in 0 ..< len(above) {
		if above[i] < 0x80 && path[i] < 0x80 && strings.lower(above[i]) != strings.lower(path[i]) {
			return false
		}
	}
	return true
}

// -- The disk below a service --

g_block: ^Block_Channel
@(private)
g_block_notify, g_block_arrived: sys.Handle

// Finds the channel among the first messages.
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

// Moves whole blocks between the disk and `at` in the channel's data.
block_move :: proc "contextless" (op: Block_Op, first: u64, count: u32, at: int) -> bool {
	b := g_block
	for intrinsics.atomic_load(&b.turn) == .Requested { // by the one before us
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
