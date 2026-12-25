package tests

import "core:fmt"
import "core:testing"
import "lib:html"

/*
Changes to the tree of a page: random ones are made to a tree and to a plain model of it, which have to stay the same. The
tables are so small that they get full all the time, and what cannot be done must change nothing.
*/

Twin :: struct { // a node of the model
	ref:      html.Ref,
	name:     string, // or "" for a text
	text:     string,
	attrs:    [dynamic][2]string,
	above:    int, // -1: nowhere
	below:    [dynamic]int,
	is_gone:  bool,
}

Forest :: struct {
	d:    ^html.Document,
	all:  [dynamic]Twin,
}

twin_add :: proc(f: ^Forest, id: html.Id, name, text: string) -> int {
	append(&f.all, Twin{ref = html.ref_of(f.d, id), name = name, text = text, above = -1})
	return len(f.all) - 1
}

twin_within :: proc(f: ^Forest, one, top: int) -> bool {
	for at := one; at >= 0; at = f.all[at].above {
		if at == top {
			return true
		}
	}
	return false
}

twin_unlink :: proc(f: ^Forest, one: int) {
	if above := f.all[one].above; above >= 0 {
		for child, i in f.all[above].below {
			if child == one {
				ordered_remove(&f.all[above].below, i)
				break
			}
		}
	}
	f.all[one].above = -1
}

twin_free :: proc(f: ^Forest, one: int) {
	f.all[one].is_gone = true
	for child in f.all[one].below {
		twin_free(f, child)
	}
}

// The model of a copy, by the numbers that its nodes got
twin_copy :: proc(f: ^Forest, from: int, id: html.Id) -> int {
	old := f.all[from]
	made := twin_add(f, id, old.name, old.text)
	for a in old.attrs {
		append(&f.all[made].attrs, a)
	}
	at := f.d.nodes[html.inside(f.d, id)].first
	for child in old.below {
		if at == 0 {
			break // seen by twin_same
		}
		copied := twin_copy(f, child, at)
		f.all[copied].above = made
		append(&f.all[made].below, copied)
		at = f.d.nodes[at].next
	}
	return made
}

twin_same :: proc(f: ^Forest, one: int) -> bool {
	d, w := f.d, &f.all[one]
	id := html.find(d, w.ref)
	if w.is_gone {
		return id == 0
	}
	n := &d.nodes[id]
	if id == 0 || w.name != "" && html.name_of(d, id) != w.name || w.name == "" && html.text_of(d, n.text) != w.text || int(n.attr_count) != len(w.attrs) {
		return false
	}
	for a, i in d.attrs[n.attrs:][:n.attr_count] {
		if html.text_of(d, a.name) != w.attrs[i][0] || html.text_of(d, a.value) != w.attrs[i][1] {
			return false
		}
	}
	if up := html.around(d, id); up != (html.find(d, f.all[w.above].ref) if w.above >= 0 else 0) {
		return false
	}
	before := html.Id(0)
	at := d.nodes[html.inside(d, id)].first
	for child in w.below {
		if at == 0 || at != html.find(d, f.all[child].ref) || d.nodes[at].before != before {
			return false
		}
		before, at = at, d.nodes[at].next
	}
	return at == 0 && d.nodes[html.inside(d, id)].last == before
}

@(test)
html_changes_like_a_model :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	names := [?]string{"p", "b", "template", "x-card", "td", "another-name-that-is-long"}
	keys := [?]string{"id", "class", "data-x", "href"}
	dots := "...................."
	dice: Dice
	failed := 0
	for round in 0 ..< 60 {
		f := Forest{d = new(html.Document)}
		d := f.d
		d.nodes, d.attrs, d.bytes = make([]html.Node, 90), make([]html.Attr, 60), make([]u8, 1500)
		html.parse(new(html.Parser), d, transmute([]u8)string("<p>a"))
		memory := make([]u8, html.compact_bytes(d) + 1)
		for step in 0 ..< 1200 {
			alive: [dynamic]int
			for w, i in f.all {
				if !w.is_gone {
					append(&alive, i)
				}
			}
			one := alive[roll(&dice, len(alive))] if len(alive) > 0 else -1
			id := html.find(d, f.all[one].ref) if one >= 0 else 0
			text := fmt.aprintf("%d:%s", step, dots[:roll(&dice, 20)])
			what := roll(&dice, 12) if one >= 0 else 0
			switch what {
			case 0, 1:
				if name := names[roll(&dice, len(names))]; what == 0 {
					if made := html.element_new(d, name); made != 0 {
						twin_add(&f, made, name, "")
					} else {
						failed += 1
					}
				} else if made := html.text_new(d, text, .Text if step % 2 == 0 else .Comment); made != 0 {
					twin_add(&f, made, "", text)
				} else {
					failed += 1
				}
			case 2, 3, 4:
				into := alive[roll(&dice, len(alive))]
				up := html.find(d, f.all[into].ref)
				within := twin_within(&f, into, one)
				testing.expect(t, html.is_within(d, up, id) == within)
				if within || f.all[into].name == "" {
					continue
				}
				twin_unlink(&f, one)
				below := &f.all[into].below
				place := roll(&dice, len(below) + 1)
				next := html.find(d, f.all[below[place]].ref) if place < len(below) else 0
				html.link(d, id, html.inside(d, up), next)
				inject_at(below, place, one)
				f.all[one].above = into
			case 5:
				html.unlink(d, id)
				twin_unlink(&f, one)
			case 6:
				twin_unlink(&f, one)
				twin_free(&f, one)
				html.tree_free(d, id)
			case 7, 8:
				key := keys[roll(&dice, len(keys))]
				if f.all[one].name == "" {
					if html.text_set(d, id, text) {
						f.all[one].text = text
					}
				} else if html.attr_set(d, id, key, text) {
					found := false
					for &a in f.all[one].attrs {
						if a[0] == key {
							a[1], found = text, true
						}
					}
					if !found {
						append(&f.all[one].attrs, [2]string{key, text})
					}
				} else {
					failed += 1
				}
			case 9:
				key := keys[roll(&dice, len(keys))]
				if f.all[one].name != "" && html.attr_remove(d, id, key) {
					for a, i in f.all[one].attrs {
						if a[0] == key {
							ordered_remove(&f.all[one].attrs, i)
							break
						}
					}
				}
			case 10:
				if made := html.clone(d, id, true); made != 0 {
					twin_copy(&f, one, made)
				} else {
					failed += 1
				}
			case 11:
				if step % 2 == 0 {
					html.places_reuse(d)
				} else {
					html.compact(d, memory[step % 2:])
				}
			}
			for _, i in f.all {
				if !twin_same(&f, i) {
					testing.expectf(t, false, "round %d, step %d: %d differs after %d", round, step, i, what)
					return
				}
			}
			if len(f.all) > 400 { // most are gone by then
				break
			}
		}
	}
	testing.expect(t, failed > 100)
	free_all(context.temp_allocator)
}

// A number that comes back too often would let an old name find a new node.
@(test)
html_uses_no_number_twice :: proc(t: ^testing.T) {
	d := html_read("<p>")
	first := html.Ref{}
	for i in 0 ..< 70_000 {
		id := html.element_new(d, "b")
		if i == 0 {
			first = html.ref_of(d, id)
		} else {
			testing.expect(t, html.find(d, first) == 0)
		}
		html.tree_free(d, id)
		html.places_reuse(d)
	}
}

// https://html.spec.whatwg.org/multipage/parsing.html#serialising-html-fragments
@(test)
html_reads_and_writes_a_part :: proc(t: ^testing.T) {
	parser := new(html.Parser, context.temp_allocator)
	for c in ([][3]string{
		{"div", "<p>a<p>b", "<p>a</p><p>b</p>"},
		{"tr", "<td>1<td>2</tr>", "<td>1</td><td>2</td>"},
		{"div", "<tr><td>1", "1"},
		{"title", "<b>&amp;</title>", "&lt;b&gt;&amp;&lt;/title&gt;"},
		{"style", "a>b{}</style>", "a>b{}</style>"},
		{"div", "<br>&nbsp;<a href='?a&b=\"1\"'>x<!--c--><img></a>", "<br>&nbsp;<a href=\"?a&amp;b=&quot;1&quot;\">x<!--c--><img></a>"},
		{"template", "<td><template><i>x</template>y", "<td><template><i>x</i></template>y</td>"},
		{"div", "<svg VIEWBOX='0 0 1 1'><foreignobject><br></foreignobject><path/></svg>", `<svg viewBox="0 0 1 1"><foreignObject><br></foreignObject><path></path></svg>`},
	}) {
		d := html_read("<p>page")
		buffer: [256]u8
		around := html.element_new(d, c[0])
		body := d.body
		part := html.fragment_read(parser, d, around, c[1])
		testing.expect(t, d.body == body && d.nodes[part].parent == 0)
		text := string(buffer[:html.serialize(d, part, buffer[:])])
		testing.expectf(t, text == c[2] || c[0] == "style", "%q in %s: %s", c[1], c[0], text)
		if html.inside(d, around) == around { // and again as what is in the element
			for d.nodes[part].first != 0 {
				html.link(d, d.nodes[part].first, around, 0)
			}
			text = string(buffer[:html.serialize(d, around, buffer[:], itself = true)])
			testing.expectf(t, text == fmt.tprintf("<%s>%s</%s>", c[0], c[2], c[0]), "%s", text)
		}
	}
	PART :: `<td>1<b>x<i>y</b></i><table><tr>z</table><svg><desc><p></svg><template><form><p></template><select><option>o</select></td><!--c--><?a b?>`
	dice: Dice
	names := [?]string{"div", "td", "table", "template", "select", "title", "html", "form"}
	for _ in 0 ..< 3000 {
		text := make([]u8, len(PART), context.temp_allocator)
		copy(text, PART)
		damage(&dice, text)
		d := html_read("<p>page")
		d.nodes = d.nodes[:roll(&dice, 60) + 12]
		around := html.element_new(d, names[roll(&dice, len(names))])
		if part := html.fragment_read(parser, d, around, string(text)); part != 0 {
			into := make([]u8, 1 << 20, context.temp_allocator)
			whole := html.serialize(d, part, into)
			testing.expect(t, whole <= len(into) && html.serialize(d, part, into[:whole]) == whole)
			testing.expect(t, whole == 0 || html.serialize(d, part, into[:whole - 1]) > whole - 1)
			html.tree_free(d, part)
		}
		used := 0
		for id := html.Id(1); int(id) < d.node_count; id += 1 { // nothing is left over
			used += int(d.nodes[id].kind != .Free)
		}
		testing.expect(t, used == 7 + int(html.inside(d, around) != around))
		free_all(context.temp_allocator)
		parser = new(html.Parser, context.temp_allocator)
	}
}

// A page whose scripts do nothing gets the same tree whether the parser stops at them or not.
// https://html.spec.whatwg.org/multipage/parsing.html#parsing-main-incdata
@(test)
html_stops_at_scripts :: proc(t: ^testing.T) {
	PAGE :: `<!DOCTYPE html><head><script>1</script><title>t</title></head><body><p>a<b><script src=x></script>c</p><table><tr><script>2</script><td>d</table>` +
		`<select><script>3</script><option>e</select><svg><script>4</script></svg><template><script>5</script></template></b>f<script>6`
	dice: Dice
	parser := new(html.Parser)
	defer free(parser)
	for round in 0 ..< 2000 {
		text := make([]u8, len(PAGE), context.temp_allocator)
		copy(text, PAGE)
		if round > 0 {
			damage(&dice, text)
		}
		whole, parts := html_read(string(text)), html_read("")
		stops := 0
		html.parse(parser, parts, text, .Unknown, scripts = true)
		for {
			id := html.parse_on(parser)
			if id == 0 {
				break
			}
			testing.expect(t, parts.nodes[id].tag == .Script)
			stops += 1
		}
		testing.expect(t, stops == 5 || round > 0) // not in SVG, and not the last, which has no end
		a, b := html_tree(whole, html.ROOT), html_tree(parts, html.ROOT)
		if a != b {
			testing.expectf(t, false, "%s\n%s\n%s", string(text), a, b)
			return
		}
		free_all(context.temp_allocator)
	}
}

// A <template> can have children of its own besides its content. https://html.spec.whatwg.org/multipage/scripting.html#the-template-element
@(test)
html_frees_all_of_a_template :: proc(t: ^testing.T) {
	d := html_read("<template><i>x</i></template>")
	one := html.Id(0)
	for id := html.ROOT; id != 0; id = html.following(d, id) {
		one = id if d.nodes[id].tag == .Template else one
	}
	html.link(d, html.element_new(d, "b"), one, 0)
	before := 0
	count :: proc(d: ^html.Document) -> (count: int) {
		for id := html.Id(1); int(id) < d.node_count; id += 1 {
			count += int(d.nodes[id].kind != .Free)
		}
		return
	}
	before = count(d)
	made := html.clone(d, one, true)
	testing.expect(t, d.nodes[made].first != 0 && d.nodes[d.nodes[made].first].tag == .B && d.nodes[html.inside(d, made)].first != 0)
	testing.expect(t, count(d) == before + 5)
	html.tree_free(d, made)
	testing.expect(t, count(d) == before)
	html.tree_free(d, one)
	testing.expect(t, count(d) == before - 5)
}