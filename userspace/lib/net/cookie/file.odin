#+vet !unused-procedures
package cookie

import "lib:crypto/hash"
import "lib:encoding/ini"
import "lib:fmt"

/*
Cookies in a file, which several windows have open. None of them can write over what another has put there: each knows
what was in the file when it last looked, so it can tell what is new there from what it has deleted itself. Services 65.6
*/

FILE_BYTES_MOST :: COOKIES_MOST * (2 * BYTES_MOST + 256) // more than all of them can take

// One as the file has it
Kept :: struct {
	host, path, name, value: string,
	expires: i64, // 0: when the browser ends, which `browse` passes over
	using traits: Traits,
}

File_Reader :: struct {
	ini:   ini.Reader,
	room:  [BYTES_MOST]u8, // for what is there as hex
	count: int,
}

// All of a file: ini.reader would take none of one that is longer than settings are.
file_reader :: proc "contextless" (text: string) -> File_Reader {
	return {ini = {text = text}}
}

// The next one that is whole. It points into the text and the reader, until the next is read.
file_next :: proc "contextless" (r: ^File_Reader) -> (k: Kept, ok: bool) {
	good := true
	for section, key, value in ini.next(&r.ini) {
		if section != "cookie" {
			continue
		}
		switch key {
		case "host":
			k, good, r.count = {host = value}, true, 0
		case "path":      k.path = value
		case "name":      k.name = value
		case "value":     k.value = value
		case "path_hex":  k.path = hex_read(r, value, &good)
		case "name_hex":  k.name = hex_read(r, value, &good)
		case "value_hex": k.value = hex_read(r, value, &good)
		case "expires":
			seconds, is_number := fmt.parse_u64(value)
			k.expires = i64(seconds)
			good &&= is_number && seconds < 1 << 40
		case "flags": // the last line of each
			if good && k.host != "" && (k.name != "" || k.value != "") {
				k.traits = traits_read(value)
				return k, true
			}
			k = {}
		}
	}
	return {}, false
}

// Writes all, or only those that outlive the browser, and returns how many bytes that takes. `into` has FILE_BYTES_MOST.
file_write :: proc "contextless" (jar: ^Jar, into: []u8, now: i64, with_short := false) -> (count: int) {
	w := ini.Writer{into = into}
	ini.put_comment(&w, "Whoever has these is logged in as you")
	count = w.count
	for &c in jar.cookies {
		if !c.is_there || (c.expires <= now if c.expires != 0 else !with_short) {
			continue
		}
		into[count] = '\n'
		w = {into = into[count + 1:]} // each by itself, as one Writer stops where settings do
		digits: [20]u8
		flags: [4]u8
		ini.put(&w, "cookie", "host", host_of(&c))
		text_put(&w, "path", "path_hex", path_of(&c))
		text_put(&w, "name", "name_hex", name_of(&c))
		text_put(&w, "value", "value_hex", value_of(&c))
		ini.put(&w, "cookie", "expires", fmt.format_u64(&digits, u64(c.expires)))
		ini.put(&w, "cookie", "flags", traits_write(c.traits, &flags))
		count += 1 + w.count
	}
	return
}

// Servers send bytes that are no UTF-8 as well, which a line of text cannot have.
@(private = "file")
text_put :: proc "contextless" (w: ^ini.Writer, key, key_hex, text: string) {
	if ini.put(w, "cookie", key, text) == .None {
		return
	}
	hex: [2 * BYTES_MOST]u8
	for c, i in transmute([]u8)text {
		hex[2 * i], hex[2 * i + 1] = HEX[c >> 4], HEX[c & 15]
	}
	ini.put(w, "cookie", key_hex, string(hex[:2 * len(text)]))
}

@(private = "file", rodata)
HEX := [16]u8{'0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f'}

@(private = "file")
hex_read :: proc "contextless" (r: ^File_Reader, text: string, good: ^bool) -> string {
	from := r.count
	if len(text) % 2 != 0 || len(text) / 2 > len(r.room) - from {
		good^ = false
		return ""
	}
	for i := 0; i < len(text); i += 2 {
		high, low := fmt.hex_digit(text[i]), fmt.hex_digit(text[i + 1])
		if high > 15 || low > 15 {
			good^ = false
			return ""
		}
		r.room[r.count] = high << 4 | low
		r.count += 1
	}
	return string(r.room[from:r.count])
}

// -- With others --

// What was in the file. All zero before it was read.
Seen :: struct {
	marks, new_marks: [COOKIES_MOST]Mark, // the second only while it is read
	count:            int,
}

// Digests, as a site that can choose names must not be able to make one that counts as the cookie of another.
Mark :: struct {
	key:   [32]u8, // which one it is
	state: [32]u8, // and what it says
}

/*
Joins the jar with what the file says now. What only one side has changed since the last time counts, and if both have,
that of the jar, as it is written next. But one that either side has deleted is gone, whatever the other did: it can be a
login after somebody has logged out. True if the file has to be written, so that it says what the jar does.
*/
merge :: proc "contextless" (jar: ^Jar, seen: ^Seen, text: string, now: i64) -> (differs: bool) {
	count := 0
	r := file_reader(text)
	for k in file_next(&r) {
		if k.expires <= now {
			continue
		}
		m := mark(k.host, k.path, k.name, k.value, k.expires, k.traits)
		if at := mark_find(seen.new_marks[:count], m.key); at >= 0 {
			seen.new_marks[at] = m // the last one counts, as for all keys
		} else if count < COOKIES_MOST {
			seen.new_marks[count] = m
			count += 1
		}
	}
	old, new := seen.marks[:seen.count], seen.new_marks[:count]
	for &c in jar.cookies { // first, as it makes room
		if lasts(&c, now) {
			if m := mark_of(&c); mark_find(old, m.key) >= 0 && mark_find(new, m.key) < 0 {
				c.is_there = false
				jar.changes += 1
			}
		}
	}
	r = file_reader(text)
	for k in file_next(&r) {
		m := mark(k.host, k.path, k.name, k.value, k.expires, k.traits)
		if at := mark_find(new, m.key); at < 0 || new[at].state != m.state {
			continue
		}
		was := mark_find(old, m.key)
		ours: ^Cookie
		for &c in jar.cookies {
			if c.is_there && c.host_only == k.host_only && fmt.equal_fold(host_of(&c), k.host) && path_of(&c) == k.path && name_of(&c) == k.name {
				ours = &c
				break
			}
		}
		if ours == nil {
			if was >= 0 {
				continue // deleted here
			}
		} else if state := mark_of(ours).state; was < 0 || state != old[was].state || state == m.state {
			continue // new or changed here, or the same
		}
		put(jar, k.host, k.path, k.name, k.value, k.expires, now, k.traits)
	}
	lasting := 0
	for &c in jar.cookies {
		if lasts(&c, now) {
			m := mark_of(&c)
			at := mark_find(new, m.key)
			differs ||= at < 0 || new[at].state != m.state
			lasting += 1
		}
	}
	copy(seen.marks[:], new)
	seen.count = count
	return differs || lasting != count
}

// After the file was written from the jar.
seen_set :: proc "contextless" (jar: ^Jar, seen: ^Seen, now: i64) {
	seen.count = 0
	for &c in jar.cookies {
		if lasts(&c, now) {
			seen.marks[seen.count] = mark_of(&c)
			seen.count += 1
		}
	}
}

@(private = "file")
lasts :: proc "contextless" (c: ^Cookie, now: i64) -> bool {
	return c.is_there && c.expires > now
}

@(private = "file")
mark_find :: proc "contextless" (marks: []Mark, key: [32]u8) -> int {
	for &m, i in marks {
		if m.key == key {
			return i
		}
	}
	return -1
}

@(private = "file")
mark_of :: proc "contextless" (c: ^Cookie) -> Mark {
	return mark(host_of(c), path_of(c), name_of(c), value_of(c), c.expires, c.traits)
}

// No part has a zero in it, so that can stand between them.
@(private = "file")
mark :: proc "contextless" (host, path, name, value: string, expires: i64, traits: Traits) -> (m: Mark) {
	h: hash.Sha256
	hash.sha256_begin(&h)
	for c in transmute([]u8)host {
		hash.sha256_add(&h, {fmt.lower(c)})
	}
	hash.sha256_add(&h, {0})
	hash.sha256_add(&h, transmute([]u8)path)
	hash.sha256_add(&h, {0})
	hash.sha256_add(&h, transmute([]u8)name)
	hash.sha256_add(&h, {0, u8(traits.host_only)})
	m.key = hash.sha256_end(&h)
	hash.sha256_begin(&h)
	end := transmute([8]u8)expires
	flags: [4]u8
	hash.sha256_add(&h, end[:])
	hash.sha256_add(&h, transmute([]u8)traits_write(traits, &flags))
	hash.sha256_add(&h, {0})
	hash.sha256_add(&h, transmute([]u8)value)
	m.state = hash.sha256_end(&h)
	return
}

// -- Flags --
/*
Letters for a line `flags = `. That a script may know of a cookie is what the file says, and not that it may not: files
from before we kept HttpOnly do not say, and so what is in them stays hidden until its server sets it again.
*/
traits_write :: proc "contextless" (t: Traits, into: ^[4]u8) -> string {
	count := 0
	for flag in ([5]struct {
		on:     bool,
		letter: u8,
	}{{t.host_only, 'h'}, {t.secure, 'e'}, {!t.http_only, 'j'}, {t.same_site == .Strict, 's'}, {t.same_site == .None, 'n'}}) {
		if flag.on {
			into[count] = flag.letter
			count += 1
		}
	}
	return string(into[:count])
}

traits_read :: proc "contextless" (text: string) -> Traits {
	return {
		host_only = index(text, 'h') >= 0,
		secure    = index(text, 'e') >= 0,
		http_only = index(text, 'j') < 0,
		same_site = .None if index(text, 'n') >= 0 else .Strict if index(text, 's') >= 0 else .Lax,
	}
}
