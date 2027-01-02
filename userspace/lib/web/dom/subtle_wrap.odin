package dom

import "lib:crypto/cipher"
import "lib:crypto/secret"
import "lib:web/js"

/*
`wrapKey` and `unwrapKey` of `crypto.subtle`: a key is written and encrypted in one step, or decrypted and read, so that a script
never sees its bytes. https://w3c.github.io/webcrypto/#SubtleCrypto-method-wrapKey
*/

@(private)
subtle_wrap :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, wrap(vm, args))

	wrap :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 4) or_return
		format := format_take(vm, args[0]) or_return
		key := key_given(vm, args[1]) or_return
		wrapping := key_given(vm, args[2]) or_return
		p := params_take(d, args[3], .Wrap) or_return
		key_check(d, wrapping, p.algorithm, .Wrap) or_return
		written := js.keep(vm, key_export(d, format, key) or_return)
		if format == .Jwk {
			js.set_proto(vm, js.as_object(written), nil) or_return // or a `toJSON` of the page would be asked
			text := js.keep(vm, js.json_write(vm, written) or_return)
			s := js.to_string(vm, text) or_return
			written = buffer_from(d, transmute([]u8)(js.string_utf8(vm, s) or_return)) or_return
		}
		defer secret.wipe_bytes(bytes_of(written))
		if p.algorithm != .Aes_Kw {
			return cipher_make(d, p, wrapping, written, .Encrypt)
		}
		k: cipher.Key
		defer secret.wipe(&k)
		kw_key_set(&k, wrapping)
		room: []u8
		result, room = room_new(d, len(bytes_of(written)) + 8) or_return
		return result, cipher.key_wrap(&k, bytes_of(written), room) || throw_dom(d, .Operation, "AES-KW wraps only multiples of 8 bytes, at least 16")
	}
}

// https://w3c.github.io/webcrypto/#SubtleCrypto-method-unwrapKey
@(private)
subtle_unwrap :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	return promised(vm, unwrap(vm, args))

	unwrap :: proc "contextless" (vm: ^VM, args: []Value) -> (result: Value, ok: bool) {
		d := of(vm)
		need(vm, args, 7) or_return
		format := format_take(vm, args[0]) or_return
		data_check(vm, args[1]) or_return
		unwrapping := key_given(vm, args[2]) or_return
		exports := js.to_boolean(args[5])
		uses := uses_take(vm, args[6]) or_return
		p := params_take(d, args[3], .Wrap) or_return
		into := params_take(d, args[4], .Import) or_return
		key_check(d, unwrapping, p.algorithm, .Unwrap) or_return
		opened: Value
		bytes: []u8
		if p.algorithm == .Aes_Kw {
			k: cipher.Key
			defer secret.wipe(&k)
			kw_key_set(&k, unwrapping)
			opened = buffer_from(d, bytes_of(args[1])) or_return
			is_opened: bool
			bytes, is_opened = cipher.key_unwrap(&k, bytes_of(opened))
			if !is_opened {
				return js.UNDEFINED, decrypt_refuse(d)
			}
		} else {
			opened = js.keep(vm, cipher_make(d, p, unwrapping, args[1], .Decrypt) or_return)
			bytes = bytes_of(opened)
		}
		defer secret.wipe_bytes(bytes)
		if format != .Jwk {
			return key_import(d, format, into, js.UNDEFINED, bytes, exports, uses)
		}
		// https://w3c.github.io/webcrypto/#concept-parse-a-jwk
		text := js.keep(vm, text_value(vm, string(bytes)) or_return)
		o, is_json := js.json_read(vm, text)
		if !is_json {
			js.exception_take(vm) or_return // it may quote what was decrypted
			return js.UNDEFINED, key_refuse(d)
		}
		js.keep(vm, o)
		if !js.is_object(o) {
			return js.UNDEFINED, key_refuse(d)
		}
		js.set_proto(vm, js.as_object(o), nil) or_return // or a getter of the page would be called for what is missing, with the key as `this`
		return key_import(d, format, into, o, nil, exports, uses)
	}
}

@(private="file")
kw_key_set :: proc "contextless" (k: ^cipher.Key, key: ^js.Host) {
	raw := bytes_of(slot(key, K_BYTES)^)
	cipher.key_set(k, aes_kind(raw), raw)
}
