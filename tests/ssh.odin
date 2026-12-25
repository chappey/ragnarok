package tests

import "core:crypto/aes"
import "core:crypto/chacha20"
import "core:crypto/ecdsa"
import core_ed25519 "core:crypto/ed25519"
import "core:crypto/poly1305"
import "core:crypto/rsa"
import "core:crypto/x25519"
import "core:encoding/base64"
import "core:slice"
import "core:strings"
import "core:testing"
import "lib:ssh"

// Whatever a key is called, its file is whole and leads back to the same key, or there is none.
@(test)
ssh_key_write_is_whole :: proc(t: ^testing.T) {
	key := ssh.key_new({0 = 7, 31 = 9})
	comment := strings.repeat("c", 2100, context.temp_allocator)
	bytes: [2048]u8
	longest := 0
	for count in 0 ..= 2100 {
		file := ssh.key_write(key, comment[:count], 0x12345678, bytes[:])
		if file == nil {
			continue
		}
		longest = count
		back, error := ssh.key_read(string(file))
		testing.expectf(t, error == .None && back == key, "%d bytes: %v", count, error)
	}
	testing.expect(t, longest >= 300 && longest < 2000)
}
// -- Files of keys --

// https://www.rfc-editor.org/rfc/rfc8032.html#section-7.1, the first
@(private = "file")
SECRET :: "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
@(private = "file")
PUBLIC :: "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"

// The file as https://github.com/openssh/openssh-portable/blob/master/PROTOCOL.key has it, put together here.
@(private = "file")
key_file :: proc(cipher, kind: string, public: []u8, second_check: u32 = 5) -> string {
	blob := message("ssh-ed25519", public)
	inner := message(u32(5), second_check, kind, public, slice.concatenate([][]u8{unhex(SECRET), public}, context.temp_allocator), "me")
	for i := u8(1); len(inner) % 8 != 0; i += 1 {
		inner = message(raw(inner), i)
	}
	whole := message(raw(transmute([]u8)string("openssh-key-v1\x00")), cipher, "none", "", u32(1), blob, inner)
	text := base64.encode(whole, allocator = context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "-----BEGIN OPENSSH PRIVATE KEY-----\n")
	for at := 0; at < len(text); at += 68 {
		strings.write_string(&b, text[at:min(at + 68, len(text))])
		strings.write_byte(&b, '\n')
	}
	strings.write_string(&b, "-----END OPENSSH PRIVATE KEY-----\n")
	return strings.to_string(b)
}

@(test)
ssh_key_files :: proc(t: ^testing.T) {
	key := ssh.key_new(unhex_32(SECRET))
	testing.expect_value(t, key.public, unhex_32(PUBLIC))
	public := unhex(PUBLIC)
	file := key_file("none", "ssh-ed25519", public)
	into: [2048]u8
	testing.expect_value(t, string(ssh.key_write(key, "me", 5, into[:])), file)
	for text in ([]string{file, crlf(file)}) {
		back, error := ssh.key_read(text)
		testing.expect(t, error == .None && back == key)
	}

	Bad :: struct {file: string, error: ssh.Key_Error}
	other := unhex(PUBLIC)
	other[3] ~= 1
	for bad in ([]Bad {
		{"", .Not_A_Key},
		{file[1:], .Not_A_Key},
		{file[:200], .Not_A_Key},
		{key_file("aes256-ctr", "ssh-ed25519", public), .Locked},
		{key_file("none", "ssh-rsa", public), .Other_Kind},
		{key_file("none", "ssh-ed25519", public, 6), .Not_A_Key},
		{key_file("none", "ssh-ed25519", other), .Not_A_Key},
		{key_file("none", "ssh-ed25519", public[:31]), .Not_A_Key},
	}) {
		_, error := ssh.key_read(bad.file)
		testing.expect_value(t, error, bad.error)
	}

	blob := message("ssh-ed25519", public)
	line := strings.concatenate({"ssh-ed25519 ", base64.encode(blob, allocator = context.temp_allocator), " me\n"}, context.temp_allocator)
	testing.expect_value(t, string(ssh.key_line(key, "me", into[:])), line)
	print: [ssh.FINGERPRINT_BYTES]u8
	digest := base64.encode(digest_by_core(.Sha256, blob), allocator = context.temp_allocator)
	testing.expect_value(t, ssh.key_fingerprint(key, &print), strings.concatenate({"SHA256:", digest[:43]}, context.temp_allocator))
}

@(private = "file")
crlf :: proc(text: string) -> string {
	out, _ := strings.replace_all(text, "\n", "\r\n", context.temp_allocator)
	return out
}

@(test)
ssh_known_hosts :: proc(t: ^testing.T) {
	ours, theirs := message("ssh-ed25519", unhex(PUBLIC)), message("ssh-ed25519", unhex(SECRET))
	into: [2][512]u8
	line := string(ssh.host_line("host", .Ed25519, ours, into[0][:]))
	other := string(ssh.host_line("host", .Ed25519, theirs, into[1][:]))
	join :: proc(parts: ..string) -> string {
		return strings.concatenate(parts, context.temp_allocator)
	}
	Case :: struct {file: string, name: string, known: ssh.Known, kinds: ssh.Host_Kinds}
	for c, i in ([]Case {
		{"", "host", .New, {}},
		{line, "host", .Same, {.Ed25519}},
		{line, "hos", .New, {}},
		{line, "[host]:23", .New, {}},
		{other, "host", .Changed, {.Ed25519}},
		{join(other, line), "host", .Same, {.Ed25519}}, // it may have several
		{join(line, other), "host", .Same, {.Ed25519}},
		{join("a,", line), "host", .Same, {.Ed25519}},
		{join("[host]:23,b ", line[5:]), "[host]:23", .Same, {.Ed25519}},
		{join("# ", line), "host", .New, {}},
		{join("\r\n", crlf(line)), "host", .Same, {.Ed25519}},
		{line[:len(line) - 1], "host", .Same, {.Ed25519}},
		{join(line[:len(line) - 1], " a comment\n"), "host", .Same, {.Ed25519}},
		{line[:30], "host", .Changed, {.Ed25519}}, // cut off: not to be trusted
		{"host ssh-rsa AAAA\n", "host", .Changed, {.Rsa}},
		{join("@revoked ", line), "host", .Changed, {}},
		{join(line, "@revoked ", line), "host", .Changed, {.Ed25519}},
		{join("@revoked ", other, line), "host", .Same, {.Ed25519}},
		{join("@revoked ", other), "host", .New, {}},
		{join("@cert-authority ", line), "host", .New, {}},
	}) {
		known, kinds := ssh.host_known(c.file, c.name, ours)
		testing.expectf(t, known == c.known && kinds == c.kinds, "%d: %v %v", i, known, kinds)
	}
	name: [64]u8
	testing.expect_value(t, ssh.host_name("host", 22, name[:]), "host")
	testing.expect_value(t, ssh.host_name("host", 2222, name[:]), "[host]:2222")
	testing.expect_value(t, ssh.host_name("::1", 65535, name[:]), "[::1]:65535")
}

// -- A whole connection, with a server whose ciphers, curves and signatures are those of core --

@(private = "file")
raw :: distinct []u8 // that goes into a message as it is

// Numbers, strings behind their length, and what is raw. https://www.rfc-editor.org/rfc/rfc4251.html#section-5
@(private = "file")
message :: proc(parts: ..any) -> []u8 {
	out := make([dynamic]u8, context.temp_allocator)
	count :: proc(out: ^[dynamic]u8, n: u32) {
		append(out, u8(n >> 24), u8(n >> 16), u8(n >> 8), u8(n))
	}
	for part in parts {
		switch v in part {
		case u8:     append(&out, v)
		case u32:    count(&out, v)
		case raw:    append(&out, ..([]u8)(v))
		case string: count(&out, u32(len(v))); append(&out, v)
		case []u8:   count(&out, u32(len(v))); append(&out, ..v)
		case:        panic("not of a message")
		}
	}
	return out[:]
}

@(private = "file")
mpint :: proc(number: []u8) -> []u8 {
	n := number
	for len(n) > 0 && n[0] == 0 {
		n = n[1:]
	}
	return message(n) if len(n) == 0 || n[0] < 0x80 else message(slice.concatenate([][]u8{{0}, n}, context.temp_allocator))
}

@(private = "file")
number_at :: proc(bytes: []u8, at: int) -> int {
	return int(bytes[at]) << 24 | int(bytes[at + 1]) << 16 | int(bytes[at + 2]) << 8 | int(bytes[at + 3])
}

@(private = "file")
Way :: struct {
	cipher:   string,
	key:      [64]u8,
	nonce:    [12]u8,
	sequence: u32,
}

@(private = "file")
Seen :: struct {
	kind: ssh.Event_Kind,
	data: []u8,
	code: u32,
}

@(private = "file")
Wrong :: enum {
	Nothing,
	Signature,
	Long_Signature,
	Zero_Point,
	Short_Point,
	Early_Ignore,
	Ignore_Within,
	Banner_Within,
	Early_Newkeys,
	Other_Host_Key,
	No_Cipher,
}

@(private = "file")
Server :: struct {
	t:         ^testing.T,
	dice:      Dice,
	client:    ^ssh.Client,
	cipher:    string,
	kind:      ssh.Host_Kind,
	strict:    bool,
	wrong:     Wrong,
	host_seed: u8,
	input:     [dynamic]u8,
	output:    [dynamic]u8,
	seen:      [dynamic]Seen,
	sending, receiving: Way,
	keyed:     bool,
	session:   []u8,
	version:   string, // of the client
}

// Seals, or opens, what is behind the first four bytes, in place.
@(private = "file")
way_apply :: proc(w: ^Way, packet: []u8, seal: bool) -> bool {
	head, body, tag := packet[:4], packet[4:len(packet) - 16], packet[len(packet) - 16:]
	if w.cipher == CHACHA {
		// https://datatracker.ietf.org/doc/html/draft-ietf-sshm-chacha20-poly1305-04#section-6
		nonce: [12]u8
		copy(nonce[8:], message(w.sequence))
		stream, single: chacha20.Context
		once: [32]u8
		chacha20.init(&stream, w.key[:32], nonce[:])
		chacha20.keystream_bytes(&stream, once[:])
		chacha20.seek(&stream, 1)
		chacha20.init(&single, w.key[32:], nonce[:])
		made: [16]u8
		if seal {
			chacha20.xor_bytes(&single, head, head)
			chacha20.xor_bytes(&stream, body, body)
			poly1305.sum(tag, packet[:len(packet) - 16], once[:])
			return true
		}
		poly1305.sum(made[:], packet[:len(packet) - 16], once[:])
		chacha20.xor_bytes(&stream, body, body)
		return string(made[:]) == string(tag)
	}
	c: aes.Context_GCM
	aes.init_gcm(&c, w.key[:32 if w.cipher == AES_256 else 16])
	if seal {
		aes.seal_gcm(&c, body, tag, w.nonce[:], head, body)
		return true
	}
	return aes.open_gcm(&c, body, w.nonce[:], head, body, tag)
}

@(private = "file")
way_step :: proc(w: ^Way) {
	w.sequence += 1
	#reverse for &b in w.nonce[4:] {
		b += 1
		if b != 0 {
			break
		}
	}
}

@(private = "file")
CHACHA :: "chacha20-poly1305@openssh.com"
@(private = "file")
AES_256 :: "aes256-gcm@openssh.com"

@(private = "file")
packet_make :: proc(w: ^Way, payload: []u8, padding := -1) -> []u8 {
	padding := padding
	if padding < 0 {
		front, block := 5 if w.cipher == "" else 1, 16 if w.cipher != CHACHA && w.cipher != "" else 8
		for padding = 4; (front + len(payload) + padding) % block != 0; {
			padding += 1
		}
	}
	filler := make([]u8, padding, context.temp_allocator)
	return packet_around(w, message(u8(padding), raw(payload), raw(filler)))
}

@(private = "file")
packet_around :: proc(w: ^Way, body: []u8) -> []u8 {
	tag: [16]u8
	packet := message(body, raw(tag[:0 if w.cipher == "" else 16]))
	if w.cipher != "" {
		way_apply(w, packet, true)
	}
	way_step(w)
	return packet
}

@(private = "file")
say :: proc(s: ^Server, parts: ..any) {
	append(&s.output, ..packet_make(&s.sending, message(..parts)))
}

// Hands everything over in pieces of any size, and takes what comes back.
@(private = "file")
deliver :: proc(s: ^Server) {
	rest := s.output[:]
	for {
		piece := rest[:min(len(rest), 1 + roll(&s.dice, 9 if roll(&s.dice, 3) == 0 && len(rest) < 4000 else 40000))]
		room := ssh.room(s.client)
		piece = piece[:min(len(piece), len(room))]
		copy(room, piece)
		ssh.received(s.client, len(piece))
		rest = rest[len(piece):]
		for {
			event := ssh.next(s.client)
			collect(s)
			if event.kind == .None {
				break
			}
			append(&s.seen, Seen{event.kind, slice.clone(event.data, context.temp_allocator), event.code})
		}
		if len(rest) == 0 || s.client.error != .None {
			break
		}
	}
	clear(&s.output)
}

@(private = "file")
collect :: proc(s: ^Server) {
	out := ssh.output(s.client)
	count := roll(&s.dice, len(out) + 1)
	append(&s.input, ..out[:count])
	ssh.sent(s.client, count)
	append(&s.input, ..ssh.output(s.client))
	ssh.sent(s.client, len(ssh.output(s.client)))
}

// The next message of the client, or nothing.
@(private = "file")
hear :: proc(s: ^Server) -> []u8 {
	collect(s)
	if len(s.input) < 4 {
		return nil
	}
	w := &s.receiving
	head := slice.clone(s.input[:4], context.temp_allocator)
	tag, block, front := 16, 16, 0
	switch w.cipher {
	case "":
		tag, block, front = 0, 8, 4
	case CHACHA:
		nonce: [12]u8
		copy(nonce[8:], message(w.sequence))
		single: chacha20.Context
		chacha20.init(&single, w.key[32:], nonce[:])
		chacha20.xor_bytes(&single, head, head)
		block = 8
	}
	length := number_at(head, 0)
	if !testing.expect(s.t, length <= 35000 && (length + front) % block == 0 && len(s.input) >= 4 + length + tag, "the client sends a bad length") {
		return nil
	}
	packet := slice.clone(s.input[:4 + length + tag], context.temp_allocator)
	remove_range(&s.input, 0, len(packet))
	if w.cipher != "" {
		testing.expect(s.t, way_apply(w, packet, false), "the client seals wrongly")
	}
	way_step(w)
	padding := int(packet[4])
	testing.expect(s.t, padding >= 4 && padding < length)
	return packet[5:4 + length - padding]
}

@(private = "file")
expect_message :: proc(s: ^Server, parts: ..any, loc := #caller_location) {
	got, wanted := hear(s), message(..parts)
	testing.expectf(s.t, string(got) == string(wanted), "got %x, not %x", got, wanted, loc = loc)
}

@(private = "file")
expect_seen :: proc(s: ^Server, kinds: ..ssh.Event_Kind, loc := #caller_location) {
	got := make([]ssh.Event_Kind, len(s.seen), context.temp_allocator)
	for seen, i in s.seen {
		got[i] = seen.kind
	}
	testing.expectf(s.t, slice.equal(got, kinds), "%v, not %v (%v)", got, kinds, s.client.error, loc = loc)
	clear(&s.seen)
}

@(private = "file")
server_make :: proc(t: ^testing.T, cipher := CHACHA, kind := ssh.Host_Kind.Ed25519, strict := true, wrong := Wrong.Nothing) -> (s: ^Server) {
	s = new(Server, context.temp_allocator)
	s.t, s.cipher, s.kind, s.strict, s.wrong = t, cipher, kind, strict, wrong
	s.client = new(ssh.Client, context.temp_allocator)
	s.input.allocator, s.output.allocator, s.seen.allocator = context.temp_allocator, context.temp_allocator, context.temp_allocator
	filler :: proc "contextless" (user_ptr: rawptr, into: []u8) {
		state := (^u64)(user_ptr)
		for &b in into {
			state^ = state^ * 6364136223846793005 + 1442695040888963407
			b = u8(state^ >> 56)
		}
	}
	state := new(u64, context.temp_allocator)
	ssh.begin(s.client, "user", {}, filler, state)
	return
}

@(private = "file")
host_sign :: proc(s: ^Server, digest: []u8) -> (key, signature: []u8) { // without a digest only the key
	seed := make([]u8, 32, context.temp_allocator)
	slice.fill(seed, 7 + s.host_seed)
	switch s.kind {
	case .Ed25519:
		k: core_ed25519.Private_Key
		assert(core_ed25519.private_key_set_bytes(&k, seed))
		public: [32]u8
		mark: [64]u8
		core_ed25519.private_key_public_bytes(&k, public[:])
		key = message("ssh-ed25519", public[:])
		if digest == nil {
			return
		}
		core_ed25519.sign(&k, digest, mark[:])
		return key, message("ssh-ed25519", mark[:])
	case .Ecdsa_P256:
		k: ecdsa.Private_Key
		assert(ecdsa.private_key_set_bytes(&k, .SECP256R1, seed))
		public: [65]u8
		mark: [64]u8
		ecdsa.private_key_public_bytes(&k, public[:])
		key = message("ecdsa-sha2-nistp256", "nistp256", public[:])
		if digest == nil {
			return
		}
		assert(ecdsa.sign_raw(&k, .SHA256, digest, mark[:], deterministic = true))
		return key, message("ecdsa-sha2-nistp256", message(raw(mpint(mark[:32])), raw(mpint(mark[32:]))))
	case .Rsa:
		k: rsa.Private_Key
		assert(rsa.private_key_set_insecure_test(&k))
		n, mark: [256]u8
		assert(rsa.private_key_n(&k, n[:]) == len(n))
		key = message("ssh-rsa", raw(mpint({1, 0, 1})), raw(mpint(n[:])))
		if digest == nil {
			return
		}
		assert(rsa.sign_pkcs1(&k, .SHA256, digest, mark[:]))
		return key, message("rsa-sha2-256", mark[:])
	}
	return
}

// The keys change, whoever wanted that. https://www.rfc-editor.org/rfc/rfc4253.html#section-7
@(private = "file")
exchange :: proc(s: ^Server) -> (ok: bool) {
	first := !s.keyed
	if first {
		collect(s)
		line := strings.clone(string(s.input[:]), context.temp_allocator)
		testing.expect(s.t, strings.has_prefix(line, "SSH-2.0-") && strings.has_suffix(line, "\r\n"))
		s.version = strings.trim_suffix(line, "\r\n")
		clear(&s.input)
		append(&s.output, "Welcome\r\nto this\nSSH-2.0-Test 1\r\n")
		if s.wrong == .Early_Ignore {
			say(s, u8(2), "")
		}
	}
	names := [2]string{"kex-strict-s-v00@openssh.com,curve25519-sha256", "curve25519-sha256"}
	hosts := [ssh.Host_Kind]string{.Ed25519 = "ssh-ed25519", .Ecdsa_P256 = "ecdsa-sha2-nistp256", .Rsa = "rsa-sha2-512,rsa-sha2-256"}
	cipher := s.cipher if s.wrong != .No_Cipher else "aes128-ctr"
	cookie: [16]u8
	ours := message(u8(20), raw(cookie[:]), names[0 if s.strict else 1], hosts[s.kind], cipher, cipher, "hmac-sha1", "hmac-sha1", "none", "none", "", "", u8(1 if s.kind == .Rsa else 0), u32(0))
	say(s, raw(ours))
	if s.kind == .Rsa {
		say(s, u8(31), "a guess, but the first kind of key is not theirs") // https://www.rfc-editor.org/rfc/rfc4253.html#section-7
	}
	#partial switch s.wrong {
	case .Early_Newkeys: say(s, u8(21))
	case .Ignore_Within: say(s, u8(2), "")
	case .Banner_Within:
		if !first {
			say(s, u8(53), "", "")
		}
	}
	deliver(s)
	if s.client.error != .None {
		return false
	}
	theirs, start := hear(s), hear(s)
	if !testing.expect(s.t, len(theirs) > 0 && theirs[0] == 20 && len(start) == 37 && start[0] == 30) {
		return false
	}

	secret, shared, public: [32]u8
	copy(secret[:], roll_bytes(&s.dice, 32))
	x25519.scalarmult_basepoint(public[:], secret[:])
	x25519.scalarmult(shared[:], secret[:], start[5:])
	point := public[:]
	#partial switch s.wrong {
	case .Zero_Point:  point = make([]u8, 32, context.temp_allocator)
	case .Short_Point: point = point[:31]
	}
	if s.wrong == .Other_Host_Key && !first {
		s.host_seed = 1
	}
	key, _ := host_sign(s, nil)
	digest := digest_by_core(.Sha256, message(s.version, "SSH-2.0-Test 1", theirs, ours, key, start[5:], point, raw(mpint(shared[:]))))
	_, signature := host_sign(s, digest)
	if s.wrong == .Signature {
		signature[len(signature) - 1] ~= 1
	} else if s.wrong == .Long_Signature { // right but for a byte more
		signature = message("ssh-ed25519", message(raw(signature[4 + 11 + 4:]), u8(0)))
	}
	if first {
		s.session = digest
	}
	say(s, u8(31), key, point, signature)
	deliver(s)
	if s.client.error != .None {
		return false
	}
	if first {
		testing.expect(s.t, string(s.client.host_key[:s.client.host_key_count]) == string(key))
		expect_seen(s, .Host_Key)
		ssh.host_accept(s.client)
	}
	expect_message(s, u8(21))
	say(s, u8(21))
	for letters, i in ([2]string{"AC", "BD"}) { // https://www.rfc-editor.org/rfc/rfc4253.html#section-7.2
		w := &s.receiving if i == 0 else &s.sending
		derive :: proc(s: ^Server, front: []u8, letter: u8) -> []u8 {
			one := digest_by_core(.Sha256, message(raw(front), letter, raw(s.session)))
			two := digest_by_core(.Sha256, message(raw(front), raw(one)))
			return slice.concatenate([][]u8{one, two}, context.temp_allocator)
		}
		front := message(raw(mpint(shared[:])), raw(digest))
		w.cipher = s.cipher
		copy(w.nonce[:], derive(s, front, letters[0]))
		copy(w.key[:], derive(s, front, letters[1]))
		if s.strict {
			w.sequence = 0
		}
	}
	s.keyed = true
	deliver(s)
	return testing.expect_value(s.t, s.client.error, ssh.Error.None)
}

// Up to a command that runs, on the channel 7 of the server
@(private = "file")
session_open :: proc(s: ^Server) -> bool {
	exchange(s) or_return
	expect_message(s, u8(5), "ssh-userauth")
	say(s, u8(6), "ssh-userauth")
	deliver(s)
	expect_message(s, u8(50), "user", "ssh-connection", "none")
	say(s, u8(53), "Hello", "")
	say(s, u8(51), "publickey,password", u8(0))
	deliver(s)
	expect_seen(s, .Banner, .Login)
	testing.expect(s.t, s.client.ways == {.Key, .Password})
	ssh.login_password(s.client, "secret")
	expect_message(s, u8(50), "user", "ssh-connection", "password", u8(0), "secret")
	say(s, u8(51), "publickey", u8(0))
	deliver(s)
	expect_seen(s, .Login)
	testing.expect(s.t, s.client.ways == {.Key})

	ssh.login_key(s.client, ssh.key_new(unhex_32(SECRET)))
	request := message(u8(50), "user", "ssh-connection", "publickey", u8(1), "ssh-ed25519", message("ssh-ed25519", unhex(PUBLIC)))
	key: core_ed25519.Private_Key
	assert(core_ed25519.private_key_set_bytes(&key, unhex(SECRET)))
	mark: [64]u8
	core_ed25519.sign(&key, message(s.session, raw(request)), mark[:])
	expect_message(s, raw(request), message("ssh-ed25519", mark[:]))
	say(s, u8(52))
	deliver(s)
	expect_seen(s, .Ready)

	ssh.run(s.client, "cat", "xterm", 80, 24)
	expect_message(s, u8(90), "session", u32(0), u32(ssh.WINDOW), u32(ssh.DATA_MOST))
	say(s, u8(91), u32(0), u32(7), u32(100), u32(40))
	deliver(s)
	expect_message(s, u8(98), u32(7), "pty-req", u8(0), "xterm", u32(80), u32(24), u32(0), u32(0), "\x00")
	expect_message(s, u8(98), u32(7), "exec", u8(1), "cat")
	say(s, u8(99), u32(0))
	deliver(s)
	expect_seen(s, .Started)
	return true
}

// Sends as much as makes the client ask for more. All of it has to arrive, and what it asks for has to be what came.
@(private = "file")
stream :: proc(s: ^Server) {
	bytes, asked := 0, 0
	for asked == 0 && bytes < ssh.WINDOW {
		piece := roll_bytes(&s.dice, 200)
		data := slice.concatenate([][]u8{piece, make([]u8, 32000, context.temp_allocator)}, context.temp_allocator)
		is_error := roll(&s.dice, 2) == 0
		if is_error {
			say(s, u8(95), u32(0), u32(1), data)
		} else {
			say(s, u8(94), u32(0), data)
		}
		deliver(s)
		if testing.expect(s.t, len(s.seen) == 1) {
			testing.expect(s.t, s.seen[0].kind == (.Error_Data if is_error else .Data) && string(s.seen[0].data) == string(data))
		}
		clear(&s.seen)
		bytes += len(data)
		if m := hear(s); m != nil {
			testing.expect(s.t, len(m) == 9 && m[0] == 93 && number_at(m, 1) == 7)
			asked = number_at(m, 5)
		}
	}
	testing.expect_value(s.t, asked, bytes)
	testing.expect_value(s.t, s.client.taken, 0)
}

@(test)
ssh_connection :: proc(t: ^testing.T) {
	Case :: struct {cipher: string, kind: ssh.Host_Kind, strict: bool}
	for c in ([]Case{{CHACHA, .Ed25519, true}, {AES_256, .Ecdsa_P256, true}, {"aes128-gcm@openssh.com", .Rsa, false}}) {
		s := server_make(t, c.cipher, c.kind, c.strict)
		if !session_open(s) {
			testing.expectf(t, false, "%v: %v", c, s.client.error)
			continue
		}
		// No more than the server has room for, in pieces that it takes
		data := roll_bytes(&s.dice, 130)
		testing.expect_value(t, ssh.put(s.client, data), 100)
		expect_message(s, u8(94), u32(7), data[:40])
		expect_message(s, u8(94), u32(7), data[40:80])
		expect_message(s, u8(94), u32(7), data[80:100])
		testing.expect_value(t, ssh.put(s.client, data), 0)
		say(s, u8(93), u32(0), u32(1000))
		deliver(s)
		testing.expect_value(t, ssh.put(s.client, data[100:]), 30)
		expect_message(s, u8(94), u32(7), data[100:])
		if c.kind != .Rsa {
			stream(s) // half a MiB, once for each way to seal
		}

		// The server wants new keys, and what is for later waits for them.
		if !exchange(s) {
			continue
		}
		// The client does, while the server still sends.
		s.client.receiving.bytes = ssh.REKEY_BYTES + 1
		say(s, u8(2), "")
		say(s, u8(94), u32(0), "on its way")
		deliver(s)
		expect_seen(s, .Data)
		ssh.resize(s.client, 100, 30)
		testing.expect_value(t, ssh.put(s.client, data), 0)
		if !exchange(s) {
			continue
		}
		expect_message(s, u8(98), u32(7), "window-change", u8(0), u32(100), u32(30), u32(0), u32(0))
		testing.expect_value(t, ssh.put(s.client, data[:9]), 9)
		expect_message(s, u8(94), u32(7), data[:9])

		for _ in 0 ..< 256 {
			say(s, u8(2), "") // the last byte of a nonce comes around
		}
		// What it does not know, and what it does not want
		say(s, u8(80), "keepalive@openssh.com", u8(1))
		say(s, u8(90), "x11", u32(3), u32(10), u32(10))
		say(s, u8(98), u32(0), "keepalive@openssh.com", u8(1))
		number := s.sending.sequence
		say(s, u8(192), "")
		deliver(s)
		expect_message(s, u8(82))
		expect_message(s, u8(92), u32(3), u32(1), "", "")
		expect_message(s, u8(100), u32(7))
		expect_message(s, u8(3), number)

		ssh.end(s.client)
		ssh.end(s.client)
		expect_message(s, u8(96), u32(7))
		testing.expect_value(t, ssh.put(s.client, data), 0)
		say(s, u8(98), u32(0), "exit-status", u8(0), u32(3))
		say(s, u8(96), u32(0))
		say(s, u8(97), u32(0))
		deliver(s)
		testing.expect(t, len(s.seen) > 0 && s.seen[0].code == 3)
		expect_seen(s, .Exit, .End, .Closed)
		expect_message(s, u8(97), u32(7))
		testing.expect(t, len(hear(s)) == 0)
		free_all(context.temp_allocator)
	}
}

// Whoever is in between can do nothing but end it.
@(test)
ssh_changed_packets :: proc(t: ^testing.T) {
	for cipher in ([]string{CHACHA, AES_256}) {
		s := server_make(t, cipher)
		if !session_open(s) {
			testing.expect(t, false)
			continue
		}
		before, way := new_clone(s.client^, context.temp_allocator), s.sending
		attempt :: proc(s: ^Server, before: ^ssh.Client, bytes: []u8) -> ssh.Error {
			s.client^ = before^
			filler := make([]u8, 36000, context.temp_allocator) // it may wait for more than it was sent
			append(&s.output, ..bytes)
			append(&s.output, ..filler)
			deliver(s)
			testing.expect(s.t, len(s.seen) > 0 && s.seen[len(s.seen) - 1].kind == .Failed)
			testing.expect(s.t, ssh.put(s.client, {1}) == 0 && len(ssh.output(s.client)) == 0)
			for seen in s.seen[:max(len(s.seen) - 1, 0)] {
				testing.expect(s.t, seen.kind != .Data || string(seen.data) == "first" || string(seen.data) == "second")
			}
			return s.client.error
		}
		first := packet_make(&way, message(u8(94), u32(0), "first"))
		second := packet_make(&way, message(u8(94), u32(0), "second"))
		for bit in 0 ..< 8 * len(first) {
			first[bit / 8] ~= 1 << uint(bit % 8)
			testing.expectf(t, attempt(s, before, first) == .Tampered && len(s.seen) == 1, "%s takes the bit %d", cipher, bit)
			first[bit / 8] ~= 1 << uint(bit % 8)
			clear(&s.seen)
		}
		for order, i in ([][]u8{second, slice.concatenate([][]u8{first, first}, context.temp_allocator)}) {
			testing.expect_value(t, attempt(s, before, order), ssh.Error.Tampered)
			testing.expect_value(t, len(s.seen), 1 + i)
			clear(&s.seen)
		}
		// Well sealed, but nonsense
		way = s.sending
		testing.expect_value(t, attempt(s, before, packet_around(&way, {})), ssh.Error.Tampered)
		clear(&s.seen)
		block := 8 if cipher == CHACHA else 16
		for padding in ([]int{0, 3, 2 * block - 1, 2 * block, 255}) {
			way = s.sending
			body := make([]u8, 2 * block, context.temp_allocator)
			body[0], body[1] = u8(padding), 2
			testing.expect_value(t, attempt(s, before, packet_around(&way, body)), ssh.Error.Malformed)
			clear(&s.seen)
		}
		Bad :: struct {payload: []u8, error: ssh.Error}
		for bad in ([]Bad {
			{message(u8(94), u32(0), u32(9), u8(1)), .Malformed}, // cut off
			{message(u8(94), u32(1), "x"), .Out_Of_Turn}, // no such channel
			{message(u8(91), u32(0), u32(7), u32(100), u32(40)), .Out_Of_Turn}, // open already
			{message(u8(52)), .Out_Of_Turn}, // logged in already
			{message(u8(21)), .Out_Of_Turn},
			{message(u8(31), "", "", ""), .Out_Of_Turn},
			{message(u8(20), "too short"), .Malformed},
			{message(u8(1), u32(2), "bye", ""), .Disconnected},
		}) {
			way = s.sending
			testing.expect_value(t, attempt(s, before, packet_make(&way, bad.payload)), bad.error)
			if bad.error == .Disconnected && len(s.seen) > 0 {
				testing.expect_value(t, string(s.seen[0].data), "bye")
			}
			clear(&s.seen)
		}
		free_all(context.temp_allocator)
	}
}

@(test)
ssh_bad_hosts :: proc(t: ^testing.T) {
	ERRORS := [Wrong]ssh.Error {
		.Nothing        = .None,
		.Signature      = .Bad_Signature,
		.Long_Signature = .Bad_Signature, // https://www.rfc-editor.org/rfc/rfc8709.html#section-6: 64 bytes
		.Zero_Point     = .Bad_Exchange,
		.Short_Point    = .Bad_Exchange,
		.Early_Ignore   = .Out_Of_Turn, // https://datatracker.ietf.org/doc/html/draft-ietf-sshm-strict-kex-03#section-3.2
		.Ignore_Within  = .Out_Of_Turn, // section 3.1 there
		.Banner_Within  = .Out_Of_Turn,
		.Early_Newkeys  = .Out_Of_Turn,
		.Other_Host_Key = .Other_Key,
		.No_Cipher      = .Nothing_In_Common,
	}
	for error, wrong in ERRORS {
		for kind in ssh.Host_Kind {
			if kind != .Ed25519 && wrong != .Signature {
				continue // the kind of key does not matter to these
			}
			s := server_make(t, kind = kind, wrong = wrong)
			if exchange(s) {
				expect_message(s, u8(5), "ssh-userauth")
				exchange(s)
			}
			testing.expectf(t, s.client.error == error, "%v with %v: %v", wrong, kind, s.client.error)
			free_all(context.temp_allocator)
		}
	}
	for greeting in ([]string{"HTTP/1.1 400 Bad Request\r\n" + "SSH-1.5-old\r\n", strings.repeat("x\n", 65, context.temp_allocator), strings.repeat("x", 1025, context.temp_allocator)}) {
		s := server_make(t)
		append(&s.output, greeting)
		deliver(s)
		testing.expect_value(t, s.client.error, ssh.Error.Not_Ssh)
	}
}
