package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "lib:symbols"

// Whatever names a table was made of, every address in the code finds the last one that begins at or before it.
@(test)
symbols_find_what_was_there :: proc(t: ^testing.T) {
	Entry :: struct {
		name: string,
		at:   u32,
	}
	dice: Dice
	parts := []string{"page::", "html::", "[tree.odin]::", "insert", "insert_all", "x", strings.repeat("long", 60, context.temp_allocator)}
	for round in 0 ..< 200 {
		entries: [dynamic]Entry
		entries.allocator = context.temp_allocator
		at := u32(0x1000)
		for i in 0 ..< roll(&dice, 60) {
			name := fmt.tprintf("%s%s%d", parts[roll(&dice, len(parts))], parts[roll(&dice, len(parts))], i)
			append(&entries, Entry{name, at})
			at += u32(roll(&dice, 1 << uint(roll(&dice, 24)))) // sometimes none: two names for one place
		}
		end := at + 100
		bytes := make([]u8, symbols.HEADER_BYTES + (len(entries) + 1) * symbols.ENTRY_BYTES, context.temp_allocator)
		w: symbols.Writer
		symbols.begin(&w, bytes, end)
		for e in entries {
			testing.expect(t, symbols.add(&w, e.name, e.at))
		}
		table, ok := symbols.open(bytes[:w.count])
		testing.expect(t, ok)
		buffer: [symbols.NAME_BYTES]u8
		for _ in 0 ..< 40 {
			address := u32(roll(&dice, int(end) + 50))
			want := -1
			for e, i in entries {
				want = i if e.at <= address else want
			}
			name, into, found := symbols.find(table, u64(address), &buffer)
			testing.expect_value(t, found, want >= 0 && address < end)
			if found {
				testing.expect_value(t, name, entries[want].name[:min(len(entries[want].name), symbols.NAME_BYTES)])
				testing.expect_value(t, into, address - entries[want].at)
			}
		}
		// Damaged, it may say anything, but it ends and stays within its bounds.
		for _ in 0 ..< 40 {
			damage(&dice, bytes[:w.count])
			if broken, opens := symbols.open(bytes[:roll(&dice, w.count + 1)]); opens {
				symbols.find(broken, u64(roll(&dice, 1 << 30)), &buffer)
			}
		}
		if round % 20 == 0 {
			free_all(context.temp_allocator)
		}
	}
}

@(test)
symbols_read_crashes :: proc(t: ^testing.T) {
	log := `[   1.002] [INFO] Task wm: started
[  12.345] [WARN] #PF Page Fault at RIP=0x0000400000001234 CR2=0x0000000000000008 ERR=0x0000000000000004 RSP=0x0000400000200000
[  12.345] [INFO] something of another core
[  12.346] [WARN]   called from 0x0000400000005678 0x0000400000009abc
[  12.346] [WARN] Task browse: ended by the processor
[  13.000] [WARN] #UD Invalid Opcode at RIP=0x0000400000001000 CR2=0x0000000000000000 ERR=0x0000000000000000 RSP=0x0000400000200000
[  13.000] [WARN] Task doc: ended by the processor
[  14.000] [WARN] Task late: ended by the processor
[  15.000] [WARN] #UD Invalid Opcode at RIP=0x00`
	rest := log
	c, ok := symbols.crash_next(&rest)
	testing.expect(t, ok && c.program == "browse" && c.count == 3 && c.at[0] == 0x4000_0000_1234 && c.at[1] == 0x4000_0000_5678 && c.at[2] == 0x4000_0000_9abc)
	testing.expect_value(t, c.reason, "[  12.345] [WARN] #PF Page Fault")
	c, ok = symbols.crash_next(&rest)
	testing.expect(t, ok && c.program == "doc" && c.count == 1)
	_, ok = symbols.crash_next(&rest) // that line alone says nothing about where
	testing.expect(t, !ok)

	dice: Dice
	bytes := transmute([]u8)strings.clone(log, context.temp_allocator)
	for _ in 0 ..< 2000 {
		damage(&dice, bytes)
		rest = string(bytes[:roll(&dice, len(bytes) + 1)])
		for crash in symbols.crash_next(&rest) {
			testing.expect(t, crash.count > 0 && crash.count <= symbols.ADDRESSES_MOST)
		}
	}
}
