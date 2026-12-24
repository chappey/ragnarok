package terminal

import "lib:fmt"
import "lib:ipc"
import "lib:line"
import "lib:tool"

/*
Tab: finishes the word before the cursor as far as there is only one way to go on, and otherwise lists the
ways. The registry says what can stand there: a tool, an option, a file or a folder. Services 9.9
*/

NAMES_BYTES  :: 16 * 1024 // our choice: of names that are listed
ENTRIES_MOST :: 4096 // looked at in a folder, as a damaged one may have no end

// The part of a line that is being typed, taken apart as lib:shell does.
Typed :: struct {
	words:  []string, // before it, of the same command
	word:   string, // without its quotes
	start:  int, // where it begins in the line, with its quotes
	quote:  u8, // is open, or 0
	behind: bool, // | came before
	path:   bool, // or > or <
}

// The ways to go on.
g_ways: struct {
	count:        int,
	names:        [NAMES_BYTES]u8, // each with '/' or a space, which is what follows, and a 0
	used:         int,
	longest:      int,
	common:       [ipc.NAME_BYTES_MOST]u8, // how all of them begin
	common_count: int,
	last:         u8, // what follows the last one
}

complete :: proc "contextless" () {
	t := typed_read(line.text(&g_line)[:g_line.at])
	g_ways.count, g_ways.used, g_ways.longest, g_ways.common_count = 0, 0, 0, 0
	split := ways_find(&t) // what is before that is already right
	if g_ways.count == 0 {
		return
	}
	if g_ways.count > 1 && g_ways.common_count <= len(t.word) - split {
		ways_list()
		return
	}
	word_put(&t, t.word[:split], string(g_ways.common[:g_ways.common_count]))
}

typed_read :: proc "contextless" (text: string) -> (t: Typed) {
	@(static) bytes: [line.BYTES_MOST]u8
	@(static) words: [line.BYTES_MOST]string
	used, from, count := 0, 0, 0
	within := false
	for i in 0 ..< len(text) {
		c := text[i]
		next := text[i + 1] if i + 1 < len(text) else 0
		before := text[i - 1] if i > 0 else 0
		if t.quote == 0 && c == '(' && before == '$' { // a command within a word
			within, count = false, 0
			t.behind, t.path = false, false
			continue
		}
		ends := t.quote == 0 && (c == ' ' || c == '|' || c == '>' || c == '<' || c == ';' || (c == '&' && (next == '&' || before == '&')))
		if !ends {
			if !within {
				within, t.start, from = true, i, used
			}
			switch {
			case t.quote == c:                              t.quote = 0
			case t.quote == 0 && (c == '"' || c == '\''): t.quote = c
			case:
				bytes[used] = c
				used += 1
			}
			continue
		}
		if within {
			words[count] = string(bytes[from:used])
			count += 1
			within = false
			switch words[count - 1] {
			case "{", "!", "if", "else": count = 0 // a command follows
			}
		}
		if c == '>' || c == '<' {
			count, t.path = 0, true
		} else if c != ' ' {
			count, t.path = 0, false
			t.behind = c == '|' && next != '|' && before != '|'
		}
	}
	if !within {
		t.start, from = len(text), used
	}
	t.words, t.word = words[:count], string(bytes[from:used])
	return
}

// Fills g_ways, and returns how much of the word is before the part that they replace.
ways_find :: proc "contextless" (t: ^Typed) -> (split: int) {
	if t.path {
		return files_find(t.word, .Path) if len(t.words) == 0 else 0
	}
	if len(t.words) == 0 {
		if is_program(t.word) {
			return files_find(t.word, .Path)
		}
		names_find(t.word, only_streams = t.behind)
		return
	}
	entry: ^tool.Entry
	if id, ok := tool.tool_find(t.words[0]); ok {
		entry = &tool.tools[id]
	} else if app := tool.app_find(t.words[0]); app != nil {
		entry = app
	} else {
		return
	}
	reader := tool.Reader{entry = entry}
	for word in t.words[1:] {
		tool.word_read(&reader, word)
	}
	entry = reader.entry
	if reader.pending == nil && !reader.plain && len(t.word) > 0 && t.word[0] == '-' && len(entry.flags) > 0 {
		for flag in entry.flags {
			dashes := "-" if len(flag.name) == 1 else "--"
			way_add(t.word, ' ', dashes, flag.name)
		}
		return
	}
	if reader.pending == nil && len(entry.verbs) > 0 {
		for verb in entry.verbs {
			way_add(t.word, ' ', verb.name)
		}
		return
	}
	arg := tool.arg_at(entry, reader.operands)
	if reader.pending == nil && arg == nil {
		return
	}
	type := reader.pending.type if reader.pending != nil else arg.type
	if type == .Far_Path || type == .Far_Output || type == .Page {
		return files_find(t.word, .Path)
	}
	switch type {
	case .Text, .Number, .Host, .Url, .Page, .Far_Path, .Far_Output:
	case .Literal: way_add(t.word, ' ', arg.name)
	case .Tool:    names_find(t.word, only_streams = false)
	case .Path, .Folder, .Either, .Either_New, .Output, .Output_Folder:
		// Only the first part of a line is fed files.
		if !t.behind || reader.pending != nil || tool.is_given(arg^) {
			return files_find(t.word, type)
		}
	case .Program: return files_find(t.word, type)
	}
	return
}

names_find :: proc "contextless" (word: string, only_streams: bool) {
	for &t in tool.tools {
		if !only_streams || tool.reads_input(&t) {
			way_add(word, ' ', t.name)
		}
	}
	if !only_streams {
		for &a in tool.apps {
			way_add(word, ' ', a.name)
		}
	}
}

files_find :: proc "contextless" (word: string, type: tool.Type) -> (split: int) {
	@(static) p: Path
	split = path_last(word)
	if !path_read(&p, word[:split]) {
		return
	}
	f := volume_find(p.volume)
	if f == nil || ipc.fs_call(f, .Open, path_text(&p)) != .None || !f.channel.is_directory {
		return
	}
	for _ in 0 ..< ENTRIES_MOST {
		if ipc.fs_call(f, .Next) != .None {
			break
		}
		c := f.channel
		is_folder := bool(c.is_directory)
		if !tool.is_folder(type) || is_folder {
			way_add(word[split:], '/' if is_folder else ' ', string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)]))
		}
	}
	return
}

// Adds a name that begins with `word`, in either case. One that cannot be typed is no way to go on.
way_add :: proc "contextless" (word: string, follows: u8, parts: ..string) {
	w := &g_ways
	joined: [ipc.NAME_BYTES_MOST]u8
	count := 0
	for part in parts {
		count += copy(joined[count:], part)
	}
	name := joined[:count]
	if count < len(word) {
		return
	}
	for c, i in name {
		if c < ' ' || c > '~' || (i < len(word) && fmt.lower(c) != fmt.lower(word[i])) {
			return
		}
	}
	if w.count == 0 {
		w.common_count = copy(w.common[:], name)
	}
	same := 0
	for same < min(w.common_count, count) && fmt.lower(w.common[same]) == fmt.lower(name[same]) {
		same += 1
	}
	w.common_count, w.last = same, follows
	w.count += 1
	if w.used + count + 2 <= len(w.names) {
		w.used += copy(w.names[w.used:], name)
		w.names[w.used] = follows
		w.used += 2
		w.names[w.used - 1] = 0
		w.longest = max(w.longest, count)
	}
}

// The quotes that a name needs, or 0. No name has a " in it, and one with both a $ and a ' cannot be typed.
quote_for :: proc "contextless" (name: string) -> (quote: u8) {
	for c, i in name {
		switch c {
		case '$': return '\''
		case '\'', ' ', '|', '>', '<', ';', '&', ')': quote = '"'
		case '#', '{', '}': quote = '"' if i == 0 else quote
		}
	}
	return
}

// Puts the word into the line, in quotes if it needs any.
word_put :: proc "contextless" (t: ^Typed, before, name: string) {
	bytes: [line.BYTES_MOST + 4]u8
	quote := max(t.quote, quote_for(before), quote_for(name)) if t.quote != '"' else '"'
	if quote_for(name) == '\'' { // it has a $, which only means itself there
		quote = '\''
	}
	count := 0
	if quote != 0 {
		bytes[0], count = quote, 1
	}
	count += copy(bytes[count:len(bytes) - 2], before)
	count += copy(bytes[count:len(bytes) - 2], name)
	if g_ways.count == 1 {
		if g_ways.last == '/' {
			bytes[count] = '/'
			count += 1
		}
		if quote != 0 {
			bytes[count] = quote
			count += 1
		}
	}
	if !line.replace(&g_line, t.start, string(bytes[:count])) {
		return
	}
	if g_ways.count == 1 && g_ways.last == ' ' && g_line.at == g_line.count {
		line.replace(&g_line, g_line.at, " ")
	}
}

// Lists them below the line, in columns, and shows the line again.
ways_list :: proc "contextless" () {
	w := &g_ways
	out_color(.Plain)
	out_putc('\n')
	width := w.longest + 3
	columns := max((g_grid.columns if ipc.g_window != nil else 80) / width, 1)
	at, shown := 0, 0
	for name in ipc.word_next(w.names[:w.used], &at) {
		is_folder := name[len(name) - 1] == '/'
		out_color(.Folder if is_folder else .Plain)
		out_puts(name)
		shown += 1
		if shown % columns == 0 {
			out_putc('\n')
			continue
		}
		for _ in len(name) ..< width {
			out_putc(' ')
		}
	}
	out_color(.Plain)
	out_puts("\n" if shown % columns != 0 else "")
	if shown < w.count {
		out_puts("and ")
		out_u64(u64(w.count - shown))
		out_puts(" more\n")
	}
	prompt()
	line.redraw(&g_line)
}
