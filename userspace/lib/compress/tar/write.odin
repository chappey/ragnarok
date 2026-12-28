package tar

import "lib:fmt"
import "lib:ipc"

HEAD_BYTES_MOST :: 2 * BLOCK + (ipc.PATH_BYTES_MOST + 2 * BLOCK) / BLOCK * BLOCK // two headers, and the record with a long name
SIZE_MOST       :: 1 << 33 - 1 // the largest number of 11 octal digits

// Makes the header of a file or folder. Write it, then the data of the file, then padding(size) zero bytes. After the last
// entry, write END_BYTES zero bytes. nil if the size, name or kind is not possible.
head_make :: proc "contextless" (into: ^[HEAD_BYTES_MOST]u8, e: Entry) -> []u8 {
	name: [ipc.PATH_BYTES_MOST + 1]u8
	count := copy(name[:ipc.PATH_BYTES_MOST], e.name)
	if e.kind == .Folder {
		name[count] = '/'
		count += 1
	}
	if e.size > SIZE_MOST || len(e.name) > ipc.PATH_BYTES_MOST || e.kind != .File && e.kind != .Folder {
		return nil
	}
	into^ = {}
	at := 0
	if count > len(Header{}.name) {
		// The name goes into a pax record, see record_next. The length at its start includes its own digits.
		record := into[BLOCK:]
		length := count + len(" path=\n")
		digits := 1
		for most := 10; length + digits >= most; most *= 10 {
			digits += 1
		}
		size := len(fmt.bprintf(record, "%i path=%s\n", length + digits, string(name[:count])))
		header_put(into[:], "PaxHeaders/name", 'x', u64(size), e.modified)
		at = BLOCK + size + padding(u64(size))
		count = len(Header{}.name)
	}
	header_put(into[at:], string(name[:count]), '5' if e.kind == .Folder else '0', e.size, e.modified)
	return into[:at + BLOCK]
}

END_BYTES :: 2 * BLOCK

padding :: proc "contextless" (size: u64) -> int {
	return int((BLOCK - size % BLOCK) % BLOCK)
}

@(private)
header_put :: proc "contextless" (into: []u8, name: string, type: u8, size: u64, modified: i64) {
	h := (^Header)(raw_data(into))
	copy(h.name[:], name)
	octal_put(h.mode[:7], 0o755 if type == '5' else 0o644)
	octal_put(h.uid[:7], 0)
	octal_put(h.gid[:7], 0)
	octal_put(h.size[:11], size)
	octal_put(h.mtime[:11], u64(clamp(modified, 0, SIZE_MOST)))
	copy(h.magic[:], "ustar\x00")
	copy(h.version[:], "00")
	h.type = type
	sum, _ := header_sum(h)
	octal_put(h.sum[:6], u64(sum))
	h.sum[7] = ' '
}

@(private)
octal_put :: proc "contextless" (into: []u8, value: u64) {
	rest := value
	#reverse for &c in into {
		c = '0' + u8(rest & 7)
		rest >>= 3
	}
}
