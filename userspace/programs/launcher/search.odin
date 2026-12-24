package launcher

import "lib:app"
import "lib:calc"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:opener"
import "lib:theme"
import "lib:ui"
import "lib:walk"

// What the first character makes of the rest: a sum, files on the user's volume, or notes. Services 5.10

// Our choices
HITS_MOST    :: 32 * 1024 // files and folders that are known
PATHS_BYTES  :: 4 << 20
WALK_BYTES   :: 2 << 20
NOTES_MOST   :: 1024
NOTES_BYTES  :: 4 << 20 // of their texts together
NOTES_US     :: u64(1_000_000) // for reading them
SHOWN_MOST   :: 512
STEP_US      :: u64(8_000) // between two looks at the keys
FRESH_US     :: u64(150_000) // between two looks at what was found meanwhile
NAME_COLUMNS :: 32

Search :: enum {
	None,
	Sum, // =
	Files, // /
	Notes, // @
}

Hit :: struct {
	path:      string,
	name:      string, // its end
	text:      string, // of a note
	is_folder: bool,
}

// Files, or notes: they are read when they are first looked for.
Index :: struct {
	hits:      []Hit,
	count:     int,
	is_cut:    bool,
}

g_files, g_notes: Index
g_walk: walk.Walk
g_walking: bool
g_paths: []u8
g_paths_used: int
g_fresh_us: u64 // when what is shown was last made
g_shown: [SHOWN_MOST]struct {
	hit:  int,
	line: string, // of a note that has the text
}

search :: proc "contextless" () -> Search {
	if g_wallpapers || g_query.count == 0 {
		return .None
	}
	switch g_query.bytes[0] {
	case '=': return .Sum
	case '/': return .Files
	case '@': return .Notes
	}
	return .None
}

trim :: proc "contextless" (text: string) -> string {
	text := text
	for len(text) > 0 && text[0] <= ' ' {
		text = text[1:]
	}
	for len(text) > 0 && text[len(text) - 1] <= ' ' {
		text = text[:len(text) - 1]
	}
	return text
}

search_text :: proc "contextless" () -> string {
	return trim(ui.field_text(&g_query)[1:])
}

// The user's volume, or nil if none can be written.
home :: proc "contextless" () -> ^app.Folder {
	for &f in app.g_folders[:app.g_folder_count] {
		if f.root_count == 0 {
			return &f
		}
	}
	return nil
}

files_begin :: proc "contextless" () {
	if g_files.hits == nil && home() != nil {
		g_files.hits = ([^]Hit)(ipc.memory_new(HITS_MOST * size_of(Hit)))[:HITS_MOST]
		g_paths = ipc.memory_new(PATHS_BYTES)[:PATHS_BYTES]
		walk.begin(&g_walk, &home().files, "", ipc.memory_new(WALK_BYTES)[:WALK_BYTES])
		g_walking = true
	}
}

// Goes on with the walk for a moment. True if there is something new to show.
files_step :: proc "contextless" () -> bool {
	if !g_walking || search() != .Files {
		return false
	}
	for end := ipc.now_us() + STEP_US; ipc.now_us() < end; {
		entry, ok := walk.next(&g_walk)
		if ok && (g_files.count == HITS_MOST || g_paths_used + len(entry.path) > len(g_paths)) {
			g_files.is_cut, ok = true, false
		}
		if !ok {
			g_files.is_cut |= g_walk.is_cut
			g_walking = false
			matches_find()
			return true
		}
		path := string(g_paths[g_paths_used:][:copy(g_paths[g_paths_used:], entry.path)])
		g_paths_used += len(path)
		g_files.hits[g_files.count] = {path = path, name = path[len(path) - len(entry.name):], is_folder = entry.is_folder}
		g_files.count += 1
	}
	if ipc.now_us() < g_fresh_us + FRESH_US {
		return false
	}
	picked, top := g_list.picked, g_list.top
	hit := g_shown[picked].hit
	matches_find()
	if picked > 0 { // what the user has gone to stays picked
		for shown, i in g_shown[:g_list.count] {
			if shown.hit == hit {
				g_list.picked, g_list.top = i, max(top + i - picked, 0)
			}
		}
	}
	return true
}

notes_read :: proc "contextless" () {
	if g_notes.hits != nil || home() == nil {
		return
	}
	g_notes.hits = ([^]Hit)(ipc.memory_new(NOTES_MOST * size_of(Hit)))[:NOTES_MOST]
	texts := ipc.memory_new(NOTES_BYTES)[:NOTES_BYTES]
	files := &home().files
	if ipc.fs_call(files, .Open, "notes") != .None {
		return
	}
	used := 0
	for ipc.fs_call(files, .Next) == .None {
		c := files.channel
		name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		if c.is_directory || !(fmt.ends_fold(name, ".md") || fmt.ends_fold(name, ".txt")) {
			continue
		}
		if g_notes.count == NOTES_MOST || used + len(name) > len(texts) {
			g_notes.is_cut = true
			break
		}
		kept := string(texts[used:][:copy(texts[used:], name)])
		used += len(kept)
		g_notes.hits[g_notes.count] = {path = kept, name = kept}
		g_notes.count += 1
	}
	end := ipc.now_us() + NOTES_US
	path: ui.Phrase
	for &note in g_notes.hits[:g_notes.count] {
		path.count = 0
		ui.phrase_add(&path, "notes/", note.name)
		if path.count < len("notes/") + len(note.name) || ipc.fs_call(files, .Open, ui.phrase_text(&path)) != .None {
			continue
		}
		size := files.channel.size
		if size > u64(len(texts) - used) || ipc.now_us() > end {
			g_notes.is_cut = true
			continue
		}
		if count, error := ipc.fs_load(files, texts[used:][:int(size)]); error == .None {
			note.text = string(texts[used:][:count])
			used += count
		}
	}
}

// Fills the list: first what begins with what was typed, then what has it in its name, then what has it anywhere.
search_find :: proc "contextless" () {
	index := &g_files
	#partial switch search() {
	case .Sum: return
	case .Files: files_begin()
	case .Notes:
		notes_read()
		index = &g_notes
	}
	g_fresh_us = ipc.now_us()
	text := search_text()
	if text == "" && search() == .Files {
		return
	}
	for rank in 0 ..< 3 {
		for &hit, i in index.hits[:index.count] {
			place := fmt.find_fold(hit.name, text)
			line := ""
			switch {
			case place == 0 && rank == 0:
			case place > 0 && rank == 1:
			case place < 0 && rank == 2:
				whole := hit.path if hit.text == "" else hit.text
				at := fmt.find_fold(whole, text)
				if at < 0 {
					continue
				}
				if hit.text != "" {
					line = line_at(whole, at)
				}
			case: continue
			}
			if g_list.count < SHOWN_MOST {
				g_shown[g_list.count] = {i, line}
				g_list.count += 1
			}
			g_found += 1
		}
	}
}

line_at :: proc "contextless" (text: string, at: int) -> string {
	from, to := at, at
	for from > 0 && text[from - 1] != '\n' {
		from -= 1
	}
	for to < len(text) && text[to] != '\n' {
		to += 1
	}
	return trim(text[from:to])
}

// False if there is nothing to choose, or if it does not start.
search_choose :: proc "contextless" () -> bool {
	kind := search()
	if kind == .Sum {
		buffer: [calc.FORMAT_BYTES]u8
		value, error, _ := calc.evaluate(search_text(), {})
		if error == .None {
			ipc.status_set("copy ", calc.number_format(&buffer, value.number))
		}
		return error == .None
	}
	if g_list.picked >= g_list.count {
		return false
	}
	index := &g_files if kind == .Files else &g_notes
	hit := &index.hits[g_shown[g_list.picked].hit]
	files := &home().files
	switch {
	case kind == .Notes: g_wrong = opener.start("notes", files, "notes", folder = true, word = hit.name)
	case hit.is_folder:  g_wrong = opener.start("files", files, hit.path, folder = true)
	case:
		app := opener.app_for(hit.name)
		if app == "files" {
			g_wrong = opener.start(app, files, opener.folder_of(hit.path), folder = true)
		} else {
			g_wrong = opener.start(app, files, hit.path)
		}
	}
	return g_wrong == ""
}

// In place of a list that is empty
search_empty :: proc "contextless" (area: draw.Rect) {
	area := area
	row := ui.line_take(&g_ui, &area)
	row.x += ui.columns(&g_ui, 1)
	#partial switch search() {
	case .Sum:
		if search_text() == "" {
			ui.label(&g_ui, row, "A sum, such as = 3 * (4 + 5) or = sqrt(2) ^ 3", theme.MUTED)
			return
		}
		value, error, _ := calc.evaluate(search_text(), {})
		if error != .None {
			ui.label(&g_ui, row, calc.error_text(error), theme.MUTED)
			return
		}
		buffer: [calc.FORMAT_BYTES]u8
		ui.label(&g_ui, row, calc.number_format(&buffer, value.number), theme.ACCENT)
		ui.label(&g_ui, ui.line_take(&g_ui, &area), "  Enter copies it", theme.MUTED)
	case .Files, .Notes:
		text := " No matches"
		switch {
		case home() == nil:                                   text = " There is no volume of yours to look on"
		case search() == .Files && search_text() == "":       text = " The name of a file or folder on your volume"
		case search() == .Files && g_walking:                 text = " Looking ..."
		case search() == .Notes && g_notes.count == 0:        text = " There are no notes yet"
		}
		ui.label(&g_ui, row, text[1:], theme.MUTED)
	}
}

search_draw :: proc "contextless" (row: draw.Rect, index: int) {
	row := row
	is_picked := index == g_list.picked
	shown := &g_shown[index]
	kind := search()
	hit := &(&g_files if kind == .Files else &g_notes).hits[shown.hit]
	left := draw.split_left(&row, min(ui.columns(&g_ui, NAME_COLUMNS), row.w * 6 / 10))
	left.w -= ui.columns(&g_ui, 1)
	ui.label(&g_ui, left, hit.name, theme.ON_ACCENT if is_picked else theme.ACCENT if hit.is_folder else theme.FG)
	ui.label(&g_ui, row, shown.line if kind == .Notes else opener.folder_of(hit.path), theme.ON_ACCENT if is_picked else theme.MUTED_HI)
}

search_status :: proc "contextless" (r: draw.Rect) {
	r := r
	line: ui.Phrase
	kind := search()
	cut := g_files.is_cut if kind == .Files else g_notes.is_cut
	#partial switch kind {
	case .Sum: ui.phrase_add(&line, "Sum")
	case .Files, .Notes:
		ui.phrase_add(&line, "Files" if kind == .Files else "Notes", ", more than fit here" if cut else "")
		count: ui.Phrase
		ui.phrase_number(&count, u64(g_found))
		ui.phrase_add(&count, " match" if g_found == 1 else " matches")
		ui.label(&g_ui, draw.split_right(&r, ui.columns(&g_ui, 14)), ui.phrase_text(&count), theme.MUTED_HI, .Right)
	}
	ui.label(&g_ui, r, ui.phrase_text(&line), theme.ACCENT)
}
