/*
Tools for text, after the ones every Unix has, with the options that see use. All are in one image,
and each that runs is a nugget of its own, from bytes to bytes. Nuggets 12
*/
package tools

import "lib:crypto/hash"
import "lib:sys"
import shared "lib:proto/stream"

g_flags: [128]bool
g_values: [128]string
g_words: [2]string

@(export, link_name="program_main")
program_main :: proc "c" (memory: ^shared.Memory) -> ! {
	g = memory
	for g.args_count == 0 {
		sys.event_wait(shared.WAKE)
	}
	g.output.file = 1
	name := args_read()
	switch name {
	case "grep":   grep()
	case "sed":    sed()
	case "head":   head()
	case "tail":   tail()
	case "cut":    cut()
	case "wc":     wc()
	case "sort":   sort()
	case "hex":    hex()
	case "sha256": sha256()
	}
	finish()
}

args_read :: proc "contextless" () -> (name: string) {
	rest := string(g.args[:min(g.args_count, shared.ARGS_BYTES_MOST)])
	words: shared.Words
	option := u8(0)
	for rest != "" {
		end := 0
		for end < len(rest) && rest[end] != 0 {
			end += 1
		}
		word := rest[:end]
		rest = rest[min(end + 1, len(rest)):]
		if name == "" {
			name = word
			for &tool in shared.tools {
				if tool.name == name {
					words.tool = &tool
				}
			}
			if words.tool == nil {
				fail("no such tool")
			}
			continue
		}
		switch shared.kind_of(&words, word) {
		case .Value:  g_values[option] = word
		case .Option: option = option_read(words.tool, word)
		case .Word:   g_words[words.words - 1] = word
		case .Path:
		}
	}
	if words.value {
		fail("a value is missing at the end")
	}
	if words.words < words.tool.words {
		fail("needs ", words.tool.args)
	}
	return
}

// Returns the letter that a value in the next word is for.
option_read :: proc "contextless" (tool: ^shared.Tool, word: string) -> (option: u8) {
	if word == "--" {
		return
	}
	if word[1] >= '0' && word[1] <= '9' && shared.has(tool.values, 'n') { // -5 is short for -n 5
		g_values['n'] = word[1:]
		return
	}
	for i in 1 ..< len(word) {
		letter := word[i]
		if shared.has(tool.values, letter) {
			g_values[letter] = word[i + 1:]
			return letter
		}
		if !shared.has(tool.flags, letter) {
			fail("no option ", word[i:i + 1], ". Use: ", tool.args)
		}
		g_flags[letter] = true
	}
	return
}

number_read :: proc "contextless" (text: string) -> (value: int, ok: bool) {
	for i in 0 ..< len(text) {
		if text[i] < '0' || text[i] > '9' {
			return 0, false
		}
		value = min(value * 10 + int(text[i] - '0'), 1 << 50)
	}
	return value, text != ""
}

// Before the lines of each of several files
title :: proc "contextless" () {
	if g.names {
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
		first := lines_wanted(wanted[1:])
		for file_next() {
			title()
			for number := 1; ; number += 1 {
				text, whole := line() or_break
				if number >= first {
					put_line(text, whole)
				}
			}
		}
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

wc :: proc "contextless" () {
	all := !g_flags['l'] && !g_flags['w'] && !g_flags['c']
	for file_next() {
		lines, words, bytes := u64(0), u64(0), u64(0)
		within := false
		data := g.work[REST_AT:][:shared.PIPE_BYTES]
		for {
			count := take(data)
			if count == 0 {
				break
			}
			for c in data[:count] {
				blank := is_blank(c) || c == '\n'
				words += 1 if !blank && !within else 0
				within = !blank
				lines += 1 if c == '\n' else 0
			}
			bytes += u64(count)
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

// Of the characters that are no more than space between words, those that can be within a line
is_blank :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\r' || c == '\v' || c == '\f'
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
			shown: [80]u8
			at := 0
			for shift := uint(28); ; shift -= 4 {
				shown[at] = HEX[offset >> shift & 15]
				at += 1
				if shift == 0 {
					break
				}
			}
			for i in 0 ..< len(row) {
				at += copy(shown[at:], "  " if i % 8 == 0 else " ")
				at += copy(shown[at:], "  ")
				if i < count {
					shown[at - 2], shown[at - 1] = HEX[row[i] >> 4], HEX[row[i] & 15]
				}
			}
			at += copy(shown[at:], "  ")
			for c in row[:count] {
				shown[at] = c if c >= 0x20 && c <= 0x7E else '.'
				at += 1
			}
			put_line(shown[:at])
			offset += u64(count)
		}
	}
}

sha256 :: proc "contextless" () {
	for file_next() {
		sum: hash.Sha256
		hash.sha256_begin(&sum)
		data := g.work[REST_AT:][:shared.PIPE_BYTES]
		for {
			count := take(data)
			if count == 0 {
				break
			}
			hash.sha256_add(&sum, data[:count])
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
