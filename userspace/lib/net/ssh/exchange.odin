package lib_ssh

import "lib:crypto/curve"
import "lib:crypto/hash"
import "lib:crypto/secret"

// What `stack_wipe` has to reach below the steps of an exchange: its secrets, and the keys that come of them
@(private)
STACK_BYTES :: 8192

/*
The exchange of keys, at the start and whenever either side wants new ones.
https://www.rfc-editor.org/rfc/rfc4253.html#section-7
https://www.rfc-editor.org/rfc/rfc8731.html#section-3
*/

VERSION :: "SSH-2.0-Ragnarok" // https://www.rfc-editor.org/rfc/rfc4253.html#section-4.2

@(private)
KEX_NAMES :: "curve25519-sha256,curve25519-sha256@libssh.org"
// Those of OpenSSH, and what the standard will call them.
// https://datatracker.ietf.org/doc/html/draft-ietf-sshm-strict-kex-03#section-3.1
@(private)
STRICT_NAMES :: ",kex-strict-c,kex-strict-c-v00@openssh.com"
@(private)
CIPHER_NAMES :: "chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com"
// Never used, as all three ciphers check themselves, but a list has to be there.
@(private)
MAC_NAMES :: "hmac-sha2-256-etm@openssh.com,hmac-sha2-256"

@(private)
GREETING_LINES_MOST :: 64 // our choice: that a server may send before its version
@(private)
LINE_BYTES_MOST     :: 1024 // our choice; its version has at most 255

// https://www.rfc-editor.org/rfc/rfc4253.html#section-4.2
@(private)
version_take :: proc "contextless" (c: ^Client) -> bool {
	for {
		data := c.input[c.from:c.to]
		end := 0
		for end < len(data) && data[end] != '\n' {
			end += 1
		}
		if end == len(data) || end > LINE_BYTES_MOST {
			if end > LINE_BYTES_MOST {
				c.error = .Not_Ssh
			}
			return false
		}
		c.from += end + 1
		line := data[:end]
		if end > 0 && line[end - 1] == '\r' {
			line = line[:end - 1]
		}
		if len(line) < 4 || string(line[:4]) != "SSH-" {
			c.taken += 1 // counts lines, as long as there is no channel
			if c.taken > GREETING_LINES_MOST {
				c.error = .Not_Ssh
				return false
			}
			continue
		}
		if len(line) < 8 || len(line) > 255 || (string(line[:8]) != "SSH-2.0-" && (len(line) < 9 || string(line[:9]) != "SSH-1.99-")) {
			c.error = .Not_Ssh
			return false
		}
		c.taken = 0
		hash_string(&c.exchange, transmute([]u8)string(VERSION))
		hash_string(&c.exchange, line)
		c.phase = .Exchange
		kex_ask(c)
		return c.error == .None
	}
}

@(private)
hash_string :: proc "contextless" (h: ^hash.Sha256, bytes: []u8) {
	count: [4]u8
	u32_store(count[:], u32(len(bytes)))
	hash.sha256_add(h, count[:])
	hash.sha256_add(h, bytes)
}

// Sends our KEXINIT. https://www.rfc-editor.org/rfc/rfc4253.html#section-7.1
@(private)
kex_ask :: proc "contextless" (c: ^Client) {
	if c.keyed {
		c.exchange = c.greeting
	} else {
		c.greeting = c.exchange
	}
	w := message_begin(c, .Kexinit)
	cookie: [16]u8
	c.random(c.user_ptr, cookie[:])
	put_bytes(&w, cookie[:])
	put_text(&w, KEX_NAMES if c.keyed else KEX_NAMES + STRICT_NAMES)
	names: [128]u8
	put_text(&w, host_names(c, names[:]))
	for _ in 0 ..< 2 {
		put_text(&w, CIPHER_NAMES)
	}
	for _ in 0 ..< 2 {
		put_text(&w, MAC_NAMES)
	}
	for _ in 0 ..< 2 {
		put_text(&w, "none") // compression
	}
	for _ in 0 ..< 2 {
		put_text(&w, "") // languages
	}
	put_u8(&w, 0) // no guess follows
	put_u32(&w, 0)
	if !w.full {
		hash_string(&c.exchange, w.into[:w.count])
	}
	message_end(c, &w)
	c.kex = .Asked
}

// The kinds that are known of this host come first, so that it shows a key that we can compare.
@(private)
host_names :: proc "contextless" (c: ^Client, into: []u8) -> string {
	w := Writer{into = into}
	for known in ([2]bool{true, false}) {
		for name, kind in HOST_NAMES {
			if (kind in c.kinds) == known {
				if w.count > 0 {
					put_u8(&w, ',')
				}
				put_bytes(&w, transmute([]u8)name)
			}
		}
	}
	return string(w.into[:w.count])
}

@(private)
kexinit_take :: #force_no_inline proc "contextless" (c: ^Client, payload: []u8) {
	if c.kex == .None && c.keyed {
		kex_ask(c)
	}
	if c.kex != .Asked {
		c.error = .Out_Of_Turn
		return
	}
	hash_string(&c.exchange, payload)
	r := Reader{rest = payload[1:]}
	read_bytes(&r, 16)
	kexes, hosts := read_text(&r), read_text(&r)
	out, into := read_text(&r), read_text(&r)
	for _ in 0 ..< 2 {
		read_text(&r) // MACs, which only count with other ciphers
	}
	none_out, none_in := read_text(&r), read_text(&r)
	for _ in 0 ..< 2 {
		read_text(&r)
	}
	guessed := read_u8(&r) != 0
	if r.bad {
		c.error = .Malformed
		return
	}
	names: [128]u8
	ours := host_names(c, names[:])
	host := list_choose(ours, hosts)
	c.ciphers = {cipher_named(list_choose(CIPHER_NAMES, out)), cipher_named(list_choose(CIPHER_NAMES, into))}
	if list_choose(KEX_NAMES, kexes) == "" || host == "" || c.ciphers[0] == .None || c.ciphers[1] == .None ||
	   !list_has(none_out, "none") || !list_has(none_in, "none") {
		c.error = .Nothing_In_Common
		return
	}
	for name, kind in HOST_NAMES {
		if name == host {
			c.host_kind = kind
		}
	}
	if !c.keyed {
		c.strict = list_has(kexes, "kex-strict-s") || list_has(kexes, "kex-strict-s-v00@openssh.com")
		// https://datatracker.ietf.org/doc/html/draft-ietf-sshm-strict-kex-03#section-3.2
		if c.strict && c.receiving.sequence != 1 {
			c.error = .Out_Of_Turn
			return
		}
	}
	// https://www.rfc-editor.org/rfc/rfc4253.html#section-7: their guess was right if both first names are ours
	first_kex, first_host := kexes, hosts
	ours_kex, ours_host: string = KEX_NAMES, ours
	c.skip = guessed && (list_next(&first_kex) != list_next(&ours_kex) || list_next(&first_host) != list_next(&ours_host))

	// https://www.rfc-editor.org/rfc/rfc5656.html#section-4
	c.random(c.user_ptr, c.secret[:])
	w := message_begin(c, .Kex_Ecdh_Init)
	public := curve.x25519_public(c.secret)
	put_string(&w, public[:])
	message_end(c, &w)
	c.kex = .Waiting
}

@(private)
cipher_named :: proc "contextless" (name: string) -> Cipher {
	switch name {
	case "chacha20-poly1305@openssh.com": return .Chacha
	case "aes256-gcm@openssh.com":        return .Aes_256
	case "aes128-gcm@openssh.com":        return .Aes_128
	}
	return .None
}

// Their public value and key, and the proof that both are theirs.
@(private)
reply_take :: #force_no_inline proc "contextless" (c: ^Client, r: ^Reader) -> (event: Event) {
	if c.kex != .Waiting {
		c.error = .Out_Of_Turn
		return
	}
	key, theirs, signature := read_string(r), read_string(r), read_string(r)
	if r.bad || len(key) > len(c.host_key) {
		c.error = .Malformed
		return
	}
	point: [32]u8
	shared: [32]u8
	defer secret.wipe(&shared)
	ok := len(theirs) == 32
	if ok {
		copy(point[:], theirs)
		shared, ok = curve.x25519(c.secret, point)
	}
	if !ok {
		c.error = .Bad_Exchange
		return
	}
	// An mpint: no zeroes in front, but one if it would look negative. So the time tells how many there are, which no code
	// can help, as they are not hashed either. It is of no use to anybody, as c.secret makes only this one.
	// https://www.rfc-editor.org/rfc/rfc8731.html#section-3.1
	from := 0
	for from < 32 && shared[from] == 0 {
		from += 1
	}
	w := Writer{into = c.shared[:]}
	more := 1 if shared[from] >= 0x80 else 0 // it is not all zeroes
	put_u32(&w, u32(32 - from + more))
	if more == 1 {
		put_u8(&w, 0)
	}
	put_bytes(&w, shared[from:])
	c.shared_count = w.count

	// https://www.rfc-editor.org/rfc/rfc5656.html#section-4
	public := curve.x25519_public(c.secret)
	secret.wipe(&c.secret)
	hash_string(&c.exchange, key)
	hash_string(&c.exchange, public[:])
	hash_string(&c.exchange, theirs)
	hash.sha256_add(&c.exchange, c.shared[:c.shared_count])
	c.digest = hash.sha256_end(&c.exchange)
	if !host_signed(c.host_kind, key, signature, c.digest[:]) {
		c.error = .Bad_Signature
		return
	}
	if !c.keyed {
		c.host_key_count = copy(c.host_key[:], key)
		c.session = c.digest
		c.kex = .Showing
		return {kind = .Host_Key}
	}
	if string(key) != string(c.host_key[:c.host_key_count]) {
		c.error = .Other_Key
		return
	}
	newkeys_send(c)
	return
}

// The answer to .Host_Key. Whoever does not want the key ends it all instead.
host_accept :: proc "contextless" (c: ^Client) {
	if c.kex == .Showing {
		newkeys_send(c)
	}
}

// https://www.rfc-editor.org/rfc/rfc4253.html#section-7.3
@(private)
newkeys_send :: proc "contextless" (c: ^Client) {
	w := message_begin(c, .Newkeys)
	message_end(c, &w)
	keys_take(c, &c.sending, c.ciphers[0], 'A', 'C')
	secret.stack_wipe(STACK_BYTES)
	c.kex = .Changing
	later_send(c)
}

@(private)
newkeys_take :: #force_no_inline proc "contextless" (c: ^Client) {
	if c.kex != .Changing {
		c.error = .Out_Of_Turn
		return
	}
	keys_take(c, &c.receiving, c.ciphers[1], 'B', 'D')
	secret.wipe(&c.shared)
	secret.wipe(&c.digest)
	c.kex = .None
	if !c.keyed {
		c.keyed = true
		c.phase = .Service
		w := message_begin(c, .Service_Request) // https://www.rfc-editor.org/rfc/rfc4253.html#section-10
		put_text(&w, "ssh-userauth")
		message_end(c, &w)
	}
}

// https://www.rfc-editor.org/rfc/rfc4253.html#section-7.2
@(private)
keys_take :: #force_no_inline proc "contextless" (c: ^Client, d: ^Direction, kind: Cipher, nonce_letter, key_letter: u8) {
	derive :: proc "contextless" (c: ^Client, letter: u8) -> (out: [64]u8) {
		h: hash.Sha256
		hash.sha256_begin(&h)
		hash.sha256_add(&h, c.shared[:c.shared_count])
		hash.sha256_add(&h, c.digest[:])
		more := h
		hash.sha256_add(&h, {letter})
		hash.sha256_add(&h, c.session[:])
		first := hash.sha256_end(&h)
		defer secret.wipe(&first)
		hash.sha256_add(&more, first[:])
		second := hash.sha256_end(&more)
		defer secret.wipe(&second)
		copy(out[:], first[:])
		copy(out[32:], second[:])
		return
	}
	key, nonce := derive(c, key_letter), derive(c, nonce_letter)
	defer secret.wipe(&key)
	defer secret.wipe(&nonce)
	direction_set(d, kind, key[:key_bytes(kind)], nonce[:12])
	if c.strict { // https://datatracker.ietf.org/doc/html/draft-ietf-sshm-strict-kex-03#section-3.3
		d.sequence = 0
	}
}
