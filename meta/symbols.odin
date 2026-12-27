package meta

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "../userspace/lib/symbols"

/*
The names of the procedures of each program and of the kernel, for `crash` on the machine and failure reports in
`test --vm`. They come from the COFF object files (and the linker map for the kernel), as a release has them nowhere
else. What the compiler has put into its caller has no name of its own any more. Services 92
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

symbols_path :: proc(name: string) -> string {
	return fmt.tprintf("%s/%s.names", CACHE_DIR, name)
}

symbols_write :: proc(j: Job) {
	found: []Symbol
	if j.program {
		found = program_symbols(j.name)
	} else {
		found = kernel_symbols()
	}
	code := sections_read(read_file(j.outputs[0])[:4096])[0]
	bytes := make([]u8, symbols.HEADER_BYTES + (len(found) + 1) * symbols.ENTRY_BYTES)
	w: symbols.Writer
	symbols.begin(&w, bytes, u32(code.at) + u32(code.size))
	for s in found {
		if s.at >= u64(code.at) && !symbols.add(&w, name_short(s.name), u32(s.at)) {
			fail("the names of %s do not fit", j.name)
		}
	}
	write_file(symbols_path(j.name), bytes[:w.count])
}

// The linker keeps the one section of code of a program as it is, so the entry says where all of it went.
@(private = "file")
program_symbols :: proc(name: string) -> []Symbol {
	image := read_file(program_exe(name))
	entry := u64((^u32le)(&image[int((^u32le)(&image[0x3C])^) + 4 + size_of(Coff_Header) + 16])^)
	found: [dynamic]Symbol
	append(&found, Symbol{"program_main", entry})
	object_read(&found, read_file(fmt.tprintf("%s/%s.obj", CACHE_DIR, name)))
	slice.stable_sort_by(found[:], proc(a, b: Symbol) -> bool { return a.at < b.at })
	return found[:]
}

// All procedures of the kernel in the order that they are in. If the object is gone there are still the few names of
// the map.
@(private = "file")
kernel_symbols :: proc() -> []Symbol {
	found: [dynamic]Symbol
	map_read(&found)
	if os.exists(KERNEL_OBJ) {
		object_read(&found, read_file(KERNEL_OBJ))
	}
	slice.stable_sort_by(found[:], proc(a, b: Symbol) -> bool { return a.at < b.at })
	return found[:]
}

// The headers of the sections of an image.
@(private = "file")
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

// The object has places within its one section of code, and the map says where the linker has put one of those.
@(private = "file")
object_read :: proc(found: ^[dynamic]Symbol, data: []u8) {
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
	for known in found[:] {
		for s in own {
			if known.name == s.name && (s.name == "efi_main" || s.name == "program_main") {
				for other in own {
					append(found, Symbol{other.name, known.at - s.at + other.at})
				}
				return
			}
		}
	}
}

// Lines such as " 0001:00001740       __chkstk                   0000000140002740     kernel.obj"
@(private = "file")
map_read :: proc(found: ^[dynamic]Symbol) {
	data, err := os.read_entire_file(KERNEL_MAP, context.allocator)
	text := string(data) if err == nil else ""
	for line in strings.split_lines_iterator(&text) {
		words := strings.fields(line)
		if len(words) != 4 || !strings.has_prefix(words[0], "0001:") {
			continue
		}
		if at, ok := strconv.parse_u64(words[2], 16); ok && at >= KERNEL_BASE {
			append(found, Symbol{words[1], at - KERNEL_BASE})
		}
	}
}

// Without the types that a procedure was made for, which can be hundreds of characters.
@(private = "file")
name_short :: proc(name: string) -> string {
	short, _, _ := strings.partition(name, ":proc")
	if at := strings.index(short, "$$"); at > 0 {
		short = short[:at]
	}
	return short
}

// Every crash that a log of the kernel has, in words.
crashes_text :: proc(log: string) -> string {
	b := strings.builder_make()
	rest := log
	for c in symbols.crash_next(&rest) {
		fmt.sbprintfln(&b, "%s: %s %s", c.program, c.reason, c.details)
		for i in 0 ..< c.count {
			at := c.at[i]
			fmt.sbprintfln(&b, "  %s %s", "in" if i == 0 else "called from", program_name_at(c.program, at) or_else fmt.tprintf("0x%x", at))
		}
	}
	return strings.to_string(b)
}

// The procedure at an address of a program that was built last, and how far into it that is.
program_name_at :: proc(program: string, address: u64) -> (text: string, ok: bool) {
	bytes, err := os.read_entire_file(symbols_path(program), context.allocator)
	if err != nil {
		return
	}
	table := symbols.open(bytes) or_return
	buffer: [symbols.NAME_BYTES]u8
	name, into := symbols.find(table, address - symbols.PROGRAM_BASE if address >= symbols.PROGRAM_BASE else address, &buffer) or_return
	return fmt.aprintf("%s + 0x%x", name, into), true
}
