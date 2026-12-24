package lib_ssh

import "lib:crypto/curve"

/*
Logging in, and the one session.
https://www.rfc-editor.org/rfc/rfc4252.html#section-5
https://www.rfc-editor.org/rfc/rfc4254.html#section-6
*/

@(private)
login_take :: proc "contextless" (c: ^Client, kind: Message, r: ^Reader, sequence: u32) -> (event: Event) {
	#partial switch kind {
	case .Service_Accept:
		if c.phase != .Service {
			c.error = .Out_Of_Turn
			return
		}
		c.phase = .Login
		w := login_begin(c, "none") // it fails, and says what would not. https://www.rfc-editor.org/rfc/rfc4252.html#section-5.2
		message_end(c, &w)
	case .Userauth_Banner:
		return {kind = .Banner, data = read_string(r)}
	case .Userauth_Failure: // https://www.rfc-editor.org/rfc/rfc4252.html#section-5.1
		if c.phase != .Login {
			c.error = .Out_Of_Turn
			return
		}
		names := read_text(r)
		c.ways = {}
		if list_has(names, "publickey") {
			c.ways += {.Key}
		}
		if list_has(names, "password") {
			c.ways += {.Password}
		}
		return {kind = .Login}
	case .Userauth_Passwd_Changereq: // as good as a wrong one, since nobody here can change it
		if c.phase != .Login {
			c.error = .Out_Of_Turn
			return
		}
		return {kind = .Login, data = read_string(r)}
	case .Userauth_Success:
		if c.phase != .Login {
			c.error = .Out_Of_Turn
			return
		}
		c.phase = .Ready
		return {kind = .Ready}
	case:
		unknown_answer(c, sequence)
	}
	return
}

@(private)
login_begin :: proc "contextless" (c: ^Client, way: string) -> (w: Writer) {
	w = message_begin(c, .Userauth_Request)
	put_text(&w, c.user)
	put_text(&w, "ssh-connection")
	put_text(&w, way)
	return
}

// https://www.rfc-editor.org/rfc/rfc4252.html#section-8
login_password :: proc "contextless" (c: ^Client, password: string) {
	w := login_begin(c, "password")
	put_u8(&w, 0) // not a new one
	put_text(&w, password)
	message_end(c, &w)
}

// https://www.rfc-editor.org/rfc/rfc4252.html#section-7, with keys as in
// https://www.rfc-editor.org/rfc/rfc8709.html#section-4 and #section-6
login_key :: proc "contextless" (c: ^Client, key: Key) {
	w := login_begin(c, "publickey")
	put_u8(&w, 1) // signed
	put_text(&w, "ssh-ed25519")
	blob: [KEY_BLOB_BYTES]u8
	put_string(&w, key_blob(key.public, &blob))
	if w.full {
		c.error = .Too_Much
		return
	}
	count: [4]u8
	u32_store(count[:], len(c.session))
	signature := curve.ed25519_sign(key.secret, count[:], c.session[:], w.into[:w.count])
	put_u32(&w, 4 + len("ssh-ed25519") + 4 + len(signature))
	put_text(&w, "ssh-ed25519")
	put_string(&w, signature[:])
	message_end(c, &w)
}

// -- The session --

// Runs a command there, or a shell if it is "". With a terminal, such as "xterm", it has a screen of this size.
run :: proc "contextless" (c: ^Client, command: string, terminal := "", columns := 0, rows := 0) {
	c.command, c.terminal, c.columns, c.rows = command, terminal, columns, rows
	c.phase = .Opening
	w := message_begin(c, .Channel_Open) // https://www.rfc-editor.org/rfc/rfc4254.html#section-6.1
	put_text(&w, "session")
	put_u32(&w, 0) // its number here
	put_u32(&w, WINDOW)
	put_u32(&w, DATA_MOST)
	message_end(c, &w)
}

// https://www.rfc-editor.org/rfc/rfc4254.html#section-6.7
resize :: proc "contextless" (c: ^Client, columns, rows: int) {
	c.columns, c.rows = columns, rows
	if c.phase == .Running && c.terminal != "" && !c.closing {
		w := request_begin(c, "window-change", false)
		size_put(c, &w)
		message_end(c, &w)
	}
}

@(private)
size_put :: proc "contextless" (c: ^Client, w: ^Writer) {
	put_u32(w, u32(c.columns))
	put_u32(w, u32(c.rows))
	put_u32(w, 0) // pixels do not count if they are 0
	put_u32(w, 0)
}

@(private)
request_begin :: proc "contextless" (c: ^Client, name: string, answer: bool) -> (w: Writer) {
	w = message_begin(c, .Channel_Request)
	put_u32(&w, c.peer)
	put_text(&w, name)
	put_u8(&w, 1 if answer else 0)
	return
}

// Sends input to what runs there. Returns how much was taken, as far as the server and the output have room.
put :: proc "contextless" (c: ^Client, data: []u8) -> (taken: int) {
	if c.phase != .Running || c.kex == .Asked || c.kex == .Waiting || c.ended || c.closing || c.error != .None {
		return
	}
	for taken < len(data) {
		size := min(len(data) - taken, int(c.peer_room), int(c.peer_most), DATA_MOST, OUTPUT_BYTES / 2 - c.out)
		if size <= 0 {
			break
		}
		w := message_begin(c, .Channel_Data) // https://www.rfc-editor.org/rfc/rfc4254.html#section-5.2
		put_u32(&w, c.peer)
		put_string(&w, data[taken:][:size])
		message_end(c, &w)
		c.peer_room -= u32(size)
		taken += size
	}
	return
}

// No more input follows. https://www.rfc-editor.org/rfc/rfc4254.html#section-5.3
end :: proc "contextless" (c: ^Client) {
	if c.phase == .Running && !c.ended && !c.closing {
		c.ended = true
		w := message_begin(c, .Channel_Eof)
		put_u32(&w, c.peer)
		message_end(c, &w)
	}
}

@(private)
channel_take :: proc "contextless" (c: ^Client, kind: Message, r: ^Reader, sequence: u32) -> (event: Event) {
	if c.phase < .Ready {
		c.error = .Out_Of_Turn
		return
	}
	#partial switch kind {
	case .Global_Request: // https://www.rfc-editor.org/rfc/rfc4254.html#section-4
		read_text(r)
		if read_u8(r) != 0 {
			w := message_begin(c, .Request_Failure)
			message_end(c, &w)
		}
		return
	case .Request_Success, .Request_Failure:
		return
	case .Channel_Open: // https://www.rfc-editor.org/rfc/rfc4254.html#section-5.1
		read_text(r)
		number := read_u32(r)
		w := message_begin(c, .Channel_Open_Failure)
		put_u32(&w, number)
		put_u32(&w, 1) // not allowed
		put_text(&w, "")
		put_text(&w, "")
		message_end(c, &w)
		return
	}
	if kind < .Channel_Open || kind > .Channel_Failure {
		unknown_answer(c, sequence)
		return
	}
	opening := kind == .Channel_Open_Confirmation || kind == .Channel_Open_Failure
	if read_u32(r) != 0 || opening != (c.phase == .Opening) || c.phase < .Opening {
		c.error = .Out_Of_Turn
		return
	}
	#partial switch kind {
	case .Channel_Open_Confirmation:
		c.peer, c.peer_room, c.peer_most = read_u32(r), read_u32(r), read_u32(r)
		c.phase = .Starting
		if c.terminal != "" { // https://www.rfc-editor.org/rfc/rfc4254.html#section-6.2
			w := request_begin(c, "pty-req", false)
			put_text(&w, c.terminal)
			size_put(c, &w)
			put_string(&w, {0}) // no modes. https://www.rfc-editor.org/rfc/rfc4254.html#section-8
			message_end(c, &w)
		}
		// https://www.rfc-editor.org/rfc/rfc4254.html#section-6.5
		w := request_begin(c, "shell" if c.command == "" else "exec", true)
		if c.command != "" {
			put_text(&w, c.command)
		}
		message_end(c, &w)
	case .Channel_Open_Failure:
		c.error = .Session_Refused
		read_u32(r)
		return {data = read_string(r)}
	case .Channel_Success:
		if c.phase == .Starting {
			c.phase = .Running
			return {kind = .Started}
		}
	case .Channel_Failure:
		if c.phase == .Starting {
			c.error = .Command_Refused
		}
	case .Channel_Window_Adjust: // it never goes above 2^32 - 1. https://www.rfc-editor.org/rfc/rfc4254.html#section-5.2
		c.peer_room = u32(min(u64(c.peer_room) + u64(read_u32(r)), 1 << 32 - 1))
	case .Channel_Data, .Channel_Extended_Data:
		is_error := kind == .Channel_Extended_Data && read_u32(r) == 1
		data := read_string(r)
		if len(data) > WINDOW - int(c.taken) {
			c.error = .Too_Much
			return
		}
		c.taken += u32(len(data))
		if c.taken >= WINDOW / 2 && !c.closing {
			w := message_begin(c, .Channel_Window_Adjust)
			put_u32(&w, c.peer)
			put_u32(&w, c.taken)
			message_end(c, &w)
			c.taken = 0
		}
		return {kind = .Error_Data if is_error else .Data, data = data}
	case .Channel_Eof:
		return {kind = .End}
	case .Channel_Close:
		c.closing = true
		w := message_begin(c, .Channel_Close)
		put_u32(&w, c.peer)
		message_end(c, &w)
		return {kind = .Closed}
	case .Channel_Request: // https://www.rfc-editor.org/rfc/rfc4254.html#section-6.10
		name, answer := read_text(r), read_u8(r) != 0
		if name == "exit-status" {
			return {kind = .Exit, code = read_u32(r)}
		}
		if name == "exit-signal" {
			return {kind = .Exit, data = read_string(r), code = 255}
		}
		if answer {
			w := message_begin(c, .Channel_Failure)
			put_u32(&w, c.peer)
			message_end(c, &w)
		}
	}
	return
}
