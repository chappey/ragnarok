package browse

import "lib:css"
import "lib:fmt"
import "lib:html"
import "lib:ipc"
import "lib:page"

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
	for step := MEMORY_BYTES / 2; step >= 64 << 10; step /= 2 {
		if memory_is_there(bytes + step) {
			bytes += step
		}
	}
	return
}

put_costs :: proc "contextless" (w: ^Text_Writer) {
	line: [160]u8
	put(w, fmt.bprintf(line[:], "<h1>Memory and time</h1><p>This window can still get %i KiB of its %i.", memory_left() >> 10, MEMORY_BYTES >> 10))
	put(w, "<p>The page that was here before:<p><table cellpadding=4><tr><th align=left>Work<th>Times<th>Last, ms<th>Longest, ms")
	names := [Work]string{.Reading = "Reading HTML", .Sheets = "Reading sheets", .Styles = "Styles", .Changes = "Changes", .Places = "Places", .Drawing = "Drawing", .Scripts = "Scripts"}
	for c, work in g_costs {
		put(w, fmt.bprintf(line[:], "<tr><td>%s<td align=right>%i<td align=right>%i.%i<td align=right>%i.%i", names[work], c.count,
			c.last_us / 1000, c.last_us / 100 % 10, c.most_us / 1000, c.most_us / 100 % 10))
	}
	put(w, "</table>")
	if m := g_script_memory; m.taken > 0 {
		put(w, fmt.bprintf(line[:], "<p>The last page with scripts had %i KiB for them, up to %i KiB in use, and %i KiB for their tables.", m.taken >> 10, m.used >> 10, m.tables >> 10))
		if g_script_wrong_count > 0 {
			put(w, "<p>The last thing that went wrong in one: ")
			put_html(w, string(g_script_wrong[:g_script_wrong_count]))
		}
	}
	put(w, "<p><table cellpadding=4><tr><th align=left>Table<th>Used<th>Of")
	p := g_page
	Table :: struct {
		name:     string,
		used, of: int,
	}
	for t in ([?]Table{
		{"Nodes", p.d.node_count, page.NODES_MOST}, {"Attributes", p.d.attr_count, page.ATTRS_MOST}, {"Bytes of text", p.d.used, page.TEXT_BYTES},
		{"Bytes of sheets", p.c.used, page.SHEET_BYTES}, {"Declarations", p.c.decl_count, page.DECLS_MOST}, {"Styles", p.c.made_count, page.STYLES_MOST},
		{"Boxes", int(p.l.box_count), page.BOXES_MOST}, {"Pieces to draw", int(p.l.out_count), page.OUTS_MOST},
	}) {
		put(w, fmt.bprintf(line[:], "<tr><td>%s<td align=right>%i<td align=right>%i", t.name, t.used, t.of))
	}
	put(w, fmt.bprintf(line[:], "</table><p>One node takes %i bytes and one style %i. The tables of a page take %i KiB.", size_of(html.Node), size_of(css.Style), size_of(page.Page) >> 10))
}
