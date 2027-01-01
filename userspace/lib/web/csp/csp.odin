#+vet !unused-procedures
/*
Which scripts a page may have by what its server says: `script-src` and what stands in for it in a Content-Security-Policy. The same for
a style that is a module, by `style-src`.
Content Security Policy Level 3 (draft): https://www.w3.org/TR/CSP3/

What cannot be read allows nothing. Left out: every other kind of part, `report-uri` and what is only to be reported, and
`integrity` as a reason to allow a script.
*/
package csp

import "lib:crypto/hash"
import "lib:encoding/base64"
import "lib:encoding/hex"
import "lib:net/url"
import "lib:strconv"
import "lib:strings"

Kind :: enum u8 {
	Inline, // the text of a <script>
	Handler, // an attribute like `onclick`
	Link, // `javascript:`
	Address, // of a <script src>
	Eval, // text that a script has made itself, whatever it is: `eval` and `new Function`
	Connect, // the address that a script asks for something, as with `fetch`
	Worker, // the address of the script of a worker
	Media, // the address of the file of an <audio>, <video> or <track>
	Frame, // the address of the page in an <iframe>
	Style, // the text of a <style type=module>. No other style is asked for
}

Ask :: struct {
	kind:      Kind,
	page:      string, // the address that the policy came from
	text:      string, // what would run, for all but Address
	address:   string, // only for that, for Connect, Worker, Media and Frame, whole. That of a WebSocket with http or https
	nonce:     string, // of the element, or ""
	by_parser: bool, // the element stands in the page as it was sent, and no script has put it there
	moved:     bool, // the server of the script has sent us on to `address`
}

/*
Whether all policies in `text` allow that. In a header several are apart by commas, and several headers can be put together
that way. `in_page`: it is from a <meta>, which is one policy and cannot say all that a header can.
https://www.w3.org/TR/CSP3/#parse-response-csp https://www.w3.org/TR/CSP3/#script-src
*/
allows :: proc "contextless" (text: string, ask: Ask, in_page := false) -> bool {
	rest := text
	for rest != "" {
		policy := rest
		if in_page {
			rest = ""
		} else {
			policy = cut(&rest, ',')
		}
		if !allows_one(policy, ask, in_page) {
			return false
		}
	}
	return true
}

/*
Copies what `allows` reads of the policies in a header, and leaves out the rest: gemini.google.com says in 9 KiB where its
pictures may come from. Not ok if there is no room for all of it.
*/
needed :: proc "contextless" (into: []u8, text: string) -> (count: int, ok: bool) {
	put :: proc "contextless" (into: []u8, count: ^int, text: string, end: u8) -> bool {
		if count^ + len(text) + 1 > len(into) {
			return false
		}
		count^ += copy(into[count^:], text)
		into[count^] = end
		count^ += 1
		return true
	}
	for rest := text; rest != ""; {
		for policy := cut(&rest, ','); policy != ""; {
			rule := cut(&policy, ';')
			after := rule
			name := word_next(&after)
			if strings.starts_fold(name, "script-src") || strings.starts_fold(name, "style-src") || strings.equal_fold(name, "default-src") || strings.equal_fold(name, "connect-src") || strings.equal_fold(name, "media-src") || strings.equal_fold(name, "frame-src") || strings.equal_fold(name, "worker-src") || strings.equal_fold(name, "child-src") || strings.equal_fold(name, "sandbox") {
				put(into, &count, rule, ';') or_return
			}
		}
		put(into, &count, "", ',') or_return
	}
	return count, true
}

/*
Whether a file is the one that a page means, by what stands in `integrity`: digests of it, of which those of the strongest
kind count. True if there is none that can be read, as the page is right in all else then.
https://www.w3.org/TR/SRI/#does-response-match-metadatalist
*/
is_intact :: proc "contextless" (integrity: string, data: []u8) -> bool {
	best, has := hash.Kind.Sha256, false
	quoted: [160]u8 // as it would stand in a policy
	read :: proc "contextless" (word: string, quoted: ^[160]u8) -> (kind: hash.Kind, digest: string, ok: bool) {
		word := word
		for i in 0 ..< len(word) { // options, of which there are none yet
			if word[i] == '?' {
				word = word[:i]
				break
			}
		}
		if len(word) + 2 > len(quoted) {
			return
		}
		quoted[0] = '\''
		count := 1 + copy(quoted[1:], word)
		quoted[count] = '\''
		return hash_read(string(quoted[:count + 1]))
	}
	for pass in 0 ..< 2 {
		digest: [hash.DIGEST_BYTES_MOST]u8
		if pass == 1 {
			has or_break
			digest = hash.digest_of(best, data)
		}
		rest := integrity
		for word := word_next(&rest); word != ""; word = word_next(&rest) {
			kind, wanted := read(word, &quoted) or_continue
			if pass == 0 {
				best, has = max(best, kind), true
			} else if kind == best && is_digest(wanted, digest[:hash.digest_bytes(kind)]) {
				return true
			}
		}
	}
	return !has
}

@(private)
allows_one :: proc "contextless" (policy: string, ask: Ask, in_page: bool) -> bool {
	names := [4]string{"script-src-attr" if ask.kind == .Handler else "script-src-elem", "script-src", "default-src", "default-src"}
	if ask.kind == .Connect { // https://www.w3.org/TR/CSP3/#directive-connect-src
		names = {"connect-src", "default-src", "default-src", "default-src"}
	}
	if ask.kind == .Worker { // https://www.w3.org/TR/CSP3/#directive-worker-src
		names = {"worker-src", "child-src", "script-src", "default-src"}
	}
	if ask.kind == .Media { // https://www.w3.org/TR/CSP3/#directive-media-src
		names = {"media-src", "default-src", "default-src", "default-src"}
	}
	if ask.kind == .Frame { // https://www.w3.org/TR/CSP3/#directive-frame-src
		names = {"frame-src", "child-src", "default-src", "default-src"}
	}
	if ask.kind == .Style { // https://www.w3.org/TR/CSP3/#directive-style-src-elem
		names = {"style-src-elem", "style-src", "default-src", "default-src"}
	}
	list, has := "", false
	best := len(names)
	rest := policy
	for rest != "" {
		words := cut(&rest, ';')
		name := word_next(&words)
		// https://html.spec.whatwg.org/multipage/browsers.html#attr-iframe-sandbox-allow-scripts
		if !in_page && strings.equal_fold(name, "sandbox") && !has_word(words, "allow-scripts") {
			return false
		}
		for one, i in names {
			if i == 0 && ask.kind == .Eval { // https://www.w3.org/TR/CSP3/#can-compile-strings
				continue
			}
			if i < best && strings.equal_fold(name, one) { // of two with one name the first counts, as `i` is no less then
				list, has, best = words, true, i
			}
		}
	}
	if !has {
		return true
	}
	#partial switch ask.kind {
	case .Address: return allows_address(list, ask)
	case .Eval:    return has_word(list, "'unsafe-eval'")
	case .Connect, .Media, .Frame: return is_listed(list, ask)
	case .Worker:  return allows_address(list, ask) if best == 2 else is_listed(list, ask)
	}
	return allows_text(list, ask)
}

// https://www.w3.org/TR/CSP3/#match-element-to-source-list
@(private)
allows_text :: proc "contextless" (list: string, ask: Ask) -> bool {
	all, is_strict := false, false
	rest := list
	for word := word_next(&rest); word != ""; word = word_next(&rest) {
		_, _, is_hash := hash_read(word)
		is_strict ||= is_hash || is_nonce(word) || ask.kind != .Style && strings.equal_fold(word, "'strict-dynamic'")
		all ||= strings.equal_fold(word, "'unsafe-inline'")
	}
	if all && !is_strict {
		return true
	}
	if (ask.kind == .Inline || ask.kind == .Style) && has_nonce(list, ask.nonce) {
		return true
	}
	if ask.kind != .Inline && ask.kind != .Style && !has_word(list, "'unsafe-hashes'") {
		return false
	}
	digests: [hash.Kind][hash.DIGEST_BYTES_MOST]u8
	known: bit_set[hash.Kind]
	rest = list
	for word := word_next(&rest); word != ""; word = word_next(&rest) {
		kind, wanted := hash_read(word) or_continue
		if kind not_in known {
			digests[kind] = hash.digest_of(kind, transmute([]u8)ask.text)
			known += {kind}
		}
		if is_digest(wanted, digests[kind][:hash.digest_bytes(kind)]) {
			return true
		}
	}
	return false
}

// https://www.w3.org/TR/CSP3/#script-pre-request
@(private)
allows_address :: proc "contextless" (list: string, ask: Ask) -> bool {
	if has_nonce(list, ask.nonce) {
		return true
	}
	if has_word(list, "'strict-dynamic'") {
		return !ask.by_parser
	}
	return is_listed(list, ask)
}

@(private)
is_listed :: proc "contextless" (list: string, ask: Ask) -> bool {
	rest := list
	for word := word_next(&rest); word != ""; word = word_next(&rest) {
		if fits(word, ask) {
			return true
		}
	}
	return false
}

// https://www.w3.org/TR/CSP3/#match-url-to-source-expression
@(private)
fits :: proc "contextless" (word: string, ask: Ask) -> bool {
	if url.is_data(ask.address) { // which not even * allows
		return strings.equal_fold(word, "data:")
	}
	if strings.starts_fold(ask.address, "blob:") {
		return strings.equal_fold(word, "blob:")
	}
	to, is_web := url.parse(ask.address)
	from, _ := url.parse(ask.page)
	if !is_web || !strings.starts_fold(ask.address, "http") {
		return false
	}
	if word == "*" {
		return true
	}
	if strings.equal_fold(word, "'self'") {
		usual := from.port == (443 if from.secure else 80) && to.port == (443 if to.secure else 80)
		return strings.equal_fold(from.host, to.host) && (from.port == to.port || usual) && (to.secure || !from.secure)
	}
	if word[0] == '\'' {
		return false
	}
	// Whoever allows http allows https with it, and ws and wss mean the same, as a WebSocket is asked for at such an address:
	// https://www.w3.org/TR/CSP3/#match-schemes https://websockets.spec.whatwg.org/#concept-websocket-establish
	rest, secure := word, from.secure
	scheme := word[:max(find(word, ":"), 0)]
	needs, is_ours := scheme_known(scheme)
	if is_ours && len(word) == len(scheme) + 1 {
		return to.secure || !needs
	}
	if at := find(word, "://"); at >= 0 {
		if !is_ours {
			return false
		}
		rest, secure = word[at + 3:], needs
	}
	if secure && !to.secure {
		return false
	}
	path := ""
	if at := find(rest, "/"); at >= 0 {
		rest, path = rest[:at], rest[at:]
	}
	port := ""
	if at := find(rest, ":"); at >= 0 {
		rest, port = rest[:at], rest[at + 1:]
	}
	if !host_fits(rest, to.host) || !port_fits(port, to) {
		return false
	}
	if path == "" || path == "/" || ask.moved { // or a page could learn where it leads
		return true
	}
	whole := to.path
	if at := find(whole, "?"); at >= 0 {
		whole = whole[:at]
	}
	return path_fits(path, whole)
}

@(private)
scheme_known :: proc "contextless" (scheme: string) -> (secure, ok: bool) {
	secure = strings.equal_fold(scheme, "https") || strings.equal_fold(scheme, "wss")
	return secure, secure || strings.equal_fold(scheme, "http") || strings.equal_fold(scheme, "ws")
}

// https://www.w3.org/TR/CSP3/#match-hosts
@(private)
host_fits :: proc "contextless" (pattern, host: string) -> bool {
	if pattern == "*" {
		return true
	}
	if len(pattern) > 2 && pattern[:2] == "*." {
		return len(host) > len(pattern) - 1 && strings.ends_fold(host, pattern[1:])
	}
	return pattern != "" && strings.equal_fold(pattern, host)
}

// https://www.w3.org/TR/CSP3/#match-ports
@(private)
port_fits :: proc "contextless" (pattern: string, to: url.Url) -> bool {
	switch pattern {
	case "":  return to.port == (443 if to.secure else 80)
	case "*": return true
	}
	port, ok := strconv.parse_u64(pattern)
	return ok && (port == u64(to.port) || port == 80 && to.secure && to.port == 443)
}

// https://www.w3.org/TR/CSP3/#match-paths
@(private)
path_fits :: proc "contextless" (pattern, path: string) -> bool {
	a, b := pattern, path if path != "" else "/"
	is_start := a[len(a) - 1] == '/'
	for a != "" {
		if b == "" || byte_next(&a) != byte_next(&b) {
			return false
		}
	}
	return is_start || b == ""
}

// The next byte, and of `%41` the one that it stands for
@(private)
byte_next :: proc "contextless" (text: ^string) -> (c: u16) {
	byte, size := hex.percent_next(text^)
	text^ = text[size:]
	return u16(byte) | (0x100 if byte == '/' && size > 1 else 0) // %2F does not end a part of the path
}

// -- Words --

@(private)
is_nonce :: proc "contextless" (word: string) -> bool {
	return len(word) > 8 && strings.starts_fold(word, "'nonce-") && word[len(word) - 1] == '\''
}

@(private)
has_nonce :: proc "contextless" (list, nonce: string) -> bool {
	rest := list
	for word := word_next(&rest); word != ""; word = word_next(&rest) {
		if nonce != "" && is_nonce(word) && word[7:len(word) - 1] == nonce {
			return true
		}
	}
	return false
}

// 'sha256-...' and so on
@(private)
hash_read :: proc "contextless" (word: string) -> (kind: hash.Kind, digest: string, ok: bool) {
	if len(word) < 10 || word[len(word) - 1] != '\'' {
		return
	}
	names := [hash.Kind]string{.Sha256 = "'sha256-", .Sha384 = "'sha384-", .Sha512 = "'sha512-"}
	for name, one in names {
		if strings.starts_fold(word, name) {
			return one, word[len(name):len(word) - 1], true
		}
	}
	return
}

// Whether a digest is what is written there in base64, of either kind. [spec:rfc-4648#5]
@(private)
is_digest :: proc "contextless" (text: string, digest: []u8) -> bool {
	at := 0
	for i := 0; i < len(digest); i += 3 {
		four := base64.encode_group(digest[i:min(i + 3, len(digest))])
		for c in four {
			if c == '=' {
				break
			}
			if at == len(text) || c != ('+' if text[at] == '-' else '/' if text[at] == '_' else text[at]) {
				return false
			}
			at += 1
		}
	}
	for at < len(text) && text[at] == '=' {
		at += 1
	}
	return at == len(text)
}

@(private)
has_word :: proc "contextless" (list, word: string) -> bool {
	rest := list
	for one := word_next(&rest); one != ""; one = word_next(&rest) {
		if strings.equal_fold(one, word) {
			return true
		}
	}
	return false
}

@(private)
word_next :: proc "contextless" (text: ^string) -> string {
	rest := text^
	for rest != "" && strings.is_space(rest[0]) {
		rest = rest[1:]
	}
	end := 0
	for end < len(rest) && !strings.is_space(rest[end]) {
		end += 1
	}
	text^ = rest[end:]
	return rest[:end]
}

// What is in front of the next such character, which goes with it
@(private)
cut :: proc "contextless" (text: ^string, at: u8) -> (part: string) {
	for i in 0 ..< len(text) {
		if text[i] == at {
			part, text^ = text[:i], text[i + 1:]
			return
		}
	}
	part, text^ = text^, ""
	return
}

@(private)
find :: proc "contextless" (text, part: string) -> int {
	for i in 0 ..= len(text) - len(part) {
		if text[i:][:len(part)] == part {
			return i
		}
	}
	return -1
}
