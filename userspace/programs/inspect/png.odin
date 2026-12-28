package inspect

import "lib:compress/inflate"

// PNG pictures, still and animated. https://www.w3.org/TR/png-3/

PNG_SIGNATURE :: "\x89PNG\r\n\x1a\n" // https://www.w3.org/TR/png-3/#5PNG-file-signature
PNG_AROUND    :: 12 // the length, type and CRC around the data of a chunk: https://www.w3.org/TR/png-3/#5Chunk-layout
CHECK_MOST    :: 64 << 20 // our choice: data of a chunk whose CRC is worked out without being asked

// The CRC that is being worked out
@(private="file")
Checking :: struct {
	node: u32, // the chunk, or 0
	at:   int, // how far it is
	crc:  u32,
}

g_check: Checking

@(private="file")
png_type :: proc "contextless" (at: int, type: ^[4]u8) -> string {
	count := bytes_get(at + 4, type[:])
	for c in type[:count] {
		if !(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z') { // https://www.w3.org/TR/png-3/#5Chunk-layout
			return ""
		}
	}
	return string(type[:]) if count == 4 else ""
}

png_step :: proc "contextless" (index: u32) {
	n := node_get(index)
	at := n.next_at
	if at == 0 {
		node_add(index, "Signature", 0, len(PNG_SIGNATURE), .Bytes)
		n.next_at = len(PNG_SIGNATURE)
		return
	}
	if at >= g_size {
		n.state = .Done
		return
	}
	type: [4]u8
	length, ok := file_uint(at, 4, true)
	name := png_type(at, &type)
	if !ok || name == "" || length > int(max(i32)) {
		node_add(index, "No chunk", at, g_size - at, .Size).problem = .Damaged
		n.state = .Done
		return
	}
	chunk := node_add(index, "", at, length + PNG_AROUND, .Chunk, .Png_Chunk)
	chunk.label_at, chunk.label_count = at + 4, 4
	if chunk.problem == .None {
		chunk.check = .Waiting if length <= CHECK_MOST else .Skipped
		if g_check.node == 0 && chunk.check == .Waiting {
			g_check = {node = index_of(chunk), at = at + 4}
		}
	}
	n.next_at = at + chunk.size
	if name == "IEND" {
		if n.next_at < g_size {
			node_add(index, "Behind the end", n.next_at, g_size - n.next_at, .Size)
		}
		n.state = .Done
	}
}

// Goes on with the CRCs, which are of the type and the data. https://www.w3.org/TR/png-3/#5CRC-algorithm
check_step :: proc "contextless" () -> bool {
	c := &g_check
	if c.node == 0 {
		return false
	}
	n := node_get(c.node)
	end := n.at + n.size - 4
	if n.check == .Waiting && c.at < end {
		count := bytes_get(c.at, g_scan[:min(end - c.at, SCAN_BYTES)])
		c.crc = inflate.crc_32(g_scan[:count], c.crc)
		c.at += count
		if count > 0 {
			return true
		}
		n.check = .Skipped // it cannot be read
	}
	if n.check == .Waiting {
		is, ok := file_uint(end, 4, true)
		n.check = .Good if ok && u32(is) == c.crc else .Wrong
	}
	g_tree_version += 1
	next := n.next
	for next != 0 && node_get(next).check != .Waiting {
		next = node_get(next).next
	}
	c^ = {node = next, at = node_get(next).at + 4 if next != 0 else 0}
	return next != 0
}

png_part_step :: proc "contextless" (index: u32) {
	n := node_get(index)
	n.state = .Done
	if n.kind == .Png_Text { // a keyword, a zero, and then what it is about. https://www.w3.org/TR/png-3/#11textinfo
		KEYWORD_MOST :: 79 // https://www.w3.org/TR/png-3/#11keywords
		b: [KEYWORD_MOST + 1]u8
		count := bytes_get(n.at, b[:min(len(b), n.size)])
		length := 0
		for length < count && b[length] != 0 {
			length += 1
		}
		node_add(index, "Keyword", n.at, length, .Characters)
		if length < n.size {
			node_add(index, "Text" if n.extra == 0 else "The rest", n.at + length + 1, n.size - length - 1, .Characters if n.extra == 0 else .Bytes)
		}
		return
	}
	type: [4]u8
	name := png_type(n.at, &type)
	node_add(index, "Length", n.at, 4, .Uint_Be)
	node_add(index, "Type", n.at + 4, 4, .Characters)
	at, size := n.at + 8, n.size - PNG_AROUND
	if n.problem != .None { // the end is missing, and with it the CRC
		size = n.size - 8
	}
	if size > 0 {
		switch name {
		case "IHDR":                 node_add(index, "Header", at, size, kind = .Png_Header)
		case "pHYs":                 node_add(index, "Pixels per unit", at, size, kind = .Png_Physical)
		case "tIME":                 node_add(index, "Last change", at, size, kind = .Png_Time)
		case "cHRM":                 node_add(index, "Chromaticities, times 100000", at, size, kind = .Png_Chroma)
		case "gAMA":                 node_add(index, "Gamma, times 100000", at, size, .Uint_Be)
		case "sRGB":                 node_add(index, "Rendering intent", at, size, .Uint_Be, names = .Png_Intent)
		case "PLTE":                 node_add(index, "Colors, 3 bytes each", at, size, .Size)
		case "acTL":                 node_add(index, "Animation", at, size, kind = .Png_Animation)
		case "fcTL":                 node_add(index, "Frame", at, size, kind = .Png_Frame)
		case "tEXt":                 node_add(index, "Text", at, size, kind = .Png_Text)
		case "zTXt", "iTXt", "iCCP": node_add(index, "Text" if name != "iCCP" else "Profile", at, size, kind = .Png_Text).extra = 1
		case:                        node_add(index, "Data", at, size, .Bytes)
		}
	}
	if n.problem == .None {
		node_add(index, "CRC", n.at + n.size - 4, 4, .Hex_Be)
	}
}
