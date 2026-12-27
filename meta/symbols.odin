package meta

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "../userspace/lib/symbols"

/*
The names of the procedures of each program and of the kernel, for `crash` on the machine and `addr` here. They come from
the object file, as a release has them nowhere else. What the compiler has put into its caller has no name of its own any
more. Services 92
*/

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
