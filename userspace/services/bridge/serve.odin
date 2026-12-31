package bridge

import "lib:fmt"
import "lib:ipc"
import "lib:net/mesh"
import "lib:strings"

/*
What is done for other machines, a stream for each thing. None has more than the list lets it: `fs` and `cpu` reach the
folders that are exported to that machine and nothing beside them, as with exportfs of Plan 9, whose client
chooses what it wants and whose server decides what there is. http://doc.cat-v.org/plan_9/4th_edition/papers/net/,
6.1. A line of `cpu` runs in a terminal of its own that init confines to them, so that not even this program has to be
trusted with it. [doc:services/76-mesh#76] (76.4 and 76.5)

  rpc         a request, as a line of JSON, and its response
  fs list     a line for each entry: d or f, its size, when it was modified, and its name, with tabs between. What is
              exported if no folder is named
  fs stat     the same for one
  fs read     its bytes
  fs write    the other way around. The file is there once all has come, and its old one until then
  fs make     a folder
  fs remove   a file or an empty folder
  cpu         the words of a line, as headless.odin of the terminal takes them. What is sent is its input. Back come
              pieces with a letter and their length in 3 bytes in front: o output, e what a person would be told, and x
              how it ended: a code in 4 bytes, and a text
*/

PIECE_BYTES :: 8 * 1024 // our choice
ENTRY_BYTES :: ipc.PATH_BYTES_MOST + 64
MESH_FOLDER :: ".ragnarok" // is exported to nobody: it has the keys

Task :: struct {
	stream:   ^mesh.Stream, // nil: a free row
	files:    ^ipc.Files, // of what is being written
	offset:   u64,
	size:     u64, // of what is being read, and
	modified: i64,
	began:    bool,
	fed:      bool, // the line has all its input
	stopped:  bool,
	until:    u64, // the request, or the next piece of a file, has to be there by then
}

g_tasks: [MESH_BUFFERS]Task
g_line: ^Task // whose line runs, or nil
g_request: ^Task // whose request comes into g_frame, or nil
g_request_count: int
g_answer: ^mesh.Stream // where the response goes
g_answer_bytes: [mesh.DATA_MOST]u8
g_answer_count: int
g_held: ^mesh.Conn // who may hold keys down
g_held_began: u64

line_is_there :: proc "contextless" () -> bool {
	return g_line != nil && refuse("A line of another machine runs at the moment")
}

// False if there was nothing to do.
tasks_run :: proc "contextless" () -> (moved: bool) {
	if g_held != nil && (g_held.state != .Open || g_held.began != g_held_began) {
		g_held = nil
		down_release()
	}
	for {
		s := mesh.service_next(&g_node)
		if s == nil {
			break
		}
		for &t in g_tasks {
			if t.stream == nil { // there is a row for each buffer that a stream can have
				t = {stream = s}
				break
			}
		}
		moved = true
	}
	for &t in g_tasks {
		if t.stream == nil {
			continue
		}
		switch t.stream.service {
		case .Fs:  moved |= files_step(&t)
		case .Cpu: moved |= line_step(&t)
		case .Rpc: moved |= request_step(&t)
		}
	}
	return
}

// The same while a method waits: files only.
tasks_run_meanwhile :: proc "contextless" () -> (moved: bool) {
	for &t in g_tasks {
		if t.stream != nil && t.stream.service == .Fs {
			moved |= files_step(&t)
		}
	}
	return
}

task_end :: proc "contextless" (t: ^Task, why := "") {
	if t.files != nil {
		ipc.fs_call(t.files, .Forget)
	}
	if why == "" {
		mesh.stream_end(&g_node, t.stream)
	}
	mesh.stream_close(&g_node, t.stream, why)
	t^ = {}
}

// Who asks, or nil if that one is gone or may not do this any more.
task_peer :: proc "contextless" (t: ^Task) -> ^mesh.Peer {
	c := t.stream.conn
	if c.state != .Open || c.peer < 0 || t.stream.service not_in g_config.peers[c.peer].rights {
		return nil
	}
	return &g_config.peers[c.peer]
}

// -- Files --

// The file or folder on our disk behind a path, if it is at or below one that is exported to that machine.
export_find :: proc "contextless" (peer: ^mesh.Peer, path: string) -> (files: ^ipc.Files, below: string, writes, top: bool, why: string) {
	NOT_THERE :: "Nothing with that path is exported to you"
	files, below, why = path_split(path)
	if why != "" {
		return nil, "", false, false, NOT_THERE
	}
	found := false
	for e in peer.exports[:peer.export_count] {
		root_files, root := export_root(e)
		if root_files != files || len(below) < len(root) || below[:len(root)] != root || len(below) > len(root) && below[len(root)] != '/' {
			continue
		}
		found = true
		writes |= e.writes
		top |= len(below) == len(root)
	}
	if !found {
		return nil, "", false, false, NOT_THERE
	}
	return
}

// Nil: it is not there, or can be exported to nobody. A whole volume cannot be, as the keys lie on one.
export_root :: proc "contextless" (e: mesh.Export) -> (files: ^ipc.Files, root: string) {
	files, root, _ = path_split(e.path)
	rest := root
	if first, _ := ipc.path_next(&rest); first == "" || strings.equal_fold(first, MESH_FOLDER) {
		return nil, ""
	}
	return
}

files_step :: proc "contextless" (t: ^Task) -> (moved: bool) {
	s := t.stream
	peer := task_peer(t)
	if peer == nil || s.lost {
		task_end(t, "This machine does not let you do that")
		return true
	}
	op, path := string(s.text[:s.text_count]), ""
	for i in 0 ..< len(op) {
		if op[i] == ' ' {
			op, path = op[:i], op[i + 1:]
			break
		}
	}
	if op == "list" && path == "" {
		line: [ENTRY_BYTES]u8
		for e in peer.exports[:peer.export_count] {
			if files, _ := export_root(e); files != nil {
				mesh.stream_put(&g_node, s, transmute([]u8)fmt.bprintf(line[:], "d\t0\t0\t%s\n", e.path))
			}
		}
		task_end(t)
		return true
	}
	files, below, writes, top, why := export_find(peer, path)
	if why != "" {
		task_end(t, why)
		return true
	}
	error: ipc.Fs_Error
	done := false
	switch op {
	case "list":   moved, done, error = list_step(t, files, below)
	case "read":   moved, done, error = read_step(t, files, below)
	case "stat":
		done = true
		if error = ipc.fs_call(files, .Open, below); error == .None {
			file_put(s, files, path)
		}
	case "write", "make", "remove":
		if !writes || top {
			task_end(t, "You can only read that" if !writes else "That is the folder which is exported itself")
			return true
		}
		done = true
		switch op {
		case "write":  moved, done, error = write_step(t, files, below)
		case "make":   error = ipc.fs_call(files, .Make_Directory, below)
		case "remove": error = ipc.fs_call(files, .Remove, below)
		}
	case:
		task_end(t, "There is no such request")
		return true
	}
	if error != .None {
		task_end(t, ipc.fs_error_text(error))
	} else if done {
		task_end(t)
	}
	return moved || done || error != .None
}

file_put :: proc "contextless" (s: ^mesh.Stream, files: ^ipc.Files, name: string) {
	line: [ENTRY_BYTES]u8
	c := files.channel
	mesh.stream_put(&g_node, s, transmute([]u8)fmt.bprintf(line[:], "%s\t%i\t%i\t%s\n", "d" if c.is_directory else "f", c.size, c.modified, name))
}

// Each step opens it anew, as other tasks use the same connection to the volume.
list_step :: proc "contextless" (t: ^Task, files: ^ipc.Files, below: string) -> (moved, done: bool, error: ipc.Fs_Error) {
	ENTRIES :: 64 // our choice: in one step
	if mesh.stream_room(t.stream) < ENTRIES * ENTRY_BYTES / 2 {
		return
	}
	ipc.fs_call(files, .Open, below) or_return
	if !files.channel.is_directory {
		return false, false, .Not_Found
	}
	for _ in 0 ..< ENTRIES {
		files.channel.offset = t.offset
		if error = ipc.fs_call(files, .Next); error == .Not_Found {
			return true, true, .None
		}
		if error != .None {
			return
		}
		t.offset = files.channel.offset
		name: [ipc.NAME_BYTES_MOST]u8
		count := copy(name[:], files.channel.name[:min(files.channel.name_count, ipc.NAME_BYTES_MOST)])
		file_put(t.stream, files, string(name[:count]))
	}
	return true, false, .None
}

read_step :: proc "contextless" (t: ^Task, files: ^ipc.Files, below: string) -> (moved, done: bool, error: ipc.Fs_Error) {
	room := mesh.stream_room(t.stream)
	if room < mesh.DATA_MOST {
		return
	}
	ipc.fs_call(files, .Open, below) or_return
	c := files.channel
	if c.is_directory {
		return false, false, .Not_Found
	}
	if !t.began {
		t.began, t.size, t.modified = true, c.size, c.modified
	} else if t.size != c.size || t.modified != c.modified { // no mixture of two files
		return false, false, .Busy
	}
	data := ipc.fs_read(files, t.offset, min(room, ipc.FILE_BYTES)) or_return
	if len(data) == 0 && t.offset < t.size { // it was cut since we opened it, so this is not its end
		return false, false, .Busy
	}
	t.offset += u64(mesh.stream_put(&g_node, t.stream, data))
	return true, t.offset >= t.size, .None
}

write_step :: proc "contextless" (t: ^Task, files: ^ipc.Files, below: string) -> (moved, done: bool, error: ipc.Fs_Error) {
	s := t.stream
	if !t.began {
		ipc.fs_call(files, .Create, below) or_return
		t.began, t.files, t.until = true, files, ipc.now_us() + RECORD_US
	}
	if s.count < ipc.FILE_BYTES && !s.peer_done { // only the last piece can have less
		if ipc.now_us() >= t.until { // meanwhile nobody else can write there through us
			task_end(t, "The rest of the file does not come")
			return true, false, .None
		}
		due_sooner(t.until)
		return
	}
	t.until = ipc.now_us() + RECORD_US
	count := 0
	for count < ipc.FILE_BYTES {
		bytes, _ := mesh.stream_look(s)
		n := copy(files.channel.data.bytes[count:], bytes)
		if n == 0 {
			break
		}
		mesh.stream_take(&g_node, s, n)
		count += n
	}
	if count > 0 {
		files.channel.count = u32(count)
		ipc.fs_call(files, .Write) or_return
	}
	if s.count == 0 && s.peer_done {
		t.files = nil
		return true, true, ipc.fs_call(files, .Keep)
	}
	return true, false, .None
}

// -- Lines --

line_step :: proc "contextless" (t: ^Task) -> (moved: bool) {
	s := t.stream
	peer := task_peer(t)
	if !t.began {
		if g_line != nil && !s.lost {
			task_end(t, "A line of another machine runs at the moment")
		} else if s.lost || peer == nil {
			task_end(t, "It is over")
		} else if why := line_begin(peer, s.text[:s.text_count]); why != "" {
			run_end()
			task_end(t, why)
		} else {
			t.began = true
			g_line = t
			if !ipc.pipe_file(&g_to, "") {
				t.fed = true
			}
		}
		return true
	}
	ended := g_run.ended // before the last look at what it wrote
	if (s.lost || s.conn.state != .Open || peer == nil) && !t.stopped {
		t.stopped = true
		run_stop()
		moved = true
	}
	if !t.fed {
		bytes, over := mesh.stream_look(s)
		count, wanted := ipc.pipe_put(&g_to, bytes)
		mesh.stream_take(&g_node, s, count)
		moved |= count > 0
		if over || !wanted {
			ipc.pipe_end(&g_to, last = true)
			t.fed = true
		}
	} else if bytes, _ := mesh.stream_look(s); len(bytes) > 0 { // nobody reads it
		mesh.stream_take(&g_node, s, len(bytes))
		moved = true
	}
	data, ok := output_look()
	if len(data) > 0 {
		if t.stopped {
			ipc.pipe_take(&g_from, len(data))
			return true
		}
		if n := min(len(data), PIECE_BYTES); mesh.stream_room(s) >= 4 + n {
			piece_put(s, 'o' if g_file == 1 else 'e', data[:n])
			ipc.pipe_take(&g_from, n)
			return true
		}
		return
	}
	if !ok && !t.stopped {
		t.stopped = true
		run_stop()
	}
	if ended {
		if !t.stopped && mesh.stream_room(s) < 4 + 4 + ipc.STATUS_BYTES_MOST {
			return
		}
		text: [4 + ipc.STATUS_BYTES_MOST]u8
		code := transmute([4]u8)u32le(g_run.code)
		count := copy(text[:], code[:])
		if g_run.failed {
			count += copy(text[count:], g_run.text[:g_run.text_count])
		}
		piece_put(s, 'x', text[:count])
		run_end()
		g_line = nil
		task_end(t)
		return true
	}
	return
}

piece_put :: proc "contextless" (s: ^mesh.Stream, letter: u8, bytes: []u8) {
	piece: [4 + PIECE_BYTES]u8
	piece[0], piece[1], piece[2], piece[3] = letter, u8(len(bytes)), u8(len(bytes) >> 8), u8(len(bytes) >> 16)
	count := 4 + copy(piece[4:], bytes)
	mesh.stream_put(&g_node, s, piece[:count])
}

// Starts a terminal that has what is exported to that machine and nothing else: no network, no sound and no window.
line_begin :: proc "contextless" (peer: ^mesh.Peer, words: []u8) -> (why: string) {
	ipc.run_begin({.Pipes, .Launch}) // the last for the utilities in its line
	ipc.run_add("terminal")
	for e in peer.exports[:peer.export_count] {
		if files, root := export_root(e); files != nil && !ipc.run_give(files, root, folder = true, read_only = !e.writes) {
			return TOO_LONG
		}
	}
	at := 0
	for word in ipc.word_next(words, &at) {
		if word == "" || word[0] != '=' && word != "|" { // anything else would name a file
			return "Invalid arguments"
		}
		if !ipc.run_add(word) {
			return TOO_LONG
		}
	}
	if !ipc.run_add("<") {
		return TOO_LONG
	}
	if error := run_begin(); error != .None {
		return ipc.start_error_text(error)
	}
	if g_to.pipe == nil || g_from.pipe == nil {
		run_stop()
		return "There is no room for the pipes"
	}
	return ""
}

// -- Requests --

// Takes in one request at a time, and does it once it is whole.
request_step :: proc "contextless" (t: ^Task) -> (moved: bool) {
	s := t.stream
	if g_request != nil && g_request != t {
		return // its turn comes
	}
	if g_request == nil {
		g_request, g_request_count = t, 0
		t.until = ipc.now_us() + RECORD_US
	}
	if task_peer(t) == nil || s.lost || g_request_count > len(g_frame) || ipc.now_us() >= t.until {
		g_request = nil
		task_end(t, "A request has at most 1 MiB, and comes in one go")
		return true
	}
	for {
		bytes, over := mesh.stream_look(s)
		if over {
			break
		}
		if len(bytes) == 0 {
			due_sooner(t.until)
			return
		}
		copy(g_frame[min(g_request_count, len(g_frame)):], bytes)
		g_request_count += len(bytes)
		t.until = ipc.now_us() + RECORD_US
		mesh.stream_take(&g_node, s, len(bytes))
		moved = true
		if g_request_count > len(g_frame) {
			return
		}
	}
	frame := g_frame[:g_request_count]
	for len(frame) > 0 && frame[0] <= ' ' {
		frame = frame[1:]
	}
	for len(frame) > 0 && frame[len(frame) - 1] <= ' ' {
		frame = frame[:len(frame) - 1]
	}
	g_held, g_held_began = s.conn, s.conn.began
	g_answer, g_answer_count = s, 0
	request_handle(frame)
	answer_flush()
	g_answer = nil
	g_request = nil
	task_end(t)
	return true
}

answer_put :: proc "contextless" (bytes: []u8) {
	for done := 0; done < len(bytes) && !g_lost; {
		n := copy(g_answer_bytes[g_answer_count:], bytes[done:])
		done += n
		g_answer_count += n
		if g_answer_count == len(g_answer_bytes) {
			answer_flush()
		}
	}
}

answer_flush :: proc "contextless" () {
	end := ipc.now_us() + RECORD_US
	for done := 0; done < g_answer_count && !g_lost; {
		count := mesh.stream_put(&g_node, g_answer, g_answer_bytes[done:g_answer_count])
		done += count
		if count > 0 {
			end = ipc.now_us() + RECORD_US
		} else if g_answer.lost || g_answer.conn.state != .Open || ipc.now_us() >= end {
			g_lost = true
		} else {
			wait(end)
		}
	}
	g_answer_count = 0
}
