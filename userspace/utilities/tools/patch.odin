package tools

import "lib:fmt"
import "lib:ipc"
import "lib:system/utility"
import "lib:text/diff"

// Differences between texts, and what applies them. Services 7.8, 26

TEXTS_BYTES_MOST :: 32 << 20 // our choice: of both files together
TEXT_LINES_MOST  :: 1 << 20 // our choice: the same
#assert(WORK_BYTES - REST_AT < TEXTS_BYTES_MOST)
STEPS_MOST       :: 1 << 29 // our choice: about two seconds

diff_texts :: proc "contextless" () {
	@(static) names: [2][ipc.TITLE_BYTES_MOST]u8
	bytes := g.work[REST_AT:] // enough for most
	bytes_all, lines_all := 0, 0
	texts: [2]diff.Text
	titles: [2]string
	for &text, i in texts {
		if !file_next() {
			fail("it needs two files")
		}
		titles[i] = string(names[i][:copy(names[i][:], file_title())])
		count := 0
		for {
			if count == len(bytes) {
				more := ipc.memory_new(TEXTS_BYTES_MOST + 1)[:TEXTS_BYTES_MOST + 1] // so that a byte too many is seen
				copy(more, bytes)
				bytes = more
			}
			n := take(bytes[count:])
			if n == 0 {
				break
			}
			count += n
			if bytes_all += n; bytes_all > TEXTS_BYTES_MOST {
				fail("both texts together have more than 32 MiB")
			}
		}
		text.bytes, bytes = bytes[:count], bytes[count:]
	}
	old, new := &texts[0], &texts[1]
	if string(old.bytes) == string(new.bytes) {
		return
	}
	for &text in texts {
		count := 1
		for c in text.bytes {
			count += 1 if c == '\n' else 0
		}
		if lines_all += count; lines_all > TEXT_LINES_MOST {
			fail("both texts together have more than a million lines")
		}
		text, _ = diff.text_split(text.bytes, ([^]diff.Line)(ipc.memory_new(count * size_of(diff.Line)))[:count])
	}
	count := diff.work_count(old, new)
	work := ([^]i32)(ipc.memory_new(count * size_of(i32)))[:count]
	diff.compare(old, new, work, STEPS_MOST)
	diff.unified_write(old, new, titles[0], titles[1], diff_color_put if colors_wanted() else put_bytes)
	finish(code = 1)
}

// Each line in the color of its mark. The names come with a longer one, so a line that is gone and began with "--"
// is no name.
diff_color_put :: proc "contextless" (bytes: []u8) {
	@(static) within: bool // a line
	@(static) color: Color
	for at := 0; at < len(bytes); {
		if !within {
			color = .None
			switch start := string(bytes[at:]); start[0] {
			case '-': color = .Bold if start == "--- " else .Red
			case '+': color = .Bold if start == "+++ " else .Green
			case '@': color = .Cyan
			}
			if color != .None {
				color_put(color)
			}
			within = true
		}
		end := byte_find(string(bytes), at, '\n')
		put(bytes[at:end])
		if end < len(bytes) {
			if color != .None {
				color_put(.None)
			}
			put("\n")
			within = false
		}
		at = end + 1
	}
}

// The new file takes the place of the old one at the end, or not at all.
patch :: proc "contextless" () {
	f, name := &utility.g_files[0], g_words[0]
	if !file_next() {
		fail("there is no patch")
	}
	error := ipc.fs_call(f, .Open)
	if error != .None && error != .Not_Found {
		fail(name, ": ", ipc.fs_error_text(error))
	}
	if error == .None && bool(f.channel.is_directory) {
		fail("a folder: ", name)
	}
	g_old = {size = f.channel.size if error == .None else 0, bytes = g.work[REST_AT:][:LINE_BYTES_MOST]}
	save_begin(f, "", name)
	report := diff.unified_apply(old_line, line, save_put)
	if report.error != .None {
		save_forget()
		place: [120]u8
		fail(name, ": ", diff.error_text(report.error),
		     fmt.bprintf(place[:], ", at line %i of the patch and %i of the text. Nothing was changed", report.patch_line, report.line))
	}
	if report.places == 0 {
		save_forget()
		put("Nothing to change\n")
		return
	}
	save_keep()
	for part, i in ([3]string{" added, ", " removed: ", ""}) {
		if i < 2 {
			put_number(u64(report.added if i == 0 else report.removed))
		}
		put(part)
	}
	put(name)
	put("\n")
}

// The text before it is changed
g_old: struct {
	size, offset: u64,
	bytes:        []u8,
	from, to:     int, // what is left of them
}

old_line :: proc "contextless" () -> (text: []u8, whole, ok: bool) {
	o := &g_old
	scan := o.from
	for {
		for at in scan ..< o.to {
			if o.bytes[at] == '\n' {
				text = o.bytes[o.from:at]
				o.from = at + 1
				return text, true, true
			}
		}
		if o.offset == o.size {
			text = o.bytes[o.from:o.to]
			o.from = o.to
			return text, false, len(text) > 0
		}
		copy(o.bytes, o.bytes[o.from:o.to])
		o.from, o.to = 0, o.to - o.from
		scan = o.to
		if o.to == len(o.bytes) {
			old_fail("a line is longer than 1 MiB")
		}
		data, error := ipc.fs_read(&utility.g_files[0], o.offset, min(len(o.bytes) - o.to, ipc.FILE_BYTES))
		if error != .None || len(data) == 0 {
			old_fail(ipc.fs_error_text(error if error != .None else .Broken))
		}
		o.to += copy(o.bytes[o.to:], data)
		o.offset += u64(len(data))
	}
}

// The library would take a text that cannot be read any further for one that ends there.
old_fail :: proc "contextless" (problem: string) -> ! {
	save_forget()
	fail(g_words[0], ": ", problem, ". Nothing was changed")
}
