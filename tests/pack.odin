package tests

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "lib:brotli"
import "lib:inflate"
import "lib:zip"

// Archives and compressed data

Pile :: struct {
	bytes: [1 << 17]u8,
	used:  int,
}

pile_put :: proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool {
	p := (^Pile)(user_ptr)
	count := copy(p.bytes[p.used:], bytes)
	p.used += count
	return count == len(bytes)
}

pile_read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> bool {
	p := (^Pile)(user_ptr)
	return offset <= u64(p.used) && copy(into, p.bytes[offset:p.used]) == len(into)
}

// What was packed with BrotliStream of .NET, at its best
lines_text :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 60 {
		fmt.sbprintf(&b, "Line %d of the government: information about the world, and the %d people in it.\n", i, 7 * i)
	}
	return strings.to_string(b)
}

LINES_BROTLI :: `
	1b1c13908cd31577e22b6c52aa2d45f4007ac52ba390b515ccdee8f0fff4f7ec01e0c09a69c38567964410499c3541f0c13e38e16828c54196e8f9f733f04f
	bd7cc6fb5fd723f532e9b3def7fffcffa119cc31fc0a639404f25c93544ca789669ed94c9bcbd66f50f414c21ec35e1bf50179afc9dfa880ba4135fbd0361b
	5d4a8758ed52d883d831523794f7a2f404752fd5ec43dbd7e62e593aa46a94c21ec4a6915a50de8bd20eea0ed5ec43dbdde87274c8d55b0a7b10fb6c74ad82
	f25e94465037a9661fda56a34beb50aa530a7b10bb8dd403e5bd28bd41dd4735fbcc5ebb1add2d08`

unbrotli :: proc(input: []u8, limit := 1 << 16) -> (text: string, error: brotli.Error) {
	d := new(brotli.Decoder, context.temp_allocator)
	brotli.decode_begin(d, input, make([]u8, brotli.RING_LEAST, context.temp_allocator), limit)
	out := make([dynamic]u8, context.temp_allocator)
	for chunk in brotli.decode_next(d) {
		append(&out, ..chunk)
	}
	return string(out[:]), d.error
}

@(test)
brotli_unpacks :: proc(t: ^testing.T) {
	text, error := unbrotli(unhex(LINES_BROTLI))
	testing.expect_value(t, error, brotli.Error.None)
	testing.expect(t, text == lines_text())
	text, error = unbrotli({6}) // nothing at all
	testing.expect(t, error == .None && text == "")
}

@(test)
brotli_survives_damage :: proc(t: ^testing.T) {
	good := unhex(LINES_BROTLI)
	for length in 0 ..< len(good) - 1 {
		_, error := unbrotli(good[:length])
		testing.expectf(t, error == .Truncated, "%d bytes: %v", length, error)
	}
	_, error := unbrotli(good, 1000)
	testing.expect_value(t, error, brotli.Error.Too_Long)
	dice: Dice
	for _ in 0 ..< 500 {
		bad := slice.clone(good)
		defer delete(bad)
		damage(&dice, bad)
		text, _ := unbrotli(bad)
		testing.expect(t, len(text) <= 1 << 16)
		free_all(context.temp_allocator)
	}
}

ZIP_NAMES := []string{"whole.txt", "folder", "folder/parts.txt", "noise"}

zip_make :: proc(t: ^testing.T, p: ^Pile) -> (files: [4][]u8) {
	dice: Dice
	files = {transmute([]u8)lines_text(), nil, transmute([]u8)lines_text()[:3000], roll_bytes(&dice, 500)}
	w := new(zip.Writer, context.temp_allocator)
	list, room := make([]u8, 4096, context.temp_allocator), make([]u8, 8192, context.temp_allocator)
	zip.write_begin(w, pile_put, p, list)
	zip.write_whole(w, ZIP_NAMES[0], 0, files[0], room)
	zip.write_folder(w, ZIP_NAMES[1], 0)
	zip.write_file(w, ZIP_NAMES[2], 1_700_000_000)
	zip.write_data(w, files[2][:1])
	zip.write_data(w, files[2][1:])
	zip.write_file_end(w)
	zip.write_whole(w, ZIP_NAMES[3], 0, files[3], room)
	testing.expect_value(t, zip.write_end(w), zip.Write_Error.None)
	return
}

@(test)
zip_gives_back_what_it_wrote :: proc(t: ^testing.T) {
	p, out := new(Pile, context.temp_allocator), new(Pile, context.temp_allocator)
	files := zip_make(t, p)
	testing.expect(t, p.used < len(files[0]) + len(files[2])) // the lines are packed
	a, d := new(zip.Archive, context.temp_allocator), new(inflate.Decoder, context.temp_allocator)
	_, error := zip.open(a, u64(p.used), pile_read, p, make([]u8, zip.ROOM_LEAST, context.temp_allocator))
	testing.expect_value(t, error, zip.Error.None)
	testing.expect_value(t, a.entries, len(files))
	at := 0
	for name, i in ZIP_NAMES {
		e: zip.Entry
		e, error = zip.entry_next(a, &at)
		testing.expect_value(t, error, zip.Error.None)
		testing.expect_value(t, e.name, name)
		testing.expect_value(t, e.is_folder, files[i] == nil)
		out.used = 0
		testing.expect_value(t, zip.entry_unpack(a, &e, d, pile_put, out), zip.Error.None)
		testing.expectf(t, slice.equal(out.bytes[:out.used], files[i]), "%s", name)
	}
}

// Data that is said to be good is what was packed, wherever a byte has changed.
@(test)
zip_notices_damage :: proc(t: ^testing.T) {
	p, out := new(Pile), new(Pile)
	a, d := new(zip.Archive), new(inflate.Decoder)
	room := make([]u8, zip.ROOM_LEAST)
	defer {
		free(p)
		free(out)
		free(a)
		free(d)
		delete(room)
	}
	files := zip_make(t, p)
	for at in 0 ..< p.used {
		p.bytes[at] ~= 0x24
		if _, error := zip.open(a, u64(p.used), pile_read, p, room); error == .None {
			next := 0
			for i in 0 ..< a.entries {
				e := zip.entry_next(a, &next) or_break
				out.used = 0
				if zip.entry_unpack(a, &e, d, pile_put, out) == .None && a.entries == len(files) && e.name == ZIP_NAMES[i] {
					testing.expectf(t, slice.equal(out.bytes[:out.used], files[i]), "byte %d, %s", at, e.name)
				}
			}
		}
		p.bytes[at] ~= 0x24
	}
	for length in 0 ..< p.used {
		_, error := zip.open(a, u64(length), pile_read, p, room)
		testing.expectf(t, error != .None, "%d bytes of it", length)
	}
}

@(test)
zip_names_lead_down :: proc(t: ^testing.T) {
	for name in ([]string{"a", "a/b.txt", "...", "a..b/c", "\u00E9"}) {
		testing.expectf(t, zip.name_check(name) == .None, "%q", name)
	}
	for name in ([]string{"", "/a", "../a", "a/../b", "a/..", ".", "a//b", "a/./b", "1:/a", "a\\b", "a\x00", "a\xFF", "a\nb"}) {
		testing.expectf(t, zip.name_check(name) != .None, "%q", name)
	}
}
