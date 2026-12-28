/*
WASI preview 1 for modules of lib:wasm: files, arguments, clocks, and the like for programs that were made for the
command line. As https://github.com/WebAssembly/WASI/blob/wasi-0.1/preview1/docs.md has it, version 0.1; the short form
`#path_open` below is a place in there.

All functions of it are here, but those for sockets, signals, links, and setting times only say that they are not
supported. A module only has what the caller gives it: folders as connections that are confined to them, two streams for
its output and one for its input. Services 67
*/
package wasi

import "base:intrinsics"
import "lib:ipc"
import "lib:strings"
import "lib:wasm"

MODULE       :: "wasi_snapshot_preview1" // #wasi_snapshot_preview1
FDS_MOST     :: 64 // our choice: open at once, with the folders and streams
FOLDERS_MOST :: 16 // our choice, and as many as init gives a program
BLOCKS_MOST  :: 1024 // our choice: of BLOCK_BYTES, for files that are written

// What the module's streams, and its random numbers, are. Only `write` may wait.
Streams :: struct {
	user_ptr: rawptr,
	// Up to all of `into`. `over`: nothing comes any more. Without room it only says whether there is something
	read:     proc "contextless" (user_ptr: rawptr, into: []u8) -> (count: int, ready, over: bool),
	write:    proc "contextless" (user_ptr: rawptr, is_error: bool, data: []u8),
	flush:    proc "contextless" (user_ptr: rawptr), // before anything waits
	random:   proc "contextless" (user_ptr: rawptr, into: []u8),
	terminal: bool, // a person looks at the output while it comes
}

// One module as it runs. The caller owns the memory, sets the fields up to `streams`, and calls `open` and `link`.
Wasi :: struct {
	args, env:    []string, // the first of args is the name of the program; of env, each is NAME=value
	streams:      Streams,
	module:       ^wasm.Module,
	exit_code:    u32, // once a call has returned wasm.Trap.Exit
	started_us:   u64,
	links:        [FUNCTIONS]Link,
	fds:          [FDS_MOST]Fd,
	nodes:        [FDS_MOST]Node,
	folders:      [FOLDERS_MOST]Folder,
	folder_count: int,
	blocks:       []u8, // files that are written, until they are closed
	next:         [BLOCKS_MOST]u16, // the block behind each one, in a file or among the free ones, plus 1
	free:         u16, // the first of those, plus 1
}

@(private)
Link :: struct {
	wasi:     ^Wasi,
	func:     wasm.Func,
	function: ^Function,
	types:    [9]wasm.Value_Type,
}

// #errno
Errno :: enum u16 {
	Success     = 0,
	Again       = 6,
	Badf        = 8,
	Busy        = 10,
	Exist       = 20,
	Fault       = 21,
	Fbig        = 22,
	Ilseq       = 25,
	Inval       = 28,
	Io          = 29,
	Isdir       = 31,
	Mfile       = 33,
	Nametoolong = 37,
	Noent       = 44,
	Nospc       = 51,
	Nosys       = 52,
	Notdir      = 54,
	Notempty    = 55,
	Notsock     = 57,
	Notsup      = 58,
	Overflow    = 61,
	Perm        = 63,
	Rofs        = 69,
	Spipe       = 70,
	Xdev        = 75,
	Notcapable  = 76,
}

@(private)
Function :: struct {
	name:   string,
	params: string, // i for an i32, I for an i64
	run:    proc "contextless" (w: ^Wasi, v: []u64) -> Errno,
}

@(private)
FUNCTIONS :: 46

@(private, rodata)
functions := [FUNCTIONS]Function {
	{"args_get", "ii", args_get},
	{"args_sizes_get", "ii", args_sizes_get},
	{"environ_get", "ii", environ_get},
	{"environ_sizes_get", "ii", environ_sizes_get},
	{"clock_res_get", "ii", clock_res_get},
	{"clock_time_get", "iIi", clock_time_get},
	{"fd_advise", "iIIi", fd_advise},
	{"fd_allocate", "iII", fd_allocate},
	{"fd_close", "i", fd_close},
	{"fd_datasync", "i", fd_sync},
	{"fd_fdstat_get", "ii", fd_fdstat_get},
	{"fd_fdstat_set_flags", "ii", fd_fdstat_set_flags},
	{"fd_fdstat_set_rights", "iII", not_supported},
	{"fd_filestat_get", "ii", fd_filestat_get},
	{"fd_filestat_set_size", "iI", fd_filestat_set_size},
	{"fd_filestat_set_times", "iIIi", not_supported},
	{"fd_pread", "iiiIi", fd_pread},
	{"fd_prestat_get", "ii", fd_prestat_get},
	{"fd_prestat_dir_name", "iii", fd_prestat_dir_name},
	{"fd_pwrite", "iiiIi", fd_pwrite},
	{"fd_read", "iiii", fd_read},
	{"fd_readdir", "iiiIi", fd_readdir},
	{"fd_renumber", "ii", fd_renumber},
	{"fd_seek", "iIii", fd_seek},
	{"fd_sync", "i", fd_sync},
	{"fd_tell", "ii", fd_tell},
	{"fd_write", "iiii", fd_write},
	{"path_create_directory", "iii", path_create_directory},
	{"path_filestat_get", "iiiii", path_filestat_get},
	{"path_filestat_set_times", "iiiiIIi", not_supported},
	{"path_link", "iiiiiii", not_supported},
	{"path_open", "iiiiiIIii", path_open},
	{"path_readlink", "iiiiii", path_readlink},
	{"path_remove_directory", "iii", path_remove_directory},
	{"path_rename", "iiiiii", path_rename},
	{"path_symlink", "iiiii", not_supported},
	{"path_unlink_file", "iii", path_unlink_file},
	{"poll_oneoff", "iiii", poll_oneoff},
	{"proc_exit", "i", nil},
	{"proc_raise", "i", not_there},
	{"sched_yield", "", sched_yield},
	{"random_get", "ii", random_get},
	{"sock_accept", "iii", no_socket},
	{"sock_recv", "iiiiii", no_socket},
	{"sock_send", "iiiii", no_socket},
	{"sock_shutdown", "ii", no_socket},
}

/*
Begins anew, with the streams as 0, 1, and 2 and no folders. `memory` is for files that are written: they are all in
there until they are closed. The streams, `args`, and `env` stay as they are.
*/
open :: proc "contextless" (w: ^Wasi, memory: []u8) {
	w.exit_code, w.started_us, w.folder_count = 0, ipc.now_us(), 0
	intrinsics.mem_zero(&w.fds, size_of(w.fds))
	intrinsics.mem_zero(&w.nodes, size_of(w.nodes))
	w.fds[0] = {kind = .Input, readable = true}
	w.fds[1] = {kind = .Output, writable = true}
	w.fds[2] = {kind = .Error, writable = true}
	count := min(len(memory) / BLOCK_BYTES, BLOCKS_MOST)
	w.blocks, w.free = memory[:count * BLOCK_BYTES], 0
	#reverse for &next, i in w.next[:count] {
		next, w.free = w.free, u16(i + 1)
	}
}

// Sets all functions of WASI among the imports of a module that is open. Those with other names are for the caller.
link :: proc "contextless" (w: ^Wasi, m: ^wasm.Module) {
	@(static, rodata) errno := [1]wasm.Value_Type{.I32}
	w.module = m
	for &f, i in functions {
		l := &w.links[i]
		l^ = {wasi = w, function = &f}
		for j in 0 ..< len(f.params) {
			l.types[j] = .I32 if f.params[j] == 'i' else .I64
		}
		l.func.type.params = l.types[:len(f.params)]
		if f.run != nil {
			l.func.type.results = errno[:]
		}
		l.func.host, l.func.user_ptr = function_call, l
	}
	for &i in m.imports {
		if i.kind != .Func || i.module != MODULE {
			continue
		}
		for &l in w.links {
			if l.function.name == i.name {
				i.func = &l.func
				break
			}
		}
	}
}

@(private)
function_call :: proc "contextless" (user_ptr: rawptr, values: []u64) -> wasm.Trap {
	l := (^Link)(user_ptr)
	for i in 0 ..< len(l.function.params) {
		if l.function.params[i] == 'i' {
			values[i] = u64(u32(values[i]))
		}
	}
	if l.function.run == nil { // #proc_exit
		l.wasi.exit_code = u32(values[0])
		return .Exit
	}
	values[0] = u64(l.function.run(l.wasi, values))
	return .None
}

// -- The memory of the module, which may not have what it says --

@(private)
span :: proc "contextless" (w: ^Wasi, at, count: u64) -> (bytes: []u8, error: Errno) {
	m := w.module.memory
	if m == nil {
		return nil, .Fault
	}
	size := u64(m.pages) * wasm.PAGE_BYTES
	if at > size || count > size - at {
		return nil, .Fault
	}
	return m.bytes[at:][:count], .Success
}

@(private)
get :: proc "contextless" (w: ^Wasi, at: u64, $T: typeid) -> (value: T, error: Errno) {
	bytes := span(w, at, size_of(T)) or_return
	return intrinsics.unaligned_load((^T)(raw_data(bytes))), .Success
}

@(private)
set :: proc "contextless" (w: ^Wasi, at: u64, value: $T) -> Errno {
	bytes := span(w, at, size_of(T)) or_return
	intrinsics.unaligned_store((^T)(raw_data(bytes)), value)
	return .Success
}

// Before anything is read or written: whether all of a list is there, and how many bytes it has fit in the result.
@(private)
vectors_check :: proc "contextless" (w: ^Wasi, list, count: u64) -> Errno {
	total := u64(0)
	for i in 0 ..< count {
		bytes := vector(w, list, i) or_return
		total += u64(len(bytes))
		if total > u64(max(u32)) {
			return .Inval
		}
	}
	return .Success
}

// The next of a list of #iovec or #ciovec
@(private)
vector :: proc "contextless" (w: ^Wasi, list, index: u64) -> (bytes: []u8, error: Errno) {
	at := get(w, list + index * 8, u32) or_return
	count := get(w, list + index * 8 + 4, u32) or_return
	return span(w, u64(at), u64(count))
}

// -- Arguments and environment --

@(private)
strings_sizes :: proc "contextless" (w: ^Wasi, list: []string, v: []u64) -> Errno {
	bytes := 0
	for s in list {
		bytes += len(s) + 1
	}
	set(w, v[0], u32(len(list))) or_return
	return set(w, v[1], u32(bytes))
}

// The places of all, and then each with a 0 behind it
@(private)
strings_get :: proc "contextless" (w: ^Wasi, list: []string, v: []u64) -> Errno {
	at := v[1]
	for s, i in list {
		set(w, v[0] + u64(i) * 4, u32(at)) or_return
		into := span(w, at, u64(len(s)) + 1) or_return
		copy(into, s)
		into[len(s)] = 0
		at += u64(len(into))
	}
	return .Success
}

@(private)
args_sizes_get :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #args_sizes_get
	return strings_sizes(w, w.args, v)
}

@(private)
args_get :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #args_get
	return strings_get(w, w.args, v)
}

@(private)
environ_sizes_get :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #environ_sizes_get
	return strings_sizes(w, w.env, v)
}

@(private)
environ_get :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #environ_get
	return strings_get(w, w.env, v)
}

// -- Clocks, in billionths of a second --

@(private)
Clock :: enum u64 { // #clockid
	Realtime,
	Monotonic,
	Process, // nobody counts the time that a program has had a processor, so both of these say how long it has run
	Thread,
}

@(private)
clock_now :: proc "contextless" (w: ^Wasi, clock: u64) -> (now: u64, error: Errno) {
	us := ipc.now_us()
	switch Clock(clock) {
	case .Realtime:
		unix := ipc.now_unix()
		for us / 1_000_000 != ipc.now_us() / 1_000_000 { // a second ended between the two, which would count it twice
			us, unix = ipc.now_us(), ipc.now_unix()
		}
		return u64(unix) * 1_000_000_000 + us % 1_000_000 * 1000, .Success
	case .Monotonic:        return us * 1000, .Success
	case .Process, .Thread: return (us - w.started_us) * 1000, .Success
	}
	return 0, .Inval
}

@(private)
clock_res_get :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #clock_res_get
	clock_now(w, v[0]) or_return
	return set(w, v[1], u64(1000))
}

@(private)
clock_time_get :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #clock_time_get
	now := clock_now(w, v[0]) or_return
	return set(w, v[2], now)
}

// -- The rest --

@(private)
random_get :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno { // #random_get
	into := span(w, v[0], v[1]) or_return
	w.streams.random(w.streams.user_ptr, into)
	return .Success
}

@(private)
sched_yield :: proc "contextless" (w: ^Wasi, _: []u64) -> Errno { // #sched_yield
	w.streams.flush(w.streams.user_ptr)
	return .Success
}

@(private)
not_supported :: proc "contextless" (_: ^Wasi, _: []u64) -> Errno {
	return .Notsup
}

@(private)
not_there :: proc "contextless" (_: ^Wasi, _: []u64) -> Errno {
	return .Nosys
}

@(private)
no_socket :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno {
	fd_find(w, v[0]) or_return
	return .Notsock
}

/*
Waits for a time, or until there is something to read. Files and the output are always ready.
#poll_oneoff, with a list of #subscription and one of #event
*/
@(private)
poll_oneoff :: proc "contextless" (w: ^Wasi, v: []u64) -> Errno {
	SUBSCRIPTION :: 48
	EVENT        :: 32
	count := v[2]
	if count == 0 {
		return .Inval
	}
	span(w, v[0], count * SUBSCRIPTION) or_return
	span(w, v[1], count * EVENT) or_return
	started := ipc.now_us()
	for {
		events := u64(0)
		deadline := max(u64)
		now := ipc.now_us()
		for i in 0 ..< count {
			at := v[0] + i * SUBSCRIPTION
			userdata := get(w, at, u64) or_return
			tag := get(w, at + 8, u8) or_return
			error := Errno.Success
			ready, bytes := false, u64(0)
			switch tag {
			case 0: // #subscription_clock
				clock := get(w, at + 16, u32) or_return
				timeout := get(w, at + 24, u64) or_return
				flags := get(w, at + 40, u16) or_return
				time: u64
				time, error = clock_now(w, u64(clock))
				from := started
				if flags & 1 != 0 { // a time, and not how long from the start
					from, timeout = now, timeout - time if timeout > time else 0
				}
				end := from + timeout / 1000 + u64(timeout % 1000 != 0)
				ready = error != .Success || now >= end
				deadline = min(deadline, end)
			case 1, 2: // #subscription_fd_readwrite
				number := get(w, at + 16, u32) or_return
				fd: ^Fd
				fd, error = fd_find(w, u64(number))
				ready = true
				if error == .Success && fd.kind == .Input && tag == 1 {
					_, some, over := w.streams.read(w.streams.user_ptr, nil)
					ready, bytes = some || over, u64(some)
				} else if error == .Success && fd.kind == .File && tag == 1 {
					size := w.nodes[fd.node].size
					bytes = size - fd.offset if size > fd.offset else 0
				}
			case: return .Inval
			}
			if ready {
				to := v[1] + events * EVENT
				set(w, to, userdata) or_return
				set(w, to + 8, u16(error)) or_return
				set(w, to + 10, u16(tag)) or_return
				set(w, to + 16, bytes) or_return
				set(w, to + 24, u64(0)) or_return
				events += 1
			}
		}
		if events > 0 {
			return set(w, v[3], u32(events))
		}
		w.streams.flush(w.streams.user_ptr)
		ipc.wake_wait(deadline if deadline != max(u64) else 0)
	}
}

@(private)
errno_of :: proc "contextless" (error: ipc.Fs_Error) -> Errno {
	#partial switch error {
	case .None:      return .Success
	case .Not_Found: return .Noent
	case .Refused:   return .Perm
	case .Exists:    return .Exist
	case .Not_Empty: return .Notempty
	case .Full:      return .Nospc
	case .Busy:      return .Busy
	}
	return .Io
}

// For people: why `finish` could not keep a file
errno_text :: proc "contextless" (error: Errno) -> string {
	#partial switch error {
	case .Success: return ""
	case .Nospc:   return "there is no room left"
	case .Perm:    return "nothing can be written there, or have that name"
	case .Busy:    return "another program is writing that"
	case .Noent:   return "the folder is gone"
	}
	return "the disk failed"
}

// A number for a file, by which programs tell files apart: FNV-1a, http://www.isthe.com/chongo/tech/comp/fnv/
@(private)
path_hash :: proc "contextless" (folder: int, path: string, name := "") -> u64 {
	add :: proc "contextless" (hash: ^u64, text: string) {
		for i in 0 ..< len(text) {
			hash^ = (hash^ ~ u64(strings.lower(text[i]))) * 1099511628211
		}
	}
	hash := u64(14695981039346656037) ~ u64(folder + 1)
	add(&hash, path)
	if name != "" {
		add(&hash, "/" if path != "" else "")
		add(&hash, name)
	}
	return hash
}
