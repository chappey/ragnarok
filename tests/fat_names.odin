package tests

import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:unicode"
import "core:unicode/utf16"
import "core:unicode/utf8"
import fat "lib:fat"
import "../userspace/lib/ipc"
import fat_service "../userspace/programs/fat"

// Names on a FAT32 volume, as others write them. Microsoft FAT 1.03, "FAT Long Directory Entries"

Fat_Names :: struct {
	disk:    ^Disk,
	entries: [dynamic]fat.Dir_Entry,
	files:   int,
}

g_fat: ^Disk // that the service reads

fat_names_make :: proc() -> (f: Fat_Names) {
	f.disk = disk_make()
	fat_service.s = new(ipc.Block_Channel)
	return
}

fat_names_delete :: proc(f: ^Fat_Names) {
	disk_delete(f.disk)
	delete(f.entries)
	free(fat_service.s)
	g_fat, fat_service.s, fat_service.g_move = nil, nil, ipc.block_move
}

// Adds a file with these names and a size of its own. No units: only the short one.
fat_name_add :: proc(f: ^Fat_Names, short: [11]u8, units: []u16, flags := u8(0)) {
	sum := u8(0)
	for c in short {
		sum = (sum >> 1 | sum << 7) + c
	}
	most := (len(units) + fat.LONG_UNITS - 1) / fat.LONG_UNITS
	for order := most; order > 0; order -= 1 {
		part: [fat.LONG_UNITS]u16
		for &unit, i in part {
			at := (order - 1) * fat.LONG_UNITS + i
			unit = units[at] if at < len(units) else 0 if at == len(units) else 0xFFFF
		}
		l := fat.Long_Entry{order = u8(order) | (fat.ORDER_LAST if order == most else 0), attributes = fat.ATTR_LONG_NAME, checksum = sum}
		l.name1, l.name2, l.name3 = (^[5]u16)(&part[0])^, (^[6]u16)(&part[5])^, (^[2]u16)(&part[11])^
		append(&f.entries, transmute(fat.Dir_Entry)l)
	}
	f.files += 1
	e := fat.Dir_Entry{name = short, size = u32(f.files)}
	e.unused[0] = flags
	append(&f.entries, e)
}

// Puts them into the root, and has a service look at the volume that knows nothing yet.
fat_names_begin :: proc(t: ^testing.T, f: ^Fat_Names, loc := #caller_location) {
	bytes := slice.to_bytes(f.entries[:])
	sectors := (len(bytes) + 32) / fat.SECTOR + 1
	table := slice.reinterpret([]u32, f.disk.bytes[FAT_RESERVED * fat.SECTOR:][:FAT_SECTORS * fat.SECTOR])
	root := f.disk.bytes[(FAT_RESERVED + 2 * FAT_SECTORS) * fat.SECTOR:][:sectors * fat.SECTOR]
	slice.fill(root, 0)
	copy(root, bytes)
	for i in 0 ..< sectors {
		table[2 + i] = u32(3 + i) if i + 1 < sectors else fat.ENTRY_MASK
	}
	g_fat = f.disk
	fat_service.g_move = proc "contextless" (op: ipc.Block_Op, first: u64, count: u32, at: int) -> bool {
		if op != .Read || first + u64(count) > FAT_TOTAL {
			return false
		}
		copy(fat_service.s.data.bytes[at:][:count * fat.SECTOR], g_fat.bytes[first * fat.SECTOR:])
		return true
	}
	mem.zero_item(fat_service.s)
	fat_service.s.block_size, fat_service.s.blocks = fat.SECTOR, FAT_TOTAL
	fat_service.g_table_kept = 0
	testing.expect(t, fat_service.volume_open(), loc = loc)
}

fat_names_list :: proc() -> []string {
	names := make([dynamic]string, context.temp_allocator)
	d := fat_service.Dir{file = {first = fat_service.g_volume.root, is_directory = true}}
	e := new(fat_service.Entry, context.temp_allocator)
	for fat_service.dir_next(&d, e) {
		append(&names, strings.clone(fat_service.entry_name(e), context.temp_allocator))
	}
	return names[:]
}

// The number of the file that a path leads to, or 0.
fat_name_open :: proc(path: string) -> int {
	return int(fat_service.g_dir.file.size) if fat_service.open(path) == .None else 0
}

units_of :: proc(text: string) -> []u16 {
	units := make([]u16, 2 * len(text), context.temp_allocator)
	return units[:utf16.encode_string(units, text)]
}

short_of :: proc(text: string) -> (short: [11]u8) {
	copy(short[:], text)
	return
}

@(test)
fat_names_are_as_they_are :: proc(t: ^testing.T) {
	f := fat_names_make()
	defer fat_names_delete(&f)
	han := strings.repeat("漢", 100, context.temp_allocator) // 300 bytes, more than a name can have here
	longest := strings.repeat("a", 255, context.temp_allocator)
	Case :: struct {
		short: string,
		units: []u16,
		shown: string,
	}
	cases := []Case {
		{"MLLER~1 DOC", units_of("Müller.docx"), "Müller.docx"},
		{"MLLER~2 DOC", units_of("Möller.docx"), "Möller.docx"},
		{"____~1  TXT", units_of("Привет мир.txt"), "Привет мир.txt"},
		{"____~2  TXT", units_of("漢字.txt"), "漢字.txt"},
		{"____~3  TXT", units_of("🎄 tree.txt"), "🎄 tree.txt"},
		{"____~4  TXT", units_of("🎅 tree.txt"), "🎅 tree.txt"},
		{"THIRTE~1   ", units_of("thirteen char"), "thirteen char"}, // one entry with no 0 at its end
		{"HALF~1     ", {'a', 0xD83C, 'b'}, "HALF~1"}, // half of a pair
		{"HALF~2     ", {'a', 0xD83D, 'b'}, "HALF~2"},
		{"SLASH~1    ", {'a', '/', 'b'}, "SLASH~1"},
		{"BELL~1     ", {'a', 7, 'b'}, "BELL~1"},
		{"DOTS~1     ", {'.', '.'}, "DOTS~1"},
		{"HAN~1   TXT", units_of(han), "HAN~1.TXT"},
		{"AAAAAA~1   ", units_of(longest), longest},
		{"PLAIN   TXT", nil, "PLAIN.TXT"},
		{"\x81BER    TXT", nil, "üBER.TXT"},
		{"\x9ABER    TXT", nil, "ÜBER.TXT"},
		{"\x05       TXT", nil, "σ.TXT"},
		{"NOEXT      ", nil, "NOEXT"},
	}
	for one in cases {
		fat_name_add(&f, short_of(one.short), one.units)
	}
	fat_name_add(&f, short_of("LOWER   TXT"), nil, fat_service.CASE_LOWER_STEM | fat_service.CASE_LOWER_EXTENSION)
	fat_name_add(&f, short_of("STEM    TXT"), nil, fat_service.CASE_LOWER_STEM)
	fat_names_begin(t, &f)
	names := fat_names_list()
	if !testing.expect_value(t, len(names), len(cases) + 2) {
		return
	}
	for one, i in cases {
		testing.expect_value(t, names[i], one.shown)
	}
	testing.expect_value(t, names[len(cases)], "lower.txt")
	testing.expect_value(t, names[len(cases) + 1], "stem.TXT")
	for name, i in names {
		testing.expectf(t, fat_name_open(name) == i + 1, "%s leads to file %d and not %d", name, fat_name_open(name), i + 1)
	}
	for one in ([]struct {path: string, file: int} {
		{"MÜLLER.DOCX", 1}, {"mller~2.doc", 2}, {"ПРИВЕТ МИР.TXT", 3}, {han, 13}, {"M?ller.docx", 0}, {"Mller.docx", 0},
		{"a\uFFFDb", 0}, {"?", 0}, {"..", 0}, {"Muller.docx", 0}, {strings.concatenate({longest, "a"}, context.temp_allocator), 0}, {"LOWER.TXT", 20},
	}) {
		testing.expectf(t, fat_name_open(one.path) == one.file, "%s leads to file %d and not %d", one.path, fat_name_open(one.path), one.file)
	}
	free_all(context.temp_allocator)
}

@(test)
fat_upper_case_is_that_of_unicode :: proc(t: ^testing.T) {
	letters := 0
	for c in u16(0) ..< 0xD800 {
		is_known := c < 0x180 || c >= 0x386 && c < 0x3CF || c >= 0x400 && c < 0x530
		up := fat_service.upper_of(c)
		if up != c {
			letters += 1
			testing.expectf(t, rune(up) == unicode.to_upper(rune(c)), "%x is %x here", c, up)
		} else if is_known && unicode.to_upper(rune(c)) != rune(c) {
			switch c {
			case 0xB5, 0x131, 0x17F, 0x3C2, 0x4CF: // of these two go to one, or it is another alphabet
			case: testing.expectf(t, false, "%x has no upper case here", c)
			}
		}
	}
	testing.expect(t, letters > 250)
}

// Whatever is on the disk, a name is one that a path can have.
@(test)
fat_names_take_no_harm :: proc(t: ^testing.T) {
	f := fat_names_make()
	defer fat_names_delete(&f)
	texts := []string{"Müller and others.txt", "漢字 🎄.txt", "a", "fourteen chars"}
	for i in 0 ..< 12 {
		short := short_of("NAME~1  TXT")
		short[5] = u8('A' + i)
		fat_name_add(&f, short, units_of(texts[i % 4]))
	}
	good := slice.clone(f.entries[:])
	defer delete(good)
	dice: Dice
	long := 0
	for round in 0 ..< 5000 {
		copy(f.entries[:], good)
		damage(&dice, slice.to_bytes(f.entries[:]))
		if round % 2 == 0 { // so that the long name still belongs to it
			for &e in f.entries {
				if e.attributes == fat.ATTR_LONG_NAME {
					l := (^fat.Long_Entry)(&e)
					name := l.name1
					name[roll(&dice, 5)] = u16(roll(&dice, 1 << 16))
					l.name1 = name
				}
			}
		}
		fat_names_begin(t, &f)
		for name in fat_names_list() {
			good := utf8.valid_string(name) && name != "" && name != "." && name != ".." && len(name) <= ipc.NAME_BYTES_MOST
			for c in name {
				good &&= c >= 0x20 && c != 0x7F && c != '/'
			}
			testing.expectf(t, good, "round %d: %q", round, name)
			testing.expectf(t, name == "?" || fat_service.open(name) == .None, "round %d: %q cannot be opened", round, name)
			long += int(strings.contains(name, "ller"))
		}
		free_all(context.temp_allocator)
	}
	testing.expect(t, long > 5000)
}