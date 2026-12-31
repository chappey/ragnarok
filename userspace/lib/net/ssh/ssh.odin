#+vet !unused-procedures
/*
The client side of SSH 2: it takes the bytes that came from a server, and says what they mean and which to send. It
opens no connection and no file, so what it is given is all that it can touch. Services 59

Architecture (January 2006)  https://www.rfc-editor.org/rfc/rfc4251.html
Authentication               https://www.rfc-editor.org/rfc/rfc4252.html
Transport                    https://www.rfc-editor.org/rfc/rfc4253.html
Connection                   https://www.rfc-editor.org/rfc/rfc4254.html

There is one key exchange (curve25519-sha256), three ciphers (ChaCha20-Poly1305, AES-256-GCM, AES-128-GCM), three
kinds of host keys (Ed25519, ECDSA with P-256, RSA with SHA-256), two ways to log in (an Ed25519 key, a password),
and one session. Left out: compression, forwarding, agents, certificates, keyboard-interactive, all with SHA-1.
*/
// [doc:services/59#59]
package lib_ssh

import "lib:crypto/hash"
import "lib:crypto/secret"

INPUT_BYTES  :: 128 * 1024 // our choice: two packets, and more to come
OUTPUT_BYTES :: 96 * 1024 // our choice
WINDOW       :: 1 << 20 // our choice: how much the server may send before we have to ask for more
DATA_MOST    :: 32768 // of one packet, that everybody takes. https://www.rfc-editor.org/rfc/rfc4253.html#section-6.1
REKEY_BYTES  :: 1 << 30 // https://www.rfc-editor.org/rfc/rfc4253.html#section-9
LATER_BYTES  :: 4096 // our choice: messages that wait for new keys

Random :: #type proc "contextless" (user_ptr: rawptr, into: []u8)

Error :: enum u8 {
	None,
	Not_Ssh,
	Malformed,
	Tampered,
	Out_Of_Turn,
	Nothing_In_Common,
	Bad_Exchange,
	Bad_Signature,
	Other_Key, // than at the start of the same connection
	Too_Much,
	Session_Refused,
	Command_Refused,
	Disconnected,
}

error_text :: proc "contextless" (error: Error) -> string {
	switch error {
	case .None:
	case .Not_Ssh:           return "It does not speak SSH 2"
	case .Malformed:         return "It sent a message that makes no sense"
	case .Tampered:          return "What it sent was changed on the way"
	case .Out_Of_Turn:       return "It sent a message out of turn"
	case .Nothing_In_Common: return "It knows none of our ciphers or kinds of keys"
	case .Bad_Exchange:      return "The exchange of keys failed"
	case .Bad_Signature:     return "It has not got the key that it shows"
	case .Other_Key:         return "It shows another key than before"
	case .Too_Much:          return "It wants too much at a time"
	case .Session_Refused:   return "It opens no session"
	case .Command_Refused:   return "It does not run that"
	case .Disconnected:      return "It has ended the connection"
	}
	return ""
}

Event_Kind :: enum u8 {
	None, // until more has come
	Host_Key, // is g.host_key the right one? host_accept goes on
	Banner, // `data` is for whoever logs in. https://www.rfc-editor.org/rfc/rfc4252.html#section-5.4
	Login, // login_key or login_password goes on, as `ways` says
	Ready, // for `run`
	Started, // it runs
	Data, // what it prints
	Error_Data, // the same, for errors
	End, // it prints no more
	Exit, // with `code`
	Closed, // all is over
	Failed, // see `error`, and `data` for what the server said
}

Event :: struct {
	kind: Event_Kind,
	data: []u8, // until the next call
	code: u32,
}

Way :: enum u8 {
	Key,
	Password,
}

@(private)
Kex :: enum u8 {
	None,
	Asked, // our KEXINIT has gone out, theirs has not come
	Waiting, // for their part
	Showing, // the key of the host, to whoever has to say
	Changing, // our NEWKEYS has gone out, theirs has not come
}

@(private)
Phase :: enum u8 {
	Greeting,
	Exchange,
	Service,
	Login,
	Ready,
	Opening,
	Starting,
	Running,
	Over,
}

Client :: struct {
	random:   Random,
	user_ptr: rawptr,
	error:    Error,
	phase:    Phase,
	kex:      Kex,
	strict:   bool, // https://datatracker.ietf.org/doc/html/draft-ietf-sshm-strict-kex-03#section-3
	skip:     bool, // the next packet, which was a wrong guess

	input:      [INPUT_BYTES]u8,
	from, to:   int, // of it, what has not been read
	output:     [OUTPUT_BYTES]u8,
	out:        int,
	later:      [LATER_BYTES]u8, // messages, each behind its length
	late:       int,

	sending, receiving: Direction,
	ciphers:            [2]Cipher, // chosen for the next keys, out and in
	greeting:           hash.Sha256, // of both versions, with which each exchange begins
	exchange:           hash.Sha256, // of all that both have said for this one
	secret:             [32]u8, // of X25519
	host_kind:          Host_Kind,
	kinds:              Host_Kinds, // what is known of the host already, to be asked for first
	host_key:           [1024]u8,
	host_key_count:     int,
	session:            [32]u8,
	keyed:              bool, // there is a session
	shared:             [37]u8, // the secret that both have, as an mpint
	shared_count:       int,
	digest:             [32]u8,

	user:       string,
	ways:       bit_set[Way], // that the server still takes
	command:    string, // "": a shell
	terminal:   string, // "": none
	columns, rows: int,

	peer:       u32, // the number of the channel there
	peer_room:  u32, // what we may send
	peer_most:  u32, // at once
	taken:      u32, // since we last asked for more
	ended, closing: bool, // our side
}

// The user and what is given to `run` have to stay where they are.
begin :: proc "contextless" (c: ^Client, user: string, known: Host_Kinds, random: Random, user_ptr: rawptr = nil) {
	c.user, c.kinds, c.random, c.user_ptr = user, known, random, user_ptr
	c.out = copy(c.output[:], VERSION + "\r\n")
	hash.sha256_begin(&c.exchange)
}

// -- The bytes --

// Where to put what came from the server; then say how much with `received`.
room :: proc "contextless" (c: ^Client) -> []u8 {
	if c.from > 0 {
		c.to = copy(c.input[:], c.input[c.from:c.to])
		c.from = 0
	}
	return c.input[c.to:]
}

received :: proc "contextless" (c: ^Client, count: int) {
	c.to += count
}

// What has to be sent to the server; then say how much was with `sent`.
output :: proc "contextless" (c: ^Client) -> []u8 {
	return c.output[:c.out]
}

sent :: proc "contextless" (c: ^Client, count: int) {
	c.out = copy(c.output[:], c.output[count:c.out])
}

// -- What happens --

next :: proc "contextless" (c: ^Client) -> Event {
	for {
		// Whoever sends without reading gets no more answers than there is room for.
		if c.error != .None || c.phase == .Over || c.kex == .Showing || c.out > OUTPUT_BYTES / 2 {
			return {}
		}
		if c.phase == .Greeting {
			if !version_take(c) {
				return failure(c) if c.error != .None else {}
			}
			continue
		}
		if c.kex == .None && c.phase >= .Login && (c.sending.bytes > REKEY_BYTES || c.receiving.bytes > REKEY_BYTES) {
			kex_ask(c)
		}
		sequence := c.receiving.sequence
		payload, bytes, error := packet_open(&c.receiving, c.input[c.from:c.to])
		if error != .None {
			c.error = error
			return failure(c)
		}
		if bytes == 0 {
			return {}
		}
		c.from += bytes
		if !c.keyed && c.receiving.sequence == 0 {
			c.error = .Too_Much // https://datatracker.ietf.org/doc/html/draft-ietf-sshm-strict-kex-03#section-3.2
			return failure(c)
		}
		if c.skip {
			c.skip = false
			continue
		}
		event := message_take(c, payload, sequence)
		if c.error != .None {
			event = failure(c, event.data)
		}
		if event.kind != .None {
			return event
		}
	}
}

@(private)
failure :: proc "contextless" (c: ^Client, data: []u8 = nil) -> Event {
	over(c)
	return {kind = .Failed, data = data}
}

// No more messages, so no more keys. What is in the output already can still be sent.
@(private)
over :: proc "contextless" (c: ^Client) {
	c.phase = .Over
	secrets_forget(&c.sending)
	secrets_forget(&c.receiving)
	secret.wipe(&c.secret)
	secret.wipe(&c.shared)
	secret.wipe(&c.digest)
	secret.wipe(&c.session)
	secret.wipe(&c.exchange)
	secret.wipe(&c.later) // there may be a password in it
	c.late = 0
}

// https://www.rfc-editor.org/rfc/rfc4250.html#section-4.1.2
@(private)
Message :: enum u8 {
	Disconnect                = 1,
	Ignore                    = 2,
	Unimplemented             = 3,
	Debug                     = 4,
	Service_Request           = 5,
	Service_Accept            = 6,
	Ext_Info                  = 7, // https://www.rfc-editor.org/rfc/rfc8308.html#section-2.3
	Kexinit                   = 20,
	Newkeys                   = 21,
	Kex_Ecdh_Init             = 30, // https://www.rfc-editor.org/rfc/rfc5656.html#section-7.1
	Kex_Ecdh_Reply            = 31,
	Userauth_Request          = 50,
	Userauth_Failure          = 51,
	Userauth_Success          = 52,
	Userauth_Banner           = 53,
	Userauth_Passwd_Changereq = 60, // https://www.rfc-editor.org/rfc/rfc4252.html#section-8
	Global_Request            = 80,
	Request_Success           = 81,
	Request_Failure           = 82,
	Channel_Open              = 90,
	Channel_Open_Confirmation = 91,
	Channel_Open_Failure      = 92,
	Channel_Window_Adjust     = 93,
	Channel_Data              = 94,
	Channel_Extended_Data     = 95,
	Channel_Eof               = 96,
	Channel_Close             = 97,
	Channel_Request           = 98,
	Channel_Success           = 99,
	Channel_Failure           = 100,
}

@(private)
message_take :: proc "contextless" (c: ^Client, payload: []u8, sequence: u32) -> (event: Event) {
	r := Reader{rest = payload}
	number := read_u8(&r)
	kind := Message(number)
	if !c.keyed && c.strict && number < 20 && kind != .Disconnect {
		c.error = .Out_Of_Turn
		return
	}
	#partial switch kind {
	case .Disconnect: // https://www.rfc-editor.org/rfc/rfc4253.html#section-11.1
		read_u32(&r)
		c.error = .Disconnected
		return {data = read_string(&r)}
	case .Ignore, .Unimplemented, .Debug, .Ext_Info:
		return
	case .Kexinit:
		kexinit_take(c, payload)
		secret.stack_wipe(STACK_BYTES)
		return
	case .Kex_Ecdh_Reply:
		event = reply_take(c, &r)
		secret.stack_wipe(STACK_BYTES)
		return
	case .Newkeys:
		newkeys_take(c)
		secret.stack_wipe(STACK_BYTES)
		return
	}
	// https://www.rfc-editor.org/rfc/rfc4253.html#section-7.1: nothing else between their KEXINIT and NEWKEYS
	if c.kex >= .Waiting || !c.keyed {
		c.error = .Out_Of_Turn
		return
	}
	if number >= 80 {
		event = channel_take(c, kind, &r, sequence)
	} else {
		event = login_take(c, kind, &r, sequence)
	}
	if r.bad {
		c.error = .Malformed
	}
	return
}

// -- Sending --

// Begins a message at the end of the output, or among those for later. message_end sends it.
@(private)
message_begin :: proc "contextless" (c: ^Client, kind: Message) -> (w: Writer) {
	if waits(c, kind) {
		w.into = c.later[min(c.late + 4, LATER_BYTES):]
	} else {
		w.into = c.output[min(c.out + 5, OUTPUT_BYTES):]
	}
	put_u8(&w, u8(kind))
	return
}

@(private)
message_end :: proc "contextless" (c: ^Client, w: ^Writer) {
	if c.phase == .Over { // without keys it would go out as it is
		secret.wipe_bytes(w.into[:w.count])
		return
	}
	if !w.full && waits(c, Message(w.into[0])) {
		u32_store(c.later[c.late:], u32(w.count))
		c.late += 4 + w.count
		return
	}
	size := 0
	if !w.full {
		size = packet_seal(&c.sending, c.output[c.out:], w.count, c.random, c.user_ptr)
	}
	if size == 0 {
		secret.wipe_bytes(w.into[:w.count]) // there may be a password in it
		c.error = .Too_Much
		return
	}
	c.out += size
}

// https://www.rfc-editor.org/rfc/rfc4253.html#section-7.1: while keys are exchanged, only what is for that
@(private)
waits :: proc "contextless" (c: ^Client, kind: Message) -> bool {
	return (c.kex == .Asked || c.kex == .Waiting || c.kex == .Showing) && u8(kind) >= 50
}

@(private)
later_send :: proc "contextless" (c: ^Client) {
	for at := 0; at < c.late; {
		count := int(u32_load(c.later[at:]))
		w := Writer{into = c.output[min(c.out + 5, OUTPUT_BYTES):]}
		put_bytes(&w, c.later[at + 4:][:count])
		message_end(c, &w)
		at += 4 + count
	}
	secret.wipe_bytes(c.later[:c.late])
	c.late = 0
}

// https://www.rfc-editor.org/rfc/rfc4253.html#section-11.4
@(private)
unknown_answer :: proc "contextless" (c: ^Client, sequence: u32) {
	w := message_begin(c, .Unimplemented)
	put_u32(&w, sequence)
	message_end(c, &w)
}

// Says goodbye, if there is still somebody to say it to.
leave :: proc "contextless" (c: ^Client) {
	if c.keyed && c.phase != .Over {
		w := message_begin(c, .Disconnect)
		put_u32(&w, 11) // by the application. https://www.rfc-editor.org/rfc/rfc4253.html#section-11.1
		put_text(&w, "")
		put_text(&w, "")
		message_end(c, &w)
	}
	over(c)
}
