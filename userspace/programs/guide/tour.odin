package guide

import "lib:ipc"

// What the guide has to say. A word between two ` is a key, or something to type.

Step :: struct {
	title: string,
	lines: [3]string,
	deed:  ipc.Deed, // that it waits for, and that [Try it] does
}

@(rodata)
g_steps := [?]Step {
	{"The bar", {
		"`Super+1` to `Super+0` are ten desktops, for those",
		"who tidy up by looking away. The bar has the load,",
		"network, sound and a clock with a bell. Click them.",
	}, .Bar},
	{"The launcher", {
		"`Super+R` and a few letters open anything. It also",
		"does sums, `= 6 * 7`, and finds files, `/edda`.",
		"One of those is the answer to everything.",
	}, .Launcher},
	{"Tiles that float", {
		"Windows tile by themselves. `Super+V` floats one, to",
		"drag with `Super` held. `Super+H J K L` moves the focus.",
		"`Super+Shift+F` makes it big, `Super+M` puts it away.",
	}, .Float},
	{"The terminal", {
		"`Super+Q`, and you are in. `splash` is for the show,",
		"`hw` tells what this machine is made of, and there",
		"are scripts in `1:/samples` to take apart.",
	}, .Terminal},
	{"The web", {
		"`browse` runs no scripts at all, so pages hold still.",
		"`Ctrl+D` keeps one in the bookmarks bar, and `R`",
		"leaves nothing but the text.",
	}, .Browse},
	{"Documents", {
		"`read` opens PDFs and books: `Tab` for the contents,",
		"`i` for dark pages. It follows a file that changes.",
		"Try the poem that this system is named after.",
	}, .Read},
	{"Pictures", {
		"`Super+S` saves the screen, `Super+Shift+S` a part",
		"of it. `record` makes a video, and `view` and `play`",
		"show what you caught. Say cheese.",
	}, .Picture},
}

Tip :: struct {
	keys, does: string,
}

TIPS_MOST :: 6

Tips :: struct {
	program: string,
	tips:    [TIPS_MOST]Tip, // fewer end with an empty one
}

// The first is for the desktop, and for programs that are not here.
@(rodata)
g_tips := [?]Tips {
	{"The desktop", {
		{"Super+R", "open anything"},
		{"Super+Q", "a terminal"},
		{"Super+C", "close the window"},
		{"Alt+Tab", "switch windows"},
		{"Super+V", "float it, or tile it again"},
		{"Super+/", "all of these keys"},
	}},
	{"browse", {
		{"Ctrl+L", "type an address, or words to search for"},
		{"f", "letters on links, to follow one"},
		{"Ctrl+T, Ctrl+H", "another tab, or the history"},
		{"Ctrl+D", "keep the page as a bookmark"},
		{"Ctrl+Shift+B", "show or hide the bookmarks bar"},
		{"/", "find in the page"},
	}},
	{"read", {
		{"Tab", "the contents"},
		{"d", "two pages side by side"},
		{"t", "all pages, to choose one"},
		{"/", "find, then n and N"},
		{"m, '", "set a mark, or go to it, with a letter"},
		{"i", "dark pages, or light ones"},
	}},
	{"edit", {
		{"i", "type (INS), and Escape to stop (NOR)"},
		{"w, x, %", "select a word, a line, or all"},
		{"d, c, y, p", "cut, change, copy, or paste it"},
		{"C, s", "one more cursor, or one at each match"},
		{"Space", "files, symbols, and split windows"},
		{"Ctrl+S", "save, and Ctrl+Q to quit"},
	}},
	{"files", {
		{"Enter", "open, and h to go back"},
		{"p, g", "a preview, or tiles with pictures"},
		{"Space", "mark one for what comes next"},
		{"R", "rename all that are marked"},
		{"s, i", "the order, or all about one"},
		{"Tab", "a second folder beside this one"},
	}},
	{"paint", {
		{"b, e, g", "brush, eraser, or fill"},
		{"m", "select a part, to move or turn it"},
		{"N, v", "one more layer, or hide this one"},
		{"[, ]", "a smaller brush, or a larger one"},
		{"Ctrl+Z", "undo, and Ctrl+Y to redo"},
		{"Ctrl+S", "save"},
	}},
	{"terminal", {
		{"help", "all there is to type"},
		{"Tab", "finish the word"},
		{"Ctrl+R", "look for an earlier line"},
		{"Ctrl+Shift+F", "find in what was printed"},
		{"Ctrl+C", "stop it"},
		{"Ctrl+L", "a clear view"},
	}},
	{"view", {
		{"n, p", "the next picture, or the one before"},
		{"Space", "a slideshow"},
		{"i", "all about it, with a histogram"},
		{"[, ]", "darker, or lighter"},
		{"x, r", "cut out a part, or turn it"},
		{"s", "save a copy"},
	}},
	{"play", {
		{"Space", "pause, or go on"},
		{"n, p", "the next one, or the one before"},
		{"+, -", "louder, or softer"},
		{"<, >", "slower, or faster, at the same pitch"},
		{"[, ]", "mark a part. b repeats it, x saves it"},
		{"v", "the spectrum"},
	}},
	{"record", {
		{"r", "record, or stop"},
		{"x", "choose a part of the screen"},
		{"a", "all of the screen again"},
		{"b, s", "keep the last seconds, and save them"},
		{"-, +", "softer, or louder, in the file"},
		{"m", "without sound"},
	}},
	{"glyphs", {
		{"/", "find by number, block or paste"},
		{"y", "copy the character"},
		{"[, ]", "the block before, or the next"},
		{"h j k l", "from one to another"},
		{},
		{},
	}},
	{"paint", {
		{"1 to 8", "the tools"},
		{"[, ]", "a thinner, or a thicker brush"},
		{"#", "any color, by its number"},
		{"u, U", "undo, or redo"},
		{"+, -", "closer, or further away"},
		{"Ctrl+S", "save"},
	}},
	{"inspect", {
		{"i", "change bytes, and Escape to stop"},
		{"Tab", "bytes, or their letters"},
		{"/", "find text, or bytes with x:"},
		{":", "go to a place"},
		{"u", "undo"},
		{":w", "save"},
	}},
	{"compare", {
		{"n, p", "the next difference, or the one before"},
		{"w", "side by side, or one below the other"},
		{"h, l", "along lines that are too long"},
		{"g, G", "the start, or the end"},
		{},
		{},
	}},
	{"doom", {
		{"Ctrl", "fire. The mouse works too"},
		{"Space", "open doors, and press things"},
		{"Shift", "run. You will want to"},
		{"Tab", "the map"},
		{"Super", "get the mouse back"},
		{"Escape", "the menu"},
	}},
}

// For the program with that name
tips_find :: proc "contextless" (program: string) -> ^Tips {
	for &t in g_tips[1:] {
		if t.program == program {
			return &t
		}
	}
	return &g_tips[0]
}
