package tests

import "core:fmt"
import "core:strings"
import "core:testing"
import "../userspace/programs/backup"

// A list of a backup. The digest is made here, by the library that crypto.odin tests, so a forged list has the right one.
bk_list :: proc(entries: string, files, bytes: int, run := "7", missed := "missed 0\n", header := backup.HEADER) -> string {
	text := fmt.tprintf("%srun %s\ndate 1800000000\nfiles %d\nbytes %d\n%sfolder 1:/my files\n%s", header, run, files, bytes, missed, entries)
	digits: [64]u8
	return fmt.tprintf("%send %s\n", text, backup.digest_text(&digits, backup.digest_of(text)))
}

@(test)
backup_lists_come_back :: proc(t: ^testing.T) {
	lines := []backup.Line {
		{is_folder = true, modified = 1_700_000_000, path = "a folder"},
		{digest = unhex_32("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"), size = 12, modified = 0, read = 1_800_000_000, path = "a folder/ two  blanks "},
		{size = 1 << 40, modified = 1, read = 2, path = "naïve ᚱ.txt"},
		{path = "end"},
		{missed = .Changing, path = "a folder/ two  blanks "},
		{missed = .Name, path = "no name"},
	}
	entries := ""
	for line in lines {
		into: [backup.LINE_BYTES]u8
		entries = fmt.tprintf("%s%s", entries, backup.line_text(&into, line))
	}
	text := bk_list(entries, 3, 1 << 40 + 12, missed = "missed 3\n")
	l, ok := backup.list_read(text)
	testing.expect(t, ok && l.run == 7 && l.date == 1_800_000_000 && l.files == 3 && l.bytes == 1 << 40 + 12 && l.missed == 3 && l.folder == "1:/my files")
	rest := l.entries
	for want in lines {
		line, there := backup.line_next(&rest)
		testing.expect(t, there)
		testing.expect_value(t, line, want)
	}
	_, more := backup.line_next(&rest)
	testing.expect(t, !more)

	// No byte of it can be another one, and no part can be missing.
	bytes := transmute([]u8)strings.clone(text, context.temp_allocator)
	for &b in bytes {
		b ~= 1
		_, ok = backup.list_read(string(bytes))
		testing.expect(t, !ok)
		b ~= 1
	}
	for end in 0 ..< len(text) {
		_, ok = backup.list_read(text[:end])
		testing.expect(t, !ok)
	}
	free_all(context.temp_allocator)
}

// What a run could not save is known, or known to be more, or, in lists of the first format, not known at all. Nothing of
// that may pass for a complete run.
@(test)
backup_lists_say_what_is_missing :: proc(t: ^testing.T) {
	Case :: struct {
		header, missed: string,
		ok, is_old, is_cut, lacks: bool,
		count: u64,
	}
	for c in ([]Case {
		{backup.HEADER, "missed 0\n", true, false, false, false, 0},
		{backup.HEADER, "missed 5\n", true, false, false, true, 5},
		{backup.HEADER, "missed 0 and more\n", true, false, true, true, 0},
		{backup.HEADER, "missed 5 and more\n", true, false, true, true, 5},
		{backup.HEADER_OLD, "", true, true, false, true, 0},
		{header = backup.HEADER, missed = ""},
		{header = backup.HEADER, missed = "missed \n"},
		{header = backup.HEADER, missed = "missed  and more\n"},
		{header = backup.HEADER, missed = "missed 5 and\n"},
		{header = backup.HEADER_OLD, missed = "missed 0\n"},
	}) {
		l, ok := backup.list_read(bk_list("", 0, 0, missed = c.missed, header = c.header))
		into: [128]u8
		testing.expectf(t, ok == c.ok, "%q", c.missed)
		if ok {
			testing.expectf(t, l.is_old == c.is_old && l.is_cut == c.is_cut && l.missed == c.count && (backup.lack_text(into[:], l) != "") == c.lacks, "%q: %v", c.missed, l)
		}
	}
	free_all(context.temp_allocator)
}

// A digest proves nothing about who made a list, so what it says is not trusted: no path leads out of the folder that
// files are restored to.
@(test)
backup_lists_cannot_lead_out :: proc(t: ^testing.T) {
	file :: proc(path: string, number := "1") -> string {
		return fmt.tprintf("file %s 0 %s 1 %s\n", strings.repeat("0", 64, context.temp_allocator), number, path)
	}
	_, good := backup.list_read(bk_list(file("a/b"), 1, 0))
	testing.expect(t, good)
	long := strings.repeat("x", backup.PATH_MOST, context.temp_allocator)
	_, good = backup.list_read(bk_list(file(long), 1, 0))
	testing.expect(t, good)
	for path in ([]string{"", "..", "../a", "a/../../b", "a/..", ".", "./a", "/a", "a//b", "a/", "a\tb", "a\x00b", fmt.tprintf("%sx", long)}) {
		_, ok := backup.list_read(bk_list(file(path), 1, 0))
		testing.expectf(t, !ok, "%q", path)
		_, ok = backup.list_read(bk_list(fmt.tprintf("folder 1 %s\n", path), 0, 0))
		testing.expectf(t, !ok, "%q", path)
	}
	for text in ([]string {
		bk_list(file("a"), 2, 0), bk_list(file("a"), 1, 5), bk_list(file("a"), 1, 0, "0"), bk_list(file("a"), 1, 0, ""), bk_list(file("a"), 1, 0, "-1"),
		bk_list(file("a", "9223372036854775808"), 1, 0), bk_list("file 00 0 1 1 a\n", 1, 0), bk_list("link a b\n", 0, 0), bk_list("missing name a\n", 0, 0), bk_list("missing no a\n", 0, 0, missed = "missed 1\n"), bk_list("missing name ../a\n", 0, 0, missed = "missed 1\n"), bk_list("folder 1 a", 0, 0),
	}) {
		_, ok := backup.list_read(text)
		testing.expectf(t, !ok, "%q", text)
	}
	free_all(context.temp_allocator)
}

// What size and date tell of a file that has a copy. No date says that it is the same, and none that is missing or was
// changed by the disk with the copy says that it is another one, or it would be copied at every run.
@(test)
backup_knows_what_dates_say :: proc(t: ^testing.T) {
	NOW :: 1_800_000_000
	same := backup.Entry{size = 5, source_size = 5, modified = 1_700_000_001, source_modified = 1_700_000_001, read = NOW, is_listed = true, has_digest = true}
	Case :: struct {
		copies, looks: bool,
		change: proc(e: ^backup.Entry),
	}
	for c, i in ([]Case {
		{false, false, proc(e: ^backup.Entry) {}},
		{true, false, proc(e: ^backup.Entry) {e.source_size = 6}},
		{true, false, proc(e: ^backup.Entry) {e.source_modified += 1}},
		{false, true, proc(e: ^backup.Entry) {e.modified, e.source_modified = 0, 0}},
		{false, true, proc(e: ^backup.Entry) {e.source_modified = 0}},
		{true, false, proc(e: ^backup.Entry) {e.source_size, e.source_modified = 6, 0}},
		{true, false, proc(e: ^backup.Entry) {e.modified = 0}},
		{false, true, proc(e: ^backup.Entry) {e.modified, e.source_modified = NOW - 1, NOW - 1}},
		// By a run that was cut off, so the date is that of the copy
		{false, true, proc(e: ^backup.Entry) {e.is_listed, e.has_digest = false, false; e.modified -= 1}},
		{true, false, proc(e: ^backup.Entry) {e.is_listed, e.has_digest = false, false; e.modified -= 2}},
	}) {
		e := same
		c.change(&e)
		copies, looks := backup.file_compare(&e, false)
		testing.expectf(t, copies == c.copies && looks == c.looks, "%d: %v %v", i, copies, looks)
	}
	testing.expect(t, backup.date_is_kept(0, NOW) && backup.date_is_kept(NOW + 1, NOW) && !backup.date_is_kept(NOW, NOW - 2))
}