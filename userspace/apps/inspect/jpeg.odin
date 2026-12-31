package inspect

// JPEG pictures. Section numbers are those of ITU-T T.81 (https://www.w3.org/Graphics/JPEG/itu-t81.pdf).

@(private="file")
SOI :: 0xD8
@(private="file")
EOI :: 0xD9
@(private="file")
SOS :: 0xDA

// Table B.1
@(private="file")
marker_name :: proc "contextless" (marker: u8) -> string {
	@(static, rodata) frames := [16]string {
		"SOF0, baseline", "SOF1, sequential", "SOF2, progressive", "SOF3, lossless", "DHT, Huffman tables", "SOF5", "SOF6", "SOF7",
		"JPG", "SOF9", "SOF10", "SOF11", "DAC", "SOF13", "SOF14", "SOF15",
	}
	switch marker {
	case 0x01:          return "TEM"
	case 0xC0 ..= 0xCF: return frames[marker & 15]
	case 0xD0 ..= 0xD7: return "RST, restart"
	case SOI:           return "SOI, start of image"
	case EOI:           return "EOI, end of image"
	case SOS:           return "SOS, scan"
	case 0xDB:          return "DQT, quantization tables"
	case 0xDC:          return "DNL, number of lines"
	case 0xDD:          return "DRI, restart interval"
	case 0xDE:          return "DHP"
	case 0xDF:          return "EXP"
	case 0xE0 ..= 0xEF: return "APP"
	case 0xF0 ..= 0xFD: return "JPG"
	case 0xFE:          return "COM, comment"
	}
	return "Reserved"
}

@(private="file")
is_frame :: proc "contextless" (marker: u8) -> bool {
	return marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC
}

// The marker at `next_at`, or as long as `extra` is set, a part of the coded data that began at that place minus 1.
jpeg_step :: proc "contextless" (index: u32) {
	n := node_get(index)
	at := n.next_at
	if n.extra > 0 { // up to the next marker but RST. B.1.1.5
		count := bytes_get(at, g_scan[:SCAN_BYTES])
		end := -1
		for i in 0 ..< count - 1 {
			if g_scan[i] == 0xFF && g_scan[i + 1] != 0 && g_scan[i + 1] != 0xFF && (g_scan[i + 1] < 0xD0 || g_scan[i + 1] > 0xD7) {
				end = at + i
				break
			}
		}
		if end < 0 && count == SCAN_BYTES {
			n.next_at = at + count - 1 // the last byte may be the first of a marker
			return
		}
		if end < 0 {
			end = at + count
		}
		if end >= n.extra {
			node_add(index, "Coded picture", n.extra - 1, end - (n.extra - 1), .Size)
		}
		n.next_at, n.extra = end, 0
		return
	}
	b: [2]u8
	count := bytes_get(at, b[:])
	if count < 2 {
		if count == 1 {
			node_add(index, "No marker", at, 1, .Bytes).problem = .Damaged
		}
		n.state = .Done
		return
	}
	marker := b[1]
	if b[0] != 0xFF || marker == 0 {
		node_add(index, "No marker", at, g_size - at, .Size).problem = .Damaged
		n.state = .Done
		return
	}
	size, segment := 2, false
	switch marker {
	case 0xFF: // any number of these can stand in front of a marker. B.1.1.2
		filled := bytes_get(at, g_scan[:SCAN_BYTES])
		size = 1
		for size < filled - 1 && g_scan[size] == 0xFF && g_scan[size + 1] == 0xFF {
			size += 1
		}
		node_add(index, "Fill bytes", at, size, .Size)
		n.next_at = at + size
		return
	case 0x01, 0xD0 ..= EOI: // these stand alone
	case:
		length := file_uint(at + 2, 2, true) or_else 0
		size, segment = 2 + max(length, 2), true
	}
	node := node_add(index, marker_name(marker), at, size, .Size if segment else .Nothing, .Jpeg_Segment if segment else .None)
	node.extra = int(marker)
	if marker >= 0xE0 && marker <= 0xEF {
		node.number = int(marker & 15) + 1
	}
	n.next_at = at + size
	if marker == SOS {
		n.extra = n.next_at + 1
	}
	if marker == EOI {
		if n.next_at < g_size {
			node_add(index, "Behind the end", n.next_at, g_size - n.next_at, .Size)
		}
		n.state = .Done
	}
}

jpeg_part_step :: proc "contextless" (index: u32) {
	n := node_get(index)
	n.state = .Done
	at, end := n.at, n.at + n.size
	#partial switch n.kind {
	case .Jpeg_Quantization: // B.2.4.1
		node_add(index, "Precision, destination", at, 1, .Halves)
		node_add(index, "Values, in zigzag order", at + 1, n.size - 1, .Bytes)
		return
	case .Jpeg_Huffman: // B.2.4.2
		node_add(index, "Class, destination", at, 1, .Halves)
		node_add(index, "Codes of each length", at + 1, min(16, n.size - 1), .Bytes)
		if n.size > 17 {
			node_add(index, "Values", at + 17, n.size - 17, .Bytes)
		}
		return
	}
	marker := u8(n.extra)
	node_add(index, "Marker", at, 2, .Hex_Be)
	node_add(index, "Length", at + 2, 2, .Uint_Be)
	at += 4
	if at >= end {
		return
	}
	switch {
	case is_frame(marker): // B.2.2
		at = fields_add(index, at, g_jpeg_frame[:])
		for i := 1; end - at >= 3 && !is_full(index); i += 1 {
			node_add(index, "Component", at, 3, kind = .Jpeg_Component).number = i + 1
			at += 3
		}
	case marker == SOS: // B.2.3
		count := int(byte_at(at) or_else 0)
		node_add(index, "Components", at, 1, .Uint_Be)
		at += 1
		for i := 1; i <= count && end - at >= 2; i += 1 {
			node_add(index, "Component", at, 2, kind = .Jpeg_Selector).number = i + 1
			at += 2
		}
		fields_add(index, at, g_jpeg_scan[:])
	case marker == 0xDB: // B.2.4.1
		for at < end && !is_full(index) {
			size := 1 + 64 * (1 if (byte_at(at) or_else 0) >> 4 == 0 else 2)
			table := node_add(index, "Table", at, min(size, end - at), kind = .Jpeg_Quantization)
			table.problem = .Cut_Off if size > end - at else table.problem
			at += size
		}
	case marker == 0xC4: // B.2.4.2
		for at < end && !is_full(index) {
			counts: [17]u8
			size := bytes_get(at, counts[:])
			for count in counts[1:] {
				size += int(count)
			}
			table := node_add(index, "Table", at, min(size, end - at), kind = .Jpeg_Huffman)
			table.problem = .Cut_Off if size > end - at else table.problem
			at += max(size, 1)
		}
	case marker == 0xDD: node_add(index, "Restart interval", at, end - at, .Uint_Be) // B.2.4.4
	case marker == 0xDC: node_add(index, "Number of lines", at, end - at, .Uint_Be) // B.2.5
	case marker == 0xFE: node_add(index, "Text", at, end - at, .Characters) // B.2.4.5
	case marker == 0xE0:
		b: [5]u8
		if count := bytes_get(at, b[:]); count == 5 && string(b[:]) == "JFIF\x00" {
			at = fields_add(index, at, g_jfif[:])
			if at < end {
				node_add(index, "Thumbnail", at, end - at, .Bytes)
			}
			return
		}
		fallthrough
	case: node_add(index, "Data", at, end - at, .Characters if marker & 0xF0 == 0xE0 else .Bytes)
	}
}

// [spec:jfif-1.02], "JPEG File Interchange Format Specification"
@(private="file", rodata)
g_jfif := [?]Field {
	{"Identifier", 5, .Characters, .None},
	{"Version", 2, .Version, .None},
	{"Units", 1, .Uint_Be, .Jfif_Units},
	{"X density", 2, .Uint_Be, .None},
	{"Y density", 2, .Uint_Be, .None},
	{"X thumbnail", 1, .Uint_Be, .None},
	{"Y thumbnail", 1, .Uint_Be, .None},
}

@(private="file", rodata)
g_jpeg_frame := [?]Field {
	{"Sample precision", 1, .Uint_Be, .None},
	{"Number of lines", 2, .Uint_Be, .None},
	{"Samples per line", 2, .Uint_Be, .None},
	{"Components", 1, .Uint_Be, .None},
}

@(private="file", rodata)
g_jpeg_scan := [?]Field {
	{"Start of spectral selection", 1, .Uint_Be, .None},
	{"End of spectral selection", 1, .Uint_Be, .None},
	{"Successive approximation", 1, .Halves, .None},
}
