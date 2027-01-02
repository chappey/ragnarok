package layout

import "lib:web/css"
import "lib:web/html"

// From elements to boxes. https://www.w3.org/TR/css-display-3/#box-generation

@(private)
Builder :: struct {
	box:    u32, // what the boxes go into
	lines:  u32, // the Lines that is open, or 0
	last:   u32, // its last item
	text:   u32, // the last one that is a text, if all that is behind it is where elements begin or end that leave their text in its place, or 0
	above:  u32, // the inline element that is open
	table:  u32, // a table that nobody wrote, around cells or rows without one
}

@(private)
children_build :: proc "contextless" (l: ^Layout, box: u32, top: Id) {
	b := Builder{box = box}
	d := l.d
	s := &l.c.styles[l.boxes[box].style]
	outer := l.letter // of a box that begins with this one
	l.letter = 0
	if marker_is_text(s) {
		mark: [8]u8
		count := css.number_write(s.word[.List_Style_Type], 0, mark[:])
		count += copy(mark[count:], " ")
		number := marker_style(l, l.boxes[box].style)
		text_add(l, &b, top, string(mark[:count]), &l.c.styles[number], number)
	}
	own := u32(0)
	if kind := l.boxes[box].kind; s.letter != 0 && (kind == .Block || kind == .Cell || kind == .Caption) {
		own = l.boxes[box].style
	}
	l.letter = own if own != 0 else outer
	if s.ruby != .None && l.boxes[box].kind == .Block { // a block around a ruby: https://www.w3.org/TR/css-ruby-1/#block-ruby
		if number := anonymous(l, box, .Inline); number != 0 {
			l.c.styles[number].ruby = .Ruby
			item_add(l, &b, {kind = .Open, style = number})
			b.above = b.last
		}
	}
	if s.before != 0 {
		generated_add(l, &b, s.before, top)
	}
	if d.nodes[top].tag == .Details && d.nodes[top].space == .None && !has_summary(d, top) {
		_, open := html.attr(d, top, "open")
		text_add(l, &b, top, "\u25BE Details" if open else "\u25B8 Details", s, l.boxes[box].style)
		lines_close(l, &b)
	}
	id := html.flat_first(d, top)
	for id != 0 {
		descends := node_build(l, &b, id)
		if first := html.flat_first(d, id); descends && first != 0 {
			id = first
			continue
		}
		if descends {
			node_leave(l, &b, id)
		}
		css.counters_leave(l.c, &l.counters, id)
		next := html.flat_next(d, id)
		for ; next == 0; next = html.flat_next(d, id) {
			id = html.flat_parent(d, id)
			if id == top || id == 0 {
				id = 0
				break
			}
			node_leave(l, &b, id)
			css.counters_leave(l.c, &l.counters, id)
		}
		if id == 0 {
			break
		}
		id = next
	}
	if s.after != 0 {
		generated_add(l, &b, s.after, top)
	}
	if b.above != 0 && b.lines != 0 && l.items[b.above].node == 0 {
		item_add(l, &b, {kind = .Close, style = l.items[b.above].style})
		b.above = 0
	}
	lines_close(l, &b)
	if own != 0 {
		l.letter = outer if l.letter == own else 0
	}
	if l.boxes[box].first == 0 {
		marker_add(l, &b, top)
	}
	if kind := l.boxes[box].kind; kind == .Flex || kind == .Grid {
		order_sort(l, box)
	}
	if first := l.boxes[box].first; first != 0 && d.nodes[top].tag == .Fieldset {
		k := &l.boxes[first]
		l.boxes[box].has_legend = k.kind == .Block && d.nodes[k.node].tag == .Legend && !k.floats && !k.out
	}
}

// Gives a list item with nothing in it a line for its marker, if that stands inside. https://www.w3.org/TR/css-lists-3/#list-style-position-property
@(private = "file")
marker_add :: proc "contextless" (l: ^Layout, b: ^Builder, id: Id) {
	box := &l.boxes[b.box]
	s := style(l, b.box)
	type := s.word[.List_Style_Type]
	if box.kind != .Block || box.node == 0 || s.word[.Display] != .List_Item || s.word[.List_Style_Position] != .Inside || type == .None {
		return
	}
	text: [64]u8
	count := css.number_write(type, int(box.number), text[:])
	if type != .Disc && type != .Circle && type != .Square {
		count += copy(text[count:], ".")
	}
	box.marked = true
	number := marker_style(l, box.style)
	text_add(l, b, id, string(text[:count]), &l.c.styles[number], number)
	lines_close(l, b)
}

// Puts the items of a container in the order that they ask for. https://www.w3.org/TR/css-display-4/#order-modified-document-order
@(private)
order_sort :: proc "contextless" (l: ^Layout, box: u32) {
	order_of :: proc "contextless" (l: ^Layout, item: u32) -> i16 {
		return 0 if l.boxes[item].kind == .Lines else style(l, item).order
	}
	b := &l.boxes[box]
	any := false
	for item := b.first; item != 0; item = l.boxes[item].next {
		any |= order_of(l, item) != 0
	}
	if !any {
		return
	}
	item := b.first
	b.first, b.last = 0, 0
	for count := 0; item != 0; count += 1 {
		next := l.boxes[item].next
		mine := order_of(l, item)
		after := b.last
		if after != 0 && order_of(l, after) > mine && count < 1000 { // our choice, as this looks at all before it
			after = 0
			for at := b.first; at != 0 && order_of(l, at) <= mine; at = l.boxes[at].next {
				after = at
			}
		}
		if after == 0 {
			l.boxes[item].next = b.first
			b.first = item
		} else {
			l.boxes[item].next = l.boxes[after].next
			l.boxes[after].next = item
		}
		if l.boxes[item].next == 0 {
			b.last = item
		}
		item = next
	}
}

// True if what is in the node goes into the same box.
@(private)
node_build :: proc "contextless" (l: ^Layout, b: ^Builder, id: Id) -> bool {
	d := l.d
	n := &d.nodes[id]
	if !html.details_shows(d, id) {
		return false
	}
	if n.kind == .Text {
		number := l.items[b.above].style if b.above != 0 else l.boxes[b.box].style
		if above := d.nodes[html.flat_parent(d, id)].user; above != 0 && l.c.styles[above].word[.Display] == .Contents { // it has no box, but what is in it looks like it
			number = above
		}
		parent := l.c.styles[number]
		if is_ruby_blank(l, id, &parent) {
			return false
		}
		text_add(l, b, id, html.text_of(d, n.text), &parent, number)
		return false
	}
	if n.user == 0 {
		return false
	}
	s := &l.c.styles[n.user]
	display := s.word[.Display]
	if display == .None {
		return false
	}
	number := css.counters_enter(l.c, &l.counters, s, id, html.flat_parent(d, id))
	if display == .Contents {
		if s.before != 0 {
			generated_add(l, b, s.before, id)
		}
		return true
	}
	if n.tag == .Br && n.space == .None {
		if s.in_ruby { // https://www.w3.org/TR/css-ruby-1/#line-breaks
			return false
		}
		item_add(l, b, {kind = .Break, node = id, style = n.user})
		l.letter = 0
		return false
	}
	if n.tag == .Wbr {
		item_add(l, b, {kind = .Chance, node = id, style = n.user})
		return false
	}
	kind := Kind.Block
	control := html.control_of(d, id)
	own := false // it brings its own size
	#partial switch n.tag {
	case .Img, .Iframe, .Video, .Canvas, .Svg, .Object, .Embed: own = n.space == .None || n.tag == .Svg
	case .Button: own = false
	case: own = control != .None && control != .Custom // that shows what is in it
	}
	if own {
		kind = .Control if control != .None && control != .Image else .Picture
	}
	floats := s.word[.Float] != .None
	out := s.word[.Position] == .Absolute || s.word[.Position] == .Fixed
	in_line := false
	#partial switch display {
	case .Inline:
		if !own {
			from := b.above
			item_add(l, b, {kind = .Open, node = id, style = n.user, above = from})
			if b.last != 0 {
				b.above = b.last
			}
			l.has_bases ||= s.ruby == .Base
			if s.ruby == .Note || s.ruby == .Notes { // a line of its own begins
				l.has_notes, l.spaced = true, true
			}
			if s.before != 0 {
				generated_add(l, b, s.before, id)
			}
			if s.ruby == .Note && s.word[.Visibility] == .Collapse { // https://www.w3.org/TR/css-ruby-1/#visibility-collapse
				node_leave(l, b, id)
				return false
			}
			return true
		}
		in_line = true
	case .Inline_Block, .Inline_Flex, .Inline_Grid, .Inline_Grid_Lanes, .Inline_Table: in_line = true
	}
	#partial switch display {
	case .Flex, .Inline_Flex: kind = .Flex if !own else kind
	case .Grid, .Inline_Grid, .Grid_Lanes, .Inline_Grid_Lanes: kind = .Grid if !own else kind
	case .Table, .Inline_Table: kind = .Table if !own else kind
	case .Table_Row_Group, .Table_Header_Group, .Table_Footer_Group: kind = .Group
	case .Table_Row: kind = .Row
	case .Table_Cell: kind = .Cell
	case .Table_Caption: kind = .Caption
	case .Table_Column, .Table_Column_Group: kind = .Column
	}
	if l.boxes[b.box].depth >= DEPTH_MOST {
		l.cut = true
		return !own
	}
	parent := b.box
	#partial switch kind {
	case .Group, .Row, .Cell, .Caption, .Column:
		parent = table_place(l, b, kind)
		lines_close(l, b)
	case:
		b.table = 0
		within := l.boxes[b.box].kind
		if in_line || (b.lines != 0 && (floats || out) && within != .Flex && within != .Grid) {
			made := box_new(l, 0, n.user, kind, id)
			if made == 0 {
				return false
			}
			if b.lines == 0 {
				lines_open(l, b)
			}
			l.boxes[made].parent, l.boxes[made].number = b.lines, number
			l.boxes[made].floats, l.boxes[made].out, l.boxes[made].line_wide, l.boxes[made].item = floats, out, true, b.above
			item_add(l, b, {kind = .Float if floats else .Out if out else .Atom, node = id, style = n.user, box = made})
			l.boxes[made].depth = l.boxes[b.lines].depth + 2 // laying it out takes more of the stack
			marker_count(l, made, id)
			inner_build(l, made, id)
			return false
		}
		lines_close(l, b)
		if within == .Table || within == .Group || within == .Row {
			parent = cell_place(l, b)
		}
	}
	if parent == 0 {
		return false
	}
	made := box_new(l, parent, n.user, kind, id)
	if made == 0 {
		return false
	}
	l.boxes[made].floats, l.boxes[made].out, l.boxes[made].item, l.boxes[made].number = floats, out, b.above, number
	if kind == .Column {
		l.boxes[parent].has_columns = true
	}
	if kind == .Cell || kind == .Column { // https://html.spec.whatwg.org/multipage/tables.html#attr-tdth-colspan
		value, _ := html.attr(d, id, "colspan" if kind == .Cell else "span")
		l.boxes[made].columns = u16(clamp(html_number(value, 1), 1, 1000))
		value, _ = html.attr(d, id, "rowspan")
		l.boxes[made].rows = u16(clamp(html_number(value, 1), 1, 1000))
	}
	marker_count(l, made, id)
	inner_build(l, made, id)
	return false
}

// Does what the ::marker of a list item says about counters. https://www.w3.org/TR/css-lists-3/#marker-pseudo
@(private)
marker_count :: proc "contextless" (l: ^Layout, box: u32, id: Id) {
	if s := style(l, box); s.word[.Display] == .List_Item && s.marker != 0 {
		css.counters_enter(l.c, &l.counters, &l.c.styles[marker_style(l, l.boxes[box].style)], css.GENERATED, id)
		css.counters_leave(l.c, &l.counters, css.GENERATED)
	}
}

@(private)
inner_build :: proc "contextless" (l: ^Layout, made: u32, id: Id) {
	letter, passed := letter_leave(l, made)
	if kind := l.boxes[made].kind; kind != .Picture && kind != .Control {
		spaced := l.spaced
		children_build(l, made, id)
		l.spaced = spaced
	}
	if !passed {
		l.letter = letter
	}
}

// Only a block in the flow can begin with the first letter of the one around it. What is out of the flow does not
// count, and anything else stands before the letter, which is none then: `after` is what to go on with.
// https://www.w3.org/TR/css-pseudo-4/#first-letter-application
@(private)
letter_leave :: proc "contextless" (l: ^Layout, box: u32) -> (after: u32, passed: bool) {
	b := &l.boxes[box]
	if b.floats || b.out {
		after = l.letter
	} else if b.kind == .Block && !b.line_wide {
		return 0, true
	}
	l.letter = 0
	return
}

@(private)
node_leave :: proc "contextless" (l: ^Layout, b: ^Builder, id: Id) {
	n := &l.d.nodes[id]
	if n.kind != .Element || n.user == 0 {
		return
	}
	s := &l.c.styles[n.user]
	if s.word[.Display] == .Contents && s.after != 0 {
		generated_add(l, b, s.after, id)
	}
	if b.above == 0 || l.items[b.above].node != id {
		return
	}
	if s.after != 0 {
		generated_add(l, b, s.after, id)
	}
	if b.lines == 0 { // behind a block in it: what is at its end still has to be seen
		edge, margin := item_edges(l, &Item{kind = .Close, style = n.user}, 0)
		if edge == 0 && margin == 0 {
			b.above = l.items[b.above].above
			return
		}
		lines_open(l, b)
	}
	above := l.items[b.above].above
	item_add(l, b, {kind = .Close, node = id, style = n.user, above = above})
	b.above = above
	if s.ruby == .Note || s.ruby == .Notes { // the one around goes on behind the base
		l.spaced = false
	}
}

// Where a part of a table goes, with tables and rows around it that nobody wrote.
// https://www.w3.org/TR/CSS22/tables.html#anonymous-boxes
@(private)
table_place :: proc "contextless" (l: ^Layout, b: ^Builder, kind: Kind) -> u32 {
	at := b.box
	have := l.boxes[at].kind
	if have == .Column { // https://www.w3.org/TR/CSS22/tables.html#columns
		return at if kind == .Column else 0
	}
	if have != .Table && have != .Group && have != .Row {
		if b.table == 0 {
			lines_close(l, b)
			b.table = box_new(l, at, anonymous(l, at, .Table), .Table, 0)
		}
		at = b.table
		have = .Table
	}
	if at == 0 || kind == .Caption || kind == .Column || (kind == .Group && have == .Table) || (kind == .Row && have != .Row) {
		return at
	}
	if kind == .Cell && have != .Row {
		last := l.boxes[at].last
		if last != 0 && l.boxes[last].kind == .Row && l.boxes[last].node == 0 {
			return last
		}
		return box_new(l, at, anonymous(l, at, .Table_Row), .Row, 0)
	}
	return at
}

// The cell for what stands in a table or a row without one. All of that up to the next part of the table shares it.
@(private)
cell_place :: proc "contextless" (l: ^Layout, b: ^Builder) -> u32 {
	row := table_place(l, b, .Cell)
	if row == 0 {
		return 0
	}
	if last := l.boxes[row].last; last != 0 && l.boxes[last].kind == .Cell && l.boxes[last].node == 0 {
		return last
	}
	return box_new(l, row, anonymous(l, row, .Table_Cell), .Cell, 0)
}

// A style with only what is inherited
@(private)
anonymous :: proc "contextless" (l: ^Layout, box: u32, display: css.Word) -> u32 {
	return css.style_anonymous(l.c, l.boxes[box].style, display)
}

// -- Lines --

@(private)
lines_open :: proc "contextless" (l: ^Layout, b: ^Builder) {
	b.table = 0
	box := b.box
	if have := l.boxes[box].kind; have == .Table || have == .Group || have == .Row {
		box = cell_place(l, b)
	} else if have == .Grid && css.is_upright(style(l, box)) && contains(l, &l.boxes[box]) == .Both { // only a block can be laid out with lines that run down
		made := box_new(l, box, anonymous(l, box, .Block), .Block, 0)
		box = made if made != 0 else box
	}
	b.lines = box_new(l, box, l.boxes[box].style, .Lines, 0)
	b.last = 0
	l.spaced = true
	// Inline elements that a block interrupted go on.
	reopen(l, b, b.above)
}

@(private)
reopen :: proc "contextless" (l: ^Layout, b: ^Builder, above: u32) {
	chain: [32]u32
	count := 0
	for at := above; at != 0 && count < len(chain); at = l.items[at].above {
		chain[count] = at
		count += 1
	}
	b.above = 0
	for i := count - 1; i >= 0; i -= 1 {
		from := l.items[chain[i]]
		item_add(l, b, {kind = .Open, node = from.node, style = from.style, above = b.above, again = true})
		b.above = b.last
	}
}

@(private)
lines_close :: proc "contextless" (l: ^Layout, b: ^Builder) {
	b.lines, b.last = 0, 0
}

@(private)
item_add :: proc "contextless" (l: ^Layout, b: ^Builder, item: Item) {
	if b.lines == 0 {
		lines_open(l, b)
		if b.lines == 0 {
			return
		}
	}
	if l.item_count == len(l.items) {
		l.cut = true
		return
	}
	number := u32(l.item_count)
	l.item_count += 1
	l.items[number] = item
	if item.kind != .Close {
		l.items[number].above = b.above
	}
	if b.last != 0 {
		l.items[b.last].next = number
	} else {
		l.boxes[b.lines].item = number
	}
	b.last = number
	#partial switch item.kind {
	case .Atom, .Break:
		l.boxes[b.lines].solid = true
		b.text = 0
	case .Open, .Close: // https://www.w3.org/TR/CSS22/visuren.html#phantom-line-box
		edge, margin := item_edges(l, &l.items[number], 0)
		l.boxes[b.lines].solid |= edge > 0 || margin != 0
		s := &l.c.styles[item.style]
		if edge != 0 || margin != 0 || s.word[.Unicode_Bidi] != .Normal || s.word[.Position] != .Static || s.word[.Vertical_Align] != .Baseline {
			b.text = 0
		}
	case .Text: b.text = number
	case .Chance, .Float, .Out: b.text = 0
	}
	if item.kind == .Atom || item.kind == .Break {
		l.spaced = item.kind == .Break
	}
}

// Whether a part of a table is behind a node in one, or nothing. If not, a blank before it that is kept goes into the same cell as
// what is there. https://www.w3.org/TR/CSS22/tables.html#anonymous-boxes
@(private)
is_part_next :: proc "contextless" (l: ^Layout, id: Id) -> bool {
	d := l.d
	for at := d.nodes[id].next; at != 0; at = d.nodes[at].next {
		n := &d.nodes[at]
		if n.kind == .Text {
			for c in transmute([]u8)html.text_of(d, n.text) {
				if !html.is_space(c) {
					return false
				}
			}
		} else if n.kind == .Element && n.user != 0 {
			#partial switch l.c.styles[n.user].word[.Display] {
			case .None:
			case .Table_Row_Group, .Table_Header_Group, .Table_Footer_Group, .Table_Row, .Table_Cell, .Table_Caption, .Table_Column, .Table_Column_Group:
				return true
			case: return false
			}
		}
	}
	return true
}

// https://www.w3.org/TR/css-text-3/#white-space-rules
@(private)
text_add :: proc "contextless" (l: ^Layout, b: ^Builder, id: Id, text: string, s: ^css.Style, style_number: u32) {
	white := s.word[.White_Space]
	keeps := white == .Pre || white == .Pre_Wrap || white == .Break_Spaces
	lines := keeps || white == .Pre_Line
	items := false // its children are boxes of their own, or the parts of a table
	#partial switch l.boxes[b.box].kind {
	case .Flex, .Grid: items = true
	case .Table, .Group, .Row: items = b.above == 0 && b.lines == 0 && is_part_next(l, id)
	}
	blank := true
	for c in transmute([]u8)text {
		if !html.is_space(c) || !items && ((keeps && c != '\n') || (lines && c == '\n')) {
			blank = false
			break
		}
	}
	if blank && b.lines == 0 && (items || !keeps && !lines) {
		return // between two blocks, or items: https://www.w3.org/TR/css-flexbox-1/#flex-items
	}
	if b.lines == 0 {
		lines_open(l, b)
		if b.lines == 0 {
			return
		}
	}
	start := l.text_used
	put_byte := proc "contextless" (l: ^Layout, c: u8) {
		if l.text_used < len(l.texts) {
			l.texts[l.text_used] = c
			l.text_used += 1
		} else {
			l.cut = true
		}
	}
	change := s.word[.Text_Transform]
	in_ruby := s.in_ruby || s.ruby != .None && s.word[.Display] == .Inline || lines && is_between_parts(l, id)
	begins := true
	for i := 0; i < len(text); i += 1 {
		c := text[i]
		if c == '\r' || c == '\n' && in_ruby { // https://www.w3.org/TR/css-text-3/#white-space-processing https://www.w3.org/TR/css-ruby-1/#line-breaks
			c = ' '
		}
		if html.is_space(c) && !(keeps && c != '\f') && !(lines && c == '\n') {
			if !l.spaced {
				put_byte(l, ' ')
			}
			l.spaced = true
			begins = true
			continue
		}
		if c == 0xC2 && i + 1 < len(text) && text[i + 1] == 0xAD { // a hyphen that is only there if it is needed
			i += 1
			continue
		}
		if n := unseen_at(text[i:]); n > 0 { // spaces collapse as if it was not there: https://www.w3.org/TR/css-text-3/#white-space-phase-1
			for byte in transmute([]u8)text[i:][:n] {
				put_byte(l, byte)
			}
			i += n - 1
			continue
		}

		#partial switch change {
		case .Uppercase: c = c - 32 if c >= 'a' && c <= 'z' else c
		case .Lowercase: c = html.lower(c)
		case .Capitalize: c = c - 32 if begins && c >= 'a' && c <= 'z' else c
		}
		begins = html.is_space(c)
		l.spaced = (lines && !keeps && c == '\n')
		put_byte(l, c)
	}
	if l.text_used == start {
		return
	}
	shown := string(l.texts[start:l.text_used])
	if !blank {
		l.boxes[b.lines].solid = true
		if l.letter != 0 {
			end, is_whole := letter_end(shown)
			if end > 0 {
				letter_add(l, b, css.style_letter(l.c, l.letter, style_number), id, shown[:end])
				shown = shown[end:]
			}
			if is_whole { // or there are only signs so far, and the letter is in the next text
				l.letter = 0
			}
		}
	}
	shown = shown[signs_join(l, b, s, shown):]
	if shown != "" {
		item_add(l, b, {kind = .Text, node = id, style = style_number, text = shown})
	}
}

// Gives the signs that a text begins with to the one before it, if they stand on its last letter and look the same. Returns how many
// bytes those are. https://www.w3.org/TR/css-text-3/#boundary-shaping
@(private = "file")
signs_join :: proc "contextless" (l: ^Layout, b: ^Builder, s: ^css.Style, text: string) -> (end: int) {
	if text == "" || text[0] < 0xCC || b.last == 0 || b.text == 0 { // before U+0300 there are none
		return
	}
	before := &l.items[b.text]
	if before.text == "" || uintptr(raw_data(before.text)) + uintptr(len(before.text)) != uintptr(raw_data(text)) {
		return
	}
	from := &l.c.styles[before.style]
	if s.family != from.family || s.own != from.own || s.size != from.size || s.weight != from.weight || s.lean != from.lean ||
	   s.color[.Color] != from.color[.Color] || s.length[.Letter_Spacing] != from.length[.Letter_Spacing] || s.decoration != from.decoration {
		return
	}
	for p in ([?]css.Words{.Font_Style, .Synthesis_Style, .Visibility}) {
		if s.word[p] != from.word[p] {
			return
		}
	}
	for next := 0; next < len(text); end = next {
		if !hangs(char_next(text, &next)) {
			break
		}
	}
	before.text = string(raw_data(before.text)[:len(before.text) + end])
	return
}

// https://www.w3.org/TR/css-pseudo-4/#first-letter-styling
@(private)
letter_add :: proc "contextless" (l: ^Layout, b: ^Builder, number: u32, id: Id, text: string) {
	kept := b.above
	if l.c.styles[number].word[.Float] == .None {
		item_add(l, b, {kind = .Open, style = number})
		b.above = b.last
		item_add(l, b, {kind = .Text, node = id, style = number, text = text})
		item_add(l, b, {kind = .Close, style = number, above = kept})
		b.above = kept
		return
	}
	made := box_new(l, 0, number, .Block, 0)
	if made == 0 {
		return
	}
	k := &l.boxes[made]
	k.parent, k.item, k.floats, k.line_wide = b.lines, kept, true, true
	item_add(l, b, {kind = .Float, style = number, box = made})
	spaced := l.spaced
	inner := Builder{box = made}
	item_add(l, &inner, {kind = .Text, node = id, style = number, text = text})
	l.boxes[inner.lines].solid = true
	l.spaced = spaced
}

// ::before and ::after. https://www.w3.org/TR/css-pseudo-4/#generated-content
@(private)
generated_add :: proc "contextless" (l: ^Layout, b: ^Builder, number: u32, id: Id) {
	s := &l.c.styles[number]
	item := css.counters_enter(l.c, &l.counters, s, css.GENERATED, id)
	defer css.counters_leave(l.c, &l.counters, css.GENERATED)
	text: [256]u8
	shown := string(text[:css.content_read(l.c, s, text[:], &l.counters, id)])
	display := s.word[.Display]
	out := s.word[.Position] == .Absolute || s.word[.Position] == .Fixed
	if display == .Inline && s.word[.Float] == .None && !out {
		edges := length(s.length[.Padding_Left], 0) + length(s.length[.Padding_Right], 0)
		edges += length(s.length[.Border_Left_Width], 0) + length(s.length[.Border_Right_Width], 0)
		if shown != "" || edges > 0 {
			item_add(l, b, {kind = .Open, style = number})
			if b.last == 0 {
				return
			}
			kept := b.above
			b.above = b.last
			text_add(l, b, id, shown, s, number) // so that a click on it is one on the element
			item_add(l, b, {kind = .Close, style = number, above = kept})
			b.above = kept
		}
		return
	}
	if within := l.boxes[b.box].kind; within == .Table || within == .Group || within == .Row {
		return
	}
	if display == .Table_Column || display == .Table_Column_Group { // it says how cells look, and shows nothing itself
		return
	}
	in_line := display == .Inline_Block || display == .Inline_Table || display == .Inline_Flex || display == .Inline_Grid || display == .Inline_Grid_Lanes || b.lines != 0 && (s.word[.Float] != .None || out)
	if !in_line {
		lines_close(l, b)
	} else if b.lines == 0 {
		lines_open(l, b)
	}
	made := box_new(l, 0 if in_line else b.box, number, .Block, 0)
	if made == 0 {
		return
	}
	l.boxes[made].floats, l.boxes[made].out, l.boxes[made].item, l.boxes[made].generated, l.boxes[made].number = s.word[.Float] != .None, out, b.above, true, item
	if in_line {
		l.boxes[made].parent, l.boxes[made].line_wide = b.lines, true
		item_add(l, b, {kind = .Out if out else .Float if s.word[.Float] != .None else .Atom, style = number, box = made})
	}
	letter, passed := letter_leave(l, made)
	if shown != "" {
		inner := Builder{box = made}
		text_add(l, &inner, id, shown, s, number)
		l.spaced = true
	}
	if !passed {
		l.letter = letter
	}
}

// Without one a <details> has a line of our own.
// https://html.spec.whatwg.org/multipage/interactive-elements.html#the-details-element
@(private)
has_summary :: proc "contextless" (d: ^html.Document, details: Id) -> bool {
	for at := d.nodes[details].first; at != 0; at = d.nodes[at].next {
		if d.nodes[at].tag == .Summary {
			return true
		}
	}
	return false
}
