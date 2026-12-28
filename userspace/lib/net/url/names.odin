#+vet !unused-procedures
package url

import "lib:encoding/hex"
import "lib:strings"
import "lib:text/unicode"
import "lib:text/utf8"

/*
Names of sites in all languages. On the wire, in cookies, and wherever something is kept for a site there is only the name in
ASCII, as host_ascii makes it: `münchen.de` is `xn--mnchen-3ya.de`. host_shown makes a text out of that for people, and nothing
may ever read that text again. https://www.unicode.org/reports/tr46/#Processing. Services 57.4, Security 3.39
*/

HOST_BYTES :: 253 // https://www.rfc-editor.org/rfc/rfc1035.html#section-3.1: 255 with the lengths of its first and last part

@(private="file")
RUNES :: 256 // our choice: of a name with all that its characters become on the way

// A name with all of its parts readable
Name :: struct {
	runes: [RUNES]u32,
	count: int,
}

// Why there can be no such name. It is then not looked up in any other form.
Fault :: enum {
	None,
	Too_Long,
	Letter, // one that no name has, or not there
	Coding, // what is behind an xn-- is not what the rules make of any name
	Order, // letters from left to right and from right to left are mixed
}

@(rodata)
fault_texts := [Fault]string {
	.None     = "",
	.Too_Long = "A name has at most 63 letters between two dots, and 253 in all",
	.Letter   = "The name of the host has a letter or sign that no name can have",
	.Coding   = "The name of the host has an xn-- that stands for nothing",
	.Order    = "The name of the host mixes letters from left to right and from right to left",
}

// The host in an address as others know it, whatever language it is written in, with small letters. One that is in ASCII
// already stays as it is but for that, unless it has an xn--, as browsers do it: https://url.spec.whatwg.org/#idna
host_ascii :: proc "contextless" (into: []u8, host: string) -> (text: string, fault: Fault) {
	bytes: [RUNES * 4]u8
	if len(host) > len(bytes) {
		return "", .Too_Long
	}
	count := 0
	is_ascii, was_coded := !has_coded(host), false
	for i := 0; i < len(host); i += 1 { // https://url.spec.whatwg.org/#host-parsing, 5
		c := host[i]
		if c == '%' && i + 2 < len(host) {
			high, low := hex.digit_value(host[i + 1]), hex.digit_value(host[i + 2])
			if high >= 16 || low >= 16 {
				return "", .Letter
			}
			c = high << 4 | low
			i += 2
			was_coded = true
		}
		is_ascii &&= c < 0x80
		bytes[count] = c + 32 if c >= 'A' && c <= 'Z' else c
		count += 1
	}
	if is_ascii && !(was_coded && has_coded(string(bytes[:count]))) {
		if count > len(into) {
			return "", .Too_Long
		}
		for c in bytes[:count] {
			if was_coded && !is_name_letter(c) { // as a / that would only now begin the path
				return "", .Letter
			}
		}
		copy(into, bytes[:count])
		return string(into[:count]), .None
	}
	n: Name
	name_read(&n, string(bytes[:count])) or_return
	return name_write(into, &n)
}

// Why there can be no host as the one of an address on the web, for whoever has to say that it leads nowhere
address_fault :: proc "contextless" (address: string) -> Fault {
	host := split(address).authority
	if host == "" || host[0] == '[' {
		return .None
	}
	if colon := find(host, ":"); colon >= 0 {
		host = host[:colon]
	}
	into: [HOST_BYTES + 1]u8
	_, fault := host_ascii(into[:], host)
	return fault
}

// Whether a part of the host claims to be in Punycode
has_coded :: proc "contextless" (host: string) -> bool {
	for i in 0 ..< len(host) {
		if (i == 0 || host[i - 1] == '.') && strings.starts_fold(host[i:], "xn--") {
			return true
		}
	}
	return false
}

// The host of an address for people to read, and whether that is another text than the address has. If anything in it is in
// doubt, or could be taken for another name, it stays as it is.
host_shown :: proc "contextless" (into: []u8, host: string) -> (text: string, is_other: bool) {
	for i in 0 ..< len(host) {
		if host[i] >= 0x80 {
			return host, false
		}
	}
	n: Name
	if !has_coded(host) || name_read(&n, host) != .None {
		return host, false
	}
	back: [HOST_BYTES + 1]u8
	if again, fault := name_write(back[:], &n); fault != .None || again != host {
		return host, false
	}
	if !is_clear(&n) {
		return host, false
	}
	count := 0
	for r in n.runes[:n.count] {
		bytes, size := utf8.encode_rune(rune(r))
		if count + size > len(into) {
			return host, false
		}
		count += copy(into[count:], bytes[:size])
	}
	return string(into[:count]), true
}

// 4, Processing, with CheckBidi and CheckJoiners. `text` is UTF-8.
name_read :: proc "contextless" (n: ^Name, text: string) -> Fault {
	mapped: [RUNES]u32
	count := 0
	for c in text {
		size := map_put(mapped[count:], c)
		if size < 0 {
			return .Too_Long
		}
		count += size
	}

	n.count = 0
	for from := 0; from <= count; {
		end := from
		for end < count && mapped[end] != '.' {
			end += 1
		}
		start := n.count
		// Form C, for each part by itself, as nothing joins with a dot. What a name can have fits: 59 characters of up to 4 parts.
		joined: [RUNES]u32
		size, fits := unicode.normalize(joined[:], mapped[from:end], composes = true, compatible = false)
		if !fits {
			return .Too_Long
		}
		label := joined[:size]
		if len(label) >= 4 && label[0] == 'x' && label[1] == 'n' && label[2] == '-' && label[3] == '-' {
			ascii: [LABEL_BYTES]u8
			if len(label) > len(ascii) {
				return .Too_Long
			}
			for r, i in label {
				if r >= 0x80 {
					return .Coding
				}
				ascii[i] = u8(r)
			}
			good: bool
			if size, good = punycode_read(n.runes[start:], string(ascii[4:len(label)])); !good {
				return .Coding
			}
			label = n.runes[start:start + size]
			if size >= 4 && label[0] == 'x' && label[1] == 'n' && label[2] == '-' && label[3] == '-' {
				return .Coding
			}
			is_needed := false
			for r in label {
				is_needed ||= r >= 0x80
			}
			if !is_needed || !is_normal(label) || label_check(label) != .None {
				return .Coding
			}
		} else {
			if start + len(label) > len(n.runes) {
				return .Too_Long
			}
			copy(n.runes[start:], label)
			label = n.runes[start:start + len(label)]
			label_check(label) or_return
		}
		n.count += len(label)
		if end < count {
			if n.count == len(n.runes) {
				return .Too_Long
			}
			n.runes[n.count] = '.'
			n.count += 1
		}
		from = end + 1
	}
	return bidi_check(n)
}

// 4.2, 3 to 5
name_write :: proc "contextless" (into: []u8, n: ^Name) -> (text: string, fault: Fault) {
	count := 0
	rest := Labels{rest = n.runes[:n.count]}
	for label in label_next(&rest) {
		is_ascii := true
		for r in label {
			is_ascii &&= r < 0x80
		}
		size := 0
		bytes: [LABEL_BYTES]u8
		if is_ascii {
			if len(label) > len(bytes) {
				return "", .Too_Long
			}
			for r, i in label {
				bytes[i] = u8(r)
			}
			size = len(label)
		} else {
			copy(bytes[:], "xn--")
			coded, fits := punycode_write(bytes[4:], label)
			if !fits {
				return "", .Too_Long
			}
			size = 4 + len(coded)
		}
		if count + size + int(!rest.done) > len(into) {
			return "", .Too_Long
		}
		count += copy(into[count:], bytes[:size])
		if !rest.done {
			into[count] = '.'
			count += 1
		}
	}
	text = string(into[:count])
	switch {
	case text == "" || text == ".": return "", .Letter
	case count > HOST_BYTES && !(count == HOST_BYTES + 1 && text[count - 1] == '.'): return "", .Too_Long
	}
	return text, .None
}

// The parts between the dots, one after another
@(private="file")
Labels :: struct {
	rest: []u32,
	done: bool, // that was the last one
}

@(private="file")
label_next :: proc "contextless" (l: ^Labels) -> (label: []u32, ok: bool) {
	if l.done {
		return
	}
	for r, i in l.rest {
		if r == '.' {
			label = l.rest[:i]
			l.rest = l.rest[i + 1:]
			return label, true
		}
	}
	l.done = true
	return l.rest, true
}

// 4.1, but for its first and last points. Of ASCII only what a name can have is let through, though browsers take more: no
// address needs that, and some of what characters become has a meaning in an address, as the / in ℀.
@(private="file")
label_check :: proc "contextless" (label: []u32) -> Fault {
	for r, i in label {
		c := rune(r)
		if c < 0x80 {
			if c == '.' || !is_name_letter(u8(c)) {
				return .Letter
			}
			continue
		}
		if !is_valid(c) || i == 0 && traits_of(c).is_mark || (c == ZERO_WIDTH_NON_JOINER || c == ZERO_WIDTH_JOINER) && !joiner_fits(label, i) {
			return .Letter
		}
	}
	return .None
}

@(private="file")
is_name_letter :: proc "contextless" (c: u8) -> bool {
	return c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '_' || c == '.'
}

@(private="file")
ZERO_WIDTH_NON_JOINER :: 0x200C
@(private="file")
ZERO_WIDTH_JOINER :: 0x200D

// https://www.rfc-editor.org/rfc/rfc5892.html#appendix-A.1 and A.2
@(private="file")
joiner_fits :: proc "contextless" (label: []u32, at: int) -> bool {
	if at > 0 && traits_of(rune(label[at - 1])).is_virama {
		return true
	}
	if label[at] == ZERO_WIDTH_JOINER {
		return false
	}
	before, after: Joining
	for i := at - 1; i >= 0; i -= 1 {
		before = traits_of(rune(label[i])).joining
		if before != .Through {
			break
		}
	}
	for i in at + 1 ..< len(label) {
		after = traits_of(rune(label[i])).joining
		if after != .Through {
			break
		}
	}
	return (before == .Left || before == .Both) && (after == .Right || after == .Both)
}

// The rule for names with letters from right to left, for all parts of them: https://www.rfc-editor.org/rfc/rfc5893.html#section-2
@(private="file")
bidi_check :: proc "contextless" (n: ^Name) -> Fault {
	is_bidi := false
	for r in n.runes[:n.count] {
		kind := traits_of(rune(r)).bidi
		is_bidi ||= kind == .Right || kind == .Arabic_Number
	}
	if !is_bidi {
		return .None
	}
	rest := Labels{rest = n.runes[:n.count]}
	for label in label_next(&rest) {
		if len(label) == 0 {
			continue
		}
		first := traits_of(rune(label[0])).bidi
		if first != .Left && first != .Right {
			return .Order
		}
		found: bit_set[Bidi]
		last: Bidi
		for r in label {
			kind := traits_of(rune(r)).bidi
			found += {kind}
			last = kind if kind != .Mark else last
		}
		wrong: bit_set[Bidi] = {.Left, .Other} if first == .Right else {.Right, .Arabic_Number, .Other}
		if found & wrong != {} || last == .Neutral || found >= {.Number, .Arabic_Number} {
			return .Order
		}
	}
	return .None
}

/*
Whether nobody would take the name for another one, as far as that can be told from it alone: Security 3.39. Each part has to be of
one script, or of those that Japanese, Korean and Chinese have together with Latin, as "Highly Restrictive" in
https://www.unicode.org/reports/tr39/#Restriction_Level_Detection wants, and must not be all of letters that look like ones of
ASCII, unless the last part is in the same script. Letters from right to left are not shown, as nothing here puts them in order.
*/
@(private="file")
is_clear :: proc "contextless" (n: ^Name) -> bool {
	TOGETHER := [?]Scripts{{.Latin, .Han, .Hiragana, .Katakana}, {.Latin, .Han, .Hangul}, {.Latin, .Han, .Bopomofo}}
	Look :: struct {
		scripts:                        Scripts, // that all of it is in
		has_plain, has_other, is_ascii: bool,
	}
	look_at :: proc "contextless" (label: []u32) -> (l: Look) {
		l.scripts = ~{}
		l.is_ascii = true
		for r in label {
			t := traits_of(rune(r))
			l.scripts &= t.scripts
			if r >= 0x80 {
				l.is_ascii = false
				l.has_plain ||= t.looks_plain
				l.has_other ||= !t.looks_plain && !t.is_mark
			}
		}
		return
	}

	last: Look
	rest := Labels{rest = n.runes[:n.count]}
	for label in label_next(&rest) {
		last = look_at(label) if len(label) > 0 else last // An empty one is behind a dot at the end.
	}
	rest = {rest = n.runes[:n.count]}
	for label in label_next(&rest) {
		l := look_at(label)
		if l.is_ascii {
			continue
		}
		has_latin := false
		fits := [len(TOGETHER)]bool{true, true, true}
		for r in label {
			t := traits_of(rune(r))
			if t.scripts == {} || t.bidi == .Right || t.bidi == .Arabic_Number {
				return false
			}
			has_latin ||= t.scripts == {.Latin}
			for together, i in TOGETHER {
				fits[i] &&= t.scripts & together != {}
			}
		}
		if l.scripts == {} && !(fits[0] || fits[1] || fits[2]) || l.has_plain && has_latin {
			return false
		}
		if !l.has_other && !(last.has_other && l.scripts & last.scripts != {}) {
			return false
		}
	}
	return true
}

@(private="file")
is_normal :: proc "contextless" (label: []u32) -> bool {
	again: [RUNES]u32
	count, fits := unicode.normalize(again[:], label, composes = true, compatible = false)
	if !fits || count != len(label) {
		return false
	}
	for r, i in label {
		if again[i] != r {
			return false
		}
	}
	return true
}
