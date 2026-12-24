package inspect

import "lib:fmt"

// Modules of WebAssembly. https://webassembly.github.io/spec/core/binary/modules.html

// https://webassembly.github.io/spec/core/binary/modules.html#sections
@(private="file", rodata)
g_sections := [14]string {
	"Custom section", "Types", "Imports", "Functions", "Tables", "Memories", "Globals", "Exports", "Start", "Elements", "Code",
	"Data", "Data count", "Tags",
}
@(private="file")
IMPORTS :: 2
@(private="file")
EXPORTS :: 7
@(private="file")
START :: 8
@(private="file")
CODE :: 10
@(private="file")
DATA_COUNT :: 12

// A number of up to 64 bits, 7 in each byte. https://webassembly.github.io/spec/core/binary/values.html#binary-int
leb_read :: proc "contextless" (bytes: []u8) -> (value: u64, width: int, ok: bool) {
	for b, i in bytes[:min(len(bytes), 10)] {
		value |= u64(b & 0x7F) << uint(7 * i)
		if b & 0x80 == 0 {
			return value, i + 1, true
		}
	}
	return
}

@(private="file")
leb_at :: proc "contextless" (at, end: int) -> (value, width: int, ok: bool) {
	b: [10]u8
	count := bytes_get(at, b[:clamp(end - at, 0, len(b))])
	whole: u64
	whole, width, ok = leb_read(b[:count])
	return int(min(whole, u64(max(int) / 2))), width, ok
}

// https://webassembly.github.io/spec/core/binary/modules.html#binary-module
wasm_step :: proc "contextless" (index: u32) {
	n := &g_nodes[index]
	at := n.next_at
	if at == 0 {
		node_add(index, "Magic", 0, 4, .Bytes)
		node_add(index, "Version", 4, 4, .Uint_Le)
		n.next_at = 8
		return
	}
	if at >= g_size {
		n.state = .Done
		return
	}
	id := int(byte_at(at) or_else 0xFF)
	size, width, ok := leb_at(at + 1, g_size)
	if !ok || id >= len(g_sections) {
		node_add(index, "No section", at, g_size - at, .Size).problem = .Damaged
		n.state = .Done
		return
	}
	node := node_add(index, g_sections[id], at, 1 + width + size, .Size, .Wasm_Section)
	node.head = 1 + width
	n.next_at = at + node.size
	if id == 0 { // https://webassembly.github.io/spec/core/binary/modules.html#binary-customsec
		if name, name_width, name_ok := leb_at(at + node.head, at + node.size); name_ok {
			node.label_at = at + node.head + name_width
			node.label_count = clamp(at + node.size - node.label_at, 0, name)
		}
	}
}

wasm_part_step :: proc "contextless" (index: u32) {
	n := &g_nodes[index]
	n.state = .Done
	if n.kind == .Wasm_Item {
		item_open(index)
		return
	}
	id := int(byte_at(n.at) or_else 0)
	end := n.at + n.size
	at := n.at + n.head
	if n.next_at == 0 {
		node_add(index, "Section number", n.at, 1, .Uint_Le)
		node_add(index, "Size", n.at + 1, n.head - 1, .Leb)
		if at >= end {
			return
		}
		if id == 0 {
			_, width, _ := leb_at(at, end)
			node_add(index, "Name", at, width + n.label_count, .Characters).head = width
			if from := at + width + n.label_count; from < end {
				node_add(index, "Contents", from, end - from, .Size)
			}
			return
		}
		name := "Count" if id != START else "Function"
		_, width, ok := leb_at(at, end)
		if !ok {
			n.problem = .Damaged
			return
		}
		node_add(index, name, at, width, .Leb)
		at += width
		if id != IMPORTS && id != EXPORTS && id != CODE {
			if at < end {
				node_add(index, "Entries", at, end - at, .Bytes)
			}
			return
		}
		n.next_at, n.state = at, .Reading
		return
	}
	// One import, export, or body of a function
	at = n.next_at
	if at >= end {
		return
	}
	size, ok := item_size(id, at, end)
	if !ok {
		node_add(index, "The rest", at, end - at, .Size).problem = .Damaged
		return
	}
	node := node_add(index, "Import" if id == IMPORTS else "Export" if id == EXPORTS else "Function body", at, size, .Item, .Wasm_Item if id != CODE else .None)
	node.extra = id
	if id == CODE {
		node.number, node.look = n.extra + 1, .Size
		n.extra += 1
	}
	n.next_at, n.state = at + size, .Reading
}

// A name: how many bytes, and these. https://webassembly.github.io/spec/core/binary/values.html#binary-name
@(private="file")
name_skip :: proc "contextless" (at, end: int) -> (text, behind: int, ok: bool) {
	size, width := leb_at(at, end) or_return
	text = at + width
	return text, text + size, size <= end - text
}

// Behind a type of a value. https://webassembly.github.io/spec/core/binary/types.html#binary-valtype
@(private="file")
type_skip :: proc "contextless" (at, end: int) -> (behind: int, ok: bool) {
	first := byte_at(at) or_return
	if first == 0x63 || first == 0x64 { // a reference to a type that follows
		_, width := leb_at(at + 1, end) or_return
		return at + 1 + width, true
	}
	return at + 1, true
}

// https://webassembly.github.io/spec/core/binary/types.html#binary-limits
@(private="file")
limits_skip :: proc "contextless" (at, end: int) -> (behind: int, ok: bool) {
	flags := byte_at(at) or_return
	behind = at + 1
	for _ in 0 ..< 1 + int(flags & 1) {
		_, width := leb_at(behind, end) or_return
		behind += width
	}
	return behind, true
}

@(private="file")
item_size :: proc "contextless" (id, at, end: int) -> (size: int, ok: bool) {
	if id == CODE { // https://webassembly.github.io/spec/core/binary/modules.html#binary-codesec
		count, width := leb_at(at, end) or_return
		return width + count, count <= end - at - width
	}
	_, behind := name_skip(at, end) or_return
	if id == IMPORTS { // https://webassembly.github.io/spec/core/binary/modules.html#binary-import
		_, behind = name_skip(behind, end) or_return
	}
	kind := byte_at(behind) or_return
	behind += 1
	if id == EXPORTS || kind == 0 { // https://webassembly.github.io/spec/core/binary/modules.html#binary-export
		_, width := leb_at(behind, end) or_return
		behind += width
	} else {
		switch kind {
		case 1: behind = limits_skip(type_skip(behind, end) or_return, end) or_return
		case 2: behind = limits_skip(behind, end) or_return
		case 3: behind = (type_skip(behind, end) or_return) + 1
		case 4:
			_, width := leb_at(behind + 1, end) or_return
			behind += 1 + width
		case: return
		}
	}
	return behind - at, behind <= end
}

@(private="file")
item_open :: proc "contextless" (index: u32) {
	n := &g_nodes[index]
	at, end := n.at, n.at + n.size
	for i in 0 ..< (2 if n.extra == IMPORTS else 1) {
		text, behind, ok := name_skip(at, end)
		if !ok {
			return
		}
		node_add(index, "Module" if n.extra == IMPORTS && i == 0 else "Name", at, behind - at, .Characters).head = text - at
		at = behind
	}
	node_add(index, "Kind", at, 1, .Uint_Le, names = .Wasm_Kind)
	at += 1
	if at < end {
		kind := byte_at(at - 1) or_else 0
		node_add(index, "Number" if n.extra == EXPORTS else "Type", at, end - at, .Leb if n.extra == EXPORTS || kind == 0 else .Bytes)
	}
}

// The names of an import or export, which are at its start
wasm_item_write :: proc "contextless" (n: ^Node, bytes: []u8, buffer: []u8) -> string {
	size, width, ok := leb_read(bytes)
	if !ok {
		return ""
	}
	names: [2][48]u8
	end := width + int(min(size, 64))
	first := characters_write(bytes[width:min(end, len(bytes))], names[0][:], end > len(bytes))
	if n.extra != IMPORTS || end >= len(bytes) {
		return fmt.bprintf(buffer, "%s", first)
	}
	size, width, ok = leb_read(bytes[end:])
	if !ok {
		return fmt.bprintf(buffer, "%s", first)
	}
	from := end + width
	end = from + int(min(size, 64))
	return fmt.bprintf(buffer, "%s.%s", first, characters_write(bytes[min(from, len(bytes)):min(end, len(bytes))], names[1][:], end > len(bytes)))
}
