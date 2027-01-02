#+vet !unused-procedures
package css

import "lib:strings"
import "lib:web/html"

// Counters. https://www.w3.org/TR/css-lists-3/#auto-numbering
// Left out: @counter-style, symbols(), and the styles of counter_styles.odin in list-style-type.

COUNTERS_MOST :: 128 // our choice: at one place of a page

// The counters at the element that a page is read up to, the innermost last. The caller goes through the page in its
// order and calls counters_enter and counters_leave for each element that has a box.
Counters :: struct {
	quoted: int, // how many quotes are open. https://www.w3.org/TR/css-content-3/#quotes
	list:  [COUNTERS_MOST]Counter,
	count: int,
}

@(private)
Counter :: struct {
	name:   string,
	value:  i32,
	around: Id, // the element that the one that made it is in
	reversed: bool, // list items count it down
	implied: bool, // nothing made it but that something changed it
	is_wall: bool, // no counter, but where an element begins that keeps its counters to itself. `value` is Counters.quoted there
}

GENERATED :: Id(max(u32)) // the owner of what ::before and ::after make

@(private)
LIST_ITEM :: "list-item"

@(private)
counter_function_is :: proc "contextless" (name: string) -> bool {
	return html.same(name, "counter") || html.same(name, "counters")
}

// Whether a value is `none` or a list of names, each of which can have a number behind it. A name can be no word that
// stands for something else. https://www.w3.org/TR/css-values-4/#custom-idents With `reverses` it can also stand in reversed().
@(private)
names_check :: proc "contextless" (c: ^Sheets, from, to: int, numbers: bool, reverses := false) -> (kept: Span, ok: bool) {
	r := Reader{c, from, to}
	count, behind_name := 0, false
	for {
		t := next_solid(&r)
		#partial switch t.kind {
		case .End: return span(from, to), count > 0
		case .Ident:
			name := text_of(c, t.text)
			#partial switch word_find(name) {
			case .None: return span(from, to) if numbers else {}, count == 0 && next_solid(&r).kind == .End // no number is not the same as no word about it
			case .Inherit, .Initial, .Unset, .Revert, .Revert_Layer: return
			}
			if !numbers && (html.same(name, "and") || html.same(name, "or") || html.same(name, "not")) {
				return
			}
			count += 1
			behind_name = true
		case .Function:
			if !reverses || !html.same(text_of(c, t.text), "reversed") {
				return
			}
			name := next_solid(&r)
			if name.kind != .Ident || next_solid(&r).kind != .Close {
				return
			}
			#partial switch word_find(text_of(c, name.text)) {
			case .None, .Inherit, .Initial, .Unset, .Revert, .Revert_Layer: return
			}
			count += 1
			behind_name = true
		case .Number:
			if !numbers || !t.whole || !behind_name {
				return
			}
			behind_name = false
		case: return
		}
	}
}

// The place of the innermost counter of a name, or -1
@(private)
counter_find :: proc "contextless" (all: ^Counters, name: string) -> int {
	for i := all.count - 1; i >= 0; i -= 1 {
		if !all.list[i].is_wall && all.list[i].name == name {
			return i
		}
	}
	return -1
}

// The same, but only if an element may change it: not from inside of one with `contain: style` around it.
// https://www.w3.org/TR/css-contain-2/#containment-style
@(private)
counter_within :: proc "contextless" (all: ^Counters, name: string) -> int {
	at := counter_find(all, name)
	for i := all.count - 1; i > at; i -= 1 {
		if all.list[i].is_wall {
			return -1
		}
	}
	return at
}

// https://www.w3.org/TR/css-lists-3/#instantiate-counter: one that the element before it made is replaced.
@(private)
counter_make :: proc "contextless" (all: ^Counters, one: Counter) -> int {
	at := counter_within(all, one.name)
	if at < 0 || all.list[at].around != one.around {
		if all.count == COUNTERS_MOST {
			return -1
		}
		at = all.count
		all.count += 1
	}
	all.list[at] = one
	return at
}

// What counter-reset, counter-increment or counter-set says about one counter
@(private = "file")
Counter_Change :: struct {
	name:     string,
	value:    i32,
	valued:   bool, // it says a number
	reversed: bool,
}

@(private = "file")
change_next :: proc "contextless" (r: ^Reader) -> (change: Counter_Change, ok: bool) {
	t := next_solid(r)
	#partial switch t.kind {
	case .Ident:
	case .Function:
		t = next_solid(r)
		next_solid(r) // its )
		change.reversed = true
	case: return
	}
	change.name = text_of(r.c, t.text)
	if html.same(change.name, "none") {
		return
	}
	ahead := r^
	if number := next_solid(&ahead); number.kind == .Number {
		change.value, change.valued = integer_read(string(r.c.bytes[number.at:ahead.at]))
		r^ = ahead
	}
	return change, true
}

@(private = "file")
changes_of :: proc "contextless" (c: ^Sheets, text: Span) -> Reader {
	return {c, int(text.at), int(text.at + text.count)}
}

// https://html.spec.whatwg.org/multipage/common-microsyntaxes.html#rules-for-parsing-integers. A Token has not all digits of a large one.
@(private = "file")
integer_read :: proc "contextless" (text: string) -> (value: i32, ok: bool) {
	text := text
	text = strings.trim(text)
	below := text != "" && text[0] == '-'
	if below || text != "" && text[0] == '+' {
		text = text[1:]
	}
	sum := i64(0)
	for digit in transmute([]u8)text {
		if !strings.is_digit(digit) {
			break
		}
		sum = min(sum * 10 + i64(digit - '0'), 1 << 31)
		ok = true
	}
	return i32(clamp(-sum if below else sum, -1 << 31, 1 << 31 - 1)), ok
}

@(private = "file")
integer_attr :: proc "contextless" (c: ^Sheets, id: Id, name: string) -> (value: i32, ok: bool) {
	return integer_read(html.attr(c.d, id, name) or_return)
}

// What a list does to the counter of its items if its style says nothing about counter-reset.
// https://html.spec.whatwg.org/multipage/grouping-content.html#the-ol-element
@(private = "file")
list_begin :: proc "contextless" (c: ^Sheets, id: Id) -> (change: Counter_Change, ok: bool) {
	if id == GENERATED || c.d.nodes[id].space != .None {
		return
	}
	change.name = LIST_ITEM
	#partial switch c.d.nodes[id].tag {
	case .Ul, .Menu, .Dir:
	case .Ol:
		_, change.reversed = html.attr(c.d, id, "reversed")
		if start, has_start := integer_attr(c, id, "start"); has_start {
			change.value = i32(clamp(i64(start) + (1 if change.reversed else -1), -1 << 31, 1 << 31 - 1))
			change.valued = true
		}
	case: return
	}
	return change, true
}

// How much a list item adds to their counter if its style does not name that. https://www.w3.org/TR/css-lists-3/#list-item-counter
@(private = "file")
item_step :: proc "contextless" (c: ^Sheets, s: ^Style, id: Id, reversed: bool) -> i32 {
	if s.word[.Display] != .List_Item || id != GENERATED && c.d.nodes[id].tag == .Summary { // https://html.spec.whatwg.org/multipage/rendering.html#the-details-and-summary-elements
		return 0
	}
	return -1 if reversed else 1
}

// https://html.spec.whatwg.org/multipage/grouping-content.html#attr-li-value
@(private = "file")
item_value :: proc "contextless" (c: ^Sheets, id: Id) -> (value: i32, ok: bool) {
	if id == GENERATED || c.d.nodes[id].tag != .Li || c.d.nodes[id].space != .None {
		return
	}
	return integer_attr(c, id, "value")
}

// The element itself, or the next one around it that has a box: no other one is there for counters
@(private = "file")
boxed :: proc "contextless" (c: ^Sheets, id: Id) -> Id {
	id := id
	for id != 0 && id != GENERATED && c.d.nodes[id].user != 0 && style_of(c, id).word[.Display] == .Contents {
		id = html.flat_parent(c.d, id)
	}
	return id
}

/*
Does what the style of an element, or of its ::before or ::marker, says about counters: `around` is the parent. What comes out is its
number, if it is a list item. https://www.w3.org/TR/css-lists-3/#auto-numbering
*/
counters_enter :: proc "contextless" (c: ^Sheets, all: ^Counters, s: ^Style, owner, around: Id) -> (number: i32) {
	if s.word[.Display] == .Contents {
		return
	}
	around := around
	around = boxed(c, around)
	rare := rare_of(c, s)
	reset :: proc "contextless" (c: ^Sheets, all: ^Counters, s: ^Style, change: Counter_Change, owner, around: Id) {
		value := change.value
		if change.reversed && !change.valued {
			value = reversed_begin(c, s, change.name, owner, around)
		}
		counter_make(all, {name = change.name, value = value, around = around, reversed = change.reversed})
	}
	place :: proc "contextless" (all: ^Counters, name: string, around: Id) -> int {
		at := counter_within(all, name)
		return at if at >= 0 else counter_make(all, {name = name, around = around, implied = true})
	}
	add :: proc "contextless" (one: ^Counter, step: i32) {
		if sum := i64(one.value) + i64(step); sum >= -1 << 31 && sum < 1 << 31 { // else it stays: https://www.w3.org/TR/css-lists-3/#auto-numbering
			one.value = i32(sum)
		}
	}
	r := changes_of(c, rare.counter_reset)
	for change in change_next(&r) {
		reset(c, all, s, change, owner, around)
	}
	if change, ok := list_begin(c, owner); ok && rare.counter_reset.count == 0 {
		reset(c, all, s, change, owner, around)
	}
	is_item := s.word[.Display] == .List_Item
	// One that is in no list belongs to its parent: https://html.spec.whatwg.org/multipage/grouping-content.html#list-owner
	if is_item && owner != GENERATED && c.d.nodes[owner].tag == .Li && c.d.nodes[owner].space == .None {
		if at := counter_within(all, LIST_ITEM); at >= 0 && all.list[at].implied && all.list[at].around != around {
			counter_make(all, {name = LIST_ITEM, around = around, implied = true})
		}
	}
	named := false
	r = changes_of(c, rare.counter_increment)
	for change in change_next(&r) {
		named |= change.name == LIST_ITEM
		if at := place(all, change.name, around); at >= 0 {
			add(&all.list[at], change.value if change.valued else 1)
		}
	}
	if is_item && !named {
		if at := place(all, LIST_ITEM, around); at >= 0 {
			add(&all.list[at], item_step(c, s, owner, all.list[at].reversed))
		}
	}
	r = changes_of(c, rare.counter_set)
	for change in change_next(&r) {
		if at := place(all, change.name, around); at >= 0 {
			all.list[at].value = change.value
		}
	}
	if value, ok := item_value(c, owner); ok && rare.counter_set.count == 0 {
		if at := place(all, LIST_ITEM, around); at >= 0 {
			all.list[at].value = value
		}
	}
	if is_item {
		if at := counter_find(all, LIST_ITEM); at >= 0 {
			number = all.list[at].value
		}
	}
	if .Style in keeps_of(c, s) && all.count < COUNTERS_MOST {
		all.list[all.count] = {value = i32(all.quoted), around = owner, is_wall = true}
		all.count += 1
	}
	return
}

// Counts what all those take from a reversed counter that can change it
@(private = "file")
Countdown :: struct {
	c:    ^Sheets,
	name: string,
	sum:  i64,
	last: i64, // the last one that is not 0
}

@(private = "file")
Counted :: enum u8 {
	On,
	Hidden, // the element makes another counter of that name
	Done, // it sets the counter to a number, which is all that matters
}

@(private = "file")
countdown_take :: proc "contextless" (d: ^Countdown, s: ^Style, id: Id, is_owner := false) -> Counted {
	if s.word[.Display] == .Contents || s.word[.Display] == .None {
		return .On
	}
	c := d.c
	used := c.used // names with an escape in them take some
	defer c.used = used
	rare := rare_of(c, s)
	is_list := d.name == LIST_ITEM
	if !is_owner {
		r := changes_of(c, rare.counter_reset)
		for change in change_next(&r) {
			if change.name == d.name {
				return .Hidden
			}
		}
		if _, ok := list_begin(c, id); ok && is_list && rare.counter_reset.count == 0 {
			return .Hidden
		}
	}
	step, named := i64(0), false
	r := changes_of(c, rare.counter_increment)
	for change in change_next(&r) {
		if change.name == d.name {
			step += i64(change.value) if change.valued else 1
			named = true
		}
	}
	if is_list && !named {
		step = i64(item_step(c, s, id, true))
	}
	d.last = -step if step != 0 else d.last
	value, sets := i32(0), false
	r = changes_of(c, rare.counter_set)
	for change in change_next(&r) {
		if change.name == d.name {
			value, sets = change.value, true
		}
	}
	if is_list && rare.counter_set.count == 0 {
		value, sets = item_value(c, id)
	}
	d.sum += i64(value) if sets else -step
	return .Done if sets else .On
}

// What a reversed counter begins with if its style does not say that: so much that the last one that takes something from
// it leaves as much as it takes. The counter is there for its element and all behind that in the same parent, up to where
// another one of that name takes its place. https://drafts.csswg.org/css-lists-3/#instantiate-counter
@(private = "file")
reversed_begin :: proc "contextless" (c: ^Sheets, s: ^Style, name: string, owner, around: Id) -> i32 {
	d := Countdown{c = c, name = name}
	countdown_walk(&d, s, owner, around)
	return i32(clamp(d.sum + d.last, -1 << 31, 1 << 31 - 1))
}

@(private = "file")
countdown_walk :: proc "contextless" (d: ^Countdown, s: ^Style, owner, top: Id) {
	c := d.c
	if owner == GENERATED { // our choice: not what is behind it in its element
		countdown_take(d, s, owner, true)
		return
	}
	id := owner
	for {
		n := &c.d.nodes[id]
		behind := Id(0) // the element in which the rest does not count, as another counter of that name is there
		enters := n.kind == .Element && n.user != 0 && html.details_shows(c.d, id)
		if enters {
			own := style_of(c, id)
			switch countdown_take(d, own, id, id == owner) {
			case .On:
			case .Hidden: behind = boxed(c, html.flat_parent(c.d, id))
			case .Done: return
			}
			display := own.word[.Display]
			enters = display != .None && (display == .Contents || .Style not_in keeps_of(c, own))
			#partial switch n.tag { // what is in them is not shown
			case .Iframe, .Video, .Canvas, .Object, .Svg, .Select, .Textarea: enters = false
			}
			marker := n.user + u32(own.marker) if own.marker != 0 else 0
			for number in ([2]u32{marker, own.before}) {
				if !enters || behind != 0 || number == 0 {
					continue
				}
				switch countdown_take(d, &c.styles[number], GENERATED) {
				case .On:
				case .Hidden: behind = boxed(c, id)
				case .Done: return
				}
			}
		}
		if enters && behind == 0 {
			if first := html.flat_first(c.d, id); first != 0 {
				id = first
				continue
			}
		}
		for { // leaves it
			if behind != 0 {
				if behind == top {
					return
				}
				id, behind = behind, 0
			} else if enters {
				if own := style_of(c, id); own.after != 0 {
					switch countdown_take(d, &c.styles[own.after], GENERATED) {
					case .On:
					case .Hidden:
						behind = boxed(c, id)
						if behind != id {
							continue
						}
						behind = 0 // nothing is left in it
					case .Done: return
					}
				}
			}
			if next := html.flat_next(c.d, id); next != 0 {
				id = next
				break
			}
			id = html.flat_parent(c.d, id)
			if id == top || id == 0 {
				return
			}
			enters = true
		}
	}
}

// At the end of an element. What was made in it is gone, and what it made itself stays for those behind it, also if there
// is one of that name around them. https://drafts.csswg.org/css-lists-3/#inheriting-counters
counters_leave :: proc "contextless" (c: ^Sheets, all: ^Counters, owner: Id) {
	kept := 0
	for i in 0 ..< all.count {
		one := all.list[i]
		if one.around != owner {
			all.list[kept] = one
			kept += 1
		} else if one.is_wall {
			all.quoted = int(one.value)
		}
	}
	all.count = kept
}

// Behind the ( of counter() or counters(), up to and with its ). https://www.w3.org/TR/css-lists-3/#counter-functions
@(private)
counter_show :: proc "contextless" (c: ^Sheets, all: ^Counters, r: ^Reader, several: bool, into: []u8) -> (count: int) {
	begin_ := r.at
	block_skip(r)
	inner := Reader{c, begin_, max(r.at - 1, begin_)}
	name := next_solid(&inner)
	if name.kind != .Ident || all == nil {
		return
	}
	between := ""
	t := next_solid(&inner)
	if several {
		t = next_solid(&inner)
		if t.kind != .String {
			return
		}
		between = text_of(c, t.text)
		t = next_solid(&inner)
	}
	type := Word.Decimal
	style: ^Counter_Style
	if t.kind == .Comma {
		t = next_solid(&inner)
		if t.kind == .Ident {
			type = word_find(text_of(c, t.text))
			if !word_fits(.List_Style_Type, type) { // `georgian` is also a word for fonts
				style = counter_style_find(text_of(c, t.text))
			}
		}
		if !word_fits(.List_Style_Type, type) {
			type = .Decimal
		}
	}
	write :: proc "contextless" (type: Word, style: ^Counter_Style, number: int, into: []u8) -> int {
		return styled_write(style, number, into) if style != nil else number_write(type, number, into)
	}
	last := counter_find(all, text_of(c, name.text))
	if last < 0 { // it is made here, with a 0
		return write(type, style, 0, into)
	}
	if !several {
		return write(type, style, int(all.list[last].value), into)
	}
	for one in all.list[:last + 1] {
		if one.is_wall || one.name != text_of(c, name.text) {
			continue
		}
		if count > 0 {
			count += copy(into[count:], between)
		}
		count += write(type, style, int(one.value), into[count:])
	}
	return
}

// https://www.w3.org/TR/css-counter-styles-3/#counter-style-system
@(private)
Counter_System :: enum u8 {
	Cyclic,
	Fixed,
	Symbolic,
	Alphabetic,
	Numeric,
	Additive,
}

// How numbers are written, as an @counter-style says it
@(private)
Counter_Style :: struct {
	name:      string, // in small letters
	system:    Counter_System,
	from_zero: bool, // Fixed: the first symbol is for 0 instead of 1
	symbols:   string, // with a space between two. Additive: each behind its weight, the largest one first
	negative:  string, // in front of a number below 0, or "" for a minus
	range:     [2]i32, // the first and the last number that it has, or {} for all that its system can write
	fallback:  string, // the style for all others, or "" for decimal
}

// The style of a name that is no Word, or nil. https://www.w3.org/TR/css-counter-styles-3/#typedef-counter-style-name
@(private)
counter_style_find :: proc "contextless" (name: string) -> ^Counter_Style {
	for &style in counter_styles {
		if html.same(style.name, name) {
			return &style
		}
	}
	return nil
}

// The next symbol of a list, and what is behind it
@(private = "file")
symbol_next :: proc "contextless" (symbols: string) -> (symbol, rest: string) {
	for i in 0 ..< len(symbols) {
		if symbols[i] == ' ' {
			return symbols[:i], symbols[i + 1:]
		}
	}
	return symbols, ""
}

@(private = "file")
symbol_at :: proc "contextless" (symbols: string, at: int) -> (symbol: string) {
	rest := symbols
	for _ in 0 ..= at {
		symbol, rest = symbol_next(rest)
	}
	return
}

@(private = "file")
Number_Text :: struct {
	into:  []u8,
	count: int,
	full:  bool, // something did not fit, and was left out
}

@(private = "file")
number_put :: proc "contextless" (t: ^Number_Text, text: string) {
	if t.count + len(text) > len(t.into) {
		t.full = true
		return
	}
	t.count += copy(t.into[t.count:], text)
}

// https://www.w3.org/TR/css-counter-styles-3/#generate-a-counter. One that is too long for `into` is written as the
// fallback says, as if it was out of range.
@(private = "file")
styled_write :: proc "contextless" (style: ^Counter_Style, number: int, into: []u8) -> int {
	t := Number_Text{into = into}
	if symbols_write(&t, style, number) && !t.full {
		return t.count
	}
	if other := counter_style_find(style.fallback); other != nil {
		return styled_write(other, number, into)
	}
	return number_write(.Decimal, number, into)
}

// False if the style cannot write that number
@(private = "file")
symbols_write :: proc "contextless" (t: ^Number_Text, style: ^Counter_Style, number: int) -> bool {
	if style.range != {} && (number < int(style.range[0]) || number > int(style.range[1])) {
		return false
	}
	count := 0
	for rest := style.symbols; rest != ""; count += 1 {
		_, rest = symbol_next(rest)
	}
	n := number
	#partial switch style.system {
	case .Cyclic:
		number_put(t, symbol_at(style.symbols, (n - 1) %% count))
		return true
	case .Fixed:
		at := n if style.from_zero else n - 1
		if at < 0 || at >= count {
			return false
		}
		number_put(t, symbol_at(style.symbols, at))
		return true
	case .Symbolic, .Alphabetic:
		if n < 1 {
			return false
		}
	case .Additive:
		if n < 0 && style.range == {} {
			return false
		}
	}
	if n < 0 {
		number_put(t, style.negative if style.negative != "" else "-")
		n = -n
	}
	#partial switch style.system {
	case .Symbolic:
		symbol := symbol_at(style.symbols, (n - 1) % count)
		for _ in 0 ..< (n + count - 1) / count {
			number_put(t, symbol)
			if t.full {
				return false
			}
		}
	case .Alphabetic, .Numeric:
		digits: [64]u8 // the last one first
		used := 0
		for used == 0 || n > 0 {
			n -= 1 if style.system == .Alphabetic else 0
			digits[used] = u8(n % count)
			used += 1
			n /= count
		}
		#reverse for digit in digits[:used] {
			number_put(t, symbol_at(style.symbols, int(digit)))
		}
	case .Additive:
		is_zero := n == 0
		for rest := style.symbols; rest != ""; {
			weight, symbol: string
			weight, rest = symbol_next(rest)
			symbol, rest = symbol_next(rest)
			value := 0
			for c in transmute([]u8)weight {
				value = value * 10 + int(c - '0')
			}
			if is_zero && value == 0 {
				number_put(t, symbol)
				return true
			}
			for value > 0 && n >= value {
				number_put(t, symbol)
				if t.full {
					return false
				}
				n -= value
			}
		}
		return n == 0 && !is_zero
	}
	return true
}

// Writes a number as lists have it. Those that a style has no letters for are written with digits.
// https://www.w3.org/TR/css-counter-styles-3/#predefined-counters
number_write :: proc "contextless" (type: Word, number: int, into: []u8) -> int {
	text: [40]u8
	at := len(text)
	push := proc "contextless" (text: []u8, at: ^int, c: u8) {
		if at^ > 0 {
			at^ -= 1
			text[at^] = c
		}
	}
	type := type
	#partial switch type {
	case .None:   return 0
	case .Disc:   return copy(into, "\u2022")
	case .Circle: return copy(into, "\u25E6")
	case .Square: return copy(into, "\u25AA")
	case .Disclosure_Closed: return copy(into, "\u25B8")
	case .Disclosure_Open:   return copy(into, "\u25BE")
	case .Lower_Alpha, .Upper_Alpha, .Lower_Latin, .Upper_Latin, .Lower_Greek:
		type = type if number > 0 else .Decimal
	case .Lower_Roman, .Upper_Roman: type = type if number > 0 && number < 4000 else .Decimal
	}
	n := abs(number)
	#partial switch type {
	case .Lower_Alpha, .Upper_Alpha, .Lower_Latin, .Upper_Latin:
		first := u8('a') if type == .Lower_Alpha || type == .Lower_Latin else 'A'
		for n > 0 {
			n -= 1
			push(text[:], &at, first + u8(n % 26))
			n /= 26
		}
	case .Lower_Greek:
		for n > 0 {
			n -= 1
			letter := 0x3B1 + n % 24
			letter += 1 if letter >= 0x3C2 else 0 // the sigma that ends a word is not one of them
			push(text[:], &at, u8(0x80 | letter & 0x3F))
			push(text[:], &at, u8(0xC0 | letter >> 6))
			n /= 24
		}
	case .Lower_Roman, .Upper_Roman:
		@(static, rodata) values := [13]int{1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1}
		@(static, rodata) names := [13]string{"m", "cm", "d", "cd", "c", "xc", "l", "xl", "x", "ix", "v", "iv", "i"}
		letters: [32]u8
		used := 0
		for value, i in values {
			for n >= value {
				for c in transmute([]u8)names[i] {
					if used < len(letters) {
						letters[used] = c if type == .Lower_Roman else c - 32
						used += 1
					}
				}
				n -= value
			}
		}
		for i := used - 1; i >= 0; i -= 1 {
			push(text[:], &at, letters[i])
		}
	case:
		start := at
		for {
			push(text[:], &at, '0' + u8(n % 10))
			n /= 10
			if n == 0 {
				break
			}
		}
		if type == .Decimal_Leading_Zero && start - at < 2 {
			push(text[:], &at, '0')
		}
		if number < 0 {
			push(text[:], &at, '-')
		}
	}
	return copy(into, text[at:])
}
