package tests

import "base:runtime"
import "core:encoding/base64"
import core_json "core:encoding/json"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "lib:json"

@(private = "file")
g_written: strings.Builder
@(private = "file")
g_context: runtime.Context // for what the writer calls

@(private = "file")
writer :: proc() -> json.Writer {
	g_written = strings.builder_make(context.temp_allocator)
	g_context = context
	return {put = proc "contextless" (bytes: []u8) {
		context = g_context
		append(&g_written.buf, ..bytes)
	}}
}

@(private = "file")
rune_roll :: proc(d: ^Dice) -> rune {
	special := `"\/`
	switch roll(d, 6) {
	case 0: return rune(roll(d, 0x20))
	case 1: return rune(special[roll(d, 3)])
	case 2: return rune(0x80 + roll(d, 0x700))
	case 3: return rune(0xE000 + roll(d, 0x2000))
	case 4: return rune(0x10000 + roll(d, 0x100000))
	}
	return rune(' ' + roll(d, 95))
}

@(private = "file")
text_roll :: proc(d: ^Dice) -> string {
	b := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< roll(d, 12) {
		strings.write_rune(&b, rune_roll(d))
	}
	return strings.to_string(b)
}

// Writes something at random with ours, and says what it is in the types of core.
@(private = "file")
tree_write :: proc(d: ^Dice, w: ^json.Writer, depth: int) -> core_json.Value {
	switch roll(d, 7 if depth < 6 else 5) {
	case 0:
		json.raw_put(w, transmute([]u8)string("null"))
		return core_json.Null{}
	case 1:
		value := roll(d, 2) == 0
		json.bool_put(w, value)
		return value
	case 2, 3:
		value := roll(d, 1 << uint(roll(d, 53)))
		json.number_put(w, u64(value))
		return i64(value)
	case 4:
		text := text_roll(d)
		json.text_put(w, text)
		return text
	case 5:
		list := make(core_json.Array, context.temp_allocator)
		json.array_begin(w)
		for _ in 0 ..< roll(d, 5) {
			append(&list, tree_write(d, w, depth + 1))
		}
		json.array_end(w)
		return list
	}
	all := make(core_json.Object, context.temp_allocator)
	json.object_begin(w)
	for _ in 0 ..< roll(d, 5) {
		name := text_roll(d)
		if name in all {
			continue
		}
		json.name(w, name)
		all[name] = tree_write(d, w, depth + 1)
	}
	json.object_end(w)
	return all
}

@(private = "file")
same :: proc(a, b: core_json.Value) -> bool {
	switch v in a {
	case core_json.Null:
		_, ok := b.(core_json.Null)
		return ok || b == nil
	case core_json.Boolean: return (b.(core_json.Boolean) or_else !v) == v
	case core_json.Integer: return (b.(core_json.Integer) or_else -1) == v
	case core_json.Float:   return false // none is written
	case core_json.String:
		text, ok := b.(core_json.String)
		return ok && text == v
	case core_json.Array:
		list, ok := b.(core_json.Array)
		if !ok || len(list) != len(v) {
			return false
		}
		for one, i in v {
			same(one, list[i]) or_return
		}
	case core_json.Object:
		all, ok := b.(core_json.Object)
		if !ok || len(all) != len(v) {
			return false
		}
		for name, one in v {
			same(one, all[name] or_return) or_return
		}
	}
	return true
}

// What our reader finds, in the types of core
@(private = "file")
tree_read :: proc(v: json.Value) -> core_json.Value {
	text :: proc(v: json.Value) -> string {
		room := make([]u8, len(v.text), context.temp_allocator)
		text, ok := json.text_read(v, room)
		return text if ok && json.text_is(v, text) && !json.text_is(v, "another") else "not read"
	}
	switch v.kind {
	case .None:   return f64(0)
	case .Null:   return core_json.Null{}
	case .False:  return false
	case .True:   return true
	case .Number:
		number, ok := json.number_read(v)
		return i64(number) if ok else -1
	case .Text: return text(v)
	case .Array:
		list := make(core_json.Array, context.temp_allocator)
		each := json.each(v)
		for _, one in json.next(&each) {
			append(&list, tree_read(one))
		}
		return list
	case .Object:
		all := make(core_json.Object, context.temp_allocator)
		each := json.each(v)
		for name, one in json.next(&each) {
			all[text(name)] = tree_read(one)
		}
		return all
	}
	return nil
}

@(test)
json_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	for _ in 0 ..< 1000 {
		w := writer()
		wanted := tree_write(&dice, &w, 0)
		text := g_written.buf[:]
		theirs, error := core_json.parse(text, .JSON, true, context.temp_allocator)
		testing.expectf(t, error == nil && same(wanted, theirs), "core reads another thing than was written: %s", string(text))
		ours, ok := json.parse(text)
		testing.expectf(t, ok && same(wanted, tree_read(ours)), "we read another thing than was written: %s", string(text))
		if len(text) > 0 && (text[0] == '[' || text[0] == '{' || text[0] == '"') { // a part of it is nothing
			_, ok = json.parse(text[:roll(&dice, len(text))])
			testing.expect(t, !ok)
		}
		// Nothing breaks if it is damaged, and what is still good for us can be gone through.
		damage(&dice, text)
		if ours, ok = json.parse(text); ok {
			tree_read(ours)
		}
	}
}

// The characters of a string, each written in one of the ways that RFC 8259, 7 has
@(test)
json_escapes :: proc(t: ^testing.T) {
	dice: Dice
	digits := "0123456789abcdefABCDEF"
	letters := `"\/bfnrt`
	unit :: proc(b: ^strings.Builder, d: ^Dice, digits: string, unit: u32) {
		strings.write_string(b, `\u`)
		for shift := uint(12); shift < 16; shift -= 4 {
			digit := int(unit >> shift & 15)
			strings.write_byte(b, digits[digit + 6 if digit > 9 && roll(d, 2) == 0 else digit])
		}
	}
	for _ in 0 ..< 1000 {
		b := strings.builder_make(context.temp_allocator)
		wanted := text_roll(&dice)
		strings.write_byte(&b, '"')
		for c in wanted {
			short := strings.index_rune("\"\\/\b\f\n\r\t", c)
			switch {
			case short >= 0 && roll(&dice, 2) == 0:
				strings.write_byte(&b, '\\')
				strings.write_byte(&b, letters[short])
			case c >= 0x10000 && roll(&dice, 2) == 0:
				unit(&b, &dice, digits, 0xD800 + (u32(c) - 0x10000) >> 10)
				unit(&b, &dice, digits, 0xDC00 + (u32(c) - 0x10000) & 0x3FF)
			case c < ' ' || c == '"' || c == '\\' || (c < 0x10000 && roll(&dice, 2) == 0):
				unit(&b, &dice, digits, u32(c))
			case:
				strings.write_rune(&b, c)
			}
		}
		strings.write_byte(&b, '"')
		v, ok := json.parse(b.buf[:])
		testing.expectf(t, ok && json.text_is(v, wanted), "%s", string(b.buf[:]))
		room := make([]u8, len(wanted), context.temp_allocator)
		text: string
		text, ok = json.text_read(v, room)
		testing.expectf(t, ok && text == wanted, "%s", string(b.buf[:]))
		if len(wanted) > 0 {
			_, ok = json.text_read(v, room[1:])
			testing.expect(t, !ok, "read into too little room")
			testing.expect(t, !json.text_is(v, wanted[:len(wanted) - 1]))
		}
	}
	// What is not UTF-8 is written as U+FFFD.
	w := writer()
	json.text_put(&w, "a\xFFb\xC3")
	testing.expect_value(t, string(g_written.buf[:]), "\"a\uFFFDb\uFFFD\"")
	testing.expect(t, utf8.valid_string(string(g_written.buf[:])))
}

@(test)
json_grammar :: proc(t: ^testing.T) {
	good := []string{"0", "-0", "10", "-1.5e+10", "1E5", "0.5", " [ ] ", "{}", "[1,2]", "\t\r\n null \n", `{"a":1,"a":2}`, `""`, `"\ud83d\ude00"`, `[[],{}]`}
	bad := []string {
		"", " ", "01", "-", "+1", "1.", ".5", "1e", "1e+", "0x1", "NaN", "Infinity", "nul", "nulll", "True", "[", "]", "[1", "[1,]", "[,1]", "[1 2]", "{", "{]", "{1:2}", `{"a"}`, `{"a":}`,
		`{"a":1,}`, `{"a" 1}`, `{"a":1 "b":2}`, "{'a':1}", `"`, `"\"`, `"\x"`, `"\u12"`, `"\u12G4"`, "\"\n\"", "\"\x00\"", "\"\xFF\"", "\"\xC0\x80\"", `"\ud800"`, `"\udc00"`, `"\udc00\udc00"`, `"\ud800\u0041"`,
		"1 2", "[] []", "/**/1", "1//", "\uFEFF1", "\v1",
	}
	for text in good {
		_, ok := json.parse(transmute([]u8)text)
		testing.expectf(t, ok, "refuses %q", text)
	}
	for text in bad {
		_, ok := json.parse(transmute([]u8)text)
		testing.expectf(t, !ok, "takes %q", text)
	}
	for depth in ([]int{1, json.DEPTH_MOST, json.DEPTH_MOST + 1, 100_000}) {
		for pair in ([][2]string{{"[", "]"}, {`{"a":`, "}"}}) {
			text := strings.concatenate({strings.repeat(pair[0], depth, context.temp_allocator), "" if pair[0] == "[" else "1", strings.repeat(pair[1], depth, context.temp_allocator)}, context.temp_allocator)
			_, ok := json.parse(transmute([]u8)text)
			testing.expectf(t, ok == (depth <= json.DEPTH_MOST), "%d of %s within each other", depth, pair[0])
		}
	}
	for c in ([]struct {text: string, number: u64, ok: bool} {
			{"0", 0, true},
			{"9007199254740991", 1 << 53 - 1, true},
			{"9007199254740992", 0, false}, // RFC 8259, 6: not every reader has more
			{"18446744073709551617", 0, false},
			{"-1", 0, false},
			{"1.0", 0, false},
			{"1e2", 0, false},
			{`"1"`, 0, false},
		}) {
		v, _ := json.parse(transmute([]u8)c.text)
		number, ok := json.number_read(v)
		testing.expectf(t, ok == c.ok && (!ok || number == c.number), "%s is read as %d", c.text, number)
	}
}

@(test)
json_base64_is_that_of_core :: proc(t: ^testing.T) {
	dice: Dice
	wrong := "*=-_ \x80"
	for length in 0 ..= 600 {
		data := roll_bytes(&dice, length)
		w := writer()
		json.base64_begin(&w)
		for rest := data; len(rest) > 0; {
			count := 1 + roll(&dice, len(rest))
			json.base64_add(&w, rest[:count])
			rest = rest[count:]
		}
		json.base64_end(&w)
		theirs, _ := base64.encode(data, allocator = context.temp_allocator)
		text := g_written.buf[:]
		testing.expectf(t, string(text[1:len(text) - 1]) == theirs, "%d bytes in base64", length)
		v, _ := json.parse(text)
		room := make([]u8, length, context.temp_allocator)
		bytes, ok := json.base64_read(v, room)
		testing.expectf(t, ok && slice.equal(bytes, data), "%d bytes from base64", length)
		if length > 0 {
			_, ok = json.base64_read(v, room[1:])
			testing.expect(t, !ok, "read into too little room")
			text[1 + roll(&dice, len(theirs) - 2)] = wrong[roll(&dice, len(wrong))]
			_, ok = json.base64_read(v, room)
			testing.expectf(t, !ok, "takes %s", string(text))
		}
	}
	for text in ([]string{`"A"`, `"AA"`, `"AAA"`, `"="`, `"===="`, `"A==="`, `"AA=A"`, `"AAAAA"`, `"AA==AAAA"`}) {
		v, parsed := json.parse(transmute([]u8)text)
		room: [16]u8
		_, ok := json.base64_read(v, room[:])
		testing.expectf(t, parsed && !ok, "takes %s", text)
	}
}
