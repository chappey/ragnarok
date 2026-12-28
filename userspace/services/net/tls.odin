package net

import "base:intrinsics"
import "lib:crypto/certificate"
import "lib:crypto/cipher"
import "lib:crypto/curve"
import "lib:crypto/hash"
import "lib:crypto/kem"
import "lib:crypto/secret"
import "lib:fmt"

// TLS 1.3 for a client, one server for each job, session or stream. RFC 8446, with X25519, alone and with
// ML-KEM-768 (RFC 10024), P-256, P-384, AES-GCM and ChaCha20-Poly1305. No earlier version, no early data. Services 10

RECORD_BYTES_MOST  :: 16384 // https://www.rfc-editor.org/rfc/rfc8446.html#section-5.1
SEALED_BYTES_MOST  :: RECORD_BYTES_MOST + 256 // https://www.rfc-editor.org/rfc/rfc8446.html#section-5.2
MESSAGE_BYTES_MOST :: 64 * 1024 // our choice: a server's certificates take a tenth of it
COOKIE_BYTES_MOST  :: 4096 // our choice: the few that there are have about a hundred

// https://www.rfc-editor.org/rfc/rfc8446.html#appendix-B.1
Content :: enum u8 {
	Change    = 20, // means nothing any more
	Alert     = 21,
	Handshake = 22,
	Data      = 23,
}

// https://www.rfc-editor.org/rfc/rfc8446.html#appendix-B.3
Message :: enum u8 {
	Client_Hello         = 1,
	Server_Hello         = 2,
	New_Ticket           = 4,
	Encrypted_Extensions = 8,
	Certificate          = 11,
	Certificate_Request  = 13,
	Certificate_Verify   = 15,
	Finished             = 20,
	Key_Update           = 24,
	Message_Hash         = 254, // never sent
}

// https://www.rfc-editor.org/rfc/rfc8446.html#appendix-B.2
Alert :: enum u8 {
	Close             = 0,
	Unexpected        = 10,
	Bad_Record        = 20,
	Bad_Certificate   = 42,
	Expired           = 45,
	Illegal           = 47,
	Unknown_Authority = 48,
	Decode_Error      = 50,
	Decrypt_Error     = 51,
	Old_Version       = 70,
	Internal          = 80,
	Unsupported       = 110,
}

// The suites that we offer, the best first. https://www.rfc-editor.org/rfc/rfc8446.html#appendix-B.4
Suite :: struct {
	number: u16be,
	kind:   cipher.Kind,
	hash:   hash.Kind, // of the transcript and of all secrets
	name:   string,
}

@(rodata)
suites := [?]Suite {
	{0x1302, .Aes_256_Gcm, .Sha384, "TLS_AES_256_GCM_SHA384"},
	{0x1301, .Aes_128_Gcm, .Sha256, "TLS_AES_128_GCM_SHA256"},
	{0x1303, .Chacha20_Poly1305, .Sha256, "TLS_CHACHA20_POLY1305_SHA256"},
}

// The ways to agree on a secret, the best first. https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.7
Group :: struct {
	number: u16be,
	kind:   enum u8 {
		Hybrid, // ML-KEM-768 before X25519, so that both have to fail
		X25519,
		Nist,
	},
	curve:  curve.Curve, // for .Nist
	name:   string,
}

@(rodata)
groups := [?]Group {
	{0x11EC, .Hybrid, {}, "X25519MLKEM768"}, // https://www.rfc-editor.org/rfc/rfc10024.html#section-7.1
	{29, .X25519, {}, "X25519"},
	{23, .Nist, .P256, "secp256r1"}, // every server has to have it. https://www.rfc-editor.org/rfc/rfc8446.html#section-9.1
	{24, .Nist, .P384, "secp384r1"},
}

// Our side of it, for one handshake
Exchange :: struct {
	secret:      [32]u8, // X25519, by itself or as the second half
	number:      [curve.ECDH_SECRET_BYTES_MOST]u8, // P-256 or P-384, only once the server wants one of them
	kem_public:  kem.Public_Key,
	kem_private: kem.Private_Key,
}

// As long as the hash of the suite; the rest of it means nothing.
Secret :: [hash.DIGEST_BYTES_MOST]u8

// What protects one direction
Traffic :: struct {
	secret: Secret,
	key:    cipher.Key,
	iv:     [12]u8,
	count:  u64, // records so far
	on:     bool,
}

// What a secure connection is while nothing is on its way: keep.odin has it as long as no job does.
Live :: struct {
	suite:      ^Suite,
	in_, out:   Traffic,
	resumption: Secret, // what tickets are made from. https://www.rfc-editor.org/rfc/rfc8446.html#section-7.1
	proven:     u64, // when the server showed its certificates
}

// A connection that is secure
Tls :: struct {
	exchange:      Exchange,
	c:             ^Connection,
	server:        Server,
	using live:    Live,
	ticket:        Ticket, // what we show the server instead of asking for its certificates
	offered:       bool, // there is one
	// Of all messages. Which of the two counts is only known once the server has chosen a suite.
	transcript:    struct {
		sha256: hash.Sha256,
		sha384: hash.Sha384,
	},
	over:          bool, // the server has said that it is done
	problem:       string,
	record:        [SEALED_BYTES_MOST]u8,
	at, count:     int, // of the data in `record` that nobody has read
	message:       [MESSAGE_BYTES_MOST]u8,
	message_count: int, // bytes that have arrived
	message_used:  int, // and those of the last message returned
	sealed:        [5 + SEALED_BYTES_MOST]u8,
	multiplexed:   bool, // both sides have agreed on HTTP/2
	steady:        bool, // it belongs to a session, where nothing can wait for the rest of a record
	hello:         [1024 + size_of(kem.Public_Key) + COOKIE_BYTES_MOST + TICKET_BYTES_MOST]u8,
	chain:         [MESSAGE_BYTES_MOST]u8, // the server's certificates, which its key is in
	alert:         [48]u8,
}

g_tls_last: struct { // the last connection that was secure, for `net`
	group:   ^Group,
	suite:   ^Suite,
	resumed: bool,
}

NOT_ALLOWED  :: "The server sent something it may not"
OUT_OF_ORDER :: "The server's handshake is out of order"
MALFORMED    :: "The server's handshake makes no sense"

// Ends the connection for a reason that it also tells the server.
tls_fail :: proc "contextless" (alert: Alert, problem: string) -> bool {
	if g_tls.problem == "" {
		g_tls.problem = problem
		record_send(.Alert, {2, u8(alert)})
	}
	return false
}

// -- Records --

// Sends up to RECORD_BYTES_MOST bytes.
record_send :: proc "contextless" (content: Content, data: []u8) -> bool {
	t := g_tls
	return tcp_write(t.c, record_seal(&t.live, t.sealed[:], content, data))
}

// Makes a record in `into`, which has room for 22 bytes more than the data.
// https://www.rfc-editor.org/rfc/rfc8446.html#section-5
record_seal :: proc "contextless" (l: ^Live, into: []u8, content: Content, data: []u8) -> []u8 {
	length := copy(into[5:][:min(RECORD_BYTES_MOST, len(into) - 22)], data)
	outer := content
	if l.out.on {
		into[5 + length] = u8(content)
		length += 1
		outer = .Data
	}
	total := length + (16 if l.out.on else 0)
	into[0], into[1], into[2] = u8(outer), 3, 3
	into[3], into[4] = u8(total >> 8), u8(total)
	if l.out.on {
		tag := cipher.seal(&l.out.key, nonce_next(&l.out), into[:5], into[5:][:length])
		copy(into[5 + length:], tag[:])
	}
	return into[:5 + total]
}

// https://www.rfc-editor.org/rfc/rfc8446.html#section-5.3
nonce_next :: proc "contextless" (t: ^Traffic) -> (nonce: [12]u8) {
	nonce = t.iv
	count := transmute([8]u8)u64be(t.count)
	for b, i in count {
		nonce[4 + i] ~= b
	}
	t.count += 1
	return
}

exact_read :: proc "contextless" (into: []u8) -> bool {
	t := g_tls
	rest := into
	for len(rest) > 0 {
		if t.steady && t.c.in_count == 0 {
			t.problem = "The server cuts what it says into pieces"
			return false
		}
		n := tcp_read(t.c, rest)
		if n == 0 {
			if t.problem == "" { // whoever cut it off need not be the server
				t.problem = t.c.problem if t.c.problem != "" else "The connection ended before the server said so"
			}
			return false
		}
		rest = rest[n:]
	}
	return true
}

// Brings the next record into `record`, opened.
record_read :: proc "contextless" () -> (content: Content, data: []u8, ok: bool) {
	t := g_tls
	for {
		header: [5]u8
		exact_read(header[:]) or_return
		length := int(header[3]) << 8 | int(header[4])
		content = Content(header[0])
		if length > (SEALED_BYTES_MOST if t.in_.on else RECORD_BYTES_MOST) || header[1] != 3 {
			tls_fail(.Decode_Error, "The server does not speak TLS")
			return
		}
		data = t.record[:length]
		exact_read(data) or_return
		// https://www.rfc-editor.org/rfc/rfc8446.html#appendix-D.4
		if content == .Change && length == 1 && data[0] == 1 && !t.out.on {
			continue
		}
		if !t.in_.on {
			ok = length > 0 || tls_fail(.Unexpected, NOT_ALLOWED) // https://www.rfc-editor.org/rfc/rfc8446.html#section-5.1
			return content, data, ok
		}
		tag: [16]u8
		if content != .Data || length < 17 {
			tls_fail(.Unexpected, NOT_ALLOWED)
			return
		}
		data = data[:length - 16]
		copy(tag[:], t.record[length - 16:length])
		if !cipher.open(&t.in_.key, nonce_next(&t.in_), header[:], data, tag) {
			tls_fail(.Bad_Record, "Something on the way changed the data")
			return
		}
		for len(data) > 0 && data[len(data) - 1] == 0 { // https://www.rfc-editor.org/rfc/rfc8446.html#section-5.4
			data = data[:len(data) - 1]
		}
		if len(data) == 0 || len(data) > RECORD_BYTES_MOST + 1 {
			tls_fail(.Unexpected, NOT_ALLOWED)
			return
		}
		content = Content(data[len(data) - 1])
		return content, data[:len(data) - 1], true
	}
}

// -- Keys --

// https://www.rfc-editor.org/rfc/rfc8446.html#section-7.1
label_expand :: proc "contextless" (secret: ^Secret, label: string, extra: []u8, out: []u8) {
	info: [2 + 1 + 6 + 12 + 1 + 255]u8 // the nonce of a ticket can be as long as its length can say
	info[1], info[2] = u8(len(out)), u8(6 + len(label))
	at := 3 + copy(info[3:], "tls13 ")
	at += copy(info[at:], label)
	info[at] = u8(len(extra))
	at += 1
	at += copy(info[at:], extra)
	hash.hkdf_expand(g_tls.suite.hash, whole(secret), info[:at], out)
}

// The part of a secret or hash that counts
whole :: proc "contextless" (secret: ^Secret) -> []u8 {
	return secret[:hash.digest_bytes(g_tls.suite.hash)]
}

// With the hash of all messages so far
secret_derive :: proc "contextless" (secret: ^Secret, label: string) -> (out: Secret) {
	sum := transcript_sum()
	label_expand(secret, label, whole(&sum), whole(&out))
	return
}

// The next secret down the schedule, with what is new mixed in.
secret_next :: proc "contextless" (secret: ^Secret, new: []u8) -> Secret {
	messages := g_tls.transcript
	transcript_begin()
	salt := secret_derive(secret, "derived") // from no messages at all
	g_tls.transcript = messages
	return hash.hkdf_extract(g_tls.suite.hash, whole(&salt), new)
}

transcript_begin :: proc "contextless" () {
	hash.sha256_begin(&g_tls.transcript.sha256)
	hash.sha384_begin(&g_tls.transcript.sha384)
}

transcript_add :: proc "contextless" (message: []u8) {
	hash.sha256_add(&g_tls.transcript.sha256, message)
	hash.sha384_add(&g_tls.transcript.sha384, message)
}

transcript_sum :: proc "contextless" () -> (sum: Secret) {
	h := g_tls.transcript
	switch g_tls.suite.hash {
	case .Sha256:
		digest := hash.sha256_end(&h.sha256)
		copy(sum[:], digest[:])
	case .Sha384:
		digest := hash.sha384_end(&h.sha384)
		copy(sum[:], digest[:])
	case .Sha512: // no suite has it
	}
	return
}

// https://www.rfc-editor.org/rfc/rfc8446.html#section-7.3
traffic_start :: proc "contextless" (t: ^Traffic, secret: Secret) {
	t.secret = secret
	kind := g_tls.suite.kind
	bytes: [32]u8
	key := bytes[:cipher.secret_bytes(kind)]
	label_expand(&t.secret, "key", nil, key)
	label_expand(&t.secret, "iv", nil, t.iv[:])
	t.on = cipher.key_set(&t.key, kind, key)
	t.count = 0
}

// https://www.rfc-editor.org/rfc/rfc8446.html#section-7.2
traffic_update :: proc "contextless" (t: ^Traffic) {
	next: Secret
	label_expand(&t.secret, "traffic upd", nil, whole(&next))
	traffic_start(t, next)
}

// -- Messages --

// Takes numbers and chunks off the front of a message. After running out it stays `failed`.
Reader :: struct {
	data:   []u8,
	failed: bool,
}

take :: proc "contextless" (t: ^Reader, bytes: int) -> []u8 {
	if t.failed || bytes > len(t.data) {
		t.failed = true
		return nil
	}
	chunk := t.data[:bytes]
	t.data = t.data[bytes:]
	return chunk
}

take_number :: proc "contextless" (t: ^Reader, bytes: int) -> (n: int) {
	for b in take(t, bytes) {
		n = n << 8 | int(b)
	}
	return
}

// Something behind its own length
take_sized :: proc "contextless" (t: ^Reader, bytes: int) -> []u8 {
	return take(t, take_number(t, bytes))
}

// Whether that was all of it
read_whole :: proc "contextless" (t: ^Reader) -> bool {
	return !t.failed && len(t.data) == 0
}

// The next handshake message with its 4 byte header, which stays until the next call. The caller
// adds it to the transcript.
message_read :: proc "contextless" () -> (kind: Message, whole: []u8, ok: bool) {
	t := g_tls
	copy(t.message[:], t.message[t.message_used:t.message_count])
	t.message_count -= t.message_used
	t.message_used = 0
	for {
		if kind, whole, ok = message_take(); ok || t.problem != "" {
			return
		}
		content, data := record_read() or_return
		if content == .Alert {
			alert_in(data)
			return
		}
		if content != .Handshake {
			tls_fail(.Unexpected, NOT_ALLOWED)
			return
		}
		message_add(data) or_return
	}
}

// Puts a record behind what has arrived of the messages. One can be cut into several, but none is empty.
// https://www.rfc-editor.org/rfc/rfc8446.html#section-5.1
message_add :: proc "contextless" (data: []u8) -> bool {
	t := g_tls
	if len(data) == 0 {
		return tls_fail(.Unexpected, NOT_ALLOWED)
	}
	if copy(t.message[t.message_count:], data) != len(data) {
		return tls_fail(.Decode_Error, "The server's handshake is too long")
	}
	t.message_count += len(data)
	return true
}

// The next message, if all of it has arrived. It stays until more is added.
message_take :: proc "contextless" () -> (kind: Message, whole: []u8, ok: bool) {
	t := g_tls
	rest := t.message[t.message_used:t.message_count]
	if len(rest) < 4 {
		return
	}
	length := 4 + (int(rest[1]) << 16 | int(rest[2]) << 8 | int(rest[3]))
	if length > len(t.message) {
		tls_fail(.Decode_Error, "The server's handshake is too long")
		return
	}
	if len(rest) < length {
		return
	}
	t.message_used += length
	return Message(rest[0]), rest[:length], true
}

// The next message, without its header, added to the transcript
message_next :: proc "contextless" () -> (kind: Message, body: Reader, ok: bool) {
	whole: []u8
	kind, whole = message_read() or_return
	transcript_add(whole)
	return kind, {data = whole[4:]}, true
}

// The same for one of the kind that has to come now
message_want :: proc "contextless" (want: Message) -> (body: Reader, ok: bool) {
	kind: Message
	kind, body = message_next() or_return
	if kind != want {
		return {}, tls_fail(.Unexpected, OUT_OF_ORDER)
	}
	return body, true
}

message_send :: proc "contextless" (whole: []u8) -> bool {
	message_size(whole)
	transcript_add(whole)
	return record_send(.Handshake, whole)
}

message_size :: proc "contextless" (whole: []u8) {
	whole[1], whole[2], whole[3] = 0, u8((len(whole) - 4) >> 8), u8(len(whole) - 4)
}

// New keys begin with a record of their own. https://www.rfc-editor.org/rfc/rfc8446.html#section-5.1
message_is_last :: proc "contextless" () -> bool {
	return g_tls.message_used == g_tls.message_count || tls_fail(.Unexpected, NOT_ALLOWED)
}

alert_in :: proc "contextless" (data: []u8) {
	t := g_tls
	if len(data) == 2 && data[1] == u8(Alert.Close) {
		t.over = true
		return
	}
	t.problem = fmt.bprintf(t.alert[:], "The server ends TLS with alert %i", data[1] if len(data) == 2 else 0)
	if len(data) == 2 && data[1] == u8(Alert.Old_Version) {
		t.problem = "The server only knows an older TLS"
	}
}

// -- The handshake --

// https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.3
SIGNATURE_ALGORITHMS := [?]u8{4, 3, 5, 3, 8, 4, 8, 5, 8, 6, 4, 1, 5, 1, 6, 1} // the last three only in certificates

// Goes on with a connection that is secure already, whose `live` is there.
tls_again :: proc "contextless" (c: ^Connection, server: ^Server) {
	t := g_tls
	t.c, t.server, t.problem, t.over, t.offered = c, server^, "", false, false
	t.multiplexed, t.steady = false, false
	t.at, t.count, t.message_count, t.message_used = 0, 0, 0, 0
}

// Whether nothing is left that was read and not used, so that keep.odin can have it.
tls_is_quiet :: proc "contextless" () -> bool {
	t := g_tls
	return t.problem == "" && !t.over && t.at == t.count && t.message_used == t.message_count
}

// Moves the connection that this job has made secure to where the main loop looks after it, and nothing can wait.
tls_move :: proc "contextless" (into: ^Tls) {
	ours := g_tls
	g_tls = into
	defer g_tls = ours
	tls_again(ours.c, &ours.server)
	into.live, into.steady = ours.live, true
	intrinsics.mem_zero_volatile(&ours.live, size_of(Live))
}

// Makes a connection secure, with a ticket if there is one and it may be used. `now` is in seconds since 1970. The server
// can choose one of the `protocols`, if there are any, and `multiplexed` says if that is HTTP/2.
// https://www.rfc-editor.org/rfc/rfc8446.html#section-2
tls_open :: proc "contextless" (c: ^Connection, server: ^Server, now: i64, tickets: bool, protocols: string) -> string {
	t := g_tls
	tls_again(c, server)
	t.live = {}
	t.offered = tickets && ticket_take(server, &t.ticket)
	defer if t.offered {
		ticket_drop(&t.ticket)
	}
	transcript_begin()
	if !handshake(string(t.server.host[:t.server.count]), now, protocols) && t.problem == "" {
		t.problem = t.c.problem if t.c.problem != "" else "The server ends TLS"
	}
	return t.problem
}

random_bytes :: proc "contextless" () -> [32]u8 {
	return transmute([32]u8)[4]u64{random(), random(), random(), random()}
}

handshake :: proc "contextless" (name: string, unix: i64, protocols: string) -> bool {
	t := g_tls
	exchange_begin()
	// Only the best share goes out at once: a server without it says which other one it wants.
	hello := Hello{random = random_bytes(), session = random_bytes(), group = &groups[0], protocols = protocols}
	hello.ticket = t.offered
	hello_send(name, &hello) or_return
	share, retry := hello_in(&hello, false) or_return
	if retry {
		hello.ticket &&= t.ticket.suite.hash == t.suite.hash
		hello_send(name, &hello) or_return
		share, retry = hello_in(&hello, true) or_return
	}
	shared, count := exchange_end(hello.group, share) or_return

	zero: Secret
	early := hash.hkdf_extract(t.suite.hash, nil, whole(&t.ticket.secret if hello.resumed else &zero))
	stage := secret_next(&early, shared[:count])
	in_secret, out_secret := secret_derive(&stage, "s hs traffic"), secret_derive(&stage, "c hs traffic")
	message_is_last() or_return
	traffic_start(&t.in_, in_secret)
	stage = secret_next(&stage, whole(&zero))

	extensions_in(protocols) or_return
	requested := false
	if !hello.resumed { // or else only who had the ticket's secret could answer. RFC 8446, 2.2
		key: certificate.Public_Key
		key, requested = certificate_in(name, unix) or_return
		certificate_verify_in(key) or_return
	}

	// https://www.rfc-editor.org/rfc/rfc8446.html#section-4.4.4
	expected := finished_make(&in_secret)
	body := message_want(.Finished) or_return
	if string(body.data) != string(whole(&expected)) {
		return tls_fail(.Decrypt_Error, "The server's handshake was changed on the way")
	}
	message_is_last() or_return
	in_next, out_next := secret_derive(&stage, "s ap traffic"), secret_derive(&stage, "c ap traffic")

	record_send(.Change, {1}) or_return // https://www.rfc-editor.org/rfc/rfc8446.html#appendix-D.4
	traffic_start(&t.out, out_secret)
	if requested { // we have no certificate. https://www.rfc-editor.org/rfc/rfc8446.html#section-4.4.2
		message_send({u8(Message.Certificate), 0, 0, 0, 0, 0, 0, 0}) or_return
	}
	finished: [4 + hash.DIGEST_BYTES_MOST]u8
	finished[0] = u8(Message.Finished)
	proof := finished_make(&out_secret)
	message_send(finished[:4 + copy(finished[4:], whole(&proof))]) or_return
	t.resumption = secret_derive(&stage, "res master")
	t.proven = t.ticket.proven if hello.resumed else now()
	traffic_start(&t.in_, in_next)
	traffic_start(&t.out, out_next)
	g_tls_last = {hello.group, t.suite, hello.resumed}
	g_kept.tickets += 1 if hello.resumed else 0
	return true
}

finished_make :: proc "contextless" (secret: ^Secret) -> Secret {
	key: Secret
	label_expand(secret, "finished", nil, whole(&key))
	sum := transcript_sum()
	return hash.hmac(g_tls.suite.hash, whole(&key), whole(&sum))
}

// What one ClientHello says that the next one may have to say again
Hello :: struct {
	random:  [32]u8,
	session: [32]u8,
	group:   ^Group, // of the share
	cookie:  []u8, // what the server wants back, in the second one only
	ticket:  bool, // it has the one of the connection
	protocols: string, // what will be spoken, the best first, each behind its length
	resumed: bool, // and the server took it
}

// https://www.rfc-editor.org/rfc/rfc8446.html#section-4.1.2
hello_send :: proc "contextless" (name: string, hello: ^Hello) -> bool {
	bytes := &g_tls.hello
	at := 0
	add :: proc "contextless" (at: ^int, data: []u8) {
		at^ += copy(g_tls.hello[at^:], data)
	}
	add_number :: proc "contextless" (at: ^int, number: int) {
		add(at, {u8(number >> 8), u8(number)})
	}
	add(&at, {u8(Message.Client_Hello), 0, 0, 0, 3, 3})
	add(&at, hello.random[:])
	add(&at, {32})
	add(&at, hello.session[:])
	add_number(&at, len(suites) * 2)
	for &suite in suites {
		add_number(&at, int(suite.number))
	}
	add(&at, {1, 0}) // no compression
	start := at
	add(&at, {0, 0})
	add(&at, {0, 0}) // https://www.rfc-editor.org/rfc/rfc6066.html#section-3
	add_number(&at, len(name) + 5)
	add_number(&at, len(name) + 3)
	add(&at, {0})
	add_number(&at, len(name))
	add(&at, transmute([]u8)name)
	add(&at, {0, 43, 0, 3, 2, 3, 4}) // TLS 1.3 only
	add(&at, {0, 10, 0, 2 * len(groups) + 2, 0, 2 * len(groups)})
	for &group in groups {
		add_number(&at, int(group.number))
	}
	add(&at, {0, 13, 0, len(SIGNATURE_ALGORITHMS) + 2, 0, len(SIGNATURE_ALGORITHMS)})
	add(&at, SIGNATURE_ALGORITHMS[:])
	if hello.protocols != "" { // https://www.rfc-editor.org/rfc/rfc7301.html#section-3.1
		add(&at, {0, 16})
		add_number(&at, len(hello.protocols) + 2)
		add_number(&at, len(hello.protocols))
		add(&at, transmute([]u8)hello.protocols)
	}
	if len(hello.cookie) > 0 { // https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.2
		add(&at, {0, 44})
		add_number(&at, len(hello.cookie) + 2)
		add_number(&at, len(hello.cookie))
		add(&at, hello.cookie)
	}
	// https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.8
	parts: [2][]u8 // of the share
	x_public: [32]u8
	nist_public: [curve.ECDH_PUBLIC_BYTES_MOST]u8
	switch hello.group.kind {
	case .Hybrid: // https://www.rfc-editor.org/rfc/rfc10024.html#section-4.1
		x_public = curve.x25519_public(g_tls.exchange.secret)
		parts = {g_tls.exchange.kem_public[:], x_public[:]}
	case .X25519:
		x_public = curve.x25519_public(g_tls.exchange.secret)
		parts = {x_public[:], nil}
	case .Nist:
		parts[0] = nist_public[:curve.ecdh_public_bytes(hello.group.curve)]
		nist_begin(hello.group.curve, parts[0])
	}
	size := len(parts[0]) + len(parts[1])
	add(&at, {0, 51})
	add_number(&at, size + 6)
	add_number(&at, size + 4)
	add_number(&at, int(hello.group.number))
	add_number(&at, size)
	add(&at, parts[0])
	add(&at, parts[1])
	// With new keys all the same. No server gives tickets to whoever does not say this.
	// https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.9
	add(&at, {0, 45, 0, 2, 1, 1})
	if !hello.ticket {
		bytes[start], bytes[start + 1] = u8((at - start - 2) >> 8), u8(at - start - 2)
		return message_send(bytes[:at])
	}

	// It has to come last. https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.11
	t := &g_tls.ticket
	binder := hash.digest_bytes(t.suite.hash)
	add(&at, {0, 41})
	add_number(&at, 2 + 2 + t.count + 4 + 2 + 1 + binder)
	add_number(&at, 2 + t.count + 4)
	add_number(&at, t.count)
	add(&at, t.bytes[:t.count])
	age := u32((now() - t.came) / 1000) + t.add // https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.11.1
	add(&at, {u8(age >> 24), u8(age >> 16), u8(age >> 8), u8(age)})
	end := at + 3 + binder
	bytes[start], bytes[start + 1] = u8((end - start - 2) >> 8), u8(end - start - 2)
	message_size(bytes[:end])
	proof := binder_make(t, bytes[:at])
	add_number(&at, 1 + binder)
	add(&at, {u8(binder)})
	add(&at, proof[:binder])
	return message_send(bytes[:at])
}

// Shows that we have the secret of a ticket, in a ClientHello that is there up to this.
// https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.11.2
binder_make :: proc "contextless" (ticket: ^Ticket, hello: []u8) -> (proof: Secret) {
	t := g_tls
	messages, suite := t.transcript, t.suite
	defer t.transcript, t.suite = messages, suite
	t.suite = ticket.suite
	early := hash.hkdf_extract(t.suite.hash, nil, whole(&ticket.secret))
	transcript_begin()
	key := secret_derive(&early, "res binder")
	t.transcript = messages
	transcript_add(hello)
	return finished_make(&key)
}

/*
Reads the server's choice and returns its share, which stays until the next message.
https://www.rfc-editor.org/rfc/rfc8446.html#section-4.1.3
Or the server wants another ClientHello: then `hello` is changed to that, and `retry` is set.
https://www.rfc-editor.org/rfc/rfc8446.html#section-4.1.4
*/
hello_in :: proc "contextless" (hello: ^Hello, again: bool) -> (share: []u8, retry, ok: bool) {
	RETRY :: "\xCF\x21\xAD\x74\xE5\x9A\x61\x11\xBE\x1D\x8C\x02\x1E\x65\xB8\x91\xC2\xA2\x11\x16\x7A\xBB\x8C\x5E\x07\x9E\x09\xE2\xC8\xA8\x33\x9C"
	NOT_OFFERED :: "The server chose something that we did not offer"
	kind, message := message_read() or_return
	if kind != .Server_Hello {
		tls_fail(.Unexpected, OUT_OF_ORDER)
		return
	}
	body := Reader{data = message[4:]}
	version := take_number(&body, 2)
	retry = string(take(&body, 32)) == RETRY
	echo := take_sized(&body, 1)
	suite, compression := take_number(&body, 2), take_number(&body, 1)
	extensions := Reader{data = take_sized(&body, 2)}
	chosen, group := 0, 0
	cookie: []u8
	seen: bit_set[0 ..< 64]
	strange := false // something we did not ask about, unless the server is older than that
	others := false // it takes another ticket than the only one
	for len(extensions.data) > 0 && !extensions.failed {
		kind := take_number(&extensions, 2)
		value := Reader{data = take_sized(&extensions, 2)}
		switch {
		case kind == 43:
			chosen = take_number(&value, 2)
		case kind == 51:
			group = take_number(&value, 2)
			if !retry {
				share = take_sized(&value, 2)
			}
		case kind == 44 && retry:
			cookie = take_sized(&value, 2)
			extensions.failed |= len(cookie) == 0
		case kind == 41 && !retry && hello.ticket: // https://www.rfc-editor.org/rfc/rfc8446.html#section-4.2.11
			hello.resumed = true
			others |= take_number(&value, 2) != 0
		case:
			strange = true
			continue
		}
		if !read_whole(&value) || kind in seen {
			extensions.failed = true
		}
		seen += {kind}
	}
	switch {
	case !read_whole(&extensions) || !read_whole(&body):
		tls_fail(.Decode_Error, MALFORMED)
		return
	case chosen != 0x0304:
		tls_fail(.Old_Version, "The server only knows an older TLS")
		return
	case strange:
		tls_fail(.Unsupported, NOT_ALLOWED)
		return
	case retry && again:
		tls_fail(.Unexpected, "The server asks for a third try")
		return
	}
	first := g_tls.suite
	if version != 0x0303 || string(echo) != string(hello.session[:]) || compression != 0 || !suite_choose(suite) || again && g_tls.suite != first {
		tls_fail(.Illegal, NOT_OFFERED)
		return
	}
	if !retry {
		if group != int(hello.group.number) || others || hello.resumed && g_tls.suite.hash != g_tls.ticket.suite.hash {
			tls_fail(.Illegal, NOT_OFFERED)
			return
		}
		transcript_add(message)
		return share, false, true
	}

	// It has to want something else than what it got.
	if 51 in seen {
		wanted: ^Group
		for &one in groups {
			if int(one.number) == group && &one != hello.group {
				wanted = &one
			}
		}
		if wanted == nil {
			tls_fail(.Illegal, "The server wants a key exchange that we do not have")
			return
		}
		hello.group = wanted
	} else if cookie == nil {
		tls_fail(.Illegal, "The server asks for the same again")
		return
	}
	if len(cookie) > COOKIE_BYTES_MOST {
		tls_fail(.Illegal, "The server's cookie is too long")
		return
	}
	hello.cookie = cookie
	message_is_last() or_return
	// The first ClientHello only counts by its hash. https://www.rfc-editor.org/rfc/rfc8446.html#section-4.4.1
	sum := transcript_sum()
	transcript_begin()
	transcript_add({u8(Message.Message_Hash), 0, 0, u8(len(whole(&sum)))})
	transcript_add(whole(&sum))
	transcript_add(message)
	return nil, true, true
}

// Makes both keys. Each is used for one connection only.
exchange_begin :: proc "contextless" () {
	x := &g_tls.exchange
	x.secret = random_bytes()
	kem.key_make(random_bytes(), random_bytes(), &x.kem_public, &x.kem_private)
}

// The same for a curve of NIST. About one random number in 2^32 is none that can be used, and the next one is.
nist_begin :: proc "contextless" (which: curve.Curve, public: []u8) {
	number := g_tls.exchange.number[:curve.ecdh_secret_bytes(which)]
	for {
		words := transmute([size_of(g_tls.exchange.number)]u8)[6]u64{random(), random(), random(), random(), random(), random()}
		copy(number, words[:])
		secret.wipe(&words)
		if curve.ecdh_public(which, number, public) {
			return
		}
	}
}

// Gets the secret out of the server's share. https://www.rfc-editor.org/rfc/rfc8446.html#section-7.4.2
exchange_end :: proc "contextless" (group: ^Group, share: []u8) -> (shared: [64]u8, count: int, ok: bool) {
	x := &g_tls.exchange
	defer intrinsics.mem_zero_volatile(x, size_of(x^))
	share := share
	size := 32
	switch group.kind {
	case .Hybrid: size += size_of(kem.Ciphertext)
	case .X25519:
	case .Nist:   size = curve.ecdh_public_bytes(group.curve)
	}
	if len(share) != size {
		tls_fail(.Illegal, "The server's key has a wrong length")
		return
	}
	WORTHLESS :: "The server's key is worthless"
	if group.kind == .Nist {
		count = curve.ecdh_secret_bytes(group.curve)
		if !curve.ecdh_shared(group.curve, x.number[:count], share, shared[:count]) {
			tls_fail(.Illegal, WORTHLESS)
			return
		}
		return shared, count, true
	}
	if group.kind == .Hybrid { // https://www.rfc-editor.org/rfc/rfc10024.html#section-4.3
		secret, good := kem.decapsulate(&x.kem_private, share[:size_of(kem.Ciphertext)])
		if !good {
			tls_fail(.Internal, "Our own key is damaged")
			return
		}
		share = share[size_of(kem.Ciphertext):]
		count = copy(shared[:], secret[:])
	}
	peer: [32]u8
	copy(peer[:], share)
	secret, good := curve.x25519(x.secret, peer)
	if !good {
		tls_fail(.Illegal, WORTHLESS)
		return
	}
	count += copy(shared[count:], secret[:])
	return shared, count, true
}

suite_choose :: proc "contextless" (number: int) -> bool {
	for &suite in suites {
		if int(suite.number) == number {
			g_tls.suite = &suite
			return true
		}
	}
	return false
}

// https://www.rfc-editor.org/rfc/rfc7301.html#section-6
HTTP_1      :: "\x08http/1.1"
HTTP_2_OR_1 :: "\x02h2" + HTTP_1

// https://www.rfc-editor.org/rfc/rfc8446.html#section-4.3.1
extensions_in :: proc "contextless" (protocols: string) -> bool {
	body := message_want(.Encrypted_Extensions) or_return
	extensions := Reader{data = take_sized(&body, 2)}
	for len(extensions.data) > 0 && !extensions.failed {
		// Only responses to what we sent
		kind := take_number(&extensions, 2)
		value := Reader{data = take_sized(&extensions, 2)}
		switch kind {
		case 0, 10:
		case 16: // exactly one of ours. https://www.rfc-editor.org/rfc/rfc7301.html#section-3.2
			list := Reader{data = take_sized(&value, 2)}
			name := string(take_sized(&list, 1))
			if !read_whole(&list) || !read_whole(&value) {
				return tls_fail(.Decode_Error, MALFORMED)
			}
			offered := false
			for rest := protocols; rest != ""; rest = rest[1 + int(rest[0]):] {
				offered ||= rest[1:][:int(rest[0])] == name
			}
			if !offered {
				return tls_fail(.Illegal, "The server chose something that we did not offer")
			}
			g_tls.multiplexed = name == "h2"
		case:
			return tls_fail(.Unsupported, NOT_ALLOWED)
		}
	}
	if !read_whole(&extensions) || !read_whole(&body) {
		return tls_fail(.Decode_Error, MALFORMED)
	}
	return true
}

// Checks who the server is by its certificates, and returns the key of the first. `requested` if it wants
// to know who we are. https://www.rfc-editor.org/rfc/rfc8446.html#section-4.4.2
certificate_in :: proc "contextless" (name: string, now: i64) -> (key: certificate.Public_Key, requested, ok: bool) {
	// The key points into them, and the next message comes to the same place, so they are kept.
	kept := &g_tls.chain

	kind, body := message_next() or_return
	if kind == .Certificate_Request {
		requested = true
		kind, body = message_next() or_return
	}
	if kind != .Certificate {
		tls_fail(.Unexpected, OUT_OF_ORDER)
		return
	}
	size := copy(kept[:], body.data)
	body.data = kept[:size]
	extra := take_sized(&body, 1)
	list := Reader{data = take_sized(&body, 3)}
	chain: [certificate.CHAIN_MOST][]u8
	count := 0
	for len(list.data) > 0 && !list.failed {
		one := take_sized(&list, 3)
		take_sized(&list, 2)
		if count < len(chain) {
			chain[count] = one
			count += 1
		}
	}
	if !read_whole(&list) || !read_whole(&body) || len(extra) != 0 {
		tls_fail(.Decode_Error, MALFORMED)
		return
	}
	error: certificate.Error
	key, error = chain_complete(&chain, count, name, now, roots(), kept[size:], issuer_fetch)
	switch error {
	case .None:          ok = true
	case .Malformed:     tls_fail(.Bad_Certificate, "The server's certificate makes no sense")
	case .Expired:       tls_fail(.Expired, "The server's certificate has expired, or our clock is wrong")
	case .Wrong_Name:    tls_fail(.Bad_Certificate, "The server's certificate is for another name")
	case .Untrusted:     tls_fail(.Unknown_Authority, "Nobody we trust vouches for the server")
	case .Bad_Signature: tls_fail(.Bad_Certificate, "The server's certificate is forged")
	case .Unsupported:   tls_fail(.Bad_Certificate, "The server's certificate uses something that we do not know")
	}
	return
}

// Checks that the server has the key of its certificate. https://www.rfc-editor.org/rfc/rfc8446.html#section-4.4.3
certificate_verify_in :: proc "contextless" (key: certificate.Public_Key) -> bool {
	signed: [64 + 34 + hash.DIGEST_BYTES_MOST]u8
	for &b in signed[:64] {
		b = ' '
	}
	copy(signed[64:], "TLS 1.3, server CertificateVerify\x00")
	sum := transcript_sum()
	count := 98 + copy(signed[98:], whole(&sum))
	body := message_want(.Certificate_Verify) or_return
	algorithm := take_number(&body, 2)
	signature := take_sized(&body, 2)
	scheme: certificate.Scheme
	fits := false
	switch algorithm {
	case 0x0403: scheme, fits = {digest = .Sha256}, key.kind == .P256
	case 0x0503: scheme, fits = {digest = .Sha384}, key.kind == .P384
	case 0x0804: scheme, fits = {rsa = true, pss = true, digest = .Sha256}, key.kind == .Rsa
	case 0x0805: scheme, fits = {rsa = true, pss = true, digest = .Sha384}, key.kind == .Rsa
	case 0x0806: scheme, fits = {rsa = true, pss = true, digest = .Sha512}, key.kind == .Rsa
	}
	if !read_whole(&body) || !fits || !certificate.signature_verify(key, scheme, signed[:count], signature) {
		return tls_fail(.Decrypt_Error, "The server does not have the key of its certificate")
	}
	return true
}

// -- Data --

tls_write :: proc "contextless" (data: []u8) -> bool {
	for rest := data; len(rest) > 0; {
		n := min(len(rest), RECORD_BYTES_MOST)
		record_send(.Data, rest[:n]) or_return
		rest = rest[n:]
	}
	return true
}

// As tcp_read: 0 when there will be no more, and then g_tls.problem says why unless the server is done.
tls_read :: proc "contextless" (into: []u8) -> int {
	t := g_tls
	for t.at == t.count {
		if !tls_record_take() {
			return 0
		}
	}
	n := copy(into, t.record[t.at:t.count])
	t.at += n
	return n
}

// Whether a whole record is there, so that reading it does not have to wait. One that is too long is its reader's problem.
tls_has_record :: proc "contextless" (c: ^Connection) -> bool {
	if c.in_count < 5 {
		return false
	}
	high, low := c.in_bytes[(c.in_first + 3) % IN_BYTES], c.in_bytes[(c.in_first + 4) % IN_BYTES]
	length := u32(high) << 8 | u32(low)
	return length > SEALED_BYTES_MOST || c.in_count >= 5 + length
}

// Whether the server has said anything to us, without waiting for it. Its tickets, which come by themselves, do not count.
tls_has_data :: proc "contextless" () -> bool {
	t := g_tls
	for t.at == t.count && tls_has_record(t.c) && tls_record_take() {}
	return t.at < t.count || t.over || t.problem != ""
}

// Reads one record. Its data is in `record` then, if it is data. False when there will be no more.
tls_record_take :: proc "contextless" () -> bool {
	t := g_tls
	if t.over || t.problem != "" {
		return false
	}
	content, data := record_read() or_return
	#partial switch content {
	case .Data:
		if t.message_used != t.message_count { // nothing may come between the parts of a message. RFC 8446, 5.1
			tls_fail(.Unexpected, NOT_ALLOWED)
			break
		}
		t.at, t.count = 0, len(data)
	case .Alert:
		alert_in(data)
	case .Handshake:
		handle_post_handshake(data)
	case:
		tls_fail(.Unexpected, NOT_ALLOWED)
	}
	return true
}

// What a server may still say after the handshake. The end of it can come with a later record, for which nobody waits
// here. https://www.rfc-editor.org/rfc/rfc8446.html#section-4.6
handle_post_handshake :: proc "contextless" (data: []u8) {
	t := g_tls
	t.message_count = copy(t.message[:], t.message[t.message_used:t.message_count])
	t.message_used = 0
	if !message_add(data) {
		return
	}
	for kind, whole in message_take() {
		#partial switch kind {
		case .New_Ticket:
			if !ticket_in(whole[4:]) {
				tls_fail(.Decode_Error, NOT_ALLOWED)
				return
			}
		case .Key_Update: // https://www.rfc-editor.org/rfc/rfc8446.html#section-4.6.3
			if len(whole) != 5 || whole[4] > 1 || !message_is_last() {
				tls_fail(.Decode_Error, NOT_ALLOWED)
				return
			}
			traffic_update(&t.in_)
			if whole[4] == 1 {
				record_send(.Handshake, {u8(Message.Key_Update), 0, 0, 1, 0})
				traffic_update(&t.out)
			}
		case:
			tls_fail(.Unexpected, NOT_ALLOWED)
			return
		}
	}
}

// https://www.rfc-editor.org/rfc/rfc8446.html#section-6.1
tls_close :: proc "contextless" () {
	if g_tls.problem == "" {
		record_send(.Alert, {1, u8(Alert.Close)})
	}
}
