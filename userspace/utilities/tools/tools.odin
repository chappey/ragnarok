/*
Utilities for text, after the ones every Unix has, with the options that see use. All are in one image,
and each that runs is a program of its own, from bytes to bytes. Services 7
*/
package tools

import "lib:crypto/hash"
import "lib:ipc"
import "lib:system/registry"
import "lib:system/utility"

WORK_BYTES :: 8 * 1024 * 1024 // our choice

OPTIONS_MOST :: 16 // our choice: of one utility

g_flags: [128]bool // by the letter
g_values: [128]string
g_longs: [OPTIONS_MOST]struct { // those with longer names, by their place in the registry
	given: bool,
	value: string,
}
g_entry: ^registry.Entry // of a utility with verbs, that of the verb
g_words: [2]string
g_usage: [128]u8

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	utility.connect(start)
	g.input, g.before = utility.g_pipes.input, utility.g_pipes.before
	g.work = ipc.memory_new(WORK_BYTES)[:WORK_BYTES]
	#partial switch args_read() {
	case .Grep:    grep()
	case .Sed:     sed()
	case .Head:    head()
	case .Tail:    tail()
	case .Cut:     cut()
	case .Wc:      wc()
	case .Sort:    sort()
	case .Hex:     hex()
	case .Sha256:  sha256()
	case .Diff:    diff_texts()
	case .Patch:   patch()
	case .Gzip:    gzip()
	case .Gunzip:  gunzip()
	case .Zip:     zip()
	case .Unzip:   unzip()
	case .Tar:     tar()
	case .Json:    json_pick()
	case .Csv:     csv()
	case .Convert: convert()
	case:          fail("no such utility")
	}
	finish()
}

// The files that we are fed are not among the words, so every operand is a pattern, a script or the like, or
// the path of something in utility.g_files.
args_read :: proc "contextless" () -> (id: registry.Id) {
	at := 0
	name, _ := ipc.arg_next(&at)
	known: bool
	if id, known = registry.utility_find(name); !known {
		fail("no such utility")
	}
	g_entry = &registry.utilities[id]
	reader := registry.Reader{entry = g_entry}
	value: ^string // of the option that came last
	words := 0
	for word in ipc.arg_next(&at) {
		kind, _ := registry.word_read(&reader, word)
		g_entry = reader.entry
		switch kind {
		case .Value:            value^ = word
		case .Option, .Unknown: value = option_read(g_entry, word)
		case .Operand:
			if words < len(g_words) {
				g_words[words] = word
				words += 1
			}
		case .Verb:
		}
	}
	if reader.pending != nil {
		fail("a value is missing at the end")
	}
	if words < registry.args_least(g_entry, told = true) || len(g_entry.verbs) > 0 {
		fail("needs ", registry.usage(g_entry, g_usage[:]))
	}
	return
}

// Returns where a value in the next word goes.
option_read :: proc "contextless" (entry: ^registry.Entry, word: string) -> (value: ^string) {
	if word == "--" {
		return
	}
	if len(word) > 2 {
		name := word[2 if word[1] == '-' else 1:]
		for f, i in entry.flags {
			if f.name == name && len(name) > 1 {
				g_longs[i].given = true
				return &g_longs[i].value
			}
		}
		if word[1] == '-' {
			fail("no option ", word, ". Use: ", registry.usage(entry, g_usage[:]))
		}
	}
	if registry.is_count(entry, word) {
		g_values['n'] = word[1:]
		return
	}
	for i in 1 ..< len(word) {
		letter := word[i]
		flag := registry.flag_find(entry, word[i:i + 1])
		if flag == nil {
			fail("no option ", word[i:i + 1], ". Use: ", registry.usage(entry, g_usage[:]))
		}
		if flag.value != "" {
			g_values[letter] = word[i + 1:]
			return &g_values[letter]
		}
		g_flags[letter] = true
	}
	return
}

// What was given for an option with a longer name.
long :: proc "contextless" (name: string) -> (value: string, given: bool) {
	for f, i in g_entry.flags {
		if f.name == name {
			return g_longs[i].value, g_longs[i].given
		}
	}
	return
}

// Whether to put out colors. We cannot tell a screen from a pipe, so only if somebody says so. Services 7.12
colors_wanted :: proc "contextless" () -> bool {
	_, always := long("color=always")
	_, never := long("color=never")
	return always && !never
}

// ECMA-48, 8.3.117
Color :: enum u8 {
	None    = 0,
	Bold    = 1,
	Red     = 31,
	Green   = 32,
	Magenta = 35,
	Cyan    = 36,
}

color_put :: proc "contextless" (color: Color) {
	put("\x1B[")
	put_number(u64(color))
	put("m")
}

put_colored :: proc "contextless" (text: string, color: Color, colored: bool) {
	if colored {
		color_put(color)
	}
	put(text)
	if colored {
		color_put(.None)
	}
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
			if to > from && kept[to - 1] != '\n' {
				utility.open_line()
			}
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
