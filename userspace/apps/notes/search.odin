package notes

import "lib:document/markdown"
import "lib:dsa"
import "lib:ipc"
import "lib:strings"
import "lib:text/regex"
import "lib:ui"

// The texts of all notes in memory, the tags in them, and the filter, which looks into both.

SEARCH_BYTES  :: 4 * 1024 * 1024 // our choice: of all texts that the filter looks into
CHUNK_BYTES   :: 4096 // our choice: of a line, which is searched in such parts
TEXTS_READ_US :: u64(500_000) // our choice, as are the next two: how long a key may take
SEARCH_US     :: u64(100_000)
STEP_US       :: u64(10_000) // of reading while nobody waits for it
TAGS_MOST     :: 256 // our choice: different ones. The rest can still be typed
WANTED_MOST   :: 8 // our choice: tags in the filter

Tag :: struct {
	bytes: [markdown.TAG_BYTES]u8,
	count: int,
	notes: int, // that have it
	last:  int, // the note that was counted last, from 1
}

Tags :: struct {
	items: [TAGS_MOST]Tag,
	slots: [TAGS_MOST * 2]u16, // by hash: the number of an item, from 1
	count: int,
}

g_filter: Name
g_pattern: regex.Pattern // what is in the filter beside tags
g_machine: regex.Machine
g_filters: bool // g_pattern counts
g_wanted: [WANTED_MOST]struct {
	tag:      string, // in g_filter
	is_whole: bool, // there is such a tag, so what only begins like it does not count
}
g_wanted_count: int
g_unsearched: bool // some texts were not looked into

g_texts: [^]u8 // SEARCH_BYTES
g_texts_used: int
g_texts_next: int // the note to read next
g_texts_holes: bool // parts of g_texts are not used any more
g_tags_next: int // the note to count next
g_tags_known: bool // all is read and counted
g_tags: [2]Tags // those on show, and those that are being counted
g_tags_now: int

tag_text :: proc "contextless" (t: ^Tag) -> string {
	return string(t.bytes[:t.count])
}

// -- Texts --

// Reads what is not in memory yet, for so long at most.
texts_read :: proc "contextless" (end_us: u64) {
	if g_texts == nil {
		g_texts = ipc.memory_new(SEARCH_BYTES)
	}
	files := files_of()
	for g_texts_next < g_count && ipc.now_us() < end_us {
		note := &g_notes[g_texts_next]
		g_texts_next += 1
		if note.count >= 0 || note.size > NOTE_BYTES {
			continue
		}
		if g_texts_used + int(note.size) > SEARCH_BYTES {
			if g_texts_holes { // all of them anew, without holes
				for &one in g_notes[:g_count] {
					one.count = -1
				}
				g_texts_used, g_texts_next, g_texts_holes = 0, 0, false
			}
			continue
		}
		if ipc.fs_call(files, .Open, note.name) != .None {
			continue
		}
		if count, error := ipc.fs_load(files, g_texts[g_texts_used:][:int(note.size)]); error == .None {
			note.text, note.count = g_texts_used, count
			g_texts_used += count
		}
	}
}

// Takes in what the open note has now.
text_update :: proc "contextless" () {
	for &note, i in g_notes[:g_count] {
		if note.name != ui.field_text(&g_open.name) {
			continue
		}
		note.size, note.modified = g_open.size, g_open.modified
		g_tags_known, g_tags_next = false, 0
		if i >= g_texts_next { // it is going to be read
			note.count = -1
			return
		}
		text := text_now()
		if note.count < len(text) {
			g_texts_holes = true
			if !g_open.is_whole || g_texts_used + len(text) > SEARCH_BYTES {
				note.count = -1
				g_texts_next = min(g_texts_next, i)
				return
			}
			note.text = g_texts_used
			g_texts_used += len(text)
		}
		note.count = copy(g_texts[note.text:][:len(text)], text)
		return
	}
}

// Goes on with reading and counting for a moment. True if there is something else to show now.
texts_step :: proc "contextless" () -> bool {
	if g_tags_known {
		return false
	}
	end_us := ipc.now_us() + STEP_US
	was_unread := g_texts_next < g_count
	if texts_read(end_us); g_texts_next < g_count {
		return false
	}
	if was_unread && (g_filters || g_wanted_count > 0) {
		filter_apply(ui.field_text(&g_open.name))
	}
	t := &g_tags[1 - g_tags_now]
	if g_tags_next == 0 {
		t^ = {}
	}
	for g_tags_next < g_count {
		if ipc.now_us() > end_us {
			return false
		}
		note := &g_notes[g_tags_next]
		g_tags_next += 1
		if note.count >= 0 {
			tags_count(t, string(g_texts[note.text:][:note.count]), g_tags_next)
		}
	}
	dsa.sort(t.items[:t.count], proc "contextless" (a, b: ^Tag) -> bool {
		return a.notes > b.notes || (a.notes == b.notes && strings.before_fold(tag_text(a), tag_text(b)))
	})
	g_tags_now, g_tags_known = 1 - g_tags_now, true
	return true
}

// -- Tags --

// The next line of a text from `at` on, without its end.
@(private = "file")
line_next :: proc "contextless" (text: string, at: ^int) -> (line: string, ok: bool) {
	if at^ >= len(text) {
		return
	}
	start := at^
	for at^ < len(text) && text[at^] != '\n' {
		at^ += 1
	}
	line = text[start:at^]
	at^ += 1
	if len(line) > 0 && line[len(line) - 1] == '\r' {
		line = line[:len(line) - 1]
	}
	return line, true
}

// The tags of a text, but for those in code. Set `text` first.
Tag_Reader :: struct {
	text:     string,
	at:       int, // the next line
	line:     string,
	place:    int, // in it
	fence:    Fence,
}

text_tag_next :: proc "contextless" (r: ^Tag_Reader) -> (tag: string, ok: bool) {
	for {
		if tag, ok = tag_next(r.line, &r.place); ok {
			return
		}
		r.line, r.place = "", 0
		line := line_next(r.text, &r.at) or_return
		if m := line_parse(line, &r.fence); m.kind != .Code {
			r.line = line[m.content:]
		}
	}
}

@(private = "file")
tags_count :: proc "contextless" (t: ^Tags, text: string, note: int) {
	r := Tag_Reader{text = text, at = text_begin(text)}
	for tag in text_tag_next(&r) {
		hash := u32(2166136261) // FNV-1a
		for i in 0 ..< len(tag) {
			hash = (hash ~ u32(strings.lower(tag[i]))) * 16777619
		}
		slot := int(hash % len(t.slots)) // half of them stay free, so this ends
		for t.slots[slot] != 0 && !strings.equal_fold(tag_text(&t.items[t.slots[slot] - 1]), tag) {
			slot = (slot + 1) % len(t.slots)
		}
		if t.slots[slot] == 0 {
			if t.count == TAGS_MOST {
				continue
			}
			item := &t.items[t.count]
			item.count = copy(item.bytes[:], tag)
			t.count += 1
			t.slots[slot] = u16(t.count)
		}
		if item := &t.items[t.slots[slot] - 1]; item.last != note {
			item.last = note
			item.notes += 1
		}
	}
}

// Whether a tag is one that the filter wants: #a also stands for #a/b.
tag_fits :: proc "contextless" (tag, wanted: string, is_whole: bool) -> bool {
	return strings.starts_fold(tag, wanted) && (!is_whole || len(tag) == len(wanted) || tag[len(wanted)] == '/')
}

tag_is_wanted :: proc "contextless" (tag: string) -> bool {
	for w in g_wanted[:g_wanted_count] {
		if tag_fits(tag, w.tag, w.is_whole) {
			return true
		}
	}
	return false
}

// True if the text has all tags that the filter wants.
text_has_tags :: proc "contextless" (text: string) -> bool {
	found: bit_set[0 ..< WANTED_MOST]
	r := Tag_Reader{text = text, at = text_begin(text)}
	for tag in text_tag_next(&r) {
		for w, i in g_wanted[:g_wanted_count] {
			if tag_fits(tag, w.tag, w.is_whole) {
				found += {i}
			}
		}
		if card(found) == g_wanted_count {
			return true
		}
	}
	return false
}

// The tag that is being typed at the end of the filter, with its #, or nothing.
tag_typed :: proc "contextless" () -> string {
	text := ui.field_text(&g_filter)
	start := len(text)
	for start > 0 && text[start - 1] != ' ' {
		start -= 1
	}
	return text[start:] if start < len(text) && text[start] == '#' else ""
}

// Puts a whole tag in the place of the one that is being typed, or behind the rest.
tag_complete :: proc "contextless" (tag: string) {
	f := &g_filter
	f.count -= len(tag_typed())
	f.after = 0
	if f.count + len(tag) + 2 > len(f.bytes) {
		return
	}
	if f.count > 0 && f.bytes[f.count - 1] != ' ' {
		f.count += copy(f.bytes[f.count:], " ")
	}
	f.count += copy(f.bytes[f.count:], "#")
	f.count += copy(f.bytes[f.count:], tag)
	filter_apply(ui.field_text(&g_open.name))
}

// Filters by a tag alone, or not any more if that is so already.
tag_switch :: proc "contextless" (tag: string) {
	name := name_of(tag) // it may be of a note that is about to be closed
	is_on := g_wanted_count == 1 && !g_filters && strings.equal_fold(g_wanted[0].tag, tag)
	g_filter.count = 0
	if is_on {
		filter_apply(ui.field_text(&g_open.name))
	} else {
		tag_complete(ui.field_text(&name))
	}
}

// -- The filter --

// Takes the filter apart: words that are tags, and a pattern from all else.
@(private = "file")
filter_read :: proc "contextless" () {
	text := ui.field_text(&g_filter)
	rest: Name
	g_wanted_count = 0
	for at := 0; at < len(text); {
		end := at
		for end < len(text) && text[end] != ' ' {
			end += 1
		}
		is_tag := markdown.tag_end(text, at) == end && end > at
		if is_tag && g_wanted_count < WANTED_MOST {
			w := &g_wanted[g_wanted_count]
			w^ = {tag = text[at + 1:end]}
			t := &g_tags[g_tags_now]
			for &tag in t.items[:t.count] {
				w.is_whole |= tag_fits(tag_text(&tag), w.tag, true)
			}
			g_wanted_count += 1
		} else if !is_tag && !(end == len(text) && end - at == 1 && text[at] == '#') { // a tag begins there
			rest.count += copy(rest.bytes[rest.count:], text[at:min(end + 1, len(text))])
		}
		at = end + 1
	}
	words := ui.field_text(&rest)
	if g_wanted_count > 0 {
		words = blanks_trim(words)
	}
	exact := false
	for i in 0 ..< len(words) {
		exact ||= words[i] >= 'A' && words[i] <= 'Z'
	}
	g_filters = words != ""
	if g_filters && regex.compile(&g_pattern, words, any_case = !exact) != .None { // it may not be typed to its end
		g_filters = regex.compile(&g_pattern, words, any_case = !exact, plain = true) == .None
	}
}

// Finds the notes with the filter in their name or text, and picks as list_read does.
filter_apply :: proc "contextless" (pick: string) {
	kept := name_of(pick)
	filter_read()
	g_unsearched = false
	g_list = {picked = g_list.picked}
	place, end_us := -1, ipc.now_us() + SEARCH_US
	for &note, i in g_notes[:g_count] {
		name := note.name
		if g_wanted_count > 0 {
			if note.count < 0 || ipc.now_us() > end_us {
				g_unsearched = true
				continue
			}
			if !text_has_tags(string(g_texts[note.text:][:note.count])) {
				continue
			}
		}
		if g_filters {
			_, found := regex.find(&g_pattern, &g_machine, transmute([]u8)note.name)
			if !found && note.count >= 0 {
				found = text_has(g_texts[note.text:][:note.count], end_us)
			}
			g_unsearched |= !found && (note.count < 0 || ipc.now_us() > end_us)
			if !found {
				continue
			}
		}
		if name == ui.field_text(&kept) {
			place = g_list.count
		}
		g_shown[g_list.count] = u16(i)
		g_list.count += 1
	}
	g_list.picked = clamp(place if place >= 0 else g_list.picked, 0, max(g_list.count - 1, 0))
	picked_open()
}

@(private = "file")
text_has :: proc "contextless" (text: []u8, end_us: u64) -> bool {
	for start := 0; start < len(text) && ipc.now_us() <= end_us; {
		end := start
		for end < len(text) && end - start < CHUNK_BYTES && text[end] != '\n' {
			end += 1
		}
		if _, found := regex.find(&g_pattern, &g_machine, text[start:end]); found {
			return true
		}
		start = end + 1 if end < len(text) && text[end] == '\n' else end
	}
	return false
}

// Picks the first line that has what the filter looks for: its pattern, or else a tag.
found_pick :: proc "contextless" () {
	if !g_open.is_open || (!g_filters && g_wanted_count == 0) {
		return
	}
	end_us := ipc.now_us() + SEARCH_US
	for i := 0; i < g_page.line_count && ipc.now_us() < end_us; i += 1 {
		text := line_text(i)
		found := false
		if g_filters {
			line := transmute([]u8)text
			_, found = regex.find(&g_pattern, &g_machine, line[:min(len(line), CHUNK_BYTES)])
		} else if g_page.lines[i].kind != .Code {
			at := 0
			for tag in tag_next(text, &at) {
				found ||= tag_is_wanted(tag)
			}
		}
		if found {
			line_pick(i)
			return
		}
	}
}
