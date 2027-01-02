#+vet !unused-procedures
package dom

import "lib:crypto/certificate"
import "lib:crypto/kem"
import "lib:crypto/secret"
import "lib:web/js"

/*
ML-KEM for `crypto.subtle`: one side makes a secret that only the holder of a private key can find out too.
https://wicg.github.io/webcrypto-modern-algos/#ml-kem
*/

// What a private key is made from, `d` and then `z`. [spec:fips-203#7.1]
@(private)
KEM_SEED_BYTES :: 64

@(private)
kem_size :: proc "contextless" (algorithm: Algorithm) -> (size: kem.Size, is_kem: bool) {
	#partial switch algorithm {
	case .Ml_Kem_512:  return .Kem_512, true
	case .Ml_Kem_768:  return .Kem_768, true
	case .Ml_Kem_1024: return .Kem_1024, true
	}
	return
}

@(private)
algorithm_is_kem :: proc "contextless" (algorithm: Algorithm) -> bool {
	_, is_kem := kem_size(algorithm)
	return is_kem
}

// Both keys of a seed, which has to have KEM_SEED_BYTES
@(private)
kem_expand :: proc "contextless" (size: kem.Size, seed, public, private: []u8) {
	kem.key_make_sized(size, (^[32]u8)(raw_data(seed[:32]))^, (^[32]u8)(raw_data(seed[32:][:32]))^, public, private)
}

// -- Reading keys --

// What is inside of PKCS #8: the seed, the key that is made from it, or both. https://www.rfc-editor.org/rfc/rfc9935.html#section-6
@(private)
key_import_kem_der :: proc "contextless" (d: ^Dom, p: Crypto_Params, text: certificate.Der, exports: bool, uses: Key_Uses) -> (key: Value, ok: bool) {
	text := text
	uses_check(d, uses, uses_most(p.algorithm, .Private), true) or_return
	if certificate.der_is(&text, certificate.OCTET_STRING) {
		return js.UNDEFINED, throw_dom(d, .Not_Supported, "A private key without its seed cannot be read")
	}
	if !certificate.der_is(&text, certificate.SEQUENCE) {
		seed := certificate.der_read(&text, certificate.CONTEXT)
		if !certificate.der_done(&text) {
			return js.UNDEFINED, key_refuse(d)
		}
		return key_import_number(d, p, seed, nil, exports, uses)
	}
	both := certificate.Der{data = certificate.der_read(&text, certificate.SEQUENCE)}
	seed := certificate.der_read(&both, certificate.OCTET_STRING)
	expanded := certificate.der_read(&both, certificate.OCTET_STRING)
	if !certificate.der_done(&text) || !certificate.der_done(&both) || len(seed) != KEM_SEED_BYTES {
		return js.UNDEFINED, key_refuse(d)
	}
	size, _ := kem_size(p.algorithm)
	public: [kem.PUBLIC_KEY_BYTES_MOST]u8
	private: [kem.PRIVATE_KEY_BYTES_MOST]u8
	defer secret.wipe(&private)
	js.burn(&d.vm, CURVE_COST) or_return
	made := private[:kem.private_key_bytes(size)]
	kem_expand(size, seed, public[:kem.public_key_bytes(size)], made)
	if string(made) != string(expanded) {
		return js.UNDEFINED, key_refuse(d)
	}
	return key_import_number(d, p, seed, nil, exports, uses)
}

// https://wicg.github.io/webcrypto-modern-algos/#ml-kem-operations-import-key
@(private)
key_import_kem_jwk :: proc "contextless" (d: ^Dom, p: Crypto_Params, o: Value, exports: bool, uses: Key_Uses) -> (key: Value, ok: bool) {
	number: [KEM_SEED_BYTES]u8
	room: [kem.PUBLIC_KEY_BYTES_MOST]u8
	defer secret.wipe(&number)
	seed, is_private := jwk_bytes(d, o, "priv", number[:]) or_return
	uses_check(d, uses, uses_most(p.algorithm, .Private if is_private else .Public), is_private) or_return
	name := ALGORITHM_NAMES[p.algorithm]
	jwk_check(d, o, "AKP", name, "enc", exports, uses) or_return
	given, _ := jwk_get(&d.vm, o, "alg") or_return // other than for the older ones, it has to be there
	public, has := jwk_bytes(d, o, "pub", room[:]) or_return
	if given != name || !has {
		return js.UNDEFINED, key_refuse(d)
	}
	if is_private {
		return key_import_number(d, p, seed, public, exports, uses)
	}
	return key_import_point(d, p, public, exports, uses)
}

// -- Secrets --

@(private)
subtle_encapsulate_bits :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, bits(vm, args))

	bits :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 2) or_return
		key := key_given(vm, args[1]) or_return
		p := params_take(d, args[0], .Encapsulate) or_return
		key_check(d, key, p.algorithm, .Encapsulate_Bits) or_return
		shared, ciphertext := encapsulate(d, key) or_return
		defer secret.wipe(&shared)
		return encapsulated(vm, buffer_from(d, shared[:]) or_return, ciphertext)
	}
}

@(private)
subtle_encapsulate_key :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, made(vm, args))

	made :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 5) or_return
		key := key_given(vm, args[1]) or_return
		uses := uses_take(vm, args[4]) or_return
		p := params_take(d, args[0], .Encapsulate) or_return
		into := params_take(d, args[2], .Import) or_return
		key_check(d, key, p.algorithm, .Encapsulate_Key) or_return
		shared, ciphertext := encapsulate(d, key) or_return
		defer secret.wipe(&shared)
		return encapsulated(vm, shared_key(d, into, shared[:], js.to_boolean(args[3]), uses) or_return, ciphertext)
	}
}

@(private)
subtle_decapsulate_bits :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, bits(vm, args))

	bits :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 3) or_return
		key := key_given(vm, args[1]) or_return
		data_check(vm, args[2]) or_return
		p := params_take(d, args[0], .Encapsulate) or_return
		key_check(d, key, p.algorithm, .Decapsulate_Bits) or_return
		shared := decapsulate(d, key, bytes_of(args[2])) or_return
		defer secret.wipe(&shared)
		return buffer_from(d, shared[:])
	}
}

@(private)
subtle_decapsulate_key :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, found(vm, args))

	found :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 6) or_return
		key := key_given(vm, args[1]) or_return
		data_check(vm, args[2]) or_return
		uses := uses_take(vm, args[5]) or_return
		p := params_take(d, args[0], .Encapsulate) or_return
		into := params_take(d, args[3], .Import) or_return
		key_check(d, key, p.algorithm, .Decapsulate_Key) or_return
		shared := decapsulate(d, key, bytes_of(args[2])) or_return
		defer secret.wipe(&shared)
		return shared_key(d, into, shared[:], js.to_boolean(args[4]), uses)
	}
}

// `key` is a public one, as no other has the use that was asked for
@(private="file")
encapsulate :: proc "contextless" (d: ^Dom, key: ^js.Host) -> (shared: [32]u8, ciphertext: Value, ok: bool) {
	size, _ := kem_size(key_algorithm(key))
	js.burn(&d.vm, CURVE_COST) or_return
	m: [32]u8
	defer secret.wipe(&m)
	js.random_fill(&d.vm, m[:]) or_return
	room: []u8
	ciphertext, room = room_new(d, kem.ciphertext_bytes(size)) or_return
	shared, ok = kem.encapsulate_sized(size, bytes_of(slot(key, K_BYTES)^), m, room)
	return shared, ciphertext, ok || throw_dom(d, .Operation, "This is no public key of ML-KEM")
}

// And here a private one
@(private="file")
decapsulate :: proc "contextless" (d: ^Dom, key: ^js.Host, ciphertext: []u8) -> (shared: [32]u8, ok: bool) {
	size, _ := kem_size(key_algorithm(key))
	js.burn(&d.vm, 2 * CURVE_COST) or_return
	public: [kem.PUBLIC_KEY_BYTES_MOST]u8
	private: [kem.PRIVATE_KEY_BYTES_MOST]u8
	defer secret.wipe(&private)
	whole := private[:kem.private_key_bytes(size)]
	kem_expand(size, bytes_of(slot(key, K_BYTES)^), public[:kem.public_key_bytes(size)], whole)
	shared, ok = kem.decapsulate_sized(size, whole, ciphertext)
	return shared, ok || throw_dom(d, .Operation, "The ciphertext has a wrong length")
}

// The secret as a key for another algorithm, as if it was imported as `raw-secret`
@(private="file")
shared_key :: proc "contextless" (d: ^Dom, into: Crypto_Params, shared: []u8, exports: bool, uses: Key_Uses) -> (key: Value, ok: bool) {
	format_check(d, .Raw_Secret, into.algorithm) or_return
	return key_import_raw(d, into, shared, exports, uses)
}

// https://wicg.github.io/webcrypto-modern-algos/#encapsulatedkey-dictionary, and the same with bits
@(private="file")
encapsulated :: proc "contextless" (vm: ^VM, shared, ciphertext: Value) -> (result: Value, ok: bool) {
	js.keep(vm, shared)
	o := js.plain_new(vm)
	(o != nil) or_return
	js.keep(vm, js.object_value(o))
	value_put(vm, o, "ciphertext", ciphertext) or_return
	value_put(vm, o, "sharedKey", shared) or_return
	return js.object_value(o), true
}
