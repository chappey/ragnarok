#+vet !unused-procedures
package lib_pdf

import "base:intrinsics"
import "lib:strconv"

/*
What any new file is made of: objects one after the other, each with a number, and at the end the table that says where they
are. 7.5. It goes out as it is made, so of the file only that table is in memory.
*/

Output :: struct {
	write:     proc "contextless" (user_ptr: rawptr, bytes: []u8) -> bool, // takes the next bytes. False ends the writing
	user_ptr:  rawptr,
	is_failed: bool, // from then on nothing is written
	at:        u64, // bytes so far
	count:     u32, // numbers that are given away
	offsets:   []u32, // by number. 0 is no object, and one that was never written has 0
}

OUT_HEAD_VERSION :: 5 // where the version is, for those who know it only at the end

// `version` is one such as 1.7. The first `reserved` numbers are for the caller.
out_begin :: proc "contextless" (o: ^Output, offsets: []u32, version: string, reserved: u32) {
	o.offsets, o.is_failed, o.at, o.count = offsets, false, 0, reserved
	for &offset in o.offsets[:reserved + 1] {
		offset = 0
	}
	out_text(o, "%PDF-") // 7.5.2
	out_text(o, version)
	out_text(o, "\n%\xE2\xE3\xCF\xD3\n")
}

// A number for an object that comes later, or 0 if there is no room for more.
out_new :: proc "contextless" (o: ^Output) -> u32 {
	if int(o.count) + 1 >= len(o.offsets) {
		return 0
	}
	o.count += 1
	o.offsets[o.count] = 0
	return o.count
}

out_object :: proc "contextless" (o: ^Output, number: u32) {
	if o.at > u64(max(u32)) {
		o.is_failed = true
		return
	}
	o.offsets[number] = u32(o.at)
	out_number(o, u64(number))
	out_text(o, " 0 obj\n")
}

out_object_end :: proc "contextless" (o: ^Output) {
	out_text(o, "\nendobj\n")
}

// The tables behind all objects, 7.5.4 and 7.5.5. `info` may be 0, for none.
out_end :: proc "contextless" (o: ^Output, catalog, info: u32) {
	table := o.at
	out_text(o, "xref\n0 ")
	out_number(o, u64(o.count) + 1)
	out_text(o, "\n0000000000 65535 f \n") // each line has 20 bytes
	for offset in o.offsets[1:][:o.count] {
		line := [20]u8{0 ..< 20 = '0'}
		n := offset
		for i := 9; n > 0; i -= 1 {
			line[i] = '0' + u8(n % 10)
			n /= 10
		}
		copy(line[10:], " 00000 n \n" if offset != 0 else " 65535 f \n")
		out_text(o, string(line[:]))
	}
	out_text(o, "trailer\n<</Size ")
	out_number(o, u64(o.count) + 1)
	out_text(o, "/Root ")
	out_reference(o, catalog)
	if info != 0 {
		out_text(o, "/Info ")
		out_reference(o, info)
	}
	out_text(o, ">>\nstartxref\n")
	out_number(o, table)
	out_text(o, "\n%%EOF\n")
}

// -- Pieces of an object, 7.3 --

out_reference :: proc "contextless" (o: ^Output, number: u32) {
	out_number(o, u64(number))
	out_text(o, " 0 R")
}

// With a blank in front of it
out_real :: proc "contextless" (o: ^Output, value: f64) {
	buffer: [REAL_BYTES]u8
	out_text(o, real_write(&buffer, value))
}

out_number :: proc "contextless" (o: ^Output, value: u64) {
	digits: [20]u8
	out_text(o, strconv.format_u64(&digits, value))
}

out_text :: proc "contextless" (o: ^Output, text: string) {
	out_bytes(o, transmute([]u8)text)
}

out_bytes :: proc "contextless" (o: ^Output, bytes: []u8) {
	if !o.is_failed {
		o.is_failed = !o.write(o.user_ptr, bytes)
		o.at += u64(len(bytes))
	}
}

REAL_BYTES :: 2 + 20 + 7

// Up to 6 digits behind the point, as no exponent is allowed. 7.3.3
real_write :: proc "contextless" (buffer: ^[REAL_BYTES]u8, value: f64) -> string {
	count := copy(buffer[:], " -" if value < 0 else " ")
	millionths := u64(min(abs(value), 1e12) * 1e6 + 0.5)
	digits: [20]u8
	count += copy(buffer[count:], strconv.format_u64(&digits, millionths / 1_000_000))
	if rest := millionths % 1_000_000; rest != 0 {
		buffer[count] = '.'
		for unit := u64(100_000); rest > 0; unit /= 10 {
			count += 1
			buffer[count] = '0' + u8(rest / unit)
			rest %= unit
		}
		count += 1
	}
	return string(buffer[:count])
}
