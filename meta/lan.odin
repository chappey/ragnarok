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
	broken:   string, // why nothing more goes over it, or ""
	machine:  ^Machine, // with one, a limit goes by what it does. patience.odin
	mesh:     ^Mesh, // instead of all of that: it goes through a mesh
	from, to: Direction,
	record:   []u8, // room for one that comes. Its memory is of the start, so whoever asks can free what came since
	rest:     []u8, // of the last record, in there
}

Direction :: struct {
	key:   chacha20poly1305.Context,
	count: u64,
}

// The connection is broken if it is not there, or the other end does not have our key.
lan_open :: proc(host: string, port: int, key: []u8) -> (w: Wire) {
	address := net.parse_address(host)
	if address == nil {
		fail("--host takes an address, such as 192.168.1.20")
	}
	socket, dial_err := net.dial_tcp(address, port)
	if dial_err != nil {
		w.broken = fmt.tprintf("nothing answers at %s, port %d: %v", host, port, dial_err)
		return
	}
	w.socket = socket
	rpc_wait(w, 10 * time.Second)

	said: [len(LAN_MAGIC) + 64]u8
	scalar: [32]u8
	defer crypto.zero_explicit(&scalar, size_of(scalar))
	crypto.rand_bytes(scalar[:])
	copy(said[:], LAN_MAGIC)
	x25519.scalarmult_basepoint(said[len(LAN_MAGIC):][:32], scalar[:])
	wire_write(&w, said[:len(LAN_MAGIC) + 32])
	if !wire_read(&w, said[len(LAN_MAGIC) + 32:]) {
		return
	}
	secret: [64]u8
	defer crypto.zero_explicit(&secret, size_of(secret))
	x25519.scalarmult(secret[:32], scalar[:], said[len(LAN_MAGIC) + 32:])
	if mem.check_zero(secret[:32]) { // https://www.rfc-editor.org/rfc/rfc7748.html#section-6.1
		w.broken = "the machine makes no sense"
		return
	}
	copy(secret[32:], key)
	proof := lan_prove(key, "client", said[:])
	wire_write(&w, proof[:])
	answer: [32]u8
	if !wire_read(&w, answer[:], refused = true) {
		return
	}
	expected := lan_prove(key, "server", said[:])
	if crypto.compare_constant_time(answer[:], expected[:]) != 1 {
		w.broken = "that machine does not have our key, so it is not the right one"
		return
	}
	bytes: [32]u8
	defer crypto.zero_explicit(&bytes, size_of(bytes))
	hkdf.extract_and_expand(.SHA256, said[:], secret[:], transmute([]u8)string("client"), bytes[:])
	chacha20poly1305.init(&w.to.key, bytes[:])
	hkdf.extract_and_expand(.SHA256, said[:], secret[:], transmute([]u8)string("server"), bytes[:])
	chacha20poly1305.init(&w.from.key, bytes[:])
	w.record = make([]u8, RECORD_MOST + 16)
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
	if w.mesh != nil {
		mesh_wire_send(w.mesh, bytes)
		return
	}
	if !w.secret {
		wire_write(w, bytes)
		return
	}
	for rest := bytes; len(rest) > 0; {
		count := min(len(rest), RECORD_MOST)
		record := make([]u8, 4 + count + 16)
		put(record, 0, u32le(count))
		nonce := nonce_next(&w.to)
		chacha20poly1305.seal(&w.to.key, record[4:][:count], record[4 + count:], nonce[:], record[:4], rest[:count])
		wire_write(w, record)
		rest = rest[count:]
	}
}

wire_close :: proc(w: ^Wire) {
	if w.mesh != nil {
		mesh_close(w.mesh)
	} else if w.socket != 0 {
		net.close(w.socket)
	}
	w^ = {broken = w.broken}
}

// What there is next, at least a byte. False if nothing came in time, or nothing will.
wire_receive :: proc(w: ^Wire, chunk: []u8) -> (count: int, in_time: bool) {
	if w.mesh != nil {
		if count, in_time = mesh_wire_receive(w.mesh, chunk); !in_time {
			w.broken = w.mesh.broken
		}
		return
	}
	if !w.secret {
		n, err := net.recv_tcp(w.socket, chunk)
		if err == .Timeout || err == .Would_Block { // the second is what Linux says
			return 0, false
		}
		if err != nil || n == 0 {
			w.broken = "the machine is gone"
			return 0, false
		}
		return n, true
	}
	if len(w.rest) == 0 {
		head: [4]u8
		wire_read(w, head[:]) or_return
		length := int(transmute(u32le)head)
		if length == 0 || length > RECORD_MOST {
			w.broken = "the machine makes no sense"
			return
		}
		record := w.record[:length + 16]
		wire_read(w, record) or_return
		nonce := nonce_next(&w.from)
		if !chacha20poly1305.open(&w.from.key, record[:length], nonce[:], head[:], record[:length], record[length:]) {
			w.broken = "somebody has changed what the machine said"
			return 0, false
		}
		w.rest = record[:length]
	}
	count = copy(chunk, w.rest)
	w.rest = w.rest[count:]
	return count, true
}

wire_write :: proc(w: ^Wire, bytes: []u8) {
	if _, err := net.send_tcp(w.socket, bytes); err != nil {
		w.broken = fmt.tprintf("the machine is gone: %v", err)
	}
}

// All of it, or it is over. `refused`: the machine closes the connection here if our key is wrong.
wire_read :: proc(w: ^Wire, into: []u8, refused := false) -> (ok: bool) {
	for rest := into; len(rest) > 0; {
		n, err := net.recv_tcp(w.socket, rest)
		if err == .Timeout || err == .Would_Block {
			w.broken = "the machine does not answer"
			return false
		}
		if err != nil || n == 0 {
			w.broken = "the machine has another key" if refused else "the machine is gone"
			return false
		}
		rest = rest[n:]
	}
	return true
}