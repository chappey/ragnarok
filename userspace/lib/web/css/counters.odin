#+vet !unused-procedures
package css

import "lib:web/html"

// Counters. https://www.w3.org/TR/css-lists-3/#auto-numbering
// Left out: reversed(), @counter-style, symbols(), and the styles of counter_styles.odin in list-style-type.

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
	name:   Span,
	value:  i32,
	owner:  Id, // the element that made it
	around: Id, // and the one that this is in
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
// stands for something else. https://www.w3.org/TR/css-values-4/#custom-idents
@(private)
names_check :: proc "contextless" (c: ^Sheets, from, to: int, numbers: bool) -> (kept: Span, ok: bool) {
	r := Reader{c, from, to}
	count, behind_name := 0, false
	for {
		t := next_solid(&r)
		#partial switch t.kind {
		case .End: return span(from, to), count > 0
		case .Ident:
			name := text_of(c, t.text)
			#partial switch word_find(name) {
			case .None: return {}, count == 0 && next_solid(&r).kind == .End
			case .Inherit, .Initial, .Unset, .Revert, .Revert_Layer: return
			}
			if !numbers && (html.same(name, "and") || html.same(name, "or") || html.same(name, "not")) {
				return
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

// Whether a style says itself where the numbers of list items begin
items_reset :: proc "contextless" (c: ^Sheets, s: ^Style) -> bool {
	text := rare_of(c, s).counter_reset
	if text.count == 0 {
		return false
	}
	r := Reader{c, int(text.at), int(text.at + text.count)}
	for t := next_solid(&r); t.kind != .End; t = next_solid(&r) {
		if t.kind == .Ident && text_of(c, t.text) == LIST_ITEM {
			return true
		}
	}
	return false
}

// The place of the innermost counter of a name, or -1
@(private)
counter_find :: proc "contextless" (c: ^Sheets, all: ^Counters, name: string) -> int {
	for i := all.count - 1; i >= 0; i -= 1 {
		if !all.list[i].is_wall && text_of(c, all.list[i].name) == name {
			return i
		}
	}
	return -1
}

// The same, but only if an element may change it: not from inside of one with `contain: style` around it.
// https://www.w3.org/TR/css-contain-2/#containment-style
@(private)
counter_within :: proc "contextless" (c: ^Sheets, all: ^Counters, name: string) -> int {
	at := counter_find(c, all, name)
	for i := all.count - 1; i > at; i -= 1 {
		if all.list[i].is_wall {
			return -1
		}
	}
	return at
}

// https://www.w3.org/TR/css-lists-3/#instantiate-counter: one that the element before it made is replaced.
@(private)
counter_make :: proc "contextless" (c: ^Sheets, all: ^Counters, name: Span, value: i32, owner, around: Id) -> int {
	at := counter_within(c, all, text_of(c, name))
	if at < 0 || all.list[at].around != around {
		if all.count == COUNTERS_MOST {
			return -1
		}
		at = all.count
		all.count += 1
	}
	all.list[at] = {name = name, value = value, owner = owner, around = around}
	return at
}

/*
Does what the style of an element, or of its ::before, says about counters: `around` is the parent. `item` is its number
in a list, or 0 if it is no item, and `step` how much more that is than the one before. https://www.w3.org/TR/css-lists-3/#auto-numbering
*/
counters_enter :: proc "contextless" (c: ^Sheets, all: ^Counters, s: ^Style, owner, around: Id, item := i32(0), step := i32(1)) {
	r := rare_of(c, s)
	each :: proc "contextless" (c: ^Sheets, all: ^Counters, text: Span, how: Others, owner, around: Id) -> (own_step: bool) {
		if text.count == 0 {
			return
		}
		reader := Reader{c, int(text.at), int(text.at + text.count)}
		t := next_solid(&reader)
		for t.kind == .Ident {
			name := t.text
			own_step |= text_of(c, name) == LIST_ITEM
			value := i32(1 if how == .Counter_Increment else 0)
			t = next_solid(&reader)
			if t.kind == .Number {
				value = i32(clamp(f64(t.number), -1 << 31, 1 << 31 - 1))
				t = next_solid(&reader)
			}
			if how == .Counter_Reset {
				counter_make(c, all, name, value, owner, around)
				continue
			}
			at := counter_within(c, all, text_of(c, name))
			if at < 0 {
				at = counter_make(c, all, name, 0, owner, around)
			}
			if at >= 0 {
				sum := i64(value) + (i64(all.list[at].value) if how == .Counter_Increment else 0)
				all.list[at].value = i32(clamp(sum, -1 << 31, 1 << 31 - 1))
			}
		}
		return
	}
	each(c, all, r.counter_reset, .Counter_Reset, owner, around)
	own_step := each(c, all, r.counter_increment, .Counter_Increment, owner, around)
	if item != 0 && !own_step && c.item_name.count > 0 { // https://www.w3.org/TR/css-lists-3/#list-item-counter
		if at := counter_within(c, all, LIST_ITEM); at >= 0 && all.list[at].owner == around {
			all.list[at].value = i32(clamp(i64(all.list[at].value) + i64(step), -1 << 31, 1 << 31 - 1)) // the list says itself where it begins
		} else {
			counter_make(c, all, c.item_name, item, owner, around)
		}
	}
	each(c, all, r.counter_set, .Counter_Set, owner, around)
	if .Style in keeps_of(c, s) && s.word[.Display] != .Contents && all.count < COUNTERS_MOST {
		all.list[all.count] = {value = i32(all.quoted), owner = owner, around = owner, is_wall = true}
		all.count += 1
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
			style = counter_style_find(text_of(c, t.text)) if type == .None_Such else nil
		}
		if !word_fits(.List_Style_Type, type) {
			type = .Decimal
		}
	}
	write :: proc "contextless" (type: Word, style: ^Counter_Style, number: int, into: []u8) -> int {
		return styled_write(style, number, into) if style != nil else number_write(type, number, into)
	}
	last := counter_find(c, all, text_of(c, name.text))
	if last < 0 { // it is made here, with a 0
		return write(type, style, 0, into)
	}
	if !several {
		return write(type, style, int(all.list[last].value), into)
	}
	for one in all.list[:last + 1] {
		if text_of(c, one.name) != text_of(c, name.text) {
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
