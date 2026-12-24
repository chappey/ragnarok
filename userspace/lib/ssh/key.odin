#+vet !unused-procedures
package lib_ssh

import "lib:crypto/curve"
import "lib:crypto/hash"
import "lib:crypto/secret"

/*
Keys: those that hosts show, the one that a user has, and the files that hold both, as OpenSSH writes them.
https://www.rfc-editor.org/rfc/rfc8709.html
https://www.rfc-editor.org/rfc/rfc5656.html#section-3.1
https://www.rfc-editor.org/rfc/rfc8332.html#section-3
https://github.com/openssh/openssh-portable/blob/master/PROTOCOL.key
*/

Host_Kind :: enum u8 {
	Ed25519,
	Ecdsa_P256,
	Rsa,
}
Host_Kinds :: bit_set[Host_Kind]

// How signatures are called; keys are called the same, but for RSA.
@(private, rodata)
HOST_NAMES := [Host_Kind]string {
	.Ed25519    = "ssh-ed25519",
	.Ecdsa_P256 = "ecdsa-sha2-nistp256",
	.Rsa        = "rsa-sha2-256",
}

@(private, rodata)
KEY_NAMES := [Host_Kind]string {
	.Ed25519    = "ssh-ed25519",
	.Ecdsa_P256 = "ecdsa-sha2-nistp256",
	.Rsa        = "ssh-rsa",
}

host_key_name :: proc "contextless" (kind: Host_Kind) -> string {
	return KEY_NAMES[kind]
}

@(private)
host_signed :: proc "contextless" (kind: Host_Kind, key, signature, message: []u8) -> bool {
	k, s := Reader{rest = key}, Reader{rest = signature}
	if read_text(&k) != KEY_NAMES[kind] || read_text(&s) != HOST_NAMES[kind] {
		return false
	}
	value := read_string(&s)
	digest: [hash.DIGEST_BYTES_MOST]u8
	switch kind {
	case .Ed25519: // https://www.rfc-editor.org/rfc/rfc8709.html#section-6
		public: [32]u8
		mark: [64]u8
		if copy(public[:], read_string(&k)) != 32 || len(k.rest) > 0 || len(value) != 64 {
			return false
		}
		copy(mark[:], value)
		return curve.ed25519_verify(public, mark, message)
	case .Ecdsa_P256: // https://www.rfc-editor.org/rfc/rfc5656.html#section-3.1.2
		digest = hash.digest_of(.Sha256, message)
		if read_text(&k) != "nistp256" {
			return false
		}
		point := read_string(&k)
		numbers := Reader{rest = value}
		r, t := read_string(&numbers), read_string(&numbers)
		return !k.bad && !numbers.bad && curve.ecdsa_verify(.P256, point, digest[:32], r, t)
	case .Rsa: // https://www.rfc-editor.org/rfc/rfc8332.html#section-3
		digest = hash.digest_of(.Sha256, message)
		e, n := read_string(&k), read_string(&k)
		return !k.bad && curve.rsa_verify(n, e, .Sha256, digest[:32], value, pss = false)
	}
	return false
}

// -- Base64. https://www.rfc-editor.org/rfc/rfc4648.html#section-4 --

// Private keys are written like this too, so there is no table here, and no jump because of a letter.
@(private)
base64_letter :: proc "contextless" (value: u32) -> u8 {
	// How far ASCII is from the numbers changes at four places.
	lower, digit := secret.between(value, 26, 63), secret.between(value, 52, 63)
	plus, slash := secret.between(value, 62, 63), secret.between(value, 63, 63)
	return u8(value + 'A' + (lower & 6) - (digit & 75) - (plus & 15) + (slash & 3))
}

// `good` is all ones if it is one of the 64, or else 0.
@(private)
base64_value :: proc "contextless" (letter: u8) -> (value, good: u32) {
	c := u32(letter)
	upper, lower, digit := secret.between(c, 'A', 'Z'), secret.between(c, 'a', 'z'), secret.between(c, '0', '9')
	plus, slash := secret.between(c, '+', '+'), secret.between(c, '/', '/')
	value = upper & (c - 'A') | lower & (c - 'a' + 26) | digit & (c - '0' + 52) | plus & 62 | slash & 63
	return value, upper | lower | digit | plus | slash
}

@(private)
base64_put :: proc "contextless" (w: ^Writer, bytes: []u8, pad := true) {
	for at := 0; at < len(bytes); at += 3 {
		part := bytes[at:min(at + 3, len(bytes))]
		word: u32
		for i in 0 ..< 3 {
			word = word << 8 | (u32(part[i]) if i < len(part) else 0)
		}
		for i in 0 ..< 4 {
			if i <= len(part) {
				put_u8(w, base64_letter(word >> uint(18 - 6 * i) & 63))
			} else if pad {
				put_u8(w, '=')
			}
		}
	}
}

// Skips the ends of lines. Stops at the first other character that does not belong to it.
@(private)
base64_read :: proc "contextless" (text: string, into: []u8) -> (count: int, ok: bool) {
	word: u32
	bits := uint(0)
	for i in 0 ..< len(text) {
		value, good := base64_value(text[i])
		if good == 0 {
			if text[i] == '\r' || text[i] == '\n' {
				continue
			}
			return count, text[i] == '='
		}
		word = word << 6 | value
		bits += 6
		if bits >= 8 {
			bits -= 8
			if count == len(into) {
				return count, false
			}
			into[count] = u8(word >> bits)
			count += 1
		}
	}
	return count, true
}

// As `ssh-keygen -l` shows it.
FINGERPRINT_BYTES :: 7 + 43
fingerprint :: proc "contextless" (key: []u8, into: ^[FINGERPRINT_BYTES]u8) -> string {
	w := Writer{into = into[:]}
	put_bytes(&w, transmute([]u8)string("SHA256:"))
	digest := hash.digest_of(.Sha256, key)
	base64_put(&w, digest[:32], pad = false)
	return string(into[:w.count])
}

// -- known_hosts: lines of `names kind key` --

Known :: enum u8 {
	New, // nothing is known of this host
	Same,
	Changed, // it had another key
}

// `name` is as host_name makes it. Names that others have hashed are not understood, and count as unknown.
host_known :: proc "contextless" (file: string, name: string, key: []u8) -> (known: Known, kinds: Host_Kinds) {
	rest := file
	for len(rest) > 0 {
		line := cut(&rest, '\n')
		revoked := len(line) > 0 && line[0] == '@'
		if revoked {
			if cut(&line, ' ') != "@revoked" {
				continue // of an authority, which we do not know
			}
		}
		if len(line) == 0 || line[0] == '#' || !list_has(cut(&line, ' '), name) {
			continue
		}
		kind_name := cut(&line, ' ')
		for text, kind in KEY_NAMES {
			if text == kind_name && !revoked {
				kinds += {kind}
			}
		}
		bytes: [1024]u8
		count, _ := base64_read(cut(&line, ' '), bytes[:])
		if len(key) > 0 && string(bytes[:count]) == string(key) {
			if revoked {
				return .Changed, kinds
			}
			known = .Same
		} else if known == .New && !revoked {
			known = .Changed
		}
	}
	return
}

@(private)
cut :: proc "contextless" (rest: ^string, at: u8) -> (part: string) {
	end := 0
	for end < len(rest) && rest[end] != at {
		end += 1
	}
	part = rest[:end]
	rest^ = rest[min(end + 1, len(rest)):]
	if at == '\n' && end > 0 && part[end - 1] == '\r' {
		part = part[:end - 1]
	}
	return
}

// `host`, or `[host]:port` if it is not the usual one.
host_name :: proc "contextless" (host: string, port: u16, into: []u8) -> string {
	w := Writer{into = into}
	if port == 22 {
		return host
	}
	put_u8(&w, '[')
	put_bytes(&w, transmute([]u8)host)
	put_bytes(&w, transmute([]u8)string("]:"))
	digits: [5]u8
	at, rest := 5, port
	for at == 5 || rest > 0 {
		at -= 1
		digits[at] = u8(rest % 10) + '0'
		rest /= 10
	}
	put_bytes(&w, digits[at:])
	return "" if w.full else string(into[:w.count])
}

// A line for the file. Empty if it does not fit.
host_line :: proc "contextless" (name: string, kind: Host_Kind, key, into: []u8) -> []u8 {
	w := Writer{into = into}
	put_bytes(&w, transmute([]u8)name)
	put_u8(&w, ' ')
	put_bytes(&w, transmute([]u8)KEY_NAMES[kind])
	put_u8(&w, ' ')
	base64_put(&w, key)
	put_u8(&w, '\n')
	return nil if w.full else into[:w.count]
}

// -- The key of a user --

Key :: struct {
	secret, public: [32]u8,
}

Key_Error :: enum u8 {
	None,
	Not_A_Key,
	Locked, // with a passphrase
	Other_Kind, // than Ed25519
}

key_error_text :: proc "contextless" (error: Key_Error) -> string {
	switch error {
	case .None:
	case .Not_A_Key:  return "That is no private key of OpenSSH"
	case .Locked:     return "That key has a passphrase, which cannot be read here"
	case .Other_Kind: return "Only Ed25519 keys can be used"
	}
	return ""
}

KEY_BLOB_BYTES :: 4 + 11 + 4 + 32

// https://www.rfc-editor.org/rfc/rfc8709.html#section-4
@(private)
key_blob :: proc "contextless" (public: [32]u8, into: ^[KEY_BLOB_BYTES]u8) -> []u8 {
	public := public
	w := Writer{into = into[:]}
	put_text(&w, "ssh-ed25519")
	put_string(&w, public[:])
	return into[:w.count]
}

@(private)
KEY_FIRST :: "-----BEGIN OPENSSH PRIVATE KEY-----"
@(private)
KEY_LAST :: "-----END OPENSSH PRIVATE KEY-----"
@(private)
KEY_MAGIC :: "openssh-key-v1\x00"
KEY_FILE_BYTES_MOST :: 8192 // our choice: more than any of these has

key_read :: proc "contextless" (file: string) -> (key: Key, error: Key_Error) {
	rest := file
	if cut(&rest, '\n') != KEY_FIRST {
		return {}, .Not_A_Key
	}
	bytes: [KEY_FILE_BYTES_MOST]u8
	defer secret.wipe(&bytes)
	count, _ := base64_read(rest, bytes[:]) // up to the dashes
	r := Reader{rest = bytes[:count]}
	if string(read_bytes(&r, len(KEY_MAGIC))) != KEY_MAGIC {
		return {}, .Not_A_Key
	}
	if read_text(&r) != "none" || read_text(&r) != "none" {
		return {}, .Locked
	}
	read_string(&r)
	if read_u32(&r) != 1 {
		return {}, .Not_A_Key
	}
	read_string(&r) // the public one, which is in the other part too
	p := Reader{rest = read_string(&r)}
	if read_u32(&p) != read_u32(&p) || r.bad {
		return {}, .Not_A_Key
	}
	if read_text(&p) != "ssh-ed25519" {
		return {}, .Other_Kind
	}
	public, both := read_string(&p), read_string(&p)
	if p.bad || len(public) != 32 || len(both) != 64 {
		return {}, .Not_A_Key
	}
	copy(key.secret[:], both)
	copy(key.public[:], public)
	if curve.ed25519_public(key.secret) != key.public {
		return {}, .Not_A_Key
	}
	return key, .None
}

key_new :: proc "contextless" (seed: [32]u8) -> Key {
	return {seed, curve.ed25519_public(seed)}
}

// The file with both, without a passphrase. `check` is any number. Empty if it does not fit.
key_write :: proc "contextless" (key: Key, comment: string, check: u32, into: []u8) -> []u8 {
	key := key
	defer secret.wipe(&key)
	blob: [KEY_BLOB_BYTES]u8
	inner: [512]u8
	defer secret.wipe(&inner)
	p := Writer{into = inner[:]}
	put_u32(&p, check)
	put_u32(&p, check)
	put_text(&p, "ssh-ed25519")
	put_string(&p, key.public[:])
	put_u32(&p, 64)
	put_bytes(&p, key.secret[:])
	put_bytes(&p, key.public[:])
	put_text(&p, comment)
	for i := u8(1); p.count % 8 != 0; i += 1 {
		put_u8(&p, i)
	}
	outer: [1024]u8
	defer secret.wipe(&outer)
	o := Writer{into = outer[:]}
	put_bytes(&o, transmute([]u8)string(KEY_MAGIC))
	put_text(&o, "none")
	put_text(&o, "none")
	put_text(&o, "")
	put_u32(&o, 1)
	put_string(&o, key_blob(key.public, &blob))
	put_string(&o, p.into[:p.count])

	w := Writer{into = into}
	put_bytes(&w, transmute([]u8)string(KEY_FIRST + "\n"))
	LINE :: 51 // bytes, 68 letters
	for at := 0; at < o.count; at += LINE {
		base64_put(&w, outer[at:min(at + LINE, o.count)])
		put_u8(&w, '\n')
	}
	put_bytes(&w, transmute([]u8)string(KEY_LAST + "\n"))
	return nil if w.full || p.full || o.full else into[:w.count]
}

// The line that goes into authorized_keys on a server.
key_line :: proc "contextless" (key: Key, comment: string, into: []u8) -> []u8 {
	blob: [KEY_BLOB_BYTES]u8
	w := Writer{into = into}
	put_bytes(&w, transmute([]u8)string("ssh-ed25519 "))
	base64_put(&w, key_blob(key.public, &blob))
	put_u8(&w, ' ')
	put_bytes(&w, transmute([]u8)comment)
	put_u8(&w, '\n')
	return nil if w.full else into[:w.count]
}

key_fingerprint :: proc "contextless" (key: Key, into: ^[FINGERPRINT_BYTES]u8) -> string {
	blob: [KEY_BLOB_BYTES]u8
	return fingerprint(key_blob(key.public, &blob), into)
}
