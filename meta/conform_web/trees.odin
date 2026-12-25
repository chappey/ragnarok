package conform_web

import "core:fmt"
import "core:slice"
import "core:strings"
import "lib:html"

/*
Tree construction: files with many small pages, and the tree that each has to become.
https://github.com/html5lib/html5lib-tests/blob/master/tree-construction/README.md
*/

Tree_Case :: struct {
	data, tree: string,
	host:   string, // what a part of a page is for: a name, and in front of it what is no HTML
	reason:     string, // why it is left out
}

g_tree: ^html.Document
g_parser: ^html.Parser

trees_test :: proc(name, behind: string) {
	if g_tree == nil {
		g_tree, g_parser = new(html.Document), new(html.Parser)
		g_tree.nodes, g_tree.attrs, g_tree.bytes = make([]html.Node, 1 << 14), make([]html.Attr, 1 << 14), make([]u8, 1 << 20)
	}
	data, ok := file_read(name)
	if !ok {
		end(name, {.Fail, "cannot be read"})
		return
	}
	reached := behind == ""
	text := string(data)
	number := 0
	for c in tree_case_next(&text) {
		number += 1
		id := fmt.tprintf("%s#%d", name, number)
		if !reached {
			reached = id == behind
			continue
		}
		begin(id)
		if c.reason != "" {
			end(id, {.Skip, c.reason})
			continue
		}
		top := html.ROOT
		if c.host == "" {
			html.parse(g_parser, g_tree, transmute([]u8)c.data)
		} else {
			html.parse(g_parser, g_tree, transmute([]u8)string("<!DOCTYPE html>"))
			space, _, called := strings.partition(c.host, " ")
			kind := html.Space.Svg if space == "svg" && called != "" else .Math if space == "math" && called != "" else .None
			around := html.element_new(g_tree, strings.to_lower(called if kind != .None else c.host, context.temp_allocator), kind)
			top = html.fragment_read(g_parser, g_tree, around, c.data)
		}
		b := strings.builder_make(context.temp_allocator)
		tree_write(&b, g_tree, top, 0)
		got := strings.to_string(b)
		end(id, {.Pass, ""} if got == c.tree else {.Fail, tree_difference(got, c.tree)})
	}
}

// The first line that differs, for a person
tree_difference :: proc(got, wanted: string) -> string {
	got, wanted := got, wanted
	for {
		a, more_a := strings.split_lines_iterator(&got)
		b, more_b := strings.split_lines_iterator(&wanted)
		if a != b || !more_a || !more_b {
			return fmt.tprintf("%q and not %q", a, b)
		}
	}
}

tree_case_next :: proc(text: ^string) -> (c: Tree_Case, ok: bool) {
	section := ""
	data, tree: [dynamic]string
	data.allocator, tree.allocator = context.temp_allocator, context.temp_allocator
	for {
		before := text^
		at := strings.index_byte(text^, '\n')
		line := text^ if at < 0 else text^[:at]
		text^ = "" if at < 0 else text^[at + 1:]
		if before == "" {
			break
		}
		if line == "#data" && section != "" && section != "#data" {
			text^ = before // the next case
			break
		}
		switch line {
		case "#description", "#data", "#errors", "#new-errors", "#document", "#script-on", "#script-off", "#document-fragment":
			if section != "#data" || line == "#errors" {
				section = line
				ok |= line == "#data"
				if line == "#script-on" {
					c.reason = "runs scripts"
				}
				continue
			}
		}
		switch section {
		case "#data":     append(&data, line)
		case "#document": append(&tree, line)
		case "#document-fragment": c.host = line
		}
	}
	for len(tree) > 0 && tree[len(tree) - 1] == "" {
		pop(&tree)
	}
	b := strings.builder_make(context.temp_allocator)
	for line in tree {
		strings.write_string(&b, line)
		strings.write_byte(&b, '\n')
	}
	c.data = strings.join(data[:], "\n", context.temp_allocator)
	c.tree = strings.to_string(b)
	return
}

tree_write :: proc(b: ^strings.Builder, d: ^html.Document, top: html.Id, depth: int) {
	line :: proc(b: ^strings.Builder, depth: int) {
		strings.write_string(b, "| ")
		for _ in 0 ..< depth {
			strings.write_string(b, "  ")
		}
	}
	for id := d.nodes[top].first; id != 0; id = d.nodes[id].next {
		n := &d.nodes[id]
		line(b, depth)
		#partial switch n.kind {
		case .Text:
			fmt.sbprintf(b, "\"%s\"\n", html.text_of(d, n.text))
			continue
		case .Comment:
			fmt.sbprintf(b, "<!-- %s -->\n", html.text_of(d, n.text))
			continue
		case .Instruction:
			target, data := html.pair_of(d, id)
			fmt.sbprintf(b, "<?%s %s?>\n", target, data)
			continue
		case .Doctype:
			fmt.sbprintf(b, "<!DOCTYPE %s", html.text_of(d, n.text))
			if public, system := html.pair_of(d, id); public != "" || system != "" {
				fmt.sbprintf(b, " \"%s\" \"%s\"", public, system)
			}
			strings.write_string(b, ">\n")
			continue
		}
		space := "" if n.space == .None else "svg " if n.space == .Svg else "math "
		fmt.sbprintf(b, "<%s%s>\n", space, html.capital_name(n.space, html.name_of(d, id)))
		attrs := make([]string, n.attr_count, context.temp_allocator)
		for a, i in d.attrs[n.attrs:][:n.attr_count] {
			name := html.text_of(d, a.name)
			if n.space != .None {
				name = foreign_name(html.capital_name(n.space, name))
			}
			attrs[i] = fmt.tprintf("%s=\"%s\"\n", name, html.text_of(d, a.value))
		}
		slice.sort(attrs)
		for a in attrs {
			line(b, depth + 1)
			strings.write_string(b, a)
		}
		if n.tag == .Template && n.space == .None {
			line(b, depth + 1)
			strings.write_string(b, "content\n")
			tree_write(b, d, n.content, depth + 2)
			continue
		}
		tree_write(b, d, id, depth + 1)
	}
}

// https://html.spec.whatwg.org/multipage/parsing.html#adjust-foreign-attributes
foreign_name :: proc(name: string) -> string {
	switch name {
	case "xlink:actuate", "xlink:arcrole", "xlink:href", "xlink:role", "xlink:show", "xlink:title", "xlink:type", "xml:lang", "xml:space", "xmlns:xlink":
		spaced, _ := strings.replace(name, ":", " ", 1, context.temp_allocator)
		return spaced
	case "xmlns":
		return "xmlns xmlns"
	}
	return name
}
