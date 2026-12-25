package tests

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "lib:tar"
import "lib:zip"

// Archives come from strangers: what leads out, lies about its size or breaks off must never be handed out as good.

@(private="file")
Tar_Source :: struct {
	rest: []u8,
	most: int,
}

// A header as https://pubs.opengroup.org/onlinepubs/9699919799/utilities/pax.html describes it, made without lib:tar
@(private="file")
tar_head :: proc(name: string, size: int, type: u8 = '0', prefix := "", magic := "ustar\x0000", link := "", size_text := "") -> string {
	h := make([]u8, 512, context.temp_allocator)
	copy(h, name)
	copy(h[100:], "0000644\x000000000\x000000000\x00")
	copy(h[124:], size_text if size_text != "" else fmt.tprintf("%011o\x00", size))
	copy(h[136:], "14371573400\x00") // 1700067072
	copy(h[148:], "        ")
	h[156] = type
	copy(h[157:], link)
	copy(h[257:], magic)
	copy(h[345:], prefix)
	sum := 0
	for b in h {
		sum += int(b)
	}
	copy(h[148:], fmt.tprintf("%06o\x00 ", sum))
	return string(h)
}

@(private="file")
tar_data :: proc(text: string) -> string {
	return strings.concatenate({text, strings.repeat("\x00", (512 - len(text) % 512) % 512, context.temp_allocator)}, context.temp_allocator)
}

@(private="file")
tar_record :: proc(key, value: string) -> string {
	for length in len(key) + len(value) + 4 ..= len(key) + len(value) + 9 {
		if text := fmt.tprintf("%d %s=%s\n", length, key, value); len(text) == length {
			return text
		}
	}
	return ""
}

// What is in it, one line for each: its kind, name, size, the date and the text
@(private="file")
untar :: proc(data: string, most := 100) -> (text: string, error: tar.Error) {
	r := new(tar.Reader, context.temp_allocator)
	s := Tar_Source{transmute([]u8)data, most}
	tar.read_begin(r, proc "contextless" (user_ptr: rawptr) -> []u8 {
		s := (^Tar_Source)(user_ptr)
		part := s.rest[:min(s.most, len(s.rest))]
		s.rest = s.rest[len(part):]
		return part
	}, &s)
	b := strings.builder_make(context.temp_allocator)
	for e in tar.entry_next(r) {
		if zip.name_check(e.name) != .None {
			strings.write_string(&b, "LEADS OUT ")
		}
		fmt.sbprintf(&b, "%v %s %d ", e.kind, e.name, e.size)
		for part in tar.data_next(r) {
			strings.write_bytes(&b, part)
		}
		strings.write_byte(&b, ';')
	}
	return strings.to_string(b), r.error
}

@(test)
tar_reads_all_kinds :: proc(t: ^testing.T) {
	end := strings.repeat("\x00", 1024, context.temp_allocator)
	long := strings.concatenate({strings.repeat("a", 90, context.temp_allocator), "/", strings.repeat("b", 90, context.temp_allocator)}, context.temp_allocator)
	path := tar_record("path", long)
	size := tar_record("size", "5")
	Case :: struct {
		name, data, text: string,
		error:            tar.Error,
	}
	old :: "\x00\x00\x00\x00\x00\x00\x00\x00"
	gnu :: "ustar  \x00"
	cases := []Case {
		{"a file", tar_head("a.txt", 5), "File a.txt 5 ;", .Cut_Off},
		{"nothing", end, "", .None},
		{"one block at the end", end[:512], "", .None},
		{"no archive", strings.repeat("text", 300, context.temp_allocator), "", .Not_Tar},
		{"empty", "", "", .Not_Tar},
	}
	good := [][2]string {
		{strings.concatenate({tar_head("a.txt", 5), tar_data("hello")}, context.temp_allocator), "File a.txt 5 hello;"},
		{tar_head("a", 0, '5'), "Folder a 0 ;"},
		{tar_head("a/", 0, 0, magic = old), "Folder a 0 ;"}, // before POSIX
		{tar_head("./", 0, '5'), ""}, // all of it
		{strings.concatenate({tar_head("./a/b", 1), tar_data("x")}, context.temp_allocator), "File a/b 1 x;"},
		{tar_head("b", 0, '0', prefix = "a/long/way"), "File a/long/way/b 0 ;"},
		{tar_head("b", 0, '0', prefix = "junk", magic = gnu), "File b 0 ;"}, // GNU has something else there
		{tar_head("l", 0, '2', link = "../../etc/passwd"), "Link l 0 ;"},
		{tar_head("l", 0, '1', link = "/etc/passwd"), "Link l 0 ;"},
		{tar_head("null", 0, '3'), "Other null 0 ;"},
		{strings.concatenate({tar_head("x", len(path), 'x'), tar_data(path), tar_head("short", 0)}, context.temp_allocator), fmt.tprintf("File %s 0 ;", long)},
		{strings.concatenate({tar_head("././@LongLink", len(long) + 1, 'L', magic = gnu), tar_data(strings.concatenate({long, "\x00"}, context.temp_allocator)), tar_head("short", 0, magic = gnu)}, context.temp_allocator), fmt.tprintf("File %s 0 ;", long)},
		{strings.concatenate({tar_head("x", len(size), 'x'), tar_data(size), tar_head("a", 0), tar_data("hello")}, context.temp_allocator), "File a 5 hello;"},
		{strings.concatenate({tar_head("g", len(tar_record("comment", "1a2b")), 'g'), tar_data(tar_record("comment", "1a2b")), tar_head("a", 0)}, context.temp_allocator), "File a 0 ;"}, // as from git
		{strings.concatenate({tar_head("a", 0, size_text = "\x80\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02"), tar_data("hi")}, context.temp_allocator), "File a 2 hi;"},
	}
	for c in good {
		for most in ([]int{1, 511, 10000}) {
			text, error := untar(strings.concatenate({c[0], end}, context.temp_allocator), most)
			testing.expectf(t, text == c[1] && error == .None, "%s: got %s, %v", c[1], text, error)
		}
		_, error := untar(c[0]) // nothing says that this is the end
		testing.expect_value(t, error, tar.Error.Cut_Off)
	}
	for c in cases {
		text, error := untar(c.data)
		testing.expectf(t, text == c.text && error == c.error, "%s: got %s, %v", c.name, text, error)
	}
}

@(test)
tar_refuses_what_lies :: proc(t: ^testing.T) {
	end := strings.repeat("\x00", 1024, context.temp_allocator)
	with :: proc(record: string, then: string, type: u8 = 'x') -> string {
		return strings.concatenate({tar_head("x", len(record), type), tar_data(record), then}, context.temp_allocator)
	}
	Case :: struct {
		data:  string,
		error: tar.Error,
	}
	for c in ([]Case {
		{tar_head("/etc/passwd", 0), .Name_Leads_Out},
		{tar_head("../a", 0), .Name_Leads_Out},
		{tar_head("a/../../b", 0), .Name_Leads_Out},
		{tar_head("./../a", 0), .Name_Leads_Out},
		{tar_head(".//a/..", 0), .Name_Leads_Out},
		{tar_head("..", 0, '5'), .Name_Leads_Out},
		{tar_head("", 0), .Name_Leads_Out},
		{tar_head("../l", 0, '2', link = "a"), .Name_Leads_Out}, // even if it is left out
		{tar_head("b", 0, prefix = "../a"), .Name_Leads_Out},
		{tar_head("b", 0, prefix = "/a"), .Name_Leads_Out},
		{with(tar_record("path", "../../a"), tar_head("a", 0)), .Name_Leads_Out},
		{with("../../a\x00", tar_head("a", 0), 'L'), .Name_Leads_Out},
		{tar_head("1:/a", 0), .Name_Sign},
		{tar_head("..\\a", 0), .Name_Sign},
		{tar_head("a\x1B[2J", 0), .Name_Sign},
		{tar_head("a\xFF", 0), .Name_Sign},
		{with(tar_record("path", strings.repeat("a/", 600, context.temp_allocator)), tar_head("a", 0)), .Name_Too_Long},
		{with(tar_record("path", strings.repeat("a", 256, context.temp_allocator)), tar_head("a", 0)), .Name_Too_Long},
		{tar_head("a", 1 << 32), .Cut_Off}, // more than there is
		{with(tar_record("size", "99999999999999999999"), tar_head("a", 0)), .Damaged},
		{with(tar_record("size", "18446744073709551615"), tar_head("a", 0)), .Damaged},
		{with(tar_record("size", "100000000000000000"), tar_head("a", 0)), .Cut_Off},
		{tar_head("a", 0, size_text = "\x80\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF"), .Not_Tar},
		{tar_head("a", 0, size_text = "\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF"), .Not_Tar}, // -1
		{tar_head("a", 512, '5'), .Damaged}, // a folder with data
		{tar_head("a", 0, 'S', magic = "ustar  \x00"), .Sparse},
		{with(tar_record("GNU.sparse.major", "1"), tar_head("a", 0)), .Sparse},
		{with(tar_record("path", "a"), tar_head("b", 0), 'g'), .Unknown_Records}, // for all that follow
		{with("99 path=a\n", tar_head("a", 0)), .Damaged},
		{with("5 path=a\n", tar_head("a", 0)), .Damaged},
		{with("path=a\n", tar_head("a", 0)), .Damaged},
		{tar_head("x", 1 << 20, 'x'), .Records_Too_Long},
	}) {
		text, error := untar(strings.concatenate({c.data, end}, context.temp_allocator))
		testing.expectf(t, text == "" && error == c.error || c.error == .Cut_Off && error == .Cut_Off, "%q: got %q, %v and not %v", c.data[:100], text, error, c.error)
	}
}

@(test)
tar_gives_back_what_it_wrote :: proc(t: ^testing.T) {
	long := strings.repeat("folder/", 60, context.temp_allocator)
	entries := []tar.Entry {
		{name = "a.txt", size = 3, modified = 1_700_000_000},
		{name = "f", kind = .Folder},
		{name = strings.repeat("n", 100, context.temp_allocator), size = 512},
		{name = strings.repeat("n", 100, context.temp_allocator), kind = .Folder}, // the slash is one too many
		{name = strings.concatenate({long, "\u00E9"}, context.temp_allocator), size = 513},
		{name = strings.concatenate({long, "b"}, context.temp_allocator), kind = .Folder},
	}
	b := strings.builder_make(context.temp_allocator)
	want := strings.builder_make(context.temp_allocator)
	for e in entries {
		room: [tar.HEAD_BYTES_MOST]u8
		strings.write_bytes(&b, tar.head_make(&room, e))
		text := strings.repeat("x", int(e.size), context.temp_allocator)
		strings.write_string(&b, tar_data(text))
		testing.expect(t, tar.padding(e.size) == len(tar_data(text)) - len(text))
		fmt.sbprintf(&want, "%v %s %d %s;", e.kind, e.name, e.size, text)
	}
	strings.write_string(&b, strings.repeat("\x00", tar.END_BYTES, context.temp_allocator))
	text, error := untar(strings.to_string(b))
	testing.expect(t, error == .None && text == strings.to_string(want))
	room: [tar.HEAD_BYTES_MOST]u8
	testing.expect(t, tar.head_make(&room, {name = "a", size = tar.SIZE_MOST + 1}) == nil)

	// Damage: no name of what comes may lead out, whatever was changed.
	good := strings.clone(strings.to_string(b))
	defer delete(good)
	dice: Dice
	for _ in 0 ..< 2000 {
		bad := slice.clone(transmute([]u8)good)
		defer delete(bad)
		damage(&dice, bad)
		read, _ := untar(string(bad), 1000)
		testing.expect(t, !strings.contains(read, "LEADS OUT"))
		free_all(context.temp_allocator)
	}
	for length := 0; length < len(good) - 1024; length += 97 {
		_, error = untar(good[:length], 5000)
		testing.expectf(t, error == .Cut_Off || length < 512 && error == .Not_Tar, "%d bytes: %v", length, error)
	}
}
