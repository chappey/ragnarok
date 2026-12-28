package http

import "lib:encoding/json"

/*
JSON as one types it, without quotes: {name:bob,age:5,tags:[a,b]}. A word that JSON knows stays what it is there (a
number, true, false, null), any other is a text, and quotes make a text of anything. Our own, but all strict JSON is
taken as it is, and what comes out is checked as such: RFC 8259. Services 58.6
*/

BODY_BYTES :: 32 * 1024 // our choice: with the fields it fits into the first part of a request

g_json: struct {
	bytes:  [BODY_BYTES]u8,
	count:  int,
	full:   bool,
	from:   []u8,
	at:     int,
	writer: json.Writer,
}

shorthand_read :: proc "contextless" (text: string) -> (body: []u8, ok: bool) {
	if _, strict := json.parse(transmute([]u8)text); strict {
		return transmute([]u8)text, true
	}
	j := &g_json
	j.count, j.full, j.from, j.at = 0, false, transmute([]u8)text, 0
	j.writer = {put = json_put}
	space_skip()
	if sign_next() != '{' && sign_next() != '[' {
		return // more likely a mistake than a text
	}
	value_read(0) or_return
	space_skip()
	if j.at != len(j.from) || j.full {
		return
	}
	_, ok = json.parse(j.bytes[:j.count])
	return j.bytes[:j.count], ok
}

@(private="file")
json_put :: proc "contextless" (bytes: []u8) {
	j := &g_json
	j.full ||= len(bytes) > len(j.bytes) - j.count
	j.count += copy(j.bytes[j.count:], bytes)
}

// Or 0 at the end
@(private="file")
sign_next :: proc "contextless" () -> u8 {
	return g_json.from[g_json.at] if g_json.at < len(g_json.from) else 0
}

@(private="file")
space_skip :: proc "contextless" () {
	for c := sign_next(); c == ' ' || c == '\t' || c == '\n' || c == '\r'; c = sign_next() {
		g_json.at += 1
	}
}

// From the first character of a value to behind its last one.
@(private="file")
value_read :: proc "contextless" (depth: int) -> bool {
	j := &g_json
	switch sign_next() {
	case '{', '[':
	case '"':
		json.raw_put(&j.writer, quoted_read() or_return)
		return true
	case:
		word := word_read(",]}") or_return
		if v, plain := json.parse(word); plain && v.kind < .Text {
			json.raw_put(&j.writer, word)
		} else {
			json.text_put(&j.writer, string(word))
		}
		return true
	}
	if depth == json.DEPTH_MOST {
		return false
	}
	named := sign_next() == '{'
	closing := u8('}' if named else ']')
	begin, end := json.array_begin, json.array_end
	if named {
		begin, end = json.object_begin, json.object_end
	}
	begin(&j.writer)
	j.at += 1
	space_skip()
	if sign_next() != closing {
		for {
			if named {
				if sign_next() == '"' {
					json.raw_put(&j.writer, quoted_read() or_return)
					json_put({':'})
					j.writer.comma = false
				} else {
					json.name(&j.writer, string(word_read(":,]}") or_return))
				}
				space_skip()
				if sign_next() != ':' {
					return false
				}
				j.at += 1
				space_skip()
			}
			value_read(depth + 1) or_return
			space_skip()
			if sign_next() != ',' {
				break
			}
			j.at += 1
			space_skip()
		}
	}
	if sign_next() != closing {
		return false
	}
	j.at += 1
	end(&j.writer)
	return true
}

// A text with its quotes, as it is.
@(private="file")
quoted_read :: proc "contextless" () -> (text: []u8, ok: bool) {
	j := &g_json
	start := j.at
	for j.at += 1; j.at < len(j.from); j.at += 1 {
		switch j.from[j.at] {
		case '\\': j.at += 1
		case '"':
			j.at += 1
			return j.from[start:j.at], true
		}
	}
	return
}

// Up to one of `ends`, without the spaces around it. Other signs of JSON in a word are more likely a mistake.
@(private="file")
word_read :: proc "contextless" (ends: string) -> (word: []u8, ok: bool) {
	j := &g_json
	start, end := j.at, j.at
	read: for ; j.at < len(j.from); j.at += 1 {
		c := j.from[j.at]
		for i in 0 ..< len(ends) {
			if c == ends[i] {
				break read
			}
		}
		switch c {
		case '"', '{', '[': return
		case ' ', '\t', '\n', '\r':
		case:               end = j.at + 1
		}
	}
	return j.from[start:end], end > start
}