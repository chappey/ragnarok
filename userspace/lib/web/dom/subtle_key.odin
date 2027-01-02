#+vet !unused-procedures
package dom

import "base:intrinsics"
import "lib:crypto/certificate"
import "lib:crypto/curve"
import "lib:crypto/hybrid"
import "lib:crypto/kem"
import "lib:crypto/secret"
import "lib:web/js"

/*
The keys of `crypto.subtle`: made, read and written. A script never gets at the bytes of one unless it may export it, but they are in
the memory of the VM like everything else of the page. https://w3c.github.io/webcrypto/#cryptokey-interface
*/

// The slots of a CryptoKey. The last two are UNDEFINED until a script asks for them.
@(private)
K_ALGORITHM, K_HASH, K_CURVE, K_TYPE, K_EXPORTS, K_USES, K_BYTES, K_POINT, K_ABOUT, K_USAGES :: 0, 1, 2, 3, 4, 5, 6, 7, 8, 9
// K_BYTES is the secret, or of a public key the point; K_POINT is the point of a private key, or UNDEFINED. Of RSA, K_BYTES is the
// RSAPublicKey or RSAPrivateKey in DER. Of ML-KEM the secret is the seed that the private key is made from.

@(private)
Key_Type :: enum i32 {Secret, Private, Public}

@(private, rodata)
KEY_TYPES := [Key_Type]string{.Secret = "secret", .Private = "private", .Public = "public"}

// https://wicg.github.io/webcrypto-modern-algos/
@(private)
Key_Use :: enum i32 {
	Encrypt, Decrypt, Sign, Verify, Derive_Key, Derive_Bits, Wrap, Unwrap,
	Encapsulate_Key, Encapsulate_Bits, Decapsulate_Key, Decapsulate_Bits,
}

@(private)
Key_Uses :: bit_set[Key_Use; i32]

@(private, rodata)
KEY_USES := [Key_Use]string {
	.Encrypt = "encrypt", .Decrypt = "decrypt", .Sign = "sign", .Verify = "verify", .Derive_Key = "deriveKey", .Derive_Bits = "deriveBits",
	.Wrap = "wrapKey", .Unwrap = "unwrapKey", .Encapsulate_Key = "encapsulateKey", .Encapsulate_Bits = "encapsulateBits",
	.Decapsulate_Key = "decapsulateKey", .Decapsulate_Bits = "decapsulateBits",
}

@(private, rodata)
CURVE_NAMES := [curve.Curve]string{.P256 = "P-256", .P384 = "P-384"}

// How much `burn` is told, our guess of how many instructions it is worth: one operation on a curve, and one iteration of PBKDF2
@(private)
CURVE_COST :: 20_000
@(private)
ROUND_COST :: 16

// Of a secret key and of a public one of Ed25519 and X25519, which JSON calls octet key pairs. https://www.rfc-editor.org/rfc/rfc8037.html#section-2
@(private)
OKP_BYTES :: 32
// And of Ed448 and X448
@(private)
ED448_BYTES :: 57
@(private)
X448_BYTES :: 56

// Enough for the secret key of any curve, and for a seed of ML-KEM
@(private)
NUMBER_BYTES_MOST :: max(curve.ECDH_SECRET_BYTES_MOST, ED448_BYTES, KEM_SEED_BYTES)
@(private)
PUBLIC_BYTES_MOST :: max(curve.ECDH_PUBLIC_BYTES_MOST, ED448_BYTES, hybrid.PUBLIC_KEY_BYTES_MOST)

@(private)
CHACHA_BITS :: 256

@(private="file")
HMAC_BYTES_MOST :: 1024 // our choice: no hash uses a longer key as it is

@(private)
key_algorithm :: #force_inline proc "contextless" (key: ^js.Host) -> Algorithm {
	return Algorithm(js.as_int(slot(key, K_ALGORITHM)^))
}

@(private)
key_hash :: #force_inline proc "contextless" (key: ^js.Host) -> Algorithm {
	return Algorithm(js.as_int(slot(key, K_HASH)^))
}

@(private)
key_curve :: #force_inline proc "contextless" (key: ^js.Host) -> curve.Curve {
	return curve.Curve(js.as_int(slot(key, K_CURVE)^))
}

@(private)
key_type :: #force_inline proc "contextless" (key: ^js.Host) -> Key_Type {
	return Key_Type(js.as_int(slot(key, K_TYPE)^))
}

@(private="file")
key_uses :: #force_inline proc "contextless" (key: ^js.Host) -> Key_Uses {
	return transmute(Key_Uses)js.as_int(slot(key, K_USES)^)
}

@(private)
key_given :: proc "contextless" (vm: ^VM, v: Value) -> (key: ^js.Host, ok: bool) {
	key, ok = host_in(v, .Crypto_Key)
	return key, ok || js.throw_type(vm, "The key is not a CryptoKey")
}

@(private)
key_check :: proc "contextless" (d: ^Dom, key: ^js.Host, algorithm: Algorithm, use: Key_Use) -> bool {
	if key_algorithm(key) != algorithm {
		return throw_dom(d, .Invalid_Access, "The key is for another algorithm")
	}
	return use in key_uses(key) || throw_dom(d, .Invalid_Access, "The key was not made for this use")
}

@(private)
uses_take :: proc "contextless" (vm: ^VM, v: Value) -> (uses: Key_Uses, ok: bool) {
	list := js.list_from(vm, v) or_return
	js.keep(vm, js.object_value(list))
	for item in list.items[:list.count] {
		use, is_known := use_named(vm, item) or_return
		if !is_known {
			return uses, js.throw_type(vm, "No key has such a use")
		}
		uses += {use}
	}
	return uses, true
}

@(private="file")
use_named :: proc "contextless" (vm: ^VM, v: Value) -> (use: Key_Use, is_known: bool, ok: bool) {
	s := js.to_string(vm, v) or_return
	js.keep(vm, js.string_value(s))
	text := js.string_utf8(vm, s) or_return
	for name, known in KEY_USES {
		if text == name {
			return known, true, true
		}
	}
	return .Encrypt, false, true
}

// What a key can be used for at most
@(private)
uses_most :: proc "contextless" (algorithm: Algorithm, type: Key_Type) -> Key_Uses {
	#partial switch algorithm {
	case .Aes_Cbc, .Aes_Ctr, .Aes_Gcm, .Aes_Ocb, .Chacha20_Poly1305: return {.Encrypt, .Decrypt, .Wrap, .Unwrap}
	case .Aes_Kw:        return {.Wrap, .Unwrap}
	case .Hmac:          return {.Sign, .Verify}
	case .Pbkdf2, .Hkdf: return {.Derive_Key, .Derive_Bits}
	case .Ecdsa, .Ed25519, .Ed448: return {.Sign} if type == .Private else {.Verify}
	case .Ecdh, .X25519, .X448: return {.Derive_Key, .Derive_Bits} if type == .Private else {}
	case .Rsa_Oaep:      return {.Decrypt, .Unwrap} if type == .Private else {.Encrypt, .Wrap}
	case .Rsa_Pss, .Rsa_Pkcs1: return {.Sign} if type == .Private else {.Verify}
	case .Ml_Kem_512, .Ml_Kem_768, .Ml_Kem_1024, .Mlkem768_P256, .Mlkem768_X25519, .Mlkem1024_P384:
		return {.Decapsulate_Key, .Decapsulate_Bits} if type == .Private else {.Encapsulate_Key, .Encapsulate_Bits}
	}
	return {}
}

@(private)
uses_check :: proc "contextless" (d: ^Dom, uses, most: Key_Uses, needs_one: bool) -> bool {
	if uses - most != {} {
		return throw_dom(d, .Syntax, "A key of this algorithm has no such use")
	}
	return uses != {} || !needs_one || throw_dom(d, .Syntax, "A key that is secret needs a use")
}

@(private)
aes_length_check :: proc "contextless" (d: ^Dom, bits: int) -> bool {
	return bits == 128 || bits == 192 || bits == 256 || throw_dom(d, .Operation, "A key of AES has 128, 192 or 256 bits")
}

// Of the hash, which is how long a key of HMAC is if nobody says
@(private)
block_bits :: proc "contextless" (which: Algorithm) -> int {
	return 1024 if which == .Sha384 || which == .Sha512 else 512
}

@(private="file")
key_new :: proc "contextless" (d: ^Dom, p: Crypto_Params, type: Key_Type, exports: bool, uses: Key_Uses, bytes: []u8, point: []u8 = nil) -> (key: Value, ok: bool) {
	held := buffer_from(d, bytes) or_return
	other := js.UNDEFINED
	if point != nil {
		other = buffer_from(d, point) or_return
	}
	h := record_new(
		d, .Crypto_Key, .Crypto_Key, &RECORD_CLASS,
		js.int_value(i32(p.algorithm)), js.int_value(i32(p.hash)), js.int_value(i32(p.curve)), js.int_value(i32(type)),
		js.bool_value(exports), js.int_value(transmute(i32)uses), held, other, js.UNDEFINED, js.UNDEFINED,
	) or_return
	return js.keep(&d.vm, js.object_value(h)), true
}

@(private="file")
text_put :: proc "contextless" (vm: ^VM, o: ^js.Object, name, text: string) -> bool {
	return value_put(vm, o, name, text_value(vm, text) or_return)
}

@(private)
value_put :: proc "contextless" (vm: ^VM, o: ^js.Object, name: string, v: Value) -> bool {
	js.keep(vm, v)
	return js.define(vm, o, js.key_of(vm, name) or_return, v)
}

@(private)
Key_Get :: enum i32 {Type, Exports, Algorithm, Uses}

@(private)
crypto_key_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := Key_Get(js.as_int(vm.callee.data[0]))
	_, key := this_record(vm, this, .Crypto_Key) or_return
	switch what {
	case .Type:    return text_value(vm, KEY_TYPES[key_type(key)])
	case .Exports: return slot(key, K_EXPORTS)^, true
	case .Uses:
		if slot(key, K_USAGES)^ == js.UNDEFINED {
			slot(key, K_USAGES)^ = uses_list(vm, key_uses(key)) or_return
		}
		return slot(key, K_USAGES)^, true
	case .Algorithm:
		if about := slot(key, K_ABOUT)^; about != js.UNDEFINED {
			return about, true
		}
		about := js.plain_new(vm)
		(about != nil) or_return
		js.keep(vm, js.object_value(about))
		text_put(vm, about, "name", ALGORITHM_NAMES[key_algorithm(key)]) or_return
		bits := js.int_value(i32(8 * len(bytes_of(slot(key, K_BYTES)^))))
		#partial switch key_algorithm(key) {
		case .Aes_Cbc, .Aes_Ctr, .Aes_Gcm, .Aes_Kw, .Aes_Ocb:
			value_put(vm, about, "length", bits) or_return
		case .Hmac:
			inner := js.plain_new(vm)
			(inner != nil) or_return
			value_put(vm, about, "hash", js.object_value(inner)) or_return
			text_put(vm, inner, "name", ALGORITHM_NAMES[key_hash(key)]) or_return
			value_put(vm, about, "length", bits) or_return
		case .Ecdsa, .Ecdh:
			text_put(vm, about, "namedCurve", CURVE_NAMES[key_curve(key)]) or_return
		case .Rsa_Oaep, .Rsa_Pss, .Rsa_Pkcs1: // https://w3c.github.io/webcrypto/#RsaHashedKeyAlgorithm-dictionary
			parts, _ := rsa_read(bytes_of(slot(key, K_BYTES)^), key_type(key))
			modulus, exponent := parts[.Modulus], parts[.Exponent]
			count := 8 * len(modulus) - int(intrinsics.count_leading_zeros(modulus[0]))
			value_put(vm, about, "modulusLength", js.int_value(i32(count))) or_return
			b := js.vm_new_buffer(vm, len(exponent)) or_return
			js.keep(vm, js.object_value(b))
			copy(b.bytes[:b.length], exponent)
			view := js.vm_new_view(vm, .Uint8, b, 0, len(exponent)) or_return
			value_put(vm, about, "publicExponent", js.object_value(view)) or_return
			inner := js.plain_new(vm)
			(inner != nil) or_return
			value_put(vm, about, "hash", js.object_value(inner)) or_return
			text_put(vm, inner, "name", ALGORITHM_NAMES[key_hash(key)]) or_return
		}
		slot(key, K_ABOUT)^ = js.object_value(about)
		return js.object_value(about), true
	}
	return
}

@(private="file")
uses_list :: proc "contextless" (vm: ^VM, uses: Key_Uses) -> (v: Value, ok: bool) {
	list := js.array_new(vm)
	(list != nil) or_return
	js.keep(vm, js.object_value(list))
	for name, use in KEY_USES {
		if use in uses {
			js.array_push(vm, list, js.keep(vm, text_value(vm, name) or_return)) or_return
		}
	}
	return js.object_value(list), true
}

// -- New ones --

@(private)
subtle_generate :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, generate(vm, args))

	generate :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 3) or_return
		uses := uses_take(vm, args[2]) or_return
		p := params_take(d, args[0], .Generate) or_return
		exports := js.to_boolean(args[1])
		if algorithm_is_curve(p.algorithm) || algorithm_is_okp(p.algorithm) || algorithm_is_kem(p.algorithm) {
			private, public := uses_most(p.algorithm, .Private), uses_most(p.algorithm, .Public)
			uses_check(d, uses, private + public, false) or_return
			uses_check(d, uses & private, private, true) or_return
			number: [NUMBER_BYTES_MOST]u8
			room: [PUBLIC_BYTES_MOST]u8
			defer secret.wipe(&number)
			raw := number[:curve.ecdh_secret_bytes(p.curve)]
			if algorithm_is_okp(p.algorithm) {
				raw = number[:okp_bytes(p.algorithm)]
			} else if algorithm_is_kem(p.algorithm) {
				raw = number[:kem_seed_bytes(p.algorithm)]
			}
			shown: []u8
			for is_number := false; !is_number; {
				js.burn(vm, CURVE_COST) or_return
				js.random_fill(vm, raw) or_return
				shown, is_number = public_make(p, raw, room[:])
			}
			pair := js.plain_new(vm)
			(pair != nil) or_return
			js.keep(vm, js.object_value(pair))
			value_put(vm, pair, "publicKey", key_new(d, p, .Public, true, uses & public, shown) or_return) or_return
			value_put(vm, pair, "privateKey", key_new(d, p, .Private, exports, uses & private, raw, shown) or_return) or_return
			return js.object_value(pair), true
		}
		uses_check(d, uses, uses_most(p.algorithm, .Secret), false) or_return
		bits := p.length
		if p.algorithm == .Chacha20_Poly1305 {
			bits = CHACHA_BITS
		} else if p.algorithm != .Hmac {
			aes_length_check(d, bits) or_return
		} else if bits < 0 {
			bits = block_bits(p.hash)
		} else if bits == 0 || bits % 8 != 0 || bits > 8 * HMAC_BYTES_MOST {
			return js.UNDEFINED, throw_dom(d, .Operation, "A key of HMAC cannot have this length here")
		}
		uses_check(d, uses, uses, true) or_return
		room: [HMAC_BYTES_MOST]u8
		defer secret.wipe(&room)
		js.random_fill(vm, room[:bits / 8]) or_return
		return key_new(d, p, .Secret, exports, uses, room[:bits / 8])
	}
}

// -- Reading --

@(private)
Key_Format :: enum u8 {Raw, Raw_Secret, Raw_Public, Raw_Seed, Pkcs8, Spki, Jwk}

@(private)
format_take :: proc "contextless" (vm: ^VM, v: Value) -> (format: Key_Format, ok: bool) {
	s := js.to_string(vm, v) or_return
	js.keep(vm, js.string_value(s))
	switch js.string_utf8(vm, s) or_return {
	case "raw":   return .Raw, true
	case "raw-secret": return .Raw_Secret, true
	case "raw-public": return .Raw_Public, true
	case "raw-seed": return .Raw_Seed, true
	case "pkcs8": return .Pkcs8, true
	case "spki":  return .Spki, true
	case "jwk":   return .Jwk, true
	}
	return .Raw, js.throw_type(vm, "No key is written in such a format")
}

// `raw` for the newer names of it, if keys of the algorithm have them. The newest algorithms have no `raw` itself.
// https://wicg.github.io/webcrypto-modern-algos/#SubtleCrypto-method-importKey
@(private)
format_check :: proc "contextless" (d: ^Dom, format: Key_Format, algorithm: Algorithm) -> (plain: Key_Format, ok: bool) {
	is_kem, is_rsa := algorithm_is_kem(algorithm), algorithm_is_rsa(algorithm)
	is_public := algorithm_is_curve(algorithm) || algorithm_is_okp(algorithm) || is_kem
	plain, ok = format, true
	#partial switch format {
	case .Raw:        ok = !is_rsa && !is_kem && algorithm != .Aes_Ocb && algorithm != .Chacha20_Poly1305
	case .Raw_Secret: plain, ok = .Raw, !is_rsa && !is_public
	case .Raw_Public: plain, ok = .Raw, is_public
	case .Raw_Seed:   ok = is_kem
	case .Pkcs8, .Spki: ok = is_rsa || is_public && !algorithm_is_hybrid(algorithm)
	case .Jwk:        ok = algorithm != .Pbkdf2 && algorithm != .Hkdf
	}
	return plain, ok || throw_dom(d, .Not_Supported, "A key of this algorithm has no such format")
}

@(private)
key_refuse :: proc "contextless" (d: ^Dom) -> bool {
	return throw_dom(d, .Data, "This is no key for the algorithm")
}

@(private)
subtle_import :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, read(vm, args))

	read :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 5) or_return
		format := format_take(vm, args[0]) or_return
		_, is_bytes := js.vm_bytes(args[1])
		if is_bytes == (format == .Jwk) || !js.is_object(args[1]) {
			return js.UNDEFINED, js.throw_type(vm, "The key is not given in its format")
		}
		exports := js.to_boolean(args[3])
		uses := uses_take(vm, args[4]) or_return
		p := params_take(d, args[2], .Import) or_return
		return key_import(d, format, p, args[1], bytes_of(args[1]), exports, uses)
	}
}

// From `o` if the format is Jwk, else from `bytes`
@(private)
key_import :: proc "contextless" (d: ^Dom, format: Key_Format, p: Crypto_Params, o: Value, bytes: []u8, exports: bool, uses: Key_Uses) -> (key: Value, ok: bool) {
	is_curve, is_okp, is_rsa := algorithm_is_curve(p.algorithm), algorithm_is_okp(p.algorithm), algorithm_is_rsa(p.algorithm)
	is_kem := algorithm_is_kem(p.algorithm)
	is_pair := is_curve || is_okp || is_rsa || is_kem
	format := format
	format = format_check(d, format, p.algorithm) or_return
	if format == .Jwk {
		if is_curve {
			return key_import_curve_jwk(d, p, o, exports, uses)
		}
		if is_okp {
			return key_import_okp_jwk(d, p, o, exports, uses)
		}
		if is_rsa {
			return key_import_rsa_jwk(d, p, o, exports, uses)
		}
		if is_kem {
			return key_import_kem_jwk(d, p, o, exports, uses)
		}
		return key_import_jwk(d, p, o, exports, uses)
	}
	if !is_pair {
		return key_import_raw(d, p, bytes, exports, uses)
	}
	about_wanted := about_of(p.algorithm, p.curve)
	switch format {
	case .Raw, .Raw_Secret, .Raw_Public, .Jwk:
		return key_import_point(d, p, bytes, exports, uses)
	case .Raw_Seed:
		return key_import_number(d, p, bytes, nil, exports, uses)
	case .Spki: // [spec:rfc-5480#2]
		outer := certificate.Der{data = bytes}
		inner := certificate.Der{data = certificate.der_read(&outer, certificate.SEQUENCE)}
		about := certificate.der_read(&inner, certificate.SEQUENCE)
		point := certificate.der_bytes(&inner)
		if !certificate.der_done(&outer) || !certificate.der_done(&inner) || string(about) != about_wanted {
			return js.UNDEFINED, key_refuse(d)
		}
		if is_rsa {
			return key_import_rsa(d, p, .Public, point, exports, uses)
		}
		return key_import_point(d, p, point, exports, uses)
	case .Pkcs8: // https://www.rfc-editor.org/rfc/rfc5208.html#section-5 around https://www.rfc-editor.org/rfc/rfc5915.html#section-3
		outer := certificate.Der{data = bytes}
		inner := certificate.Der{data = certificate.der_read(&outer, certificate.SEQUENCE)}
		version := certificate.der_unsigned(&inner)
		about := certificate.der_read(&inner, certificate.SEQUENCE)
		text := certificate.Der{data = certificate.der_read(&inner, certificate.OCTET_STRING)}
		if !is_curve {
			if !certificate.der_done(&outer) || inner.failed || string(about) != about_wanted || len(version) != 1 || version[0] != 0 {
				return js.UNDEFINED, key_refuse(d)
			}
			if is_rsa {
				return key_import_rsa(d, p, .Private, text.data, exports, uses)
			}
			if is_kem {
				return key_import_kem_der(d, p, text, exports, uses)
			}
			number := certificate.der_read(&text, certificate.OCTET_STRING) // https://www.rfc-editor.org/rfc/rfc8410.html#section-7
			if !certificate.der_done(&text) {
				return js.UNDEFINED, key_refuse(d)
			}
			return key_import_number(d, p, number, nil, exports, uses)
		}
		inside := certificate.Der{data = certificate.der_read(&text, certificate.SEQUENCE)}
		key_version := certificate.der_unsigned(&inside)
		number := certificate.der_read(&inside, certificate.OCTET_STRING)
		if certificate.der_is(&inside, certificate.CONTEXT | certificate.CONSTRUCTED) { // the curve once more
			again := certificate.Der{data = certificate.der_read(&inside, certificate.CONTEXT | certificate.CONSTRUCTED)}
			certificate.der_read(&again, certificate.OID)
			inside.failed |= !certificate.der_done(&again)
		}
		point: []u8
		if certificate.der_is(&inside, certificate.CONTEXT | certificate.CONSTRUCTED | 1) {
			shown := certificate.Der{data = certificate.der_read(&inside, certificate.CONTEXT | certificate.CONSTRUCTED | 1)}
			point = certificate.der_bytes(&shown)
			inside.failed |= !certificate.der_done(&shown)
		}
		if outer.failed || inner.failed || !certificate.der_done(&text) || !certificate.der_done(&inside) || string(about) != about_wanted ||
		   len(version) != 1 || version[0] != 0 || len(key_version) != 1 || key_version[0] != 1 {
			return js.UNDEFINED, key_refuse(d)
		}
		return key_import_number(d, p, number, point, exports, uses)
	}
	return
}

// Bytes that are the key as they are
@(private)
key_import_raw :: proc "contextless" (d: ^Dom, p: Crypto_Params, bytes: []u8, exports: bool, uses: Key_Uses) -> (key: Value, ok: bool) {
	uses_check(d, uses, uses_most(p.algorithm, .Secret), false) or_return
	#partial switch p.algorithm {
	case .Aes_Cbc, .Aes_Ctr, .Aes_Gcm, .Aes_Kw, .Aes_Ocb:
		if len(bytes) != 16 && len(bytes) != 24 && len(bytes) != 32 {
			return js.UNDEFINED, key_refuse(d)
		}
	case .Chacha20_Poly1305:
		if 8 * len(bytes) != CHACHA_BITS {
			return js.UNDEFINED, key_refuse(d)
		}
	case .Hmac:
		if len(bytes) == 0 || p.length >= 0 && p.length != 8 * len(bytes) {
			return js.UNDEFINED, key_refuse(d)
		}
	case .Pbkdf2, .Hkdf:
		if exports {
			return js.UNDEFINED, throw_dom(d, .Syntax, "A key to derive others from can never be exported")
		}
	}
	uses_check(d, uses, uses, true) or_return
	return key_new(d, p, .Secret, exports, uses, bytes)
}

@(private)
key_import_point :: proc "contextless" (d: ^Dom, p: Crypto_Params, point: []u8, exports: bool, uses: Key_Uses) -> (key: Value, ok: bool) {
	uses_check(d, uses, uses_most(p.algorithm, .Public), false) or_return
	is_point: bool
	if algorithm_is_kem(p.algorithm) {
		is_point = len(point) == kem_public_bytes(p.algorithm) // what is in it is looked at when it is used
	} else if algorithm_is_okp(p.algorithm) {
		is_point = len(point) == okp_bytes(p.algorithm)
	} else {
		is_point = curve.ecdh_public_check(p.curve, point)
	}
	if !is_point {
		return js.UNDEFINED, key_refuse(d)
	}
	return key_new(d, p, .Public, exports, uses, point)
}

// `point` is what came with it, or nil
@(private)
key_import_number :: proc "contextless" (d: ^Dom, p: Crypto_Params, number, point: []u8, exports: bool, uses: Key_Uses) -> (key: Value, ok: bool) {
	uses_check(d, uses, uses_most(p.algorithm, .Private), true) or_return
	js.burn(&d.vm, CURVE_COST) or_return
	room: [PUBLIC_BYTES_MOST]u8
	made, is_number := public_make(p, number, room[:])
	if !is_number || point != nil && string(point) != string(made) {
		return js.UNDEFINED, key_refuse(d)
	}
	return key_new(d, p, .Private, exports, uses, number, made)
}

// The public key of a secret one, in `room`. False if the algorithm has no such secret key.
@(private="file")
public_make :: proc "contextless" (p: Crypto_Params, number, room: []u8) -> (public: []u8, ok: bool) {
	if algorithm_is_kem(p.algorithm) && len(number) != kem_seed_bytes(p.algorithm) {
		return
	}
	if kind, is_hybrid := kem_hybrid(p.algorithm); is_hybrid {
		public = room[:hybrid.public_key_bytes(kind)]
		return public, hybrid.public_make(kind, (^[hybrid.SEED_BYTES]u8)(raw_data(number))^, public)
	}
	if size, is_kem := kem_size(p.algorithm); is_kem {
		private: [kem.PRIVATE_KEY_BYTES_MOST]u8
		defer secret.wipe(&private)
		public = room[:kem.public_key_bytes(size)]
		kem_expand(size, number, public, private[:kem.private_key_bytes(size)])
		return public, true
	}
	if !algorithm_is_okp(p.algorithm) {
		public = room[:curve.ecdh_public_bytes(p.curve)]
		return public, curve.ecdh_public(p.curve, number, public)
	}
	if len(number) != okp_bytes(p.algorithm) {
		return
	}
	public = room[:len(number)]
	#partial switch p.algorithm {
	case .Ed25519: (^[OKP_BYTES]u8)(raw_data(public))^ = curve.ed25519_public((^[OKP_BYTES]u8)(raw_data(number))^)
	case .X25519:  (^[OKP_BYTES]u8)(raw_data(public))^ = curve.x25519_public((^[OKP_BYTES]u8)(raw_data(number))^)
	case .Ed448:   (^[ED448_BYTES]u8)(raw_data(public))^ = curve.ed448_public((^[ED448_BYTES]u8)(raw_data(number))^)
	case .X448:    (^[X448_BYTES]u8)(raw_data(public))^ = curve.x448_public((^[X448_BYTES]u8)(raw_data(number))^)
	}
	return public, true
}

@(private="file")
algorithm_is_curve :: proc "contextless" (algorithm: Algorithm) -> bool {
	return algorithm == .Ecdsa || algorithm == .Ecdh
}

@(private="file")
algorithm_is_okp :: proc "contextless" (algorithm: Algorithm) -> bool {
	return okp_bytes(algorithm) != 0
}

// Of a secret key, and of a public one, or 0 if it has no octet key pairs
@(private="file")
okp_bytes :: proc "contextless" (algorithm: Algorithm) -> int {
	#partial switch algorithm {
	case .Ed25519, .X25519: return OKP_BYTES
	case .Ed448: return ED448_BYTES
	case .X448:  return X448_BYTES
	}
	return 0
}

// -- RSA --

// What a key is made of, in the order of [spec:rfc-8017#A.1.2]. A public one has the first two.
@(private)
Rsa_Part :: enum u8 {Modulus, Exponent, Secret, Prime_1, Prime_2, Exponent_1, Exponent_2, Coefficient}

// Their names in https://www.rfc-editor.org/rfc/rfc7518.html#section-6.3
@(private="file", rodata)
RSA_NAMES := [Rsa_Part]string {
	.Modulus = "n", .Exponent = "e", .Secret = "d", .Prime_1 = "p", .Prime_2 = "q", .Exponent_1 = "dp", .Exponent_2 = "dq", .Coefficient = "qi",
}

@(private)
algorithm_is_rsa :: proc "contextless" (algorithm: Algorithm) -> bool {
	return algorithm == .Rsa_Oaep || algorithm == .Rsa_Pss || algorithm == .Rsa_Pkcs1
}

@(private="file")
rsa_last :: proc "contextless" (type: Key_Type) -> Rsa_Part {
	return .Coefficient if type == .Private else .Exponent
}

// An RSAPublicKey or RSAPrivateKey with two primes. Whether the numbers of a private key belong together is only found out
// when it is used.
@(private)
rsa_read :: proc "contextless" (bytes: []u8, type: Key_Type) -> (parts: [Rsa_Part][]u8, ok: bool) {
	outer := certificate.Der{data = bytes}
	list := certificate.Der{data = certificate.der_read(&outer, certificate.SEQUENCE)}
	if type == .Private {
		version := certificate.der_unsigned(&list)
		if len(version) != 1 || version[0] != 0 {
			return
		}
	}
	for part in Rsa_Part.Modulus ..= rsa_last(type) {
		number := certificate.der_unsigned(&list)
		if len(number) == 0 || number[0] == 0 || len(number) > curve.RSA_BYTES_MOST {
			return
		}
		parts[part] = number
	}
	n, e := parts[.Modulus], parts[.Exponent]
	is_odd := n[len(n) - 1] & e[len(e) - 1] & 1 == 1
	return parts, certificate.der_done(&outer) && certificate.der_done(&list) && is_odd && (len(e) > 1 || e[0] >= 3)
}

@(private="file")
key_import_rsa :: proc "contextless" (d: ^Dom, p: Crypto_Params, type: Key_Type, bytes: []u8, exports: bool, uses: Key_Uses) -> (key: Value, ok: bool) {
	uses_check(d, uses, uses_most(p.algorithm, type), type == .Private) or_return
	if _, is_key := rsa_read(bytes, type); !is_key {
		return js.UNDEFINED, key_refuse(d)
	}
	return key_new(d, p, type, exports, uses, bytes)
}

// -- JSON Web Keys: https://www.rfc-editor.org/rfc/rfc7517 --

// What a member of one says, which is kept, or UNDEFINED
@(private)
jwk_get :: proc "contextless" (vm: ^VM, o: Value, name: string) -> (text: string, has: bool, ok: bool) {
	v := option_get(vm, o, name) or_return
	if v == js.UNDEFINED {
		return "", false, true
	}
	js.keep(vm, v)
	s := js.to_string(vm, v) or_return
	js.keep(vm, js.string_value(s))
	return js.string_utf8(vm, s) or_return, true, true
}

// The bytes that a member has as base64url without padding: https://www.rfc-editor.org/rfc/rfc7515.html#section-2
@(private)
jwk_bytes :: proc "contextless" (d: ^Dom, o: Value, name: string, room: []u8) -> (bytes: []u8, has: bool, ok: bool) {
	text: string
	text, has = jwk_get(&d.vm, o, name) or_return
	if !has {
		return nil, false, true
	}
	if len(text) % 4 == 1 || len(text) * 3 / 4 > len(room) {
		return nil, true, key_refuse(d)
	}
	bits, count := u32(0), 0
	for c, i in transmute([]u8)text {
		value: u32
		switch c {
		case 'A' ..= 'Z': value = u32(c - 'A')
		case 'a' ..= 'z': value = u32(c - 'a') + 26
		case '0' ..= '9': value = u32(c - '0') + 52
		case '-': value = 62
		case '_': value = 63
		case: return nil, true, key_refuse(d)
		}
		bits = bits << 6 | value
		if i % 4 != 0 {
			room[count] = u8(bits >> uint(6 - 2 * (i % 4)))
			count += 1
		}
	}
	return room[:count], true, true
}

// What all of them have: the sort of the key, for what it is, and whether it may be exported
@(private)
jwk_check :: proc "contextless" (d: ^Dom, o: Value, sort, algorithm, use: string, exports: bool, uses: Key_Uses) -> bool {
	vm := &d.vm
	text, has := jwk_get(vm, o, "kty") or_return
	if !has || text != sort {
		return key_refuse(d)
	}
	text, has = jwk_get(vm, o, "alg") or_return
	if has && algorithm != "" && text != algorithm && !(sort == "OKP" && text == "EdDSA") {
		return key_refuse(d)
	}
	text, has = jwk_get(vm, o, "use") or_return
	if has && uses != {} && text != use {
		return key_refuse(d)
	}
	if v := option_get(vm, o, "key_ops") or_return; v != js.UNDEFINED {
		js.keep(vm, v)
		if uses - (jwk_uses(d, v) or_return) != {} {
			return key_refuse(d)
		}
	}
	may := option_get(vm, o, "ext") or_return
	return may == js.UNDEFINED || js.to_boolean(may) || !exports || key_refuse(d)
}

// `key_ops`, which may have uses that nobody here knows, but none twice. https://www.rfc-editor.org/rfc/rfc7517.html#section-4.3
@(private="file")
jwk_uses :: proc "contextless" (d: ^Dom, v: Value) -> (uses: Key_Uses, ok: bool) {
	list := js.list_from(&d.vm, v) or_return
	js.keep(&d.vm, js.object_value(list))
	for item in list.items[:list.count] {
		use, is_known := use_named(&d.vm, item) or_return
		if !is_known {
			continue
		}
		if use in uses {
			return uses, key_refuse(d)
		}
		uses += {use}
	}
	return uses, true
}

@(private="file")
jwk_algorithm :: proc "contextless" (algorithm, digest: Algorithm, bytes: int) -> string {
	#partial switch algorithm {
	case .Aes_Cbc: return "A128CBC" if bytes == 16 else "A192CBC" if bytes == 24 else "A256CBC"
	case .Aes_Ctr: return "A128CTR" if bytes == 16 else "A192CTR" if bytes == 24 else "A256CTR"
	case .Aes_Gcm: return "A128GCM" if bytes == 16 else "A192GCM" if bytes == 24 else "A256GCM"
	case .Aes_Kw:  return "A128KW" if bytes == 16 else "A192KW" if bytes == 24 else "A256KW"
	case .Aes_Ocb: return "A128OCB" if bytes == 16 else "A192OCB" if bytes == 24 else "A256OCB"
	case .Chacha20_Poly1305: return "C20P"
	case .Hmac:
		#partial switch digest {
		case .Sha1:   return "HS1"
		case .Sha256: return "HS256"
		case .Sha384: return "HS384"
		case .Sha512: return "HS512"
		}
	case .Rsa_Oaep:
		#partial switch digest {
		case .Sha1:   return "RSA-OAEP"
		case .Sha256: return "RSA-OAEP-256"
		case .Sha384: return "RSA-OAEP-384"
		case .Sha512: return "RSA-OAEP-512"
		}
	case .Rsa_Pss:
		#partial switch digest {
		case .Sha1:   return "PS1"
		case .Sha256: return "PS256"
		case .Sha384: return "PS384"
		case .Sha512: return "PS512"
		}
	case .Rsa_Pkcs1:
		#partial switch digest {
		case .Sha1:   return "RS1"
		case .Sha256: return "RS256"
		case .Sha384: return "RS384"
		case .Sha512: return "RS512"
		}
	}
	return ""
}

@(private="file")
key_import_jwk :: proc "contextless" (d: ^Dom, p: Crypto_Params, o: Value, exports: bool, uses: Key_Uses) -> (key: Value, ok: bool) {
	uses_check(d, uses, uses_most(p.algorithm, .Secret), false) or_return
	room: [HMAC_BYTES_MOST]u8
	defer secret.wipe(&room)
	bytes, has := jwk_bytes(d, o, "k", room[:]) or_return
	if !has {
		return js.UNDEFINED, key_refuse(d)
	}
	jwk_check(d, o, "oct", jwk_algorithm(p.algorithm, p.hash, len(bytes)), "sig" if p.algorithm == .Hmac else "enc", exports, uses) or_return
	return key_import_raw(d, p, bytes, exports, uses)
}

// https://www.rfc-editor.org/rfc/rfc7518.html#section-6.2
@(private="file")
key_import_curve_jwk :: proc "contextless" (d: ^Dom, p: Crypto_Params, o: Value, exports: bool, uses: Key_Uses) -> (key: Value, ok: bool) {
	number: [curve.ECDH_SECRET_BYTES_MOST]u8
	point: [curve.ECDH_PUBLIC_BYTES_MOST]u8
	defer secret.wipe(&number)
	size := curve.ecdh_secret_bytes(p.curve)
	raw, is_private := jwk_bytes(d, o, "d", number[:]) or_return
	uses_check(d, uses, uses_most(p.algorithm, .Private if is_private else .Public), is_private) or_return
	algorithm := ""
	if p.algorithm == .Ecdsa {
		algorithm = "ES256" if p.curve == .P256 else "ES384"
	}
	jwk_check(d, o, "EC", algorithm, "sig" if p.algorithm == .Ecdsa else "enc", exports, uses) or_return
	name, _ := jwk_get(&d.vm, o, "crv") or_return
	if name != CURVE_NAMES[p.curve] {
		return js.UNDEFINED, key_refuse(d)
	}
	point[0] = 4
	x, _ := jwk_bytes(d, o, "x", point[1:][:size]) or_return
	y, _ := jwk_bytes(d, o, "y", point[1 + size:][:size]) or_return
	if len(x) != size || len(y) != size {
		return js.UNDEFINED, key_refuse(d)
	}
	if is_private {
		return key_import_number(d, p, raw, point[:1 + 2 * size], exports, uses)
	}
	return key_import_point(d, p, point[:1 + 2 * size], exports, uses)
}

// https://www.rfc-editor.org/rfc/rfc8037.html#section-2
@(private="file")
key_import_okp_jwk :: proc "contextless" (d: ^Dom, p: Crypto_Params, o: Value, exports: bool, uses: Key_Uses) -> (key: Value, ok: bool) {
	number, point: [NUMBER_BYTES_MOST]u8
	defer secret.wipe(&number)
	raw, is_private := jwk_bytes(d, o, "d", number[:]) or_return
	uses_check(d, uses, uses_most(p.algorithm, .Private if is_private else .Public), is_private) or_return
	name, is_signer := ALGORITHM_NAMES[p.algorithm], p.algorithm == .Ed25519 || p.algorithm == .Ed448
	jwk_check(d, o, "OKP", name if is_signer else "", "sig" if is_signer else "enc", exports, uses) or_return
	given, _ := jwk_get(&d.vm, o, "crv") or_return
	if given != name {
		return js.UNDEFINED, key_refuse(d)
	}
	x, _ := jwk_bytes(d, o, "x", point[:]) or_return
	if len(x) != okp_bytes(p.algorithm) {
		return js.UNDEFINED, key_refuse(d)
	}
	if is_private {
		return key_import_number(d, p, raw, x, exports, uses)
	}
	return key_import_point(d, p, x, exports, uses)
}

// https://www.rfc-editor.org/rfc/rfc7518.html#section-6.3
@(private="file")
key_import_rsa_jwk :: proc "contextless" (d: ^Dom, p: Crypto_Params, o: Value, exports: bool, uses: Key_Uses) -> (key: Value, ok: bool) {
	vm := &d.vm
	type := Key_Type.Private if (option_get(vm, o, RSA_NAMES[.Secret]) or_return) != js.UNDEFINED else .Public
	uses_check(d, uses, uses_most(p.algorithm, type), type == .Private) or_return
	jwk_check(d, o, "RSA", jwk_algorithm(p.algorithm, p.hash, 0), "enc" if p.algorithm == .Rsa_Oaep else "sig", exports, uses) or_return
	if type == .Private && (option_get(vm, o, "oth") or_return) != js.UNDEFINED {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "Only keys with two primes are known here")
	}
	w := Der_Back{at = len(Der_Back{}.room)}
	number: [curve.RSA_BYTES_MOST]u8
	defer secret.wipe(&w)
	defer secret.wipe(&number)
	for i := int(rsa_last(type)); i >= 0; i -= 1 {
		bytes, _ := jwk_bytes(d, o, RSA_NAMES[Rsa_Part(i)], number[:]) or_return
		if len(bytes) == 0 || bytes[0] == 0 { // it has to be as short as it can be
			return js.UNDEFINED, key_refuse(d)
		}
		end := w.at
		der_put(&w, string(bytes))
		if bytes[0] & 0x80 != 0 {
			der_put(&w, "\x00") // or it would be negative
		}
		der_head(&w, certificate.INTEGER, end)
	}
	if type == .Private {
		der_put(&w, "\x02\x01\x00")
	}
	der_head(&w, certificate.SEQUENCE, len(w.room))
	return key_import_rsa(d, p, type, w.room[w.at:], exports, uses)
}

// -- Writing --

// What says that a key is a point on this curve, in DER: [spec:rfc-5480#2.1.1]
@(private="file", rodata)
CURVE_DER := [curve.Curve]string {
	.P256 = "\x06\x07\x2A\x86\x48\xCE\x3D\x02\x01\x06\x08\x2A\x86\x48\xCE\x3D\x03\x01\x07",
	.P384 = "\x06\x07\x2A\x86\x48\xCE\x3D\x02\x01\x06\x05\x2B\x81\x04\x00\x22",
}

// And that it is one of RSA: [spec:rfc-8017#A.1]
@(private="file")
RSA_DER :: "\x06\x09\x2A\x86\x48\x86\xF7\x0D\x01\x01\x01\x05\x00"

// What says in DER for which algorithm a key is, or "" if it has no such format
@(private="file")
about_of :: proc "contextless" (algorithm: Algorithm, which: curve.Curve) -> string {
	#partial switch algorithm {
	case .Ecdsa, .Ecdh: return CURVE_DER[which]
	case .Ed25519:      return "\x06\x03\x2B\x65\x70" // https://www.rfc-editor.org/rfc/rfc8410.html#section-3
	case .X25519:       return "\x06\x03\x2B\x65\x6E"
	case .Ed448:        return "\x06\x03\x2B\x65\x71"
	case .X448:         return "\x06\x03\x2B\x65\x6F"
	case .Rsa_Oaep, .Rsa_Pss, .Rsa_Pkcs1: return RSA_DER
	case .Ml_Kem_512:   return "\x06\x09\x60\x86\x48\x01\x65\x03\x04\x04\x01" // https://www.rfc-editor.org/rfc/rfc9935.html#section-3
	case .Ml_Kem_768:   return "\x06\x09\x60\x86\x48\x01\x65\x03\x04\x04\x02"
	case .Ml_Kem_1024:  return "\x06\x09\x60\x86\x48\x01\x65\x03\x04\x04\x03"
	}
	return ""
}

// Written from its end to its front, so that all lengths are known: what is in an element first, then its head.
@(private="file")
Der_Back :: struct {
	room: [len(Rsa_Part) * (curve.RSA_BYTES_MOST + 5) + 64]u8, // each number with its head and a zero, and what is around them
	at:   int,
}

@(private="file")
der_put :: proc "contextless" (w: ^Der_Back, bytes: string) {
	w.at -= len(bytes)
	copy(w.room[w.at:], bytes)
}

// The head of all that was written since `end`
@(private="file")
der_head :: proc "contextless" (w: ^Der_Back, tag: u8, end: int) {
	length := end - w.at
	head := [4]u8{tag, u8(length), 0, 0}
	count := 2
	if length >= 0x100 {
		head = {tag, 0x82, u8(length >> 8), u8(length)}
		count = 4
	} else if length >= 0x80 {
		head = {tag, 0x81, u8(length), 0}
		count = 3
	}
	der_put(w, string(head[:count]))
}
#assert(size_of(Der_Back{}.room) <= 0xFFFF) // so that two bytes are enough for a length

@(private)
subtle_export :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, write(vm, args))

	write :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 2) or_return
		format := format_take(vm, args[0]) or_return
		return key_export(d, format, key_given(vm, args[1]) or_return)
	}
}

@(private)
key_export :: proc "contextless" (d: ^Dom, format: Key_Format, key: ^js.Host) -> (result: Value, ok: bool) {
	vm := &d.vm
	algorithm, type := key_algorithm(key), key_type(key)
	is_curve, is_okp, is_rsa := algorithm_is_curve(algorithm), algorithm_is_okp(algorithm), algorithm_is_rsa(algorithm)
	is_kem := algorithm_is_kem(algorithm)
	is_pair := is_curve || is_okp || is_rsa || is_kem
	if algorithm == .Pbkdf2 || algorithm == .Hkdf { // these can be read, but never written
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "A key of this algorithm cannot be exported")
	}
	format := format
	format = format_check(d, format, algorithm) or_return
	if slot(key, K_EXPORTS)^ != js.TRUE {
		return js.UNDEFINED, throw_dom(d, .Invalid_Access, "The key may not be exported")
	}
	if is_pair && format != .Jwk && (format == .Pkcs8 || format == .Raw_Seed) != (type == .Private) {
		return js.UNDEFINED, throw_dom(d, .Invalid_Access, "The other key of the pair has this format")
	}
	bytes := bytes_of(slot(key, K_BYTES)^)
	w := Der_Back{at = len(Der_Back{}.room)}
	defer secret.wipe(&w)
	end := w.at
	about := about_of(algorithm, key_curve(key))
	switch format {
	case .Raw, .Raw_Secret, .Raw_Public, .Raw_Seed:
		return buffer_from(d, bytes)
	case .Spki:
		der_put(&w, string(bytes))
		der_put(&w, "\x00") // no bit is left over
		der_head(&w, certificate.BIT_STRING, end)
		about_put(&w, about)
		der_head(&w, certificate.SEQUENCE, end)
		return buffer_from(d, w.room[w.at:])
	case .Pkcs8:
		if is_rsa {
			der_put(&w, string(bytes))
		} else if is_okp {
			der_put(&w, string(bytes))
			der_head(&w, certificate.OCTET_STRING, end)
		} else if is_kem {
			der_put(&w, string(bytes))
			der_head(&w, certificate.CONTEXT, end)
		} else {
			der_put(&w, string(bytes_of(slot(key, K_POINT)^)))
			der_put(&w, "\x00")
			der_head(&w, certificate.BIT_STRING, end)
			der_head(&w, certificate.CONTEXT | certificate.CONSTRUCTED | 1, end)
			middle := w.at
			der_put(&w, string(bytes))
			der_head(&w, certificate.OCTET_STRING, middle)
			der_put(&w, "\x02\x01\x01")
			der_head(&w, certificate.SEQUENCE, end)
		}
		der_head(&w, certificate.OCTET_STRING, end)
		about_put(&w, about)
		der_put(&w, "\x02\x01\x00")
		der_head(&w, certificate.SEQUENCE, end)
		return buffer_from(d, w.room[w.at:])
	case .Jwk:
		o := js.plain_new(vm)
		(o != nil) or_return
		js.keep(vm, js.object_value(o))
		if is_rsa {
			text_put(vm, o, "kty", "RSA") or_return
			text_put(vm, o, "alg", jwk_algorithm(algorithm, key_hash(key), 0)) or_return
			parts, _ := rsa_read(bytes, type)
			for part in Rsa_Part.Modulus ..= rsa_last(type) {
				value_put(vm, o, RSA_NAMES[part], js.base64_text(vm, parts[part], true, true) or_return) or_return
			}
		} else if is_okp {
			text_put(vm, o, "kty", "OKP") or_return
			text_put(vm, o, "crv", ALGORITHM_NAMES[algorithm]) or_return
			if algorithm == .Ed25519 || algorithm == .Ed448 {
				text_put(vm, o, "alg", ALGORITHM_NAMES[algorithm]) or_return
			}
			point := bytes if type == .Public else bytes_of(slot(key, K_POINT)^)
			value_put(vm, o, "x", js.base64_text(vm, point, true, true) or_return) or_return
			if type == .Private {
				value_put(vm, o, "d", js.base64_text(vm, bytes, true, true) or_return) or_return
			}
		} else if is_kem {
			text_put(vm, o, "kty", "AKP") or_return
			text_put(vm, o, "alg", ALGORITHM_NAMES[algorithm]) or_return
			point := bytes if type == .Public else bytes_of(slot(key, K_POINT)^)
			value_put(vm, o, "pub", js.base64_text(vm, point, true, true) or_return) or_return
			if type == .Private {
				value_put(vm, o, "priv", js.base64_text(vm, bytes, true, true) or_return) or_return
			}
		} else if !is_curve {
			text_put(vm, o, "kty", "oct") or_return
			value_put(vm, o, "k", js.base64_text(vm, bytes, true, true) or_return) or_return
			text_put(vm, o, "alg", jwk_algorithm(algorithm, key_hash(key), len(bytes))) or_return
		} else {
			text_put(vm, o, "kty", "EC") or_return
			text_put(vm, o, "crv", CURVE_NAMES[key_curve(key)]) or_return
			point := (bytes if type == .Public else bytes_of(slot(key, K_POINT)^))[1:]
			value_put(vm, o, "x", js.base64_text(vm, point[:len(point) / 2], true, true) or_return) or_return
			value_put(vm, o, "y", js.base64_text(vm, point[len(point) / 2:], true, true) or_return) or_return
			if type == .Private {
				value_put(vm, o, "d", js.base64_text(vm, bytes, true, true) or_return) or_return
			}
		}
		value_put(vm, o, "key_ops", uses_list(vm, key_uses(key)) or_return) or_return
		return js.object_value(o), value_put(vm, o, "ext", js.TRUE)
	}
	return

	about_put :: proc "contextless" (w: ^Der_Back, about: string) {
		end := w.at
		der_put(w, about)
		der_head(w, certificate.SEQUENCE, end)
	}
}
