package backup

import "lib:crypto/hash"
import "lib:fmt"
import "lib:ipc"

/*
The list of a run: every file and folder that the backup had at its end, one in a line, with the path last, as it can
have blanks. The last line has the SHA-256 of all before it, so damage is found. That proves nothing about who wrote
the list, so whatever is read here is checked like any other input. Services 86.4
*/

HEADER     :: "Ragnarok backup, format 2\n"
HEADER_OLD :: "Ragnarok backup, format 1\n" // says nothing about what the run could not save

List :: struct {
	run:     u64,
	date:    i64, // when it began, for people: nothing depends on it
	files:   u64,
	bytes:   u64, // of all files
	missed:  u64, // files and folders that the run could not save. Those with a name that fits in a line have one
	is_cut:  bool, // there was more at the source than it could go through, and nobody knows how much
	is_old:  bool, // it is not known what the run could not save
	folder:  string, // that it was made of
	entries: string, // the lines, for line_next
}

AND_MORE :: " and more" // behind the number of `missed`, if the list is_cut

// Why a run could not save something. What an older run had of it may still be there, and has a line of its own.
Missed :: enum u8 {
	No,
	Changing, // while it was read
	Unread,
	Name, // no copy can have that name
}

@(rodata)
missed_words := [Missed]string{.No = "", .Changing = "changing", .Unread = "unread", .Name = "name"}

missed_text :: proc "contextless" (why: Missed) -> string {
	switch why {
	case .No:
	case .Changing: return "it changed all the time"
	case .Unread:   return "it could not be read"
	case .Name:     return "no copy can have that name"
	}
	return ""
}

Line :: struct {
	missed:    Missed, // then there is only the path
	is_folder: bool,
	digest:    [32]u8,
	size:      u64,
	modified:  i64,
	read:      i64, // when the run began that last read the file at its source
	path:      string,
}

// Reads all of it, so that line_next never fails later.
list_read :: proc "contextless" (text: string) -> (l: List, ok: bool) {
	END :: len("end ") + 64 + 1
	#assert(len(HEADER) == len(HEADER_OLD))
	if len(text) < len(HEADER) + END || text[:len(HEADER)] != HEADER && text[:len(HEADER)] != HEADER_OLD {
		return
	}
	l.is_old = text[:len(HEADER)] == HEADER_OLD
	end := text[len(text) - END:]
	digest := digest_read(end[len("end "):][:64]) or_return
	if end[:len("end ")] != "end " || end[END - 1] != '\n' || digest != digest_of(text[:len(text) - END]) {
		return
	}
	rest := text[len(HEADER):len(text) - END]
	l.run = header_number(&rest, "run ") or_return
	l.date = i64(min(header_number(&rest, "date ") or_return, u64(max(i64))))
	l.files = header_number(&rest, "files ") or_return
	l.bytes = header_number(&rest, "bytes ") or_return
	if !l.is_old {
		number := header_line(&rest, "missed ") or_return
		if at := len(number) - len(AND_MORE); at > 0 && number[at:] == AND_MORE {
			l.is_cut, number = true, number[:at]
		}
		l.missed = fmt.parse_u64(number) or_return
	}
	l.folder = header_line(&rest, "folder ") or_return
	l.entries = rest
	files, bytes, missed := u64(0), u64(0), u64(0)
	for rest != "" {
		line := line_next(&rest) or_return
		if line.missed != .No {
			missed += 1
			continue
		}
		files += 0 if line.is_folder else 1
		bytes += line.size
	}
	return l, l.run > 0 && files == l.files && bytes == l.bytes && missed <= l.missed
}

// What people have to know about a run besides what is in it, or "" if it saved everything.
lack_text :: proc "contextless" (into: []u8, l: List) -> string {
	switch {
	case l.is_old:                  return "made before it was noted what could not be saved"
	case l.is_cut && l.missed == 0: return "without all, as there was more than it could go through"
	case l.is_cut:                  return fmt.bprintf(into, "without %i that could not be saved, and there was more than it could go through", l.missed)
	case l.missed > 0:              return fmt.bprintf(into, "without %i that could not be saved", l.missed)
	}
	return ""
}

// Takes the first line off. Not ok at the end, or if it makes no sense.
line_next :: proc "contextless" (rest: ^string) -> (line: Line, ok: bool) {
	text := text_until(rest, '\n') or_return
	switch text_until(&text, ' ') or_return {
	case "folder":
		line.is_folder = true
	case "file":
		line.digest = digest_read(text_until(&text, ' ') or_return) or_return
		line.size = fmt.parse_u64(text_until(&text, ' ') or_return) or_return
	case "missing":
		word := text_until(&text, ' ') or_return
		for name, why in missed_words {
			line.missed = why if name == word else line.missed
		}
		line.path = text
		return line, line.missed != .No && path_is_good(text)
	case:
		return
	}
	line.modified = time_read(&text) or_return
	if !line.is_folder {
		line.read = time_read(&text) or_return
	}
	line.path = text
	return line, path_is_good(text)
}

LINE_BYTES :: ipc.PATH_BYTES_MOST + 160 // more than any line has

line_text :: proc "contextless" (into: ^[LINE_BYTES]u8, line: Line) -> string {
	if line.missed != .No {
		return fmt.bprintf(into[:], "missing %s %s\n", missed_words[line.missed], line.path)
	}
	if line.is_folder {
		return fmt.bprintf(into[:], "folder %i %s\n", max(line.modified, 0), line.path)
	}
	digits: [64]u8
	return fmt.bprintf(into[:], "file %s %i %i %i %s\n", digest_text(&digits, line.digest), line.size, max(line.modified, 0), max(line.read, 0), line.path)
}

// Whether something can only lead down from the folder that it is put behind, and fits in a line.
path_is_good :: proc "contextless" (path: string) -> bool {
	for c in transmute([]u8)path {
		if c < ' ' {
			return false
		}
	}
	return path != "" && len(path) <= PATH_MOST && ipc.path_is_below(path)
}

digest_of :: proc "contextless" (text: string) -> [32]u8 {
	sum: hash.Sha256
	hash.sha256_begin(&sum)
	hash.sha256_add(&sum, transmute([]u8)text)
	return hash.sha256_end(&sum)
}

digest_text :: proc "contextless" (into: ^[64]u8, digest: [32]u8) -> string {
	@(static, rodata) digits := [16]u8{'0', '1', '2', '3', '4', '5', '6', '7', '8', '9', 'a', 'b', 'c', 'd', 'e', 'f'}
	for byte, i in digest {
		into[2 * i], into[2 * i + 1] = digits[byte >> 4], digits[byte & 15]
	}
	return string(into[:])
}

@(private="file")
digest_read :: proc "contextless" (text: string) -> (digest: [32]u8, ok: bool) {
	if len(text) != 64 {
		return
	}
	for &byte, i in digest {
		high, low := fmt.hex_digit(text[2 * i]), fmt.hex_digit(text[2 * i + 1])
		if high > 15 || low > 15 {
			return
		}
		byte = high << 4 | low
	}
	return digest, true
}

@(private="file")
time_read :: proc "contextless" (text: ^string) -> (seconds: i64, ok: bool) {
	number := fmt.parse_u64(text_until(text, ' ') or_return) or_return
	return i64(number), number <= u64(max(i64))
}

@(private="file")
header_line :: proc "contextless" (rest: ^string, name: string) -> (value: string, ok: bool) {
	line := text_until(rest, '\n') or_return
	if len(line) < len(name) || line[:len(name)] != name {
		return
	}
	return line[len(name):], true
}

@(private="file")
header_number :: proc "contextless" (rest: ^string, name: string) -> (value: u64, ok: bool) {
	return fmt.parse_u64(header_line(rest, name) or_return)
}

// Takes what is in front of the next `sign` off, and that too.
@(private="file")
text_until :: proc "contextless" (rest: ^string, sign: u8) -> (text: string, ok: bool) {
	for i in 0 ..< len(rest^) {
		if rest[i] == sign {
			text = rest[:i]
			rest^ = rest[i + 1:]
			return text, true
		}
	}
	return
}
