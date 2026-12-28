/*
Work on another machine: a shell or a command there (ssh), a file to or from it (scp), and the key that proves who
one is (ssh-keygen). lib:net/ssh knows the protocol; here are the connection, the questions to a person, and the files.
Services 59
*/
package ssh

import "base:intrinsics"
import "lib:crypto/random"
import "lib:fmt"
import "lib:ipc"
import ssh "lib:net/ssh"
import "lib:strconv"
import "lib:strings"
import "lib:sys"
import "lib:system/utility"

PORT          :: 22 // https://www.rfc-editor.org/rfc/rfc4253.html#section-4.1
KNOWN         :: "known_hosts" // in the folder 1:/.ssh, as others call them too
KEY           :: "id_ed25519"
KNOWN_BYTES   :: 64 * 1024 // our choice: more hosts than anybody knows
PASSWORDS     :: 3 // our choice: tries

g_client: ^ssh.Client
g_user, g_host: string
g_over: bool // nothing more comes from the network
g_news: u32 // of the network, as of before the last look
g_raw: bool // we have the terminal's screen and keyboard
g_key: ssh.Key
g_has_key: bool
g_known: [KNOWN_BYTES]u8
g_errors: [ipc.STATUS_BYTES_MOST]u8 // the end of what was said there on errors
g_error_count: int

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	id, _, words := utility.open(start)
	if id == .Ssh_Keygen {
		key_make()
	}
	g_client = (^ssh.Client)(ipc.memory_new(size_of(ssh.Client)))
	if id == .Scp {
		copy_run(words[0], words[1])
	}
	columns, _ := utility.screen_size()
	_, forced := utility.option("t")
	command := command_join(words[1:])
	connect(words[0].text)
	session(command, columns > 0 && (command == "" || forced))
}

// The words with a space between them, which the shell there takes apart again.
command_join :: proc "contextless" (words: []utility.Word) -> string {
	@(static) bytes: [ipc.ARGS_BYTES_MOST]u8
	count := 0
	for word, i in words {
		count += copy(bytes[count:], " " if i > 0 else "")
		count += copy(bytes[count:], word.text)
	}
	return string(bytes[:count])
}

// Ends the program, and first gives the screen back.
stop :: proc "contextless" (parts: ..string) -> ! {
	screen_set(false)
	utility.fail(..parts)
}

screen_set :: proc "contextless" (raw: bool) {
	if raw != g_raw {
		g_raw = raw
		utility.screen_take(raw)
	}
}

// -- The connection --

// Up to where a command can be run.
connect :: proc "contextless" (whom: string) {
	at := -1
	for i in 0 ..< len(whom) {
		at = i if whom[i] == '@' else at
	}
	if at == 0 || at == len(whom) - 1 {
		stop("say who and where, as user@host")
	}
	g_user, g_host = whom[:max(at, 0)], whom[at + 1:]
	if len(g_host) > 2 && g_host[0] == '[' && g_host[len(g_host) - 1] == ']' {
		g_host = g_host[1:len(g_host) - 1]
	}
	alias := alias_take()
	port := u64(PORT)
	typed, given := utility.option("p")
	if text := typed.text if given else alias.port; text != "" || given {
		ok: bool
		if port, ok = strconv.parse_u64(text); !ok || port == 0 || port > 0xFFFF {
			stop("there is no port ", text)
		}
	}
	key_open(alias.key)

	n := &utility.g_net
	if n.channel == nil {
		stop("there is no network")
	}
	for c in transmute([]u8)g_host {
		if c >= 0x80 { // known_hosts has only the name that the network has, and the question about its key shows that one
			@(static) host: [256]u8
			problem: string
			if g_host, problem = ipc.net_name(n, g_host, host[:]); problem != "" {
				stop(problem)
			}
			break
		}
	}
	n.channel.port = u32(port)
	if !ipc.net_ask(n, .Tcp_Open, g_host) {
		stop("the name of the host is too long")
	}
	ipc.net_wait(n)
	if n.channel.response != .End {
		stop(string(ipc.net_data(n)))
	}

	@(static) name_bytes: [512]u8
	name := ssh.host_name(g_host, u16(port), name_bytes[:])
	known := file_read(utility.g_made, KNOWN, g_known[:])
	_, kinds := ssh.host_known(string(known), name, nil)
	ssh.begin(g_client, g_user, kinds, random_fill)
	tried_key, passwords := false, 0
	for {
		#partial switch e := event_next(); e.kind {
		case .Host_Key:
			host_check(name, known)
			ssh.host_accept(g_client)
		case .Banner:
			if columns, _ := utility.screen_size(); columns > 0 && !g_raw {
				utility.put(e.data)
				utility.flush()
			}
		case .Login:
			if .Key in g_client.ways && g_has_key && !tried_key {
				tried_key = true
				ssh.login_key(g_client, g_key)
				continue
			}
			columns, _ := utility.screen_size()
			if .Password not_in g_client.ways || columns == 0 || passwords == PASSWORDS {
				stop(g_host, " does not let ", g_user, " in", " with this key" if tried_key else " without a key (see ssh-keygen)" if passwords == 0 else "")
			}
			passwords += 1
			prompt: [600]u8
			@(static) password: [256]u8
			count := ask(fmt.bprintf(prompt[:], "Password of %s at %s: ", g_user, g_host), password[:], shown = false)
			ssh.login_password(g_client, string(password[:count]))
			intrinsics.mem_zero_volatile(&password, size_of(password))
		case .Ready: return
		}
	}
}

// Sets who and where by what the file of other names has for the host. What was typed counts first.
alias_take :: proc "contextless" () -> (alias: Alias) {
	@(static) file: [CONFIG_BYTES]u8
	line: int
	ok: bool
	name := g_host
	alias, line, ok = config_find(string(file_read(utility.g_made, CONFIG, file[:])), name)
	if !ok {
		number: [20]u8
		stop("line ", strconv.format_u64(&number, u64(line)), " of 1:/.ssh/config makes no sense")
	}
	if alias.host != "" {
		@(static) host: [256]u8
		if g_host, ok = host_expand(alias.host, name, host[:]); !ok {
			stop("1:/.ssh/config has a HostName that makes no sense: ", alias.host)
		}
	}
	if g_user == "" {
		g_user = alias.user
	}
	if g_user == "" {
		stop("nobody said who to be at ", name, ": type user@", name, ", or put a User into 1:/.ssh/config")
	}
	return
}

// The next thing that happens. With `idle` also none, and then `sleep` may follow.
event_next :: proc "contextless" (idle := false) -> ssh.Event {
	for {
		e := ssh.next(g_client)
		#partial switch e.kind {
		case .Failed:
			said: [200]u8
			count := 0
			for c in e.data { // from outside, and for a screen
				if count < len(said) {
					said[count] = c if c >= ' ' && c <= '~' else ' '
					count += 1
				}
			}
			stop(ssh.error_text(g_client.error), ": " if count > 0 else "", string(said[:count]))
		case .None:
		case: return e
		}
		g_news = intrinsics.atomic_load(&utility.g_net.channel.news)
		if move() {
			continue
		}
		if g_over {
			stop("the connection was cut off")
		}
		if idle {
			return {}
		}
		sleep()
	}
}

// Until the network has something new. With `also` it may return earlier, as whatever else happens wakes it.
sleep :: proc "contextless" (also := false) {
	utility.flush()
	for intrinsics.atomic_load(&utility.g_net.channel.news) == g_news {
		ipc.wake_wait()
		if also {
			return
		}
	}
}

// Passes on what there is, both ways. False if there was nothing.
move :: proc "contextless" () -> (moved: bool) {
	n := &utility.g_net
	c := n.channel
	if out := ssh.output(g_client); len(out) > 0 {
		c.data_count = u32(copy(c.data[:], out))
		ipc.net_ask(n, .Tcp_Send)
		ipc.net_wait(n)
		if c.response != .End {
			g_over = true
		} else {
			taken := min(int(c.taken), len(out))
			ssh.sent(g_client, taken)
			moved = taken > 0
		}
	}
	// What does not fit would be lost.
	if into := ssh.room(g_client); len(into) >= ipc.NET_DATA_BYTES && !g_over {
		ipc.net_ask(n, .Tcp_Recv)
		ipc.net_wait(n)
		if c.response != .Body {
			g_over = true
			return
		}
		count := copy(into, ipc.net_data(n))
		ssh.received(g_client, count)
		moved |= count > 0
	}
	return
}
#assert(ssh.INPUT_BYTES >= ipc.NET_DATA_BYTES)

random_fill :: proc "contextless" (_: rawptr, into: []u8) {
	if !random.fill(into) {
		stop("the processor gives no random numbers, so no key would be safe")
	}
}

// -- Who is it --

// Whether the key of the host is the one it had before. A person is asked only the first time. RFC 4251, 4.1:
// https://www.rfc-editor.org/rfc/rfc4251.html#section-4.1
host_check :: proc "contextless" (name: string, known: []u8) {
	key := g_client.host_key[:g_client.host_key_count]
	print: [ssh.FINGERPRINT_BYTES]u8
	kind, finger := ssh.host_key_name(g_client.host_kind), ssh.fingerprint(key, &print)
	state, _ := ssh.host_known(string(known), name, key)
	switch state {
	case .Same: return
	case .Changed:
		stop("refused, as it has another key than before: ", finger, ". If that is meant, take its line out of 1:/.ssh/known_hosts")
	case .New:
	}
	if _, accepts := utility.option("accept"); !accepts {
		columns, _ := utility.screen_size()
		if columns == 0 {
			stop(name, " is not known, and shows ", kind, " ", finger, ". If that is right, use --accept once")
		}
		screen_set(true)
		utility.put(name)
		utility.put(" is not known yet. The key that it shows is\r\n\r\n  ")
		utility.put(kind)
		utility.put(" ")
		utility.put(finger)
		utility.put("\r\n\r\nWhoever looks after it can tell whether that is right.\r\n")
		answer: [16]u8
		count := ask("Connect, and remember the key? (yes or no) ", answer[:])
		if !strings.equal_fold(string(answer[:count]), "yes") {
			stop("not connected")
		}
	}
	if utility.g_made == nil {
		return // nowhere to remember it
	}
	@(static) line_bytes: [2048]u8
	line := ssh.host_line(name, g_client.host_kind, key, line_bytes[:])
	utility.save_begin(utility.g_made, KNOWN, KNOWN)
	utility.save_put(known)
	if len(known) > 0 && known[len(known) - 1] != '\n' {
		utility.save_put({'\n'})
	}
	utility.save_put(line)
	utility.save_keep()
}

// The one of -i, or `told` by the file of other names, or else the usual one if it is there.
key_open :: proc "contextless" (told: string) {
	chosen, given := utility.option("i")
	files, path, name := utility.g_made, KEY, "1:/.ssh/" + KEY
	switch {
	case given: files, path, name = chosen.files, "", chosen.text
	case strings.equal_fold(told, "none"): return
	case told != "":
		if path, given = key_path(told); !given {
			stop("an IdentityFile has to be in 1:/.ssh, and this one is not: ", told)
		}
		name = told
	}
	@(static) bytes: [ssh.KEY_FILE_BYTES_MOST]u8
	data := file_read(files, path, bytes[:], needed = given)
	if len(data) == 0 && !given {
		return
	}
	error: ssh.Key_Error
	g_key, error = ssh.key_read(string(data))
	if error != .None {
		stop(name, ": ", ssh.key_error_text(error))
	}
	g_has_key = true
	intrinsics.mem_zero_volatile(&bytes, size_of(bytes))
}

// A whole small file. Nothing if there is none, unless it is needed.
file_read :: proc "contextless" (f: ^ipc.Files, path: string, into: []u8, needed := false) -> []u8 {
	if f == nil {
		return nil
	}
	error := ipc.fs_call(f, .Open, path)
	if error != .None {
		if error != .Not_Found || needed {
			stop(path if path != "" else "the key", ": ", ipc.fs_error_text(error))
		}
		return nil
	}
	size := f.channel.size
	if size > u64(len(into)) || f.channel.is_directory {
		stop(path if path != "" else "the key", " is too large")
	}
	count := 0
	for u64(count) < size {
		data, failed := ipc.fs_read(f, u64(count))
		if failed != .None || len(data) == 0 {
			stop(path if path != "" else "the key", " cannot be read")
		}
		count += copy(into[count:], data)
	}
	return into[:count]
}

// -- The person --

g_in: ipc.Pipe_End // what is typed, or comes from the program before
g_in_file: u32 // the one that is being read, or 0

// What has come in and is not used yet; ipc.pipe_take on g_in says how much was. `over`: nothing follows.
input_look :: proc "contextless" () -> (data: []u8, over: bool) {
	if g_in.pipe == nil {
		g_in = {pipe = utility.g_pipes.input, peer = utility.g_pipes.before}
	}
	p := g_in.pipe
	for {
		if g_in_file == 0 {
			last := intrinsics.atomic_load(&p.last)
			file := intrinsics.atomic_load(&p.file)
			if file <= intrinsics.atomic_load(&p.left) {
				return nil, bool(last)
			}
			g_in_file = file
		}
		ended := intrinsics.atomic_load(&p.ended) >= g_in_file
		ok: bool
		data, ok = ipc.pipe_look(&g_in)
		if !ok {
			stop("what comes in makes no sense")
		}
		if len(data) > 0 || !ended {
			return data, false
		}
		intrinsics.atomic_store(&p.left, g_in_file)
		sys.event_raise(g_in.peer)
		g_in_file = 0
	}
}

// A line that is typed, on our own screen, as the bytes that came: UTF-8, as a password has to be.
// https://www.rfc-editor.org/rfc/rfc4252.html#section-8
// One that is too long is asked for again, as only a part of a password would be a wrong one.
ask :: proc "contextless" (question: string, into: []u8, shown := true) -> (count: int) {
	screen_set(true)
	utility.put(question)
	is_long := false
	for {
		utility.flush()
		data, over := input_look()
		if over {
			stop("nobody answers")
		}
		if len(data) == 0 {
			ipc.wake_wait()
			continue
		}
		c := data[0]
		ipc.pipe_take(&g_in, 1)
		switch c {
		case '\r':
			utility.put("\r\n")
			if !is_long {
				return
			}
			number: [20]u8
			utility.put("That is too long. There is room for ")
			utility.put(strconv.format_u64(&number, u64(len(into))))
			utility.put(" bytes.\r\n")
			utility.put(question)
			count, is_long = 0, false
		case 0x03, 0x04, 0x1B: stop("not connected") // Ctrl+C, Ctrl+D, Escape
		case 0x7F:
			if count > 0 {
				for count -= 1; count > 0 && into[count] & 0xC0 == 0x80; { // a whole character
					count -= 1
				}
				utility.put("\b \b" if shown else "")
			}
		case ' ' ..= '~', 0x80 ..= 0xFF:
			is_long ||= count == len(into)
			if !is_long {
				into[count] = c
				count += 1
				if shown {
					utility.put(into[count - 1:count])
				}
			}
		}
	}
}

// -- The session --

session :: proc "contextless" (command: string, terminal: bool) -> ! {
	columns, rows := utility.screen_size()
	at_prompt := columns > 0
	if !terminal {
		screen_set(false)
	}
	ssh.run(g_client, command, "xterm-256color" if terminal else "", columns, rows)
	code := u32(0)
	started, ended := false, false
	for {
		e := event_next(idle = true)
		switch e.kind {
		case .Started:
			started = true
			screen_set(terminal)
			if at_prompt && !terminal {
				ended = true // what is typed is for the terminal here
				ssh.end(g_client)
			}
		case .Data: utility.put(e.data)
		case .Error_Data:
			if at_prompt {
				utility.put(e.data)
			} else {
				errors_keep(e.data)
			}
		case .Exit: code = e.code
		case .Closed:
			screen_set(false)
			if g_error_count > 0 {
				ipc.status_set(string(g_errors[:g_error_count]))
			}
			utility.finish(code)
		case .End, .Failed, .Host_Key, .Banner, .Login, .Ready:
		case .None:
			if !started {
				sleep()
				continue
			}
		}
		if !started {
			continue
		}
		// After each piece that comes too, or a server that never stops would keep Ctrl+C from ever getting there.
		if terminal {
			if wide, high := utility.screen_size(); wide != columns || high != rows {
				columns, rows = wide, high
				ssh.resize(g_client, columns, rows)
				continue
			}
		}
		if !ended {
			data, over := input_look()
			taken := ssh.put(g_client, data)
			if taken > 0 {
				ipc.pipe_take(&g_in, taken)
				continue
			}
			if over {
				ended = true
				ssh.end(g_client)
				continue
			}
		}
		if e.kind == .None {
			sleep(also = true)
		}
	}
}

// Only the end of it, and only what can be shown.
errors_keep :: proc "contextless" (data: []u8) {
	for c in data {
		if g_error_count == len(g_errors) {
			half := len(g_errors) / 2
			copy(g_errors[:half], g_errors[half:])
			g_error_count = half
		}
		if (c >= ' ' && c <= '~') || (c == '\n' && g_error_count > 0) {
			g_errors[g_error_count] = c if c != '\n' else ' '
			g_error_count += 1
		}
	}
}
