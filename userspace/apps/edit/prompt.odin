package edit

import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:text/regex"
import "lib:ui/keys"

// The last line: commands, and what else is typed there.

PROMPTS :: bit_set[Mode]{.Command, .Search, .Line, .Open, .Find, .With, .Narrow, .Split, .Keep, .Drop}
@(private="file")
SHOWN_AT_ONCE :: bit_set[Mode]{.Search, .Narrow, .Split, .Keep, .Drop} // what they select

PROMPT_BYTES :: ipc.PATH_BYTES_MOST + 16 // a path, and the command in front of it

g_prompt: [PROMPT_BYTES]u8
g_prompt_count: int
g_prompt_typed: int // bytes of it, by the user and not by Tab
@(private="file")
g_completion: int // which command Tab has put there, or -1

@(private="file")
g_before: struct { // the prompt
	selections: Selections,
	b:          ^Buffer,
	top:        int,
	mode:       Mode,
}
@(private="file")
g_last_command: [PROMPT_BYTES]u8
@(private="file")
g_last_command_count: int

prompt_begin :: proc "contextless" (mode: Mode) {
	if g_mode in PROMPTS {
		prompt_leave()
	}
	b := &g_before
	b.mode = .Select if g_mode == .Select else .Normal
	mode_set(mode)
	selections_copy(&b.selections, selections())
	b.b, b.top = g, v.top
	g_pending, g_times = .None, 0
	prompt_fill("")
	if mode == .Find { // most often it is what was looked for just now
		prompt_fill(string(g_search[:g_search_count]))
		pattern_set(string(g_prompt[:g_prompt_count]))
	}
}

@(private="file")
prompt_fill :: proc "contextless" (text: string) {
	g_prompt_count = copy(g_prompt[:], text)
	g_prompt_typed, g_completion = g_prompt_count, -1
}

// Goes back to what was selected before the prompt, if it has changed that.
prompt_leave :: proc "contextless" () {
	if g_mode in SHOWN_AT_ONCE {
		before_restore()
		g_marking = false
	}
}

@(private="file")
before_restore :: proc "contextless" () {
	if g_before.b == g {
		selections_copy(selections(), &g_before.selections)
		selections_fix(selections())
		v.top = min(g_before.top, g.count)
	}
}

// The mode that the prompt was opened in
@(private="file")
mode_before :: proc "contextless" () {
	if g_before.mode == .Select && !g_classic {
		g_mode = .Select
	} else {
		mode_rest()
	}
}

// Adds what is typed or pasted, but for control characters: all of it or nothing, as a part of a path is another path.
prompt_add :: proc "contextless" (text: string) {
	count := 0
	for i in 0 ..< len(text) {
		count += 1 if text[i] >= ' ' && text[i] != 0x7F else 0
	}
	if g_prompt_count + count > len(g_prompt) {
		status_set("Too long") // short, as the text takes most of the line
		return
	}
	for i in 0 ..< len(text) {
		if text[i] >= ' ' && text[i] != 0x7F {
			g_prompt[g_prompt_count] = text[i]
			g_prompt_count += 1
		}
	}
	g_prompt_typed, g_completion = g_prompt_count, -1
	prompt_changed()
}

// The end of what is typed, which is what matters, with no more characters than there are cells for it.
prompt_end_of :: proc "contextless" (room: int) -> string {
	text := string(g_prompt[:g_prompt_count])
	from, left := len(text), max(room, 0)
	for from > 0 && left > 0 {
		for from -= 1; from > 0 && text[from] & 0xC0 == 0x80; {
			from -= 1
		}
		left -= 1
	}
	return text[from:]
}

// Shows what the pattern does so far.
prompt_changed :: proc "contextless" () {
	text := string(g_prompt[:g_prompt_count])
	if g_mode == .Pick {
		picker_changed()
		return
	}
	if g_mode == .Find {
		pattern_set(text)
	}
	if g_mode not_in SHOWN_AT_ONCE {
		return
	}
	before_restore()
	mode := g_mode
	if error := pattern_set(text); error != .None {
		g_message = regex.error_text(error)
	} else if g_marking {
		g_message = ""
		if mode == .Search {
			g_mode = g_before.mode
			search(forward = true, us = PREVIEW_US)
		} else if !selections_match(mode, text, PREVIEW_US) {
			g_message = "Not found"
		}
	}
	g_mode = mode
}

prompt_key :: proc "contextless" (pressed: keys.Key) {
	switch pressed {
	case keys.ESCAPE:
		prompt_end()
	case keys.BACKSPACE:
		if g_prompt_count == 0 {
			prompt_end()
			return
		}
		for g_prompt_count -= 1; g_prompt_count > 0 && g_prompt[g_prompt_count] & 0xC0 == 0x80; { // a whole character
			g_prompt_count -= 1
		}
		g_prompt_typed, g_completion = g_prompt_count, -1
		prompt_changed()
	case keys.CONTROL | 'u':
		prompt_fill("")
		prompt_changed()
	case keys.UP:
		if g_mode == .Command {
			prompt_fill(string(g_last_command[:g_last_command_count]))
		} else if g_mode in SHOWN_AT_ONCE {
			prompt_fill(string(g_search[:g_search_count]))
			prompt_changed()
		}
	case keys.TAB:
		if g_mode == .Command {
			command_complete(-1 if g_typing.modifiers & keys.SHIFT_BITS != 0 else 1)
		}
	case '\n': prompt_take()
	case ' ' ..= '~':
		typed := [1]u8{u8(pressed)}
		prompt_add(string(typed[:]))
	}
}

@(private="file")
prompt_end :: proc "contextless" () {
	prompt_leave()
	g_marking = false
	mode_before()
}

@(private="file")
prompt_take :: proc "contextless" () {
	was, text := g_mode, string(g_prompt[:g_prompt_count])
	if was in SHOWN_AT_ONCE {
		before_restore()
		if text == "" { // the last one again
			g_marking = false
			text = string(g_search[:g_search_count])
		} else if error := pattern_set(text); error != .None {
			mode_before()
			status_set(regex.error_text(error))
			return
		} else {
			g_search_count = copy(g_search[:], text)
		}
		mode_before()
		if was == .Search {
			search_again(forward = true, times = 1)
			return
		}
		if text == "" {
			status_set("There is nothing to look for")
			return
		}
		pattern_set(text)
		if !selections_match(was, text, SEARCH_US) {
			status_set("Not found")
		}
		return
	}
	mode_before()
	#partial switch was {
	case .Line:
		if text != "" {
			line_go(text)
		}
	case .Open:
		if text != "" {
			path_open(text)
		}
	case .Find: find_take(text)
	case .With: with_take(text)
	case .Command:
		g_last_command_count = copy(g_last_command[:], text)
		command(text)
	}
}

line_go :: proc "contextless" (text: string) {
	line, ok := strconv.parse_u64(text)
	if !ok {
		status_set("Unknown command")
		return
	}
	jump_note()
	cursor_go(line_move(0, int(min(line, TEXT_MOST)) - 1))
}

// -- Commands --

Command :: struct {
	name, about: string,
}

@(private="file", rodata)
g_commands := [?]Command {
	{"w", "save, or :w path for a text without a file"},
	{"saveas", "save as another file, which you choose"},
	{"w!", "save over what is on the disk"},
	{"q", "close this view, or the file"},
	{"q!", "the same, and drop its changes"},
	{"wq", "save and close"},
	{"wa", "save all"},
	{"qa", "end, if all is saved"},
	{"qa!", "end, and drop all changes"},
	{"o", "path: open a file, or choose one"},
	{"n", "the next file"},
	{"p", "the file before"},
	{"bc", "close this file"},
	{"bc!", "the same, and drop its changes"},
	{"goto", "number: go to a line"},
	{"vs", "split the view, side by side"},
	{"hs", "split the view, one above the other"},
	{"sort", "sort the selections, or the selected lines"},
	{"sort!", "the same, the other way around"},
	{"reflow", "width: break the selected lines anew"},
	{"decode", "encoding: read the file as that, such as koi8-r"},
	{"encode", "encoding: save it as that from now on"},
	{"reload", "read the file again, if there are no changes"},
	{"set", "wrap, numbers, relative, guides, tabwidth=N, indent=N, classic"},
}

// The commands that begin with what was typed, one after the other. Start with `at` 0.
command_next :: proc "contextless" (at: ^int) -> (c: ^Command, ok: bool) {
	typed := string(g_prompt[:g_prompt_typed])
	for at^ < len(g_commands) {
		c = &g_commands[at^]
		at^ += 1
		if len(c.name) >= len(typed) && c.name[:len(typed)] == typed {
			return c, true
		}
	}
	return nil, false
}

// Which of those Tab has put into the prompt, or -1.
command_completed :: proc "contextless" () -> int {
	return g_completion
}

@(private="file")
command_complete :: proc "contextless" (by: int) {
	count, at := 0, 0
	for _ in command_next(&at) {
		count += 1
	}
	if count == 0 {
		return
	}
	g_completion = (g_completion + by + count) % count if g_completion >= 0 || by > 0 else count - 1
	at = 0
	for i := 0; ; i += 1 {
		c := command_next(&at) or_break
		if i == g_completion {
			g_prompt_count = copy(g_prompt[:], c.name)
			break
		}
	}
}

command :: proc "contextless" (text: string) {
	name, rest := text, ""
	for i in 0 ..< len(text) {
		if text[i] == ' ' {
			name, rest = text[:i], text[i + 1:]
			break
		}
	}
	for rest != "" && rest[0] == ' ' {
		rest = rest[1:]
	}
	for rest != "" && rest[len(rest) - 1] == ' ' {
		rest = rest[:len(rest) - 1]
	}
	switch name {
	case "":
	case "w", "write":
		if rest != "" {
			save_as(rest)
		} else {
			save()
		}
	case "w!", "write!": save(force = true)
	case "saveas": choose_save()
	case "wa":
		if save_all() {
			status_set("Saved all")
		}
	case "wqa", "xa":
		if save_all() {
			tabs_close()
		}
	case "e!", "reload", "rl":
		if g.slot == nil {
			status_set("This text has no file yet")
		} else if name != "e!" && is_unsaved(g) {
			status_set("There are changes: ':w' saves them, ':e!' drops them")
		} else if trouble, _ := disk_read(); trouble != "" {
			status_set(trouble)
		}
	case "q", "quit":   close(discard = false)
	case "q!", "quit!": close(discard = true)
	case "qa": tabs_close()
	case "qa!": ipc.exit()
	case "wq", "x":
		if save() {
			close(discard = false)
		}
	case "o", "open", "e", "edit":
		if rest == "" && has_folder() {
			picker_open(.Files)
		} else if rest == "" {
			choose_open()
		} else {
			path_open(rest)
		}
	case "n", "bn":   tab_show((g_tab + 1) % g_tab_count)
	case "p", "bp":   tab_show((g_tab + g_tab_count - 1) % g_tab_count)
	case "bc":  tab_close(discard = false)
	case "bc!": tab_close(discard = true)
	case "vs":
		view_split(beside = true)
		if rest != "" {
			path_open(rest)
		}
	case "hs", "sp":
		view_split(beside = false)
		if rest != "" {
			path_open(rest)
		}
	case "goto", "g": line_go(rest)
	case "decode": decode_as(rest)
	case "encode": encode_as(rest)
	case "sort":   pieces_sort(reverse = rest == "-r" || rest == "--reverse")
	case "sort!":  pieces_sort(reverse = true)
	case "reflow":
		width, ok := strconv.parse_u64(rest)
		lines_reflow(int(clamp(width, 10, 1000)) if ok else REFLOW_WIDTH)
	case "set":    option_set(rest)
	case: line_go(text)
	}
}

@(private="file")
save_all :: proc "contextless" () -> bool {
	was := g
	for i in 0 ..< g_tab_count {
		if is_unsaved(g_tabs[i]) {
			tab_show(i)
			if !save() {
				return false // to see which it was
			}
		}
	}
	buffer_show(was)
	return true
}

// -- What the user can choose, until the editor ends --

g_numbers := true
g_absolute: bool // each line has its own number, instead of how far it is to the one with the cursor
g_guides := true // lines that show the indentation

@(private="file")
option_set :: proc "contextless" (text: string) {
	@(static) message: [64]u8
	name, rest := text, ""
	for i in 0 ..< len(text) {
		if text[i] == '=' || text[i] == ' ' {
			name, rest = text[:i], text[i + 1:]
			break
		}
	}
	number, is_number := strconv.parse_u64(rest)
	switch name {
	case "tabwidth", "tw":
		if !is_number || number < 1 || number > INDENT_MOST {
			status_set("A tab is 1 to 16 columns wide")
			return
		}
		g_tab_width = int(number)
		columns_forget()
		status_set(fmt.bprintf(message[:], "A tab is %i columns wide", g_tab_width))
		return
	case "indent":
		if rest != "tab" && (!is_number || number > INDENT_MOST) {
			status_set("Indentation is 1 to 16 spaces, or 'tab'")
			return
		}
		g.indent = int(number)
		status_set("This file is indented with tabs" if number == 0 else fmt.bprintf(message[:], "This file is indented with %i spaces", number))
		return
	}
	wanted := !(rest == "off" || rest == "false" || rest == "0")
	toggles := rest == ""
	if len(name) > 2 && name[:2] == "no" {
		name, wanted, toggles = name[2:], false, false
	}
	option: ^bool
	switch name {
	case "wrap":              option = &g_wrap
	case "numbers", "number": option = &g_numbers
	case "guides":            option = &g_guides
	case "relative":
		g_absolute = !g_absolute if toggles else !wanted
		status_set("Lines have their own numbers" if g_absolute else "Numbers count from the cursor")
		return
	case "classic":
		on := !g_classic if toggles else wanted
		if on != g_classic {
			classic_set(on)
		}
		return
	case:
		status_set("There is: wrap, numbers, relative, guides, tabwidth=N, indent=N, classic")
		return
	}
	option^ = !option^ if toggles else wanted
	columns_forget()
	status_set(fmt.bprintf(message[:], "%s is %s", name, "on" if option^ else "off"))
}

@(private="file")
classic_set :: proc "contextless" (on: bool) {
	if on {
		mode_set(.Normal)
		g_classic = true
		insert_when_classic()
		status_set("Typing always types now. Ctrl+E is for commands, and ':set noclassic' ends this")
	} else {
		for &r in ranges() {
			r = range_closed(r)
		}
		g_classic = false
		g_mode = .Normal
		selections_fix(selections())
		status_set("Back to modes: 'i' types, Escape ends that")
	}
}

// The width of the rows is another one, so cursors that move up and down begin anew.
@(private="file")
columns_forget :: proc "contextless" () {
	for &view in g_views {
		view.left = 0
		for &r in view.ranges[:view.count] {
			r.column = -1
		}
	}
	for &b in g_buffers {
		for &r in b.kept.ranges[:b.kept.count] {
			r.column = -1
		}
	}
}