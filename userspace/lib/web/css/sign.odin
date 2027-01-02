package css

import "lib:checksum"
import "lib:web/html"

/*
Which selectors can have anything to do with a change. A page can have 24,000 of them, and a script can change as many
attributes, of which most are in no selector at all.

Each selector has 64 bits for what it speaks of, also in its lists: one for each state and for what goes by certain attributes,
and 32 that its names of classes, ids and attributes share by their hash. A change has the same bits, and what has none of them
is passed over. Two names with the same bit only cost time, as `selector_reads` looks at what is left.
*/

@(private = "file")
NAMES :: u64(0xFFFF_FFFF) << 32
@(private = "file")
STATES_FROM :: 16
#assert(STATES_FROM + len(State) <= 32)

// Those that ask for an attribute without its name. Their numbers have different bits.
@(private = "file")
KINDS :: bit_set[Part_Kind; u64]{.Link, .Visited, .Any_Link, .Enabled, .Disabled, .Lang}

@(private = "file")
kind_bit :: proc "contextless" (kind: Part_Kind) -> u64 {
	return 1 << (uint(kind) % STATES_FROM)
}

@(private = "file")
state_bit :: proc "contextless" (state: State) -> u64 {
	return 1 << (STATES_FROM + uint(state))
}

// `sort` keeps classes, ids and attributes apart. In any case, as classes are the same like that in an old page.
@(private = "file")
name_hash :: proc "contextless" (sort: u8, name: string) -> u32 {
	h := (checksum.FNV32 ~ u32(sort)) * checksum.FNV32_PRIME
	for c in transmute([]u8)name {
		h = (h ~ u32(c | 0x20 if c >= 'A' && c <= 'Z' else c)) * checksum.FNV32_PRIME
	}
	return h ~ h >> 15
}

@(private = "file")
name_bit :: proc "contextless" (hash: u32) -> u64 {
	return 1 << (32 + hash >> 12 % 32)
}

@(private = "file")
sign_of :: proc "contextless" (c: ^Sheets, number: u32, depth: int) -> (sign: u64) {
	if depth > DEPTH_MOST {
		c.sign_all = true
		return ~u64(0)
	}
	s := &c.selectors[number]
	for &p in c.parts[s.first:][:s.count] {
		sort: u8
		#partial switch p.kind {
		case .Class: sort = '.'
		case .Named: sort = '#'
		case .Attr, .Attr_Is, .Attr_Word, .Attr_Dash, .Attr_Starts, .Attr_Ends, .Attr_Has: sort = '['
		case .State: sign |= state_bit(p.state)
		case .Any, .Not, .Has, .Host:
			for other := p.list; other != 0; other = c.selectors[other].next {
				sign |= sign_of(c, other, depth + 1)
			}
		case:
			if p.kind in KINDS {
				sign |= kind_bit(p.kind)
			}
		}
		if sort != 0 {
			hash := name_hash(sort, text_of(c, p.name))
			sign |= name_bit(hash)
			c.sign_names[hash % 4096 / 64] |= 1 << (hash % 64)
		}
	}
	return
}

// The bits of a change, or none if no selector speaks of it. Not for one of the order of elements.
@(private)
subject_sign :: proc "contextless" (c: ^Sheets, what: ^Subject) -> (sign: u64) {
	for ; c.sign_count < c.selector_count; c.sign_count += 1 {
		if c.selectors[c.sign_count].top {
			c.signs[c.sign_count] = sign_of(c, u32(c.sign_count), 0)
		} else {
			c.signs[c.sign_count] = 0 // whoever has it in a list speaks for it
		}
	}
	if what.order || what.filled || c.sign_all {
		return ~u64(0)
	}
	for state in what.states {
		sign |= state_bit(state)
	}
	if what.attr == "" {
		return
	}
	for kind in KINDS {
		if part_reads(c, &{kind = kind}, what) || kind == .Lang && part_reads(c, &{kind = kind, folds = true}, what) {
			sign |= kind_bit(kind)
		}
	}
	for state in State {
		if part_reads(c, &{kind = .State, state = state}, what) {
			sign |= state_bit(state)
		}
	}
	name :: proc "contextless" (c: ^Sheets, sort: u8, text: string) -> u64 {
		hash := name_hash(sort, text)
		return name_bit(hash) if c.sign_names[hash % 4096 / 64] >> (hash % 64) & 1 != 0 else 0
	}
	sign |= name(c, '[', what.attr) | name(c, '[', html.key_local(what.attr))
	switch what.attr {
	case "id": sign |= name(c, '#', what.before) | name(c, '#', what.after)
	case "class":
		if len(what.before) + len(what.after) > WORDS_MOST {
			return sign | NAMES
		}
		for list, i in ([2]string{what.before, what.after}) {
			for at := 0; at < len(list); {
				for at < len(list) && html.is_space(list[at]) {
					at += 1
				}
				from := at
				for at < len(list) && !html.is_space(list[at]) {
					at += 1
				}
				word := list[from:at]
				if bit := name(c, '.', word); word != "" && bit & ~sign != 0 && !word_in(what.after if i == 0 else what.before, word, false) {
					sign |= bit
				}
			}
		}
	}
	return
}
