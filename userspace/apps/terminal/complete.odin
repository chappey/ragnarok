package terminal

import "lib:ipc"
import "lib:strings"
import "lib:system/registry"
import "lib:terminal/line"

/*
Tab: finishes the word before the cursor as far as there is only one way to go on, and otherwise lists the
ways. The registry says what can stand there: a utility, an option, a file or a folder. Behind a $ it is a variable of
lib:terminal/shell. If nothing begins like the word, what has it somewhere will do. [doc:services/09-terminal#9] (9.9)
*/

NAMES_BYTES  :: 16 * 1024 // our choice: of names that are listed
ENTRIES_MOST :: 4096 // looked at in a folder, as a damaged one may have no end
ABOUTS_MOST  :: 24 // our choice: ways that each have a line, with what they are about

// The part of a line that is being typed, taken apart as lib:terminal/shell does.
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
	names:        [NAMES_BYTES]u8, // each with '/' or a space, which is what follows, and a 0; what it is about, and a 0
	listed:       int, // that found room there
	abouts:       int, // of those, how many have one
	anywhere:     bool, // the word can be anywhere in a name
	used:         int,
	longest:      int,
	common:       [ipc.NAME_BYTES_MOST]u8, // how all of them begin
	common_count: int,
	last:         u8, // what follows the last one
}

complete :: proc "contextless" () {
	text := line.text(&g_line)[:g_line.at]
	t := typed_read(text)
	if variable_complete(text, t.quote) {
		return
	}
	split := 0
	for anywhere in ([2]bool{false, true}) {
		ways_clear(anywhere)
		split = ways_find(&t) // what is before that is already right
		if g_ways.count > 0 || len(t.word) == split {
			break
		}
	}
	if g_ways.count == 0 {
		return
	}
	common := string(g_ways.common[:g_ways.common_count])
	if g_ways.count > 1 && (g_ways.anywhere || len(common) <= len(t.word) - split || (t.word == "" && common == "-")) {
		ways_list()
		return
	}
	word_put(&t, t.word[:split], common)
}

@(private="file")
ways_clear :: proc "contextless" (anywhere: bool) {
	w := &g_ways
	w.count, w.used, w.longest, w.common_count, w.listed, w.abouts, w.anywhere = 0, 0, 0, 0, 0, 0, anywhere
}

// Finishes a name behind a $ or ${. False if there is none at the cursor.
@(private="file")
variable_complete :: proc "contextless" (text: string, quote: u8) -> bool {
	start := len(text)
	for start > 0 {
		switch text[start - 1] {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_':
			start -= 1
			continue
		}
		break
	}
	in_braces := start > 1 && text[start - 1] == '{' && text[start - 2] == '$'
	if quote == '\'' || start == 0 || !(in_braces || text[start - 1] == '$') {
		return false
	}
	ways_clear(anywhere = false)
	word := text[start:]
	m := &g_shell
	for &v in m.vars[:m.var_count] {
		value := string(m.values[v.from:][:v.count])
		way_add(word, 0, value, string(v.name[:v.name_count]))
	}
	way_add(word, 0, "what the last command left", "status")
	w := &g_ways
	switch {
	case w.count == 0:
	case w.count > 1 && w.common_count <= len(word): ways_list()
	case:
		line.replace(&g_line, start, string(w.common[:w.common_count]))
		if w.count == 1 && in_braces {
			line.replace(&g_line, g_line.at, "}")
		}
	}
	return true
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
	entry: ^registry.Entry
	if id, ok := registry.utility_find(t.words[0]); ok {
		entry = &registry.utilities[id]
	} else if app := registry.app_find(t.words[0]); app != nil {
		entry = app
	} else { // a program, a script, a procedure, or a value
		return files_find(t.word, .Path)
	}
	reader := registry.Reader{entry = entry}
	for word in t.words[1:] {
		registry.word_read(&reader, word)
	}
	entry = reader.entry
	takes_options := reader.pending == nil && !reader.plain
	if takes_options && len(t.word) > 0 && t.word[0] == '-' && len(entry.flags) > 0 {
		options_find(entry, t)
		return
	}
	if reader.pending == nil && len(entry.verbs) > 0 {
		for verb in entry.verbs {
			way_add(t.word, ' ', verb.about, verb.name)
		}
		return
	}
	arg := registry.arg_at(entry, reader.operands)
	if reader.pending == nil && arg == nil {
		if takes_options && t.word == "" {
			options_find(entry, t)
		}
		return
	}
	type := reader.pending.type if reader.pending != nil else arg.type
	if type == .Far_Path || type == .Far_Output || type == .Page {
		return files_find(t.word, .Path)
	}
	switch type {
	case .Text, .Number, .Host, .Url, .Page, .Far_Path, .Far_Output: // only the user knows, but there may be options
		if takes_options && t.word == "" {
			options_find(entry, t)
		} else if id, ok := registry.utility_find(t.words[0]); ok && registry.utilities[id].near != "" && type == .Text {
			return files_find(t.word, .Path) // which it can be as well
		}
	case .Literal: way_add(t.word, ' ', "", arg.name)
	case .Utility: names_find(t.word, only_streams = false)
	case .Path, .Folder, .Either, .Either_New, .Output, .Output_Folder, .Output_Twice:
		// Only the first part of a line is fed files.
		if !t.behind || reader.pending != nil || registry.is_given(arg^) {
			return files_find(t.word, type)
		}
	case .Program: return files_find(t.word, type)
	case .Near:    return files_find(t.word, .Folder)
	}
	return
}

// The options that were not given yet, or can come more than once.
@(private="file")
options_find :: proc "contextless" (entry: ^registry.Entry, t: ^Typed) {
	flags: for flag in entry.flags {
		dashes := "-" if len(flag.name) == 1 else "--"
		if !flag.many {
			for word in t.words[1:] {
				if len(word) == len(dashes) + len(flag.name) && word[:len(dashes)] == dashes && word[len(dashes):] == flag.name {
					continue flags
				}
			}
		}
		way_add(t.word, ' ', flag.about, dashes, flag.name)
	}
}

names_find :: proc "contextless" (word: string, only_streams: bool) {
	for &t in registry.utilities {
		if !only_streams || registry.reads_input(&t) {
			way_add(word, ' ', t.about, t.name)
		}
	}
	if !only_streams {
		at := 0
		for a in registry.app_next(&at) {
			if !a.overlay {
				way_add(word, ' ', a.about, a.name)
			}
		}
		for &p in g_shell.procs[:g_shell.proc_count] {
			way_add(word, ' ', "a procedure", p.name)
		}
	}
}

files_find :: proc "contextless" (word: string, type: registry.Type) -> (split: int) {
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
		if !registry.is_folder(type) || is_folder {
			way_add(word[split:], '/' if is_folder else ' ', "", string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)]))
		}
	}
	return
}

// Adds a name that begins with `word`, in either case. One that cannot be typed is no way to go on. `follows` is 0 if
// nothing does.
way_add :: proc "contextless" (word: string, follows: u8, about: string, parts: ..string) {
	w := &g_ways
	joined: [ipc.NAME_BYTES_MOST]u8
	count := 0
	for part in parts {
		count += copy(joined[count:], part)
	}
	name := joined[:count]
	if !(strings.find_fold(string(name), word) >= 0 if w.anywhere else strings.starts_fold(string(name), word)) {
		return
	}
	for c in name {
		if c < ' ' || c > '~' {
			return
		}
	}
	if w.count == 0 {
		w.common_count = copy(w.common[:], name)
	}
	same := 0
	for same < min(w.common_count, count) && strings.lower(w.common[same]) == strings.lower(name[same]) {
		same += 1
	}
	w.common_count, w.last = same, follows
	w.count += 1
	shown := about[:min(len(about), 200)]
	if w.used + count + len(shown) + 3 <= len(w.names) {
		w.used += copy(w.names[w.used:], name)
		w.names[w.used] = follows if follows != 0 else ' '
		w.names[w.used + 1] = 0
		w.used += 2
		for c in shown {
			w.names[w.used] = u8(c) if c >= ' ' && c <= '~' else '.'
			w.used += 1
		}
		w.names[w.used] = 0
		w.used += 1
		w.longest = max(w.longest, count)
		w.listed += 1
		w.abouts += 1 if about != "" else 0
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

// Lists them below the line and shows the line again: a few with what each is about, and more in columns.
ways_list :: proc "contextless" () {
	w := &g_ways
	out_color(.Plain)
	out_putc('\n')
	width := w.longest + 3
	all := g_grid.columns if ipc.g_window != nil else 80
	with_abouts := w.abouts > 0 && w.listed <= ABOUTS_MOST && all > width + 8
	columns := 1 if with_abouts else max(all / width, 1)
	at := 0
	for shown in 1 ..= w.listed {
		name := part_next(&at)
		about := part_next(&at)
		is_folder := name[len(name) - 1] == '/'
		out_color(.Folder if is_folder else .Plain)
		out_puts(name)
		if !with_abouts && (shown % columns == 0 || shown == w.listed) {
			out_putc('\n')
			continue
		}
		for _ in len(name) ..< width {
			out_putc(' ')
		}
		if with_abouts {
			out_color(.Quiet)
			out_puts(about[:min(len(about), all - width - 1)], "\n")
		}
	}
	out_color(.Plain)
	if w.listed < w.count {
		out_puts("and ")
		out_u64(u64(w.count - w.listed))
		out_puts(" more\n")
	}
	prompt()
	line.redraw(&g_line)
}

// The next one of the texts in g_ways.names, which may be empty.
@(private="file")
part_next :: proc "contextless" (at: ^int) -> string {
	w := &g_ways
	from := at^
	for at^ < w.used && w.names[at^] != 0 {
		at^ += 1
	}
	at^ += 1
	return string(w.names[from:at^ - 1])
}

// Whether a command in the line has a passphrase among its words, by what the registry calls them.
has_passphrase :: proc "contextless" (text: string) -> bool {
	for end in 0 ..= len(text) {
		if end < len(text) && !strings.contains_byte(";|&<>(){}#", text[end]) {
			continue
		}
		t := typed_read(text[:end])
		if len(t.words) == 0 {
			continue
		}
		id, ok := registry.utility_find(t.words[0])
		if !ok {
			continue
		}
		reader := registry.Reader{entry = &registry.utilities[id]}
		for i in 1 ..= len(t.words) {
			word := t.words[i] if i < len(t.words) else t.word
			if word == "" {
				continue
			}
			place := reader.operands
			if kind, _ := registry.word_read(&reader, word); kind == .Operand {
				if arg := registry.arg_at(reader.entry, place); arg != nil && arg.name == "passphrase" {
					return true
				}
			}
		}
	}
	return false
}
