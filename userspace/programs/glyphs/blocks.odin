package glyphs

import "lib:fmt"

// Which characters there are, in groups by their Unicode block, and how those lie in lines of cells. Without a window.

CHARACTERS_MOST :: 8192 // our choice: more than three times what any font of the system has. More are left out
GROUPS_MOST     :: 2 * len(BLOCKS) + 1 // "Other" may be between any two blocks

Block :: struct {
	first, last: rune,
	name:        string,
}

// Those that the fonts of the system have anything of, in order.
// https://www.unicode.org/Public/UCD/latest/ucd/Blocks.txt
@(rodata)
BLOCKS := [?]Block {
	{0x0000, 0x007F, "Basic Latin"},
	{0x0080, 0x00FF, "Latin-1 Supplement"},
	{0x0100, 0x017F, "Latin Extended-A"},
	{0x0180, 0x024F, "Latin Extended-B"},
	{0x0250, 0x02AF, "IPA Extensions"},
	{0x02B0, 0x02FF, "Spacing Modifier Letters"},
	{0x0300, 0x036F, "Combining Diacritical Marks"},
	{0x0370, 0x03FF, "Greek and Coptic"},
	{0x0400, 0x04FF, "Cyrillic"},
	{0x0500, 0x052F, "Cyrillic Supplement"},
	{0x0590, 0x05FF, "Hebrew"},
	{0x0A80, 0x0AFF, "Gujarati"},
	{0x1D00, 0x1D7F, "Phonetic Extensions"},
	{0x1D80, 0x1DBF, "Phonetic Extensions Supplement"},
	{0x1DC0, 0x1DFF, "Combining Diacritical Marks Supplement"},
	{0x1E00, 0x1EFF, "Latin Extended Additional"},
	{0x1F00, 0x1FFF, "Greek Extended"},
	{0x2000, 0x206F, "General Punctuation"},
	{0x2070, 0x209F, "Superscripts and Subscripts"},
	{0x20A0, 0x20CF, "Currency Symbols"},
	{0x20D0, 0x20FF, "Combining Diacritical Marks for Symbols"},
	{0x2100, 0x214F, "Letterlike Symbols"},
	{0x2150, 0x218F, "Number Forms"},
	{0x2190, 0x21FF, "Arrows"},
	{0x2200, 0x22FF, "Mathematical Operators"},
	{0x2300, 0x23FF, "Miscellaneous Technical"},
	{0x2400, 0x243F, "Control Pictures"},
	{0x2500, 0x257F, "Box Drawing"},
	{0x2580, 0x259F, "Block Elements"},
	{0x25A0, 0x25FF, "Geometric Shapes"},
	{0x2600, 0x26FF, "Miscellaneous Symbols"},
	{0x2700, 0x27BF, "Dingbats"},
	{0x27C0, 0x27EF, "Miscellaneous Mathematical Symbols-A"},
	{0x27F0, 0x27FF, "Supplemental Arrows-A"},
	{0x2900, 0x297F, "Supplemental Arrows-B"},
	{0x2980, 0x29FF, "Miscellaneous Mathematical Symbols-B"},
	{0x2A00, 0x2AFF, "Supplemental Mathematical Operators"},
	{0x2B00, 0x2BFF, "Miscellaneous Symbols and Arrows"},
	{0x2C60, 0x2C7F, "Latin Extended-C"},
	{0x2E00, 0x2E7F, "Supplemental Punctuation"},
	{0xA700, 0xA71F, "Modifier Tone Letters"},
	{0xA720, 0xA7FF, "Latin Extended-D"},
	{0xE000, 0xF8FF, "Private Use Area"},
	{0xFB00, 0xFB4F, "Alphabetic Presentation Forms"},
	{0xFE20, 0xFE2F, "Combining Half Marks"},
	{0xFE50, 0xFE6F, "Small Form Variants"},
	{0xFE70, 0xFEFF, "Arabic Presentation Forms-B"},
	{0xFF00, 0xFFEF, "Halfwidth and Fullwidth Forms"},
	{0xFFF0, 0xFFFF, "Specials"},
	{0x16800, 0x16A3F, "Bamum Supplement"},
	{0x1D400, 0x1D7FF, "Mathematical Alphanumeric Symbols"},
}

// Characters in a row that are of the same block
Group :: struct {
	name:  string,
	first: int, // index of the first one
	count: int,
}

Set :: struct {
	characters:  [CHARACTERS_MOST]rune, // each larger than the one before
	count:       int,
	groups:      [GROUPS_MOST]Group,
	group_count: int,
}

block_name :: proc "contextless" (character: rune) -> string {
	for block in BLOCKS {
		if character >= block.first && character <= block.last {
			return block.name
		}
	}
	return "Other"
}

// Characters have to come in order.
set_add :: proc "contextless" (s: ^Set, character: rune) {
	if s.count == len(s.characters) {
		return
	}
	name := block_name(character)
	if s.group_count == 0 || s.groups[s.group_count - 1].name != name {
		if s.group_count == len(s.groups) {
			return
		}
		s.groups[s.group_count] = {name = name, first = s.count}
		s.group_count += 1
	}
	s.characters[s.count] = character
	s.count += 1
	s.groups[s.group_count - 1].count += 1
}

/*
Text of one character, or with any that is not ASCII, finds the characters in it. Other text finds a character by
its code, with or without `U+`, or by how that begins, and all those of a block with the text in its name.
*/
filter_matches :: proc "contextless" (text: string, character: rune) -> bool {
	is_literal := len(text) == 1
	for i in 0 ..< len(text) {
		is_literal |= text[i] >= 0x80
	}
	if is_literal {
		for c in text {
			if c == character {
				return true
			}
		}
		return false
	}
	if len(text) == 0 || fmt.equal_fold(text, "U+") || fmt.find_fold(block_name(character), text) >= 0 {
		return true
	}
	code, digits := code_read(text)
	if digits == 0 {
		return false
	}
	buffer: [6]u8
	own := code_text(&buffer, character)
	return code == character || len(own) >= digits && fmt.equal_fold(own[:digits], text[len(text) - digits:])
}

// The character whose code a text is, and how many digits that has: 0 if it is none.
code_read :: proc "contextless" (text: string) -> (code: rune, digits: int) {
	text := text
	if len(text) > 2 && fmt.equal_fold(text[:2], "U+") {
		text = text[2:]
	}
	if len(text) > 6 {
		return
	}
	for i in 0 ..< len(text) {
		digit := fmt.hex_digit(text[i])
		if digit > 15 {
			return 0, 0
		}
		code = code << 4 | rune(digit)
	}
	return code, len(text)
}

// As Unicode writes it: at least four digits.
code_text :: proc "contextless" (buffer: ^[6]u8, character: rune) -> string {
	digits := "0123456789ABCDEF"
	count := 6 if character > 0xFFFFF else 5 if character > 0xFFFF else 4
	for i in 0 ..< count {
		buffer[i] = digits[character >> uint(4 * (count - 1 - i)) & 15]
	}
	return string(buffer[:count])
}

// Where a character is in the set, or -1
set_find :: proc "contextless" (s: ^Set, character: rune) -> int {
	at := set_near(s, character)
	return at if at < s.count && s.characters[at] == character else -1
}

// Where the first character is that is not before this one. Binary search
set_near :: proc "contextless" (s: ^Set, character: rune) -> int {
	low, high := 0, s.count
	for low < high {
		middle := (low + high) / 2
		if s.characters[middle] < character {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low
}

group_of :: proc "contextless" (s: ^Set, index: int) -> int {
	for group, i in s.groups[:s.group_count] {
		if index < group.first + group.count {
			return i
		}
	}
	return max(s.group_count - 1, 0)
}

// -- Lines: each group has one for its name, and then as many as its characters need --

group_lines :: proc "contextless" (group: Group, columns: int) -> int {
	return 1 + (group.count + columns - 1) / columns
}

lines_count :: proc "contextless" (s: ^Set, columns: int) -> (lines: int) {
	for group in s.groups[:s.group_count] {
		lines += group_lines(group, columns)
	}
	return
}

line_of :: proc "contextless" (s: ^Set, columns, index: int) -> (line: int) {
	at := group_of(s, index)
	for group in s.groups[:at] {
		line += group_lines(group, columns)
	}
	return line + 1 + (index - s.groups[at].first) / columns
}

// What is in a line: characters from `first` on, or none if it is the name of the group. Not ok past the last one.
line_get :: proc "contextless" (s: ^Set, columns, line: int) -> (group, first, count: int, ok: bool) {
	rest := line
	for g, i in s.groups[:s.group_count] {
		lines := group_lines(g, columns)
		if rest >= lines {
			rest -= lines
			continue
		}
		if rest <= 0 {
			return i, g.first, 0, rest == 0
		}
		from := (rest - 1) * columns
		return i, g.first + from, min(g.count - from, columns), true
	}
	return
}

// The character `by` lines of cells further down, in the same column or the last one before it.
index_move :: proc "contextless" (s: ^Set, columns, index, by: int) -> int {
	index := index
	if s.count == 0 {
		return 0
	}
	column := (index - s.groups[group_of(s, index)].first) % columns
	line, step := line_of(s, columns, index), 1 if by > 0 else -1
	for left := abs(by); left > 0; {
		line += step
		_, first, count := line_get(s, columns, line) or_break
		if count > 0 {
			index = first + min(column, count - 1)
			left -= 1
		}
	}
	return index
}
