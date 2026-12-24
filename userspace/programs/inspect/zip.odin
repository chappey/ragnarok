package inspect

/*
ZIP archives. PKWARE's APPNOTE.TXT, version 6.3.11 (https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT), 4.3 for
the parts and 4.4 for what is in them. The directory at the end leads to the files; without it they are looked for one
after another from the start.
*/

@(private="file")
LOCAL_BYTES :: 30 // 4.3.7, without the name
@(private="file")
ENTRY_BYTES :: 46 // 4.3.12, the same
@(private="file")
END_BYTES :: 22 // 4.3.16, without the comment
@(private="file")
END_64_BYTES :: 56 // 4.3.14
@(private="file")
LOCATOR_BYTES :: 20 // 4.3.15
@(private="file")
SIZE_IN_EXTRA :: 0xFFFF_FFFF // 4.5.3

@(private="file")
Directory :: struct {
	base:       int, // of all offsets, as something can stand in front of the archive
	at, end:    int,
	last_at:    int, // of the end of central directory record, and
	last_64:    int, // of that for ZIP64, or -1
}
@(private="file")
g_directory: Directory

@(private="file")
has_signature :: proc "contextless" (at: int, signature: u32) -> bool {
	value, ok := file_uint(at, 4, false)
	return ok && u32(value) == signature
}

// 4.3.16: it is the last thing in the file but for a comment of up to 65535 bytes.
@(private="file")
directory_find :: proc "contextless" () -> (d: Directory, ok: bool) {
	from := max(g_size - END_BYTES - 65535, 0)
	b := g_scan[:bytes_get(from, g_scan[:min(g_size - from, END_BYTES + 65535)])]
	d.last_at, d.last_64 = -1, -1
	for i := len(b) - END_BYTES; i >= 0; i -= 1 {
		if string(b[i:][:4]) == "PK\x05\x06" {
			d.last_at = from + i
			break
		}
	}
	if d.last_at < 0 {
		return
	}
	size := file_uint(d.last_at + 12, 4, false) or_return
	offset := file_uint(d.last_at + 16, 4, false) or_return
	d.end = d.last_at
	if locator := d.last_at - LOCATOR_BYTES; locator >= 0 && has_signature(locator, 0x07064B50) {
		// Its offset does not count what stands in front of the archive, so look right before the locator as well.
		said := file_uint(locator + 8, 8, false) or_return
		for at in ([2]int{said, locator - END_64_BYTES}) {
			if at >= 0 && at < locator && has_signature(at, 0x06064B50) {
				d.last_64, d.end = at, at
				size = file_uint(at + 40, 8, false) or_return
				offset = file_uint(at + 48, 8, false) or_return
				break
			}
		}
	}
	d.at = d.end - min(size, d.end)
	d.base = max(d.at - offset, 0)
	if !has_signature(d.at, 0x02014B50) && has_signature(offset, 0x02014B50) {
		d.at, d.base = offset, 0
	}
	return d, true
}

@(private="file")
Entry :: struct {
	head, local: int, // bytes of the entry in the directory, and where the file is
	packed:      int, // bytes of its data
	name:        int, // bytes
	flags:       int,
	is_64:       bool,
}

// 4.3.12 and 4.5.3
@(private="file")
entry_read :: proc "contextless" (at: int) -> (e: Entry, ok: bool) {
	if !has_signature(at, 0x02014B50) {
		return
	}
	e.flags = file_uint(at + 8, 2, false) or_return
	e.packed = file_uint(at + 20, 4, false) or_return
	whole := file_uint(at + 24, 4, false) or_return
	e.name = file_uint(at + 28, 2, false) or_return
	extra := file_uint(at + 30, 2, false) or_return
	comment := file_uint(at + 32, 2, false) or_return
	e.local = file_uint(at + 42, 4, false) or_return
	e.head = ENTRY_BYTES + e.name + extra + comment
	from, end := at + ENTRY_BYTES + e.name, at + ENTRY_BYTES + e.name + extra
	for end - from >= 4 {
		id := file_uint(from, 2, false) or_return
		size := file_uint(from + 2, 2, false) or_return
		from += 4
		if id == 1 {
			field := from
			if whole == SIZE_IN_EXTRA {
				field += 8
			}
			if e.packed == SIZE_IN_EXTRA && field + 8 <= from + size {
				e.packed = file_uint(field, 8, false) or_return
				field += 8
				e.is_64 = true
			}
			if e.local == SIZE_IN_EXTRA && field + 8 <= from + size {
				e.local = file_uint(field, 8, false) or_return
			}
			break
		}
		from += size
	}
	return e, true
}

// Adds a file from its local header on. Returns the byte behind it.
@(private="file")
file_add :: proc "contextless" (index: u32, at, packed, flags: int, is_64: bool) -> (end: int, ok: bool) {
	if !has_signature(at, 0x04034B50) {
		return
	}
	name := file_uint(at + 26, 2, false) or_return
	extra := file_uint(at + 28, 2, false) or_return
	data := at + LOCAL_BYTES + name + extra
	end = place_add(data, packed)
	if flags & 8 != 0 { // a descriptor, whose signature may be missing. 4.3.9
		end = place_add(end, (20 if is_64 else 12) + (4 if has_signature(end, 0x08074B50) else 0))
	}
	node := node_add(index, "", at, end - at, .Size, .Zip_File)
	node.label_at, node.label_count, node.extra = at + LOCAL_BYTES, name, packed
	return end, true
}

zip_step :: proc "contextless" (index: u32) {
	n := &g_nodes[index]
	d := &g_directory
	switch n.extra {
	case 0:
		ok: bool
		d^, ok = directory_find()
		n.next_at, n.extra = d.at, 1
		if !ok {
			n.problem, n.next_at, n.extra = .Cut_Off, 0, 3
		}
	case 1: // a file for each entry
		e, ok := entry_read(n.next_at)
		if n.next_at >= d.end || !ok {
			n.extra = 2
			return
		}
		at := place_add(d.base, e.local)
		if _, file_ok := file_add(index, at, e.packed, e.flags, e.is_64); !file_ok {
			node := node_add(index, "", at, 0)
			node.label_at, node.label_count, node.problem = n.next_at + ENTRY_BYTES, e.name, .Damaged
		}
		n.next_at += e.head
	case 2:
		if d.end > d.at {
			node_add(index, "Central directory", d.at, d.end - d.at, .Size, .Zip_Central)
		}
		if d.last_64 >= 0 {
			node_add(index, "End of the directory, ZIP64", d.last_64, END_64_BYTES, .Size, .Zip_End_64)
			node_add(index, "Locator of that", d.last_at - LOCATOR_BYTES, LOCATOR_BYTES, .Size, .Zip_Locator)
		}
		node_add(index, "End of the directory", d.last_at, END_BYTES, .Size, .Zip_End)
		if comment := file_uint(d.last_at + 20, 2, false) or_else 0; comment > 0 {
			node_add(index, "Comment", d.last_at + END_BYTES, comment, .Characters)
		}
		n.state = .Done
	case: // no directory: from file to file, as long as they say their sizes
		at := n.next_at
		packed, _ := file_uint(at + 18, 4, false)
		flags, _ := file_uint(at + 6, 2, false)
		end, ok := file_add(index, at, packed, 0, false)
		if !ok || flags & 8 != 0 && packed == 0 || packed == SIZE_IN_EXTRA {
			n.state = .Done
			return
		}
		n.next_at = end
	}
}

// 4.3.7, and with more in front for 4.3.12
@(private="file", rodata)
g_local := [?]Field {
	{"Signature", 4, .Hex_Le, .None},
	{"Version needed", 2, .Uint_Le, .None},
	{"Flags", 2, .Hex_Le, .None},
	{"Compression method", 2, .Uint_Le, .Zip_Method},
	{"Last change", 4, .Dos_Time, .None},
	{"CRC-32", 4, .Hex_Le, .None},
	{"Compressed size", 4, .Uint_Le, .None},
	{"Uncompressed size", 4, .Uint_Le, .None},
	{"Length of the name", 2, .Uint_Le, .None},
	{"Length of the extra field", 2, .Uint_Le, .None},
}
@(private="file", rodata)
g_entry := [?]Field {
	{"Length of the comment", 2, .Uint_Le, .None},
	{"Disk", 2, .Uint_Le, .None},
	{"Internal attributes", 2, .Hex_Le, .None},
	{"External attributes", 4, .Hex_Le, .None},
	{"Offset of the local header", 4, .Hex_Le, .None},
}

zip_part_step :: proc "contextless" (index: u32) {
	n := &g_nodes[index]
	#partial switch n.kind {
	case .Zip_File:
		name := file_uint(n.at + 26, 2, false) or_else 0
		extra := file_uint(n.at + 28, 2, false) or_else 0
		head, end := LOCAL_BYTES + name + extra, n.at + n.size
		node_add(index, "Local header", n.at, min(head, n.size), .Size, .Zip_Local)
		data := n.at + head
		if n.extra > 0 && data < end {
			node_add(index, "Data", data, min(n.extra, end - data), .Size)
		}
		if behind := place_add(data, n.extra); behind < end {
			node_add(index, "Data descriptor", behind, end - behind, .Bytes)
		}
	case .Zip_Local, .Zip_Entry:
		at := n.at
		if n.kind == .Zip_Entry {
			fields := g_local
			node_add(index, fields[0].name, at, 4, fields[0].look)
			node_add(index, "Made by version", at + 4, 2, .Uint_Le)
			at = fields_add(index, at + 6, fields[1:])
			at = fields_add(index, at, g_entry[:])
		} else {
			at = fields_add(index, at, g_local[:])
		}
		lengths := n.at + (28 if n.kind == .Zip_Entry else 26)
		for name, i in ([3]string{"Name", "Extra field", "Comment"}) {
			if i == 2 && n.kind == .Zip_Local {
				break
			}
			size := min(file_uint(lengths + 2 * i, 2, false) or_else 0, n.at + n.size - at)
			if size > 0 {
				node_add(index, name, at, size, .Bytes if i == 1 else .Characters)
				at += size
			}
		}
	case .Zip_Central:
		at := max(n.next_at, n.at)
		if e, ok := entry_read(at); ok && at < n.at + n.size {
			node := node_add(index, "", at, min(e.head, n.at + n.size - at), .Size, .Zip_Entry)
			node.label_at, node.label_count = at + ENTRY_BYTES, e.name
			node.target = place_add(place_add(g_directory.base, e.local), 1)
			n.next_at = at + e.head
			return
		}
	}
	n.state = .Done
}
