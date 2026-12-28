package browse

import "base:intrinsics"
import "lib:compress/brotli"
import "lib:draw/font"
import "lib:encoding/hex"
import "lib:ipc"
import "lib:net/url"
import "lib:strings"
import "lib:web/css"
import "lib:web/html"

/*
Fonts that a page brings along. lib:web/css knows no names of fonts, only what comes near them, so the one of the text takes
the place of our font without serifs or of that with them, as far as it has the letters. The font with a fixed width stays,
as all others look there for what they do not have. https://www.w3.org/TR/css-fonts-4/#font-face-rule
*/

@(private = "file")
FONT_BYTES   :: 1 << 20 // our choice, like all of these: of one that is unpacked
@(private = "file")
ROOM_BYTES   :: 2 << 20 // while it is; a power of two
@(private = "file")
RULES_MOST   :: 48
@(private = "file")
STACKS_MOST  :: 48

// One @font-face that we could use
@(private = "file")
Rule :: struct {
	family:      u64, // the hash of its name
	least, most: int, // how strong it is
	address:     Address,
}

// A list of names that begins with one that is not ours
@(private = "file")
Stack :: struct {
	family:   u64,
	variable: u64, // the hash of the custom property that has it, or 0
	near:     css.Family,
	score:    int,
}

@(private = "file")
Slot :: struct {
	name:   u64, // the hash of its address. 0: nothing is in it
	key:    Key, // what was asked for
	wanted: u64,
	bytes:  []u8,
	font:   font.Font,
	is_on:  bool,
}

@(private = "file")
g_rules: [RULES_MOST]Rule
@(private = "file")
g_rule_count: int
@(private = "file")
g_stacks: [STACKS_MOST]Stack
@(private = "file")
g_stack_count: int
@(private = "file")
g_body_variable: u64
@(private = "file")
g_slots: [2][2]Slot // without and with serifs; regular and bold
@(private = "file")
NEAR := [2]css.Family{.Sans, .Serif}
@(private = "file")
g_first: struct { // the fonts of the system
	is_known:    bool,
	fonts, bold: [css.Family]font.Font,
	has_bold:    bit_set[css.Family],
}

// Finds what the sheets ask for, and asks for it. Call it once they were read.
fonts_find :: proc "contextless" () {
	g_rule_count, g_stack_count, g_body_variable = 0, 0, 0
	d := &g_page.d
	for i in 0 ..< g_sheet_count {
		s := &g_sheets[i]
		if s.hash == 0 {
			for text := d.nodes[html.find(d, s.node)].first; text != 0; text = d.nodes[text].next {
				sheet_scan(html.text_of(d, d.nodes[text].text), i + 1)
			}
		} else if text, _, ok := sheet_text(s); ok {
			sheet_scan(text, i + 1)
		}
	}
	if g_rule_count == 0 {
		return
	}
	for near, i in NEAR {
		best: ^Stack
		for &s in g_stacks[:g_stack_count] {
			if s.variable != 0 && s.variable == g_body_variable {
				s.score += 100
			}
			if s.near == near && (best == nil || s.score > best.score) {
				best = &s
			}
		}
		if best == nil {
			continue
		}
		regular, bold := rule_find(best.family, 400), rule_find(best.family, 700)
		if regular == nil {
			continue
		}
		font_ask(&g_slots[i][0], regular, i)
		if bold != nil && bold.most >= 600 && bold.address != regular.address {
			font_ask(&g_slots[i][1], bold, i)
		}
	}
}

@(private = "file")
rule_find :: proc "contextless" (family: u64, weight: int) -> (best: ^Rule) {
	away :: proc "contextless" (r: ^Rule, weight: int) -> int {
		return max(r.least - weight, weight - r.most, 0)
	}
	for &r in g_rules[:g_rule_count] {
		if r.family == family && (best == nil || away(&r, weight) < away(best, weight)) {
			best = &r
		}
	}
	return
}

@(private = "file")
font_ask :: proc "contextless" (s: ^Slot, rule: ^Rule, near: int) {
	name := address_hash(address_text(&rule.address))
	if s.wanted == name {
		return
	}
	s.wanted = name
	if s.name == name { // it is still there from the page before
		fonts_put(near)
		return
	}
	s.key = part_ask(address_text(&rule.address), .Font)
	if r := resource_of(s.key); r != nil && r.state == .Done {
		font_take(s, r, near)
	}
}

// True if it was a font.
font_arrived :: proc "contextless" (k: Key) -> bool {
	for &pair, i in g_slots {
		for &s in pair {
			if s.key == k && s.wanted != 0 {
				if r := resource_of(k); r != nil && r.state == .Done {
					font_take(&s, r, i)
				}
				return true
			}
		}
	}
	return false
}

@(private = "file")
font_take :: proc "contextless" (s: ^Slot, r: ^Resource, near: int) {
	data := resource_bytes(r)
	if s.bytes == nil {
		at := memory_try(FONT_BYTES)
		if at == nil { // the page has the font of the system
			return
		}
		s.bytes = at[:FONT_BYTES]
	}
	fonts_put(near, without = s) // its bytes go now
	s.name = 0
	file: []u8
	if len(data) > 4 && string(data[:4]) == "wOF2" {
		vector_room_drop() // both do not fit
		if !memory_is_there(size_of(brotli.Decoder) + ROOM_BYTES) {
			return
		}
		d := (^brotli.Decoder)(ipc.memory_new(size_of(brotli.Decoder)))
		room := ipc.memory_new(ROOM_BYTES)
		error: font.Woff_Error
		file, error = font.woff2_unpack(d, data, room[:ROOM_BYTES], s.bytes)
		ipc.memory_free(room, ROOM_BYTES)
		ipc.memory_free(([^]u8)(d), size_of(brotli.Decoder))
		if error != .None {
			return
		}
	} else if len(data) <= FONT_BYTES {
		file = s.bytes[:copy(s.bytes, data)]
	}
	f, ok := font.open(file)
	if !ok || font.glyph_find(&f, 'a') == 0 || font.glyph_find(&f, 'A') == 0 {
		return // one of signs, or one that lib:draw/font does not read
	}
	if high := f.ascent + f.descent; high < f.units_per_em / 2 || high > 3 * f.units_per_em || abs(f.ascent) > 4 * f.units_per_em {
		return // no line of text looks like that
	}
	s.font, s.name = f, s.wanted
	fonts_put(near)
	page_due(.Places)
}

// Puts the fonts that there are in their place, or those of the system.
@(private = "file")
fonts_put :: proc "contextless" (at: int, without: ^Slot = nil) {
	t := &g_page.type
	if !g_first.is_known {
		g_first = {true, t.fonts, t.bold, t.has_bold}
	}
	near := NEAR[at]
	regular, bold := &g_slots[at][0], &g_slots[at][1]
	is_there :: proc "contextless" (s, without: ^Slot) -> bool {
		return s != without && s.name != 0 && s.name == s.wanted
	}
	regular.is_on = is_there(regular, without)
	bold.is_on = regular.is_on && is_there(bold, without)
	t.fonts[near], t.bold[near] = g_first.fonts[near], g_first.bold[near]
	t.has_bold = t.has_bold - {near} + (g_first.has_bold & {near})
	if regular.is_on {
		t.fonts[near] = regular.font
		t.has_bold -= {near} // a letter is drawn twice then
	}
	if bold.is_on {
		t.bold[near] = bold.font
		t.has_bold += {near}
	}
	// All letters that were drawn are of the fonts before.
	for &f in t.faces {
		f.size = 0
	}
	for &g in t.glyphs {
		g.key = 0
	}
	t.face_count, t.last, t.glyph_count, t.ink_used = 0, 0, 0, 0
}

// Another page begins with the fonts of the system.
fonts_drop :: proc "contextless" () {
	for &pair, i in g_slots {
		was_on := pair[0].is_on || pair[1].is_on
		for &s in pair {
			s.wanted, s.key = 0, {}
		}
		if was_on {
			fonts_put(i)
		}
	}
}

// -- What the sheets say --

// Goes through the blocks of a sheet. What it does not understand it leaves out.
@(private = "file")
sheet_scan :: proc "contextless" (text: string, sheet: int) {
	start := 0 // of what stands in front of a block, or of what is in it
	head := "" // what stood in front of the innermost one
	for i := 0; i < len(text); i += 1 {
		switch text[i] {
		case '/':
			if i + 1 < len(text) && text[i + 1] == '*' {
				end := i + 2
				for end + 1 < len(text) && !(text[end] == '*' && text[end + 1] == '/') {
					end += 1
				}
				if trimmed(text[start:i]) == "" {
					start = min(end + 2, len(text))
				}
				i = end + 1
			}
		case '"', '\'':
			quote := text[i]
			i += 1
			for i < len(text) && text[i] != quote && text[i] != '\n' {
				i += 2 if text[i] == '\\' else 1
			}
		case '{':
			head = trimmed(text[start:i])
			start = i + 1
		case ';':
			if head == "" { // an @import or the like
				start = i + 1
			}
		case '}':
			if head != "" {
				if strings.starts_fold(head, "@font-face") {
					face_read(text[start:i], sheet)
				} else if head[0] != '@' {
					names_read(head, text[start:i])
				}
			}
			head = ""
			start = i + 1
		}
	}
}

@(private = "file")
trimmed :: proc "contextless" (text: string) -> string {
	from, to := 0, len(text)
	for from < to && html.is_space(text[from]) {
		from += 1
	}
	for to > from && html.is_space(text[to - 1]) {
		to -= 1
	}
	return text[from:to]
}

// The next declaration of a block. A semicolon in brackets or quotes ends none.
@(private = "file")
declaration_next :: proc "contextless" (body: string, at: ^int) -> (name, value: string, ok: bool) {
	for at^ < len(body) {
		from, colon, depth := at^, -1, 0
		quote := u8(0)
		i := from
		loop: for ; i < len(body); i += 1 {
			c := body[i]
			switch {
			case quote != 0:              quote = 0 if c == quote else quote
			case c == '"' || c == '\'':   quote = c
			case c == '(':                depth += 1
			case c == ')':                depth -= 1
			case c == ':' && colon < 0:   colon = i
			case c == ';' && depth <= 0:  break loop
			}
		}
		at^ = i + 1
		if colon > 0 {
			return trimmed(body[from:colon]), trimmed(body[colon + 1:i]), true
		}
	}
	return
}

@(private = "file")
name_hash :: proc "contextless" (name: string) -> (h: u64) {
	plain := trimmed(name)
	if len(plain) >= 2 && (plain[0] == '"' || plain[0] == '\'') {
		plain = trimmed(plain[1:len(plain) - 1])
	}
	h = 0xCBF2_9CE4_8422_2325
	for c in transmute([]u8)plain {
		h = (h ~ u64(strings.lower(c))) * 0x100_0000_01B3
	}
	return max(h, 1)
}

// The next part of a list, up to a comma that is in no brackets.
@(private = "file")
part_next :: proc "contextless" (list: string, at: ^int) -> (part: string, ok: bool) {
	if at^ >= len(list) {
		return
	}
	from, depth := at^, 0
	i := from
	for ; i < len(list) && !(list[i] == ',' && depth <= 0); i += 1 {
		depth += int(list[i] == '(') - int(list[i] == ')')
	}
	at^ = i + 1
	return trimmed(list[from:i]), true
}

// Which of our fonts a list of names leads to, as family_find of lib:web/css has it. Not ok for the one with a fixed width.
@(private = "file")
near_of :: proc "contextless" (list: string) -> (near: css.Family, ok: bool) {
	at := 0
	for name in part_next(list, &at) {
		for word in ([6]string{"mono", "courier", "consol", "menlo", "code", "icon"}) {
			if strings.find_fold(name, word) >= 0 {
				return
			}
		}
		for word in ([12]string{"sans", "arial", "helvetica", "verdana", "tahoma", "system-ui", "segoe", "roboto", "calibri", "geneva", "inter", "ubuntu"}) {
			if strings.find_fold(name, word) >= 0 {
				return .Sans, true
			}
		}
		for word in ([8]string{"serif", "georgia", "times", "palatino", "garamond", "cambria", "charter", "baskerville"}) {
			if strings.find_fold(name, word) >= 0 {
				return .Serif, true
			}
		}
	}
	return
}

// Remembers which names a rule gives to text. What it says of all the page counts most.
@(private = "file")
names_read :: proc "contextless" (selector, body: string) {
	is_body := false
	at := 0
	for part in part_next(selector, &at) {
		is_body |= html.same(part, "body") || html.same(part, "html") || part == ":root" || part == "*" || part == ":host"
	}
	at = 0
	for name, value in declaration_next(body, &at) {
		is_variable := len(name) > 2 && name[:2] == "--"
		if !is_variable && !html.same(name, "font-family") {
			continue
		}
		if strings.starts_fold(value, "var(") {
			end := 4
			for end < len(value) && value[end] != ')' && value[end] != ',' {
				end += 1
			}
			if is_body && !is_variable {
				g_body_variable = name_hash(value[4:end])
			}
			continue
		}
		near, ok := near_of(value)
		if !ok {
			continue
		}
		from := 0
		first, _ := part_next(value, &from)
		s := Stack{name_hash(first), name_hash(name) if is_variable else 0, near, 100 if is_body && !is_variable else 1}
		is_known := false
		for &other in g_stacks[:g_stack_count] {
			if other.family == s.family && other.variable == s.variable && other.near == near {
				other.score += s.score
				is_known = true
			}
		}
		if !is_known && g_stack_count < STACKS_MOST {
			g_stacks[g_stack_count] = s
			g_stack_count += 1
		}
	}
}

@(private = "file")
face_read :: proc "contextless" (body: string, sheet: int) {
	if g_rule_count == RULES_MOST {
		return
	}
	r := &g_rules[g_rule_count]
	r^ = {least = 400, most = 400}
	best := 0
	at := 0
	for name, value in declaration_next(body, &at) {
		switch {
		case html.same(name, "font-family"): r.family = name_hash(value)
		case html.same(name, "font-style"):
			if !strings.starts_fold(value, "normal") { // text that leans is made from the upright one
				return
			}
		case html.same(name, "font-weight"):
			r.least, r.most = weight_read(value)
		case html.same(name, "unicode-range"):
			if !range_has(value, 'a') {
				return
			}
		case html.same(name, "src"):
			from := 0
			for part in part_next(value, &from) {
				start := strings.find_fold(part, "url(")
				if start < 0 {
					continue
				}
				end := start + 4
				for end < len(part) && part[end] != ')' {
					end += 1
				}
				link := trimmed(part[start + 4:end])
				if len(link) >= 2 && (link[0] == '"' || link[0] == '\'') {
					link = link[1:len(link) - 1]
				}
				fits := 0
				switch {
				case strings.starts_fold(link, "data:"):
				case strings.find_fold(part, "woff2") >= 0: fits = 2
				case strings.find_fold(part, "truetype") >= 0, strings.find_fold(part, ".ttf") >= 0: fits = 1
				}
				if fits > best {
					text, ok := url.resolve(r.address.bytes[:], sheet_address(sheet), link)
					r.address.count = len(text)
					best = fits if ok && is_web(text) else 0
				}
			}
		}
	}
	if r.family != 0 && best > 0 {
		g_rule_count += 1
	}
}

// One number, or two for a font that has all between them. https://www.w3.org/TR/css-fonts-4/#font-prop-desc
@(private = "file")
weight_read :: proc "contextless" (value: string) -> (least, most: int) {
	if strings.starts_fold(value, "bold") {
		return 700, 700
	}
	numbers := [2]int{400, 0}
	count := 0
	for i := 0; i < len(value) && count < 2; {
		if value[i] < '0' || value[i] > '9' {
			i += 1
			continue
		}
		number := 0
		for i < len(value) && value[i] >= '0' && value[i] <= '9' {
			number = min(number * 10 + int(value[i] - '0'), 1000)
			i += 1
		}
		numbers[count] = number
		count += 1
	}
	return numbers[0], max(numbers[0], numbers[1])
}

// https://www.w3.org/TR/css-fonts-4/#unicode-range-desc
@(private = "file")
range_has :: proc "contextless" (value: string, letter: u32) -> bool {
	at := 0
	for part in part_next(value, &at) {
		if len(part) < 3 || part[0] != 'U' && part[0] != 'u' || part[1] != '+' {
			continue
		}
		ends: [2]u32
		which := 0
		for c in transmute([]u8)part[2:] {
			switch {
			case c == '-' && which == 0: which, ends[1] = 1, 0
			case c == '?': ends = {ends[0] << 4, ends[1] << 4 | 15}
			case hex.digit_value(c) < 16:
				digit := u32(hex.digit_value(c))
				ends[which] = ends[which] << 4 | digit
				if which == 0 {
					ends[1] = ends[0]
				}
			}
		}
		if letter >= ends[0] && letter <= ends[1] {
			return true
		}
	}
	return false
}