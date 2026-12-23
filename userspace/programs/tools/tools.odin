/*
Tools for text, after the ones every Unix has, with the options that see use. All are in one image,
and each that runs is a program of its own, from bytes to bytes. Services 7
*/
package tools

import "lib:crypto/hash"
import "lib:ipc"
import "lib:tool"

WORK_BYTES :: 8 * 1024 * 1024 // our choice

g_flags: [128]bool
g_values: [128]string
g_words: [2]string
g_given: [2]ipc.Files // files and folders among the words, in that order
g_usage: [128]u8

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	ipc.start_open(start)
	given := 0
	for m in ipc.message_pop() {
		#partial switch m.service {
		case .Input:  g.input, g.before = ipc.connect(ipc.Pipe, m), m.peer
		case .Output: g.output, g.after = ipc.connect(ipc.Pipe, m), m.peer
		case .Files:
			if given < len(g_given) {
				g_given[given] = ipc.files_open(m)
				given += 1
			}
		}
	}
	if g.input == nil || g.output == nil {
		ipc.exit("It works between two pipes")
	}
	g.work = ipc.memory_new(WORK_BYTES)[:WORK_BYTES]
	g.output.file = 1
	#partial switch args_read() {
	case .Grep:   grep()
	case .Sed:    sed()
	case .Head:   head()
	case .Tail:   tail()
	case .Cut:    cut()
	case .Wc:     wc()
	case .Sort:   sort()
	case .Hex:    hex()
	case .Sha256: sha256()
	case .Diff:   diff_texts()
	case .Patch:  patch()
	case .Gzip:   gzip()
	case .Gunzip: gunzip()
	case .Zip:    zip()
	case .Unzip:  unzip()
	case:         fail("no such tool")
	}
	finish()
}

// The files that we are fed are not among the words, so every operand is a pattern, a script or the like, or
// the path of something in g_given.
args_read :: proc "contextless" () -> (id: tool.Id) {
	at := 0
	name, _ := ipc.arg_next(&at)
	known: bool
	if id, known = tool.tool_find(name); !known {
		fail("no such tool")
	}
	entry := &tool.tools[id]
	reader := tool.Reader{entry = entry}
	option := u8(0)
	words := 0
	for word in ipc.arg_next(&at) {
		kind, _ := tool.word_read(&reader, word)
		switch kind {
		case .Value:            g_values[option] = word
		case .Option, .Unknown: option = option_read(entry, word)
		case .Operand:
			if words < len(g_words) {
				g_words[words] = word
				words += 1
			}
		}
	}
	if reader.pending != nil {
		fail("a value is missing at the end")
	}
	if words < tool.args_least(entry, told = true) {
		fail("needs ", tool.usage(entry, g_usage[:]))
	}
	return
}

// Returns the letter that a value in the next word is for.
option_read :: proc "contextless" (entry: ^tool.Tool, word: string) -> (option: u8) {
	if word == "--" {
		return
	}
	if tool.is_count(entry, word) {
		g_values['n'] = word[1:]
		return
	}
	for i in 1 ..< len(word) {
		letter := word[i]
		flag := tool.flag_find(entry, word[i:i + 1])
		if flag == nil {
			fail("no option ", word[i:i + 1], ". Use: ", tool.usage(entry, g_usage[:]))
		}
		if flag.value != "" {
			g_values[letter] = word[i + 1:]
			return letter
		}
		g_flags[letter] = true
	}
	return
}

// Before the lines of each of several files
title :: proc "contextless" () {
	if g.input.names {
		put("==> ")
		put(file_title())
		put(" <==\n")
	}
}

// How many lines -n asks for
lines_wanted :: proc "contextless" (text: string) -> int {
	if text == "" {
		return 10
	}
	count, ok := number_read(text)
	if !ok {
		fail("-n needs a number, not ", text)
	}
	return count
}

head :: proc "contextless" () {
	count := lines_wanted(g_values['n'])
	for file_next() {
		title()
		for _ in 0 ..< count {
			text, whole := line() or_break
			put_line(text, whole)
		}
	}
}

tail :: proc "contextless" () {
	wanted := g_values['n']
	if wanted != "" && wanted[0] == '+' {
		tail_from(lines_wanted(wanted[1:] if len(wanted) > 1 else wanted))
		return
	}
	count := lines_wanted(wanted)
	kept := g.work[REST_AT:]
	for file_next() {
		title()
		from, to, lines := 0, 0, 0
		for {
			text, whole := line() or_break
			for lines >= max(count, 1) {
				for kept[from] != '\n' {
					from += 1
				}
				from += 1
				lines -= 1
			}
			if to + len(text) + 1 > len(kept) {
				copy(kept, kept[from:to])
				from, to = 0, to - from
				if to + len(text) + 1 > len(kept) {
					fail("those lines are longer than 7 MiB")
				}
			}
			to += copy(kept[to:], text)
			if whole {
				kept[to] = '\n'
				to += 1
			}
			lines += 1
		}
		if count > 0 {
			put(kept[from:to])
			g_open_line = to > from && kept[to - 1] != '\n'
		}
	}
}

// All lines from number `first` on
tail_from :: proc "contextless" (first: int) {
	for file_next() {
		title()
		for number := 1; ; number += 1 {
			text, whole := line() or_break
			if number >= first {
				put_line(text, whole)
			}
		}
	}
}

wc :: proc "contextless" () {
	all := !g_flags['l'] && !g_flags['w'] && !g_flags['c']
	for file_next() {
		lines, words, bytes := u64(0), u64(0), u64(0)
		within := false
		for data in chunk_next() {
			for c in data {
				blank := is_blank(c) || c == '\n'
				words += 1 if !blank && !within else 0
				within = !blank
				lines += 1 if c == '\n' else 0
			}
			bytes += u64(len(data))
		}
		counts, letters := [3]u64{lines, words, bytes}, "lwc"
		first := true
		for count, i in counts {
			if all || g_flags[letters[i]] {
				if !first {
					put(" ")
				}
				first = false
				put_number(count, 8 if all else 0)
			}
		}
		if g.input.name_count > 0 {
			put(" ")
			put(file_title())
		}
		put("\n")
	}
}

HEX := "0123456789abcdef"

hex :: proc "contextless" () {
	for file_next() {
		title()
		row: [16]u8
		offset := u64(0)
		for {
			count := 0
			for count < len(row) {
				more := take(row[count:])
				if more == 0 {
					break
				}
				count += more
			}
			if count == 0 {
				break
			}
			hex_line(offset, row[:count])
			offset += u64(count)
		}
	}
}

hex_line :: proc "contextless" (offset: u64, row: []u8) {
	shown: [80]u8
	for i in 0 ..< 8 {
		shown[i] = HEX[offset >> uint(28 - i * 4) & 15]
	}
	at := 8
	for i in 0 ..< 16 {
		at += copy(shown[at:], "  " if i % 8 == 0 else " ")
		at += copy(shown[at:], "  ")
		if i < len(row) {
			shown[at - 2], shown[at - 1] = HEX[row[i] >> 4], HEX[row[i] & 15]
		}
	}
	at += copy(shown[at:], "  ")
	for c in row {
		shown[at] = c if c >= 0x20 && c <= 0x7E else '.'
		at += 1
	}
	put_line(shown[:at])
}

sha256 :: proc "contextless" () {
	for file_next() {
		sum: hash.Sha256
		hash.sha256_begin(&sum)
		for data in chunk_next() {
			hash.sha256_add(&sum, data)
		}
		digest := hash.sha256_end(&sum)
		for byte in digest {
			put(HEX[byte >> 4:][:1])
			put(HEX[byte & 15:][:1])
		}
		put("  ")
		put(file_title())
		put("\n")
	}
}
