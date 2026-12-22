/*
What the tools and the kernel tell each other. A tool reads one pipe and writes another, and has
nothing else: no path, no disk, no other tool. Nuggets 12
*/
package tools_shared

// Handles of a tool
WAKE   :: 0 // something changed in one of its pipes
BEFORE :: 1 // whoever writes its input
AFTER  :: 2 // whoever reads its output

PIPE_BYTES      :: 64 * 1024
WORK_BYTES      :: 8 * 1024 * 1024 // our choice
ARGS_BYTES_MOST :: 512
SAID_BYTES_MOST :: 160
NAME_BYTES_MOST :: 1100 // a path with its partition

/*
One file after another. The writer names a file, writes it and says that it ended; it begins the next
one only once the reader has left this one. Counts of bytes only rise, and a byte is at its count
modulo PIPE_BYTES. Each side only ever writes its own half.
*/
Pipe :: struct #align (4096) {
	// By the writer
	written:    u64,
	file:       u32, // number of the current file, from 1
	ended:      u32, // number of the last one that is complete
	last:       b32, // no more follow
	name_count: u32,
	name:       [NAME_BYTES_MOST]u8,
	// By the reader
	read:       u64,
	left:       u32, // number of the last file it is done with, complete or not
	quit:       b32, // it wants nothing more
	data:       Pipe_Data,
}
#assert(offset_of(Pipe, data) == 4096)

Pipe_Data :: struct #align (4096) {
	bytes: [PIPE_BYTES]u8,
}

Memory :: struct {
	using talk: Talk,
	input:      Pipe,
	output:     Pipe,
	work:       [WORK_BYTES]u8,
}

Talk :: struct #align (4096) {
	// From the kernel
	args_count: u32, // 0: nothing to do
	args:       [ARGS_BYTES_MOST]u8, // each with a 0 behind it, the name of the tool first
	names:      b32, // there can be several files, so output says which
	// From the tool
	failed:     b32,
	said_count: u32,
	said:       [SAID_BYTES_MOST]u8, // for the person, not for the output
}

Tool :: struct {
	name:   string,
	args:   string,
	about:  string,
	flags:  string, // options that are one letter
	values: string, // and those that take a value
	words:  int, // that it needs before any path
	walks:  bool, // -r is for files in folders, and up to the kernel
}

@(rodata)
tools := [?]Tool {
	{"grep",   "[-invclor] [-F] <pattern> [path...]", "lines that match a pattern", "invclorFE", "", 1, true},
	{"sed",    "[-n] <script> [path...]",             "change, pick or drop lines", "nE", "", 1, false},
	{"head",   "[-n 10] [path...]",                   "the first lines", "", "n", 0, false},
	{"tail",   "[-n 10 | -n +5] [path...]",           "the last lines, or all from one on", "", "n", 0, false},
	{"cut",    "-f 1,3-5 [-w | -d ,] [path...]",      "fields of each line, or with -c characters", "w", "fdc", 0, false},
	{"wc",     "[-lwc] [path...]",                    "count lines, words and bytes", "lwc", "", 0, false},
	{"sort",   "[-nru] [-k 2] [path...]",             "sort lines, -n by number, -u without doubles", "nru", "k", 0, false},
	{"hex",    "[path...]",                           "show bytes", "", "", 0, false},
	{"sha256", "[path...]",                           "sums that tell files apart", "", "", 0, false},
}

Kind :: enum {
	Option,
	Value, // of the option before it
	Word,
	Path,
}

// Tells what each word behind the name of a tool is. Start with only `tool` set.
Words :: struct {
	tool:  ^Tool,
	words: int,
	value: bool, // the next word is one
	plain: bool, // -- was there: no more options
}

kind_of :: proc "contextless" (w: ^Words, word: string) -> Kind {
	if w.value {
		w.value = false
		return .Value
	}
	if !w.plain && len(word) > 1 && word[0] == '-' {
		if word == "--" {
			w.plain = true
		}
		last := word[len(word) - 1]
		for i in 0 ..< len(w.tool.values) {
			// Before the last letter only flags may stand; anything else is a value that is joined to it.
			w.value |= w.tool.values[i] == last && flags_only(w.tool, word[1:len(word) - 1])
		}
		return .Option
	}
	if w.words < w.tool.words {
		w.words += 1
		return .Word
	}
	return .Path
}

flags_only :: proc "contextless" (tool: ^Tool, letters: string) -> bool {
	for i in 0 ..< len(letters) {
		if !has(tool.flags, letters[i]) {
			return false
		}
	}
	return true
}

has :: proc "contextless" (letters: string, letter: u8) -> bool {
	for i in 0 ..< len(letters) {
		if letters[i] == letter {
			return true
		}
	}
	return false
}
