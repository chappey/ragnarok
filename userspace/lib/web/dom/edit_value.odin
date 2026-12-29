#+vet !unused-procedures
package dom

import "lib:encoding/hex"
import "lib:strings"
import "lib:web/css"
import "lib:web/html"
import "lib:web/js"

/*
How text looks, for the commands that change it. A command has a value for each node: the one that an element asks for itself,
which is the "specified command value", and the one that counts for the node, the "effective command value".
https://w3c.github.io/editing/docs/execCommand/#inline-formatting-command-definitions
*/

// The number of a text in `Edit.values`, so that equal ones have the same. 0 is null.
@(private)
Val :: distinct u16

@(private)
val_of :: proc "contextless" (e: ^Edit, text: string) -> Val {
	if e.failed {
		return 0
	}
	spend(e.d, e.value_count >> 3 + len(text) >> 6)
	for s, i in e.values[1:e.value_count] {
		if string(e.bytes[s.at:][:s.count]) == text {
			return Val(i + 1)
		}
	}
	if e.value_count == EDIT_VALUES_MOST || e.byte_count + len(text) > EDIT_BYTES_MOST {
		check(e, js.throw_range(&e.d.vm, "The values of the command are too long"))
		return 0
	}
	copy(e.bytes[e.byte_count:], text)
	e.values[e.value_count] = {u32(e.byte_count), u32(len(text))}
	e.byte_count += len(text)
	e.value_count += 1
	return Val(e.value_count - 1)
}

@(private)
val_from :: proc "contextless" (e: ^Edit, s: ^js.String) -> Val {
	taken := 0
	text, ok := text_take(e.d, s, &taken)
	return val_of(e, text) if check(e, ok) else 0
}

// It stays where it is until the end of the command.
@(private)
val_text :: proc "contextless" (e: ^Edit, v: Val) -> string {
	s := e.values[v]
	return string(e.bytes[s.at:][:s.count])
}

// -- Styles of elements --

// What an element says in its attribute `style` for that property, or null
@(private)
own_style :: proc "contextless" (e: ^Edit, id: Id, name: string) -> (v: Val) {
	text, _ := attr_of(e.d, id, "style")
	if text == "" {
		return 0
	}
	b := &e.d.block
	css.block_open(b, &e.d.view.c, text)
	if value, _ := css.block_get(b, name); value != "" {
		v = val_of(e, value)
	}
	spend(e.d, b.work)
	css.block_close(b)
	return
}

// Without a text it is taken away, and the attribute with it if nothing is left in that.
@(private)
own_style_put :: proc "contextless" (e: ^Edit, id: Id, name, text: string) {
	before, has := attr_of(e.d, id, "style")
	if e.failed || text == "" && !has {
		return
	}
	b := &e.d.block
	css.block_open(b, &e.d.view.c, before)
	is_same := false
	if text == "" {
		value, _ := css.block_get(b, name)
		is_same = value == "" && before != ""
	}
	if !is_same {
		css.block_set(b, name, text)
	}
	made := css.block_text(b)
	fits := css.block_fits(b)
	spend(e.d, b.work)
	css.block_close(b)
	switch {
	case is_same:
	case !fits:      check(e, js.throw_range(&e.d.vm, "The style is too long"))
	case made == "": attr_leave(e, id, "style")
	case:            e.changed |= check(e, attr_put(e.d, id, "style", made))
	}
}

// How many properties an element has in its attribute `style`, and whether all of their names begin with one of those
@(private)
own_styles :: proc "contextless" (e: ^Edit, id: Id, names: ..string) -> (count: int, some, only: bool) {
	text, _ := attr_of(e.d, id, "style")
	if text == "" {
		return 0, false, true
	}
	b := &e.d.block
	css.block_open(b, &e.d.view.c, text)
	count, only = b.count, true
	for i in 0 ..< count {
		name := css.block_name(b, i)
		fits := false
		for one in names {
			fits |= has_prefix(name, one)
		}
		some |= fits
		only &= fits
	}
	spend(e.d, b.work)
	css.block_close(b)
	return
}

@(private)
Command_Property :: enum u8 {
	None,
	Weight,
	Slant,
	Family,
	Size,
	Color,
	Back,
}

@(private, rodata)
PROPERTY_NAMES := [Command_Property]string {
	.None = "", .Weight = "font-weight", .Slant = "font-style", .Family = "font-family", .Size = "font-size", .Color = "color", .Back = "background-color",
}

// The words for sizes of fonts from 1 to 7, and how large those are
@(private, rodata)
SIZE_WORDS := [7]string{"x-small", "small", "medium", "large", "x-large", "xx-large", "xxx-large"}
@(private, rodata)
SIZE_PIXELS := [7]string{"10px", "13px", "16px", "18px", "24px", "32px", "48px"}

@(private = "file")
size_index :: proc "contextless" (text: string) -> int {
	for word, i in SIZE_WORDS {
		if word == text {
			return i
		}
	}
	return -1
}

/*
https://html.spec.whatwg.org/multipage/rendering.html#rules-for-parsing-a-legacy-font-size, but not `ok` if anything stands
behind the number. `index` is from 0 on.
*/
@(private)
size_read :: proc "contextless" (value: string) -> (index: int, ok: bool) {
	text := strings.trim(value)
	sign := u8(0)
	if text != "" && (text[0] == '+' || text[0] == '-') {
		sign = text[0]
		text = text[1:]
	}
	at, number := 0, 0
	for at < len(text) && html.is_digit(text[at]) {
		number = min(number * 10 + int(text[at] - '0'), 100)
		at += 1
	}
	digits :: proc "contextless" (text: string, from: int) -> (at: int) {
		for at = from; at < len(text) && html.is_digit(text[at]); {
			at += 1
		}
		return
	}
	if at == 0 {
		return
	}
	if at < len(text) && text[at] == '.' {
		end := digits(text, at + 1)
		if end == at + 1 {
			return
		}
		at = end
	}
	if at < len(text) && (text[at] == 'e' || text[at] == 'E') {
		from := at + 1
		if from < len(text) && (text[from] == '+' || text[from] == '-') {
			from += 1
		}
		end := digits(text, from)
		if end == from {
			return
		}
		at = end
	}
	if at != len(text) {
		return
	}
	number = 3 + number if sign == '+' else 3 - number if sign == '-' else number
	return clamp(number, 1, 7) - 1, true
}

// "legacy font size for" a size, as a digit, or "" if there is none
@(private)
size_legacy :: proc "contextless" (size: string) -> string {
	digits := "1234567"
	if index, ok := size_read(size); ok {
		return digits[index:][:1]
	}
	if index := size_index(size); index >= 0 {
		return digits[index:][:1]
	}
	at := 0
	number := f64(0)
	part := f64(0)
	for ; at < len(size) && (html.is_digit(size[at]) || size[at] == '.' && part == 0 && at > 0); at += 1 {
		if size[at] == '.' {
			part = 1
			continue
		}
		number = number * 10 + f64(size[at] - '0')
		part *= 10
	}
	number /= max(part, 1)
	switch size[at:] {
	case "px":
	case "pt": number *= 96.0 / 72
	case "pc": number *= 16
	case "in": number *= 96
	case "cm": number *= 96 / 2.54
	case "mm": number *= 96 / 25.4
	case: return ""
	}
	if at == 0 {
		return ""
	}
	pixels := f64(int(min(number, 1e6)))
	@(static, rodata) half_ways := [6]f64{11.5, 14.5, 17, 21, 28, 40}
	for half_way, i in half_ways {
		if pixels < half_way {
			return digits[i:][:1]
		}
	}
	return "7"
}

// A color as `equals` compares it. `currentcolor` is none, and what is no color changes nothing, so it is as black as the text.
@(private = "file")
color_known :: proc "contextless" (text: string) -> (color: u32, has: bool) {
	if html.same(text, "currentcolor") {
		return
	}
	color, has = css.color_parse(text)
	return color if has else 0xFF00_0000, true
}

// "equivalent values"
@(private)
equals :: proc "contextless" (e: ^Edit, c: Command, a, b: Val) -> bool {
	if a == b {
		return true
	}
	if a == 0 || b == 0 {
		return false
	}
	#partial switch COMMANDS[c].property {
	case .Weight:
		weight :: proc "contextless" (text: string) -> string {
			return "700" if text == "bold" else "400" if text == "normal" else text
		}
		return weight(val_text(e, a)) == weight(val_text(e, b))
	case .Color, .Back:
		one, has_one := color_known(val_text(e, a))
		two, has_two := color_known(val_text(e, b))
		return has_one == has_two && one == two
	}
	return false
}

// "loosely equivalent values"
@(private)
nearly_equals :: proc "contextless" (e: ^Edit, c: Command, a, b: Val) -> bool {
	if equals(e, c, a, b) {
		return true
	}
	if c != .Font_Size || a == 0 || b == 0 {
		return false
	}
	fits :: proc "contextless" (word, size: string) -> bool {
		index := size_index(word)
		return index >= 0 && SIZE_PIXELS[index] == size
	}
	return fits(val_text(e, a), val_text(e, b)) || fits(val_text(e, b), val_text(e, a))
}

// -- Values of nodes --

@(private = "file")
computed_val :: proc "contextless" (e: ^Edit, s: ^css.Style, name: string) -> Val {
	buffer: [128]u8
	text, _ := css.computed(&e.d.view.c, s, name, 0, 0, buffer[:])
	return val_of(e, text)
}

// The style that counts for an element. One that is not shown has none of its own here.
@(private = "file")
look_near :: proc "contextless" (e: ^Edit, id: Id) -> ^css.Style {
	for at := id; is_element(e, at); at = up_from(e, at) {
		if s := look_of(e, at); s != nil {
			return s
		}
	}
	return nil
}

@(private = "file")
is_link :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	return is_tag(e, id, .A) && has_attr(e.d, id, "href")
}

/*
The names of the fonts of an element. A style here only knows of which kind its font is, so the names are those that the next
element around it says that asks for one, unless a sheet did: then that kind has to do.
*/
@(private = "file")
family_val :: proc "contextless" (e: ^Edit, id: Id) -> Val {
	for at := id; is_element(e, at); at = up_from(e, at) {
		if v := specified_val(e, at, .Font_Name); v != 0 && !html.same(val_text(e, v), "inherit") {
			return v
		}
		s := look_of(e, at)
		if s == nil {
			continue
		}
		up := up_from(e, at)
		around := look_near(e, up)
		if around == nil || around.family != s.family {
			return computed_val(e, s, PROPERTY_NAMES[.Family])
		}
	}
	return 0
}

// "effective command value"
@(private)
effective_val :: proc "contextless" (e: ^Edit, id: Id, c: Command) -> Val {
	at := id if is_element(e, id) else up_from(e, id)
	if !is_element(e, at) || e.failed {
		return 0
	}
	#partial switch c {
	case .Create_Link, .Unlink:
		for ; at != 0; at = up_from(e, at) {
			if is_link(e, at) {
				href, _ := attr_of(e.d, at, "href")
				return val_of(e, href)
			}
		}
		return 0
	case .Subscript, .Superscript:
		is_sub, is_sup := false, false
		for ; at != 0 && !is_block(e, at); at = up_from(e, at) {
			is_sub |= is_tag(e, at, .Sub)
			is_sup |= is_tag(e, at, .Sup)
		}
		return val_of(e, "mixed") if is_sub && is_sup else val_of(e, "subscript") if is_sub else val_of(e, "superscript") if is_sup else 0
	case .Strikethrough, .Underline:
		line := css.Decoration.Through if c == .Strikethrough else .Underline
		for ; is_element(e, at); at = up_from(e, at) {
			if s := look_of(e, at); s != nil && line in s.decoration {
				return val_of(e, "line-through" if c == .Strikethrough else "underline")
			}
		}
		return 0
	case .Font_Name: return family_val(e, at)
	}
	property := COMMANDS[c].property
	s := look_near(e, at)
	if property == .None || s == nil {
		return 0
	}
	if property == .Back {
		for s.color[.Background_Color] == 0 && is_element(e, up_from(e, at)) {
			at = up_from(e, at)
			s = look_near(e, at)
			if s == nil {
				return 0
			}
		}
	}
	return computed_val(e, s, PROPERTY_NAMES[property])
}

// "specified command value"
@(private)
specified_val :: proc "contextless" (e: ^Edit, id: Id, c: Command) -> Val {
	if e.failed {
		return 0
	}
	#partial switch c {
	case .Back_Color, .Hilite_Color:
		if !is_inline_word(e, id) {
			return 0
		}
	case .Create_Link, .Unlink:
		if is_link(e, id) {
			href, _ := attr_of(e.d, id, "href")
			return val_of(e, href)
		}
		return 0
	case .Subscript, .Superscript: return val_of(e, "superscript") if is_tag(e, id, .Sup) else val_of(e, "subscript") if is_tag(e, id, .Sub) else 0
	case .Strikethrough, .Underline:
		name := "line-through" if c == .Strikethrough else "underline"
		if v := own_style(e, id, "text-decoration"); v != 0 {
			return val_of(e, name) if strings.find_fold(val_text(e, v), name) >= 0 else 0
		}
		has := is_tag(e, id, .S, .Strike) if c == .Strikethrough else is_tag(e, id, .U)
		return val_of(e, name) if has else 0
	}
	property := COMMANDS[c].property
	if property == .None {
		return 0
	}
	if v := own_style(e, id, PROPERTY_NAMES[property]); v != 0 {
		return v
	}
	#partial switch tag_of(e, id) {
	case .Font:
		name := "color" if property == .Color else "face" if property == .Family else "size" if property == .Size else ""
		value, has := attr_of(e.d, id, name)
		if name == "" || !has {
			return 0
		}
		if property != .Size {
			return val_of(e, value)
		}
		end := 0
		text := strings.trim(value)
		if text != "" && (text[0] == '-' || text[0] == '+') {
			end = 1
		}
		for end < len(text) && html.is_digit(text[end]) {
			end += 1
		}
		if index, ok := size_read(text[1:end] if end > 0 && text[0] == '+' else text[:end]); ok {
			return val_of(e, SIZE_WORDS[index if text[0] != '-' else 0])
		}
	case .B, .Strong:
		if property == .Weight {
			return val_of(e, "bold")
		}
	case .I, .Em:
		if property == .Slant {
			return val_of(e, "italic")
		}
	}
	return 0
}

@(private)
is_modifiable :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	if !has_trait(e, id, .Modifies) {
		return false
	}
	more := int(node(e, id).attr_count) - int(has_attr(e.d, id, "style"))
	#partial switch tag_of(e, id) {
	case .Font: more -= int(has_attr(e.d, id, "color")) + int(has_attr(e.d, id, "face")) + int(has_attr(e.d, id, "size"))
	case .A:    more -= int(has_attr(e.d, id, "href"))
	}
	return more == 0
}

@(private)
is_simple_modifiable :: proc "contextless" (e: ^Edit, id: Id) -> bool {
	if !has_trait(e, id, .Modifies) || node(e, id).attr_count > 1 {
		return false
	}
	if node(e, id).attr_count == 0 {
		return true
	}
	tag := tag_of(e, id)
	if !has_attr(e.d, id, "style") {
		return tag == .A && has_attr(e.d, id, "href") || tag == .Font && (has_attr(e.d, id, "color") || has_attr(e.d, id, "face") || has_attr(e.d, id, "size"))
	}
	count, _, _ := own_styles(e, id)
	if count != 1 {
		return count == 0
	}
	line := own_style(e, id, "text-decoration")
	#partial switch tag {
	case .B, .Strong: return own_style(e, id, "font-weight") != 0
	case .I, .Em:     return own_style(e, id, "font-style") != 0
	case .A, .Font, .Span:
		if line == 0 {
			return true
		}
	case .S, .Strike, .U:
	case: return false
	}
	if line == 0 {
		return false
	}
	switch val_text(e, line) {
	case "line-through", "underline", "overline", "none": return true
	}
	return false
}

// -- Changing values --

// Swaps an element with the only one in it that has the value, or the only one in that and so on.
@(private = "file")
modifiers_reorder :: proc "contextless" (e: ^Edit, id: Id, c: Command, v: Val) {
	has_it :: proc "contextless" (e: ^Edit, id: Id, c: Command, v: Val) -> bool {
		return is_simple_modifiable(e, id) && equals(e, c, specified_val(e, id, c), v)
	}
	at := id
	for is_modifiable(e, at) && first_in(e, at) != 0 && first_in(e, at) == last_in(e, at) && is_modifiable(e, first_in(e, at)) && !has_it(e, at, c, v) && step(e) {
		at = first_in(e, at)
	}
	if at == id || !has_it(e, at, c, v) || !nearly_equals(e, c, effective_val(e, at, c), v) {
		return
	}
	for first_in(e, at) != 0 && step(e) {
		node_move(e, first_in(e, at), up_from(e, at), at)
	}
	node_add(e, at, up_from(e, id), next_to(e, id))
	node_move(e, id, at, 0)
}

// What the text in a node looks like, to make it so again once the node is somewhere else
@(private)
Record :: struct {
	id:     Id,
	values: [len(RECORDED)]Val,
}

@(private, rodata)
RECORDED := [9]Command{.Subscript, .Bold, .Font_Name, .Font_Size, .Fore_Color, .Hilite_Color, .Italic, .Strikethrough, .Underline}

@(private = "file")
specified_near :: proc "contextless" (e: ^Edit, id: Id, c: Command) -> Val {
	for at := id if is_element(e, id) else up_from(e, id); is_element(e, at) && step(e); at = up_from(e, at) {
		if v := specified_val(e, at, c); v != 0 {
			return v
		}
	}
	return 0
}

// "record the values" of nodes. They are there until `record_count` is set back.
@(private)
values_record :: proc "contextless" (e: ^Edit, nodes: ..Id) -> []Record {
	mark := e.record_count
	for id in nodes {
		if !step(e) {
			break
		}
		if e.record_count == EDIT_RECORDS_MOST {
			check(e, js.throw_range(&e.d.vm, "Too much is selected"))
			break
		}
		r := &e.records[e.record_count]
		e.record_count += 1
		r.id = id
		for c, i in RECORDED {
			r.values[i] = specified_near(e, id, c)
		}
	}
	return e.records[mark:e.record_count]
}

// "restore the values"
@(private)
values_restore :: proc "contextless" (e: ^Edit, records: []Record) {
	for &r in records {
		for c, i in RECORDED {
			if !step(e) {
				return
			}
			now, was := specified_near(e, r.id, c), r.values[i]
			if was == 0 && now != 0 {
				value_push_down(e, r.id, c, 0)
			} else if !equals(e, c, now, was) {
				value_force(e, r.id, c, was)
			}
		}
	}
}

// "clear the value" of an element, which can be gone after that. Its children are in its place then.
@(private)
value_clear :: proc "contextless" (e: ^Edit, id: Id, c: Command) {
	if (c == .Subscript || c == .Superscript) && is_element(e, id) && is_editable(e, id) {
		switch val_text(e, own_style(e, id, "vertical-align")) {
		case "sub", "super":
			own_style_put(e, id, "vertical-align", "")
			if is_tag(e, id, .Span) && node(e, id).attr_count == 0 {
				node_unwrap(e, id)
				return
			}
		}
	}
	if !is_editable(e, id) || specified_val(e, id, c) == 0 {
		return
	}
	if is_simple_modifiable(e, id) {
		for first_in(e, id) != 0 && step(e) {
			node_move(e, first_in(e, id), up_from(e, id), id)
		}
		node_drop(e, id)
		return
	}
	#partial switch c {
	case .Strikethrough, .Underline:
		name := "line-through" if c == .Strikethrough else "underline"
		text := val_text(e, own_style(e, id, "text-decoration"))
		if at := strings.find_fold(text, name); at >= 0 {
			buffer: [128]u8
			count := copy(buffer[:], text[:at])
			count += copy(buffer[count:], text[at + len(name):])
			own_style_put(e, id, "text-decoration", strings.trim(string(buffer[:count])))
		}
	case .Create_Link, .Unlink:
		if is_tag(e, id, .A) {
			attr_leave(e, id, "href")
		}
	}
	if property := COMMANDS[c].property; property != .None {
		own_style_put(e, id, PROPERTY_NAMES[property], "")
	}
	if is_tag(e, id, .Font) {
		#partial switch c {
		case .Fore_Color: attr_leave(e, id, "color")
		case .Font_Name:  attr_leave(e, id, "face")
		case .Font_Size:  attr_leave(e, id, "size")
		}
	}
	if specified_val(e, id, c) != 0 {
		node_rename(e, id, .Span)
	}
}

// "push down values": what an element around a node asks for is asked for by the others in it, and no longer by that.
@(private)
value_push_down :: proc "contextless" (e: ^Edit, id: Id, c: Command, v: Val) {
	if !is_element(e, up_from(e, id)) || nearly_equals(e, c, effective_val(e, id, c), v) {
		return
	}
	mark := e.id_count
	defer e.id_count = mark
	for at := up_from(e, id); is_element(e, at) && is_editable(e, at) && !nearly_equals(e, c, effective_val(e, at, c), v) && step(e); at = up_from(e, at) {
		list_add(e, at)
	}
	around := list_since(e, mark)
	if len(around) == 0 {
		return
	}
	top := around[len(around) - 1]
	pushed := specified_val(e, top, c)
	if pushed == 0 && v != 0 || v != 0 && !nearly_equals(e, c, effective_val(e, up_from(e, top), c), v) {
		return
	}
	for i := len(around) - 1; i >= 0 && step(e); i -= 1 {
		at := around[i]
		inner := around[i - 1] if i > 0 else 0
		had := e.id_count
		kids := kids_list(e, at)
		if own := specified_val(e, at, c); own != 0 {
			pushed = own
			value_clear(e, at, c)
		}
		for kid in kids {
			if kid == id || kid == inner {
				continue
			}
			if is_element(e, kid) {
				if own := specified_val(e, kid, c); own != 0 && !equals(e, c, pushed, own) {
					continue
				}
			}
			value_force(e, kid, c, pushed)
		}
		e.id_count = had
	}
}

@(private = "file")
simple_color :: proc "contextless" (e: ^Edit, v: Val, into: ^[7]u8) -> (text: string, ok: bool) {
	color := css.color_parse(val_text(e, v)) or_return
	if color >> 24 != 0xFF {
		return
	}
	into[0] = '#'
	for i in uint(0) ..< 6 {
		into[1 + i] = hex.digit(u8(color >> (20 - 4 * i) & 15))
	}
	return string(into[:]), true
}

// The element that gives a value to what is in it, as old pages did it, or else a <span>
@(private = "file")
giver_make :: proc "contextless" (e: ^Edit, c: Command, v: Val) -> Id {
	text := val_text(e, v)
	plain := !e.d.editing.with_css
	give :: proc "contextless" (e: ^Edit, tag: html.Tag, name, value: string) -> Id {
		id := node_make(e, tag)
		if !e.failed {
			e.changed |= check(e, attr_put(e.d, id, name, value))
		}
		return id
	}
	#partial switch c {
	case .Bold:
		if plain && (text == "bold" || text == "700") {
			return node_make(e, .B)
		}
	case .Italic:
		if plain && text == "italic" {
			return node_make(e, .I)
		}
	case .Strikethrough:
		if plain && text == "line-through" {
			return node_make(e, .Strike if e.is_asked else .S) // as browsers do it
		}
	case .Underline:
		if plain && text == "underline" {
			return node_make(e, .U)
		}
	case .Fore_Color:
		room: [7]u8
		if color, ok := simple_color(e, v, &room); plain && ok {
			return give(e, .Font, "color", color)
		}
	case .Font_Name:
		if plain {
			return give(e, .Font, "face", text)
		}
	case .Font_Size:
		if index := size_index(text); index >= 0 && (plain || index == 6) {
			return give(e, .Font, "size", size_legacy(text))
		}
	case .Create_Link, .Unlink: return give(e, .A, "href", text)
	case .Subscript, .Superscript: return node_make(e, .Sub if text == "subscript" else .Sup)
	}
	return node_make(e, .Span)
}

/*
"force the value" of a node, with elements around it. What cannot be in a <span> has that done to its children instead, and what
is in them, so there is a list of those to do.
*/
@(private)
value_force :: proc "contextless" (e: ^Edit, id: Id, c: Command, v: Val) {
	if v == 0 {
		return
	}
	mark := e.id_count
	defer e.id_count = mark
	list_add(e, id)
	for e.id_count > mark && step(e) {
		e.id_count -= 1
		at := e.ids[e.id_count]
		if !value_force_one(e, at, c, v) {
			continue
		}
		for kid := last_in(e, at); kid != 0 && step(e); kid = before_it(e, kid) { // the first of them is done next
			if is_element(e, kid) {
				if own := specified_val(e, kid, c); own != 0 && !equals(e, c, v, own) {
					continue
				}
			}
			list_add(e, kid)
		}
	}
}

@(private = "file")
value_force_one :: proc "contextless" (e: ^Edit, id: Id, c: Command, v: Val) -> (does_kids: bool) {
	if up_from(e, id) == 0 {
		return
	}
	fits := can_hold(e, id, 0, .Span)
	if fits {
		if before_it(e, id) != 0 {
			modifiers_reorder(e, before_it(e, id), c, v)
		}
		if next_to(e, id) != 0 {
			modifiers_reorder(e, next_to(e, id), c, v)
		}
		one := [1]Id{id}
		nodes_wrap(e, one[:], {kind = .Value, command = c, value = v})
	}
	if e.failed || is_invisible(e, id) || nearly_equals(e, c, effective_val(e, id, c), v) {
		return
	}
	if !fits {
		return true
	}
	if c == .Create_Link || c == .Unlink {
		for at := up_from(e, id); at != 0 && step(e); at = up_from(e, at) {
			if is_tag(e, at, .A) {
				at = node_rename(e, at, .Span)
			}
		}
	}
	made := giver_make(e, c, v)
	node_add(e, made, up_from(e, id), id)
	if e.failed {
		return
	}
	if property := COMMANDS[c].property; property != .None && !nearly_equals(e, c, effective_val(e, made, c), v) {
		own_style_put(e, made, PROPERTY_NAMES[property], val_text(e, v))
	}
	if (c == .Strikethrough || c == .Underline) && effective_val(e, made, c) != v {
		own_style_put(e, made, "text-decoration", val_text(e, v))
	}
	node_move(e, id, made, 0)
	if is_element(e, id) && !equals(e, c, effective_val(e, id, c), v) {
		node_move(e, id, up_from(e, made), made)
		node_drop(e, made)
		return true
	}
	return
}

// Splits the texts in which the selection begins and ends, so that it has whole ones.
@(private)
selection_split :: proc "contextless" (e: ^Edit) {
	start, end := starts(e), ends(e)
	if is_text(e, start.node) && is_editable(e, start.node) && start.offset != 0 && start.offset != node_length(e.d, start.node) {
		made, ok := split(e.d, start.node, start.offset)
		if !check(e, ok) {
			return
		}
		select(e, {made, 0}, {made, end.offset - start.offset} if end.node == start.node else ends(e))
	}
	start, end = starts(e), ends(e)
	if is_text(e, end.node) && is_editable(e, end.node) && end.offset != 0 && end.offset != node_length(e.d, end.node) {
		_, ok := split(e.d, end.node, end.offset)
		check(e, ok)
		select(e, start, end)
	}
}

// "set the selection's value"
@(private)
selection_value_set :: proc "contextless" (e: ^Edit, c: Command, v: Val) {
	what := &COMMANDS[c]
	if formattable_first(e) == 0 {
		if e.failed {
			return
		}
		if what.active != {} {
			state_keep(e, c, is_active(e, c, v))
		}
		if c == .Subscript {
			state_forget(e, .Superscript)
		} else if c == .Superscript {
			state_forget(e, .Subscript)
		}
		if v == 0 {
			value_keep(e, c, 0)
		} else if c == .Create_Link || .Has_Value in what.flags {
			value_keep(e, c, v)
		}
		return
	}
	selection_split(e)
	mark := e.id_count
	defer e.id_count = mark
	is_editable_element :: proc "contextless" (e: ^Edit, id: Id) -> bool {
		return is_element(e, id) && is_editable(e, id)
	}
	for id in covered_list(e, is_editable_element) {
		value_clear(e, id, c)
	}
	e.id_count = mark
	for id in covered_list(e, is_editable) {
		if !step(e) {
			return
		}
		value_push_down(e, id, c, v)
		if can_hold(e, id, 0, .Span) {
			e.is_asked = true
			value_force(e, id, c, v)
			e.is_asked = false
		}
	}
}

// -- What the next text will be --

/*
With a caret, a command changes nothing but what is typed next. That is noted until something else is selected.
https://w3c.github.io/editing/docs/execCommand/#state-override
*/
@(private)
kept_look :: proc "contextless" (e: ^Edit) -> ^Editing {
	k := &e.d.editing
	if at := ([2]Spot{starts(e), ends(e)}); k.at != at {
		k.known, k.at = {}, at
		for &v in k.values {
			v = js.UNDEFINED
		}
	}
	return k
}

@(private = "file")
kept_place :: proc "contextless" (c: Command) -> (which: Kept_Value, has: bool) {
	#partial switch c {
	case .Create_Link:              return .Link, true
	case .Font_Name:                return .Font, true
	case .Font_Size:                return .Size, true
	case .Fore_Color:               return .Color, true
	case .Back_Color, .Hilite_Color: return .Back, true
	}
	return
}

@(private)
state_keep :: proc "contextless" (e: ^Edit, c: Command, on: bool) {
	k := kept_look(e)
	k.known += {c}
	k.on -= {c}
	if on {
		k.on += {c}
	}
}

@(private = "file")
state_forget :: proc "contextless" (e: ^Edit, c: Command) {
	kept_look(e).known -= {c}
}

@(private)
state_kept :: proc "contextless" (e: ^Edit, c: Command) -> (on, has: bool) {
	k := kept_look(e)
	return c in k.on, c in k.known
}

// 0 forgets it.
@(private)
value_keep :: proc "contextless" (e: ^Edit, c: Command, v: Val) {
	k := kept_look(e)
	which := kept_place(c) or_else nil
	if _, has := kept_place(c); !has || e.failed {
		return
	}
	k.values[which] = js.UNDEFINED
	if v != 0 {
		s := js.string_new(&e.d.vm, val_text(e, v))
		if check(e, s != nil) {
			k.values[which] = js.string_value(s)
		}
	}
}

@(private)
value_kept :: proc "contextless" (e: ^Edit, c: Command) -> Val {
	k := kept_look(e)
	which, has := kept_place(c)
	if !has || k.values[which] == js.UNDEFINED {
		return 0
	}
	return val_from(e, js.as_string(k.values[which]))
}

// How the text at the selection looks, or is to look: what `Kept` says of each command
@(private)
Kept :: struct {
	known, on: bit_set[Command; u64],
	values:    [Kept_Value]Val, // 0: nothing is known
}

@(private, rodata)
KEPT_STATES := [6]Command{.Bold, .Italic, .Strikethrough, .Subscript, .Superscript, .Underline}
@(private, rodata)
KEPT_VALUES := [Kept_Value]Command{.Link = .Create_Link, .Font = .Font_Name, .Size = .Font_Size, .Color = .Fore_Color, .Back = .Hilite_Color}

// "record current overrides"
@(private)
kept_record :: proc "contextless" (e: ^Edit) -> (k: Kept) {
	for c in KEPT_STATES {
		on, has := state_kept(e, c)
		if has {
			k.known += {c}
		}
		if on {
			k.on += {c}
		}
	}
	for c, which in KEPT_VALUES {
		k.values[which] = value_kept(e, c)
	}
	return
}

// "record current states and values"
@(private)
looks_record :: proc "contextless" (e: ^Edit) -> (k: Kept) {
	id := formattable_first(e)
	if id == 0 {
		return
	}
	for c in KEPT_STATES {
		k.known += {c}
		if is_active(e, c, effective_val(e, id, c)) {
			k.on += {c}
		}
	}
	for c, which in KEPT_VALUES {
		k.values[which] = effective_val(e, id, c)
	}
	return
}

// "restore states and values"
@(private)
looks_restore :: proc "contextless" (e: ^Edit, k: Kept) {
	id := formattable_first(e)
	if id == 0 {
		for c in KEPT_STATES {
			if c in k.known {
				state_keep(e, c, c in k.on)
			}
		}
		for c, which in KEPT_VALUES {
			if k.values[which] != 0 {
				value_keep(e, c, k.values[which])
			}
		}
		return
	}
	again :: proc "contextless" (e: ^Edit, id: Id) -> Id {
		first := formattable_first(e)
		return first if first != 0 else id
	}
	if v := k.values[.Link]; v != 0 {
		kept := value_kept(e, .Create_Link)
		if (kept if kept != 0 else effective_val(e, id, .Create_Link)) != v {
			link_make(e, v)
			id = again(e, id)
		}
	}
	for c in KEPT_STATES {
		if c in k.known && is_on(e, c) != (c in k.on) {
			state_switch(e, c)
			id = again(e, id)
		}
	}
	for which in ([4]Kept_Value{.Font, .Size, .Color, .Back}) {
		v, c := k.values[which], KEPT_VALUES[which]
		if v == 0 || e.failed {
			continue
		}
		if which == .Size {
			kept := value_kept(e, c)
			if kept == v || kept == 0 && nearly_equals(e, c, effective_val(e, id, c), v) {
				continue
			}
			index, ok := size_read(size_legacy(val_text(e, v)))
			if !ok {
				continue
			}
			v = val_of(e, SIZE_WORDS[index])
		} else if equals(e, c, value_shown(e, c), v) {
			continue
		}
		selection_value_set(e, c, v)
		id = again(e, id)
	}
}
