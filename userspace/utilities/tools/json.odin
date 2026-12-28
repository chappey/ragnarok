package tools

import "lib:encoding/json"
import "lib:ipc"
import "lib:strings"

/*
Picks values out of JSON by a path, in the words of jq. The text is checked as a whole first and then only cut into
pieces, so numbers and texts come out byte for byte as they went in. RFC 8259. Services 7.13
*/

PICKS_MOST :: 32 // our choice: more than json.DEPTH_MOST never finds anything

// As jq has them, for scripts
CODE_NO_JSON   :: 2
CODE_NO_FILTER :: 3
CODE_NO_FIT    :: 5

Pick :: struct {
	kind:  enum u8 {Name, Index, Each},
	name:  string,
	index: int, // from the end if it is negative
}

g_picks: [PICKS_MOST]Pick
g_as: struct {
	raw, compact, keys, len: bool,
}

json_pick :: proc "contextless" () {
	_, pretty := long("pretty")
	_, g_as.compact = long("compact")
	_, g_as.keys = long("keys")
	_, g_as.len = long("len")
	g_as.raw = g_flags['r']
	if pretty && g_as.compact || g_as.keys && g_as.len {
		json_fail(CODE_NO_FILTER, "only one of --pretty and --compact, and of --keys and --len")
	}
	picks := picks_read(g_words[0] if g_words[0] != "" else ".")
	for file_next() {
		text := file_whole()
		v, ok := json.parse(text)
		if !ok {
			json_fail(CODE_NO_JSON, file_title(), ": ", json_problem(text))
		}
		pick_follow(v, picks)
	}
}

json_fail :: proc "contextless" (code: u32, parts: ..string) -> ! {
	ipc.g_start.code = code
	fail(..parts)
}

// lib:encoding/json only says that something is wrong.
json_problem :: proc "contextless" (text: []u8) -> string {
	depth, within, empty := 0, false, true
	for at := 0; at < len(text); at += 1 {
		c := text[at]
		empty &&= is_blank(c) || c == '\n'
		switch {
		case within && c == '\\':              at += 1
		case c == '"':                         within = !within
		case !within && (c == '[' || c == '{'): depth += 1
		case !within && (c == ']' || c == '}'): depth -= 1
		}
		if depth > json.DEPTH_MOST {
			return "more than 32 arrays and objects within each other"
		}
	}
	return "there is nothing in it" if empty else "that is not JSON, or not one value"
}

// -- The filter --

// .name, ."any name", .["any name"], .[3], .[-1] and .[], one behind the other
picks_read :: proc "contextless" (text: string) -> []Pick {
	@(static) names: [ipc.ARGS_BYTES_MOST]u8 // of those in quotes, which cannot be longer than all words
	if text[0] != '.' {
		json_fail(CODE_NO_FILTER, "a filter begins with a dot, such as .users[0].name, and ", text, " does not. For all of a file: json . <path>")
	}
	if text == "." {
		return nil
	}
	count, used := 0, 0
	for at := 0; at < len(text); {
		p: Pick
		ok, bracket := true, false
		if text[at] == '.' {
			at += 1
		} else if text[at] != '[' {
			filter_fail(text, at)
		}
		if at < len(text) && text[at] == '[' {
			at += 1
			bracket = true
		}
		start := at
		switch {
		case at < len(text) && text[at] == '"':
			at = quote_end(text, at)
			v, whole := json.parse(transmute([]u8)text[start:at])
			p.name, ok = json.text_read(v, names[used:])
			ok &&= whole
			used += len(p.name)
		case bracket:
			at = byte_find(text, at, ']')
			number := text[start:at]
			if number == "" {
				p.kind = .Each
				break
			}
			p.kind = .Index
			negative := number[0] == '-'
			p.index, ok = number_read(number[1 if negative else 0:])
			p.index *= -1 if negative else 1
		case:
			for at < len(text) && is_name(text[at]) {
				at += 1
			}
			p.name, ok = text[start:at], at > start
		}
		if bracket {
			ok &&= at < len(text) && text[at] == ']'
			at += 1
		}
		if !ok {
			filter_fail(text, start)
		}
		if count == len(g_picks) {
			json_fail(CODE_NO_FILTER, "the filter has more than 32 steps")
		}
		g_picks[count] = p
		count += 1
	}
	return g_picks[:count]
}

filter_fail :: proc "contextless" (text: string, at: int) -> ! {
	json_fail(CODE_NO_FILTER, "no filter, from here on: ", text[min(at, len(text)):] if at < len(text) else "its end", ". Use .name, .\"a name\", .[0] and .[]")
}

// Unlike in jq a dash can be in a name without quotes, as there is nothing to subtract here.
is_name :: proc "contextless" (c: u8) -> bool {
	return c == '_' || c == '-' || c >= '0' && c <= '9' || strings.lower(c) >= 'a' && strings.lower(c) <= 'z' || c >= 0x80
}

// Behind the text in quotes that begins at `at`
quote_end :: proc "contextless" (text: string, at: int) -> int {
	end := at + 1
	for end < len(text) && text[end] != '"' {
		end += 2 if text[end] == '\\' else 1
	}
	return min(end + 1, len(text))
}

// -- The values --

pick_follow :: proc "contextless" (v: json.Value, picks: []Pick) {
	null := "null"
	if len(picks) == 0 {
		value_put(v)
		return
	}
	p, rest := picks[0], picks[1:]
	at := json.Value{.Null, transmute([]u8)null} // what is missing is null, and so is all that is in it
	each := json.iterator(v)
	switch p.kind {
	case .Name:
		if v.kind != .Object && v.kind != .Null {
			json_fail(CODE_NO_FIT, "no name can be looked up in ", kind_text(v.kind), ": ", p.name)
		}
		for name, value in json.next(&each) {
			if json.text_is(name, p.name) { // of doubles the last counts, as most do it. RFC 8259, 4
				at = value
			}
		}
	case .Index:
		if v.kind != .Array && v.kind != .Null {
			json_fail(CODE_NO_FIT, "no place can be looked up in ", kind_text(v.kind))
		}
		index := p.index if p.index >= 0 else items_count(v) + p.index
		for i := 0; index >= 0; i += 1 {
			_, value := json.next(&each) or_break
			if i == index {
				at = value
				break
			}
		}
	case .Each:
		if v.kind < .Array {
			json_fail(CODE_NO_FIT, "[] needs an array or an object, not ", kind_text(v.kind))
		}
		for _, value in json.next(&each) {
			pick_follow(value, rest)
		}
		return
	}
	pick_follow(at, rest)
}

items_count :: proc "contextless" (v: json.Value) -> (count: int) {
	each := json.iterator(v)
	for _ in json.next(&each) {
		count += 1
	}
	return
}

value_put :: proc "contextless" (v: json.Value) {
	switch {
	case g_as.keys: keys_put(v)
	case g_as.len:  put_number(u64(value_len(v)))
	case g_as.raw && v.kind == .Text: put(text_plain(v))
	case: json_put(v.text)
	}
	if !(g_as.keys && g_as.raw) {
		put("\n")
	}
}

// Writes over the text itself. That needs no other memory, and is safe, as no character is longer without its escape
// and nobody reads this value again.
text_plain :: proc "contextless" (v: json.Value) -> string {
	text, _ := json.text_read(v, v.text)
	return text
}

value_len :: proc "contextless" (v: json.Value) -> (count: int) {
	switch v.kind {
	case .Array, .Object: return items_count(v)
	case .Text:
		for c in transmute([]u8)text_plain(v) {
			count += 1 if c & 0xC0 != 0x80 else 0
		}
	case .None, .Null:
	case .Number, .True, .False: json_fail(CODE_NO_FIT, kind_text(v.kind), " has no length")
	}
	return
}

// An array, or with -r a line for each
keys_put :: proc "contextless" (v: json.Value) {
	if v.kind < .Array {
		json_fail(CODE_NO_FIT, kind_text(v.kind), " has no keys")
	}
	each := json.iterator(v)
	count := 0
	if !g_as.raw {
		put("[")
	}
	for name in json.next(&each) {
		if !g_as.raw {
			put("," if count > 0 else "")
			line_begin(1)
		}
		switch {
		case v.kind == .Array: put_number(u64(count))
		case g_as.raw:         put(text_plain(name))
		case:                  put(name.text)
		}
		if g_as.raw {
			put("\n")
		}
		count += 1
	}
	if !g_as.raw {
		if count > 0 {
			line_begin(0)
		}
		put("]")
	}
}

kind_text :: proc "contextless" (kind: json.Kind) -> string {
	switch kind {
	case .None, .Null:  return "null"
	case .True, .False: return "true or false"
	case .Number:       return "a number"
	case .Text:         return "a text"
	case .Array:        return "an array"
	case .Object:       return "an object"
	}
	return ""
}

line_begin :: proc "contextless" (depth: int) {
	@(static, rodata) spaces := "                                                                "
	#assert(2 * json.DEPTH_MOST == 64)
	if !g_as.compact {
		put("\n")
		put(spaces[:min(2 * depth, len(spaces))])
	}
}

// Puts out a checked text with blanks of our own between its parts.
json_put :: proc "contextless" (text: []u8) {
	depth := 0
	opened := false // nothing has come behind the last bracket
	for at := 0; at < len(text); {
		c := text[at]
		end := at + 1
		if is_blank(c) || c == '\n' {
			at = end
			continue
		}
		closes := c == ']' || c == '}'
		if closes {
			depth -= 1
		}
		if opened != closes { // the first thing in one, or the end of one that is not empty
			line_begin(depth)
		}
		opened = c == '[' || c == '{'
		switch c {
		case '[', '{':
			depth += 1
		case '"':
			end = quote_end(string(text), at)
		case ']', '}', ',', ':':
		case:
			for end < len(text) && text[end] != ',' && text[end] != ']' && text[end] != '}' && text[end] != '\n' && !is_blank(text[end]) {
				end += 1
			}
		}
		put(text[at:end])
		if c == ',' {
			line_begin(depth)
		} else if c == ':' && !g_as.compact {
			put(" ")
		}
		at = end
	}
}
