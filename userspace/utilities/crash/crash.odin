/*
What programs were doing when the processor ended them: the log of the kernel has only addresses, and this puts the names
of the procedures there. Services 92
Try: crash 1:/boot.prev.log
*/
package crash

import "lib:fmt"
import "lib:ipc"
import "lib:system/symbols"
import "lib:system/utility"

TABLE_BYTES_MOST :: 1 << 20 // our choice: the largest has some 100 KiB
LOG_BYTES_MOST   :: 1 << 20 // our choice: init ends a file at half of that

g_table: symbols.Table
g_table_of: [ipc.NAME_BYTES_MOST]u8 // whose it is
g_table_of_count: int
g_table_there: bool
g_memory: []u8

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	_, _, words := utility.open(start)
	program, by_program := utility.option("p")
	_, by_address := utility.option("a")
	if by_program != by_address {
		utility.fail("-p and -a belong together, as in: crash -p kernel -a 1a2b30")
	}
	g_memory = ipc.memory_new(TABLE_BYTES_MOST)[:TABLE_BYTES_MOST]
	if by_program {
		if len(words) > 0 {
			utility.fail("it reads a log, or says what is at addresses, but not both")
		}
		if !table_load(program.text) {
			utility.fail("this system has no names of ", program.text)
		}
		at := 0
		for word in utility.option_next("a", &at) {
			value, count := symbols.hex_read(word.text)
			if count != len(word.text) || count == 0 {
				utility.fail(word.text, " is not a hexadecimal address")
			}
			address_put(value)
		}
		utility.finish()
	}

	log: string
	if len(words) > 0 {
		bytes := ipc.memory_new(LOG_BYTES_MOST)[:LOG_BYTES_MOST]
		error := ipc.fs_call(words[0].files, .Open)
		count: int
		if error == .None {
			count, error = ipc.fs_load(words[0].files, bytes)
		}
		if error != .None {
			utility.fail(words[0].text, ": ", ipc.fs_error_text(error))
		}
		log = string(bytes[:count])
	} else {
		t := ipc.telemetry_map()
		if t == nil {
			utility.fail("it was not given the log of the kernel")
		}
		ipc.telemetry_refresh(t)
		log = string(t.log[:min(t.log_count, ipc.LOG_BYTES)])
	}
	found := false
	for c in symbols.crash_next(&log) {
		if found {
			utility.put("\n")
		}
		found = true
		utility.put(c.program)
		utility.put(": ")
		utility.put(c.reason)
		utility.put(" ")
		utility.put(c.details)
		utility.put("\n")
		table_load(c.program)
		for i in 0 ..< c.count {
			utility.put("  in " if i == 0 else "  called from ")
			address_put(c.at[i])
		}
	}
	if !found {
		utility.fail("the processor has ended no program, as far as this log goes back")
	}
	utility.finish()
}

// A name, and how far behind its beginning. Without one, the address.
address_put :: proc "contextless" (at: u64) {
	name_buffer: [symbols.NAME_BYTES]u8
	offset := at - symbols.PROGRAM_BASE if at >= symbols.PROGRAM_BASE else at
	if g_table_there {
		if name, into, ok := symbols.find(g_table, offset, &name_buffer); ok {
			utility.put(name)
			utility.put(" + ")
			hex_put(u64(into))
			return
		}
	}
	hex_put(at)
}

hex_put :: proc "contextless" (value: u64) {
	digits := "0123456789abcdef"
	text: [16]u8
	at, rest := len(text), value
	for {
		at -= 1
		text[at] = digits[rest & 15]
		rest >>= 4
		if rest == 0 {
			break
		}
	}
	utility.put("0x")
	utility.put(text[at:])
	utility.put("\n")
}

// The table of a program, if it is not the one that is there already.
table_load :: proc "contextless" (program: string) -> bool {
	if g_table_of_count > 0 && string(g_table_of[:g_table_of_count]) == program {
		return g_table_there
	}
	g_table_there = false
	g_table_of_count = copy(g_table_of[:], program)
	files := utility.g_looked[0]
	path: [ipc.NAME_BYTES_MOST + 8]u8
	if files == nil || len(program) > ipc.NAME_BYTES_MOST || !ipc.path_is_below(program) {
		return false
	}
	if ipc.fs_call(files, .Open, fmt.bprintf(path[:], "%s.sym", program)) != .None {
		return false
	}
	count, error := ipc.fs_load(files, g_memory)
	if error == .None {
		g_table, g_table_there = symbols.open(g_memory[:count])
	}
	return g_table_there
}
