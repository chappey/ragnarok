/*
What the editor and the kernel tell each other. The text is edited where the kernel put it, and the
desktop has no part in this memory. Only the one whose turn it is touches it. Nuggets 11
*/
package edit_shared

import files "lib:proto/fs"
import "lib:proto/window"

// A handle, after those of every program
KERNEL :: window.CHANGED + 1

TEXT_BYTES_MOST :: 4 * 1024 * 1024 // our choice

Step :: enum u32 {
	Closed, // there is no text yet
	Edit, // the text is the editor's: at first, and after a Save
	Save, // to the kernel: write the text to its file
	Close, // to the kernel: that was all
}

// Behind it, at these offsets: the font, and the window with its picture.
Document :: struct #align (4096) {
	step:         Step,
	error:        files.Error, // of the Save
	size:         u32, // of the text
	path_count:   u32,
	path:         [files.PATH_BYTES_MOST]u8,
	// Set before the start
	font_at:      u64,
	font_bytes:   u64,
	window_at:    u64,
	window_bytes: u64,
	clock_start:  u64, // the TSC at 0
	clock_khz:    u64,
	text:         Text,
}

Text :: struct #align (4096) {
	bytes: [TEXT_BYTES_MOST]u8,
}
