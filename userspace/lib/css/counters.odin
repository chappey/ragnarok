#+vet !unused-procedures
package css

import "lib:html"

// Counters. https://www.w3.org/TR/css-lists-3/#auto-numbering
// Left out: reversed(), @counter-style, and numbers in other scripts.

COUNTERS_MOST :: 128 // our choice: at one place of a page

// The counters at the element that a page is read up to, the innermost last. The caller goes through the page in its
// order and calls counters_enter and counters_leave for each element that has a box.
Counters :: struct {
	list:  [COUNTERS_MOST]Counter,
	count: int,
}

@(private)
Counter :: struct {
	name:   Span,
	value:  i32,
	owner:  Id, // the element that made it
	around: Id, // and the one that this is in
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
// The place of the innermost counter of a name, or -1
@(private)
counter_find :: proc "contextless" (c: ^Sheets, all: ^Counters, name: string) -> int {
	for i := all.count - 1; i >= 0; i -= 1 {
		if text_of(c, all.list[i].name) == name {
			return i
		}
	}
	return -1
}

// https://www.w3.org/TR/css-lists-3/#instantiate-counter: one that the element before it made is replaced.
@(private)
counter_make :: proc "contextless" (c: ^Sheets, all: ^Counters, name: Span, value: i32, owner, around: Id) -> int {
	at := counter_find(c, all, text_of(c, name))
	if at < 0 || all.list[at].around != around {
		if all.count == COUNTERS_MOST {
			return -1
		}
		at = all.count
		all.count += 1
	}
	all.list[at] = {name, value, owner, around}
	return at
}

/*
Does what the style of an element, or of its ::before, says about counters: `around` is the parent. `item` is its number
in a list, or 0 if it is no item. https://www.w3.org/TR/css-lists-3/#auto-numbering
*/
counters_enter :: proc "contextless" (c: ^Sheets, all: ^Counters, s: ^Style, owner, around: Id, item := i32(0)) {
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
			at := counter_find(c, all, text_of(c, name))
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
		if at := counter_find(c, all, LIST_ITEM); at >= 0 && all.list[at].owner == around {
			all.list[at].value += 1 if all.list[at].value < max(i32) else 0 // the list says itself where it begins
		} else {
			counter_make(c, all, c.item_name, item, owner, around)
		}
	}
	each(c, all, r.counter_set, .Counter_Set, owner, around)
}

// At the end of an element. What was made in it is gone, and what it made itself stays for those behind it, unless there
// is one of that name around them already. https://www.w3.org/TR/css-lists-3/#inheriting-counters
counters_leave :: proc "contextless" (c: ^Sheets, all: ^Counters, owner: Id) {
	kept := 0
	for i in 0 ..< all.count {
		one := all.list[i]
		gone := one.around == owner
		if one.owner == owner {
			for other in all.list[:kept] {
				gone |= text_of(c, other.name) == text_of(c, one.name)
			}
		}
		if !gone {
			all.list[kept] = one
			kept += 1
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
	if t.kind == .Comma {
		t = next_solid(&inner)
		type = word_find(text_of(c, t.text)) if t.kind == .Ident else .Decimal
		if !word_fits(.List_Style_Type, type) {
			type = .Decimal
		}
	}
	last := counter_find(c, all, text_of(c, name.text))
	if last < 0 { // it is made here, with a 0
		return number_write(type, 0, into)
	}
	if !several {
		return number_write(type, int(all.list[last].value), into)
	}
	for one in all.list[:last + 1] {
		if text_of(c, one.name) != text_of(c, name.text) {
			continue
		}
		if count > 0 {
			count += copy(into[count:], between)
		}
		count += number_write(type, int(one.value), into[count:])
	}
	return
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
