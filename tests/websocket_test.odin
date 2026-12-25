package tests

import "core:slice"
import "core:testing"
import "core:unicode/utf8"
import "lib:websocket"

// What a client understood of some bytes
Ws_Heard :: struct {
	text:   [dynamic]u8, // of all messages, with a mark behind each
	pings:  [dynamic]u8,
	event:  websocket.Event, // the last one, if it was Close or Broken
	code:   websocket.Code,
	reason: string,
}

// Gives a reader the bytes in pieces that `piece` chooses, with room for as much as `room` says.
@(private="file")
ws_hear :: proc(t: ^testing.T, bytes: []u8, d: ^Dice, piece, room: int) -> (h: Ws_Heard) {
	h.text, h.pings = make([dynamic]u8, context.temp_allocator), make([dynamic]u8, context.temp_allocator)
	r := new(websocket.Reader, context.temp_allocator)
	into := make([]u8, room, context.temp_allocator)
	at, end := 0, 0
	for turn := 0; at < len(bytes); turn += 1 {
		if !testing.expect(t, turn < 4 * len(bytes) + 16, "it does not go on") {
			return
		}
		if at == end {
			end = min(at + (piece if d == nil else 1 + roll(d, piece)), len(bytes))
		}
		used, count, event := websocket.read(r, bytes[at:end], into)
		testing.expect(t, used <= end - at && count <= room && count <= used)
		at += used
		append(&h.text, ..into[:count])
		switch event {
		case .None:
		case .Message:
			append(&h.text, '|')
		case .Ping:
			append(&h.pings, ..r.control[:r.control_count])
		case .Close, .Broken:
			h.event, h.code = event, r.code
			h.reason = string(slice.clone(r.control[:r.control_count], context.temp_allocator)) if event == .Close else r.problem
			testing.expect(t, h.reason != "" || event == .Close)
			return
		}
	}
	return
}

// https://www.rfc-editor.org/rfc/rfc6455.html#section-5.7, and 1.3 for the handshake
@(test)
websocket_examples :: proc(t: ^testing.T) {
	whole := unhex("81 05 48 65 6c 6c 6f  01 03 48 65 6c  80 02 6c 6f  89 05 48 65 6c 6c 6f")
	h := ws_hear(t, whole, nil, len(whole), 64)
	testing.expect_value(t, string(h.text[:]), "Hello|Hello|")
	testing.expect_value(t, string(h.pings[:]), "Hello")

	large := make([]u8, 65536, context.temp_allocator)
	for header, i in ([]string{"82 7E 01 00", "82 7F 00 00 00 00 00 01 00 00"}) {
		data := large[:256 if i == 0 else 65536]
		h = ws_hear(t, slice.concatenate([][]u8{unhex(header), data}, context.temp_allocator), nil, 7000, 4096)
		testing.expect(t, len(h.text) == len(data) + 1 && h.event == .None)
	}

	into: [64]u8
	mask := [4]u8{0x37, 0xfa, 0x21, 0x3d}
	hello := transmute([]u8)string("Hello")
	n := websocket.write(into[:], .Text, true, mask, hello)
	testing.expect(t, slice.equal(into[:n], unhex("81 85 37 fa 21 3d 7f 9f 4d 51 58")))
	n = websocket.write(into[:], .Pong, true, mask, hello)
	testing.expect(t, slice.equal(into[:n], unhex("8a 85 37 fa 21 3d 7f 9f 4d 51 58")))
	out := make([]u8, 65536 + websocket.HEADER_BYTES_MOST, context.temp_allocator)
	n = websocket.write(out, .Binary, true, {}, large[:256])
	testing.expect(t, n == 256 + 8 && slice.equal(out[:4], unhex("82 FE 01 00")))
	n = websocket.write(out, .Binary, true, {}, large)
	testing.expect(t, n == 65536 + 14 && slice.equal(out[:10], unhex("82 FF 00 00 00 00 00 01 00 00")))

	nonce: [16]u8
	copy(nonce[:], "the sample nonce")
	key := websocket.key_make(nonce)
	testing.expect_value(t, string(key[:]), "dGhlIHNhbXBsZSBub25jZQ==")
	accept := websocket.accept_make(string(key[:]))
	testing.expect_value(t, string(accept[:]), "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=")
}

// What a server must not do, and the code that tells it so. The sections are of RFC 6455.
@(test)
websocket_refuses :: proc(t: ^testing.T) {
	Case :: struct {
		what, bytes: string,
		code:        websocket.Code,
	}
	for c in ([]Case{
		{"5.1: a mask", "81 85 37 fa 21 3d 7f 9f 4d 51 58", .Protocol},
		{"5.2: the first reserved bit", "C1 00", .Protocol},
		{"5.2: the second", "A1 00", .Protocol},
		{"5.2: the third", "91 00", .Protocol},
		{"5.2: opcode 3", "83 00", .Protocol},
		{"5.2: opcode 7", "87 00", .Protocol},
		{"5.2: opcode B", "8B 00", .Protocol},
		{"5.2: opcode F", "8F 00", .Protocol},
		{"5.2: the top bit of a length", "82 7F 80 00 00 00 00 00 00 01", .Protocol},
		{"5.2: 16 bits for 125", "82 7E 00 7D", .Protocol},
		{"5.2: 64 bits for 65535", "82 7F 00 00 00 00 00 00 FF FF", .Protocol},
		{"5.5: a Ping in parts", "09 00", .Protocol},
		{"5.5: a Close in parts", "08 00", .Protocol},
		{"5.5: a Ping of 126 bytes", "89 7E 00 7E", .Protocol},
		{"5.4: nothing to go on with", "80 00", .Protocol},
		{"5.4: more after the end", "81 00 80 00", .Protocol},
		{"5.4: a message within another", "01 01 41 81 01 42", .Protocol},
		{"5.5.1: half a code", "88 01 03", .Protocol},
		{"7.4.1: 1005 is never sent", "88 02 03 ED", .Protocol},
		{"7.4.1: 1006 is never sent", "88 02 03 EE", .Protocol},
		{"7.4.2: 999", "88 02 03 E7", .Protocol},
		{"7.4.2: 5000", "88 02 13 88", .Protocol},
		{"8.1: a reason that is not UTF-8", "88 03 03 E8 FF", .Not_Text},
		{"8.1: a reason that is cut", "88 03 03 E8 C3", .Not_Text},
		{"8.1: text that is not UTF-8", "81 02 C3 28", .Not_Text},
		{"8.1: text that is cut", "81 01 C3", .Not_Text},
		{"8.1: text that is cut in the last frame", "01 01 E2 80 01 82", .Not_Text},
		{"8.1: half of a pair of UTF-16", "81 03 ED A0 80", .Not_Text},
		{"8.1: a / that takes two bytes", "81 02 C0 AF", .Not_Text},
		{"10.4: 64 MiB and a byte", "82 7F 00 00 00 00 04 00 00 01", .Too_Large},
		{"10.4: the same in two frames", "02 01 41 80 7F 00 00 00 00 04 00 00 00", .Too_Large},
	}) {
		bytes := unhex(c.bytes)
		for piece in ([]int{1, len(bytes)}) {
			h := ws_hear(t, bytes, nil, piece, 16)
			testing.expectf(t, h.event == .Broken && h.code == c.code, "%s: %v with %v", c.what, h.event, h.code)
		}
	}
	// And what it may do
	h := ws_hear(t, unhex("8A 02 41 42  01 01 E2  89 01 43  00 00  80 02 82 AC  88 05 0F A0 62 79 65  81 01 41"), nil, 3, 16)
	testing.expect_value(t, string(h.text[:]), "€|")
	testing.expect_value(t, string(h.pings[:]), "C")
	testing.expect(t, h.event == .Close && h.code == websocket.Code(4000) && h.reason == "bye")
	h = ws_hear(t, unhex("88 00"), nil, 1, 0)
	testing.expect(t, h.event == .Close && h.code == .No_Code)
}

// Where the bytes are cut, and how much room there is, changes nothing.
@(test)
websocket_cuts :: proc(t: ^testing.T) {
	d: Dice
	bytes := unhex("01 07 61 C3 A9 E2 82 AC F0  89 02 01 02  00 00  80 04 9F 8E 84 7A  82 7E 00 80")
	bytes = slice.concatenate([][]u8{bytes, roll_bytes(&d, 128), unhex("81 00  88 04 03 E8 6F 6B")}, context.temp_allocator)
	want := ws_hear(t, bytes, nil, len(bytes), 512)
	testing.expect_value(t, string(want.text[:12]), "aé€🎄z|")
	testing.expect(t, len(want.text) == 12 + 128 + 2 && want.event == .Close && want.reason == "ok")
	check :: proc(t: ^testing.T, h, want: Ws_Heard) {
		testing.expect(t, slice.equal(h.text[:], want.text[:]) && slice.equal(h.pings[:], want.pings[:]))
		testing.expect(t, h.event == want.event && h.code == want.code && h.reason == want.reason)
	}
	for cut in 1 ..= len(bytes) { // the first piece ends at each place once
		for room in ([]int{1, 5, 512}) {
			check(t, ws_hear(t, bytes, nil, cut, room), want)
		}
	}
	for _ in 0 ..< 500 {
		check(t, ws_hear(t, bytes, &d, 40, 1 + roll(&d, 40)), want)
	}
}

// Text that is right or damaged, in frames and pieces of any size, is taken exactly if core:unicode/utf8 takes it.
@(test)
websocket_text :: proc(t: ^testing.T) {
	d: Dice
	taken, refused := 0, 0
	limits := [4]int{0x80, 0x800, 0x1_0000, 0x11_0000}
	for _ in 0 ..< 4000 {
		text := make([dynamic]u8, context.temp_allocator)
		for _ in 0 ..< 1 + roll(&d, 12) {
			c := rune(roll(&d, limits[roll(&d, 4)]))
			if c >= 0xD800 && c < 0xE000 {
				c = 'x'
			}
			letters, n := utf8.encode_rune(c)
			append(&text, ..letters[:n])
		}
		if roll(&d, 2) == 0 {
			damage(&d, text[:])
		}
		if roll(&d, 8) == 0 {
			pop(&text)
		}
		frames := make([dynamic]u8, context.temp_allocator)
		for at := 0; at < len(text) || at == 0; {
			n := min(roll(&d, 9), len(text) - at)
			append(&frames, (0x01 if at == 0 && len(frames) == 0 else 0x00) | (0x80 if at + n == len(text) else 0), u8(n))
			append(&frames, ..text[at:][:n])
			at += n
			if at == len(text) {
				break
			}
		}
		h := ws_hear(t, frames[:], &d, 6, 1 + roll(&d, 9))
		if utf8.valid_string(string(text[:])) {
			taken += 1
			testing.expect(t, h.event == .None && len(h.text) == len(text) + 1 && string(h.text[:len(text)]) == string(text[:]))
		} else {
			refused += 1
			testing.expect(t, h.event == .Broken && h.code == .Not_Text)
		}
	}
	testing.expect(t, taken > 500 && refused > 500)
}

// Anything at all, which must neither break it nor make it stand still. ws_hear looks at that.
@(test)
websocket_damaged :: proc(t: ^testing.T) {
	d: Dice
	good := unhex("01 03 48 65 6c  89 02 01 02  80 02 6c 6f  82 7E 00 80")
	good = slice.concatenate([][]u8{good, roll_bytes(&d, 128), unhex("81 03 61 62 63  88 04 03 E8 6F 6B")}, context.temp_allocator)
	broken := 0
	for i in 0 ..< 20_000 {
		bytes := slice.clone(good, context.temp_allocator) if i % 4 != 0 else roll_bytes(&d, 1 + roll(&d, 60))
		damage(&d, bytes[:min(len(bytes), 20)] if i % 2 == 0 else bytes)
		h := ws_hear(t, bytes, &d, 50, 1 + roll(&d, 64))
		broken += 1 if h.event == .Broken else 0
		if i % 256 == 0 {
			free_all(context.temp_allocator)
			good = slice.clone(unhex("01 03 48 65 6c  89 02 01 02  80 02 6c 6f  81 03 61 62 63  88 04 03 E8 6F 6B"), context.temp_allocator)
		}
	}
	testing.expect(t, broken > 1000)
}
