#+vet !unused-procedures
/*
The frames of WebSocket for a client, without input or output: it is given what came, and says what it means. RFC 6455
(December 2011). Left out: extensions (9), so also compression. Services 4.28
https://www.rfc-editor.org/rfc/rfc6455.html
*/
package websocket

import "lib:crypto/hash"
import "lib:encoding/json"

MESSAGE_BYTES_MOST :: 64 << 20 // our choice, 10.4: parts are passed on as they come, so this only ends what has no end
CONTROL_BYTES_MOST :: 125 // 5.5
HEADER_BYTES_MOST  :: 14 // 5.2
REASON_BYTES_MOST  :: CONTROL_BYTES_MOST - 2 // 5.5.1

// 5.2
Op :: enum u8 {
	More   = 0, // of the message that has begun
	Text   = 1,
	Binary = 2,
	Close  = 8,
	Ping   = 9,
	Pong   = 10,
}

// 7.4.1
Code :: enum u16 {
	None        = 0, // it is not said
	Normal      = 1000,
	Leaving     = 1001,
	Protocol    = 1002,
	No_Code     = 1005, // never sent: the other side has not said any
	Lost        = 1006, // never sent: the connection ended without a word
	Not_Text    = 1007,
	Too_Large   = 1009,
}

Event :: enum u8 {
	None, // all is read, or there is no more room
	Message, // was that, and `op` says of which kind
	Ping, // to be answered with `control`
	Close, // with `code`, and the reason in `control`
	Broken, // by the server. `code` is what to tell it, and `problem` says why
}

Reader :: struct {
	op:            Op, // of the message, which stays until the next one begins
	begun:         bool, // it has not ended yet
	size:          u64, // of it so far
	text:          Utf8,
	header:        [10]u8,
	header_count:  int,
	in_frame:      bool,
	frame:         Op,
	final:         bool,
	left:          u64, // of the frame
	control:       [CONTROL_BYTES_MOST]u8,
	control_count: int,
	code:          Code,
	problem:       string,
}

// Reads frames up to the next event, and puts what messages have in them into `into`. Without room it goes on until there
// is something to put there. Nothing comes behind Close and Broken.
read :: proc "contextless" (r: ^Reader, data, into: []u8) -> (used, count: int, event: Event) {
	for r.problem == "" {
		if !r.in_frame {
			for r.header_count < header_bytes(r) {
				if used == len(data) {
					return
				}
				r.header[r.header_count] = data[used]
				r.header_count += 1
				used += 1
			}
			if !frame_begin(r) {
				break
			}
		}
		if r.frame >= .Close {
			n := copy(r.control[r.control_count:], data[used:][:min(u64(len(data) - used), r.left)])
			r.control_count += n
			r.left -= u64(n)
			used += n
			if r.left > 0 {
				return
			}
			r.in_frame = false
			if r.frame == .Pong { // nobody asked for one. 5.5.3
				continue
			}
			if r.frame == .Ping {
				return used, count, .Ping
			}
			if close_read(r) {
				return used, count, .Close
			}
			break
		}
		n := copy(into[count:], data[used:][:min(u64(len(data) - used), r.left)])
		if r.op == .Text && !utf8_add(&r.text, into[count:][:n]) {
			broken(r, .Not_Text, "The server sent text that is not UTF-8")
			break
		}
		used += n
		count += n
		r.left -= u64(n)
		if r.left > 0 {
			return
		}
		r.in_frame = false
		if r.final {
			if r.op == .Text && r.text.left > 0 {
				broken(r, .Not_Text, "The server sent text that is not UTF-8")
				break
			}
			r.begun = false
			return used, count, .Message
		}
	}
	return used, count, .Broken
}

@(private)
header_bytes :: proc "contextless" (r: ^Reader) -> int {
	if r.header_count < 2 {
		return 2
	}
	switch r.header[1] & 0x7F {
	case 126: return 4
	case 127: return 10
	}
	return 2
}

@(private)
broken :: proc "contextless" (r: ^Reader, code: Code, problem: string) -> bool {
	r.code, r.problem = code, problem
	return false
}

// Looks at a header that is there as a whole. 5.2, 5.4, 5.5
@(private)
frame_begin :: proc "contextless" (r: ^Reader) -> bool {
	first, second := r.header[0], r.header[1]
	r.final, r.frame = first & 0x80 != 0, Op(first & 0x0F)
	r.left = u64(second & 0x7F)
	least := u64(0) // that needs so long a header
	if r.header_count > 2 {
		r.left = 0
		for b in r.header[2:r.header_count] {
			r.left = r.left << 8 | u64(b)
		}
		least = 126 if r.header_count == 4 else 1 << 16
	}
	r.header_count = 0
	switch {
	case first & 0x70 != 0:
		return broken(r, .Protocol, "The server uses an extension that was not requested")
	case second & 0x80 != 0: // 5.1
		return broken(r, .Protocol, "The server masks what it sends")
	case r.left >> 63 != 0 || r.left < least:
		return broken(r, .Protocol, "The server sent a length that makes no sense")
	}
	switch r.frame {
	case .Close, .Ping, .Pong:
		if !r.final || r.left > CONTROL_BYTES_MOST {
			return broken(r, .Protocol, "The server sent a control frame that is too long or in parts")
		}
		r.control_count = 0
	case .Text, .Binary:
		if r.begun {
			return broken(r, .Protocol, "The server began a message within another")
		}
		r.op, r.begun, r.size, r.text = r.frame, true, 0, {}
	case .More:
		if !r.begun {
			return broken(r, .Protocol, "The server went on with a message that has not begun")
		}
	case:
		return broken(r, .Protocol, "The server sent a frame of a kind that there is not")
	}
	if r.frame < .Close {
		if r.left > MESSAGE_BYTES_MOST - r.size {
			return broken(r, .Too_Large, "The server sent a message that is too large")
		}
		r.size += r.left
	}
	r.in_frame = true
	return true
}

// 5.5.1. Afterwards `control` has the reason only.
@(private)
close_read :: proc "contextless" (r: ^Reader) -> bool {
	if r.control_count == 0 {
		r.code = .No_Code
		return true
	}
	code := Code(u16(r.control[0]) << 8 | u16(r.control[1]))
	if r.control_count == 1 || !code_ok(code) {
		return broken(r, .Protocol, "The server closed with a code that there is not")
	}
	r.control_count = copy(r.control[:], r.control[2:r.control_count])
	text: Utf8
	if !utf8_add(&text, r.control[:r.control_count]) || text.left > 0 {
		return broken(r, .Not_Text, "The server closed with a reason that is not UTF-8")
	}
	r.code = code
	return true
}

// Whether one can be sent. 7.4, and https://www.iana.org/assignments/websocket for 1012 to 1014
code_ok :: proc "contextless" (code: Code) -> bool {
	switch u16(code) {
	case 1000 ..= 1003, 1007 ..= 1014, 3000 ..= 4999: return true
	}
	return false
}

/*
Writes one frame, with a mask of its own that nobody can have guessed (10.3), and returns how long it is: up to
HEADER_BYTES_MOST more than the data. That is read only once, so whoever can still change it gets nothing from that.
*/
write :: proc "contextless" (into: []u8, op: Op, final: bool, mask: [4]u8, data: []u8) -> (count: int) {
	length := len(data)
	into[0] = u8(op) | (0x80 if final else 0)
	switch {
	case length <= CONTROL_BYTES_MOST:
		into[1] = u8(length)
		count = 2
	case length < 1 << 16:
		into[1] = 126
		count = 4
	case:
		into[1] = 127
		count = 10
	}
	for i in 2 ..< count {
		into[i] = u8(length >> uint(8 * (count - 1 - i)))
	}
	into[1] |= 0x80
	mask := mask
	count += copy(into[count:], mask[:])
	for b, i in data {
		into[count + i] = b ~ mask[i & 3]
	}
	return count + length
}

// What goes into a Close frame. Nothing if there is no code.
close_make :: proc "contextless" (into: ^[CONTROL_BYTES_MOST]u8, code: Code, reason: []u8) -> []u8 {
	if code == .None || code == .No_Code {
		return nil
	}
	into[0], into[1] = u8(u16(code) >> 8), u8(code)
	return into[:2 + copy(into[2:], reason)]
}

// -- The handshake, 4.1 --

KEY_BYTES    :: 24
ACCEPT_BYTES :: 28

key_make :: proc "contextless" (random: [16]u8) -> (key: [KEY_BYTES]u8) {
	random := random
	base64(random[:], key[:])
	return
}

// What a server that has understood says to a key
accept_make :: proc "contextless" (key: string) -> (accept: [ACCEPT_BYTES]u8) {
	h: hash.Sha1
	hash.sha1_begin(&h)
	hash.sha1_add(&h, transmute([]u8)key)
	hash.sha1_add(&h, transmute([]u8)string("258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
	digest := hash.sha1_end(&h)
	base64(digest[:], accept[:])
	return
}

// https://www.rfc-editor.org/rfc/rfc4648.html#section-4
@(private)
base64 :: proc "contextless" (bytes, into: []u8) {
	for at := 0; at < len(bytes); at += 3 {
		three: [3]u8
		n := copy(three[:], bytes[at:])
		four := json.base64_four(three)
		for i in n + 1 ..< 4 {
			four[i] = '='
		}
		copy(into[at / 3 * 4:], four[:])
	}
}

// -- Text that comes in parts --

// Where a check of it is, as a character can be cut between two of them.
Utf8 :: struct {
	left:      u8, // bytes that the character still has
	low, high: u8, // what the next one can be
}

// Whether text can go on like that. https://www.rfc-editor.org/rfc/rfc3629.html#section-4
utf8_add :: proc "contextless" (u: ^Utf8, bytes: []u8) -> bool {
	for b in bytes {
		if u.left > 0 {
			if b < u.low || b > u.high {
				return false
			}
			u.left -= 1
			u.low, u.high = 0x80, 0xBF
			continue
		}
		u.low, u.high = 0x80, 0xBF
		switch b {
		case 0x00 ..= 0x7F:
		case 0xC2 ..= 0xDF: u.left = 1
		case 0xE0 ..= 0xEF:
			u.left = 2
			u.low = 0xA0 if b == 0xE0 else 0x80
			u.high = 0x9F if b == 0xED else 0xBF // no half of a pair of UTF-16
		case 0xF0 ..= 0xF4:
			u.left = 3
			u.low = 0x90 if b == 0xF0 else 0x80
			u.high = 0x8F if b == 0xF4 else 0xBF
		case:
			return false
		}
	}
	return true
}
