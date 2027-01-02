#+vet !unused-procedures
package css

import "lib:checksum"
import "lib:encoding/hex"
import "lib:web/html"

/*
The declarations of one element as text, for scripts that read and change them. https://drafts.csswg.org/cssom/#css-declaration-blocks

The attribute stays the only place where they are. A Block takes it apart, changes it and writes it anew, all in the free
end of the memory for sheets, and block_close gives that back.

Shorthands for sides are kept as their parts, and put together again in the text. (Limits: all others are kept as they were
written, and only taken apart if a part of one is asked for, or has to go. That works for those whose parts are single
words, lengths, numbers and colors.)
*/

// Our choices. With more of one of them nothing can be changed, and what is behind is not read.
ENTRIES_MOST     :: 2048 // declarations of one element, as some sites keep all of their colors in variables of one,
PLAIN_MOST       :: 128 // and those of them that are no variables,
READS_MOST       :: 4096 // also counted if a later one takes the place of an earlier one,
PLAIN_READS_MOST :: 1024
BLOCK_BYTES_MOST :: 256 << 10 // and their text, which can have a picture in it
CONDITION_MOST   :: 16 << 10 // bytes of what `supports` is asked: more does not fit

// What one step of a script is worth
@(private = "file")
BYTES_A_STEP   :: 2
@(private = "file")
ENTRIES_A_STEP :: 4
@(private = "file")
READ_STEPS     :: 16 // for one declaration

@(private)
Property_Set :: [(PROPERTIES + 63) / 64]u64
@(private = "file")
g_sets: [Short]Property_Set // what each shorthand sets, once that was asked for

// Those that are put together again, a wider one before those that it holds
@(private, rodata)
JOINED := [?]Short{.Border, .Margin, .Padding, .Inset, .Border_Width, .Border_Style, .Border_Color, .Border_Image, .Mask_Border, .Border_Top, .Border_Right, .Border_Bottom, .Border_Left, .Border_Radius,
	.Corner_Shape, .Overflow, .Gap, .Intrinsic_Size, .Transition, .Font_Variant}

@(private)
Entry :: struct {
	sets:      Property_Set, // nothing if it is custom
	property:  Property,
	short:     Short,
	custom:    bool,
	important: bool,
	raw:       bool, // has a variable or a calculation in it
	replaced:  bool, // a variable
	has_attrs: bool, // attr(), which counts as one only where it is worked out: see entry_fits
	name:      Span,
	name_hash: u32, // if it is custom
	value:     Span,
}

Block :: struct {
	c:         ^Sheets,
	entries:   [ENTRIES_MOST]Entry,
	count:     int,
	plain:     [PLAIN_MOST]u16, // which of them are no variables, in the same order: those two never touch each other
	plain_count: int,
	names:     [128]u64, // a bit for each name of a custom one that may be there, by its hash
	full:      bool, // something did not fit, so what came out must not be used
	work:      int, // what was done, in steps that take about as long as one of a script
	out:       []u8,
	out_count: int,
	is_read:   bool, // `out` is what a script asked for, and not what the attribute keeps
	// What the sheets had before
	bytes:     []u8,
	used, decl_count: int,
	cut, passed_over: bool,
}

// What a Block gives as text stays there until something else is done with `c`.
block_open :: proc "contextless" (b: ^Block, c: ^Sheets, text: string) {
	b.c, b.count, b.plain_count, b.full, b.out_count, b.work = c, 0, 0, false, 0, 1
	b.is_read = false
	b.bytes, b.used, b.decl_count, b.cut, b.passed_over = c.bytes, c.used, c.decl_count, c.cut, c.passed_over
	c.cut, b.names = false, {}
	middle := c.used + (len(c.bytes) - c.used) / 2
	c.bytes, b.out = b.bytes[:middle], b.bytes[middle:]
	block_read(b, text)
}

block_close :: proc "contextless" (b: ^Block) {
	c := b.c
	c.bytes, c.used, c.decl_count, c.cut, c.passed_over = b.bytes, b.used, b.decl_count, b.cut, b.passed_over
}

// Whether there was room for everything
block_fits :: proc "contextless" (b: ^Block) -> bool {
	return !b.full && !b.c.cut
}

// Whether that is a property that means something here
is_property :: proc "contextless" (name: string) -> bool {
	_, _, ok := property_find(name)
	return ok
}

// Whether it is `top`, `right`, `bottom` or `left`, by whatever name, or all of them
is_inset :: proc "contextless" (name: string) -> bool {
	p, short, ok := property_find(name)
	return ok && (short == .Inset || short == .None && in_four(.Top, p))
}

// Whether that value would count for that property. https://drafts.csswg.org/css-conditional-3/#dom-css-supports
supports_value :: proc "contextless" (c: ^Sheets, name, value: string) -> (fits: bool) {
	@(static) b: Block // too large for the stack
	if len(value) > BLOCK_BYTES_MOST {
		return
	}
	block_open(&b, c, "")
	fits = block_set(&b, name, value) && b.count > 0 && block_fits(&b)
	block_close(&b)
	return
}

// The same for a condition as `@supports` has it, with or without the ( ) around it
supports :: proc "contextless" (c: ^Sheets, condition: string) -> (fits: bool) {
	@(static) b: Block // too large for the stack
	if len(condition) > CONDITION_MOST {
		return
	}
	block_open(&b, c, "")
	at := c.used
	keep(c, "(")
	keep(c, condition)
	keep(c, ")")
	fits = supports_fits(c, at + 1, c.used - 1, 0) || supports_fits(c, at, c.used, 0)
	fits &&= block_fits(&b)
	block_close(&b)
	return
}

// The text of all, as an attribute has it. https://drafts.csswg.org/cssom/#serialize-a-css-declaration-block
block_text :: proc "contextless" (b: ^Block) -> string {
	b.out_count = 0
	written: [ENTRIES_MOST / 64]u64
	for &e, i in b.entries[:b.count] {
		if written[i / 64] >> uint(i % 64) & 1 != 0 {
			continue
		}
		if i > 0 {
			out(b, " ")
		}
		b.work += READ_STEPS
		from := b.out_count
		important := e.important
		is_joined := false
		if e.short == .None && !e.custom && !e.raw {
			for short in JOINED {
				if covers(short, e.property) {
					out(b, short_name(short))
					out(b, ": ")
					if important, is_joined = joined(b, short); is_joined {
						for other, j in b.entries[:b.count] {
							if other.short == .None && !other.custom && covers(short, other.property) {
								written[j / 64] |= 1 << uint(j % 64)
							}
						}
						break
					}
					b.out_count = from
				}
			}
		}
		if !is_joined {
			important = e.important
			out_name(b, &e)
			out(b, ": ")
			out_value(b, &e)
		}
		out(b, " !important;" if important else ";")
	}
	return string(b.out[:b.out_count])
}

@(private = "file")
short_name :: proc "contextless" (short: Short) -> string {
	for known in KNOWN {
		if known.short == short && known.name != "grid-gap" && known.name[0] != '-' {
			return known.name
		}
	}
	return ""
}

@(private = "file")
is_joined_from :: proc "contextless" (short: Short) -> bool {
	for one in JOINED {
		if one == short {
			return true
		}
	}
	return is_page_break(short) || (short >= .Border_Top && short <= .Border_Left) || (short >= .Inset_Block && short <= .Border_Inline_Color) || (short >= .Margin_Block && short <= .Margin_Inline) || (short >= .Padding_Block && short <= .Padding_Inline)
}

// Of the declaration with that number, or ""
block_name :: proc "contextless" (b: ^Block, index: int) -> string {
	b.out_count = 0
	if index >= 0 && index < b.count {
		out_name(b, &b.entries[index])
	}
	return string(b.out[:b.out_count])
}

// "" if there is none. https://drafts.csswg.org/cssom/#dom-cssstyledeclaration-getpropertyvalue
block_get :: proc "contextless" (b: ^Block, name: string) -> (value: string, important: bool) {
	b.out_count = 0
	if e, known := entry_named(b, name); known {
		b.is_read = true
		important, _ = get(b, &e)
		b.is_read = false
	}
	return string(b.out[:b.out_count]), important
}

// Without a value it is removed. False if that is no value for it, so that nothing has changed.
// https://drafts.csswg.org/cssom/#dom-cssstyledeclaration-setproperty
block_set :: proc "contextless" (b: ^Block, name, value: string, important := false) -> bool {
	e := entry_named(b, name) or_return
	if len(value) > BLOCK_BYTES_MOST {
		b.full = true
		return true
	}
	b.work += len(value) / BYTES_A_STEP
	at := b.c.used
	kept := keep(b.c, value)
	from, to := trimmed(b.c, at, at + int(kept.count))
	if from == to {
		return block_remove(b, name)
	}
	end, ends := value_end(b.c, from, to, &e)
	if !ends || end != to {
		return false
	}
	e.value, e.important = span(from, to), important
	entry_fits(b, &e) or_return
	entries_add(b, e, true)
	return true
}

// https://drafts.csswg.org/cssom/#dom-cssstyledeclaration-removeproperty
block_remove :: proc "contextless" (b: ^Block, name: string) -> bool {
	e := entry_named(b, name) or_return
	for i := 0; i < b.count; {
		had := b.entries[i]
		if holds(b.c, &e, &had) {
			entry_drop(b, i)
		} else if !touches(&had, &e) || !split(b, i) { // if it was split, its parts are looked at next
			i += 1
		}
	}
	return true
}

// -- Entries --

@(private = "file")
entry_named :: proc "contextless" (b: ^Block, name: string) -> (e: Entry, ok: bool) {
	if len(name) > 2 && name[:2] == "--" {
		e.custom = true
	} else {
		e.property, e.short = property_find(name) or_return
	}
	e.name = keep(b.c, name)
	if e.custom {
		e.name_hash = checksum.fnv32a(name)
	} else {
		e.sets = sets_of(e.property, e.short)
	}
	return e, true
}

@(private = "file")
sets_of :: proc "contextless" (property: Property, short: Short) -> (s: Property_Set) {
	if short == .None {
		s[property / 64] = 1 << (property % 64)
		return
	}
	if g_sets[short] == {} {
		for p in 0 ..< Property(PROPERTIES) {
			if covers(short, p) {
				g_sets[short][p / 64] |= 1 << (p % 64)
			}
		}
	}
	return g_sets[short]
}

// Whether all that `inner` sets is set by `outer`, too
@(private = "file")
holds :: proc "contextless" (c: ^Sheets, outer, inner: ^Entry) -> bool {
	switch {
	case outer.custom || inner.custom: return outer.custom && inner.custom && outer.name_hash == inner.name_hash && text_of(c, outer.name) == text_of(c, inner.name)
	case outer.short == .None && inner.short != .None: return false
	}
	return inner.sets & outer.sets == inner.sets
}

// Whether both of them set some property
@(private = "file")
touches :: proc "contextless" (a, b: ^Entry) -> bool {
	return a.sets & b.sets != {}
}

// Adds one, as its parts if it is put together from those again.
@(private = "file")
entries_add :: proc "contextless" (b: ^Block, e: Entry, wins: bool) {
	e := e
	if is_joined_from(e.short) {
		first := b.c.decl_count
		defer b.c.decl_count = first
		decls := parts_of(b, &e)
		is_whole := len(decls) > 0
		for &d in decls {
			is_whole &&= is_plain(&d)
		}
		if is_whole {
			for &d in decls {
				entry_add(b, entry_from(b, &e, &d), wins)
			}
			return
		}
	}
	entry_add(b, e, wins)
}

// What a shorthand sets as an entry of its own
@(private = "file")
entry_from :: proc "contextless" (b: ^Block, e: ^Entry, d: ^Decl) -> Entry {
	from := b.out_count
	out_decl(b, d)
	value := keep(b.c, string(b.out[from:b.out_count]))
	b.out_count = from
	return {sets = sets_of(d.property, .None), property = d.property, important = e.important, value = value}
}

@(private = "file")
entry_drop :: proc "contextless" (b: ^Block, at: int) {
	b.work += (b.count - at) / ENTRIES_A_STEP
	kept := 0
	for i in b.plain[:b.plain_count] {
		if int(i) != at {
			b.plain[kept] = i - u16(int(i) > at)
			kept += 1
		}
	}
	b.plain_count = kept
	copy(b.entries[at:], b.entries[at + 1:b.count])
	b.count -= 1
}

// Puts one in the place of the one before it, or at the end. `wins`: a script sets it, also over what is !important.
@(private = "file")
entry_add :: proc "contextless" (b: ^Block, e: Entry, wins: bool) {
	e := e
	if e.custom {
		custom_add(b, &e, wins)
		return
	}
	b.work += 1 + b.plain_count / ENTRIES_A_STEP
	place := -1
	for p := 0; p < b.plain_count; {
		i := int(b.plain[p])
		had := &b.entries[i]
		beats := wins || e.important || !had.important
		switch {
		case holds(b.c, &e, had) && beats:
			if place < 0 && holds(b.c, had, &e) {
				place = i
				p += 1
			} else {
				entry_drop(b, i)
			}
		case holds(b.c, had, &e) && !beats: return
		case touches(had, &e):
			if had.important && !e.important && wins && split(b, i) {
				continue
			}
			if place >= 0 { // it has to come behind this one
				entry_drop(b, place)
				place = -1
			} else {
				p += 1
			}
		case: p += 1
		}
	}
	if place >= 0 {
		b.entries[place] = e
		return
	}
	if b.count == ENTRIES_MOST || b.plain_count == PLAIN_MOST {
		b.full = true
		return
	}
	b.plain[b.plain_count] = u16(b.count)
	b.plain_count += 1
	b.entries[b.count] = e
	b.count += 1
}

@(private = "file")
custom_add :: proc "contextless" (b: ^Block, e: ^Entry, wins: bool) {
	b.work += 1
	word, bit := &b.names[e.name_hash / 64 % len(b.names)], u64(1) << (e.name_hash % 64)
	if word^ & bit != 0 {
		b.work += b.count / ENTRIES_A_STEP
		for &had in b.entries[:b.count] {
			if had.custom && had.name_hash == e.name_hash && holds(b.c, e, &had) {
				if wins || e.important || !had.important {
					had = e^
				}
				return
			}
		}
	}
	word^ |= bit
	if b.count == ENTRIES_MOST {
		b.full = true
		return
	}
	b.entries[b.count] = e^
	b.count += 1
}

// Puts what a shorthand sets in the place of it.
@(private = "file")
split :: proc "contextless" (b: ^Block, at: int) -> bool {
	c := b.c
	e := b.entries[at]
	if e.short == .None {
		return false
	}
	first := c.decl_count
	defer c.decl_count = first
	decls := parts_of(b, &e)
	if len(decls) == 0 || b.count - 1 + len(decls) > ENTRIES_MOST || b.plain_count - 1 + len(decls) > PLAIN_MOST {
		return false
	}
	for &d in decls {
		if !is_plain(&d) {
			return false
		}
	}
	entry_drop(b, at)
	copy(b.entries[at + len(decls):], b.entries[at:b.count])
	b.count += len(decls)
	first_plain := 0
	for first_plain < b.plain_count && int(b.plain[first_plain]) < at {
		first_plain += 1
	}
	for &i in b.plain[first_plain:b.plain_count] {
		i += u16(len(decls))
	}
	copy(b.plain[first_plain + len(decls):], b.plain[first_plain:b.plain_count])
	for i in 0 ..< len(decls) {
		b.plain[first_plain + i] = u16(at + i)
	}
	b.plain_count += len(decls)
	for &d, i in decls {
		b.entries[at + i] = entry_from(b, &e, &d)
	}
	return true
}

// What a shorthand sets, at the end of c.decls
@(private = "file")
parts_of :: proc "contextless" (b: ^Block, e: ^Entry) -> []Decl {
	c := b.c
	if e.raw {
		return nil
	}
	first := c.decl_count
	if !value_read(c, e.property, e.short, int(e.value.at), int(e.value.at + e.value.count), nil) {
		c.decl_count = first
	}
	return c.decls[first:c.decl_count]
}

// -- Reading --

@(private = "file")
trimmed :: proc "contextless" (c: ^Sheets, from, to: int) -> (int, int) {
	from, to := from, to
	for from < to && html.is_space(c.bytes[from]) {
		from += 1
	}
	for from < to && html.is_space(c.bytes[to - 1]) {
		to -= 1
	}
	return from, to
}

// Where the value of `e` ends that begins there: in front of a ; or a ! that stands in no bracket. Not ok if brackets do not fit.
// https://www.w3.org/TR/css-syntax-3/#typedef-declaration-value
@(private = "file")
value_end :: proc "contextless" (c: ^Sheets, from, to: int, e: ^Entry) -> (end: int, ok: bool) {
	r := Reader{c, from, to}
	end = from
	depth := 0
	closing: [32]u8
	for {
		t := next(&r)
		#partial switch t.kind {
		case .End:   return end, depth == 0
		case .Bad:   return end, false
		case .Space: continue
		case .Semicolon:
			if depth == 0 {
				return end, true
			}
		case .Delim:
			if depth == 0 && t.char == '!' {
				return end, true
			}
		case .Function, .Open:
			e.replaced |= t.kind == .Function && is_replaced(text_of(c, t.text))
			e.has_attrs |= t.kind == .Function && attr_is(text_of(c, t.text))
			e.raw |= e.replaced || t.kind == .Function && math_is(text_of(c, t.text))
			if depth == len(closing) {
				return end, false
			}
			closing[depth] = ')' if t.kind == .Function || t.char == '(' else ']' if t.char == '[' else '}'
			depth += 1
		case .Close:
			if depth == 0 || closing[depth - 1] != t.char {
				return end, false
			}
			depth -= 1
		}
		end = r.at
	}
}

@(private = "file")
entry_fits :: proc "contextless" (b: ^Block, e: ^Entry) -> bool {
	c := b.c
	from, to := int(e.value.at), int(e.value.at + e.value.count)
	if e.has_attrs && !e.custom && (e.short != .None || e.property != of_other(.Content)) && attrs_fit(c, from, to) {
		e.replaced, e.raw = true, true
	}
	if e.custom || e.replaced { // nobody knows yet
		return true
	}
	first := c.decl_count
	defer c.decl_count = first
	sizes := Sizes{font = 16 * c.zoom, root = 16 * c.zoom, line = 18 * c.zoom}
	c.passed_over = false
	return value_read(c, e.property, e.short, from, to, &sizes if e.raw else nil) && !c.passed_over
}

// https://www.w3.org/TR/css-syntax-3/#parse-list-of-declarations
@(private = "file")
block_read :: proc "contextless" (b: ^Block, text: string) {
	c := b.c
	if len(text) > BLOCK_BYTES_MOST {
		b.full = true
		return
	}
	b.work += len(text) / BYTES_A_STEP
	at := c.used
	kept := keep(c, text)
	r := Reader{c, at, at + int(kept.count)}
	plain_reads := 0
	for reads := 0; !b.full; {
		t := next_solid(&r)
		if t.kind == .End {
			return
		}
		if t.kind == .Semicolon {
			continue
		}
		if reads == READS_MOST {
			b.full = true
			return
		}
		reads += 1
		b.work += READ_STEPS
		if t.kind != .Ident || next_solid(&r).kind != .Colon {
			r.at = int(t.at)
			rest_skip(&r)
			continue
		}
		e, known := entry_named(b, text_of(c, t.text))
		if plain_reads += int(!e.custom); plain_reads > PLAIN_READS_MOST {
			b.full = true
			return
		}
		end, ok := value_end(c, r.at, r.end, &e)
		from, to := trimmed(c, r.at, end)
		r.at = end
		after := next_solid(&r)
		if after.kind == .Delim && after.char == '!' {
			word := next_solid(&r)
			e.important = word.kind == .Ident && html.same(text_of(c, word.text), "important")
			ok &&= e.important
			after = next_solid(&r)
		}
		if after.kind != .Semicolon && after.kind != .End {
			r.at = int(after.at)
			rest_skip(&r)
			continue
		}
		e.value = span(from, to)
		if known && ok && (from < to || e.custom) && entry_fits(b, &e) {
			entries_add(b, e, false)
		}
	}
}

// Up to the next ; that stands in no bracket
@(private = "file")
rest_skip :: proc "contextless" (r: ^Reader) {
	for {
		#partial switch next(r).kind {
		case .End, .Semicolon:  return
		case .Function, .Open: block_skip(r)
		}
	}
}

// -- Getting --

// Writes the value. False if there is none.
@(private = "file")
get :: proc "contextless" (b: ^Block, e: ^Entry) -> (important, ok: bool) {
	c := b.c
	b.work += 1 + b.count / ENTRIES_A_STEP
	#reverse for &had in b.entries[:b.count] {
		if !holds(c, &had, e) {
			if touches(&had, e) { // a part of the shorthand that is asked for
				break
			}
			continue
		}
		if holds(c, e, &had) {
			out_value(b, &had)
			return had.important, true
		}
		if e.short != .None {
			break
		}
		b.work += READ_STEPS
		if had.short == .Font && is_system_font(text_of(c, had.value)) { // https://www.w3.org/TR/css-fonts-4/#font-prop: only the shorthand can say it
			return
		}
		first := c.decl_count
		defer c.decl_count = first
		for &d in parts_of(b, &had) {
			if d.property == e.property && is_plain(&d) {
				out_decl(b, &d)
				return had.important, true
			}
		}
		return
	}
	if e.short == .None {
		return
	}
	return joined(b, e.short)
}

// A shorthand from what stands for its parts, as short as it can be. https://drafts.csswg.org/cssom/#serialize-a-css-value
@(private = "file")
joined :: proc "contextless" (b: ^Block, short: Short) -> (important, ok: bool) {
	#partial switch short {
	case .Border, .Border_Block, .Border_Inline, .Border_Top, .Border_Right, .Border_Bottom, .Border_Left: return border_joined(b, short)
	case .Margin, .Padding, .Inset, .Border_Width, .Border_Style, .Border_Color, .Border_Radius, .Corner_Shape, .Overflow, .Gap, .Intrinsic_Size, .Margin_Block, .Margin_Inline,
	     .Padding_Block, .Padding_Inline, .Inset_Block, .Inset_Inline:
	case .Transition: return transition_joined(b)
	case .Border_Image, .Mask_Border: return border_image_joined(b, short)
	case .Font_Variant: return variant_joined(b)
	case .Page_Break_Before, .Page_Break_After, .Page_Break_Inside:
		start := b.out_count
		p := of_word(page_break_of(short))
		e := Entry{sets = sets_of(p, .None), property = p}
		important, ok = get(b, &e)
		text := string(b.out[start:b.out_count])
		b.out_count = start
		if word := word_find(text); word != .Inherit && word != .Initial && word != .Unset && word != .Revert && word != .Revert_Layer {
			text = page_break_text(short, word)
		}
		out(b, text)
		return important, ok && text != ""
	case: return
	}
	texts: [4]string
	count := 0
	start := b.out_count
	for p in 0 ..< Property(PROPERTIES) {
		if !covers(short, p) {
			continue
		}
		from := b.out_count
		e := Entry{sets = sets_of(p, .None), property = p}
		is_important, has := get(b, &e)
		if !has || count > 0 && is_important != important {
			b.out_count = start
			return false, false
		}
		texts[count], important = string(b.out[from:b.out_count]), is_important
		count += 1
	}
	for text in texts[:count] { // a word that all properties have can only stand alone
		if text != texts[0] && (is_common_word(text) || is_common_word(texts[0])) {
			b.out_count = start
			return false, false
		}
	}
	if short == .Border_Radius {
		radii_joined(b, start, texts)
		return important, true
	}
	if short == .Margin_Inline || short == .Padding_Inline || short == .Inset_Inline { // the right side comes first in Lengths
		texts[0], texts[1] = texts[1], texts[0]
	}
	if count == 4 && texts[3] == texts[1] {
		count = 3
	}
	if count == 3 && texts[2] == texts[0] {
		count = 2
	}
	if count == 2 && texts[1] == texts[0] {
		count = 1
	}
	from := b.out_count
	for text, i in texts[:count] {
		if i > 0 {
			out(b, " ")
		}
		out(b, text)
	}
	b.out_count = start + copy(b.out[start:], b.out[from:b.out_count])
	return important, true
}

// The same if all sides that it sets agree. What a border has anyway is left out. https://drafts.csswg.org/cssom/#serialize-a-css-value
// How far the corners reach across, and behind a / how far down, if that is not the same. What is written goes to `start`.
// https://www.w3.org/TR/css-backgrounds-3/#border-radius
@(private = "file")
radii_joined :: proc "contextless" (b: ^Block, start: int, corners: [4]string) {
	across, down := corners, corners
	for corner, i in corners {
		depth := 0
		for char, at in transmute([]u8)corner {
			depth += int(char == '(') - int(char == ')')
			if char == ' ' && depth == 0 {
				across[i], down[i] = corner[:at], corner[at + 1:]
				break
			}
		}
	}
	from := b.out_count
	for side, k in ([2][4]string{across, down}) {
		if k == 1 && down == across {
			break
		}
		out(b, " / " if k == 1 else "")
		side := side
		for text, i in side[:sides_needed(side)] {
			out(b, " " if i > 0 else "")
			out(b, text)
		}
	}
	b.out_count = start + copy(b.out[start:], b.out[from:b.out_count])
}

@(private = "file")
border_joined :: proc "contextless" (b: ^Block, short: Short) -> (important, ok: bool) {
	start := b.out_count
	count := 0
	anyway := [3]string{"medium", "none", "currentcolor"}
	common := "" // the word that all properties have, if the first one is that
	for base, i in ([3]Property{of_length(.Border_Top_Width), of_word(.Border_Top_Style), of_color(.Border_Top_Color)}) {
		if b.out_count > start {
			out(b, " ")
		}
		from := b.out_count
		text := ""
		for side in 0 ..< Property(4) {
			if !covers(short, base + side) {
				continue
			}
			at := b.out_count
			e := Entry{sets = sets_of(base + side, .None), property = base + side}
			is_important, has := get(b, &e)
			one := string(b.out[at:b.out_count])
			if !has || text != "" && one != text || count > 0 && is_important != important {
				b.out_count = start
				return false, false
			}
			important = is_important
			count += 1
			if text == "" {
				text = one
			} else {
				b.out_count = at
			}
		}
		b.out_count = from + len(text)
		if i == 0 && is_common_word(text) {
			common = text
		}
		if i > 0 && (common != "" || is_common_word(text)) {
			if text != common {
				b.out_count = start
				return false, false
			}
			b.out_count = start + len(common)
			continue
		}
		if text == anyway[i] {
			b.out_count = max(from - 1, start)
		}
	}
	if short == .Border { // it says that there is no picture, so that has to be so
		for initial, i in BORDER_IMAGE_INITIAL {
			p := of_other(.Border_Image_Source) + Property(i)
			from := b.out_count
			e := Entry{sets = sets_of(p, .None), property = p}
			is_important, has := get(b, &e)
			text := string(b.out[from:b.out_count])
			b.out_count = from
			if !has || is_important != important || text != (common if common != "" else initial) {
				b.out_count = start
				return false, false
			}
		}
	}
	if b.out_count == start {
		out(b, anyway[0])
	}
	return important, true
}

// https://www.w3.org/TR/css-backgrounds-3/#the-border-image and https://www.w3.org/TR/css-masking-1/#the-mask-border
@(private = "file")
border_image_joined :: proc "contextless" (b: ^Block, short: Short) -> (important, ok: bool) {
	start := b.out_count
	first, count := border_parts(short)
	all: [MASK_BORDER_PARTS]string
	texts := all[:count]
	common := 0 // so many are a word that all properties have
	for &text, i in texts {
		p := first + Property(i)
		from := b.out_count
		e := Entry{sets = sets_of(p, .None), property = p}
		is_important, has := get(b, &e)
		if !has || i > 0 && is_important != important {
			b.out_count = start
			return false, false
		}
		important = is_important
		text = string(b.out[from:b.out_count])
		common += int(is_common_word(text))
	}
	if common > 0 {
		for text in texts {
			if text != texts[0] {
				b.out_count = start
				return false, false
			}
		}
		b.out_count = start + len(texts[0])
		return important, true
	}
	w := Writer{into = b.out[b.out_count:]}
	border_image_join(&w, short, texts)
	b.full |= w.full
	b.out_count = start + copy(b.out[start:], written(&w))
	return important, true
}

@(private = "file")
is_common_word :: proc "contextless" (text: string) -> bool {
	#partial switch word_find(text) {
	case .Inherit, .Initial, .Unset, .Revert, .Revert_Layer: return true
	}
	return false
}

// What is `normal` is left out, and `none` stands for ligatures alone. https://www.w3.org/TR/css-fonts-4/#font-variant-prop
@(private = "file")
variant_joined :: proc "contextless" (b: ^Block) -> (important, ok: bool) {
	c := b.c
	start := b.out_count
	texts: [3]Span
	words: [3]Word
	common := 0 // so many are a word that all properties have
	is_same, is_plain := true, true // all of them, and those behind the first one
	for p, i in ([3]Property{of_other(.Font_Ligatures), of_word(.Font_Caps), of_word(.Font_Position)}) {
		e := Entry{sets = sets_of(p, .None), property = p}
		is_important, has := get(b, &e)
		texts[i] = keep(c, string(b.out[start:b.out_count]))
		b.out_count = start
		if !has || i > 0 && is_important != important {
			return false, false
		}
		important = is_important
		words[i] = word_find(text_of(c, texts[i]))
		common += int(words[i] != .None && is_common(c, texts[i]))
		is_same &&= words[i] == words[0]
		is_plain &&= i == 0 || words[i] == .Normal
	}
	if common > 0 && !is_same || words[0] == .None && !is_plain {
		return false, false
	}
	if words[0] != .Normal || is_plain {
		out(b, text_of(c, texts[0]))
	}
	for i in 1 ..< len(texts) {
		if common == 0 && words[i] != .Normal {
			out(b, " " if b.out_count > start else "")
			out(b, text_of(c, texts[i]))
		}
	}
	return important, true
}

// https://drafts.csswg.org/css-transitions-2/#transition-shorthand-property
@(private = "file")
transition_joined :: proc "contextless" (b: ^Block) -> (important, ok: bool) {
	c := b.c
	start := b.out_count
	texts: [LIST_PARTS]Span
	common := 0 // so many are a word that all properties have
	for &text, i in texts {
		p := of_other(.Transition_Property) + Property(i)
		e := Entry{sets = sets_of(p, .None), property = p}
		is_important, has := get(b, &e)
		text = keep(c, string(b.out[start:b.out_count]))
		b.out_count = start
		if !has || i > 0 && is_important != important {
			return false, false
		}
		important = is_important
		word := word_find(text_of(c, text))
		common += int(word != .None && is_common(c, text))
	}
	if common > 0 {
		for text in texts {
			if common < len(texts) || text_of(c, text) != text_of(c, texts[0]) {
				return false, false
			}
		}
		out(b, text_of(c, texts[0]))
		return important, true
	}
	w := Writer{into = b.out[start:]}
	if !transition_join(c, &w, &texts, computed = false) {
		return false, false
	}
	b.full |= w.full
	b.out_count += w.count
	return important, true
}

// -- Writing --

@(private)
out :: proc "contextless" (b: ^Block, text: string) {
	b.work += 1 + len(text) / BYTES_A_STEP
	count := copy(b.out[b.out_count:], text)
	b.out_count += count
	b.full |= count < len(text)
}

@(private)
out_lower :: proc "contextless" (b: ^Block, text: string) {
	from := b.out_count
	out(b, text)
	for &c in b.out[from:b.out_count] {
		c = html.lower(c)
	}
}

// A part of a shorthand gets the shortest name, as the others are for older pages or for text of another direction.
@(private = "file")
out_name :: proc "contextless" (b: ^Block, e: ^Entry) {
	if e.custom {
		out(b, text_of(b.c, e.name))
		return
	}
	if e.name.count > 0 {
		out_lower(b, text_of(b.c, e.name))
		return
	}
	name := ""
	for known in KNOWN {
		if known.short == .None && known.property == e.property && (name == "" || known.name[0] != '-' && (name[0] == '-' || len(known.name) < len(name))) {
			name = known.name
		}
	}
	out(b, name)
}

// Whether out_decl can write it
@(private = "file")
is_plain :: proc "contextless" (d: ^Decl) -> bool {
	#partial switch d.kind {
	case .Inherit, .Initial, .Unset, .Length, .Percent, .Number, .Color, .Current: return true
	case .Word: return d.word != .None_Such
	case .Text: return transition_is(d.property) || is_border_part(d.property)
	}
	return false
}

@(private = "file")
out_decl :: proc "contextless" (b: ^Block, d: ^Decl) {
	if is_intrinsic(d.property) && d.color != 0 {
		out(b, "auto ")
	}
	if box := Word(d.color); d.property == of_other(.Clip_Margin) && d.kind == .Length && box != .None_Such && box != .Padding_Box {
		out(b, word_names[box])
		if d.number == 0 {
			return
		}
		out(b, " ")
	}
	#partial switch d.kind {
	case .Inherit: out(b, "inherit")
	case .Initial: out(b, "initial")
	case .Unset:   out(b, word_names[d.word])
	case .Word:
		out(b, word_names[d.word] if d.property != of_word(.White_Space) else collapse_name(d.word))
		if d.property == of_word(.Font_Style) && d.word == .Oblique && d.number != LEAN_USUAL {
			out(b, " ")
			out_number(b, d.number)
			out(b, "deg")
		}
	case .Current: out(b, "currentcolor")
	case .Color:
		if d.span.count > 0 {
			out_lower(b, text_of(b.c, d.span))
		} else {
			out_color(b, d.color)
		}
	case .Length:
		if d.word != .None_Such { // thin, medium, thick and normal, which it stands for
			out(b, word_names[d.word])
			return
		}
		out_number(b, d.number)
		out(b, unit_names[d.unit])
	case .Percent:
		if d.property == of_other(.Font_Width) && d.word != .None_Such {
			out(b, word_names[d.word])
			return
		}
		out_number(b, d.number)
		out(b, "%")
	case .Number:
		if d.property == of_other(.Font_Ligatures) {
			into: [LIGATURES_BYTES]u8
			out(b, ligatures_text(transmute(Ligatures)u8(d.number), &into))
			return
		}
		out_number(b, d.number)
	case .Text:
		if is_border_part(d.property) {
			out_border_image(b, &Entry{property = d.property, value = d.span})
			return
		}
		out(b, text_of(b.c, d.span))
	}
	if in_four(.Radius_Top_Left, d.property) && d.more.count > 0 { // how far the corner reaches down
		out(b, " ")
		out_tokens(b, &Entry{property = d.property, value = d.more}, int(d.more.at), int(d.more.at + d.more.count), 0)
	}
}

// With up to six digits behind the point, and no more than a number here can hold
@(private)
out_number :: proc "contextless" (b: ^Block, number: f32) {
	size := f64(abs(number))
	places := 6
	for limit := f64(10); places > 0 && size >= limit; limit *= 10 {
		places -= 1
	}
	scale := i64(1)
	for _ in 0 ..< places {
		scale *= 10
	}
	all := i64(size * f64(scale) + 0.5)
	if number < 0 && all != 0 {
		out(b, "-")
	}
	digits: [24]u8
	at := len(digits)
	whole, part := all / scale, all % scale
	if part != 0 {
		for _ in 0 ..< places {
			if at < len(digits) || part % 10 != 0 {
				at -= 1
				digits[at] = u8('0' + part % 10)
			}
			part /= 10
		}
		at -= 1
		digits[at] = '.'
	}
	for {
		at -= 1
		digits[at] = u8('0' + whole % 10)
		whole /= 10
		if whole == 0 {
			break
		}
	}
	out(b, string(digits[at:]))
}

// https://drafts.csswg.org/cssom/#serialize-a-css-component-value
@(private)
out_color :: proc "contextless" (b: ^Block, color: u32) {
	alpha := color >> 24
	out(b, "rgb(" if alpha == 255 else "rgba(")
	for shift in ([3]u32{16, 8, 0}) {
		out_number(b, f32(color >> shift & 255))
		if shift > 0 {
			out(b, ", ")
		}
	}
	if alpha != 255 {
		out(b, ", ")
		short := f32(int(f32(alpha) / 2.55 + 0.5)) / 100
		out_number(b, short if u32(short * 255 + 0.5) == alpha else f32(int(f32(alpha) / 0.255 + 0.5)) / 1000)
	}
	out(b, ")")
}

// Whether a 0 without a unit is a length there
@(private = "file")
has_lengths :: proc "contextless" (e: ^Entry) -> bool {
	#partial switch e.short {
	case .None:
		return int(e.property) < P_WORDS || e.property == of_other(.Font_Size) || e.property == of_other(.Outline_Width) || e.property == of_other(.Outline_Offset) || e.property == of_other(.Rule_Width) || e.property == of_other(.Row_Rule_Width) || is_rule_inset(e.property) || e.property == of_other(.Columns_Width) || e.property == of_other(.Columns_Height) || is_intrinsic(e.property) || e.property == of_other(.Clip_Margin) || e.property == of_other(.Shape_Margin)
	case .Margin, .Margin_Block, .Margin_Inline, .Padding, .Padding_Block, .Padding_Inline, .Inset, .Inset_Block, .Inset_Inline, .Border, .Border_Top,
	     .Border_Right, .Border_Bottom, .Border_Left, .Border_Block, .Border_Inline, .Border_Width, .Border_Block_Width, .Border_Inline_Width,
	     .Border_Radius, .Border_Spacing, .Background_Position, .Gap, .Outline, .Column_Rule, .Intrinsic_Size, .Decoration_Inset,
	     .Row_Rule, .Both_Rules, .Both_Widths,
	     .Column_Insets, .Column_Insets_Start, .Column_Insets_End, .Column_Insets_Cap, .Column_Insets_Junction,
	     .Row_Insets, .Row_Insets_Start, .Row_Insets_End, .Row_Insets_Cap, .Row_Insets_Junction,
	     .Both_Insets, .Both_Insets_Start, .Both_Insets_End, .Both_Insets_Cap, .Both_Insets_Junction,
	     .Both_Cap_Start, .Both_Cap_End, .Both_Junction_Start, .Both_Junction_End: return true
	}
	return false
}

// The value of one, with its white space, numbers, colors and words in the one form that all browsers give
@(private = "file")
out_value :: proc "contextless" (b: ^Block, e: ^Entry) {
	c := b.c
	if e.custom || e.replaced {
		out(b, text_of(c, e.value))
		return
	}
	if e.short == .None && (transition_is(e.property) || e.property == of_other(.Font_Ligatures)) && !e.raw {
		first := c.decl_count
		defer c.decl_count = first
		for &d in parts_of(b, e) {
			out_decl(b, &d)
		}
		return
	}
	from, to := int(e.value.at), int(e.value.at + e.value.count)
	if e.short == .None && e.property == of_other(.Font_Size_Adjust) { // the first name is what it is without one
		r := Reader{c, from, to}
		if t := next_solid(&r); t.kind == .Ident && html.same(text_of(c, t.text), adjust_names[.Ex_Height]) {
			from = r.at
		}
	}
	if e.short == .None && e.property == of_other(.Position_Area) {
		into: [AREA_BYTES]u8
		if area := area_text(c, e.value, false, &into); area != "" {
			out(b, area)
			return
		}
	}
	if e.short == .None && e.property == of_other(.Position_Try_Fallbacks) {
		into: [VALUE_BYTES]u8
		if all := fallbacks_text(c, e.value, false, into[:]); all != "" {
			out(b, all)
			return
		}
	}
	if e.short == .None && is_border_part(e.property) {
		out_border_image(b, e)
		return
	}
	start := b.out_count
	out_tokens(b, e, from, to, 0)
	is_shape := e.property == of_other(.Shape_Outside) || e.property == of_other(.Clip_Path)
	if e.short != .None || b.full || !is_shape && e.property != of_other(.Shape_Margin) {
		return
	}
	used, cut := c.used, c.cut
	defer c.used, c.cut = used, cut
	into: [VALUE_BYTES]u8
	w := Writer{into = into[:]}
	text := keep(c, string(b.out[start:b.out_count]))
	if !c.cut && (shape_put(c, &w, e.property, text, .Said) if is_shape else sum_put(c, &w, text)) && !w.full {
		b.out_count = start
		out(b, written(&w))
	}
}

// One of the parts of `border-image` or `mask-border`, whose sides are left out if they are as those across from them
@(private = "file")
out_border_image :: proc "contextless" (b: ^Block, e: ^Entry) {
	c := b.c
	from, to := int(e.value.at), int(e.value.at + e.value.count)
	part, _ := border_part(e.property)
	if from == to {
		out(b, border_part_initial(e.property))
		return
	}
	pieces: [PIECES_MOST]Piece
	sizes := Sizes{font = 16, root = 16, line = 18}
	count, ok := pieces_read(c, from, to, &sizes, &pieces)
	if !ok || part == .Source || is_common(c, e.value) {
		out_tokens(b, e, from, to, 0)
		return
	}
	start := b.out_count
	texts: [4]string
	ends: [4]int
	sides := 0
	filled := false
	for &piece in pieces[:count] {
		if html.same(text_of(c, piece.name), "fill") {
			filled = true
			continue
		}
		if sides == len(texts) {
			break
		}
		out(b, " " if sides > 0 else "")
		at := b.out_count
		out_tokens(b, e, int(piece.text.at), int(piece.text.at + piece.text.count), 0)
		texts[sides], ends[sides] = string(b.out[at:b.out_count]), b.out_count
		sides += 1
	}
	if sides == 0 {
		b.out_count = start
		return
	}
	for i in sides ..< len(texts) {
		texts[i] = texts[max(i - 2, 0)]
	}
	b.out_count = ends[sides_needed(texts) - 1]
	out(b, " fill" if filled else "")
}

// A part of it, in so many brackets
@(private)
out_tokens :: proc "contextless" (b: ^Block, e: ^Entry, from, to, around: int) {
	c := b.c
	r := Reader{c, from, to}
	spaced, first := false, true // white space came, and nothing or a bracket is in front
	depth := around
	anchors: u64 // a bit for each depth that is in the ( ) of anchor() or anchor-size()
	gradients, turns: u64 // the same for gradients, and for those of them whose colors stand at angles
	for {
		t := next(&r)
		slash := t.kind == .Delim && t.char == '/' && depth == 0
		#partial switch t.kind {
		case .End: return
		case .Space:
			spaced = !first
			continue
		}
		if slash || t.kind == .Comma {
			out(b, " / " if slash else ", ")
			spaced, first = false, true
			continue
		}
		if spaced && t.kind != .Close {
			out(b, " ")
		}
		spaced, first = false, false
		source := string(c.bytes[t.at:r.at])
		#partial switch t.kind {
		case .Number:
			out_number(b, t.number)
			if t.number == 0 && (depth == 0 && has_lengths(e) || anchors >> uint(depth) & 1 != 0) {
				out(b, "px")
			} else if t.number == 0 && gradients >> uint(depth) & 1 != 0 {
				out(b, "deg" if turns >> uint(depth) & 1 != 0 else "px")
			}
		case .Percent:
			out_number(b, t.number)
			out(b, "%")
		case .Dimension:
			out_number(b, t.number)
			out_lower(b, text_of(c, t.text))
		case .Hash:
			if color, ok := color_hex(text_of(c, t.text)); ok {
				out_color(b, color)
			} else {
				out(b, source)
			}
		case .String: out_string(b, text_of(c, t.text))
		case .Url:
			out(b, "url(")
			out_string(b, text_of(c, t.text))
			out(b, ")")
		case .Ident:
			word := text_of(c, t.text)
			_, is_color := color_named(word)
			is_ours := e.short == .None && (int(e.property) < P_OTHERS || e.property == of_other(.Clip_Path) || e.property == of_other(.Shape_Outside) || e.property == of_other(.Border_Shape)) || word_find(word) != .None_Such || is_color || html.same(word, "currentcolor")
			if (is_ours || e.raw) && !is_dashed(word) {
				out_lower(b, source)
			} else {
				out(b, source)
			}
		case .Function:
			name := text_of(c, t.text)
			in_gradient := gradients >> uint(depth) & 1 != 0
			if out_tint(b, e, &r, name) {
				continue
			}
			if e.raw && html.same(name, "calc") {
				if inner, ok := anchor_alone(&r); ok { // https://www.w3.org/TR/css-values-4/#calc-simplification
					out_tokens(b, e, int(inner.at), int(inner.at + inner.count), depth)
					continue
				}
				if (depth == 0 || in_gradient) && out_sorted(b, e, &r, in_gradient) {
					continue
				}
			}
			out_lower(b, source)
			depth += 1
			first = true
			if gradient_is(name) {
				gradients |= 1 << uint(depth)
				if html.same(name, "conic-gradient") || html.same(name, "repeating-conic-gradient") {
					turns |= 1 << uint(depth)
				}
				inside := r.at
				if head, ok := head_read(&r, name); ok {
					out_head(b, e, &head, depth)
				} else {
					r.at = inside
				}
			}
			if function := math_find(name); function == .Anchor || function == .Anchor_Size {
				anchors |= 1 << uint(depth)
				if place, name_, ok := anchor_turned(&r); ok { // the name comes first
					out(b, text_of(c, name_))
					out(b, " ")
					out_tokens(b, e, int(place.at), int(place.at + place.count), depth)
					first = false
				}
			}
		case .Open:
			out(b, source)
			depth += 1
			first = true
		case .Close:
			out(b, source)
			anchors &~= 1 << uint(depth)
			gradients &~= 1 << uint(depth)
			turns &~= 1 << uint(depth)
			depth -= 1
		case: out(b, source)
		}
	}
}

// What a gradient has in front of its colors, with the comma behind it
@(private = "file")
out_head :: proc "contextless" (b: ^Block, e: ^Entry, h: ^Head, depth: int) {
	from := b.out_count
	part :: proc "contextless" (b: ^Block, from: int, text: string) {
		out(b, " " if b.out_count > from else "")
		out(b, text)
	}
	amount :: proc "contextless" (b: ^Block, e: ^Entry, text: Span, unit: string, depth: int) {
		r := Reader{b.c, int(text.at), int(text.at + text.count)}
		if t := next_solid(&r); t.kind == .Number { // it is 0
			out(b, "0")
			out(b, unit)
			return
		}
		out_tokens(b, e, int(text.at), int(text.at + text.count), depth)
	}
	for word in h.words {
		if word != "" {
			part(b, from, word)
		}
	}
	for text in h.amounts[:h.amount_count] {
		part(b, from, "")
		amount(b, e, text, "px" if h.is_radial else "deg", depth)
	}
	for text, i in h.place[:h.place_count] {
		part(b, from, "at " if i == 0 else "")
		amount(b, e, text, "px", depth)
	}
	if h.has_space {
		part(b, from, "in ")
		out(b, space_names[h.how.space])
		out(b, hue_texts[h.how.hue])
	}
	if b.out_count > from {
		out(b, ", ")
	}
}

// Behind the ( of a calculation: whether it is no more than an anchor() or anchor-size(). Then it is passed over.
@(private = "file")
anchor_alone :: proc "contextless" (r: ^Reader) -> (inner: Span, ok: bool) {
	ahead := r^
	t := next_solid(&ahead)
	if t.kind != .Function {
		return
	}
	if function := math_find(text_of(r.c, t.text)); function != .Anchor && function != .Anchor_Size {
		return
	}
	block_skip(&ahead)
	inner = span(int(t.at), ahead.at)
	if end := next_solid(&ahead); end.kind != .Close && end.kind != .End {
		return
	}
	r^ = ahead
	return inner, true
}

@(private = "file")
Term :: struct {
	text: Span,
	rank: enum u8 {
		Percent,
		Length,
		Other,
	},
	count: int, // of its parts
	number: f32, // if it is one
	is_number: bool,
}

// Behind the ( of a calc() with an anchor in it, or of a sum in a gradient: writes it with the parts of a sum or a product in
// their order, and passes over it. False if it is in that order, or is none of the plain ones, and then nothing is done.
// https://www.w3.org/TR/css-values-4/#sort-a-calculations-children
@(private = "file")
out_sorted :: proc "contextless" (b: ^Block, e: ^Entry, r: ^Reader, in_gradient: bool) -> bool {
	c := r.c
	terms: [8]Term
	count, ranks := 0, [3]int{}
	sign := u8(0) // between all of them
	has_anchor := false
	ahead := r^
	for {
		t := next_solid(&ahead)
		term := &terms[count]
		#partial switch t.kind {
		case .End: return false
		case .Close, .Delim:
			if term.count != 1 {
				return false
			}
			ranks[int(term.rank)] += 1
			count += 1
			if t.kind == .Delim {
				if count == len(terms) || sign != 0 && sign != t.char || t.char == '-' {
					return false
				}
				sign = t.char
				continue
			}
		case:
			#partial switch t.kind {
			case .Percent:   term.rank = .Percent
			case .Dimension: term.rank = .Length
			case .Number:    term.rank, term.number, term.is_number = .Other, t.number, true
			case .Function, .Open:
				term.rank = .Other
				inner := Reader{c, int(t.at), 0}
				block_skip(&ahead)
				inner.end = ahead.at
				for one := next(&inner); one.kind != .End; one = next(&inner) {
					if function := math_find(text_of(c, one.text)) if one.kind == .Function else .None; function == .Anchor || function == .Anchor_Size {
						has_anchor = true
					}
				}
			case: return false
			}
			term.text = span(int(t.at), ahead.at)
			term.count += 1
			continue
		}
		break
	}
	if !has_anchor && !(in_gradient && sign == '+') || count < 2 {
		return false
	}
	switch sign {
	case '+':
		if ranks[0] > 1 || ranks[1] > 1 { // they would have to be added up
			return false
		}
		out(b, "calc(")
		is_first := true
		for rank in 0 ..< len(ranks) {
			for &term in terms[:count] {
				if int(term.rank) == rank {
					out(b, "" if is_first else " + ")
					out_tokens(b, e, int(term.text.at), int(term.text.at + term.text.count), 1)
					is_first = false
				}
			}
		}
	case '*', '/':
		if count != 2 || !terms[1].is_number || terms[0].is_number || terms[1].number == 0 {
			return false
		}
		out(b, "calc(")
		out_number(b, terms[1].number if sign == '*' else 1 / terms[1].number)
		out(b, " * ")
		out_tokens(b, e, int(terms[0].text.at), int(terms[0].text.at + terms[0].text.count), 1)
	case: return false
	}
	out(b, ")")
	r^ = ahead
	return true
}

// Behind the ( of one of those: the side or the size if the name of the anchor stands behind it, and that name. Then both are
// passed over.
@(private = "file")
anchor_turned :: proc "contextless" (r: ^Reader) -> (place, name: Span, ok: bool) {
	ahead := r^
	t := next_solid(&ahead)
	#partial switch t.kind {
	case .Ident:
		if is_dashed(text_of(r.c, t.text)) {
			return
		}
	case .Percent:
	case .Function: block_skip(&ahead)
	case: return
	}
	place = span(int(t.at), ahead.at)
	behind := next_solid(&ahead)
	if behind.kind != .Ident || !is_dashed(text_of(r.c, behind.text)) {
		return
	}
	r^ = ahead
	return place, behind.text, true
}

// https://drafts.csswg.org/cssom/#serialize-a-string
@(private = "file")
out_string :: proc "contextless" (b: ^Block, text: string) {
	out(b, "\"")
	from := 0
	for i in 0 ..< len(text) {
		switch text[i] {
		case '"', '\\':
			out(b, text[from:i])
			out(b, "\\")
			from = i
		case 1 ..= 0x1F, 0x7F:
			out(b, text[from:i])
			code := [4]u8{'\\', '0' + text[i] >> 4, hex.digit(text[i]), ' '}
			if text[i] < 0x10 {
				out(b, "\\")
				out(b, string(code[2:]))
			} else {
				out(b, string(code[:]))
			}
			from = i + 1
		}
	}
	out(b, text[from:])
	out(b, "\"")
}
