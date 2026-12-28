package browse

import "lib:fmt"
import "lib:ipc"
import "lib:strings"
import "lib:web/css"
import "lib:web/html"
import "lib:web/page"

/*
What pages cost: how long each part of the work took, how full the tables are, and what memory is left. `about:memory` shows
it for the page that was in front before.
*/

Work :: enum u8 {
	Reading, // from its bytes to a tree
	Sheets, // from their text to rules
	Styles, // of all elements
	Changes, // of those that a change can have an effect on, with their places if that is so
	Places, // of all boxes and texts
	Drawing, // of what is in sight
	Scripts, // one round of them
}

Cost :: struct {
	count:     u32,
	last_us:   u64,
	most_us:   u64,
}

g_costs: [Work]Cost // of the page in front

cost_note :: proc "contextless" (work: Work, from_us: u64) {
	c := &g_costs[work]
	c.last_us = ipc.now_us() - from_us
	c.most_us = max(c.most_us, c.last_us)
	c.count += 1
}

// The largest piece of memory that this program can still get. It tries, as no call says it.
@(private = "file")
memory_left :: proc "contextless" () -> (bytes: int) {
	for step := ipc.memory_most() / 2; step >= 64 << 10; step /= 2 {
		if memory_is_there(bytes + step) {
			bytes += step
		}
	}
	return
}

put_costs :: proc "contextless" (w: ^Text_Writer) {
	line: [160]u8
	put(w, fmt.bprintf(line[:], "<h1>Memory and time</h1><p>This window can still get %i KiB of its %i.", memory_left() >> 10, ipc.memory_most() >> 10))
	if g_script_wrongs > 0 {
		put(w, fmt.bprintf(line[:], "<p>%i errors in scripts:<ul>", g_script_wrongs))
		known := string(g_script_wrong[:g_script_wrong_count])
		for at := 0; at < len(known); {
			text, end := strings.line_at(known, at)
			put(w, "<li>")
			put_html(w, text)
			at = end
		}
		put(w, "</ul>")
	}
	put(w, "<p>The page that was here before:<p><table cellpadding=4><tr><th align=left>Work<th>Times<th>Last, ms<th>Longest, ms")
	names := [Work]string{.Reading = "Reading HTML", .Sheets = "Reading sheets", .Styles = "Styles", .Changes = "Changes", .Places = "Places", .Drawing = "Drawing", .Scripts = "Scripts"}
	for c, work in g_costs {
		put(w, fmt.bprintf(line[:], "<tr><td>%s<td align=right>%i<td align=right>%i.%i<td align=right>%i.%i", names[work], c.count,
			c.last_us / 1000, c.last_us / 100 % 10, c.most_us / 1000, c.most_us / 100 % 10))
	}
	put(w, "</table>")
	if m := g_script_memory; m.taken > 0 {
		put(w, fmt.bprintf(line[:], "<p>The last page with scripts had %i KiB for them, up to %i KiB in use, and %i KiB for their tables.", m.taken >> 10, m.used >> 10, m.tables >> 10))
	}
	put(w, "<p><table cellpadding=4><tr><th align=left>Table<th>Used<th>Of")
	p := g_page
	Table :: struct {
		name:     string,
		used, of: int,
	}
	d, c, l := &p.d, &p.c, &p.l
	full := 0
	for t in ([?]Table{
		{"Nodes", d.node_count, len(d.nodes)}, {"Attributes", d.attr_count, len(d.attrs)}, {"Bytes of text", d.used, len(d.bytes)},
		{"Bytes of sheets", c.used, len(c.bytes)}, {"Selectors", c.selector_count, len(c.selectors)}, {"Parts of selectors", c.part_count, len(c.parts)},
		{"Declarations", c.decl_count, len(c.decls)}, {"Keyframes", c.keyframes_count, len(c.keyframes)}, {"Layers", c.layer_count, len(c.layers)},
		{"Styles", c.made_count, len(c.styles)}, {"Rare properties", c.rare_count, len(c.rares)},
		{"Elements with variables", c.scope_count, len(c.scopes)}, {"Their variables", c.custom_count, len(c.customs)},
		{"Boxes", int(l.box_count), len(l.boxes)}, {"Words and pictures", l.item_count, len(l.items)}, {"Pieces to draw", int(l.out_count), len(l.outs)},
		{"Parts that move by themselves", l.frame_count, len(l.frames)}, {"Bytes of text that is shown", l.text_used, len(l.texts)},
	}) {
		put(w, fmt.bprintf(line[:], "<tr><td>%s<td align=right>%i<td align=right>%i", t.name, t.used, t.of))
		if t.used >= t.of {
			put(w, "<td><b>full</b>")
			full += 1
		}
	}
	put(w, "</table><p>")
	if g_page_short || d.cut || c.cut || l.cut {
		put(w, "<b>There was no room for all of this page.</b> What is missing: ")
		put(w, "the end of its file. " if g_page_short else "", "some of its text and elements. " if d.cut else "", "some of its looks. " if c.cut else "", "some of what it shows. " if l.cut else "")
		put(w, "" if full > 0 else "Something did not fit into what was left of a table. ")
	} else {
		put(w, "There was room for all of this page. ")
	}
	put(w, fmt.bprintf(line[:], "<p>One node takes %i bytes and one style %i. The tables of a page take %i KiB.", size_of(html.Node), size_of(css.Style), size_of(page.Page) >> 10))
}
