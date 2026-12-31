/*
Speaks for the machine to whoever runs it: requests come in as lines of JSON over the channel that they
attached, and each gets one line back. init starts this program only if there is such a channel, and once more if
there is a key for driving the machine over the network, which that one then does instead. It holds
what the user holds, and passes on to each program it starts only what that request names.

  bridge.odin   the channel, lines, requests and responses
  describe.odin what there is
  call.odin     lines of utilities, with what they are given and what comes out
  desktop.odin  windows, apps and the picture of the screen
  input.odin    keys, the mouse and the log
  wait.odin     until something is there, or gone
  files.odin    files of any size, in parts
  deploy.odin   another system in place of this one
  lan.odin      the same over the network, for whoever has the key
  mesh.odin     links to other machines, for a third one of this program, if there is a list of those
  serve.odin    what is done for them

[doc:services/24-bridge#24] and [doc:services/76-mesh#76], [doc:security#3] (3.11)
*/
package bridge

import "base:intrinsics"
import "lib:encoding/json"
import "lib:ipc"
import "lib:sys"

FRAME_BYTES_MOST :: 1 << 20 // our choice: one request
// our choice: of a response, before the host has to say that it keeps up. [doc:drivers#14] (14.5)
CREDIT_BYTES     :: 32 * 1024
CREDIT_US        :: u64(10_000_000) // our choice: for that
TOLD_BYTES       :: 4096 // our choice: output that is worth waking the kernel for

Method :: struct {
	name, about: string,
	params:      []Param, // all that it takes. What checks a request and what describes it both read this
	handle:      proc "contextless" (params: []json.Value) -> bool, // in that order. False: it was refused, and nothing written
}

// A member of an object.
Param :: struct {
	name:    string,
	example: string, // JSON, for describe. Without one it is not in the example
}

PARAMS_MOST :: 10 // what the longest list of them has

g_methods := [?]Method {
	{"describe", "all of this", {}, describe},
	{"call", "run a utility, or up to 4 in a row, with nothing but what is named here", {
		{"tools", `[["grep","-rn","TODO","1:/notes"],["sort"]]`},
		{"dir", `["1:/notes"]`},
		{"file", `["1:/a.txt"]`},
		{"net", `false`},
		{"audio", `false`},
		{"telemetry", `false`},
		{"record", `false`},
		{"stdin", `"text for the first utility if it names no file"`},
		{"save", `"1:/notes/out.txt"`},
		{"timeout_ms", `10000`},
	}, call},
	{"windows", "list the windows, and the size of the screen", {}, windows},
	{"open", "open an app with its files, or a program with what is named here", {
		{"name", `"edit"`},
		{"args", `["1:/a.txt"]`},
		{name = "dir"},
		{name = "file"},
		{name = "net"},
		{name = "audio"},
		{name = "telemetry"},
		{name = "record"},
	}, open},
	{"stop", "end the program behind a window", {{"id", `7`}}, stop},
	{"screenshot", "the screen as a PNG picture in base64, or the part at x, y with a width and a height", {
		{"rect", `[0,0,640,400]`},
	}, screenshot},
	{"text", "what a window shows as text, or the one with the keys: pieces in the order of reading, each with its place in the window", {
		{"id", `7`},
	}, text},
	{"input", "press a key, move the pointer, click, scroll or type, as if somebody sat there. down gives only one half of a press", {
		{"key", `"r"`},
		{"modifiers", `["super"]`},
		{"text", `"typed after that"`},
		{"mouse_move", `[640,360]`},
		{"mouse_button", `"left"`},
		{"scroll", `-3`},
		{name = "hold_ms"},
		{name = "down"},
	}, input},
	{"file_read", "a file in parts, in base64, with its size. The version is another number once it is another file", {
		{"path", `"1:/videos/a.mkv"`},
		{"offset", `0`},
		{"count", `4194304`},
	}, file_read},
	{"file_write", "a file in parts of whole 64 KiB, one after the other from offset 0. It takes the place of an old one with the last", {
		{"path", `"1:/videos/a.mkv"`},
		{"offset", `0`},
		{"data", `"base64"`},
		{"last", `true`},
	}, file_write},
	{"deploy", "bring another system in parts, then finish: it takes the place of this one when the machine stops. Or restart, for at once", {
		{"begin", `true`},
		{"finish", `false`},
		{"restart", `false`},
		{"path", `"programs/wm.exe"`},
		{"offset", `0`},
		{"data", `"base64"`},
	}, deploy},
	{"wait", "until all of what is named is true, or for timeout_ms: a window with that in its title is there or gone, a program has ended, the log has a text, from log_from on, a volume such as 2:/ is there or gone, or no window has drawn for still_ms", {
		{"window", `"edit"`},
		{name = "gone"},
		{name = "ended"},
		{name = "log"},
		{name = "volume"},
		{name = "volume_gone"},
		{name = "log_from"},
		{"still_ms", `300`},
		{"timeout_ms", `10000`},
	}, wait_for},
	{"log", "what the kernel has said since the start, and what hardware there is", {}, log},
}

g_host: ^ipc.Host_Channel
g_host_peer: sys.Handle
g_files: [ipc.BLOCK_CHANNELS]ipc.Files
g_net, g_audio: bool // there is such a thing to pass on
g_desktop: ^ipc.Desktop // nil: there is no window manager
g_telemetry: ^ipc.Telemetry

g_frame: [FRAME_BYTES_MOST]u8
g_read: u64 // bytes from the host
g_sent, g_told: u64 // to it, and how many of them the kernel knows of
g_unpaid: int // of this response, since the host last said that it keeps up
g_lost: bool // it does not, so the rest of this response goes nowhere
g_out: json.Writer
g_id: json.Value // of the request
g_error: [256]u8
g_error_count: int

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	ipc.start_open(start)
	g_telemetry, g_counters = ipc.telemetry_map(), ipc.desktop_map()
	collect()
	if g_meshed {
		mesh_run()
	}
	if g_lan.channel != nil {
		for {
			request_handle(frame_read())
		}
	}
	if g_host == nil {
		ipc.exit("There is no channel to a host")
	}
	g_read, g_sent = g_host.received_read.count, g_host.sent.count
	g_told = g_sent
	if g_sent > 0 { // by the one before us, which may have ended within a line
		host_put({'\n'})
		refuse("The bridge has started again")
		error_respond()
	}
	for {
		request_handle(frame_read())
	}
}

// Takes in messages from init.
collect :: proc "contextless" () {
	for m in ipc.message_pop() {
		#partial switch m.kind {
		case .Connect:
			#partial switch m.service {
			case .Host:
				g_host, g_host_peer = ipc.connect(ipc.Host_Channel, m), m.peer
				ipc.wake_add(m.arrived)
			case .Files:
				for &f in g_files {
					if f.channel == nil {
						f = ipc.files_open(m)
						break
					}
				}
			case .Desktop:
				if g_remote, g_remote_peer = ipc.connect(ipc.Remote, m), m.peer; g_remote != nil {
					g_desktop = &g_remote.desktop
				}
			case .Net:
				g_net = true // it is only passed on, but for the one that can listen
				if m.routed {
					carrier_add(m)
				} else if m.listens {
					g_lan = ipc.net_open(m)
				}
			case .Audio:   g_audio = true
			case .Output:  ipc.pipe_open(&g_to, m)
			case .Input:   ipc.pipe_open(&g_from, m)
			}
		case .Disconnect:
			for &f in g_files {
				if f.channel != nil && f.id == m.id {
					if g_upload.files == &f {
						g_upload.files = nil
					}
					ipc.files_close(&f)
				}
			}
		case .Ended:
			if m.id == g_run.id {
				g_run.ended, g_run.failed, g_run.code = true, bool(m.failed), m.code
				g_run.text_count = copy(g_run.text[:], m.text[:min(m.text_count, ipc.STATUS_BYTES_MOST)])
			}
		}
	}
}

wait :: proc "contextless" (deadline_us: u64 = 0) {
	deadline_us := deadline_us
	if g_upload.files != nil {
		if ipc.now_us() >= g_upload.until {
			upload_forget()
		} else if deadline_us == 0 || g_upload.until < deadline_us {
			deadline_us = g_upload.until
		}
	}
	if g_meshed {
		moved := mesh_move()
		if !tasks_run_meanwhile() && !moved {
			mesh_sleep(deadline_us)
		}
		collect()
		return
	}
	host_tell()
	ipc.wake_wait(deadline_us)
	collect()
}

// -- The channel --

// The next byte from the host. Not ok at the deadline.
host_byte :: proc "contextless" (deadline_us: u64 = 0) -> (c: u8, ok: bool) {
	for intrinsics.atomic_load(&g_host.received.count) == g_read {
		if deadline_us != 0 && ipc.now_us() >= deadline_us {
			return
		}
		wait(deadline_us)
	}
	return g_host.received_data.bytes[g_read % ipc.HOST_BYTES], true
}

// As many as there are in one run up to the end of a line, once the first of them is there. They are only taken by
// host_take.
host_run :: proc "contextless" () -> []u8 {
	host_byte()
	at := int(g_read % ipc.HOST_BYTES)
	there := int(intrinsics.atomic_load(&g_host.received.count) - g_read)
	run := g_host.received_data.bytes[at:][:min(there, ipc.HOST_BYTES - at, TOLD_BYTES - at % TOLD_BYTES)]
	for c, i in run {
		if c == '\n' {
			return run[:i + 1]
		}
	}
	return run
}

host_take :: proc "contextless" (count: int) {
	g_read += u64(count)
	if at := g_read; at % TOLD_BYTES == 0 || at == intrinsics.atomic_load(&g_host.received.count) {
		intrinsics.atomic_store(&g_host.received_read.count, at)
		sys.event_raise(g_host_peer)
	}
}

// The next line that is not empty. One that is too long is skipped, and refused.
frame_read :: proc "contextless" () -> []u8 {
	count := 0
	for {
		c: u8
		if g_lan.channel != nil {
			fresh: bool
			if c, fresh = lan_byte(); fresh {
				count = 0
			}
		} else {
			run := host_run()
			if n := len(run) - int(run[len(run) - 1] == '\n'); n > 0 { // most of a large request
				copy(g_frame[min(count, len(g_frame)):], run[:n])
				count += n
				host_take(n)
				continue
			}
			c = '\n'
			host_take(1)
		}
		if c != '\n' {
			if count < len(g_frame) {
				g_frame[count] = c
			}
			count += 1
			continue
		}
		if count > len(g_frame) {
			g_id = {}
			refuse("A request has at most 1 MiB")
			error_respond()
		} else if count > 0 && !(count == 1 && g_frame[0] == '\r') {
			return g_frame[:count]
		}
		count = 0
	}
}

// Sends bytes of a response, but not further ahead of the host than it can take: QEMU would drop them. Each
// CREDIT_BYTES the host says with an empty line that it has them. With anything else, or nothing, it has
// given up on this response.
host_put :: proc "contextless" (bytes: []u8) {
	if g_meshed {
		answer_put(bytes)
		return
	}
	if g_lan.channel != nil { // which has a flow control of its own
		lan_put(bytes)
		return
	}
	for done := 0; done < len(bytes) && !g_lost; {
		if g_unpaid == CREDIT_BYTES {
			c, ok := host_byte(ipc.now_us() + CREDIT_US)
			if !ok || c != '\n' {
				g_lost = true
				return
			}
			host_take(1)
			g_unpaid = 0
		}
		room := ipc.HOST_BYTES - int(g_sent - intrinsics.atomic_load(&g_host.sent_read.count))
		if room <= 0 {
			wait()
			continue
		}
		at := int(g_sent % ipc.HOST_BYTES)
		most := min(len(bytes) - done, room, CREDIT_BYTES - g_unpaid)
		n := copy(g_host.sent_data.bytes[at:], bytes[done:][:most])
		done += n
		g_unpaid += n
		g_sent += u64(n)
		if g_sent - g_told >= TOLD_BYTES {
			host_tell()
		}
	}
}

host_tell :: proc "contextless" () {
	if g_meshed || g_lan.channel != nil {
		return
	}
	if g_told != g_sent {
		g_told = g_sent
		intrinsics.atomic_store(&g_host.sent.count, g_told)
		sys.event_raise(g_host_peer)
	}
}

// -- Requests and responses --

request_handle :: proc "contextless" (frame: []u8) {
	g_id = {}
	fields: [3]json.Value
	params: [PARAMS_MOST]json.Value
	v, ok := json.parse(frame)
	if !ok {
		refuse("That is not JSON, or its strings are not UTF-8, or it nests more than 32 levels")
	} else {
		ok = members(v, {{name = "id"}, {name = "method"}, {name = "params"}}, fields[:])
		if fields[0].kind == .Number || fields[0].kind == .Text {
			g_id = fields[0]
		}
		if ok {
			refuse("There is no such method. describe lists them")
			for m in g_methods {
				if json.text_is(fields[1], m.name) {
					if members(fields[2], m.params, params[:]) && m.handle(params[:]) {
						response_end()
						return
					}
					break
				}
			}
		}
	}
	error_respond()
}

// Finds the members of an object by their names, and puts each where its name is in the list. False if there
// is one that nobody knows, or one twice, so that nothing that was asked for is ever left out without a word.
// No object at all is an empty one.
members :: proc "contextless" (v: json.Value, params: []Param, into: []json.Value) -> bool {
	if v.kind == .None {
		return true
	}
	if v.kind != .Object {
		return refuse("An object was expected")
	}
	each := json.iterator(v)
	next: for name, value in json.next(&each) {
		for known, i in params {
			if json.text_is(name, known.name) {
				if into[i].kind != .None {
					return refuse(known.name, " is there twice")
				}
				into[i] = value
				continue next
			}
		}
		buffer: [64]u8
		text, _ := json.text_read(name, buffer[:])
		return refuse("Nothing here is called ", text)
	}
	return true
}

// Remembers why a request cannot be done. Always false.
refuse :: proc "contextless" (parts: ..string) -> bool {
	g_error_count = 0
	for part in parts {
		g_error_count += copy(g_error[g_error_count:], part)
	}
	return false
}

response_begin :: proc "contextless" () {
	g_out = {put = host_put}
	g_unpaid, g_lost = 0, g_lan.channel != nil && !g_session
	json.object_begin(&g_out)
	json.name(&g_out, "id")
	json.raw_put(&g_out, g_id.text if g_id.kind != .None else transmute([]u8)string("null"))
}

result_begin :: proc "contextless" () {
	response_begin()
	json.name(&g_out, "result")
	json.object_begin(&g_out)
}

// The line ends in any case, so that the next response is one of its own.
response_end :: proc "contextless" () {
	json.object_end(&g_out)
	json.object_end(&g_out)
	line_end()
}

error_respond :: proc "contextless" () {
	response_begin()
	text_put("error", string(g_error[:g_error_count]))
	json.object_end(&g_out)
	line_end()
}

line_end :: proc "contextless" () {
	if g_meshed {
		answer_put({'\n'})
		answer_flush()
		return
	}
	if g_lan.channel != nil {
		lan_put({'\n'})
		lan_flush()
		return
	}
	g_unpaid, g_lost = 0, false
	host_put({'\n'})
	host_tell()
}

text_put :: proc "contextless" (name, text: string) {
	json.name(&g_out, name)
	json.text_put(&g_out, text)
}

number_put :: proc "contextless" (name: string, value: u64) {
	json.name(&g_out, name)
	json.number_put(&g_out, value)
}

bool_put :: proc "contextless" (name: string, value: bool) {
	json.name(&g_out, name)
	json.bool_put(&g_out, value)
}
