package inspect

import "lib:fmt"

// Programs for Windows and UEFI, and those of this system.
// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format

PE_COFF_BYTES      :: 20
PE_SECTION_BYTES   :: 40
PE_DIRECTORY_BYTES :: 8

@(private="file")
Optional_Field :: struct {
	name:          string,
	small, large:  int, // bytes in PE32, and in PE32+
	look:          Look,
	names:         Names,
}

// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#optional-header-standard-fields-image-only
// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#optional-header-windows-specific-fields-image-only
@(private="file", rodata)
g_optional := [?]Optional_Field {
	{"Magic", 2, 2, .Hex_Le, .Pe_Magic},
	{"Linker version", 2, 2, .Version, .None},
	{"SizeOfCode", 4, 4, .Uint_Le, .None},
	{"SizeOfInitializedData", 4, 4, .Uint_Le, .None},
	{"SizeOfUninitializedData", 4, 4, .Uint_Le, .None},
	{"AddressOfEntryPoint", 4, 4, .Hex_Le, .None},
	{"BaseOfCode", 4, 4, .Hex_Le, .None},
	{"BaseOfData", 4, 0, .Hex_Le, .None},
	{"ImageBase", 4, 8, .Hex_Le, .None},
	{"SectionAlignment", 4, 4, .Uint_Le, .None},
	{"FileAlignment", 4, 4, .Uint_Le, .None},
	{"MajorOperatingSystemVersion", 2, 2, .Uint_Le, .None},
	{"MinorOperatingSystemVersion", 2, 2, .Uint_Le, .None},
	{"MajorImageVersion", 2, 2, .Uint_Le, .None},
	{"MinorImageVersion", 2, 2, .Uint_Le, .None},
	{"MajorSubsystemVersion", 2, 2, .Uint_Le, .None},
	{"MinorSubsystemVersion", 2, 2, .Uint_Le, .None},
	{"Win32VersionValue", 4, 4, .Uint_Le, .None},
	{"SizeOfImage", 4, 4, .Uint_Le, .None},
	{"SizeOfHeaders", 4, 4, .Uint_Le, .None},
	{"CheckSum", 4, 4, .Hex_Le, .None},
	{"Subsystem", 2, 2, .Uint_Le, .Pe_Subsystem},
	{"DllCharacteristics", 2, 2, .Hex_Le, .None},
	{"SizeOfStackReserve", 4, 8, .Uint_Le, .None},
	{"SizeOfStackCommit", 4, 8, .Uint_Le, .None},
	{"SizeOfHeapReserve", 4, 8, .Uint_Le, .None},
	{"SizeOfHeapCommit", 4, 8, .Uint_Le, .None},
	{"LoaderFlags", 4, 4, .Uint_Le, .None},
	{"NumberOfRvaAndSizes", 4, 4, .Uint_Le, .None},
}

// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#optional-header-data-directories-image-only
@(private="file", rodata)
g_directories := [16]string {
	"Export Table", "Import Table", "Resource Table", "Exception Table", "Certificate Table", "Base Relocation Table", "Debug",
	"Architecture", "Global Ptr", "TLS Table", "Load Config Table", "Bound Import", "IAT", "Delay Import Descriptor",
	"CLR Runtime Header", "Reserved",
}
@(private="file")
CERTIFICATES :: 4 // the only one that says a place in the file, not in memory

@(private="file")
Pe :: struct {
	coff, optional, sections, count: int, // where they are, and how many sections
	directories, directory_count:    int,
}

// Where the signature is, or -1. https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#signature-image-only
pe_find :: proc "contextless" () -> int {
	at, ok := file_uint(0x3C, 4, false)
	b: [4]u8
	if !ok || bytes_get(at, b[:]) < 4 || string(b[:]) != "PE\x00\x00" {
		return -1
	}
	return at
}

@(private="file")
pe_open :: proc "contextless" () -> (pe: Pe, ok: bool) {
	at := pe_find()
	if at < 0 {
		return
	}
	pe.coff = at + 4
	pe.optional = pe.coff + PE_COFF_BYTES
	pe.count = file_uint(pe.coff + 2, 2, false) or_return
	size := file_uint(pe.coff + 16, 2, false) or_return
	pe.sections = pe.optional + size
	magic := file_uint(pe.optional, 2, false) or_else 0
	pe.directories = pe.optional + (112 if magic == 0x20B else 96)
	pe.directory_count = file_uint(pe.directories - 4, 4, false) or_else 0
	pe.directory_count = clamp(pe.directory_count, 0, max(pe.sections - pe.directories, 0) / PE_DIRECTORY_BYTES)
	return pe, true
}

// First the headers, then the bytes of one section with each step, then what is behind them.
pe_step :: proc "contextless" (index: u32) {
	n := node_get(index)
	pe, ok := pe_open()
	if !ok {
		n.problem, n.state = .Damaged, .Done
		return
	}
	if n.next_at == 0 {
		node_add(index, "MS-DOS header", 0, 64, kind = .Pe_Dos)
		if pe.coff - 4 > 64 {
			node_add(index, "MS-DOS stub", 64, pe.coff - 4 - 64, .Size)
		}
		node_add(index, "Signature", pe.coff - 4, 4, .Characters)
		node_add(index, "COFF header", pe.coff, PE_COFF_BYTES, kind = .Pe_Coff)
		if pe.sections > pe.optional {
			node_add(index, "Optional header", pe.optional, pe.sections - pe.optional, kind = .Pe_Optional)
		}
		node_add(index, "Section table", pe.sections, pe.count * PE_SECTION_BYTES, kind = .Pe_Sections)
	} else if n.next_at <= pe.count {
		at := pe.sections + (n.next_at - 1) * PE_SECTION_BYTES
		size, size_ok := file_uint(at + 16, 4, false)
		first, first_ok := file_uint(at + 20, 4, false)
		if !size_ok || !first_ok {
			n.problem, n.state = .Cut_Off, .Done
			return
		}
		if size > 0 && first > 0 {
			section := node_add(index, "Section", first, size, .Size)
			section.label_at, section.label_count = at, 8
		}
	} else {
		at, size := pe_directory(&pe, CERTIFICATES)
		if at > 0 && size > 0 {
			node_add(index, "Certificates", at, size, .Size)
		}
		n.state = .Done
	}
	n.next_at += 1
}

@(private="file")
pe_directory :: proc "contextless" (pe: ^Pe, number: int) -> (address, size: int) {
	if number >= pe.directory_count {
		return
	}
	at := pe.directories + number * PE_DIRECTORY_BYTES
	return file_uint(at, 4, false) or_else 0, file_uint(at + 4, 4, false) or_else 0
}

// Where something that has an address in memory is in the file, plus 1, or 0.
// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#section-table-section-headers
@(private="file")
pe_place :: proc "contextless" (pe: ^Pe, address: int) -> int {
	SECTIONS_MOST :: 96 // as many as Windows loads; the same page, COFF File Header
	for i in 0 ..< min(pe.count, SECTIONS_MOST) {
		at := pe.sections + i * PE_SECTION_BYTES
		from := file_uint(at + 12, 4, false) or_else 0
		size := file_uint(at + 16, 4, false) or_else 0
		if address >= from && address - from < size {
			return (file_uint(at + 20, 4, false) or_else 0) + address - from + 1
		}
	}
	return 0
}

pe_part_step :: proc "contextless" (index: u32) {
	n := node_get(index)
	pe, ok := pe_open()
	if !ok {
		n.problem, n.state = .Damaged, .Done
		return
	}
	#partial switch n.kind {
	case .Pe_Optional:
		magic := file_uint(n.at, 2, false) or_else 0
		if magic != 0x10B && magic != 0x20B {
			n.problem, n.state = .Damaged, .Done
			return
		}
		at, end := n.at, n.at + n.size
		for field in g_optional {
			size := field.large if magic == 0x20B else field.small
			if size > end - at {
				break
			}
			if size > 0 {
				node := node_add(index, field.name, at, size, field.look, names = field.names)
				if field.name == "AddressOfEntryPoint" {
					node.target = pe_place(&pe, file_uint(at, 4, false) or_else 0)
				}
			}
			at += size
		}
		if pe.directory_count > 0 {
			node_add(index, "Data directories", pe.directories, pe.directory_count * PE_DIRECTORY_BYTES, kind = .Pe_Directories)
		}
	case .Pe_Directories:
		for i in 0 ..< min(pe.directory_count, len(g_directories)) {
			node := node_add(index, g_directories[i], pe.directories + i * PE_DIRECTORY_BYTES, PE_DIRECTORY_BYTES, .Range, .Pe_Directory)
			if address, size := pe_directory(&pe, i); size > 0 {
				node.target = address + 1 if i == CERTIFICATES else pe_place(&pe, address)
			}
		}
	case .Pe_Sections:
		if n.next_at < n.size / PE_SECTION_BYTES {
			at := n.at + n.next_at * PE_SECTION_BYTES
			node := node_add(index, "Section", at, PE_SECTION_BYTES, .Rights, .Pe_Section)
			node.label_at, node.label_count = at, 8
			node.target = (file_uint(at + 20, 4, false) or_else 0) + 1
			n.next_at += 1
			return
		}
	}
	n.state = .Done
}

// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#section-flags
pe_rights_write :: proc "contextless" (bytes: []u8, buffer: []u8) -> string {
	flags, ok := number_read(bytes[min(len(bytes), 36):], 4, false)
	if !ok {
		return ""
	}
	return fmt.bprintf(buffer, "%s%s%s%s",
		"r" if flags & 0x4000_0000 != 0 else "-",
		"w" if flags & 0x8000_0000 != 0 else "-",
		"x" if flags & 0x2000_0000 != 0 else "-",
		", code" if flags & 0x20 != 0 else ", no bytes in the file" if flags & 0x80 != 0 else "")
}
