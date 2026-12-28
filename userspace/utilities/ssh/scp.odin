package ssh

import "lib:fmt"
import "lib:ipc"
import ssh "lib:net/ssh"
import "lib:strconv"
import "lib:system/registry"
import "lib:system/utility"

/*
One file there or back. The program `scp` at the other end does its half, and is told so by -t (to) or -f (from), as
the scp of BSD did over rsh. Nobody ever wrote that down as a standard: a line with T, the date of the last change, a
zero, that of the last use and a zero; one with C, the rights, the size and the name; then the file, and a zero byte from
each side when it is content. With -f the dates only come if -p asks for them, and with -t it takes them anyway, while -p
would also change the rights of a file that is there. Newer programs use SFTP instead, but every server that has scp knows
this too. Services 59.5
*/

PIECE :: ssh.DATA_MOST

g_got: [4 * PIECE]u8 // what came and is not used yet
g_got_from, g_got_to: int
g_gone: bool // nothing more comes

copy_run :: proc "contextless" (from, to: utility.Word) -> ! {
	far_from, far_to := registry.is_far(from.text), registry.is_far(to.text)
	if far_from == far_to {
		stop("one of the two is a file here, and the other is user@host:path")
	}
	far := from.text if far_from else to.text
	colon := 0
	inside := false // of [ ], as in an address of IPv6
	for i in 0 ..< len(far) {
		inside = far[i] == '[' || (inside && far[i] != ']')
		if far[i] == ':' && !inside {
			colon = i
			break
		}
	}
	command: [ipc.ARGS_BYTES_MOST + 16]u8
	start := string("scp -pf " if far_from else "scp -t ")
	path, ok := path_quoted(far[colon + 1:], command[len(start):])
	if !ok {
		stop("that path cannot be sent")
	}
	copy(command[:], start)
	if far_to {
		if error := ipc.fs_call(from.files, .Open); error != .None {
			stop(from.text, ": ", ipc.fs_error_text(error))
		}
		if from.files.channel.is_directory {
			stop(from.text, " is a folder, and only files are copied")
		}
	}
	connect(far[:colon])
	screen_set(false)
	ssh.run(g_client, string(command[:len(start) + path]))
	for {
		e := event_next()
		if e.kind == .Started {
			break
		}
		got_keep(e)
	}
	size := receive(to) if far_from else send(from)
	ssh.end(g_client)
	for !g_gone { // until it has seen to its end of the file
		got_keep(event_next())
	}
	utility.put_number(size)
	utility.put(" bytes\n")
	utility.finish()
}

// For the shell there. Quotes only where they are needed, since not every shell knows them.
path_quoted :: proc "contextless" (path: string, into: []u8) -> (count: int, ok: bool) {
	plain := true
	for i in 0 ..< len(path) {
		switch path[i] {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '/', '.', '_', '-', '~', '+', ',', ':', '@', '%', '=', 0x80 ..= 0xFF:
		case 0 ..= 0x1F, 0x7F: return
		case: plain = false
		}
	}
	if len(path) * 4 + 8 > len(into) {
		return
	}
	if path == "" {
		return copy(into, "."), true
	}
	if path[0] == '-' {
		count += copy(into, "./") // so that it is no option
	}
	if plain {
		return count + copy(into[count:], path), true
	}
	into[count] = '\''
	count += 1
	for i in 0 ..< len(path) {
		if path[i] == '\'' {
			count += copy(into[count:], "'\\''")
		} else {
			into[count] = path[i]
			count += 1
		}
	}
	into[count] = '\''
	return count + 1, true
}

send :: proc "contextless" (from: utility.Word) -> (size: u64) {
	size = from.files.channel.size
	modified := from.files.channel.modified
	name := from.text
	for i in 0 ..< len(from.text) {
		if from.text[i] == '/' || from.text[i] == ':' {
			name = from.text[i + 1:]
		}
	}
	answer_take()
	line: [ipc.PATH_BYTES_MOST + 64]u8
	if modified > 0 {
		put_all(transmute([]u8)fmt.bprintf(line[:], "T%i 0 %i 0\n", modified, modified))
		answer_take()
	}
	put_all(transmute([]u8)fmt.bprintf(line[:], "C0644 %i %s\n", size, name))
	answer_take()
	for at := u64(0); at < size; {
		data, error := ipc.fs_read(from.files, at)
		if error != .None || len(data) == 0 {
			stop(from.text, ": ", ipc.fs_error_text(error) if error != .None else "it has become shorter")
		}
		data = data[:min(u64(len(data)), size - at)]
		put_all(data)
		at += u64(len(data))
	}
	put_all({0})
	answer_take()
	return
}

receive :: proc "contextless" (to: utility.Word) -> (size: u64) {
	put_all({0})
	line: [1024]u8
	text: string
	modified := i64(0)
	for {
		text = line_take(line[:])
		if text != "" && text[0] == 'T' {
			end := 1
			for end < len(text) && text[end] != ' ' {
				end += 1
			}
			if seconds, ok := strconv.parse_u64(text[1:end]); ok && seconds <= u64(max(i64)) {
				modified = i64(seconds)
			}
			put_all({0})
			continue
		}
		break
	}
	// C0644 1234 name
	space := 0
	for space < len(text) && text[space] != ' ' {
		space += 1
	}
	digits := text[min(space + 1, len(text)):]
	end := 0
	for end < len(digits) && digits[end] != ' ' {
		end += 1
	}
	ok: bool
	size, ok = strconv.parse_u64(digits[:end])
	if text == "" || text[0] != 'C' || !ok {
		stop("not a file" if text != "" && text[0] == 'D' else "the server sent an invalid scp response")
	}
	utility.save_begin(to.files, "", to.text)
	put_all({0})
	for left := size; left > 0; {
		for g_got_from == g_got_to {
			got_more()
		}
		data := g_got[g_got_from:g_got_to]
		data = data[:min(u64(len(data)), left)]
		utility.save_put(data)
		g_got_from += len(data)
		left -= u64(len(data))
	}
	if byte := byte_take(); byte != 0 {
		utility.save_forget()
		fault(byte)
	}
	utility.save_keep(modified)
	put_all({0})
	return
}

// -- What comes from there --

got_keep :: proc "contextless" (e: ssh.Event) {
	#partial switch e.kind {
	case .Data:
		if g_got_to + len(e.data) > len(g_got) {
			g_got_to = copy(g_got[:], g_got[g_got_from:g_got_to])
			g_got_from = 0
		}
		if g_got_to + len(e.data) > len(g_got) {
			stop("the scp there says too much")
		}
		g_got_to += copy(g_got[g_got_to:], e.data)
	case .Error_Data: errors_keep(e.data)
	case .Exit:
		if e.code != 0 && g_got_from == g_got_to {
			stop("the scp there failed: ", string(g_errors[:g_error_count]))
		}
	case .Closed: g_gone = true
	}
}

got_more :: proc "contextless" () {
	if g_gone {
		stop("the scp there ended early. ", string(g_errors[:g_error_count]))
	}
	got_keep(event_next())
}

byte_take :: proc "contextless" () -> u8 {
	for g_got_from == g_got_to {
		got_more()
	}
	g_got_from += 1
	return g_got[g_got_from - 1]
}

line_take :: proc "contextless" (into: []u8) -> string {
	count := 0
	for {
		c := byte_take()
		if count == 0 && (c == 1 || c == 2) {
			fault(c)
		}
		if c == '\n' {
			return string(into[:count])
		}
		if count < len(into) {
			into[count] = c
			count += 1
		}
	}
}

// A zero, or a line on what is wrong.
answer_take :: proc "contextless" () {
	if byte := byte_take(); byte != 0 {
		fault(byte)
	}
}

fault :: proc "contextless" (byte: u8) -> ! {
	if byte > 2 {
		stop("the server sent an invalid scp response")
	}
	text: [200]u8
	count := 0
	for c := byte_take(); c != '\n' && count < len(text); c = byte_take() {
		text[count] = c if c >= ' ' && c <= '~' else '?'
		count += 1
	}
	stop(string(text[:count]))
}

put_all :: proc "contextless" (data: []u8) {
	for done := 0; done < len(data); {
		if e := event_next(idle = true); e.kind != .None {
			got_keep(e)
			if g_gone {
				stop("the scp there ended early. ", string(g_errors[:g_error_count]))
			}
			continue
		}
		// Only now, as room that the server gives is no event, and nothing would wake us again.
		taken := ssh.put(g_client, data[done:])
		done += taken
		if taken == 0 {
			sleep()
		}
	}
}
