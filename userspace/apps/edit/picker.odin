package edit

import "lib:dsa"
import "lib:fs/walk"
import "lib:ipc"
import "lib:strconv"
import "lib:strings"
import "lib:text/regex"
import "lib:ui/app"
import "lib:ui/keys"

/*
Choosing from a list by typing a part of it: the files of the folder, those that are open, what is in this one, or
the lines in all files that a pattern matches. Folders and files are looked through a little at a time, so keys never
wait for that. All its memory is there only while it is open.
*/

FILES_MOST   :: 16 * 1024 // our choice: that the list can have
HITS_MOST    :: 4096 // our choice: the same for all other lists
LOOKED_BYTES :: 1024 * 1024 // our choice: files that are larger are not looked through,
LOOKED_LINE  :: 4096 // and no more than this of a line
SLICE_US     :: 8_000 // our choice: work between two looks at the keys

Pick_Kind :: enum u8 {
	Files,
	Buffers,
	Contents,
	Symbols,
}

Entry :: struct {
	name:       i32, // where it is in `names` or `texts`
	name_count: i32,
	at:         i32, // the place in the file. Of Buffers: its tab
	line:       i32,
	file:       i32, // of Contents: which of the files
	slot:       i32, // of Files: which of app.g_folders
}

@(private="file")
Score :: struct {
	score, index: i32,
}

@(private="file")
Pick_Memory :: struct {
	walk:    [1024 * 1024]u8,
	names:   [3 * 1024 * 1024]u8, // the paths of all files
	texts:   [512 * 1024]u8,
	files:   [FILES_MOST]Entry,
	hits:    [HITS_MOST]Entry,
	shown:   [FILES_MOST]Score, // those that fit, the best first
	file:    [LOOKED_BYTES]u8,
	preview: [ipc.FILE_BYTES]u8,
}

g_pick: struct {
	kind:           Pick_Kind,
	m:              ^Pick_Memory,
	walk:           walk.Walk,
	slot:           int, // the folder that is looked through
	is_walking:     bool,
	is_cut:         bool, // there is more than the list can have
	file_count:     int,
	names_used:     int,
	hit_count:      int,
	texts_used:     int,
	shown_count:    int,
	scored:         int, // so many entries are in `shown` if they fit
	picked, top:    int,
	// Looking for what files contain
	pattern:        regex.Pattern,
	trouble:        string,
	is_looking:     bool,
	looked:         int, // files
	is_loaded:      bool, // the next one
	bytes, at, line: int, // of it
	// What the preview has
	preview_of:     int, // the entry, or -1
	preview_count:  int,
	preview_start:  int, // where that begins in the file
}

@(private="file")
entries :: proc "contextless" () -> []Entry {
	p := &g_pick
	return p.m.files[:p.file_count] if p.kind == .Files else p.m.hits[:p.hit_count]
}

@(private="file")
name :: proc "contextless" (e: Entry) -> string {
	p := &g_pick
	return string((p.m.names[:] if p.kind == .Files else p.m.texts[:])[e.name:][:e.name_count])
}

picker_open :: proc "contextless" (kind: Pick_Kind) {
	if (kind == .Files || kind == .Contents) && !has_folder() {
		status_set("The editor was given no folder: drop one here, or start it with one")
		return
	}
	p := &g_pick
	if p.m == nil {
		memory, error := ipc.memory_try(size_of(Pick_Memory))
		if error != .None {
			status_set(NO_ROOM)
			return
		}
		p.m = (^Pick_Memory)(memory)
	}
	p.kind, p.slot, p.is_walking, p.is_cut = kind, -1, false, false
	p.file_count, p.names_used, p.hit_count, p.texts_used = 0, 0, 0, 0
	p.shown_count, p.scored, p.picked, p.top, p.trouble = 0, 0, 0, 0, ""
	p.is_looking, p.looked, p.is_loaded, p.preview_of = false, 0, false, -1
	#partial switch kind {
	case .Files, .Contents:
		p.slot = 0
		p.is_walking = true
		slot_begin()
	case .Buffers:
		for b, i in g_tabs[:g_tab_count] {
			hit_add({at = i32(i)}, b.path, " [+]" if is_unsaved(b) else "")
			if b == g_last_shown {
				p.picked = i
			}
		}
	case .Symbols:
		line, last, in_code := 0, 0, false
		head := primary().head
		for s in symbol_next(&line, &in_code) {
			if s.at <= head {
				last = p.hit_count
			}
			if !hit_add({at = i32(s.at), line = i32(line_number(s.at))}, s.name, "   " if s.kind != "" else "", s.kind) {
				break
			}
		}
		p.picked = last
	}
	mode_set(.Pick)
	g_pending, g_times, g_prompt_count = .None, 0, 0
	picked := p.picked
	picker_changed()
	p.picked = clamp(picked, 0, max(p.shown_count - 1, 0))
	if kind == .Symbols && p.hit_count == 0 {
		picker_close()
		status_set("Nothing in this file is known by a name")
	}
}

picker_close :: proc "contextless" () {
	if p := &g_pick; p.m != nil {
		ipc.memory_free(([^]u8)(p.m), size_of(Pick_Memory))
		p.m = nil
	}
	mode_rest()
	g_dirty = true
}

// Adds an entry with a name that is put together. False if there is no room.
@(private="file")
hit_add :: proc "contextless" (e: Entry, parts: ..string) -> bool {
	p := &g_pick
	count := 0
	for part in parts {
		count += len(part)
	}
	if p.hit_count == len(p.m.hits) || p.texts_used + count > len(p.m.texts) {
		p.is_cut = true
		return false
	}
	e := e
	e.name, e.name_count = i32(p.texts_used), i32(count)
	for part in parts {
		p.texts_used += copy(p.m.texts[p.texts_used:], part)
	}
	p.m.hits[p.hit_count] = e
	p.hit_count += 1
	return true
}

// Begins with the next folder that we were given, from p.slot on.
@(private="file")
slot_begin :: proc "contextless" () {
	p := &g_pick
	for ; p.slot < app.g_folder_count; p.slot += 1 {
		if g_is_folder[p.slot] && app.g_folders[p.slot].channel != nil {
			walk.begin(&p.walk, &app.g_folders[p.slot].files, "", p.m.walk[:])
			return
		}
	}
	p.is_walking = false
}

// Goes on for a moment. Returns when to go on, or 0 if there is nothing to do.
picker_step :: proc "contextless" () -> u64 {
	p := &g_pick
	if g_mode != .Pick || p.m == nil || !p.is_walking && !p.is_looking {
		return 0
	}
	end_us := ipc.now_us() + SLICE_US
	for ipc.now_us() < end_us && (p.is_walking || p.is_looking) {
		if p.is_walking && (p.kind == .Files || p.looked == p.file_count) {
			e, ok := walk.next(&p.walk)
			if !ok {
				p.is_cut ||= p.walk.is_cut
				p.slot += 1
				slot_begin()
				continue
			}
			if e.is_folder {
				continue
			}
			if p.file_count == len(p.m.files) || p.names_used + len(e.path) > len(p.m.names) {
				p.is_cut, p.is_walking = true, false
				continue
			}
			p.m.files[p.file_count] = {name = i32(p.names_used), name_count = i32(len(e.path)), slot = i32(p.slot)}
			p.file_count += 1
			p.names_used += copy(p.m.names[p.names_used:], e.path)
		} else if p.is_looking {
			look_on(end_us)
		}
	}
	if p.kind == .Files {
		entries_score()
	}
	g_dirty = true
	return ipc.now_us() if p.is_walking || p.is_looking else 0
}

// -- What fits --

// What was typed is another one now.
picker_changed :: proc "contextless" () {
	p := &g_pick
	p.shown_count, p.scored, p.picked, p.top, p.preview_of = 0, 0, 0, 0, -1
	if p.kind != .Contents {
		entries_score()
		return
	}
	p.hit_count, p.texts_used, p.looked, p.is_loaded, p.trouble = 0, 0, 0, false, ""
	p.is_looking = g_prompt_count > 0
	if p.is_looking {
		if error := pattern_make(&p.pattern, string(g_prompt[:g_prompt_count])); error != .None {
			p.trouble, p.is_looking = regex.error_text(error), false
		}
	}
}

@(private="file")
entries_score :: proc "contextless" () {
	p := &g_pick
	all := entries()
	wanted := string(g_prompt[:g_prompt_count])
	was := p.shown_count
	for ; p.scored < len(all); p.scored += 1 {
		if score, ok := fuzzy_score(name(all[p.scored]), wanted); ok {
			p.m.shown[p.shown_count] = {score, i32(p.scored)}
			p.shown_count += 1
		}
	}
	if p.shown_count > was && wanted != "" {
		dsa.sort(p.m.shown[:p.shown_count], proc "contextless" (a, b: ^Score) -> bool {
			return a.score > b.score if a.score != b.score else a.index < b.index
		})
		p.preview_of = -1
	}
}

/*
How well a name fits what was typed: all its characters have to come in that order, and count more where they are next
to each other, or begin a word or the last name of a path. Of what is typed, each word is looked for by itself.
*/
fuzzy_score :: proc "contextless" (name, wanted: string) -> (score: i32, ok: bool) {
	last_name := 0
	for i in 0 ..< len(name) {
		last_name = i + 1 if name[i] == '/' else last_name
	}
	for from := 0; from < len(wanted); {
		to := from
		for to < len(wanted) && wanted[to] != ' ' {
			to += 1
		}
		if word := wanted[from:to]; word != "" {
			best := max(word_score(name, word, 0, last_name) or_return, 0)
			if other, found := word_score(name, word, last_name, last_name); found {
				best = max(best, other + 20)
			}
			score += best
		}
		from = to + 1
	}
	return score - i32(len(name) / 8), true
}

@(private="file")
word_score :: proc "contextless" (name, word: string, from, last_name: int) -> (score: i32, ok: bool) {
	// The first place where all of it has come, and back from there to where it begins the latest
	at, found := from, 0
	for ; at < len(name) && found < len(word); at += 1 {
		found += 1 if strings.lower(name[at]) == strings.lower(word[found]) else 0
	}
	if found < len(word) {
		return
	}
	start := at
	for found > 0 {
		start -= 1
		found -= 1 if strings.lower(name[start]) == strings.lower(word[found - 1]) else 0
	}
	run := i32(0)
	for i := start; i < len(name) && found < len(word); i += 1 {
		if strings.lower(name[i]) != strings.lower(word[found]) {
			run = 0
			score -= 1
			continue
		}
		found += 1
		score += 16 + min(run, 4) * 6
		run += 1
		if i == 0 || strings.contains_byte("/_-. :", name[i - 1]) || name[i] >= 'A' && name[i] <= 'Z' && name[i - 1] >= 'a' {
			score += 12
		}
	}
	return score, true
}

// -- Looking for what files contain --

@(private="file")
look_on :: proc "contextless" (end_us: u64) {
	p := &g_pick
	if !p.is_loaded {
		if p.looked == p.file_count {
			p.is_looking = p.is_walking
			return
		}
		if !file_load(p.m.files[p.looked]) {
			p.looked += 1
			return
		}
		p.is_loaded, p.at, p.line = true, 0, 0
	}
	text := p.m.file[:p.bytes]
	for count := 0; p.at < len(text); count += 1 {
		if count % 16 == 15 && ipc.now_us() > end_us {
			return
		}
		end := p.at
		for end < len(text) && text[end] != '\n' {
			end += 1
		}
		line := text[p.at:min(end, p.at + LOOKED_LINE)]
		if found, ok := regex.find(&p.pattern, &g_machine, line); ok {
			// Its number and as much of it as there is room for
			start := 0
			for start < int(found[0]) && (line[start] == ' ' || line[start] == '\t') {
				start += 1
			}
			start = max(start, int(found[0]) - 60)
			stop := min(len(line), start + 160)
			for start < stop && line[start] & 0xC0 == 0x80 {
				start += 1
			}
			digits: [20]u8
			file := p.m.files[p.looked]
			path := string(p.m.names[file.name:][:file.name_count])
			if !hit_add({at = i32(p.at) + found[0], line = i32(p.line), file = i32(p.looked)}, path, ":", strconv.format_u64(&digits, u64(p.line + 1)), "  ", string(line[start:stop])) {
				p.is_looking = false
				return
			}
			p.m.shown[p.shown_count] = {0, i32(p.hit_count - 1)}
			p.shown_count += 1
		}
		p.at, p.line = end + 1, p.line + 1
	}
	p.is_loaded = false
	p.looked += 1
}

// Reads one of the files. False if it is not to be looked through.
@(private="file")
file_load :: proc "contextless" (e: Entry) -> bool {
	p := &g_pick
	files := &app.g_folders[e.slot].files
	if ipc.fs_call(files, .Open, string(p.m.names[e.name:][:e.name_count])) != .None || files.channel.is_directory {
		return false
	}
	size := files.channel.size
	if size == 0 || size > LOOKED_BYTES {
		return false
	}
	p.bytes, _ = ipc.fs_load(files, p.m.file[:size])
	for c in p.m.file[:p.bytes] { // all of it, as a PDF begins like a text
		if c == 0 {
			return false
		}
	}
	return p.bytes > 0
}

// -- Keys --

picker_move :: proc "contextless" (by: int) {
	g_pick.picked = clamp(g_pick.picked + by, 0, max(g_pick.shown_count - 1, 0))
}

picker_key :: proc "contextless" (pressed: keys.Key) {
	p := &g_pick
	rows := max(picker_place().list.rows, 1)
	switch pressed {
	case keys.ESCAPE, keys.CONTROL | 'c': picker_close()
	case '\n':                            picker_take(.None)
	case keys.CONTROL | 'v':              picker_take(.Beside)
	case keys.CONTROL | 's':              picker_take(.Above)
	case keys.DOWN, keys.CONTROL | 'n', keys.CONTROL | 'j': picker_move(1)
	case keys.UP, keys.CONTROL | 'p', keys.CONTROL | 'k':   picker_move(-1)
	case keys.TAB: picker_move(-1 if g_typing.modifiers & keys.SHIFT_BITS != 0 else 1)
	case keys.PAGE_DOWN, keys.CONTROL | 'd': picker_move(rows)
	case keys.PAGE_UP:                       picker_move(-rows)
	case keys.HOME: p.picked = 0
	case keys.END:  picker_move(p.shown_count)
	case keys.CONTROL | 'q':
		picker_close()
		tabs_close()
	case keys.CONTROL | 'u':
		g_prompt_count = 0
		picker_changed()
	case keys.BACKSPACE:
		if g_prompt_count > 0 {
			for g_prompt_count -= 1; g_prompt_count > 0 && g_prompt[g_prompt_count] & 0xC0 == 0x80; {
				g_prompt_count -= 1
			}
			picker_changed()
		}
	case ' ' ..= '~':
		typed := [1]u8{u8(pressed)}
		prompt_add(string(typed[:]))
	}
}

picker_click :: proc "contextless" (event: ipc.Event) {
	if !event.down {
		return
	}
	g_dirty = true
	column, row := app.cell_at(event)
	place := picker_place()
	l := place.list
	if column < place.box.x || column >= place.box.x + place.box.columns || row < place.box.y || row >= place.box.y + place.box.rows {
		picker_close()
		return
	}
	if row < l.y || row >= l.y + l.rows || column >= l.x + l.columns {
		return
	}
	at := g_pick.top + row - l.y
	if at >= g_pick.shown_count {
		return
	}
	if at == g_pick.picked {
		picker_take(.None)
	} else {
		g_pick.picked = at
	}
}

// Goes to what is picked, in this view or in a new one.
@(private="file")
picker_take :: proc "contextless" (split: enum {None, Beside, Above}) {
	p := &g_pick
	if p.picked >= p.shown_count {
		return
	}
	e := entries()[p.m.shown[p.picked].index]
	kind := p.kind
	path: [ipc.PATH_BYTES_MOST]u8
	path_count := 0
	if kind == .Files || kind == .Contents {
		file := e if kind == .Files else p.m.files[e.file]
		path_count = copy(path[:], p.m.names[file.name:][:file.name_count])
		e.slot = file.slot
	}
	picker_close()
	jump_note()
	if split != .None {
		view_split(beside = split == .Beside)
	}
	switch kind {
	case .Buffers: tab_show(int(e.at))
	case .Symbols:
		place_show(int(e.at), int(e.at) + 1)
	case .Files, .Contents:
		if trouble := tab_open(&app.g_folders[e.slot], string(path[:path_count])); trouble != "" {
			status_set(trouble)
			return
		}
		if kind == .Contents {
			g_search_count = copy(g_search[:], g_prompt[:g_prompt_count])
			pattern_set(string(g_search[:g_search_count]))
			line := line_move(0, int(e.line)) // the text here can be another one than in the file
			if at, to, ok := match_next(line, line_end(line), line); ok {
				place_show(at, to)
			} else {
				place_show(line, line)
			}
		}
	}
}

// Selects a part of the text, and has it in the middle.
@(private="file")
place_show :: proc "contextless" (from, to: int) {
	r := range_of(from, to)
	if are_gaps() {
		r = gap(from)
	}
	selection_set(r.anchor, r.head)
	v.top = row_move(row_start(from), -v.rect.rows / 3)
}

// -- The preview --

Preview :: struct {
	text:     []u8,
	at:       int, // in that: what it is about
	language: Language,
}

picker_preview :: proc "contextless" () -> (preview: Preview, ok: bool) {
	p := &g_pick
	if p.picked >= p.shown_count {
		return
	}
	BEFORE :: 16 * 1024 // our choice
	index := int(p.m.shown[p.picked].index)
	e := entries()[index]
	if p.kind == .Buffers || p.kind == .Symbols {
		b := g_tabs[e.at] if p.kind == .Buffers else g
		at := int(e.at)
		if p.kind == .Buffers {
			at = 0
			if b == g {
				at = primary().head
			} else if b.kept.count > 0 {
				at = b.kept.ranges[b.kept.primary].head
			}
		}
		at = min(at, b.count)
		start := max(at - BEFORE, 0)
		for start > 0 && b.text[start - 1] != '\n' && start < at {
			start += 1
		}
		return {b.text[start:min(b.count, at + BEFORE)], at - start, b.language}, true
	}
	file := e if p.kind == .Files else p.m.files[e.file]
	path := string(p.m.names[file.name:][:file.name_count])
	at := int(e.at) if p.kind == .Contents else 0
	if p.preview_of != index {
		p.preview_of, p.preview_count, p.preview_start = index, 0, max(at - BEFORE, 0)
		files := &app.g_folders[file.slot].files
		if ipc.fs_call(files, .Open, path) == .None && !files.channel.is_directory {
			data, _ := ipc.fs_read(files, u64(p.preview_start))
			p.preview_count = copy(p.m.preview[:], data)
		}
		for c in p.m.preview[:min(p.preview_count, 1024)] {
			if c == 0 { // no text
				p.preview_count = 0
				break
			}
		}
	}
	text := p.m.preview[:p.preview_count]
	at = min(at - p.preview_start, len(text))
	start := 0
	if p.preview_start > 0 { // with a whole line
		for start < at && (start == 0 || text[start - 1] != '\n') {
			start += 1
		}
	}
	return {text[start:], at - start, language_of(path)}, true
}

// The names in the rows on show, one after the other. Start with `row` at 0.
picker_row :: proc "contextless" (row: ^int) -> (text: string, is_picked, ok: bool) {
	p := &g_pick
	at := p.top + row^
	if at >= p.shown_count {
		return
	}
	row^ += 1
	return name(entries()[p.m.shown[at].index]), at == p.picked, true
}