#+vet !unused-procedures
/*
The mesh: machines that know each other by their keys, and reach each other through one that all can reach. Nothing here
does input or output, so a hub is the same code on this system and on others. Services 76

  link.odin   two machines prove who they are, and what they say is encrypted
  node.odin   streams over such links, and passing them on from one to another
  config.odin what mesh.ini says
*/
// [doc:services/76#76]
package mesh

import "../../crypto/cipher"
import "../../crypto/curve"
import "../../crypto/hash"
import "../../crypto/kem"
import "../../crypto/secret"

/*
How a link begins. The one that opens it has to know the key of the other. What is between them is ours, out of

  X25519                 https://www.rfc-editor.org/rfc/rfc7748.html#section-6.1
  ML-KEM-768             FIPS 203, 7. Both together as in https://www.rfc-editor.org/rfc/rfc10024.html#section-4.3
  Ed25519                https://www.rfc-editor.org/rfc/rfc8032.html#section-5.1
  HKDF-SHA256            https://www.rfc-editor.org/rfc/rfc5869.html#section-2
  ChaCha20-Poly1305      https://www.rfc-editor.org/rfc/rfc8439.html#section-2.8

  opener    MAGIC, an ML-KEM key, an X25519 key, and HMAC(key of the accepter, all of that)
  accepter  an ML-KEM ciphertext, an X25519 key, and, encrypted: its key and its signature
  opener    encrypted: its key and its signature

A signature is of a word for the side, and the hash of all that was said before it and the key of who signs. So nobody
can pass it on as their own, or use it in another link. An accepter says nothing to who does not know its key, and the
key of the opener is only seen by the one it was meant for.

Then records go both ways: the length of the text in 4 bytes, the lowest first, the text encrypted, and the tag, which
also covers the length. The nonce counts the records under a key, and after RECORDS_A_KEY each side makes the next key
out of the last and forgets that. Left out: choosing between versions or ciphers, and hiding how long records are.
*/
// [spec:rfc-7748#6.1] [spec:fips-203#7] [spec:rfc-10024#4.3] [spec:rfc-8032#5.1] [spec:rfc-5869#2] [spec:rfc-8439#2.8]

MAGIC         :: "ragnarok mesh 1\n"
RECORD_MOST   :: 16 * 1024 // our choice: of text
RECORD_EXTRA  :: 4 + TAG_BYTES
RECORDS_A_KEY :: 4096 // our choice: at most 64 MiB, or a day of a link that is idle
TAG_BYTES     :: 16
KEY_BYTES     :: 32
STACK_BYTES   :: 16 * 1024 // what a wipe after each step of the beginning reaches: more than the curves take

HELLO_BYTES :: len(MAGIC) + kem.PUBLIC_KEY_BYTES + KEY_BYTES + 32
PROOF_BYTES :: KEY_BYTES + 64 + TAG_BYTES
REPLY_BYTES :: kem.CIPHERTEXT_BYTES + KEY_BYTES + PROOF_BYTES

Public_Key :: [KEY_BYTES]u8

Identity :: struct {
	seed:   [KEY_BYTES]u8, // the secret
	public: Public_Key,
}

Random :: #type proc "contextless" (into: []u8)

Direction :: struct {
	secret: [32]u8,
	key:    cipher.Key,
	count:  u64, // of the records under it
}

Link_State :: enum u8 {
	None,
	Awaits_Hello,
	Awaits_Reply,
	Awaits_Proof,
	Open,
}

Link_Event :: enum u8 {
	None, // it needs more
	Open, // both know who the other is. Whether that one may come in is for the caller to say
	Record, // there is one in link_text, until the next call
	Failed,
}

Link :: struct {
	state:     Link_State,
	opens:     bool, // we do
	peer:      Public_Key, // who the opener expects, and who the accepter has found
	private:   kem.Private_Key, // these three only until it is open
	scalar:    [32]u8,
	master:    [32]u8,
	said:      hash.Sha256, // of all bytes so far
	from, to:  Direction,
	into:      [4 + RECORD_MOST + TAG_BYTES]u8,
	have, want: int,
	answer:    [max(HELLO_BYTES, REPLY_BYTES)]u8, // what has to be sent now
	answer_count: int,
}

identity_make :: proc "contextless" (seed: [KEY_BYTES]u8) -> Identity {
	return {seed, curve.ed25519_public(seed)}
}

// Begins a link to the machine with that key. `answer` is what to send.
link_open :: proc "contextless" (l: ^Link, peer: Public_Key, random: Random) {
	link_forget(l)
	l.opens, l.peer, l.state, l.want = true, peer, .Awaits_Reply, REPLY_BYTES
	seeds: [2][32]u8
	defer secret.wipe(&seeds)
	random(seeds[0][:])
	random(seeds[1][:])
	random(l.scalar[:])

	at := copy(l.answer[:], MAGIC)
	kem.key_make(seeds[0], seeds[1], (^kem.Public_Key)(&l.answer[at]), &l.private)
	at += kem.PUBLIC_KEY_BYTES
	share := curve.x25519_public(l.scalar)
	at += copy(l.answer[at:], share[:])
	stamp := hash.hmac(.Sha256, l.peer[:], l.answer[:at])
	at += copy(l.answer[at:], stamp[:32])
	l.answer_count = at
	hash.sha256_begin(&l.said)
	hash.sha256_add(&l.said, l.answer[:at])
}

// Waits for somebody to begin one.
link_accept :: proc "contextless" (l: ^Link) {
	link_forget(l)
	l.state, l.want = .Awaits_Hello, HELLO_BYTES
}

link_forget :: proc "contextless" (l: ^Link) {
	secret.wipe(l)
}

// Takes some of what has come, up to the next event. When `answer_count` is not 0 after it, that has to be sent first.
link_feed :: proc "contextless" (l: ^Link, own: ^Identity, random: Random, bytes: []u8) -> (used: int, event: Link_Event) {
	l.answer_count = 0
	if l.have == l.want { // the last event is over
		l.have = 0
		if l.state == .Open {
			l.want = 4
		}
	}
	for {
		n := copy(l.into[l.have:l.want], bytes[used:])
		used += n
		l.have += n
		if l.have < l.want {
			return used, .None
		}
		if l.state != .Open {
			event = greeting_step(l, own, random)
			secret.stack_wipe(STACK_BYTES)
			return
		}
		size := int((^u32le)(&l.into)^)
		if l.want == 4 {
			if size == 0 || size > RECORD_MOST {
				return used, .Failed
			}
			l.want = 4 + size + TAG_BYTES
			continue
		}
		tag := (^[TAG_BYTES]u8)(&l.into[4 + size])^
		good := cipher.open(&l.from.key, nonce(&l.from), l.into[:4], l.into[4:][:size], tag)
		direction_step(&l.from)
		return used, .Record if good else .Failed
	}
}

@(private)
greeting_step :: #force_no_inline proc "contextless" (l: ^Link, own: ^Identity, random: Random) -> Link_Event {
	#partial switch l.state {
	case .Awaits_Hello:
		if hello_take(l, own, random) {
			l.state, l.have, l.want = .Awaits_Proof, 0, PROOF_BYTES
			return .None
		}
	case .Awaits_Reply:
		if reply_take(l, own) {
			return .Open
		}
	case .Awaits_Proof:
		if proof_take(l, l.into[:PROOF_BYTES], "opener") {
			keys_make(l)
			return .Open
		}
	}
	return .Failed
}
link_text :: proc "contextless" (l: ^Link) -> []u8 {
	return l.into[4:l.want - TAG_BYTES]
}

// Makes a record of the text that lies at `record[4:]`, with room for the tag behind it.
link_seal :: proc "contextless" (l: ^Link, record: []u8) {
	size := len(record) - RECORD_EXTRA
	head := transmute([4]u8)u32le(size)
	copy(record, head[:])
	tag := cipher.seal(&l.to.key, nonce(&l.to), head[:], record[4:][:size])
	copy(record[4 + size:], tag[:])
	direction_step(&l.to)
}

// -- The steps of the beginning --

@(private)
hello_take :: proc "contextless" (l: ^Link, own: ^Identity, random: Random) -> bool {
	hello := l.into[:HELLO_BYTES]
	stamp := hash.hmac(.Sha256, own.public[:], hello[:HELLO_BYTES - 32])
	if string(hello[:len(MAGIC)]) != MAGIC || !secret.equal((^[32]u8)(&stamp)^, (^[32]u8)(&hello[HELLO_BYTES - 32])^) {
		return false
	}
	hash.sha256_begin(&l.said)
	hash.sha256_add(&l.said, hello)

	at := len(MAGIC)
	seed: [32]u8
	defer secret.wipe(&seed)
	random(seed[:])
	random(l.scalar[:])
	shared: [2][32]u8
	defer secret.wipe(&shared)
	shared[0] = kem.encapsulate(hello[at:][:kem.PUBLIC_KEY_BYTES], seed, (^kem.Ciphertext)(&l.answer)) or_return
	at += kem.PUBLIC_KEY_BYTES
	shared[1] = curve.x25519(l.scalar, (^[32]u8)(&hello[at])^) or_return
	share := curve.x25519_public(l.scalar)
	copy(l.answer[kem.CIPHERTEXT_BYTES:], share[:])
	hash.sha256_add(&l.said, l.answer[:kem.CIPHERTEXT_BYTES + KEY_BYTES])
	master_make(l, &shared)
	proof_put(l, own, l.answer[kem.CIPHERTEXT_BYTES + KEY_BYTES:][:PROOF_BYTES], "accepter")
	l.answer_count = REPLY_BYTES
	return true
}

@(private)
reply_take :: proc "contextless" (l: ^Link, own: ^Identity) -> bool {
	reply := l.into[:REPLY_BYTES]
	shared: [2][32]u8
	defer secret.wipe(&shared)
	shared[0] = kem.decapsulate(&l.private, reply[:kem.CIPHERTEXT_BYTES]) or_return
	shared[1] = curve.x25519(l.scalar, (^[32]u8)(&reply[kem.CIPHERTEXT_BYTES])^) or_return
	hash.sha256_add(&l.said, reply[:kem.CIPHERTEXT_BYTES + KEY_BYTES])
	master_make(l, &shared)
	proof_take(l, reply[kem.CIPHERTEXT_BYTES + KEY_BYTES:], "accepter") or_return
	proof_put(l, own, l.answer[:PROOF_BYTES], "opener")
	l.answer_count = PROOF_BYTES
	keys_make(l)
	return true
}

// [spec:rfc-5869#2.2], with all that was said as the salt. The secret of ML-KEM is
// the first of the two: [spec:rfc-10024#4.3]
@(private)
master_make :: proc "contextless" (l: ^Link, shared: ^[2][32]u8) {
	salt := said_with(l, nil)
	master := hash.hkdf_extract(.Sha256, salt[:], (^[64]u8)(shared)[:])
	copy(l.master[:], master[:32])
	secret.wipe(&master)
	secret.wipe(&l.scalar)
	secret.wipe(&l.private)
}

@(private)
said_with :: proc "contextless" (l: ^Link, more: []u8) -> [32]u8 {
	said := l.said
	hash.sha256_add(&said, more)
	return hash.sha256_end(&said)
}

// Each side has a key for its proof, which is used once.
@(private)
proof_key :: proc "contextless" (l: ^Link, who: string, key: ^cipher.Key) {
	bytes: [32]u8
	defer secret.wipe(&bytes)
	hash.hkdf_expand(.Sha256, l.master[:], transmute([]u8)who, bytes[:])
	cipher.key_set(key, .Chacha20_Poly1305, bytes[:])
}

@(private)
proof_put :: proc "contextless" (l: ^Link, own: ^Identity, into: []u8, who: string) {
	said := said_with(l, own.public[:])
	signature := curve.ed25519_sign(own.seed, transmute([]u8)string(MAGIC), transmute([]u8)who, said[:])
	copy(into, own.public[:])
	copy(into[KEY_BYTES:], signature[:])
	key: cipher.Key
	defer secret.wipe(&key)
	proof_key(l, who, &key)
	tag := cipher.seal(&key, {}, nil, into[:PROOF_BYTES - TAG_BYTES])
	copy(into[PROOF_BYTES - TAG_BYTES:], tag[:])
	hash.sha256_add(&l.said, into)
}

@(private)
proof_take :: proc "contextless" (l: ^Link, proof: []u8, who: string) -> bool {
	before := l.said
	hash.sha256_add(&l.said, proof) // as it was sent
	key: cipher.Key
	defer secret.wipe(&key)
	proof_key(l, who, &key)
	cipher.open(&key, {}, nil, proof[:PROOF_BYTES - TAG_BYTES], (^[TAG_BYTES]u8)(&proof[PROOF_BYTES - TAG_BYTES])^) or_return
	public := (^Public_Key)(raw_data(proof))^
	if l.opens && public != l.peer {
		return false
	}
	hash.sha256_add(&before, public[:])
	said := hash.sha256_end(&before)
	curve.ed25519_verify(public, (^[64]u8)(&proof[KEY_BYTES])^, transmute([]u8)string(MAGIC), transmute([]u8)who, said[:]) or_return
	l.peer = public
	return true
}

@(private)
keys_make :: proc "contextless" (l: ^Link) {
	said := said_with(l, nil)
	for side in 0 ..< 2 {
		d := &l.to if (side == 0) == l.opens else &l.from
		info: [16 + 32]u8
		count := copy(info[:], "from opener" if side == 0 else "from accepter")
		count += copy(info[count:], said[:])
		hash.hkdf_expand(.Sha256, l.master[:], info[:count], d.secret[:])
		direction_key(d)
	}
	secret.wipe(&l.master)
	l.state = .Open
}

@(private)
direction_key :: proc "contextless" (d: ^Direction) {
	bytes: [32]u8
	defer secret.wipe(&bytes)
	hash.hkdf_expand(.Sha256, d.secret[:], transmute([]u8)string("key"), bytes[:])
	cipher.key_set(&d.key, .Chacha20_Poly1305, bytes[:])
	d.count = 0
}

// Another key when it is time. Who learns this one can read nothing from before.
@(private)
direction_step :: proc "contextless" (d: ^Direction) {
	d.count += 1
	if d.count == RECORDS_A_KEY {
		next: [32]u8
		defer secret.wipe(&next)
		hash.hkdf_expand(.Sha256, d.secret[:], transmute([]u8)string("next"), next[:])
		d.secret = next
		direction_key(d)
	}
}

// [spec:rfc-8439#2.8]: 96 bits that never come again with this key
@(private)
nonce :: proc "contextless" (d: ^Direction) -> (nonce: [12]u8) {
	count := transmute([8]u8)u64le(d.count)
	copy(nonce[4:], count[:])
	return
}