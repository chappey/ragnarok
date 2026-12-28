package read

import "lib:encoding/xml"
import "lib:fmt"

// The text of an XHTML document. Whatever has no line here is only looked through for what is in it.

Element :: enum u8 {
	None,
	Block, // on lines of its own
	Paragraph,
	Heading,
	Bullets,
	Numbers,
	Item,
	Term,
	Definition,
	Quote,
	Code_Block,
	Table,
	Row,
	Cell,
	Head_Cell,
	Break,
	Rule,
	Strong,
	Emphasis,
	Code,
	Link,
	Hidden,
}

@(private = "file")
Element_Name :: struct {
	name:    string,
	element: Element,
}

@(private = "file", rodata)
g_elements := [?]Element_Name{
	{"p", .Paragraph}, {"br", .Break}, {"i", .Emphasis}, {"em", .Emphasis}, {"b", .Strong}, {"strong", .Strong},
	{"a", .Link}, {"span", .None}, {"div", .Block}, {"h1", .Heading}, {"h2", .Heading}, {"h3", .Heading},
	{"h4", .Heading}, {"h5", .Heading}, {"h6", .Heading}, {"ul", .Bullets}, {"ol", .Numbers}, {"li", .Item},
	{"dl", .Table}, {"dt", .Term}, {"dd", .Definition}, {"blockquote", .Quote}, {"pre", .Code_Block}, {"code", .Code},
	{"tt", .Code}, {"kbd", .Code}, {"samp", .Code}, {"cite", .Emphasis}, {"dfn", .Emphasis}, {"var", .Emphasis},
	{"hr", .Rule}, {"table", .Table}, {"tr", .Row}, {"td", .Cell}, {"th", .Head_Cell}, {"caption", .Block},
	{"body", .Block}, {"section", .Block}, {"article", .Block}, {"header", .Block}, {"footer", .Block}, {"aside", .Block},
	{"nav", .Block}, {"main", .Block}, {"figure", .Block}, {"figcaption", .Block}, {"address", .Block}, {"center", .Block},
	{"details", .Block}, {"summary", .Block}, {"head", .Hidden}, {"script", .Hidden}, {"style", .Hidden}, {"svg", .Hidden},
	{"template", .Hidden}, {"audio", .Hidden}, {"video", .Hidden}, {"img", .None}, {"sup", .None}, {"sub", .None},
	{"small", .None}, {"u", .None}, {"s", .None}, {"del", .None}, {"ins", .None}, {"thead", .None}, {"tbody", .None},
	{"picture", .None}, {"source", .None},
}

element_find :: proc "contextless" (name: string) -> (element: Element, known: bool) {
	for one in g_elements {
		if fmt.equal_fold(one.name, name) {
			return one.element, true
		}
	}
	return
}

FRAMES_MOST :: 32 // our choice: elements within each other that change how a block looks. Deeper ones do not

// What was so before an element, and is again behind it
@(private = "file")
Frame :: struct {
	element: Element,
	shape:   Block,
	keeps:   bool,
	number:  u32, // of the last item in this list
	in_row:  bool,
	cells:   int,
}

@(private = "file")
Reader :: struct {
	b:          ^Book,
	frames:     [FRAMES_MOST]Frame,
	depth:      int,
	too_deep:   int, // open elements that have no frame
	open:       [Element]int, // how many of the ones that are a Style
	in_row:     bool,
	cells:      int,
	cell_start: int, // in the text
}

xhtml_read :: proc "contextless" (b: ^Book, text: string) {
	r := Reader{b = b}
	s := xml.Scanner{text = text}
	b.next, b.keeps_spaces = {}, false
	hidden: string // the element whose text does not count
	hidden_at, hidden_depth := 0, 0
	never_hidden := false
	for !b.is_cut {
		t, ok := xml.token_next(&s)
		if !ok {
			if hidden == "" {
				break
			}
			hidden, never_hidden, s.at = "", true, hidden_at // it never ends, so better show too much
			continue
		}
		if hidden != "" {
			if t.kind != .Text && !t.is_empty && fmt.equal_fold(t.name, hidden) {
				hidden_depth += 1 if t.kind == .Open else -1
				hidden = hidden if hidden_depth > 0 else ""
			}
			continue
		}
		if t.kind == .Text {
			style: Style
			style += {.Strong} if r.open[.Strong] > 0 else {}
			style += {.Emphasis} if r.open[.Emphasis] > 0 else {}
			style += {.Code} if r.open[.Code] > 0 else {}
			style += {.Link} if r.open[.Link] > 0 else {}
			for at := 0; at < len(t.text); {
				letter_put(b, xml.char_next(t.text, &at, !t.is_raw), style)
			}
			continue
		}
		element, _ := element_find(t.name)
		if t.kind == .Close {
			element_close(&r, element)
		} else if element == .Hidden {
			if !t.is_empty && !never_hidden {
				hidden, hidden_at, hidden_depth = t.name, s.at, 1
			}
		} else {
			element_open(&r, element, t)
			if t.is_empty {
				element_close(&r, element)
			}
		}
	}
	block_end(b)
	b.next, b.keeps_spaces = {}, false
}

// Ends the block. In a table all of a row is one, so there it only ends the line.
@(private = "file")
boundary :: proc "contextless" (r: ^Reader, gap: u8 = 0) {
	if !r.in_row {
		block_end(r.b)
		gap_want(r.b, gap)
	} else if r.b.count > r.cell_start && r.b.breaks == 0 && r.b.cells == 0 {
		break_put(r.b)
	}
}

@(private = "file")
frame_push :: proc "contextless" (r: ^Reader, element: Element) {
	if r.depth == FRAMES_MOST {
		r.too_deep += 1
		return
	}
	r.frames[r.depth] = {element, r.b.next, r.b.keeps_spaces, 0, r.in_row, r.cells}
	r.depth += 1
}

// Goes back to what was before the last open element of that kind, if there is one.
@(private = "file")
frame_pop :: proc "contextless" (r: ^Reader, element: Element) {
	if r.too_deep > 0 {
		r.too_deep -= 1
		return
	}
	for at := r.depth - 1; at >= 0; at -= 1 {
		if f := &r.frames[at]; f.element == element {
			r.b.next, r.b.keeps_spaces, r.in_row, r.cells = f.shape, f.keeps, f.in_row, f.cells
			r.b.next.number = 0
			r.depth = at
			return
		}
	}
}

@(private = "file")
element_open :: proc "contextless" (r: ^Reader, element: Element, t: xml.Token) {
	b := r.b
	shape := &b.next
	switch element {
	case .None, .Hidden:
	case .Block:     boundary(r)
	case .Paragraph: boundary(r, 1 if shape.number == 0 else 0) // the first one of an item stands beside its number
	case .Heading:
		boundary(r, 1)
		frame_push(r, element)
		if !r.in_row {
			shape.kind, shape.level = .Heading, t.name[1] - '0'
		}
	case .Bullets, .Numbers:
		boundary(r, 1 if list_top(r) == nil else 0)
		frame_push(r, element)
		if element == .Numbers && r.too_deep == 0 {
			if start, ok := xml.attribute(t.attributes, "start"); ok {
				value, _ := fmt.read_u64(start)
				r.frames[r.depth - 1].number = u32(clamp(value, 1, 1 << 30) - 1)
			}
		}
	case .Item:
		boundary(r)
		number := BULLET
		if list := list_top(r); list != nil && list.element == .Numbers {
			list.number += 1
			number = list.number
		}
		frame_push(r, element)
		item_shape(shape, number)
	case .Term:
		boundary(r, 1)
		r.open[.Strong] += 1
	case .Definition:
		boundary(r)
		frame_push(r, element)
		shape.left = min(shape.left + 4, LEFT_MOST)
	case .Quote:
		boundary(r, 1)
		frame_push(r, element)
		quote_shape(shape)
	case .Code_Block:
		boundary(r, 1)
		frame_push(r, element)
		if !r.in_row {
			shape.kind = .Code
			b.keeps_spaces = true
		}
	case .Table: boundary(r, 1)
	case .Row:
		frame_push(r, element)
		block_end(b)
		shape.kind = .Row
		r.in_row, r.cells, r.cell_start = true, 0, b.count
	case .Cell, .Head_Cell:
		if r.in_row {
			if r.cells > 0 {
				cell_end(b)
			}
			r.cells += 1
			r.cell_start = b.count
		}
		r.open[.Strong] += 1 if element == .Head_Cell else 0
	case .Break: break_put(b)
	case .Rule:
		if !r.in_row {
			rule_put(b)
		}
	case .Strong, .Emphasis, .Code, .Link: r.open[element] += 1
	}
}

@(private = "file")
element_close :: proc "contextless" (r: ^Reader, element: Element) {
	#partial switch element {
	case .Block:                           boundary(r)
	case .Paragraph, .Table:               boundary(r, 1)
	case .Heading, .Quote, .Code_Block:
		boundary(r, 1)
		frame_pop(r, element)
	case .Bullets, .Numbers:
		boundary(r)
		frame_pop(r, element)
		if list_top(r) == nil {
			boundary(r, 1)
		}
	case .Item, .Definition:
		boundary(r)
		frame_pop(r, element)
	case .Row:
		block_end(r.b)
		frame_pop(r, element)
	case .Term, .Head_Cell:
		if element == .Term {
			boundary(r)
		}
		r.open[.Strong] = max(r.open[.Strong] - 1, 0)
	case .Strong, .Emphasis, .Code, .Link: r.open[element] = max(r.open[element] - 1, 0)
	}
}

@(private = "file")
list_top :: proc "contextless" (r: ^Reader) -> ^Frame {
	for at := r.depth - 1; at >= 0; at -= 1 {
		if f := &r.frames[at]; f.element == .Bullets || f.element == .Numbers {
			return f
		}
	}
	return nil
}

// -- What Markdown shares --

item_shape :: proc "contextless" (shape: ^Block, number: u32) {
	shape.left = min(shape.left + (3 if number == BULLET else 4 if number < 100 else 6), LEFT_MOST)
	shape.number = number
}

quote_shape :: proc "contextless" (shape: ^Block) {
	if shape.left < LEFT_MOST - 1 {
		shape.bars |= 1 << shape.left
		shape.left += 2
	}
}
