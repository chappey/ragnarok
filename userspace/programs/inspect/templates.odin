package inspect

import "base:intrinsics"
import "lib:fmt"
import "lib:ipc"
import "lib:time"

/*
What the parts of the file are: a tree of nodes that is made piece by piece, by the files of each format. A node knows
where it is and how to get its children, which are only looked for once somebody wants to see them. Pure, as bytes.odin
is. Every number in the file may be a lie: node_add keeps each node within the file, and depth, children, nodes, and work
all have an end.
*/

NODES_MOST    :: 1 << 16 // our choice: 8 MiB
NODES_LEAST   :: 1024 // our choice: that there is memory for from the start
CHILDREN_MOST :: 8192 // our choice: of one node
DEPTH_MOST    :: 24 // our choice
WORK_MOST     :: 1 << 24 // our choice: steps for one file
ACTIVE_MOST   :: 64 // our choice: nodes whose children are looked for at a time
KEPT_MOST     :: 64 // our choice: open nodes that are found again after an edit
SCAN_BYTES    :: 64 << 10 // the most that one step looks at
COLORS        :: 6

ROOT :: u32(1) // 0: no node

Format :: enum u8 {
	None,
	Pe,
	Png,
	Jpeg,
	Ebml,
	Zip,
	Wasm,
	Pdf,
}

// How the children of a node are found
Kind :: enum u8 {
	None,
	Root, // by the format
	// These have a table of fields
	Pe_Dos,
	Pe_Coff,
	Pe_Section,
	Pe_Directory,
	Png_Header,
	Png_Physical,
	Png_Time,
	Png_Chroma,
	Png_Animation,
	Png_Frame,
	Jpeg_Component,
	Jpeg_Selector,
	Zip_End,
	Zip_End_64,
	Zip_Locator,
	// And these a procedure
	Pe_Optional,
	Pe_Directories,
	Pe_Sections,
	Png_Chunk,
	Png_Text,
	Jpeg_Segment,
	Jpeg_Quantization,
	Jpeg_Huffman,
	Ebml_Master,
	Zip_File,
	Zip_Local,
	Zip_Central,
	Zip_Entry,
	Wasm_Section,
	Wasm_Item,
	Pdf_Entries,
	Pdf_Dictionary,
}

State :: enum u8 {
	Leaf, // it never has children
	Unread,
	Reading,
	Done,
}

// How the value of a node is written
Look :: enum u8 {
	Nothing,
	Uint_Le,
	Uint_Be,
	Int_Be,
	Hex_Le,
	Hex_Be,
	Float_Be,
	Leb, // https://webassembly.github.io/spec/core/binary/values.html#binary-int
	Characters,
	Bytes,
	Size, // of the node
	Version, // two numbers, the first in front of the point
	Unix_Le,
	Dos_Time,
	Ebml_Date,
	Ebml_Block,
	Range, // an address and a size, both 32 bits
	Rights, // of a section of a program
	Halves, // of a byte
	Chunk, // of a PNG file
	Item, // of a section of a module
	Pdf_Entry,
}

Problem :: enum u8 {
	None,
	Cut_Off,
	Damaged,
	Too_Many,
}

Check :: enum u8 {
	None,
	Waiting,
	Good,
	Wrong,
	Skipped, // it would take too long
}

Field :: struct {
	name:  string,
	size:  int,
	look:  Look,
	names: Names,
}

Node :: struct {
	at, size:    int,
	next_at:     int, // for the procedure that finds the children, from 0
	extra:       int, // the same
	target:      int, // where it points to in the file, plus 1; 0: nowhere
	name:        string,
	label_at:    int, // a name that is in the file itself
	label_count: int,
	number:      int, // behind the name, plus 1; 0: none
	parent:      u32,
	first, last: u32, // of its children
	next:        u32, // of its parent's
	count:       int, // of its children
	head:        int, // bytes in front of its value
	kind:        Kind,
	state:       State,
	look:        Look,
	names:       Names,
	problem:     Problem,
	check:       Check,
	depth:       u8,
	color:       u8,
	is_open:     bool, // its children are on show
	is_endless:  bool, // where it ends is only known by what comes next
}

@(private="file")
Kept :: struct {
	at:    int,
	depth: u8,
	kind:  Kind,
}

g_format: Format
// Memory for the nodes, which comes as they do: a block has as many as all before it together, and none ever moves, so
// a pointer to a node stays good. The first node takes what has no room.
@(private="file")
g_node_blocks: [7][^]Node
#assert(NODES_LEAST << (len(g_node_blocks) - 1) == NODES_MOST)
g_node_count: int
g_tree_version: int // rises with every change
g_active: [ACTIVE_MOST]u32
g_active_count: int
g_work: int
g_scan: [SCAN_BYTES + 4096]u8 // for one step
@(private="file")
g_kept: [KEPT_MOST]Kept
@(private="file")
g_kept_count: int

format_name :: proc "contextless" (format: Format) -> string {
	switch format {
	case .None: return ""
	case .Pe:   return "PE program"
	case .Png:  return "PNG picture"
	case .Jpeg: return "JPEG picture"
	case .Ebml: return "Matroska"
	case .Zip:  return "ZIP archive"
	case .Wasm: return "WebAssembly"
	case .Pdf:  return "PDF"
	}
	return ""
}

// -- The tree --

@(private="file")
node_place :: proc "contextless" (index: u32) -> (block, at: int) {
	block = 32 - int(intrinsics.count_leading_zeros(index / NODES_LEAST))
	return block, int(index) - (NODES_LEAST << uint(block - 1) if block > 0 else 0)
}

// Only of nodes that were added, 0, and ROOT.
node_get :: proc "contextless" (index: u32) -> ^Node {
	block, at := node_place(index)
	return &g_node_blocks[block][at]
}

// Whether there is memory for one more node.
@(private="file")
node_fits :: proc "contextless" () -> bool {
	block, _ := node_place(u32(g_node_count))
	if g_node_blocks[block] == nil {
		g_node_blocks[block] = ([^]Node)(memory_try((NODES_LEAST << uint(max(block - 1, 0))) * size_of(Node)))
	}
	return g_node_blocks[block] != nil
}

// By what the file begins with. Those that may have something in front of them come last.
format_detect :: proc "contextless" () -> Format {
	b := g_scan[:bytes_get(0, g_scan[:1024])]
	switch {
	case starts_with(b, PNG_SIGNATURE):          return .Png
	case starts_with(b, "\xFF\xD8\xFF"):         return .Jpeg
	case starts_with(b, "\x1A\x45\xDF\xA3"):     return .Ebml
	case starts_with(b, "\x00asm"):              return .Wasm
	case starts_with(b, "MZ") && pe_find() >= 0: return .Pe
	case bytes_find(b, "%PDF-") >= 0:            return .Pdf
	case starts_with(b, "PK\x03\x04"), starts_with(b, "PK\x05\x06"): return .Zip
	}
	return .None
}

// Makes the tree anew. With `keep`, what was open is so again as far as it is still there.
tree_begin :: proc "contextless" (keep: bool) {
	g_kept_count = 0
	if keep {
		for index in 0 ..< g_node_count {
			node := node_get(u32(index))
			if node.is_open && node.depth > 0 && g_kept_count < KEPT_MOST {
				g_kept[g_kept_count] = {node.at, node.depth, node.kind}
				g_kept_count += 1
			}
		}
	}
	g_active_count, g_work = 0, 0
	g_tree_version += 1
	g_check = {}
	if g_node_blocks[0] == nil {
		g_node_blocks[0] = ([^]Node)(ipc.memory_new(NODES_LEAST * size_of(Node)))
	}
	node_get(0)^, node_get(ROOT)^ = {}, {}
	g_node_count = 0
	g_format = format_detect()
	if g_format == .None {
		return
	}
	node_get(ROOT)^ = {size = g_size, name = format_name(g_format), look = .Size, kind = .Root, state = .Unread, is_open = true}
	g_node_count = int(ROOT) + 1
	node_want(ROOT)
}

// A new last child, never larger than the file. Without room for it, one that nobody sees.
node_add :: proc "contextless" (
	parent: u32, name: string, at, size: int, look := Look.Nothing, kind := Kind.None, names := Names.None,
) -> ^Node {
	above := node_get(parent)
	if is_full(parent) || !node_fits() {
		above.problem = .Too_Many
		node_get(0)^ = {}
		return node_get(0)
	}
	index := u32(g_node_count)
	n := node_get(index)
	n^ = {at = at, size = max(size, 0), name = name, look = look, kind = kind, names = names, parent = parent, depth = above.depth + 1}
	if at < 0 || at > g_size {
		n.at, n.size, n.problem = g_size, 0, .Cut_Off
	} else if n.size > g_size - at {
		n.size, n.problem = g_size - at, .Cut_Off
	}
	n.state = .Leaf if kind == .None || n.size == 0 else .Unread
	n.color = u8((int(above.color) + 1 + above.count) % COLORS)
	if above.last == 0 {
		above.first = index
	} else {
		node_get(above.last).next = index
	}
	above.last = index
	above.count += 1
	g_node_count += 1
	g_tree_version += 1
	for kept in g_kept[:g_kept_count] {
		if kept == {n.at, n.depth, n.kind} && n.state == .Unread {
			n.is_open = true
			node_want(index)
			break
		}
	}
	return n
}

is_full :: proc "contextless" (parent: u32) -> bool {
	n := node_get(parent)
	return g_node_count >= NODES_MOST || n.count >= CHILDREN_MOST || int(n.depth) >= DEPTH_MOST
}

// Of what node_add has just returned.
index_of :: proc "contextless" (n: ^Node) -> u32 {
	return 0 if n == node_get(0) else u32(g_node_count - 1)
}

// One after another, as far as the parent goes. Returns the byte behind them.
fields_add :: proc "contextless" (parent: u32, at: int, fields: []Field) -> int {
	at, above := at, node_get(parent)
	for field in fields {
		if field.size > above.at + above.size - at {
			above.problem = .Cut_Off
			break
		}
		node_add(parent, field.name, at, field.size, field.look, names = field.names)
		at += field.size
	}
	return at
}

// Has the children of a node looked for, unless they are there. Without room it is only asked for in vain.
node_want :: proc "contextless" (index: u32) {
	n := node_get(index)
	if n.state == .Unread && g_active_count < ACTIVE_MOST {
		n.state = .Reading
		g_active[g_active_count] = index
		g_active_count += 1
	}
}

// A small part of what is to be done, the last wish first. False once nothing is.
tree_step :: proc "contextless" () -> bool {
	if g_active_count == 0 {
		return check_step()
	}
	index := g_active[g_active_count - 1]
	n := node_get(index)
	g_work += 1
	if g_work > WORK_MOST || is_full(index) {
		n.problem, n.state = .Too_Many, .Done
	} else if fields := g_fields[n.kind]; len(fields) > 0 {
		fields_add(index, n.at + n.head, fields)
		n.state = .Done
	} else {
		children_step(index)
	}
	if n.state == .Done {
		g_tree_version += 1
		count := 0
		for active in g_active[:g_active_count] {
			if active != index {
				g_active[count] = active
				count += 1
			}
		}
		g_active_count = count
	}
	return true
}

@(private="file")
children_step :: proc "contextless" (index: u32) {
	#partial switch node_get(index).kind {
	case .Root:
		switch g_format {
		case .None: node_get(index).state = .Done
		case .Pe:   pe_step(index)
		case .Png:  png_step(index)
		case .Jpeg: jpeg_step(index)
		case .Ebml: ebml_step(index)
		case .Zip:  zip_step(index)
		case .Wasm: wasm_step(index)
		case .Pdf:  pdf_step(index)
		}
	case .Pe_Optional, .Pe_Directories, .Pe_Sections:            pe_part_step(index)
	case .Png_Chunk, .Png_Text:                                  png_part_step(index)
	case .Jpeg_Segment, .Jpeg_Quantization, .Jpeg_Huffman:       jpeg_part_step(index)
	case .Ebml_Master:                                           ebml_step(index)
	case .Zip_File, .Zip_Local, .Zip_Central, .Zip_Entry:        zip_part_step(index)
	case .Wasm_Section, .Wasm_Item:                              wasm_part_step(index)
	case .Pdf_Entries, .Pdf_Dictionary:                          pdf_part_step(index)
	case:                                                        node_get(index).state = .Done
	}
}

// For each byte from `first` on the deepest node that it is in, or 0. Asks for the children of those that are there but
// not read, as long as there is much room.
tree_cover :: proc "contextless" (first: int, into: []u32) {
	for &index in into {
		index = 0
	}
	if g_format != .None {
		cover(ROOT, first, into)
	}
}

@(private="file")
cover :: proc "contextless" (index: u32, first: int, into: []u32) { // no deeper than DEPTH_MOST
	n := node_get(index)
	from, end := max(n.at - first, 0), min(n.at + n.size - first, len(into))
	if from >= end {
		return
	}
	for &place in into[from:end] {
		place = index
	}
	if g_node_count < NODES_MOST / 4 * 3 {
		node_want(index)
	}
	for child := n.first; child != 0; child = node_get(child).next {
		cover(child, first, into)
	}
}

// -- Numbers and texts of the file --

starts_with :: proc "contextless" (bytes: []u8, start: string) -> bool {
	return len(bytes) >= len(start) && string(bytes[:len(start)]) == start
}

bytes_find :: proc "contextless" (bytes: []u8, part: string) -> int {
	for i in 0 ..= len(bytes) - len(part) {
		if string(bytes[i:][:len(part)]) == part {
			return i
		}
	}
	return -1
}

// Of up to 8 bytes; not ok if they are not all there.
file_uint :: proc "contextless" (at, count: int, big: bool) -> (value: int, ok: bool) {
	b: [8]u8
	(bytes_get(at, b[:count]) == count) or_return
	whole := number_read(b[:], count, big) or_return
	return int(min(whole, u64(max(int)))), true
}

// a + b for places in a file, which stay behind its end instead of coming around.
place_add :: proc "contextless" (a, b: int) -> int {
	return a + b if a <= max(int) / 2 && b <= max(int) / 2 else max(int) / 2
}

// What a node stands for, in one line.
value_text :: proc "contextless" (n: ^Node, buffer: []u8) -> string {
	b: [64]u8
	count := bytes_get(n.at + n.head, b[:clamp(n.size - n.head, 0, len(b))])
	bytes := b[:count]
	switch n.look {
	case .Nothing:
		return ""
	case .Size:
		return fmt.bprintf(buffer, "%i bytes", n.size)
	case .Uint_Le, .Uint_Be, .Leb:
		value, ok := number_read(bytes, count, n.look == .Uint_Be)
		if n.look == .Leb {
			value, _, ok = leb_read(bytes)
		}
		if !ok || count == 0 || count > 8 {
			return ""
		}
		if name := name_of(n.names, value); name != "" {
			return fmt.bprintf(buffer, "%i, %s", value, name)
		}
		return fmt.bprintf(buffer, "%i", value)
	case .Hex_Le, .Hex_Be:
		value, ok := number_read(bytes, count, n.look == .Hex_Be)
		if !ok || count == 0 || count > 8 {
			return ""
		}
		digits: [16]u8
		text := hex_format(digits[:2 * count], value)
		if name := name_of(n.names, value); name != "" {
			return fmt.bprintf(buffer, "0x%s, %s", text, name)
		}
		return fmt.bprintf(buffer, "0x%s", text)
	case .Int_Be:
		value, ok := number_read(bytes, count, true)
		if !ok || count == 0 || count > 8 {
			return ""
		}
		text: Text
		signed_add(&text, value, uint(8 * count))
		return fmt.bprintf(buffer, "%s", text_of(&text))
	case .Float_Be:
		reading, ok := reading_text(.F32_Be if count == 4 else .F64_Be, bytes)
		return fmt.bprintf(buffer, "%s", text_of(&reading) if ok else "")
	case .Characters:
		return characters_write(bytes, buffer, n.size - n.head > count)
	case .Bytes:
		return bytes_write(bytes, buffer, n.size - n.head)
	case .Version:
		return fmt.bprintf(buffer, "%i.%i", bytes[0], bytes[1]) if count == 2 else ""
	case .Halves:
		return fmt.bprintf(buffer, "%i, %i", bytes[0] >> 4, bytes[0] & 15) if count == 1 else ""
	case .Unix_Le:
		value, ok := number_read(bytes, 4, false)
		return date_write(time.date(i64(value)), buffer) if ok else ""
	case .Dos_Time:
		value, ok := number_read(bytes, 4, false)
		return date_write(time.date(time.from_packed(u32(value))), buffer) if ok else ""
	case .Ebml_Date: // in 1/1,000,000,000 seconds since 2001. RFC 8794, 7.6
		value, ok := number_read(bytes, 8, true)
		return date_write(time.date(978_307_200 + i64(value) / 1_000_000_000), buffer) if ok && count == 8 else ""
	case .Range:
		if count < 8 {
			return ""
		}
		digits: [8]u8
		start, _ := number_read(bytes, 4, false)
		size, _ := number_read(bytes[4:], 4, false)
		return fmt.bprintf(buffer, "0x%s, %i bytes", hex_format(digits[:], start), size) if size > 0 else "none"
	case .Rights:     return pe_rights_write(bytes, buffer)
	case .Ebml_Block: return ebml_block_write(bytes, buffer)
	case .Pdf_Entry:  return pdf_entry_write(bytes, buffer)
	case .Item:       return wasm_item_write(n, bytes, buffer)
	case .Chunk:
		check: string
		switch n.check {
		case .None:
		case .Waiting: check = ", CRC .."
		case .Good:    check = ", CRC ok"
		case .Wrong:   check = ", CRC WRONG"
		case .Skipped: check = ", CRC not checked"
		}
		return fmt.bprintf(buffer, "%i bytes%s", max(n.size - PNG_AROUND, 0), check)
	}
	return ""
}

@(private="file")
date_write :: proc "contextless" (d: [6]u32, buffer: []u8) -> string {
	two :: proc "contextless" (value: u32) -> [2]u8 {
		return {'0' + u8(value / 10 % 10), '0' + u8(value % 10)}
	}
	month, day, hour, minute, second := two(d[1]), two(d[2]), two(d[3]), two(d[4]), two(d[5])
	return fmt.bprintf(buffer, "%i-%s-%s %s:%s:%s", d[0], string(month[:]), string(day[:]), string(hour[:]), string(minute[:]), string(second[:]))
}

// Text of the file up to its first zero, with dots for what is none.
characters_write :: proc "contextless" (bytes: []u8, buffer: []u8, more := false) -> string {
	at, count := 0, 0
	for at < len(bytes) && bytes[at] != 0 && count + 4 <= len(buffer) {
		c, used := fmt.utf8_read(bytes[at:])
		if used == 0 || c < ' ' || (c >= 0x7F && c < 0xA0) {
			if used == 0 && more && len(bytes) - at < 4 {
				break // cut off in the middle of a character
			}
			buffer[count] = '.'
			count, at = count + 1, at + 1
			continue
		}
		count += copy(buffer[count:], bytes[at:][:used])
		at += used
	}
	if more && count + 2 <= len(buffer) {
		count += copy(buffer[count:], "..")
	}
	return string(buffer[:count])
}

@(private="file")
bytes_write :: proc "contextless" (bytes: []u8, buffer: []u8, size: int) -> string {
	MOST :: 8
	count := 0
	for b, i in bytes[:min(len(bytes), MOST)] {
		if count + 5 > len(buffer) {
			break
		}
		if i > 0 {
			buffer[count] = ' '
			count += 1
		}
		hex_format(buffer[count:][:2], u64(b))
		count += 2
	}
	if size > MOST {
		count += copy(buffer[count:], "..")
	}
	return string(buffer[:count])
}
