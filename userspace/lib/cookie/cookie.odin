#+vet !unused-procedures
/*
Cookies: what a server asked to be told again. RFC 6265 (April 2011): reading Set-Cookie (5.2), which requests get them
(5.1, 5.4), and how they are kept (5.3). Where its successor, a draft of December 2025, says otherwise, that counts, as
browsers do what it says. Services 65
https://www.rfc-editor.org/rfc/rfc6265.html
https://www.ietf.org/archive/id/draft-ietf-httpbis-rfc6265bis-22.html

Our choices beyond it: a cookie only goes along with what the page asks of its own host, as the caller says; SameSite
counts as in browsers, where Lax is the usual; and a domain that looks like all of a country's or a kind of site's is
refused, by a rule of thumb instead of the list of public suffixes.
*/
package cookie

import "lib:fmt"
import "lib:time"
import "lib:url"

COOKIES_MOST :: 256 // our choice
HOST_MOST    :: 50 // our choice: of one host
BYTES_MOST   :: PAIR_MOST + 256
PAIR_MOST    :: 4096 // of name and value. https://www.ietf.org/archive/id/draft-ietf-httpbis-rfc6265bis-22.html#section-5.6
VALUE_MOST   :: 1024 // of an attribute; a longer one does not count. The same section
AGE_MOST     :: 400 * 86400 // https://www.ietf.org/archive/id/draft-ietf-httpbis-rfc6265bis-22.html#section-5.5

Same_Site :: enum u8 {
	Lax,
	Strict,
	None,
}

// What a cookie says about itself besides its name and value
Traits :: struct {
	host_only: bool,
	secure:    bool,
	http_only: bool, // no script may know of it
	same_site: Same_Site,
}

Cookie :: struct {
	bytes:      [BYTES_MOST]u8, // host, path, name and value, one behind the other
	host_count, path_count, name_count, value_count: int,
	expires:    i64, // Unix time. 0: until the browser ends
	made:       u64, // rises with each new one
	used:       u64,
	using traits: Traits,
	is_there:   bool,
}

// All of them. Memory that is all zero has none.
Jar :: struct {
	cookies: [COOKIES_MOST]Cookie,
	count:   u64, // rises with every use
	changes: u32, // rises when something changed that outlives the browser
}

host_of :: proc "contextless" (c: ^Cookie) -> string {
	return string(c.bytes[:c.host_count])
}

path_of :: proc "contextless" (c: ^Cookie) -> string {
	return string(c.bytes[c.host_count:][:c.path_count])
}

name_of :: proc "contextless" (c: ^Cookie) -> string {
	return string(c.bytes[c.host_count + c.path_count:][:c.name_count])
}

value_of :: proc "contextless" (c: ^Cookie) -> string {
	return string(c.bytes[c.host_count + c.path_count + c.name_count:][:c.value_count])
}

// What a request is, for SameSite.
Asked :: enum u8 {
	Same_Site, // by a page of the host, or by the user
	Link, // from elsewhere, to look at it
	Other, // from elsewhere, to do something there
}

// Takes the value of one Set-Cookie from the answer of `from`, 5.2 and 5.3. `now` is Unix time.
take :: proc "contextless" (jar: ^Jar, from: url.Url, field: string, now: i64) -> bool {
	return receive(jar, from, field, now, by_script = false)
}

/*
What a script sets as document.cookie on the page `from`: the same, but none that is HttpOnly, nor one in place of such a
one. https://www.ietf.org/archive/id/draft-ietf-httpbis-rfc6265bis-22.html#section-5.7, 15 and 23
*/
script_take :: proc "contextless" (jar: ^Jar, from: url.Url, field: string, now: i64) -> bool {
	return receive(jar, from, field, now, by_script = true)
}

@(private)
receive :: proc "contextless" (jar: ^Jar, from: url.Url, field: string, now: i64, by_script: bool) -> bool {
	pair, rest := cut(field, ';')
	name, value := "", ""
	at := index(pair, '=')
	if at < 0 { // https://www.rfc-editor.org/rfc/rfc6265.html#section-5.2
		return false
	}
	name, value = trim(pair[:at]), trim(pair[at + 1:])
	if name == "" || len(name) + len(value) > PAIR_MOST || !is_plain(field) {
		return false
	}
	domain, path := "", ""
	expires, age := i64(0), i64(0)
	has_age, has_expires := false, false
	traits: Traits
	for rest != "" {
		part: string
		part, rest = cut(rest, ';')
		key, content := trim(part), ""
		if at = index(part, '='); at >= 0 {
			key, content = trim(part[:at]), trim(part[at + 1:])
		}
		if len(content) > VALUE_MOST {
			continue
		}
		switch {
		case fmt.equal_fold(key, "Expires"):
			if t, ok := date_read(content); ok {
				expires, has_expires = clamp(t, 1, now + AGE_MOST), true // 0 is the usual way to delete one, and here it means no date
			}
		case fmt.equal_fold(key, "Max-Age"): // https://www.rfc-editor.org/rfc/rfc6265.html#section-5.2.2
			if n, ok := number_read(content); ok {
				age, has_age = n, true
			}
		case fmt.equal_fold(key, "Domain"):
			domain = content[1:] if content != "" && content[0] == '.' else content
		case fmt.equal_fold(key, "Path"): path = content if content != "" && content[0] == '/' else ""
		case fmt.equal_fold(key, "Secure"): traits.secure = true
		case fmt.equal_fold(key, "HttpOnly"): traits.http_only = true
		case fmt.equal_fold(key, "SameSite"): // https://www.ietf.org/archive/id/draft-ietf-httpbis-rfc6265bis-22.html#section-5.6.7
			traits.same_site = .None if fmt.equal_fold(content, "None") else .Strict if fmt.equal_fold(content, "Strict") else .Lax
		}
	}
	// https://www.rfc-editor.org/rfc/rfc6265.html#section-5.3
	traits.host_only = domain == "" || fmt.equal_fold(domain, from.host)
	if fmt.equal_fold(domain, from.host) && domain != "" && !is_address(domain) && !is_shared(domain) {
		traits.host_only = false
	}
	if domain != "" && (!domain_match(from.host, domain) || (is_shared(domain) && !traits.host_only)) {
		return false
	}
	if traits.secure && !from.secure || traits.same_site == .None && !traits.secure || traits.http_only && by_script {
		return false
	}
	// https://www.ietf.org/archive/id/draft-ietf-httpbis-rfc6265bis-22.html#section-5.4
	if fmt.starts_fold(name, "__Secure-") && !traits.secure || fmt.starts_fold(name, "__Host-") && (!traits.secure || domain != "" || path != "/") {
		return false
	}
	if domain == "" {
		domain = from.host
	}
	if path == "" {
		path = default_path(from.path)
	}
	if !from.secure { // nor may an open line hide a safe one behind another of that name
		for &c in jar.cookies {
			if c.is_there && c.secure && name_of(&c) == name && (domain_match(domain, host_of(&c)) || domain_match(host_of(&c), domain)) && path_match(path, path_of(&c)) {
				return false
			}
		}
	}
	if has_age {
		expires, has_expires = now + age if age > 0 else 1, true
	}
	return put(jar, domain, path, name, value, expires if has_expires else 0, now, traits, by_script)
}

/*
Keeps one, or with a time in the past takes away the one that is there. One for the host alone and one for all of its
domain are two. https://www.ietf.org/archive/id/draft-ietf-httpbis-rfc6265bis-22.html#section-5.7
*/
put :: proc "contextless" (jar: ^Jar, host, path, name, value: string, expires, now: i64, traits: Traits, by_script := false) -> bool {
	if len(host) + len(path) + len(name) + len(value) > BYTES_MOST || host == "" || !is_plain(host) || !is_plain(path) {
		return false
	}
	slot: ^Cookie
	made := u64(0)
	for &c in jar.cookies {
		if !c.is_there || !fmt.equal_fold(host_of(&c), host) || path_of(&c) != path || name_of(&c) != name {
			continue
		}
		if by_script && c.http_only && (c.expires == 0 || c.expires > now) { // our choice: nor beside it, for the host if that was for the domain
			return false
		}
		if c.host_only == traits.host_only {
			slot, made = &c, c.made
		}
	}
	if expires != 0 && expires <= now {
		if slot != nil {
			jar.changes += 1 if slot.expires != 0 else 0
			slot.is_there = false
		}
		return slot != nil
	}
	if slot == nil {
		slot = room_make(jar, host, now, by_script)
		if slot == nil {
			return false
		}
	}
	jar.count += 1
	jar.changes += 1 if expires != 0 || slot.is_there && slot.expires != 0 else 0
	count := copy(slot.bytes[:], host)
	for &c in slot.bytes[:count] {
		c = fmt.lower(c)
	}
	count += copy(slot.bytes[count:], path)
	count += copy(slot.bytes[count:], name)
	copy(slot.bytes[count:], value)
	slot.host_count, slot.path_count, slot.name_count, slot.value_count = len(host), len(path), len(name), len(value)
	slot.expires, slot.traits, slot.is_there = expires, traits, true
	slot.made, slot.used = made if made != 0 else jar.count, jar.count
	return true
}

// A free one, or that of the longest unused: of the same host if that has many, and there first of those that are not
// Secure, else of all. https://www.ietf.org/archive/id/draft-ietf-httpbis-rfc6265bis-22.html#section-5.7, at its end
// Our choice beyond that: a script gets no room from an HttpOnly one, or it could set many to be rid of that. Then nil.
@(private)
room_make :: proc "contextless" (jar: ^Jar, host: string, now: i64, by_script: bool) -> (slot: ^Cookie) {
	free, oldest, own: ^Cookie
	count := 0
	for &c in jar.cookies {
		if c.is_there && c.expires != 0 && c.expires <= now {
			c.is_there = false
		}
		if !c.is_there {
			free = &c
			continue
		}
		can_go := !by_script || !c.http_only
		if can_go && (oldest == nil || c.used < oldest.used) {
			oldest = &c
		}
		if fmt.equal_fold(host_of(&c), host) {
			count += 1
			if !can_go {
				continue
			}
			if own == nil || !c.secure && own.secure || c.secure == own.secure && c.used < own.used {
				own = &c
			}
		}
	}
	return own if count >= HOST_MOST else free if free != nil else oldest
}

// The value of the field Cookie for a request, "" for none. https://www.rfc-editor.org/rfc/rfc6265.html#section-5.4
header :: proc "contextless" (jar: ^Jar, to: url.Url, asked: Asked, now: i64, into: []u8) -> string {
	return retrieve(jar, to, asked, now, into, by_script = false)
}

// What a script on the page `at` reads as document.cookie, which has none that is HttpOnly.
// https://www.ietf.org/archive/id/draft-ietf-httpbis-rfc6265bis-22.html#section-5.8.3
script_header :: proc "contextless" (jar: ^Jar, at: url.Url, now: i64, into: []u8) -> string {
	return retrieve(jar, at, .Same_Site, now, into, by_script = true)
}

@(private)
retrieve :: proc "contextless" (jar: ^Jar, to: url.Url, asked: Asked, now: i64, into: []u8, by_script: bool) -> string {
	taken: bit_set[0 ..< 128; u128]
	taken_more: bit_set[0 ..< 128; u128]
	#assert(COOKIES_MOST == 256)
	count := 0
	for {
		// The one with the longest path that is not in it yet, and of those the first that was made
		best := -1
		for &c, i in jar.cookies {
			if (i < 128 && i in taken) || (i >= 128 && i - 128 in taken_more) || by_script && c.http_only || !fits(&c, to, asked, now) {
				continue
			}
			if best < 0 || c.path_count > jar.cookies[best].path_count || c.path_count == jar.cookies[best].path_count && c.made < jar.cookies[best].made {
				best = i
			}
		}
		if best < 0 {
			return string(into[:count])
		}
		if best < 128 {
			taken += {best}
		} else {
			taken_more += {best - 128}
		}
		c := &jar.cookies[best]
		if count + c.name_count + c.value_count + 3 > len(into) {
			continue
		}
		jar.count += 1
		c.used = jar.count
		for part in ([4]string{"; " if count > 0 else "", name_of(c), "=", value_of(c)}) {
			count += copy(into[count:], part)
		}
	}
}

@(private)
fits :: proc "contextless" (c: ^Cookie, to: url.Url, asked: Asked, now: i64) -> bool {
	if !c.is_there || c.expires != 0 && c.expires <= now || c.secure && !to.secure {
		return false
	}
	switch asked {
	case .Same_Site:
	case .Link:
		if c.same_site == .Strict {
			return false
		}
	case .Other:
		if c.same_site != .None {
			return false
		}
	}
	host := host_of(c)
	return (fmt.equal_fold(to.host, host) if c.host_only else domain_match(to.host, host)) && path_match(to.path, path_of(c))
}

// Forgets all, or only those of a host.
clear :: proc "contextless" (jar: ^Jar) {
	for &c in jar.cookies {
		c.is_there = false
	}
	jar.changes += 1
}

// -- In a file --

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

// -- Who matches whom --

// https://www.rfc-editor.org/rfc/rfc6265.html#section-5.1.3
domain_match :: proc "contextless" (host, domain: string) -> bool {
	if fmt.equal_fold(host, domain) {
		return true
	}
	return domain != "" && len(host) > len(domain) && fmt.ends_fold(host, domain) && host[len(host) - len(domain) - 1] == '.' && !is_address(host)
}

// https://www.rfc-editor.org/rfc/rfc6265.html#section-5.1.4
path_match :: proc "contextless" (target, path: string) -> bool {
	asked, _ := cut(target, '?')
	if asked == "" || asked[0] != '/' {
		asked = "/"
	}
	if len(asked) < len(path) || asked[:len(path)] != path {
		return false
	}
	return len(asked) == len(path) || path == "" || path[len(path) - 1] == '/' || asked[len(path)] == '/'
}

@(private)
default_path :: proc "contextless" (asked: string) -> string {
	path, _ := cut(asked, '?')
	if path == "" || path[0] != '/' {
		return "/"
	}
	for i := len(path) - 1; i > 0; i -= 1 {
		if path[i] == '/' {
			return path[:i]
		}
	}
	return "/"
}

// Whether two hosts are of one site: the same but for what is in front of the last two names, or three where the
// second is short, as in co.uk. A rule of thumb.
same_site :: proc "contextless" (a, b: string) -> bool {
	if fmt.equal_fold(a, b) {
		return true
	}
	x, y := site_of(a), site_of(b)
	return x != "" && fmt.equal_fold(x, y)
}

@(private)
site_of :: proc "contextless" (host: string) -> string {
	if is_address(host) {
		return ""
	}
	for i := len(host) - 1; i >= 0; i -= 1 {
		if i == 0 || host[i - 1] == '.' {
			if part := host[i:]; index(part, '.') >= 0 && !is_shared(part) {
				return part
			}
		}
	}
	return ""
}

// Whether many different sites end like that: com, co.uk, com.au
@(private)
is_shared :: proc "contextless" (domain: string) -> bool {
	domain := domain
	if domain != "" && domain[len(domain) - 1] == '.' { // the root, which ends every name
		domain = domain[:len(domain) - 1]
	}
	dot := index(domain, '.')
	if dot < 0 {
		return true
	}
	rest := domain[dot + 1:]
	if index(rest, '.') >= 0 || len(rest) != 2 || dot > 4 {
		return false
	}
	for known in ([?]string{"co", "com", "net", "org", "gov", "edu", "ac", "or", "ne", "go", "gob", "nom", "mil", "sch", "ltd", "plc", "me", "id", "web", "ad", "in", "info"}) {
		if fmt.equal_fold(domain[:dot], known) {
			return true
		}
	}
	return false
}

@(private)
is_address :: proc "contextless" (host: string) -> bool {
	if index(host, ':') >= 0 {
		return true
	}
	for c in transmute([]u8)host {
		if (c < '0' || c > '9') && c != '.' {
			return false
		}
	}
	return true
}

// -- Reading --

// Dates in all the ways that servers write them. https://www.rfc-editor.org/rfc/rfc6265.html#section-5.1.1
date_read :: proc "contextless" (text: string) -> (unix: i64, ok: bool) {
	has_time, has_day, has_month, has_year := false, false, false, false
	hour, minute, second, day, month, year: int
	for at := 0; at < len(text); {
		for at < len(text) && is_delimiter(text[at]) {
			at += 1
		}
		from := at
		for at < len(text) && !is_delimiter(text[at]) {
			at += 1
		}
		token := text[from:at]
		if token == "" {
			break
		}
		if !has_time {
			if h, m, s, is_time := time_read(token); is_time {
				hour, minute, second, has_time = h, m, s, true
				continue
			}
		}
		number, digits := digits_read(token)
		if !has_day && digits >= 1 && digits <= 2 {
			day, has_day = number, true
			continue
		}
		if !has_month && len(token) >= 3 {
			names := "janfebmaraprmayjunjulaugsepoctnovdec"
			for i in 0 ..< 12 {
				if fmt.equal_fold(token[:3], names[i * 3:][:3]) {
					month, has_month = i + 1, true
				}
			}
			if has_month {
				continue
			}
		}
		if !has_year && digits >= 2 && digits <= 4 {
			year, has_year = number, true
		}
	}
	if year >= 70 && year <= 99 {
		year += 1900
	} else if year >= 0 && year <= 69 {
		year += 2000
	}
	if !has_time || !has_day || !has_month || !has_year || day < 1 || day > 31 || year < 1601 || hour > 23 || minute > 59 || second > 59 {
		return
	}
	if year < 1970 {
		return 1, true // long ago is all that matters
	}
	if u32(day) > time.days_in_month(u32(year), u32(month)) {
		return
	}
	return time.unix_from_date(u32(year), u32(month), u32(day), u32(hour), u32(minute), u32(second)), true
}

@(private)
time_read :: proc "contextless" (token: string) -> (hour, minute, second: int, ok: bool) {
	rest := token
	parts: [3]int
	for &part, i in parts {
		number, digits := digits_read(rest)
		if digits < 1 || digits > 2 {
			return
		}
		part = number
		rest = rest[digits:]
		if i < 2 {
			if rest == "" || rest[0] != ':' {
				return
			}
			rest = rest[1:]
		}
	}
	return parts[0], parts[1], parts[2], true
}

// The digits at the start, up to four of them; more make it no number at all.
@(private)
digits_read :: proc "contextless" (text: string) -> (number, digits: int) {
	for digits < len(text) && text[digits] >= '0' && text[digits] <= '9' {
		if digits == 4 {
			return 0, 5
		}
		number = number * 10 + int(text[digits] - '0')
		digits += 1
	}
	return
}

@(private)
is_delimiter :: proc "contextless" (c: u8) -> bool {
	switch c {
	case 0x09, 0x20 ..= 0x2F, 0x3B ..= 0x40, 0x5B ..= 0x60, 0x7B ..= 0x7E: return true
	}
	return false
}

@(private)
number_read :: proc "contextless" (text: string) -> (value: i64, ok: bool) {
	digits := text[1:] if text != "" && text[0] == '-' else text
	for c in transmute([]u8)digits {
		if c < '0' || c > '9' {
			return
		}
		value = min(value * 10 + i64(c - '0'), AGE_MOST)
	}
	return -value if len(digits) != len(text) else value, digits != ""
}

@(private)
cut :: proc "contextless" (text: string, at: u8) -> (first, rest: string) {
	if i := index(text, at); i >= 0 {
		return text[:i], text[i + 1:]
	}
	return text, ""
}

@(private)
index :: proc "contextless" (text: string, wanted: u8) -> int {
	for c, i in transmute([]u8)text {
		if c == wanted {
			return i
		}
	}
	return -1
}

@(private)
trim :: proc "contextless" (text: string) -> string {
	first, end := 0, len(text)
	for first < end && (text[first] == ' ' || text[first] == '\t') {
		first += 1
	}
	for end > first && (text[end - 1] == ' ' || text[end - 1] == '\t') {
		end -= 1
	}
	return text[first:end]
}

@(private)
is_plain :: proc "contextless" (text: string) -> bool {
	for c in transmute([]u8)text {
		if c < ' ' && c != '\t' || c == 0x7F {
			return false
		}
	}
	return true
}
