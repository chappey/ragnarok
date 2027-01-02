#+vet !unused-procedures
package css

import "lib:math"
import "lib:web/html"

/*
Colors and the calculations in them as a declaration gives them back, in the one form that all browsers have.

https://www.w3.org/TR/css-color-4/#serializing-color-values https://www.w3.org/TR/css-color-5/#serial-relative-color
https://www.w3.org/TR/css-values-4/#serialize-a-calculation-tree
*/

@(private = "file")
NODES_MOST :: 64 // our choice: parts of one calculation. A larger one stays as it was written

@(private = "file")
Node_Kind :: enum u8 {
	Number, // with a unit, or none
	Word, // what only has a value later
	Sum,
	Product,
	Negate,
	Invert,
	Function,
}

@(private = "file")
Node :: struct {
	kind:              Node_Kind,
	value:             f64,
	text:              string, // a unit, a word or the name of a function
	first, last, next: int, // in Tree.nodes, where 0 is none
}

@(private = "file")
Tree :: struct {
	nodes: [NODES_MOST]Node,
	count: int,
}

// -- Calculations: https://www.w3.org/TR/css-values-4/#calc-simplification --

@(private = "file")
node_add :: proc "contextless" (t: ^Tree, node: Node) -> int {
	if t.count + 1 >= NODES_MOST {
		return 0
	}
	t.count += 1
	t.nodes[t.count] = node
	return t.count
}

@(private = "file")
child_add :: proc "contextless" (t: ^Tree, parent, child: int) {
	p := &t.nodes[parent]
	if p.last == 0 {
		p.first = child
	} else {
		t.nodes[p.last].next = child
	}
	p.last = child
	t.nodes[child].next = 0
}

// Puts a part into a sum or a product, as one with those that it can be worked out with
@(private = "file")
part_add :: proc "contextless" (t: ^Tree, parent, child: int) {
	kind, one := t.nodes[parent].kind, t.nodes[child]
	if one.kind == kind {
		for i := one.first; i != 0; {
			next := t.nodes[i].next
			part_add(t, parent, i)
			i = next
		}
		return
	}
	if one.kind == .Number && (kind == .Sum || one.text == "") {
		for i := t.nodes[parent].first; i != 0; i = t.nodes[i].next {
			if other := &t.nodes[i]; other.kind == .Number && html.same(other.text, one.text) {
				other.value = other.value + one.value if kind == .Sum else other.value * one.value
				return
			}
		}
	}
	child_add(t, parent, child)
}

// Of a sum, or of a product
@(private = "file")
turned_over :: proc "contextless" (t: ^Tree, at: int, kind: Node_Kind) -> int {
	n := &t.nodes[at]
	switch {
	case n.kind == kind: return n.first
	case n.kind == .Number && kind == .Negate:
		n.value = -n.value
		return at
	case n.kind == .Number && n.text == "":
		n.value = 1 / n.value
		return at
	}
	return node_add(t, {kind = kind, first = at, last = at})
}

// Numbers, then percentages, then what has a unit, by its name, and then all else as it came
// https://www.w3.org/TR/css-values-4/#sort-a-calculations-children
@(private = "file")
is_before :: proc "contextless" (a, b: ^Node) -> bool {
	rank :: proc "contextless" (n: ^Node) -> int {
		return 3 if n.kind != .Number else 0 if n.text == "" else 1 if n.text == "%" else 2
	}
	if rank(a) != rank(b) || rank(a) != 2 {
		return rank(a) < rank(b)
	}
	for i in 0 ..< min(len(a.text), len(b.text)) {
		if x, y := html.lower(a.text[i]), html.lower(b.text[i]); x != y {
			return x < y
		}
	}
	return len(a.text) < len(b.text)
}

@(private = "file")
parts_done :: proc "contextless" (t: ^Tree, at: int) -> int {
	order: [NODES_MOST]int
	count := 0
	for i := t.nodes[at].first; i != 0; i = t.nodes[i].next {
		k := count
		for ; k > 0 && is_before(&t.nodes[i], &t.nodes[order[k - 1]]); k -= 1 {
			order[k] = order[k - 1]
		}
		order[k] = i
		count += 1
	}
	if count == 1 {
		return order[0]
	}
	if by, other := &t.nodes[order[0]], &t.nodes[order[1]]; t.nodes[at].kind == .Product && count == 2 && by.kind == .Number && by.text == "" {
		if other.kind == .Number {
			other.value *= by.value
			return order[1]
		}
		is_plain := other.kind == .Sum
		for i := other.first; i != 0; i = t.nodes[i].next {
			is_plain &&= t.nodes[i].kind == .Number
		}
		if is_plain {
			for i := other.first; i != 0; i = t.nodes[i].next {
				t.nodes[i].value *= by.value
			}
			return order[1]
		}
	}
	t.nodes[at].first, t.nodes[at].last = 0, 0
	for i in order[:count] {
		child_add(t, at, i)
	}
	return at
}

// A sum of products, up to and with what ends it. 0 if it is none, or has too many parts.
@(private = "file")
sum_take :: proc "contextless" (r: ^Reader, t: ^Tree, depth: int) -> (at: int, end: Token) {
	sum := node_add(t, {kind = .Sum})
	is_less := false
	for sum != 0 {
		product := node_add(t, {kind = .Product})
		is_under := false
		for product != 0 {
			one := term_take(r, t, depth)
			if one != 0 && is_under {
				one = turned_over(t, one, .Invert)
			}
			if one == 0 {
				return
			}
			part_add(t, product, one)
			end = next_solid(r)
			if end.kind != .Delim || end.char != '*' && end.char != '/' {
				break
			}
			is_under = end.char == '/'
		}
		if product == 0 {
			return
		}
		product = parts_done(t, product)
		if is_less {
			product = turned_over(t, product, .Negate)
		}
		if product == 0 {
			return
		}
		part_add(t, sum, product)
		if end.kind != .Delim || end.char != '+' && end.char != '-' {
			return parts_done(t, sum), end
		}
		is_less = end.char == '-'
	}
	return
}

@(private = "file")
term_take :: proc "contextless" (r: ^Reader, t: ^Tree, depth: int) -> int {
	token := next_solid(r)
	#partial switch token.kind {
	case .Number:    return node_add(t, {kind = .Number, value = f64(token.number)})
	case .Percent:   return node_add(t, {kind = .Number, value = f64(token.number), text = "%"})
	case .Dimension: return node_add(t, {kind = .Number, value = f64(token.number), text = text_of(r.c, token.text)})
	case .Ident:
		word := text_of(r.c, token.text)
		value: f64
		switch {
		case html.same(word, "e"):         value = math.E
		case html.same(word, "pi"):        value = math.PI
		case html.same(word, "infinity"):  value = math.INF
		case html.same(word, "-infinity"): value = -math.INF
		case html.same(word, "nan"):       value = math.NAN
		case: return node_add(t, {kind = .Word, text = word})
		}
		return node_add(t, {kind = .Number, value = value})
	case .Open:
		if token.char == '(' {
			return function_take(r, t, "calc", depth + 1)
		}
	case .Function:
		name := text_of(r.c, token.text)
		if function := math_find(name); function == .None || function == .Anchor || function == .Anchor_Size {
			block_skip(r)
			return node_add(t, {kind = .Word, text = string(r.c.bytes[token.at:r.at])})
		}
		return function_take(r, t, name, depth + 1)
	}
	return 0
}

// Behind the ( of a function for which `math_is`, up to and with its )
@(private = "file")
function_take :: proc "contextless" (r: ^Reader, t: ^Tree, name: string, depth: int) -> int {
	if depth > MATH_DEPTH {
		return 0
	}
	if html.same(name, "calc") {
		at, end := sum_take(r, t, depth)
		return at if end.kind == .Close || end.kind == .End else 0
	}
	inside := r^
	all := node_add(t, {kind = .Function, text = name})
	is_known := true
	for all != 0 {
		one, end := sum_take(r, t, depth)
		if one == 0 {
			return 0
		}
		is_known &&= t.nodes[one].kind == .Number && t.nodes[one].text == ""
		child_add(t, all, one)
		if end.kind == .Comma {
			continue
		}
		if end.kind != .Close && end.kind != .End {
			return 0
		}
		break
	}
	if all != 0 && is_known {
		sizes := Sizes{font = 16, root = 16, line = 18} // not asked for, as nothing in it has a unit
		if sum := function_read(&inside, &sizes, name, depth); sum.ok && (sum.type == .Number || sum.type == .Angle) {
			t.nodes[all] = {kind = .Number, value = f64(sum.px), text = "deg" if sum.type == .Angle else ""}
		}
	}
	return all
}

@(private = "file")
write_lower :: proc "contextless" (w: ^Writer, text: string) {
	from := w.count
	write(w, text)
	for &c in w.into[from:w.count] {
		c = html.lower(c)
	}
}

@(private = "file")
write_node :: proc "contextless" (w: ^Writer, t: ^Tree, at: int, is_inner: bool) {
	n := t.nodes[at]
	switch n.kind {
	case .Number:
		if !math.is_nan(n.value) && !math.is_inf(n.value) {
			write_number(w, n.value)
			write_lower(w, n.text)
			return
		}
		has_brackets := is_inner && n.text != ""
		write(w, "(" if has_brackets else "")
		write(w, "NaN" if math.is_nan(n.value) else "infinity" if n.value > 0 else "-infinity")
		if n.text != "" {
			write(w, " * 1")
			write_lower(w, n.text)
		}
		write(w, ")" if has_brackets else "")
	case .Word: write_lower(w, n.text)
	case .Negate, .Invert:
		write(w, "(-1 * " if n.kind == .Negate else "(1 / ")
		write_node(w, t, n.first, true)
		write(w, ")")
	case .Function:
		write_lower(w, n.text)
		write(w, "(")
		for i := n.first; i != 0; i = t.nodes[i].next {
			write(w, ", " if i != n.first else "")
			write_node(w, t, i, false)
		}
		write(w, ")")
	case .Sum, .Product:
		write(w, "(" if is_inner else "")
		turned := Node_Kind.Negate if n.kind == .Sum else .Invert
		for i := n.first; i != 0; i = t.nodes[i].next {
			part := &t.nodes[i]
			switch {
			case i == n.first: write_node(w, t, i, true)
			case part.kind == turned:
				write(w, " - " if n.kind == .Sum else " / ")
				write_node(w, t, part.first, true)
			case n.kind == .Sum && part.kind == .Number && part.value < 0:
				write(w, " - ")
				part.value = -part.value
				write_node(w, t, i, true)
			case:
				write(w, " + " if n.kind == .Sum else " * ")
				write_node(w, t, i, true)
			}
		}
		write(w, ")" if is_inner else "")
	}
}

// Behind the ( of a function for which `math_is`: writes it as simple as it gets, and passes over it
@(private = "file")
write_simplified :: proc "contextless" (w: ^Writer, r: ^Reader, name: string) -> bool {
	t: Tree
	at := function_take(r, &t, name, 0)
	if at == 0 {
		return false
	}
	is_function := t.nodes[at].kind == .Function
	write(w, "" if is_function else "calc(")
	write_node(w, &t, at, false)
	write(w, "" if is_function else ")")
	return !w.full
}

// -- Colors --

// Without the names that only older pages have. "" if it is none that has numbers
@(private = "file")
tint_name :: proc "contextless" (name: string) -> string {
	switch {
	case html.same(name, "rgba"): return "rgb"
	case html.same(name, "hsla"): return "hsl"
	}
	for known in ([?]string{"rgb", "hsl", "hwb", "lab", "lch", "oklab", "oklch", "color", "alpha"}) {
		if html.same(known, name) {
			return known
		}
	}
	return ""
}

// Behind the ( of a function: writes the color that it is, and passes over it. If it is none, nothing is done.
@(private)
out_tint :: proc "contextless" (b: ^Block, e: ^Entry, r: ^Reader, name: string) -> (ok: bool) {
	before, from := r^, b.out_count
	defer if !ok {
		r^, b.out_count = before, from
	}
	if html.same(name, "color-mix") {
		return out_mixed(b, e, r)
	}
	known := tint_name(name)
	if known == "" {
		return
	}
	ahead := r^
	if t := next_solid(&ahead); t.kind == .Ident && html.same(text_of(r.c, t.text), "from") {
		r^ = ahead
		return out_relative(b, e, r, known)
	}
	ahead = r^
	tint := tint_function(r, known, nil) or_return
	if !tint.modern {
		if tint.space == .Hwb && !b.is_read { // what is made of it later needs its exact parts
			return false
		}
		out_color(b, color_of(tint))
		return true
	}
	texts: [VALUE_BYTES]u8
	w := Writer{into = texts[:]}
	sums: [4]string // those that are calculations stay so
	if tint.space != .Hsl && tint.space != .Hwb && known != "rgb" {
		if known == "color" {
			next_solid(&ahead)
		}
		for i := 0; i < len(sums); {
			t := next_solid(&ahead)
			#partial switch t.kind {
			case .Close, .End:
				i = len(sums)
				continue
			case .Delim: continue
			case .Function:
				start := w.count
				write_simplified(&w, &ahead, text_of(r.c, t.text)) or_return
				sums[i] = string(texts[start:w.count])
			}
			i += 1
		}
	}
	whole: [VALUE_BYTES + 128]u8
	all := Writer{into = whole[:]}
	write_tint(&all, tint, sums)
	out(b, written(&all))
	return !all.full
}

// Behind the word `from`
@(private = "file")
out_relative :: proc "contextless" (b: ^Block, e: ^Entry, r: ^Reader, name: string) -> bool {
	out(b, name)
	out(b, "(from ")
	t := next_solid(r)
	if t.kind == .Function {
		block_skip(r)
	}
	out_tokens(b, e, int(t.at), r.at, 1)
	names_space := name == "color"
	for {
		t = next_solid(r)
		if t.kind == .Close || t.kind == .End {
			out(b, ")")
			return true
		}
		out(b, " ")
		#partial switch t.kind {
		case .Function:
			texts: [VALUE_BYTES]u8
			w := Writer{into = texts[:]}
			function := text_of(r.c, t.text)
			if !math_is(function) || !write_simplified(&w, r, function) {
				return false
			}
			out(b, written(&w))
		case .Ident:
			if names_space {
				space := space_find(text_of(r.c, t.text)) or_return
				out(b, space_names[space])
			} else {
				out_lower(b, text_of(r.c, t.text))
			}
			names_space = false
		case: out_tokens(b, e, int(t.at), r.at, 1)
		}
	}
}

// Behind the ( of color-mix(). https://www.w3.org/TR/css-color-5/#serial-color-mix
@(private = "file")
out_mixed :: proc "contextless" (b: ^Block, e: ^Entry, r: ^Reader) -> bool {
	colors, sums: [MIX_MOST]Span
	parts: [MIX_MOST]f32
	out(b, "color-mix(")
	t := next_solid(r)
	if t.kind == .Ident && html.same(text_of(r.c, t.text), "in") {
		how := blend_read(r) or_return
		if next_solid(r).kind != .Comma {
			return false
		}
		if how.space != .Oklab { // which it is without one
			out(b, "in ")
			out(b, space_names[how.space])
			out(b, hue_texts[how.hue])
			out(b, ", ")
		}
		t = next_solid(r)
	}
	count, unsaid := 0, 0
	said := f32(0)
	has_sums := false
	for {
		if count == MIX_MOST {
			return false
		}
		parts[count] = -1
		for ; t.kind != .Comma && t.kind != .Close && t.kind != .End; t = next_solid(r) {
			if t.kind == .Percent {
				parts[count] = t.number
				continue
			}
			is_sum := t.kind == .Function && math_is(text_of(r.c, t.text))
			if t.kind == .Function {
				block_skip(r)
			}
			text := &sums[count] if is_sum else &colors[count]
			if text.count > 0 {
				return false
			}
			text^ = span(int(t.at), r.at)
			has_sums |= is_sum
		}
		if colors[count].count == 0 {
			return false
		}
		if parts[count] < 0 {
			unsaid += 1
		} else {
			said += parts[count]
		}
		count += 1
		if t.kind != .Comma {
			break
		}
		t = next_solid(r)
	}
	is_even := !has_sums // all have the same share and no less than the whole, which needs no words
	if !has_sums {
		for &part in parts[:count] {
			if part < 0 {
				part = max(100 - said, 0) / f32(unsaid)
			}
			is_even &&= abs(part - parts[0]) < 1e-4 && part * f32(count) > 99.999
		}
	}
	for i in 0 ..< count {
		out(b, ", " if i > 0 else "")
		out_tokens(b, e, int(colors[i].at), int(colors[i].at + colors[i].count), 1)
		if sums[i].count > 0 {
			texts: [VALUE_BYTES]u8
			w := Writer{into = texts[:]}
			inner := Reader{r.c, int(sums[i].at), int(sums[i].at + sums[i].count)}
			function := next_solid(&inner)
			write_simplified(&w, &inner, text_of(r.c, function.text)) or_return
			out(b, " ")
			out(b, written(&w))
		} else if parts[i] >= 0 && !is_even {
			out(b, " ")
			out_number(b, parts[i])
			out(b, "%")
		}
	}
	out(b, ")")
	return true
}
