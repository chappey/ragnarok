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
		"Windows tile by themselves. `Super+V` floats one; pull",
		"its edges, or `Super+Ctrl+H J K L`, to resize any.",
		"`Super+drag` moves it. `Super+Shift+F` makes it big.",
	}, .Float},
	{"The terminal", {
		"`Super+Q`, and you are in. `splash` is for the show,",
		"`hw` tells what this machine is made of, and there is",
		"a script to take apart: `0:/samples/pictures.rk`.",
	}, .Terminal},
	{"The web", {
		"`browse` runs no scripts at all, so pages hold still.",
		"`f` puts letters on links, `Ctrl+D` keeps a page in",
		"the bookmarks bar, and `R` leaves only the text.",
	}, .Browse},
	{"Documents", {
		"`read` opens PDFs and books: `Tab` for the contents,",
		"`i` for dark pages. Try the poem that this system is",
		"named after: `0:/samples/voluspa_edda.pdf`.",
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
		4 = {"Super+V, F", "float (drag edge to size), or fill"},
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
		4 = {"/", "find, then n and N"},
		5 = {"o, O", "another file, here or from elsewhere"},
		6 = {"Ctrl+P", "a text as a PDF, to print or to send"},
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
		6 = {"/, o", "show only names with that, or open one with another app"},
	}},
	{"paint", {
		0 = {"m", "select a part, to move or turn it"},
		1 = {"g, i", "fill, or take a color from the picture"},
		2 = {"N, v", "one more layer, or hide this one"},
		3 = {"PgUp, PgDn", "the layer above, or below"},
		4 = {"+, G", "up to 32 times as large, with a grid"},
		5 = {"[, ]", "a smaller brush, or a larger one"},
		6 = {"Ctrl+S, S, O", "save, save elsewhere, or open"},
	}},
	{"sheet", {
		0 = {"=", "a formula. Arrows or clicks name cells"},
		1 = {"F2, F4", "change a cell, or put $ into a name"},
		2 = {"Ctrl+P", "pages as a PDF, to print or to send"},
		3 = {"Ctrl+D, R", "fill down, or to the right"},
		4 = {"Alt+A, Z", "sort by this column, or from the last"},
		5 = {"Alt+C", "a chart: bars, then lines, then none"},
		6 = {"Ctrl+Shift+S, O", "save elsewhere, or open from there"},
	}},
	{"terminal", {
		0 = {"help", "all there is to type"},
		1 = {"splash", "this machine, beside an emblem"},
		2 = {"Ctrl+R", "all that was typed before"},
		3 = {"Ctrl+Shift+F", "find in what was printed"},
		4 = {"Ctrl+Shift+M", "select with the keys. y copies"},
		5 = {"Tab", "finish the word"},
		6 = {"Ctrl+C", "stop it"},
	}},
	{"scene", {
		0 = {"1 2 3", "a monument, materials, or many tori"},
		1 = {"drag", "turn it. The right button moves it"},
		2 = {"Shift+w a s d", "fly there, with q and e down and up"},
		3 = {"w, m", "the wires, or another kind of light"},
		4 = {"s, c, x", "shadows, backs, or half of the pixels"},
		5 = {"Space, r", "stand still, or look from the front again"},
		6 = {"h", "hide the numbers"},
	}},
	{"view", {
		0 = {"n, p", "the next picture, or the one before"},
		1 = {"Space", "a slideshow"},
		2 = {"i", "all about it, with a histogram"},
		3 = {"[, ]", "darker, or lighter"},
		4 = {"x, r", "cut out a part, or turn it"},
		5 = {"s, S, O", "save a copy, save elsewhere, or open"},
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
		1 = {"Ctrl+D", "the note of today"},
		2 = {"p, Ctrl+P", "a preview, or the note as a PDF"},
		3 = {"f, b", "follow a [[link]], and go back"},
		4 = {"#, /", "find by a tag, or by words"},
		5 = {"a, o", "add lines at the end, or below this one"},
		6 = {"Space", "tick a task off"},
	}},
	{"calc", {
		0 = {"Enter", "work it out"},
		1 = {"5 km to mi", "units, also C to F, or MiB to GB"},
		2 = {"Tab", "for programmers, or graphs of x"},
		3 = {"PgUp, PgDn", "a graph from closer, or further away"},
		4 = {"Up, Down", "earlier lines"},
		5 = {"ans", "the last result, to go on with"},
		6 = {"Ctrl+Y", "copy the result"},
	}},
	{"monitor", {
		0 = {"Tab", "the next page"},
		1 = {"s, r", "sort by another column, or turn it around"},
		2 = {"/", "only threads with this in their name"},
		3 = {"c", "each core, or all together"},
		4 = {"p", "hold everything still"},
	}},
	{"storage", {
		0 = {"t", "a list, or a map"},
		1 = {"Enter, h", "into a folder, or out of it"},
		2 = {"o", "open it in files"},
		3 = {"d", "move it to the trash"},
		4 = {"R", "count all of it again"},
	}},
	{"glyphs", {
		0 = {"/", "find by number, block or paste"},
		1 = {"y", "copy the character"},
		2 = {"f", "keep it, or forget it"},
		3 = {"Tab", "the kept and recent ones"},
		4 = {"t", "the next font"},
		5 = {"[, ]", "the block before, or the next"},
	}},
	{"inspect", {
		0 = {"i", "change bytes, and Escape to stop"},
		1 = {"t", "the tree of its parts"},
		2 = {"f, b", "follow an offset, and go back"},
		3 = {"m, [, ]", "a bookmark, and from one to another"},
		4 = {"/", "find text, or bytes with x:"},
		5 = {"u, U", "undo, or redo"},
		6 = {":w", "save"},
	}},
	{"compare", {
		0 = {"n, p", "the next difference, or the one before"},
		1 = {"<, >", "copy the change to the other side"},
		2 = {"u, U", "undo, or redo"},
		3 = {"s", "save what was merged"},
		4 = {"z", "hide what is the same"},
		5 = {"w", "side by side, or one below the other"},
	}},
	{"calendar", {
		0 = {"m, w, a", "the month, the week, or an agenda"},
		1 = {"n", "a new event. Tab there repeats it"},
		2 = {"e, d", "change it, or delete it"},
		3 = {"Tab", "the next event of the day"},
		4 = {"c", "one category alone"},
		5 = {"t", "today"},
	}},
	{"clock", {
		0 = {"Tab", "the world, a stopwatch, or timers"},
		1 = {"Space", "start, or pause"},
		2 = {"n", "a new timer, such as Tea 4"},
		3 = {"p", "25 minutes of work, 5 of rest"},
		4 = {"l, r", "take a lap, or begin anew"},
		5 = {"c", "choose the cities"},
	}},
	{"maps", {
		0 = {"/", "go to 51.5 -0.12, or to a pin"},
		1 = {"m", "measure from place to place"},
		2 = {"+, -", "closer, or further away"},
		3 = {"a, d", "put a pin, or delete it"},
		4 = {"p, P", "the next pin, or the one before"},
		5 = {"h j k l", "move. With Shift, further"},
	}},
	{"settings", {
		0 = {"Tab", "the next section"},
		1 = {"j, k", "another section, or row"},
		2 = {"Enter", "go into a section, and Escape to leave"},
		3 = {"h, l", "change what is picked"},
	}},
	{"tetris", {
		0 = {"Up, z", "turn right, or left"},
		1 = {"Space", "drop it at once"},
		2 = {"c", "hold the piece for later"},
		3 = {"s", "the best games"},
		4 = {"p", "pause"},
	}},
	{"synth", {
		0 = {"z to m, q to ]", "the white keys of a piano, with the black ones above"},
		1 = {"Space", "record a loop, and let it repeat"},
		2 = {"Up, Down", "another sound"},
		3 = {"Tab, Enter", "chords, and one note after the other"},
		4 = {"Shift", "let the notes sound on"},
		5 = {"Ctrl+E", "the loops as a WAV file"},
	}},
	{"tracker", {
		0 = {"Space, Enter", "play the song, or this pattern again and again"},
		1 = {"z to m, q to ]", "write a note, with the sound that is picked"},
		2 = {"1, Delete", "end a note, or clear it"},
		3 = {"Ctrl+Up, Down", "another sound"},
		4 = {"F6, F8", "a new pattern, or a copy of this one"},
		5 = {"Ctrl+Z", "undo"},
	}},
	{"chess", {
		0 = {"Enter", "pick a piece, and put it down"},
		1 = {"d", "Casual, Club or Hard"},
		2 = {"u", "take a move back"},
		3 = {"m", "who plays"},
		4 = {"c", "copy the game as PGN"},
		5 = {"f", "turn the board"},
	}},
	{"mines", {
		0 = {"Space", "open a cell"},
		1 = {"f", "put a flag there"},
		2 = {"c", "open all around a number"},
		3 = {"1, 2, 3", "the level"},
		4 = {"4", "a board of any size"},
		5 = {"r", "a new game"},
	}},
	{"solitaire", {
		0 = {"Space", "deal"},
		1 = {"t", "show a move that helps"},
		2 = {"a", "send home all that can go"},
		3 = {"u", "undo"},
		4 = {"d", "one card, or three"},
		5 = {"s", "the statistics"},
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
	1 = {"Super+H J K L", "focus. Shift swaps, Ctrl resizes"},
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
