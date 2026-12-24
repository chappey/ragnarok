#+vet !unused-procedures
/*
Reads PDF files, ISO 32000-1:2008, whose section numbers are used all over this package. The caller owns the
bytes of the file, which stay as they are, and one block of memory for all else. The file is hostile. Services 55
*/
package lib_pdf

import "lib:draw"
import "lib:dsa"

BYTES_MOST        :: 1 << 32 - 1 // our choice: offsets have 32 bits
MEMORY_BYTES_GOOD :: 16 << 20 // our choice, for `open`: enough for any file with up to some 300,000 objects
MEMORY_BYTES_LEAST :: 4 << 20
OBJECTS_MOST      :: 1 << 20 // our choice, 8 MiB of entries
PAGES_MOST        :: 1 << 16 // our choice

Error :: enum u8 {
	None,
	Not_Pdf,
	Too_Large, // the file, or its table of objects for the memory there is
	Encrypted, // with a password, and the one that was given is not it
	Unknown_Encryption, // in another way than those of crypt.odin
	Damaged, // so much that not even its pages can be found
	No_Pages,
	No_Page, // with that number
	Too_Complex, // more work than anybody would wait for. What was done until then is there
	Stopped, // by whoever asked for it
	Full, // what the caller has room for. The same
}

error_text :: proc "contextless" (error: Error) -> string {
	switch error {
	case .None:        return ""
	case .Not_Pdf:     return "not a PDF file"
	case .Too_Large:   return "the file is too large"
	case .Encrypted:   return "the file is locked with a password"
	case .Unknown_Encryption: return "the file is encrypted in a way that cannot be read here"
	case .Damaged:     return "the file is damaged"
	case .No_Pages:    return "there are no pages in it"
	case .No_Page:     return "there is no such page"
	case .Too_Complex: return "it takes too much work"
	case .Stopped:     return "it was stopped"
	case .Full:        return "it is too long"
	}
	return "an unknown error"
}

/*
A file that is open: `open` fills it in, whatever it was before, and then it belongs to `bytes` and `memory`.
Nothing is global, so there can be several. None of its fields are for the caller.
*/
Document :: struct {
	bytes:       []u8,
	start:       int, // of the header. Offsets count from there
	version:     [2]u8, // digits
	arena:       dsa.Arena, // what stays, and above that what a call needs while it runs
	trailer:     Value,
	entries:     []Entry, // by the numbers of objects
	pages:       []Page,
	cache:       Cache,
	fonts:       Font_Cache,
	crypt:       Crypt,
	work:        int, // what is left of it for this call. See `charge`
	nesting:     int, // objects that are being looked up to find another
	is_rebuilt:  bool, // `entries` are from a search through the file, so there is nothing better
	is_building: bool,
	is_wrong:    bool, // an entry was, while the file was opened
}

Matrix :: draw.Mat2D // x' = a x + c y + e, y' = b x + d y + f. 8.3.3

MATRIX_ONE :: Matrix{1, 0, 0, 1, 0, 0}

matrix_concat :: proc "contextless" (first, then: Matrix) -> Matrix {
	return {
		first.a * then.a + first.b * then.c,
		first.a * then.b + first.b * then.d,
		first.c * then.a + first.d * then.c,
		first.c * then.b + first.d * then.d,
		first.e * then.a + first.f * then.c + then.e,
		first.e * then.b + first.f * then.d + then.f,
	}
}

matrix_point :: proc "contextless" (m: Matrix, x, y: f64) -> [2]f64 {
	return {m.a * x + m.c * y + m.e, m.b * x + m.d * y + m.f}
}

// Work that a call may do: about a byte that is looked at, or that comes out of a filter, for each. Our choices:
// some seconds at worst, and only for a file that was made to be slow.
WORK_OPEN :: 512 << 20
WORK_PAGE :: 256 << 20

// False once a call has done too much. Then all objects are missing and all streams are over, so that it ends soon.
charge :: proc "contextless" (d: ^Document, work: int) -> bool {
	d.work -= work
	return d.work > 0
}

@(private)
work_begin :: proc "contextless" (d: ^Document, work: int) {
	d.work = work
	d.nesting = 0
}

/*
Finds the objects and pages of a file. `memory` is aligned to 16 bytes, and MEMORY_BYTES_GOOD is a good size
for it. With any error but None there is nothing to use.

An encrypted file opens by itself if its password is the empty one, or else with that of its user or its owner.
*/
open :: proc "contextless" (d: ^Document, bytes, memory: []u8, password := "") -> Error {
	d^ = {bytes = bytes, arena = {memory = memory}, version = {'1', '0'}, crypt = {password = password}}
	defer d.crypt.password = "" // it belongs to the caller
	if len(bytes) > BYTES_MOST || len(memory) < MEMORY_BYTES_LEAST {
		return .Too_Large
	}
	at := bytes_find(bytes[:min(len(bytes), 1024)], 0, "%PDF-") // many begin with something else
	if at < 0 {
		return .Not_Pdf
	}
	d.start = at
	if at + 8 <= len(bytes) && is_digit(bytes[at + 5]) && is_digit(bytes[at + 7]) {
		d.version = {bytes[at + 5], bytes[at + 7]}
	}
	work_begin(d, WORK_OPEN)
	d.cache.memory = dsa.arena_reserve(&d.arena, len(memory) / 4 &~ 4095, 16)
	d.fonts.arena.memory = dsa.arena_reserve(&d.arena, len(memory) / 8 &~ 4095, 16)
	tables := d.arena.used

	error := xref_read(d)
	for {
		if error == .None {
			error = crypt_open(d, d.trailer)
		}
		if error == .None {
			error = pages_read(d)
		}
		is_final := error == .None || error == .Too_Large || error == .Encrypted || error == .Unknown_Encryption
		if d.is_rebuilt || (is_final && !d.is_wrong) {
			return error
		}
		if d.work <= 0 {
			return .Too_Complex
		}
		d.arena, d.pages = {memory = memory, used = tables}, nil
		error = rebuild(d)
	}
}

// What the catalog or else the header says, such as "1.7". 7.5.2
version_text :: proc "contextless" (d: ^Document, buffer: ^[3]u8) -> string {
	work_begin(d, WORK_PAGE)
	buffer^ = {d.version[0], '.', d.version[1]}
	if v := get(d, get(d, d.trailer, "Root"), "Version"); v.kind == .Name && len(v.data) == 3 && v.data[1] == '.' {
		if is_digit(v.data[0]) && is_digit(v.data[2]) && string(v.data) > string(buffer[:]) {
			copy(buffer[:], v.data)
		}
	}
	return string(buffer[:])
}

// 14.3.3
Info :: enum u8 {
	Title,
	Author,
	Subject,
	Keywords,
	Creator,
	Producer,
	Creation_Date, // such as D:20081231235959+01'00', which is up to the caller
	Modification_Date,
}

@(rodata)
@(private)
INFO_KEYS := [Info]string {
	.Title             = "Title",
	.Author            = "Author",
	.Subject           = "Subject",
	.Keywords          = "Keywords",
	.Creator           = "Creator",
	.Producer          = "Producer",
	.Creation_Date     = "CreationDate",
	.Modification_Date = "ModDate",
}

// UTF-8, cut to the buffer; empty if the file does not say.
info :: proc "contextless" (d: ^Document, which: Info, buffer: []u8) -> string {
	work_begin(d, WORK_PAGE)
	temp := dsa.arena_temp_begin(&d.arena)
	defer dsa.arena_temp_end(temp)
	return text_decode(string_open(d, get(d, get(d, d.trailer, "Info"), INFO_KEYS[which])), buffer)
}
