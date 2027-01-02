#+vet !unused-procedures
package dom

import "lib:crypto/cipher"
import "lib:crypto/curve"
import "lib:crypto/hash"
import "lib:crypto/secret"
import "lib:net/url"
import "lib:strings"
import "lib:web/js"

/*
`crypto.subtle`, with the ciphers and hashes of lib:crypto. Only pages that came safely have it. Everything is done at once, and the
promises that come back are already decided. Keys and how they are written are in subtle_key.odin.
https://w3c.github.io/webcrypto/

`wrapKey` and `unwrapKey` are in subtle_wrap.odin, and what RSA does in subtle_rsa.odin.

Left out: making keys of RSA, and P-521. Of https://wicg.github.io/webcrypto-modern-algos/
only AES-OCB, ChaCha20-Poly1305 and ML-KEM, alone or with a curve, are here. A key cannot be cloned, so none can be in a database or a message.
*/

@(private)
Algorithm :: enum i32 {
	None,
	Sha1, Sha256, Sha384, Sha512,
	Aes_Cbc, Aes_Ctr, Aes_Gcm, Aes_Kw, Aes_Ocb, Chacha20_Poly1305,
	Hmac, Pbkdf2, Hkdf, Ecdsa, Ecdh, Ed25519, X25519, Ed448, X448,
	Rsa_Oaep, Rsa_Pss, Rsa_Pkcs1,
	Ml_Kem_512, Ml_Kem_768, Ml_Kem_1024, Mlkem768_P256, Mlkem768_X25519, Mlkem1024_P384,
}

@(private, rodata)
ALGORITHM_NAMES := [Algorithm]string {
	.None = "", .Sha1 = "SHA-1", .Sha256 = "SHA-256", .Sha384 = "SHA-384", .Sha512 = "SHA-512",
	.Aes_Cbc = "AES-CBC", .Aes_Ctr = "AES-CTR", .Aes_Gcm = "AES-GCM", .Aes_Kw = "AES-KW",
	.Aes_Ocb = "AES-OCB", .Chacha20_Poly1305 = "ChaCha20-Poly1305",
	.Hmac = "HMAC", .Pbkdf2 = "PBKDF2", .Hkdf = "HKDF", .Ecdsa = "ECDSA", .Ecdh = "ECDH", .Ed25519 = "Ed25519", .X25519 = "X25519",
	.Ed448 = "Ed448", .X448 = "X448",
	.Rsa_Oaep = "RSA-OAEP", .Rsa_Pss = "RSA-PSS", .Rsa_Pkcs1 = "RSASSA-PKCS1-v1_5",
	.Ml_Kem_512 = "ML-KEM-512", .Ml_Kem_768 = "ML-KEM-768", .Ml_Kem_1024 = "ML-KEM-1024",
	.Mlkem768_P256 = "MLKEM768-P256", .Mlkem768_X25519 = "MLKEM768-X25519", .Mlkem1024_P384 = "MLKEM1024-P384",
}

// What an algorithm is asked for. Decrypting is Encrypt here, verifying Sign, and decapsulating Encapsulate, as they take the same.
// Wrap is only for what cannot encrypt anything else: who asks for it gets Encrypt from all others.
@(private)
Crypto_Op :: enum u8 {Digest, Generate, Import, Encrypt, Sign, Derive, Length, Encapsulate, Wrap}

@(private, rodata)
ALGORITHM_OPS := [Algorithm]bit_set[Crypto_Op] {
	.None = {}, .Sha1 = {.Digest}, .Sha256 = {.Digest}, .Sha384 = {.Digest}, .Sha512 = {.Digest},
	.Aes_Cbc = {.Generate, .Import, .Encrypt, .Length}, .Aes_Ctr = {.Generate, .Import, .Encrypt, .Length}, .Aes_Gcm = {.Generate, .Import, .Encrypt, .Length},
	.Aes_Kw = {.Generate, .Import, .Length, .Wrap}, .Aes_Ocb = {.Generate, .Import, .Encrypt, .Length}, .Chacha20_Poly1305 = {.Generate, .Import, .Encrypt, .Length},
	.Hmac = {.Generate, .Import, .Sign, .Length}, .Pbkdf2 = {.Import, .Derive, .Length}, .Hkdf = {.Import, .Derive, .Length},
	.Ecdsa = {.Generate, .Import, .Sign}, .Ecdh = {.Generate, .Import, .Derive},
	.Ed25519 = {.Generate, .Import, .Sign}, .X25519 = {.Generate, .Import, .Derive},
	.Ed448 = {.Generate, .Import, .Sign}, .X448 = {.Generate, .Import, .Derive},
	.Rsa_Oaep = {.Import, .Encrypt}, .Rsa_Pss = {.Import, .Sign}, .Rsa_Pkcs1 = {.Import, .Sign},
	.Ml_Kem_512 = {.Generate, .Import, .Encapsulate}, .Ml_Kem_768 = {.Generate, .Import, .Encapsulate}, .Ml_Kem_1024 = {.Generate, .Import, .Encapsulate},
	.Mlkem768_P256 = {.Generate, .Import, .Encapsulate}, .Mlkem768_X25519 = {.Generate, .Import, .Encapsulate}, .Mlkem1024_P384 = {.Generate, .Import, .Encapsulate},
}

// What a script has said about it. The values are kept until the native returns.
@(private)
Crypto_Params :: struct {
	algorithm, hash: Algorithm,
	curve:      curve.Curve,
	length:     int, // in bits, or -1. Of the salt of RSA-PSS in bytes
	iterations: int,
	first:      Value, // `iv`, `counter` or `salt`
	extra:      Value, // `additionalData`, `info`, `context` or `label`, or UNDEFINED
	public:     ^js.Host,
}

// https://w3c.github.io/webappsec-secure-contexts/#is-origin-trustworthy
@(private)
is_secure :: proc "contextless" (address: string) -> bool {
	address := address
	if strings.starts_fold(address, "blob:") {
		address = address[len("blob:"):]
	}
	p := url.split(address)
	switch p.scheme {
	case "https", "wss": return true
	case "http", "ws":
	case: return false
	}
	host := host_of(p.authority)
	if len(host) > 0 && host[0] == '[' {
		return host == "[::1]" || strings.starts_fold(host, "[::1]:")
	}
	for c, i in transmute([]u8)host {
		if c == ':' {
			host = host[:i]
			break
		}
	}
	// An address of four numbers has its usual form by now, so nothing else can begin with this and be a name
	return host == "localhost" || strings.ends_fold(host, ".localhost") || is_loopback(host)
}

@(private="file")
is_loopback :: proc "contextless" (host: string) -> bool {
	if !strings.starts_fold(host, "127.") {
		return false
	}
	for c in transmute([]u8)host {
		if c != '.' && (c < '0' || c > '9') {
			return false
		}
	}
	return true
}

@(private)
crypto_get_subtle :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return single(of(vm), .Subtle_Crypto, .Plain)
}

// -- What a script says --

// An algorithm is a name, or an object with one. https://w3c.github.io/webcrypto/#algorithm-normalization-normalize-an-algorithm
@(private)
algorithm_take :: proc "contextless" (vm: ^VM, v: Value) -> (algorithm: Algorithm, ok: bool) {
	name := v
	if js.is_object(v) {
		name = option_get(vm, v, "name") or_return
		if name == js.UNDEFINED {
			return .None, js.throw_type(vm, "The algorithm has no name")
		}
		js.keep(vm, name)
	}
	s := js.to_string(vm, name) or_return
	js.keep(vm, js.string_value(s))
	text := js.string_utf8(vm, s) or_return
	for known, which in ALGORITHM_NAMES {
		if which != .None && strings.equal_fold(text, known) {
			return which, true
		}
	}
	return .None, true
}

@(private="file")
unknown_algorithm :: proc "contextless" (d: ^Dom) -> bool {
	return throw_dom(d, .Not_Supported, "This algorithm is not known here, or cannot do that")
}

@(private)
params_take :: proc "contextless" (d: ^Dom, v: Value, op: Crypto_Op) -> (p: Crypto_Params, ok: bool) {
	vm := &d.vm
	p.length = -1
	p.algorithm = algorithm_take(vm, v) or_return
	op := op
	if op == .Wrap && op not_in ALGORITHM_OPS[p.algorithm] {
		op = .Encrypt
	}
	if op not_in ALGORITHM_OPS[p.algorithm] {
		return p, unknown_algorithm(d)
	}
	switch p.algorithm {
	case .None, .Sha1, .Sha256, .Sha384, .Sha512, .Ed25519, .Ml_Kem_512, .Ml_Kem_768, .Ml_Kem_1024,
	     .Mlkem768_P256, .Mlkem768_X25519, .Mlkem1024_P384:
	case .Aes_Cbc, .Aes_Ctr, .Aes_Gcm, .Aes_Kw, .Aes_Ocb:
		if op == .Generate || op == .Length {
			p.length = number_take(vm, v, "length", 0xFFFF) or_return
		} else if op == .Encrypt {
			p.first = bytes_take(vm, v, "counter" if p.algorithm == .Aes_Ctr else "iv") or_return
			#partial switch p.algorithm {
			case .Aes_Ctr:
				p.length = number_take(vm, v, "length", 0xFF) or_return
			case .Aes_Gcm, .Aes_Ocb:
				p.extra = bytes_take(vm, v, "additionalData", false) or_return
				p.length = number_take(vm, v, "tagLength", 0xFF, 128) or_return
			}
		}
	case .Chacha20_Poly1305:
		if op == .Encrypt {
			p.first = bytes_take(vm, v, "iv") or_return
			p.extra = bytes_take(vm, v, "additionalData", false) or_return
			p.length = number_take(vm, v, "tagLength", 0xFF, 128) or_return
		}
	case .Hmac:
		if op != .Sign {
			p.hash = hash_take(d, v) or_return
			p.length = number_take(vm, v, "length", int(max(u32)), -1) or_return
		}
	case .Pbkdf2, .Hkdf:
		if op == .Derive {
			p.hash = hash_take(d, v) or_return
			p.first = bytes_take(vm, v, "salt") or_return
			if p.algorithm == .Hkdf {
				p.extra = bytes_take(vm, v, "info") or_return
			} else {
				p.iterations = number_take(vm, v, "iterations", int(max(u32))) or_return
			}
		}
	case .Ecdsa, .Ecdh:
		#partial switch op {
		case .Generate, .Import:
			name := option_get(vm, v, "namedCurve") or_return
			if name == js.UNDEFINED {
				return p, js.throw_type(vm, "The algorithm has no namedCurve")
			}
			js.keep(vm, name)
			p.curve = curve_named(d, name) or_return
		case .Sign:
			p.hash = hash_take(d, v) or_return
		case .Derive:
			p.public = public_take(vm, v) or_return
		}
	case .Ed448: // https://wicg.github.io/webcrypto-secure-curves/#dfn-Ed448Params
		if op == .Sign {
			p.extra = bytes_take(vm, v, "context", false) or_return
		}
	case .X25519, .X448:
		if op == .Derive {
			p.public = public_take(vm, v) or_return
		}
	case .Rsa_Oaep, .Rsa_Pss, .Rsa_Pkcs1:
		if op == .Import {
			p.hash = hash_take(d, v) or_return
		} else if p.algorithm == .Rsa_Oaep {
			p.extra = bytes_take(vm, v, "label", false) or_return
		} else if p.algorithm == .Rsa_Pss {
			p.length = number_take(vm, v, "saltLength", int(max(u32))) or_return
		}
	}
	return p, true
}

// The key of the other side
@(private="file")
public_take :: proc "contextless" (vm: ^VM, v: Value) -> (key: ^js.Host, ok: bool) {
	other := option_get(vm, v, "public") or_return
	js.keep(vm, other)
	key, ok = host_in(other, .Crypto_Key)
	return key, ok || js.throw_type(vm, "`public` is not a CryptoKey")
}

@(private)
curve_named :: proc "contextless" (d: ^Dom, name: Value) -> (which: curve.Curve, ok: bool) {
	s := js.to_string(&d.vm, name) or_return
	js.keep(&d.vm, js.string_value(s))
	text := js.string_utf8(&d.vm, s) or_return
	for known, i in CURVE_NAMES {
		if text == known {
			return i, true
		}
	}
	return .P256, throw_dom(d, .Not_Supported, "This curve is not known here")
}

@(private="file")
hash_take :: proc "contextless" (d: ^Dom, v: Value) -> (which: Algorithm, ok: bool) {
	inner := option_get(&d.vm, v, "hash") or_return
	if inner == js.UNDEFINED {
		return .None, js.throw_type(&d.vm, "The algorithm has no hash")
	}
	js.keep(&d.vm, inner)
	which = algorithm_take(&d.vm, inner) or_return
	return which, .Digest in ALGORITHM_OPS[which] || unknown_algorithm(d)
}

// A whole number up to `most`, as [EnforceRange] wants it. Without `usual` it has to be there. https://webidl.spec.whatwg.org/#EnforceRange
@(private="file")
number_take :: proc "contextless" (vm: ^VM, v: Value, name: string, most: int, usual := min(int)) -> (number: int, ok: bool) {
	given := option_get(vm, v, name) or_return
	if given == js.UNDEFINED {
		return usual, usual != min(int) || js.throw_type(vm, "The algorithm has no %s", name)
	}
	js.keep(vm, given)
	return number_check(vm, given, name, most)
}

@(private="file")
number_check :: proc "contextless" (vm: ^VM, v: Value, name: string, most: int) -> (number: int, ok: bool) {
	f := js.to_number(vm, v) or_return
	if !(f > -1 && f < f64(most) + 1) {
		return 0, js.throw_type(vm, "The %s is out of range", name)
	}
	return int(f), true
}

@(private="file")
bytes_take :: proc "contextless" (vm: ^VM, v: Value, name: string, is_needed := true) -> (given: Value, ok: bool) {
	given = option_get(vm, v, name) or_return
	if given == js.UNDEFINED && !is_needed {
		return given, true
	}
	js.keep(vm, given)
	_, is_bytes := js.vm_bytes(given)
	return given, is_bytes || js.throw_type(vm, "The %s of the algorithm is not an ArrayBuffer or a view of one", name)
}

@(private)
data_check :: proc "contextless" (vm: ^VM, v: Value) -> bool {
	_, is_bytes := js.vm_bytes(v)
	return is_bytes || js.throw_type(vm, "The data is not an ArrayBuffer or a view of one")
}

// A new buffer, which is noted. The bytes may not be read before nothing else can run a script.
@(private)
room_new :: proc "contextless" (d: ^Dom, count: int) -> (v: Value, room: []u8, ok: bool) {
	js.burn(&d.vm, count >> 6) or_return
	b := js.vm_new_buffer(&d.vm, count) or_return
	v = js.keep(&d.vm, js.object_value(b))
	return v, b.bytes[:b.length], true
}

@(private)
buffer_from :: proc "contextless" (d: ^Dom, bytes: []u8) -> (v: Value, ok: bool) {
	room: []u8
	v, room = room_new(d, len(bytes)) or_return
	copy(room, bytes)
	return v, true
}

// -- Hashes --

@(private)
hash_kind :: proc "contextless" (which: Algorithm) -> (kind: hash.Kind, is_there: bool) {
	#partial switch which {
	case .Sha256: return .Sha256, true
	case .Sha384: return .Sha384, true
	case .Sha512: return .Sha512, true
	}
	return
}

@(private)
digest_make :: proc "contextless" (which: Algorithm, data: []u8, into: ^[hash.DIGEST_BYTES_MOST]u8) -> []u8 {
	kind, is_there := hash_kind(which)
	if !is_there {
		h: hash.Sha1
		hash.sha1_begin(&h)
		hash.sha1_add(&h, data)
		digest := hash.sha1_end(&h)
		return into[:copy(into[:], digest[:])]
	}
	into^ = hash.digest_of(kind, data)
	return into[:hash.digest_bytes(kind)]
}

@(private="file")
mac_make :: proc "contextless" (which: Algorithm, key, data: []u8, into: ^[hash.DIGEST_BYTES_MOST]u8) -> []u8 {
	kind, is_there := hash_kind(which)
	if !is_there {
		mac := hash.hmac_sha1(key, data)
		return into[:copy(into[:], mac[:])]
	}
	into^ = hash.hmac(kind, key, data)
	return into[:hash.digest_bytes(kind)]
}

@(private)
subtle_digest :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, digest(vm, args))

	digest :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 2) or_return
		data_check(vm, args[1]) or_return
		p := params_take(d, args[0], .Digest) or_return
		data := bytes_of(args[1])
		js.burn(vm, len(data) >> 3) or_return
		into: [hash.DIGEST_BYTES_MOST]u8
		return buffer_from(d, digest_make(p.algorithm, data, &into))
	}
}

// -- Ciphers --

@(private)
subtle_encrypt :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, cipher_run(vm, args, .Encrypt))
}

@(private)
subtle_decrypt :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, cipher_run(vm, args, .Decrypt))
}

@(private="file")
cipher_run :: proc "contextless" (vm: ^VM, args: []Value, use: Key_Use) -> (result: Value, ok: bool) {
	d := of(vm)
	need(vm, args, 3) or_return
	key := key_given(vm, args[1]) or_return
	data_check(vm, args[2]) or_return
	p := params_take(d, args[0], .Encrypt) or_return
	key_check(d, key, p.algorithm, use) or_return
	return cipher_make(d, p, key, args[2], use)
}

@(private)
aes_kind :: proc "contextless" (raw: []u8) -> cipher.Kind {
	return .Aes_128_Gcm if len(raw) == 16 else .Aes_192_Gcm if len(raw) == 24 else .Aes_256_Gcm
}

// `use` is Encrypt or Decrypt, and whether the key has it was checked before.
@(private)
cipher_make :: proc "contextless" (d: ^Dom, p: Crypto_Params, key: ^js.Host, given: Value, use: Key_Use) -> (result: Value, ok: bool) {
	js.burn(&d.vm, len(bytes_of(given)) >> 3) or_return
	if p.algorithm == .Rsa_Oaep {
		if use == .Encrypt {
			return oaep_seal(d, key, p.extra, given)
		}
		return oaep_open(d, key, p.extra, given)
	}
	k: cipher.Key
	defer secret.wipe(&k)
	raw := bytes_of(slot(key, K_BYTES)^)
	kind := aes_kind(raw)
	if p.algorithm == .Chacha20_Poly1305 {
		kind = .Chacha20_Poly1305
	}
	cipher.key_set(&k, kind, raw)

	// No script runs from here on, so the bytes stay as they are.
	data, first, room := bytes_of(given), bytes_of(p.first), []u8{}
	#partial switch p.algorithm {
	case .Aes_Cbc: // https://w3c.github.io/webcrypto/#aes-cbc-operations
		if len(first) != 16 {
			return js.UNDEFINED, throw_dom(d, .Operation, "The iv does not have 16 bytes")
		}
		whole := len(data) / 16 * 16
		if use == .Encrypt { // RFC 5652, 6.3: as many bytes as are missing, each with that number
			result, room = room_new(d, whole + 16) or_return
			copy(room, data)
			for &b in room[len(data):] {
				b = u8(whole + 16 - len(data))
			}
			before: [16]u8
			copy(before[:], first)
			cipher.cbc_seal(&k, &before, room)
			return result, true
		}
		if whole != len(data) || whole == 0 {
			return js.UNDEFINED, decrypt_refuse(d)
		}
		c: cipher.Cbc
		defer secret.wipe(&c)
		last: [16]u8
		cipher.cbc_begin(&c, raw, data[whole - 32:][:16] if whole > 16 else first)
		cipher.cbc_open(&c, data[whole - 16:], last[:])
		count := int(last[15])
		if count < 1 || count > 16 {
			return js.UNDEFINED, decrypt_refuse(d)
		}
		for b in last[16 - count:] {
			if int(b) != count {
				return js.UNDEFINED, decrypt_refuse(d)
			}
		}
		result, room = room_new(d, whole - count) or_return
		cipher.cbc_begin(&c, raw, first)
		cipher.cbc_open(&c, data[:whole - 16], room)
		copy(room[whole - 16:], last[:16 - count])
		return result, true
	case .Aes_Ctr: // https://w3c.github.io/webcrypto/#aes-ctr-operations
		if len(first) != 16 || p.length < 1 || p.length > 128 {
			return js.UNDEFINED, throw_dom(d, .Operation, "The counter does not have 16 bytes, or its length is not from 1 to 128")
		}
		if p.length < 40 && (len(data) + 15) / 16 > 1 << uint(p.length) {
			return js.UNDEFINED, throw_dom(d, .Operation, "The counter would come to a number for the second time")
		}
		result, room = room_new(d, len(data)) or_return
		copy(room, data)
		counter: [16]u8
		copy(counter[:], first)
		cipher.ctr_xor(&k, counter, uint(p.length), room)
		return result, true
	case .Aes_Ocb: // https://wicg.github.io/webcrypto-modern-algos/#aes-ocb-operations
		if p.length != 64 && p.length != 96 && p.length != 128 {
			return js.UNDEFINED, throw_dom(d, .Operation, "The tag cannot have this length")
		}
		if len(first) == 0 || len(first) > cipher.OCB_NONCE_BYTES_MOST {
			return js.UNDEFINED, throw_dom(d, .Operation, "The iv does not have 1 to 15 bytes")
		}
		extra, tag_bytes := bytes_of(p.extra), p.length / 8
		if use == .Encrypt {
			result, room = room_new(d, len(data) + tag_bytes) or_return
			copy(room, data)
			tag := cipher.ocb_seal(&k, first, tag_bytes, extra, room[:len(data)])
			copy(room[len(data):], tag[:tag_bytes])
			return result, true
		}
		if len(data) < tag_bytes {
			return js.UNDEFINED, decrypt_refuse(d)
		}
		count := len(data) - tag_bytes
		result, room = room_new(d, count) or_return
		copy(room, data)
		return result, cipher.ocb_open(&k, first, extra, room, data[count:]) || decrypt_refuse(d)
	case .Aes_Gcm, .Chacha20_Poly1305: // https://w3c.github.io/webcrypto/#aes-gcm-operations, https://wicg.github.io/webcrypto-modern-algos/#chacha20-poly1305-operations
		is_gcm := p.algorithm == .Aes_Gcm
		switch p.length {
		case 128:
		case 32, 64, 96, 104, 112, 120:
			if !is_gcm {
				return js.UNDEFINED, throw_dom(d, .Operation, "The tag cannot have this length")
			}
		case: return js.UNDEFINED, throw_dom(d, .Operation, "The tag cannot have this length")
		}
		if is_gcm {
			if len(first) == 0 {
				return js.UNDEFINED, throw_dom(d, .Operation, "The iv is empty")
			}
			extra, tag_bytes := bytes_of(p.extra), p.length / 8
			if use == .Encrypt {
				result, room = room_new(d, len(data) + tag_bytes) or_return
				copy(room, data)
				tag := cipher.gcm_seal_sized(&k, first, extra, room[:len(data)])
				copy(room[len(data):], tag[:tag_bytes])
				return result, true
			}
			if len(data) < tag_bytes {
				return js.UNDEFINED, decrypt_refuse(d)
			}
			count := len(data) - tag_bytes
			result, room = room_new(d, count) or_return
			copy(room, data)
			return result, cipher.gcm_open_sized(&k, first, extra, room, data[count:]) || decrypt_refuse(d)
		}
		if len(first) != 12 {
			return js.UNDEFINED, throw_dom(d, .Operation, "The iv does not have 12 bytes")
		}
		nonce: [12]u8
		copy(nonce[:], first)
		extra := bytes_of(p.extra)
		tag: [16]u8
		if use == .Encrypt {
			result, room = room_new(d, len(data) + 16) or_return
			copy(room, data)
			tag = cipher.seal(&k, nonce, extra, room[:len(data)])
			copy(room[len(data):], tag[:])
			return result, true
		}
		if len(data) < 16 {
			return js.UNDEFINED, decrypt_refuse(d)
		}
		count := len(data) - 16
		copy(tag[:], data[count:])
		result, room = room_new(d, count) or_return
		copy(room, data)
		return result, cipher.open(&k, nonce, extra, room, tag) || decrypt_refuse(d)
	}
	return js.UNDEFINED, unknown_algorithm(d)
}

@(private)
decrypt_refuse :: proc "contextless" (d: ^Dom) -> bool {
	return throw_dom(d, .Operation, "This is not what the key has encrypted")
}

// -- Signatures --

@(private)
subtle_sign :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, sign(vm, args))

	sign :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 3) or_return
		key := key_given(vm, args[1]) or_return
		data_check(vm, args[2]) or_return
		p := params_take(d, args[0], .Sign) or_return
		key_check(d, key, p.algorithm, .Sign) or_return
		data := bytes_of(args[2])
		js.burn(vm, len(data) >> 3) or_return
		into: [hash.DIGEST_BYTES_MOST]u8
		raw := bytes_of(slot(key, K_BYTES)^)
		if p.algorithm == .Hmac {
			return buffer_from(d, mac_make(key_hash(key), raw, data, &into))
		}
		if p.algorithm == .Ed25519 { // https://w3c.github.io/webcrypto/#ed25519-operations
			js.burn(vm, CURVE_COST) or_return
			made := curve.ed25519_sign((^[OKP_BYTES]u8)(raw_data(raw))^, data)
			return buffer_from(d, made[:])
		}
		if p.algorithm == .Ed448 { // https://wicg.github.io/webcrypto-secure-curves/#ed448-operations
			label := label_of(d, p) or_return
			js.burn(vm, CURVE_COST) or_return
			made := curve.ed448_sign((^[ED448_BYTES]u8)(raw_data(raw))^, label, data)
			return buffer_from(d, made[:])
		}
		if p.algorithm == .Rsa_Pss || p.algorithm == .Rsa_Pkcs1 {
			return rsa_sign(d, p, key, data)
		}
		kind, is_there := hash_kind(p.hash)
		if !is_there {
			return js.UNDEFINED, unknown_algorithm(d)
		}
		js.burn(vm, CURVE_COST) or_return
		signature: [2 * curve.ECDH_SECRET_BYTES_MOST]u8
		made := signature[:2 * len(raw)]
		if !curve.ecdsa_sign(key_curve(key), raw, kind, digest_make(p.hash, data, &into), made) {
			return js.UNDEFINED, throw_dom(d, .Operation, "The key cannot sign")
		}
		return buffer_from(d, made)
	}
}

@(private)
subtle_verify :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, verify(vm, args))

	verify :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 4) or_return
		key := key_given(vm, args[1]) or_return
		data_check(vm, args[2]) or_return
		data_check(vm, args[3]) or_return
		p := params_take(d, args[0], .Sign) or_return
		key_check(d, key, p.algorithm, .Verify) or_return
		signature, data := bytes_of(args[2]), bytes_of(args[3])
		js.burn(vm, len(data) >> 3) or_return
		into: [hash.DIGEST_BYTES_MOST]u8
		raw := bytes_of(slot(key, K_BYTES)^)
		if p.algorithm == .Hmac {
			mac := mac_make(key_hash(key), raw, data, &into)
			if len(mac) != len(signature) {
				return js.FALSE, true
			}
			differs: u8
			for b, i in mac {
				differs |= b ~ signature[i]
			}
			return js.bool_value(differs == 0), true
		}
		if p.algorithm == .Ed25519 {
			js.burn(vm, CURVE_COST) or_return
			if len(signature) != 2 * OKP_BYTES {
				return js.FALSE, true
			}
			is_good := curve.ed25519_verify((^[OKP_BYTES]u8)(raw_data(raw))^, (^[2 * OKP_BYTES]u8)(raw_data(signature))^, data)
			return js.bool_value(is_good), true
		}
		if p.algorithm == .Ed448 {
			label := label_of(d, p) or_return
			js.burn(vm, CURVE_COST) or_return
			if len(signature) != 2 * ED448_BYTES {
				return js.FALSE, true
			}
			is_good := curve.ed448_verify((^[ED448_BYTES]u8)(raw_data(raw))^, (^[2 * ED448_BYTES]u8)(raw_data(signature))^, label, data)
			return js.bool_value(is_good), true
		}
		if p.algorithm == .Rsa_Pss || p.algorithm == .Rsa_Pkcs1 {
			is_good := rsa_verify(d, p, key, signature, data) or_return
			return js.bool_value(is_good), true
		}
		kind, is_there := hash_kind(p.hash)
		if !is_there {
			return js.UNDEFINED, unknown_algorithm(d)
		}
		js.burn(vm, CURVE_COST) or_return
		size := hash.digest_bytes(kind)
		digest_make(p.hash, data, &into)
		half := curve.ecdh_secret_bytes(key_curve(key))
		if len(signature) != 2 * half {
			return js.FALSE, true
		}
		return js.bool_value(curve.ecdsa_verify(key_curve(key), raw, into[:size], signature[:half], signature[half:])), true
	}
}

// The context of Ed448, which is part of what is signed
@(private="file")
label_of :: proc "contextless" (d: ^Dom, p: Crypto_Params) -> (label: []u8, ok: bool) {
	label = bytes_of(p.extra)
	return label, len(label) <= curve.ED448_CONTEXT_BYTES_MOST || throw_dom(d, .Operation, "The context has more than 255 bytes")
}

// -- Keys out of others --

@(private)
subtle_derive_bits :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, bits(vm, args))

	bits :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 2) or_return
		key := key_given(vm, args[1]) or_return
		length := -1
		if v := js.arg(args, 2); !js.is_nullish(v) {
			length = number_check(vm, v, "length", int(max(u32))) or_return
		}
		p := params_take(d, args[0], .Derive) or_return
		key_check(d, key, p.algorithm, .Derive_Bits) or_return
		return derive(d, p, key, length)
	}
}

@(private)
subtle_derive_key :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, derived(vm, args))

	derived :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 5) or_return
		key := key_given(vm, args[1]) or_return
		uses := uses_take(vm, args[4]) or_return
		p := params_take(d, args[0], .Derive) or_return
		into := params_take(d, args[2], .Length) or_return
		key_check(d, key, p.algorithm, .Derive_Key) or_return
		length := into.length
		#partial switch into.algorithm {
		case .Aes_Cbc, .Aes_Ctr, .Aes_Gcm, .Aes_Kw, .Aes_Ocb:
			aes_length_check(d, length) or_return
		case .Chacha20_Poly1305:
			length = CHACHA_BITS
		case .Hmac:
			if length < 0 {
				length = block_bits(into.hash)
			}
		}
		bytes := derive(d, p, key, length) or_return
		if into.algorithm == .Hmac {
			into.length = -1
		}
		return key_import_raw(d, into, bytes_of(bytes), js.to_boolean(args[3]), uses)
	}
}

// `length` in bits, or below 0 for all that there are
@(private="file")
derive :: proc "contextless" (d: ^Dom, p: Crypto_Params, key: ^js.Host, length: int) -> (result: Value, ok: bool) {
	vm := &d.vm
	raw, room := bytes_of(slot(key, K_BYTES)^), []u8{}
	if p.algorithm == .Ecdh || p.algorithm == .X25519 || p.algorithm == .X448 { // https://w3c.github.io/webcrypto/#ecdh-operations, and #x25519-operations
		if key_type(p.public) != .Public || key_algorithm(p.public) != p.algorithm || key_curve(p.public) != key_curve(key) || key_type(key) != .Private {
			return js.UNDEFINED, throw_dom(d, .Invalid_Access, "These two keys do not belong to each other")
		}
		if length > 8 * len(raw) {
			return js.UNDEFINED, throw_dom(d, .Operation, "There are not so many bits")
		}
		js.burn(vm, CURVE_COST) or_return
		shared: [NUMBER_BYTES_MOST]u8
		defer secret.wipe(&shared)
		other, agrees := bytes_of(slot(p.public, K_BYTES)^), false
		#partial switch p.algorithm {
		case .X25519:
			(^[OKP_BYTES]u8)(&shared)^, agrees = curve.x25519((^[OKP_BYTES]u8)(raw_data(raw))^, (^[OKP_BYTES]u8)(raw_data(other))^)
		case .X448:
			(^[X448_BYTES]u8)(&shared)^, agrees = curve.x448((^[X448_BYTES]u8)(raw_data(raw))^, (^[X448_BYTES]u8)(raw_data(other))^)
		case:
			agrees = curve.ecdh_shared(key_curve(key), raw, other, shared[:len(raw)])
		}
		if !agrees {
			return js.UNDEFINED, throw_dom(d, .Operation, "These two keys give no secret")
		}
		count := (length + 7) / 8 if length >= 0 else len(raw)
		if length > 0 && length % 8 != 0 {
			shared[count - 1] &= 0xFF << uint(8 - length % 8)
		}
		return buffer_from(d, shared[:count])
	}
	if length < 0 || length % 8 != 0 {
		return js.UNDEFINED, throw_dom(d, .Operation, "The length has to be a multiple of 8")
	}
	if p.algorithm == .Pbkdf2 && p.iterations == 0 {
		return js.UNDEFINED, throw_dom(d, .Operation, "There have to be iterations")
	}
	kind, is_there := hash_kind(p.hash)
	result, room = room_new(d, length / 8) or_return
	salt := bytes_of(p.first)
	if p.algorithm == .Hkdf { // https://w3c.github.io/webcrypto/#hkdf-operations
		into: [hash.DIGEST_BYTES_MOST]u8
		defer secret.wipe(&into)
		// [spec:rfc-5869#2.2]: the first step is one HMAC
		middle, info := mac_make(p.hash, salt, raw, &into), bytes_of(p.extra)
		is_made := hash.hkdf_expand(kind, middle, info, room) if is_there else hash.hkdf_expand_sha1(middle, info, room)
		return result, is_made || throw_dom(d, .Operation, "The hash cannot give so many bits")
	}
	// https://w3c.github.io/webcrypto/#pbkdf2-operations
	go_on :: proc "contextless" (user_ptr: rawptr) -> bool {
		return js.burn((^VM)(user_ptr), hash.PBKDF2_PART * ROUND_COST) // if false, it has set the error of the script
	}
	if !is_there {
		return result, hash.pbkdf2_sha1(raw, salt, p.iterations, room, go_on, vm)
	}
	return result, hash.pbkdf2(kind, raw, salt, p.iterations, room, go_on, vm)
}
