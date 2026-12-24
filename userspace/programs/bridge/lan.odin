package bridge

import "base:intrinsics"
import "lib:crypto/cipher"
import "lib:crypto/curve"
import "lib:crypto/hash"
import "lib:crypto/secret"
import "lib:ipc"

/*
The same lines of JSON over TCP, for whoever has the key that this machine has. Both sides prove that they do before
anything else is read, and all that follows is encrypted. With what is between ours:

  X25519                 https://www.rfc-editor.org/rfc/rfc7748.html#section-6.1
  HMAC-SHA256            https://www.rfc-editor.org/rfc/rfc2104.html#section-2
  HKDF-SHA256            https://www.rfc-editor.org/rfc/rfc5869.html#section-2
  ChaCha20-Poly1305      https://www.rfc-editor.org/rfc/rfc8439.html#section-2.8

  them  "ragnarok puppet1", and a new public key
  us    a new public key
  them  HMAC(key, "client" and all of the above)
  us    HMAC(key, "server" and all of the above)

Then records go both ways: the length of the text in 4 bytes, the lowest first, the text encrypted, and the tag, which
also covers the length. The nonce counts the records of each direction, and each has a key of its own from HKDF, out of
what X25519 gives and the shared key. Somebody who learns that key later can read nothing that was said before.
Left out: other versions or ciphers to choose from, new keys within a connection, and hiding how long records are.
Services 24.12, Security 3.24
*/

LAN_PORT     :: 47110 // our choice
MAGIC        :: "ragnarok puppet1"
RECORD_MOST  :: 16 * 1024 // our choice: of text
TAG_BYTES    :: 16
GREETING_US  :: u64(2_000_000) // our choice: for both to prove who they are. Nobody else is served meanwhile, and they are on the same link
SILENCE_US   :: u64(60_000_000) // our choice: until somebody who asks nothing has to go
RECORD_US    :: u64(20_000_000) // our choice: for the rest of a record, and for room to send
LISTEN_US    :: u64(5_000_000) // our choice: until it is asked again, in case the network service has started again

STACK_BYTES  :: 16 * 1024 // what the wipe after a greeting reaches: more than X25519 and HKDF take

Direction :: struct {
	key:   cipher.Key,
	count: u64, // of its records
}

g_lan: ipc.Net // the connection to the network service that can listen; channel nil: this is not such a bridge
g_listening: bool
g_session: bool // somebody is there who has the key
g_from_them, g_to_them: Direction
g_stash: [ipc.NET_DATA_BYTES]u8 // came from them, still encrypted
g_stash_at, g_stash_count: int
g_record: [RECORD_MOST + TAG_BYTES]u8 // the one that is being read
g_record_at, g_record_count: int
g_sending: [4 + RECORD_MOST + TAG_BYTES]u8
g_sending_count: int // of text in it

// The next byte of somebody who has the key, whoever that is by then. `fresh`: it is the first of a new one, so what
// was read of a line belongs to nobody.
lan_byte :: proc "contextless" () -> (c: u8, fresh: bool) {
	for {
		if !g_session {
			lan_accept()
			fresh = true
		}
		if g_record_at < g_record_count {
			g_record_at += 1
			return g_record[g_record_at - 1], fresh
		}
		if !record_read() {
			lan_close()
		}
	}
}

// Waits for somebody who has the key.
lan_accept :: proc "contextless" () {
	key: [32]u8
	defer secret.wipe(&key)
	for {
		if !key_read(&key) { // it is read each time, so without it nobody gets in
			g_listening = false
			wait(ipc.now_us() + LISTEN_US)
			continue
		}
		if !g_listening {
			g_lan.channel.port = LAN_PORT
			g_listening = lan_ask(.Tcp_Listen) == .End
		}
		news := intrinsics.atomic_load(&g_lan.channel.news)
		answer := lan_ask(.Tcp_Accept) if g_listening else .Failed
		if answer == .End {
			g_stash_at, g_stash_count = 0, 0
			greeted := greet(&key)
			secret.stack_wipe(STACK_BYTES)
			if greeted {
				g_session = true
				g_record_at, g_record_count, g_sending_count = 0, 0, 0
				return
			}
			lan_ask(.Tcp_Close)
			continue
		}
		g_listening = answer == .Body
		for end := ipc.now_us() + LISTEN_US; intrinsics.atomic_load(&g_lan.channel.news) == news && ipc.now_us() < end; {
			wait(end)
		}
	}
}

lan_close :: proc "contextless" () {
	g_session, g_lost = false, true
	secret.wipe(&g_from_them)
	secret.wipe(&g_to_them)
	secret.wipe(&g_record)
	secret.wipe(&g_sending)
	lan_ask(.Tcp_Close)
	down_release()
}

key_read :: proc "contextless" (key: ^[32]u8) -> bool {
	files := volume_first()
	if files == nil || ipc.fs_call(files, .Open, ipc.PUPPET_KEY_FILE) != .None || files.channel.size != size_of(key^) {
		return false
	}
	data, error := ipc.fs_read(files, 0, size_of(key^))
	return error == .None && copy(key[:], data) == size_of(key^)
}

greet :: #force_no_inline proc "contextless" (key: ^[32]u8) -> bool {
	end := ipc.now_us() + GREETING_US
	said: [len(MAGIC) + 64]u8 // what both have seen
	bytes_read(said[:len(MAGIC) + 32], end) or_return
	if string(said[:len(MAGIC)]) != MAGIC {
		return false
	}
	theirs, scalar: [32]u8
	defer secret.wipe(&scalar)
	copy(theirs[:], said[len(MAGIC):])
	for &part in (^[4]u64)(&scalar) {
		part = random()
	}
	ours := curve.x25519_public(scalar)
	copy(said[len(MAGIC) + 32:], ours[:])
	mixing: [64]u8
	defer secret.wipe(&mixing)
	(^[32]u8)(&mixing)^ = curve.x25519(scalar, theirs) or_return
	bytes_send(ours[:]) or_return

	proof: [32]u8
	bytes_read(proof[:], end) or_return
	if !secret.equal(proof, prove(key, "client", said[:])) {
		return false
	}
	copy(mixing[32:], key[:])
	mixed := hash.hkdf_extract(.Sha256, said[:], mixing[:])
	defer secret.wipe(&mixed)
	for d, i in ([2]^Direction{&g_from_them, &g_to_them}) {
		bytes: [32]u8
		defer secret.wipe(&bytes)
		hash.hkdf_expand(.Sha256, mixed[:32], transmute([]u8)string("client" if i == 0 else "server"), bytes[:]) or_return
		d.count = 0
		cipher.key_set(&d.key, .Chacha20_Poly1305, bytes[:]) or_return
	}
	answer := prove(key, "server", said[:])
	return bytes_send(answer[:])
}

prove :: proc "contextless" (key: ^[32]u8, who: string, said: []u8) -> (proof: [32]u8) {
	text: [16 + len(MAGIC) + 64]u8
	count := copy(text[:], who)
	count += copy(text[count:], said)
	digest := hash.hmac(.Sha256, key[:], text[:count])
	copy(proof[:], digest[:32])
	return
}

// https://www.rfc-editor.org/rfc/rfc8439.html#section-2.8: 96 bits that never come again with this key
nonce_next :: proc "contextless" (d: ^Direction) -> (nonce: [12]u8) {
	count := transmute([8]u8)u64le(d.count)
	copy(nonce[4:], count[:])
	d.count += 1
	return
}

record_read :: proc "contextless" () -> bool {
	head: [4]u8
	bytes_read(head[:], ipc.now_us() + SILENCE_US) or_return
	count := int(transmute(u32le)head)
	if count == 0 || count > RECORD_MOST {
		return false
	}
	bytes_read(g_record[:count + TAG_BYTES], ipc.now_us() + RECORD_US) or_return
	tag: [TAG_BYTES]u8
	copy(tag[:], g_record[count:][:TAG_BYTES])
	cipher.open(&g_from_them.key, nonce_next(&g_from_them), head[:], g_record[:count], tag) or_return
	g_record_at, g_record_count = 0, count
	return true
}

lan_put :: proc "contextless" (bytes: []u8) {
	for done := 0; done < len(bytes) && !g_lost; {
		n := copy(g_sending[4 + g_sending_count:][:RECORD_MOST - g_sending_count], bytes[done:])
		done += n
		g_sending_count += n
		if g_sending_count == RECORD_MOST {
			lan_flush()
		}
	}
}

lan_flush :: proc "contextless" () {
	count := g_sending_count
	if count == 0 || !g_session {
		return
	}
	g_sending_count = 0
	head := transmute([4]u8)u32le(count)
	copy(g_sending[:], head[:])
	tag := cipher.seal(&g_to_them.key, nonce_next(&g_to_them), head[:], g_sending[4:][:count])
	copy(g_sending[4 + count:], tag[:])
	if !bytes_send(g_sending[:4 + count + TAG_BYTES]) {
		lan_close()
	}
}

// -- Bytes of the connection --

lan_ask :: proc "contextless" (op: ipc.Net_Op) -> ipc.Response {
	ipc.net_ask(&g_lan, op)
	ipc.net_wait(&g_lan)
	return g_lan.channel.response
}

bytes_read :: proc "contextless" (into: []u8, deadline_us: u64) -> bool {
	for done := 0; done < len(into); {
		if g_stash_at < g_stash_count {
			n := copy(into[done:], g_stash[g_stash_at:g_stash_count])
			g_stash_at += n
			done += n
			continue
		}
		news := intrinsics.atomic_load(&g_lan.channel.news)
		if lan_ask(.Tcp_Recv) != .Body {
			return false
		}
		g_stash_at, g_stash_count = 0, copy(g_stash[:], ipc.net_data(&g_lan))
		for g_stash_count == 0 && intrinsics.atomic_load(&g_lan.channel.news) == news {
			if ipc.now_us() >= deadline_us {
				return false
			}
			wait(deadline_us)
		}
	}
	return true
}

bytes_send :: proc "contextless" (bytes: []u8) -> bool {
	end := ipc.now_us() + RECORD_US
	for done := 0; done < len(bytes); {
		c := g_lan.channel
		news := intrinsics.atomic_load(&c.news)
		c.data_count = u32(copy(c.data[:], bytes[done:]))
		wanted := int(c.data_count)
		if lan_ask(.Tcp_Send) != .End {
			return false
		}
		taken := min(int(c.taken), wanted)
		done += taken
		for taken < wanted && intrinsics.atomic_load(&c.news) == news {
			if ipc.now_us() >= end {
				return false
			}
			wait(end)
		}
	}
	return true
}

// The generator of the processor. AMD64 APM vol. 3, RDRAND
random :: proc "contextless" () -> u64 {
	for {
		if value, ok := rdrand(); ok != 0 {
			return value
		}
	}
}

@(default_calling_convention="none")
foreign {
	@(link_name="llvm.x86.rdrand.64")
	rdrand_64 :: proc() -> (u64, u32) ---
}

@(enable_target_feature="rdrnd")
rdrand :: proc "contextless" () -> (u64, u32) {
	return rdrand_64()
}