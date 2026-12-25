package meta

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"

/*
Says which line of the kernel an address stands for. With --fast or --debug the kernel has the DWARF for that, and
llvm-symbolizer reads it. A release has none, as the compiler makes other code with -debug, and its .pdb and .map have
only the few names that are exported. The object file has all of them, so then it is the procedure, and where that begins.
*/

KERNEL_BASE :: 0x1_4000_0000 // what the linker takes if nobody says anything

// Microsoft PE/COFF. https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#coff-file-header-object-and-image
Coff_Header :: struct #packed {
	machine:       u16le,
	sections:      u16le,
	time:          u32le,
	symbols_at:    u32le,
	symbols:       u32le,
	optional_size: u16le,
	flags:         u16le,
}
#assert(size_of(Coff_Header) == 20)

// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#section-table-section-headers
Coff_Section :: struct #packed {
	name:      [8]u8,
	size, at:  u32le, // in memory
	file_size: u32le,
	unused:    [20]u8,
}
#assert(size_of(Coff_Section) == 40)

// https://learn.microsoft.com/en-us/windows/win32/debug/pe-format#coff-symbol-table
Coff_Symbol :: struct #packed {
	name:    [8]u8, // or four zeros and a place in the strings behind the symbols
	value:   u32le,
	section: i16le, // from 1 on
	type:    u16le,
	class:   u8,
	more:    u8, // records that follow and belong to it
}
#assert(size_of(Coff_Symbol) == 18)
TYPE_FUNCTION :: 0x20

Symbol :: struct {
	name: string,
	at:   u64, // from the start of the image
}

addr :: proc(args: []string) {
	base, address: u64
	given := false
	program := ""
	for arg in args {
		name, value := option_split(arg)
		switch {
		case name == "--base":              base = address_read(value)
		case name == "--program":           program = value
		case strings.has_prefix(arg, "--"): fail("unknown option '%s'\n%s", arg, USAGE)
		case given:                         fail("addr takes one address")
		case:                               address, given = address_read(arg), true
		}
	}
	if !given {
		fail("addr needs an address, such as the OFF of a panic")
	}
	if program != "" {
		program_addr(program, address)
		return
	}
	if !os.exists(EFI) {
		fail("there is no %s to look into; 'build' makes it", EFI)
	}
	sections := sections_read(read_file(EFI)[:4096])
	size := u64(0)
	for s in sections {
		size = max(size, u64(s.at) + u64(s.size))
	}
	offset := address
	switch {
	case base != 0:
		offset = address - base
	case address >= KERNEL_BASE && address - KERNEL_BASE < size:
		offset = address - KERNEL_BASE
	}
	if offset >= size {
		fail("0x%x is not in the kernel, which has 0x%x bytes. If the machine showed it as RIP, add --base=<BASE of the panic, or ImageBase of COM1>", address, size)
	}
	if lines_print(offset, sections) {
		return
	}
	symbols := kernel_symbols()
	found := -1
	for symbol, i in symbols {
		if symbol.at <= offset {
			found = i
		}
	}
	is_code := len(sections) > 0 && offset < u64(sections[0].at) + u64(sections[0].size)
	if found < 0 || !is_code {
		fail("no procedure is at 0x%x", offset)
	}
	symbol := symbols[found]
	fmt.printfln("%s + 0x%x", symbol.name, offset - symbol.at)
	if place := procedure_find(symbol.name); place != "" {
		fmt.printfln("%s, where it begins. A kernel built with --fast knows the lines", place)
	}
}

PROGRAM_BASE :: 0x4000_0000_0000 // as program_job links them

// The linker keeps the one section of code of a program as it is, so the entry says where all of it went.
program_addr :: proc(name: string, address: u64) {
	image := read_file(fmt.tprintf("build/%s.exe", name))
	entry := u64((^u32le)(&image[int((^u32le)(&image[0x3C])^) + 4 + size_of(Coff_Header) + 16])^)
	symbols: [dynamic]Symbol
	append(&symbols, Symbol{"program_main", entry})
	object_read(&symbols, read_file(fmt.tprintf("build/%s.obj", name)))
	offset := address - PROGRAM_BASE if address >= PROGRAM_BASE else address
	code := sections_read(image[:4096])[0]
	best: Symbol
	for symbol in symbols {
		best = symbol if symbol.at <= offset && symbol.at >= best.at else best
	}
	if best.name == "" || offset >= u64(code.at) + u64(code.size) {
		fail("no procedure of %s is at 0x%x", name, address)
	}
	fmt.printfln("%s + 0x%x", best.name, offset - best.at)
}

address_read :: proc(text: string) -> u64 {
	digits, _ := strings.remove_all(text, "_")
	value, ok := strconv.parse_u64(strings.trim_prefix(strings.trim_prefix(digits, "0x"), "0X"), 16)
	if !ok {
		fail("'%s' is not a hexadecimal address", text)
	}
	return value
}

// The headers of the sections of an image.
sections_read :: proc(image: []u8) -> []Coff_Section {
	at := int((^u32le)(&image[0x3C])^) + 4
	if at + size_of(Coff_Header) > len(image) {
		fail("%s is damaged", EFI)
	}
	header := (^Coff_Header)(&image[at])
	at += size_of(Coff_Header) + int(header.optional_size)
	count := int(header.sections)
	if at + count * size_of(Coff_Section) > len(image) {
		fail("%s is damaged", EFI)
	}
	return slice.clone(([^]Coff_Section)(&image[at])[:count])
}

// From DWARF, with all procedures that are inlined there. False if there is none, or nobody who reads it.
lines_print :: proc(offset: u64, sections: []Coff_Section) -> bool {
	has_dwarf := false
	for s in sections { // the name is too long, so it only has a place in the strings: "/4"
		has_dwarf ||= s.name[0] == '/'
	}
	tool := host_find_tool("llvm-symbolizer")
	if !has_dwarf || tool == "" {
		return false
	}
	state, out, _, err := os.process_exec({command = {tool, "--obj=" + EFI, "--output-style=GNU", "--functions=linkage", "--inlines", "--pretty-print", fmt.tprintf("0x%x", KERNEL_BASE + offset)}}, context.allocator)
	text := strings.trim_space(string(out))
	if err != nil || state.exit_code != 0 || text == "" || strings.has_prefix(text, "?") || strings.contains(text, "??:") {
		return false
	}
	here, _ := os.get_working_directory(context.allocator)
	here, _ = strings.replace_all(here, "\\", "/")
	text, _ = strings.replace_all(text, "\\", "/")
	text, _ = strings.remove_all(text, fmt.tprintf("%s/", here))
	fmt.println(text)
	return true
}

// All procedures of the kernel in the order that they are in. If the object is gone there are still the few names of
// the map.
kernel_symbols :: proc() -> []Symbol {
	symbols: [dynamic]Symbol
	map_read(&symbols)
	if os.exists(KERNEL_OBJ) {
		object_read(&symbols, read_file(KERNEL_OBJ))
	}
	slice.stable_sort_by(symbols[:], proc(a, b: Symbol) -> bool { return a.at < b.at })
	return symbols[:]
}

// The object has places within its one section of code, and the map says where the linker has put one of those.
object_read :: proc(symbols: ^[dynamic]Symbol, data: []u8) {
	if len(data) < size_of(Coff_Header) {
		fail("%s is damaged", KERNEL_OBJ)
	}
	header := (^Coff_Header)(raw_data(data))
	at, count := int(header.symbols_at), int(header.symbols)
	strings_at := at + count * size_of(Coff_Symbol)
	if strings_at > len(data) {
		fail("%s is damaged", KERNEL_OBJ)
	}
	own: [dynamic]Symbol
	for i := 0; i < count; {
		s := (^Coff_Symbol)(&data[at + i * size_of(Coff_Symbol)])
		i += 1 + int(s.more)
		if s.type != TYPE_FUNCTION || s.section != 1 {
			continue
		}
		name := string(s.name[:])
		if mem.check_zero(s.name[:4]) {
			from := strings_at + int((^u32le)(&s.name[4])^)
			if from >= len(data) {
				continue
			}
			name = string(data[from:])
		}
		if end := strings.index_byte(name, 0); end >= 0 {
			name = name[:end]
		}
		append(&own, Symbol{name, u64(s.value)})
	}
	for known in symbols[:] {
		for s in own {
			if known.name == s.name && (s.name == "efi_main" || s.name == "program_main") {
				for other in own {
					append(symbols, Symbol{other.name, known.at - s.at + other.at})
				}
				return
			}
		}
	}
}

// Lines such as " 0001:00001740       __chkstk                   0000000140002740     kernel.obj"
map_read :: proc(symbols: ^[dynamic]Symbol) {
	data, err := os.read_entire_file(KERNEL_MAP, context.allocator)
	text := string(data) if err == nil else ""
	for line in strings.split_lines_iterator(&text) {
		words := strings.fields(line)
		if len(words) != 4 || !strings.has_prefix(words[0], "0001:") {
			continue
		}
		if at, ok := strconv.parse_u64(words[2], 16); ok && at >= KERNEL_BASE {
			append(symbols, Symbol{words[1], at - KERNEL_BASE})
		}
	}
}

// Where a procedure is written, from a name such as usb::[hid.odin]::hid_release, or "".
procedure_find :: proc(symbol: string) -> string {
	name, _, _ := strings.partition(symbol, ":proc") // of one that was made for some types
	parts := strings.split(name, "::")
	wanted := fmt.tprintf("%s :: ", parts[len(parts) - 1])
	s: Sources
	folder := "kernel" if len(parts) < 2 || parts[0] == KERNEL else fmt.tprintf("kernel/%s", parts[0])
	if !os.is_dir(folder) {
		return ""
	}
	for path in package_files(&s, folder) {
		text := string(read_file(path))
		number := 0
		for line in strings.split_lines_iterator(&text) {
			number += 1
			if strings.has_prefix(line, wanted) {
				return fmt.tprintf("%s:%d", path, number)
			}
		}
	}
	return ""
}
