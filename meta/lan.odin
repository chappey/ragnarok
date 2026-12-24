package meta

import "core:crypto"
import "core:crypto/chacha20poly1305"
import "core:crypto/hkdf"
import "core:crypto/hmac"
import "core:crypto/x25519"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:time"

// Our end of the encrypted channel to a machine on the network, if both have the same key. What goes over it is
// described where the other end is, in userspace/programs/bridge/lan.odin. docs/services.md, 24.12

LAN_MAGIC   :: "ragnarok puppet1"
RECORD_MOST :: 16 * 1024

// A connection, and what encrypts it if it is not to this computer.
Wire :: struct {
	socket:   net.TCP_Socket,
	secret:   bool,
	from, to: Direction,
	rest:     []u8, // of the last record
}

Direction :: struct {
	key:   chacha20poly1305.Context,
	count: u64,
}

lan_open :: proc(host: string, port: int, key: []u8) -> (w: Wire) {
	address := net.parse_address(host)
	if address == nil {
		fail("--host takes an address, such as 192.168.1.20")
	}
	socket, dial_err := net.dial_tcp(address, port)
	if dial_err != nil {
		fail("nothing answers at %s, port %d: %v", host, port, dial_err)
	}
	w.socket = socket
	rpc_wait(w, 10 * time.Second)

	said: [len(LAN_MAGIC) + 64]u8
	scalar: [32]u8
	crypto.rand_bytes(scalar[:])
	copy(said[:], LAN_MAGIC)
	x25519.scalarmult_basepoint(said[len(LAN_MAGIC):][:32], scalar[:])
	wire_write(w, said[:len(LAN_MAGIC) + 32])
	wire_read(w, said[len(LAN_MAGIC) + 32:])
	secret: [64]u8
	x25519.scalarmult(secret[:32], scalar[:], said[len(LAN_MAGIC) + 32:])
	if mem.check_zero(secret[:32]) { // https://www.rfc-editor.org/rfc/rfc7748.html#section-6.1
		fail("the machine makes no sense")
	}
	copy(secret[32:], key)
	proof := lan_prove(key, "client", said[:])
	wire_write(w, proof[:])
	answer: [32]u8
	wire_read(w, answer[:], refused = true)
	expected := lan_prove(key, "server", said[:])
	if crypto.compare_constant_time(answer[:], expected[:]) != 1 {
		fail("that machine does not have our key, so it is not the right one")
	}
	bytes: [32]u8
	hkdf.extract_and_expand(.SHA256, said[:], secret[:], transmute([]u8)string("client"), bytes[:])
	chacha20poly1305.init(&w.to.key, bytes[:])
	hkdf.extract_and_expand(.SHA256, said[:], secret[:], transmute([]u8)string("server"), bytes[:])
	chacha20poly1305.init(&w.from.key, bytes[:])
	w.secret = true
	return
}

lan_prove :: proc(key: []u8, who: string, said: []u8) -> (proof: [32]u8) {
	hmac.sum(.SHA256, proof[:], transmute([]u8)fmt.tprintf("%s%s", who, string(said)), key)
	return
}

nonce_next :: proc(d: ^Direction) -> (nonce: [12]u8) {
	count := transmute([8]u8)u64le(d.count)
	copy(nonce[4:], count[:])
	d.count += 1
	return
}

wire_send :: proc(w: ^Wire, bytes: []u8) {
	if !w.secret {
		wire_write(w^, bytes)
		return
	}
	for rest := bytes; len(rest) > 0; {
		count := min(len(rest), RECORD_MOST)
		record := make([]u8, 4 + count + 16)
		put(record, 0, u32le(count))
		nonce := nonce_next(&w.to)
		chacha20poly1305.seal(&w.to.key, record[4:][:count], record[4 + count:], nonce[:], record[:4], rest[:count])
		wire_write(w^, record)
		rest = rest[count:]
	}
}

// What there is next, at least a byte. False if nothing came in time.
wire_receive :: proc(w: ^Wire, chunk: []u8) -> (count: int, in_time: bool) {
	if !w.secret {
		n, err := net.recv_tcp(w.socket, chunk)
		if err == .Timeout || err == .Would_Block { // the second is what Linux says
			return 0, false
		}
		if err != nil || n == 0 {
			fail("the machine is gone")
		}
		return n, true
	}
	if len(w.rest) == 0 {
		head: [4]u8
		wire_read(w^, head[:])
		length := int(transmute(u32le)head)
		if length == 0 || length > RECORD_MOST {
			fail("the machine makes no sense")
		}
		record := make([]u8, length + 16)
		wire_read(w^, record)
		w.rest = make([]u8, length)
		nonce := nonce_next(&w.from)
		if !chacha20poly1305.open(&w.from.key, w.rest, nonce[:], head[:], record[:length], record[length:]) {
			fail("somebody has changed what the machine said")
		}
	}
	count = copy(chunk, w.rest)
	w.rest = w.rest[count:]
	return count, true
}

wire_write :: proc(w: Wire, bytes: []u8) {
	if _, err := net.send_tcp(w.socket, bytes); err != nil {
		fail("the machine is gone: %v", err)
	}
}

// All of it, or it is over. `refused`: the machine closes the connection here if our key is wrong.
wire_read :: proc(w: Wire, into: []u8, refused := false) {
	for rest := into; len(rest) > 0; {
		n, err := net.recv_tcp(w.socket, rest)
		if err == .Timeout || err == .Would_Block {
			fail("the machine does not answer")
		}
		if err != nil || n == 0 {
			fail("the machine has another key" if refused else "the machine is gone")
		}
		rest = rest[n:]
	}
}