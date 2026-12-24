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
		"`Super+R` and a few letters open anything. It does",
		"sums, `= 6 * 7`, finds files, `/edda`, and takes",
		"orders, `> theme light`. That last one is for owls.",
	}, .Launcher},
	{"Tiles that float", {
		"Windows tile by themselves. `Super+V` floats one, to",
		"drag with `Super` held. `Super+H J K L` moves the focus.",
		"`Super+Shift+F` makes it big, `Super+M` puts it away.",
	}, .Float},
	{"The terminal", {
		"`Super+Q`, and you are in. `splash` is for the show,",
		"`hw` tells what this machine is made of, and there is",
		"a script to take apart: `1:/samples/pictures.rk`.",
	}, .Terminal},
	{"The web", {
		"`browse` runs no scripts at all, so pages hold still.",
		"`f` puts letters on links, `Ctrl+D` keeps a page in",
		"the bookmarks bar, and `R` leaves only the text.",
	}, .Browse},
	{"Documents", {
		"`read` opens PDFs and books: `Tab` for the contents,",
		"`i` for dark pages. Try the poem that this system is",
		"named after: `1:/samples/voluspa_edda.pdf`.",
	}, .Read},
	{"Pictures and sound", {
		"`Super+S` saves the screen, `Super+Shift+S` a part.",
		"`0:/wallpapers/aurora.png` is good to look at, and",
		"`0:/music/valkyries.flac` is good to ride to.",
	}, .Picture},
}

Tip :: struct {
	keys, does: string,
}

TIPS_MOST :: 7

Tips :: struct {
	program: string,
	tips:    [TIPS_MOST]Tip, // fewer end with an empty one
}

// The first is for the desktop, and for programs that are not here.
@(rodata)
g_tips := [?]Tips {
	{"The desktop", {
		0 = {"Super+R", "open anything, also with = / @ >"},
		1 = {"Super+Q, E", "a terminal, or your files"},
		2 = {"Super+C", "close the window"},
		3 = {"Alt+Tab", "switch windows"},
		4 = {"Super+V, F", "float it, or give it the whole screen"},
		5 = {"Super+S", "save a picture. With Shift, of a part"},
		6 = {"Super+/", "all of these keys"},
	}},
	{"browse", {
		0 = {"Ctrl+L", "type an address, or words to search for"},
		1 = {"f, F", "letters on links: go there, or open behind"},
		2 = {"Ctrl+D", "keep the page as a bookmark"},
		3 = {"Ctrl+Shift+B", "show or hide the bookmarks bar"},
		4 = {"Ctrl+H, J", "the history, or the downloads"},
		5 = {"R", "reader mode: nothing but the text"},
		6 = {"/", "find in the page"},
	}},
	{"read", {
		0 = {"Tab", "the contents"},
		1 = {"d", "two pages side by side, as in a book"},
		2 = {"t", "all pages as small pictures"},
		3 = {"m, '", "set a mark, or go to it, with a letter"},
		4 = {"i", "dark pages, or light ones"},
		5 = {"/", "find, then n and N"},
		6 = {"r", "read it again. It also follows changes"},
	}},
	{"edit", {
		0 = {"i, Escape", "type (INS), and back (NOR)"},
		1 = {"v, x, %", "select (SEL), a line, or all"},
		2 = {"C, s", "one more cursor, or one at each match"},
		3 = {"mm, ms, mi", "other bracket, surround, select inside"},
		4 = {"Space f b /", "pick a file, an open one, or a line"},
		5 = {"Space w", "split the window, with v or s"},
		6 = {":w, :q", "save, or quit"},
	}},
	{"files", {
		0 = {"Tab", "a second folder beside this one"},
		1 = {"p, g", "the preview, or tiles with pictures"},
		2 = {"b, B", "go to the places, or pin a folder there"},
		3 = {"Space, R", "mark some, and rename them all"},
		4 = {"c, m", "copy or move to the other side"},
		5 = {"s, i", "the order, or all about one"},
		6 = {"/", "show only names with that"},
	}},
	{"paint", {
		0 = {"m", "select a part, to move or turn it"},
		1 = {"g, i", "fill, or take a color from the picture"},
		2 = {"N, v", "one more layer, or hide this one"},
		3 = {"PgUp, PgDn", "the layer above, or below"},
		4 = {"+, G", "up to 32 times as large, with a grid"},
		5 = {"[, ]", "a smaller brush, or a larger one"},
		6 = {"Ctrl+Z, S", "undo, or save"},
	}},
	{"terminal", {
		0 = {"help", "all there is to type"},
		1 = {"splash", "this machine, beside an emblem"},
		2 = {"shell x.rk", "run a script"},
		3 = {"Ctrl+R", "look for an earlier line"},
		4 = {"Ctrl+Shift+F", "find in what was printed"},
		5 = {"Tab", "finish the word"},
		6 = {"Ctrl+C", "stop it"},
	}},
	{"view", {
		0 = {"n, p", "the next picture, or the one before"},
		1 = {"Space", "a slideshow"},
		2 = {"i", "all about it, with a histogram"},
		3 = {"[, ]", "darker, or lighter"},
		4 = {"x, r", "cut out a part, or turn it"},
		5 = {"s", "save a copy"},
	}},
	{"play", {
		0 = {"Space", "pause, or go on"},
		1 = {"n, p", "the next one, or the one before"},
		2 = {"+, -", "louder, or softer"},
		3 = {"<, >", "slower, or faster, at the same pitch"},
		4 = {"[, ]", "mark a part. b repeats it, x saves it"},
		5 = {"v", "the spectrum"},
		6 = {"z, l", "shuffle, or repeat"},
	}},
	{"record", {
		0 = {"r", "record, or stop"},
		1 = {"x, a", "a part of the screen, or all of it"},
		2 = {"b, s", "keep the last seconds, and save them"},
		3 = {"t", "count down before it begins"},
		4 = {"-, +", "softer, or louder, in the file"},
		5 = {"m", "without sound"},
		6 = {"Enter", "play what was recorded"},
	}},
	{"notes", {
		0 = {"n", "a new note"},
		1 = {"a, o", "add lines at the end, or below this one"},
		2 = {"Space", "tick a task off"},
		3 = {"/", "find a note"},
		4 = {"u", "take the last change back"},
		5 = {"e", "open it in edit"},
	}},
	{"calc", {
		0 = {"Enter", "work it out"},
		1 = {"Up, Down", "earlier lines"},
		2 = {"ans", "the last result, to go on with"},
		3 = {"Tab", "whole numbers in hex and binary"},
		4 = {"Ctrl+Y", "copy the result"},
	}},
	{"monitor", {
		0 = {"Tab", "from the threads to the interrupts"},
		1 = {"s", "another order"},
		2 = {"j, k", "down, or up"},
	}},
	{"storage", {
		0 = {"Enter, h", "into a folder, or out of it"},
		1 = {"d", "delete, after a question"},
		2 = {"R", "count all of it again"},
	}},
	{"glyphs", {
		0 = {"/", "find by number, block or paste"},
		1 = {"y", "copy the character"},
		2 = {"[, ]", "the block before, or the next"},
		3 = {"h j k l", "from one to another"},
	}},
	{"inspect", {
		0 = {"i", "change bytes, and Escape to stop"},
		1 = {"Tab", "bytes, or their letters"},
		2 = {"/", "find text, or bytes with x:"},
		3 = {":", "go to a place"},
		4 = {"u, U", "undo, or redo"},
		5 = {":w", "save"},
	}},
	{"compare", {
		0 = {"n, p", "the next difference, or the one before"},
		1 = {"w", "side by side, or one below the other"},
		2 = {"h, l", "along lines that are too long"},
		3 = {"g, G", "the start, or the end"},
	}},
	{"calendar", {
		0 = {"a", "add an event"},
		1 = {"t", "today"},
		2 = {"[, ]", "the month before, or the next"},
		3 = {"Tab, d", "pick an event, and delete it"},
	}},
	{"clock", {
		0 = {"w, s, t", "the world, a stopwatch, or a timer"},
		1 = {"Space", "start, or pause"},
		2 = {"l, r", "take a lap, or begin anew"},
		3 = {"1 to 3", "a timer of 5, 15, or 25 minutes"},
	}},
	{"maps", {
		0 = {"h j k l", "move. With Shift, further"},
		1 = {"+, -", "closer, or further away"},
		2 = {"a", "put a pin"},
		3 = {"p, P", "the next pin, or the one before"},
	}},
	{"settings", {
		0 = {"j, k", "another section, or row"},
		1 = {"Enter", "go into a section, and Escape to leave"},
		2 = {"h, l", "change what is picked"},
	}},
	{"doom", {
		0 = {"Ctrl", "fire. The mouse works too"},
		1 = {"Space", "open doors, and press things"},
		2 = {"Shift", "run. You will want to"},
		3 = {"Tab", "the map"},
		4 = {"Super", "get the mouse back"},
		5 = {"Escape", "the menu"},
	}},
}

@(rodata)
g_shortcuts := Tips{"Windows and desktops", {
	0 = {"Super+1 to 0", "a desktop. With Shift, take the window"},
	1 = {"Super+H J K L", "the window beside. With Shift, swap"},
	2 = {"Super+Shift+F", "as large as can be, below the bar"},
	3 = {"Super+M", "put it away. With Shift, see those"},
	4 = {"Super+`", "the scratchpad"},
	5 = {"Super+N", "what was notified"},
	6 = {"Super+Escape", "restart, or switch off"},
}}

// For the program with the keys
tips_now :: proc "contextless" () -> ^Tips {
	if g_desktop {
		return &g_shortcuts
	}
	program := ipc.name_text(&g_focus)
	for &t in g_tips[1:] {
		if t.program == program {
			return &t
		}
	}
	return &g_tips[0]
}
