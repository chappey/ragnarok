#+vet !unused-procedures
package dom

import "lib:fmt"
import "lib:strings"
import "lib:web/html"
import "lib:web/js"

/*
Cues, which are texts with the times at which they are to be seen, and WebVTT, the format of their files and of what is in them.
https://w3c.github.io/webvtt/
Left out: regions, and the styles in a file.
*/

// Of the record of a cue. The words are strings, as a script sees them, and `line` and `position` are numbers or "auto".
@(private)
CUE_TRACK, CUE_SERIAL, CUE_ID, CUE_START, CUE_END, CUE_PAUSES, CUE_TEXT :: 0, 1, 2, 3, 4, 5, 6
@(private = "file")
CUE_VERTICAL, CUE_SNAPS, CUE_LINE, CUE_LINE_ALIGN, CUE_POSITION, CUE_POSITION_ALIGN, CUE_SIZE, CUE_ALIGN, CUE_COUNT :: 7, 8, 9, 10, 11, 12, 13, 14, 15

// What each of those that are words can be, with a space in front of each
@(private = "file", rodata)
CUE_WORDS := [CUE_COUNT]string {
	CUE_VERTICAL       = "  rl lr", // or nothing
	CUE_LINE_ALIGN     = " start center end",
	CUE_POSITION_ALIGN = " line-left center line-right auto",
	CUE_ALIGN          = " start center end left right",
}

@(private = "file")
cue_new :: proc "contextless" (d: ^Dom, start, end: f64, text: Value, proto: ^js.Object = nil) -> (cue: ^js.Host, ok: bool) {
	vm := &d.vm
	words: [3]Value
	for name, i in ([3]string{"auto", "start", "center"}) {
		words[i] = js.keep(vm, text_value(vm, name) or_return)
	}
	auto, first, center := words[0], words[1], words[2]
	empty := vm.names[.Empty]
	on := proto
	if on == nil {
		on = proto_of(d, .Vtt_Cue) or_return
	}
	return record_on(d, on, .Cue, &RECORD_CLASS, js.NULL, js.int_value(0), empty, js.number_value(start), js.number_value(end), js.FALSE, text,
		empty, js.TRUE, auto, first, auto, auto, js.int_value(100), center)
}

// An end can be Infinity, for a cue that never ends. https://html.spec.whatwg.org/multipage/media.html#dom-texttrackcue-endtime
@(private = "file")
end_in :: proc "contextless" (vm: ^VM, v: Value) -> (number: f64, ok: bool) {
	number = js.to_number(vm, v) or_return
	return number, number >= -max(f64) || js.throw_type(vm, "That is no end for a cue")
}

// https://w3c.github.io/webvtt/#dom-vttcue-vttcue
@(private)
cue_construct :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	proto := proto_for_new(vm) or_return
	need(vm, args, 3) or_return
	start := finite_in(vm, args[0]) or_return
	end := end_in(vm, args[1]) or_return
	text := js.keep(vm, js.string_value(arg_string(vm, args, 2) or_return))
	cue := cue_new(of(vm), start, end, text, proto) or_return
	return js.object_value(cue), true
}

@(private)
cue_get :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	_, cue := this_record(vm, this, .Cue) or_return
	return slot(cue, int(js.as_int(vm.callee.data[0])))^, true
}

@(private)
cue_set :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	what := int(js.as_int(vm.callee.data[0]))
	d, cue := this_record(vm, this, .Cue) or_return
	v := js.arg(args, 0)
	switch what {
	case CUE_START, CUE_END:
		number := (finite_in(vm, v) or_return) if what == CUE_START else (end_in(vm, v) or_return)
		if js.as_number(slot(cue, what)^) == number {
			return js.UNDEFINED, true
		}
		slot(cue, what)^ = js.number_value(number)
		return js.UNDEFINED, cue_moved(d, cue)
	case CUE_PAUSES, CUE_SNAPS: v = js.bool_value(js.to_boolean(v))
	case CUE_ID, CUE_TEXT:      v = js.string_value(js.to_string(vm, v) or_return)
	case CUE_LINE, CUE_POSITION, CUE_SIZE:
		if what != CUE_SIZE && !js.is_number(v) { // https://webidl.spec.whatwg.org/#js-union
			s := js.to_string(vm, v) or_return
			buffer: [16]u8
			if s.length != 4 || js.string_text(s, buffer[:]) != "auto" {
				return js.UNDEFINED, js.throw_type(vm, "That is neither a number nor `auto`")
			}
			v = js.string_value(s)
			break
		}
		number := finite_in(vm, v) or_return
		if what != CUE_LINE && (number < 0 || number > 100) {
			return js.UNDEFINED, throw_dom(d, .Index_Size, "That is not from 0 to 100")
		}
		v = js.number_value(number)
	case:
		s := js.to_string(vm, v) or_return
		buffer: [48]u8
		if s.length > 10 || !is_word(CUE_WORDS[what], js.string_text(s, buffer[:])) {
			return js.UNDEFINED, true
		}
		v = js.string_value(s)
	}
	slot(cue, what)^ = v
	return js.UNDEFINED, true
}

// Where a byte is in a text, or -1
@(private = "file")
find :: proc "contextless" (text: string, wanted: u8) -> int {
	for c, i in transmute([]u8)text {
		if c == wanted {
			return i
		}
	}
	return -1
}

// Whether `word` is one of those in a list, as written
@(private = "file")
is_word :: proc "contextless" (words, word: string) -> bool {
	rest := words
	for rest != "" {
		rest = rest[1:]
		to := 0
		for to < len(rest) && rest[to] != ' ' {
			to += 1
		}
		if rest[:to] == word {
			return true
		}
		rest = rest[to:]
	}
	return false
}

// -- A file -- https://w3c.github.io/webvtt/#file-parsing

// The cues of a file, in a list, or not `is_fine` if it is no WebVTT
@(private)
vtt_read :: proc "contextless" (d: ^Dom, file: string) -> (cues: ^js.Array, is_fine, ok: bool) {
	vm := &d.vm
	js.burn(vm, len(file) >> 4) or_return
	// Each \r\n and \r becomes \n, and each NUL a U+FFFD, which is longer
	size := len(file)
	for c in transmute([]u8)file {
		size += 2 if c == 0 else 0
	}
	b := js.vm_new_buffer(vm, size) or_return
	js.keep(vm, js.object_value(b))
	count := 0
	for i in 0 ..< len(file) {
		switch c := file[i]; c {
		case 0: count += copy(b.bytes[count:size], "\uFFFD")
		case '\n':
			if i > 0 && file[i - 1] == '\r' {
				continue
			}
			fallthrough
		case:
			b.bytes[count] = '\n' if c == '\r' else c
			count += 1
		}
	}
	cues = js.array_new(vm)
	(cues != nil) or_return
	js.keep(vm, js.object_value(cues))

	SIGNATURE :: "WEBVTT"
	rest := string(b.bytes[:count])
	if strings.starts_fold(rest, "\uFEFF") {
		rest = rest[len("\uFEFF"):]
	}
	line := line_next(&rest)
	if len(line) < len(SIGNATURE) || line[:len(SIGNATURE)] != SIGNATURE || len(line) > len(SIGNATURE) && line[len(SIGNATURE)] != ' ' && line[len(SIGNATURE)] != '\t' {
		return cues, false, true
	}
	if rest != "" && rest[0] != '\n' {
		_ = block_read(d, &rest, true) or_return
	}
	for {
		for rest != "" && rest[0] == '\n' {
			rest = rest[1:]
		}
		if rest == "" {
			return cues, true, true
		}
		mark := vm.temps_count
		if cue := block_read(d, &rest, false) or_return; cue != nil {
			js.array_push(vm, cues, js.object_value(cue)) or_return
		}
		vm.temps_count = mark
	}
}

@(private = "file")
line_next :: proc "contextless" (rest: ^string) -> (line: string) {
	to := 0
	for to < len(rest) && rest[to] != '\n' {
		to += 1
	}
	line = rest[:to]
	rest^ = rest[min(to + 1, len(rest)):]
	return
}

// Reads up to the next empty line, and returns the cue that was there, or nil. https://w3c.github.io/webvtt/#collect-a-webvtt-block
@(private = "file")
block_read :: proc "contextless" (d: ^Dom, rest: ^string, in_header: bool) -> (cue: ^js.Host, ok: bool) {
	vm := &d.vm
	text := rest^ // from where the text of the cue begins
	size := 0
	for lines := 1; rest^ != ""; lines += 1 {
		before := rest^
		line := line_next(rest)
		js.burn(vm, 1 + len(line) >> 5) or_return
		if line == "" {
			break
		}
		if strings.find_fold(line, "-->") >= 0 {
			if in_header || cue != nil || lines > 2 || lines == 2 && strings.find_fold(text[:size], "-->") >= 0 { // it is that of the next one
				rest^ = before
				break
			}
			start, end, settings, is_fine := times_read(line)
			if is_fine {
				cue = cue_new(d, start, end, vm.names[.Empty]) or_return
				js.keep(vm, js.object_value(cue))
				slot(cue, CUE_ID)^ = text_value(vm, text[:size]) or_return
				settings_read(vm, cue, settings) or_return
				text, size = rest^, 0
				continue
			}
		}
		size = len(text) - len(before) + len(line)
	}
	if cue != nil {
		slot(cue, CUE_TEXT)^ = text_value(vm, text[:size]) or_return
	}
	return cue, true
}

@(private = "file")
is_blank :: #force_inline proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\f' || c == '\r'
}

@(private = "file")
blanks_skip :: proc "contextless" (rest: ^string) {
	for rest^ != "" && is_blank(rest[0]) {
		rest^ = rest[1:]
	}
}

// https://w3c.github.io/webvtt/#collect-webvtt-cue-timings-and-settings
@(private = "file")
times_read :: proc "contextless" (line: string) -> (start, end: f64, settings: string, ok: bool) {
	rest := line
	blanks_skip(&rest)
	start = time_read(&rest) or_return
	blanks_skip(&rest)
	(len(rest) >= 3 && rest[:3] == "-->") or_return
	rest = rest[3:]
	blanks_skip(&rest)
	end = time_read(&rest) or_return
	return start, end, rest, true
}

@(private = "file")
digits_read :: proc "contextless" (rest: ^string) -> (number: f64, count: int) {
	for count < len(rest) && rest[count] >= '0' && rest[count] <= '9' {
		number = number * 10 + f64(rest[count] - '0')
		count += 1
	}
	rest^ = rest[count:]
	return
}

@(private = "file")
taken :: proc "contextless" (rest: ^string, c: u8) -> bool {
	if rest^ == "" || rest[0] != c {
		return false
	}
	rest^ = rest[1:]
	return true
}

// In seconds. https://w3c.github.io/webvtt/#collect-a-webvtt-timestamp
@(private = "file")
time_read :: proc "contextless" (rest: ^string) -> (seconds: f64, ok: bool) {
	first, count := digits_read(rest)
	(count > 0) or_return
	parts := [3]f64{0, first, 0} // hours, minutes and seconds
	taken(rest, ':') or_return
	second, second_count := digits_read(rest)
	(second_count == 2) or_return
	parts[2] = second
	if taken(rest, ':') {
		third, third_count := digits_read(rest)
		(third_count == 2) or_return
		parts = {first, second, third}
	} else if count != 2 || first > 59 {
		return
	}
	taken(rest, '.') or_return
	thousandths, last_count := digits_read(rest)
	(last_count == 3 && parts[1] <= 59 && parts[2] <= 59) or_return
	return (((parts[0] * 60 + parts[1]) * 60 + parts[2]) * 1000 + thousandths) / 1000, true
}

// A number like 12 or 12.5, with a minus if it `may_be_less` than 0, and nothing behind it
@(private = "file")
decimal_read :: proc "contextless" (text: string, may_be_less: bool) -> (number: f64, ok: bool) {
	rest := text
	is_less := may_be_less && taken(&rest, '-')
	count: int
	number, count = digits_read(&rest)
	(count > 0) or_return
	if taken(&rest, '.') {
		whole := rest
		part, size := digits_read(&rest)
		(size > 0) or_return
		if size > 15 { // what is behind that makes no difference
			whole, size = whole[:15], 15
			part, _ = digits_read(&whole)
		}
		scale := 1.0
		for _ in 0 ..< size {
			scale *= 10
		}
		if number < 1 << 20 && size <= 9 { // both are exact, so this is the nearest number
			number = (number * scale + part) / scale
		} else {
			number += part / scale
		}
	}
	return -number if is_less else number, rest == ""
}

// https://w3c.github.io/webvtt/#parse-a-percentage-string
@(private = "file")
percent_read :: proc "contextless" (text: string) -> (number: f64, ok: bool) {
	(text != "" && text[len(text) - 1] == '%') or_return
	number = decimal_read(text[:len(text) - 1], false) or_return
	return number, number <= 100
}

// https://w3c.github.io/webvtt/#parse-the-webvtt-cue-settings
@(private = "file")
settings_read :: proc "contextless" (vm: ^VM, cue: ^js.Host, text: string) -> bool {
	put :: proc "contextless" (vm: ^VM, cue: ^js.Host, what: int, word: string) -> bool {
		slot(cue, what)^ = text_value(vm, word) or_return
		return true
	}
	rest := text
	for {
		blanks_skip(&rest)
		if rest == "" {
			return true
		}
		to := 0
		for to < len(rest) && !is_blank(rest[to]) {
			to += 1
		}
		one := rest[:to]
		rest = rest[to:]
		colon := find(one, ':')
		if colon <= 0 || colon == len(one) - 1 {
			continue
		}
		value, align := one[colon + 1:], ""
		comma := find(value, ',')
		whole := value
		if comma >= 0 {
			value, align = value[:comma], value[comma + 1:]
		}
		switch one[:colon] {
		case "vertical":
			if whole == "rl" || whole == "lr" {
				put(vm, cue, CUE_VERTICAL, whole) or_return
			}
		case "line":
			number, is_percent := percent_read(value)
			if !is_percent {
				number = decimal_read(value, true) or_continue
			}
			if comma >= 0 {
				if align == "" || !is_word(CUE_WORDS[CUE_LINE_ALIGN], align) {
					continue
				}
				put(vm, cue, CUE_LINE_ALIGN, align) or_return
			}
			slot(cue, CUE_LINE)^, slot(cue, CUE_SNAPS)^ = js.number_value(number), js.bool_value(!is_percent)
		case "position":
			number := percent_read(value) or_continue
			if comma >= 0 {
				if align == "" || align == "auto" || !is_word(CUE_WORDS[CUE_POSITION_ALIGN], align) {
					continue
				}
				put(vm, cue, CUE_POSITION_ALIGN, align) or_return
			}
			slot(cue, CUE_POSITION)^ = js.number_value(number)
		case "size":
			slot(cue, CUE_SIZE)^ = js.number_value(percent_read(whole) or_continue)
		case "align":
			if is_word(CUE_WORDS[CUE_ALIGN], whole) {
				put(vm, cue, CUE_ALIGN, whole) or_return
			}
		}
	}
}

// -- The text of a cue --

/*
What is in the text of a cue as nodes, which are others each time.
https://w3c.github.io/webvtt/#cue-text-parsing-rules https://w3c.github.io/webvtt/#dom-construction-rules
*/
@(private)
cue_as_html :: proc "contextless" (vm: ^VM, this: Value, args: []Value) -> (result: Value, ok: bool) {
	d, cue := this_record(vm, this, .Cue) or_return
	text := js.string_utf8(vm, js.as_string(slot(cue, CUE_TEXT)^)) or_return
	js.burn(vm, len(text) >> 3) or_return
	top := fragment_make(d) or_return
	result = js.keep(vm, wrap(d, top) or_return) // which holds all that comes into it
	b := js.vm_new_buffer(vm, 2 * len(text) + 8) or_return // what a reference means can be longer than itself, but not that much
	js.keep(vm, js.object_value(b))
	into := b.bytes[:b.length]
	if text == "" {
		html.link(doc(d), text_make(d, "") or_return, top, 0)
		return result, true
	}
	up, depth := top, 0
	for rest := text; rest != ""; {
		js.burn(vm, 2) or_return
		if rest[0] != '<' {
			to := find(rest, '<')
			words := rest[:to] if to >= 0 else rest
			rest = rest[len(words):]
			html.link(doc(d), text_make(d, references_decode(d, into, words)) or_return, up, 0)
			continue
		}
		to := find(rest, '>')
		tag := rest[1:to] if to >= 0 else rest[1:]
		rest = rest[to + 1:] if to >= 0 else ""
		if tag != "" && tag[0] == '/' {
			if up == top {
				continue
			}
			name, now_ := tag[1:], name_of(d, up)
			if name == now_ {
				up, depth = doc(d).nodes[up].parent, depth - 1
			} else if name == "ruby" && now_ == "rt" {
				up, depth = doc(d).nodes[doc(d).nodes[up].parent].parent, depth - 2
			}
			continue
		}
		if tag != "" && tag[0] >= '0' && tag[0] <= '9' {
			at := tag
			if seconds, is_time := time_read(&at); is_time && at == "" {
				// https://w3c.github.io/webvtt/#webvtt-timestamp
				buffer: [64]u8
				ms := u64(seconds * 1000 + 0.5)
				hours, minutes, whole, part := ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000
				zero :: proc "contextless" (number, below: u64) -> string {return "0" if number < below else ""}
				data := fmt.bprintf(buffer[:], "%s%i:%s%i:%s%i.%s%s%i", zero(hours, 10), hours, zero(minutes, 10), minutes, zero(whole, 10), whole,
					zero(part, 100), zero(part, 10), part)
				html.link(doc(d), pair_make(d, .Instruction, data, "timestamp", "") or_return, up, 0)
			}
			continue
		}
		made := element_open(d, up, tag, into) or_return
		if made != 0 && depth < CUE_DEPTH_MOST { // what is deeper stands beside its parent
			up, depth = made, depth + 1
		}
	}
	return result, true
}

@(private = "file")
CUE_DEPTH_MOST :: html.DEPTH_MOST / 2 // our choice, so that there is still room around it in a page

// The name of the tag that an element was made for, as element_open has made it
@(private = "file")
name_of :: proc "contextless" (d: ^Dom, id: Id) -> string {
	n := &doc(d).nodes[id]
	#partial switch n.tag {
	case .I: return "i"
	case .B: return "b"
	case .U: return "u"
	case .Ruby: return "ruby"
	case .Rt: return "rt"
	}
	if _, is_voice := html.attr(doc(d), id, "title"); is_voice {
		return "v"
	}
	_, is_lang := html.attr(doc(d), id, "lang")
	return "lang" if is_lang else "c"
}

// Makes what a start tag stands for, without its < and >, or 0 if there is no such tag.
@(private = "file")
element_open :: proc "contextless" (d: ^Dom, up: Id, tag: string, into: []u8) -> (id: Id, ok: bool) {
	to := 0
	for to < len(tag) && !is_blank(tag[to]) {
		to += 1
	}
	words, note := tag[:to], tag[to:]
	name, classes := words, ""
	if dot := find(words, '.'); dot >= 0 {
		name, classes = words[:dot], words[dot:]
	}
	element := "span"
	switch name {
	case "c", "v", "lang":
	case "i", "b", "u", "ruby": element = name
	case "rt":
		if doc(d).nodes[up].tag != .Ruby {
			return 0, true
		}
		element = name
	case: return 0, true
	}
	id = element_make(d, element) or_return
	html.link(doc(d), id, up, 0)
	count := 0
	for i in 0 ..< len(classes) {
		if classes[i] != '.' {
			if count > 0 && classes[i - 1] == '.' {
				into[count] = ' '
				count += 1
			}
			into[count] = classes[i]
			count += 1
		}
	}
	if count > 0 {
		attr_put(d, id, "class", string(into[:count])) or_return
	}
	if name == "v" || name == "lang" { // with one space for several, and none around it
		said := transmute([]u8)references_decode(d, into, note)
		count = 0
		for c, i in said {
			if !is_blank(c) {
				if count > 0 && is_blank(said[i - 1]) {
					into[count] = ' '
					count += 1
				}
				into[count] = c
				count += 1
			}
		}
		attr_put(d, id, "title" if name == "v" else "lang", string(into[:count])) or_return
	}
	return id, true
}

@(private = "file")
references_decode :: proc "contextless" (d: ^Dom, into: []u8, text: string) -> string {
	count := 0
	for at := 0; at < len(text); {
		if text[at] == '&' {
			meant, size, used := html.reference_of(&d.parser, text[at + 1:])
			if used > 0 {
				count += copy(into[count:], meant[:size])
				at += 1 + used
				continue
			}
		}
		into[count] = text[at]
		count += 1
		at += 1
	}
	return string(into[:count])
}

@(private)
CUE_ROWS := [?]js.Accessor_Row {
	{"track", cue_get, nil, CUE_TRACK}, {"id", cue_get, cue_set, CUE_ID}, {"startTime", cue_get, cue_set, CUE_START}, {"endTime", cue_get, cue_set, CUE_END},
	{"pauseOnExit", cue_get, cue_set, CUE_PAUSES},
}
@(private)
VTT_METHODS := [?]js.Method{{"getCueAsHTML", cue_as_html, 0}}
@(private)
VTT_ROWS := [?]js.Accessor_Row {
	{"vertical", cue_get, cue_set, CUE_VERTICAL}, {"snapToLines", cue_get, cue_set, CUE_SNAPS}, {"line", cue_get, cue_set, CUE_LINE},
	{"lineAlign", cue_get, cue_set, CUE_LINE_ALIGN}, {"position", cue_get, cue_set, CUE_POSITION}, {"positionAlign", cue_get, cue_set, CUE_POSITION_ALIGN},
	{"size", cue_get, cue_set, CUE_SIZE}, {"align", cue_get, cue_set, CUE_ALIGN}, {"text", cue_get, cue_set, CUE_TEXT},
}
