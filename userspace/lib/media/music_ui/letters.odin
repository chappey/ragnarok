#+vet !unused-procedures
package music_ui

/*
From keys to notes. The two rows of letters are the white keys of a piano, as all music programs have them, and the row above
each has the black ones. It goes by where a key is on the keyboard and not by what it types: HID Usage Tables 1.7, 10.
*/

// What each key plays: its usage, how many notes above the first one, and what it says on the keyboard.
Letter :: struct {
	usage: u8,
	above: u8,
	text:  string,
}

@(rodata)
g_letters := [?]Letter {
	{0x1D, 0, "Z"}, {0x16, 1, "S"}, {0x1B, 2, "X"}, {0x07, 3, "D"}, {0x06, 4, "C"}, {0x19, 5, "V"}, {0x0A, 6, "G"},
	{0x05, 7, "B"}, {0x0B, 8, "H"}, {0x11, 9, "N"}, {0x0D, 10, "J"}, {0x10, 11, "M"},
	{0x14, 12, "Q"}, {0x1F, 13, "2"}, {0x1A, 14, "W"}, {0x20, 15, "3"}, {0x08, 16, "E"}, {0x15, 17, "R"}, {0x22, 18, "5"},
	{0x17, 19, "T"}, {0x23, 20, "6"}, {0x1C, 21, "Y"}, {0x24, 22, "7"}, {0x18, 23, "U"},
	{0x0C, 24, "I"}, {0x26, 25, "9"}, {0x12, 26, "O"}, {0x27, 27, "0"}, {0x13, 28, "P"}, {0x2F, 29, "["}, {0x2E, 30, "="}, {0x30, 31, "]"},
	// The rest of the lower row are notes that the upper one has as well.
	{0x36, 12, ""}, {0x0F, 13, ""}, {0x37, 14, ""}, {0x33, 15, ""}, {0x38, 16, ""},
}

// The number of a piano key for a key of the keyboard
letter_find :: proc "contextless" (usage: u8) -> (above: u8, ok: bool) {
	for letter in g_letters {
		if letter.usage == usage {
			return letter.above, true
		}
	}
	return
}

is_black :: proc "contextless" (above: int) -> bool {
	return u32(0b0101_0100_1010) >> u32(above % 12) & 1 != 0
}
