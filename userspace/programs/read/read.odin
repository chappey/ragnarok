// Shows a text, a Markdown file or an EPUB book to read: wrapped at a comfortable width, page by page, with its
// headings at the side and a search. It has that one file, which it cannot change.
// Try: run --file /a.epub read
package read

import "lib:app"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:pattern"
import "lib:ui"

// Our choices. A long novel has 3 MiB
TEXT_BYTES   :: 8 << 20
BLOCKS_MOST  :: 256 * 1024
SPANS_MOST   :: 256 * 1024
OUTLINE_MOST :: 4096
WHEEL_LINES  :: 3
SEARCH_US    :: u64(2_000_000)

INDEX_MOST :: (TEXT_BYTES + (int(GAP_CHAPTER) + 1) * BLOCKS_MOST) / INDEX_LINES + 2 // for all lines there can be

Focus :: enum u8 {
	Text,
	Outline,
	Search, // it is being typed
}

g_book: Book
g_name: string // of the file
g_refused: ui.Phrase // why nothing is shown
g_unread: bool // the disk failed before the end of the file

g_outline: [OUTLINE_MOST]u32 // blocks
g_outline_list: ui.List
g_outline_open: bool
g_focus: Focus

g_index: [INDEX_MOST]Walk
g_lines: int // of the whole book
g_width: int // the columns that it is wrapped at; 0: not yet
g_rows := 1 // that a page has
g_top: int // the line at the top
g_place: Walk // where the reader is: this stays when the lines change

g_field: ui.Field
g_message: string // until the next key
g_pattern: pattern.Pattern
g_machine: pattern.Machine
g_marking: bool // what the pattern matches is marked
g_found: [2]int // the match that was gone to

g_epub: Epub
g_markdown: Markdown
g_ui: ui.Context

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "read")
	ui.phrase_add(&g_refused, "Loading")
	view_draw()
	book_load()
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			stale |= ui.event(&g_ui, event)
			if key != 0 {
				stale = true
				key_take(key)
			}
			if event.kind == .Button {
				view_draw()
			}
		}
		if stale || idle { // waking for nothing may mean a new size
			view_draw()
		}
		app.wait()
	}
}

// -- Loading --

refuse :: proc "contextless" (parts: ..string) {
	g_refused.count = 0
	ui.phrase_add(&g_refused, ..parts)
}

book_load :: proc "contextless" () {
	if app.g_folder_count == 0 {
		refuse("Start it with a file: read <file>")
		return
	}
	file := &app.g_folders[0]
	g_name = string(file.root[:file.root_count])
	for i := len(g_name) - 1; i >= 0; i -= 1 {
		if g_name[i] == '/' {
			g_name = g_name[i + 1:]
			break
		}
	}
	ipc.window_title(g_name)
	if error := ipc.fs_call(&file.files, .Open); error != .None {
		refuse(ipc.fs_error_text(error))
		return
	}
	if file.channel.is_directory {
		refuse("This is a folder, and not a file")
		return
	}
	size := file.channel.size
	b := &g_book
	b.text = ipc.memory_new(TEXT_BYTES)[:TEXT_BYTES]
	b.blocks = ([^]Block)(ipc.memory_new(BLOCKS_MOST * size_of(Block)))[:BLOCKS_MOST]
	b.spans = ([^]Span)(ipc.memory_new(SPANS_MOST * size_of(Span)))[:SPANS_MOST]

	start, _ := ipc.fs_read(&file.files, 0, 4)
	if fmt.ends_fold(g_name, ".epub") || begins(string(start), "PK\x03\x04") {
		memory := ipc.memory_new(EPUB_BYTES)
		error := epub_read(&g_epub, b, size, file_read, &file.files, memory[:EPUB_BYTES], loading_check)
		ipc.memory_free(memory, EPUB_BYTES)
		if error != nil {
			refuse("Cannot open the book: ", error_text(error))
			return
		}
		if b.title_count > 0 {
			ipc.window_title(string(b.title[:b.title_count]))
		}
	} else if !text_load(&file.files, size) {
		return
	}
	if b.block_count == 0 {
		refuse("There is no text in it" if b.missing + b.damaged == 0 else "Nothing in this book can be read")
		return
	}
	g_refused.count = 0
	for block, i in b.blocks[:b.block_count] {
		if (block.kind == .Heading || block.opens_chapter) && g_outline_list.count < OUTLINE_MOST {
			g_outline[g_outline_list.count] = u32(i)
			g_outline_list.count += 1
		}
	}
}

// Plain text or Markdown. One byte more than has room shows whether there is more.
text_load :: proc "contextless" (files: ^ipc.Files, size: u64) -> bool {
	bytes := int(min(size, TEXT_BYTES)) + 1
	memory := ipc.memory_new(bytes)
	defer ipc.memory_free(memory, bytes)
	count, error := ipc.fs_load(files, memory[:bytes])
	if error != .None && count == 0 {
		refuse(ipc.fs_error_text(error))
		return false
	}
	g_unread = error != .None
	text := string(memory[:min(count, TEXT_BYTES)])
	switch {
	case begins(text, "\xFE\xFF"), begins(text, "\xFF\xFE"):
		refuse("This text is in UTF-16, which is not known here")
		return false
	case ipc.has(text, 0):
		refuse("This is no text")
		return false
	}
	text = newlines_unify(memory[:len(text)])
	if fmt.ends_fold(g_name, ".md") || fmt.ends_fold(g_name, ".markdown") {
		markdown_read(&g_markdown, &g_book, text)
	} else {
		plain_read(&g_book, text)
	}
	g_book.is_cut ||= count > TEXT_BYTES
	return true
}

file_read :: proc "contextless" (user_ptr: rawptr, offset: u64, into: []u8) -> bool {
	for done := 0; done < len(into); {
		data, error := ipc.fs_read((^ipc.Files)(user_ptr), offset + u64(done), min(len(into) - done, ipc.FILE_BYTES))
		if error != .None || len(data) == 0 {
			return false
		}
		done += copy(into[done:], data)
	}
	return true
}

// Between two chapters, so that the window can be closed meanwhile.
loading_check :: proc "contextless" () {
	for _, key in app.next() {
		if key == 'q' || key == keys.ESCAPE {
			ipc.exit()
		}
	}
}

// -- Moving --

// Wraps the text anew if it has another width now. The line where the reader is stays at the top.
lines_settle :: proc "contextless" (width, rows: int) {
	g_rows = max(rows, 1)
	if width != g_width {
		g_width = width
		g_lines = lines_count(&g_book, width, g_index[:])
	} else if g_top <= top_most() && line_walk(&g_book, g_width, g_index[:], g_top) == g_place {
		return
	}
	g_top = clamp(line_find(&g_book, g_width, g_index[:], g_lines, g_place), 0, top_most())
}

top_most :: proc "contextless" () -> int {
	return max(g_lines - g_rows, 0)
}

top_set :: proc "contextless" (line: int) {
	if g_width > 0 && g_lines > 0 {
		g_top = clamp(line, 0, top_most())
		g_place = line_walk(&g_book, g_width, g_index[:], g_top)
	}
}

// Shows a place in the text: at the top, or somewhere in sight.
place_show :: proc "contextless" (block, at: int, on_top: bool) {
	if g_width == 0 {
		return
	}
	line := line_find(&g_book, g_width, g_index[:], g_lines, {u32(block), u32(g_book.blocks[block].gap), u32(at)})
	if on_top {
		top_set(line)
	} else if line < g_top || line >= g_top + g_rows {
		top_set(line - g_rows / 3)
	}
}

// The last heading that is not below the first line with text, or -1
outline_now :: proc "contextless" () -> int {
	block := g_place.block
	low, high := 0, g_outline_list.count
	for low < high {
		middle := (low + high) / 2
		if g_outline[middle] <= block {
			low = middle + 1
		} else {
			high = middle
		}
	}
	return low - 1
}

outline_go :: proc "contextless" (index: int) {
	if index >= 0 && index < g_outline_list.count {
		block := int(g_outline[index])
		place_show(block, int(g_book.blocks[block].first), on_top = true)
	}
}

// The headings go away if they stand in the place of the text.
heading_choose :: proc "contextless" () {
	outline_go(g_outline_list.picked)
	g_focus = .Text
	g_outline_open &&= outline_is_beside()
}

outline_toggle :: proc "contextless" () {
	if g_outline_list.count == 0 {
		g_message = "There are no headings"
		return
	}
	g_outline_open = !g_outline_open
	g_focus = .Outline if g_outline_open else .Text
	g_outline_list.picked = max(outline_now(), 0)
}

// -- Keys --

key_take :: proc "contextless" (key: keys.Key) {
	g_message = ""
	switch g_focus {
	case .Search:
		switch key {
		case '\n':
			g_focus = .Text
			search_begin()
		case keys.ESCAPE: g_focus = .Text
		case:             ui.field_key(&g_field, key)
		}
		return
	case .Outline:
		if ui.list_key(&g_outline_list, key) {
			return
		}
		switch key {
		case '\n', 'l', keys.RIGHT:
			heading_choose()
			return
		case keys.ESCAPE, 'h', keys.LEFT:
			outline_toggle()
			return
		}
	case .Text:
	}
	switch key {
	case 'q', keys.ESCAPE: ipc.exit()
	case 't':              outline_toggle()
	case keys.TAB:
		if g_outline_open && outline_is_beside() {
			g_focus = .Text if g_focus == .Outline else .Outline
		}
	case 'j', keys.DOWN:                                      top_set(g_top + 1)
	case 'k', keys.UP:                                        top_set(g_top - 1)
	case ' ', 'l', keys.RIGHT, keys.PAGE_DOWN:                top_set(g_top + g_rows)
	case 'h', keys.LEFT, keys.PAGE_UP, keys.BACKSPACE:        top_set(g_top - g_rows)
	case keys.CONTROL | 'd':                                  top_set(g_top + max(g_rows / 2, 1))
	case keys.CONTROL | 'u':                                  top_set(g_top - max(g_rows / 2, 1))
	case 'g', keys.HOME:                                      top_set(0)
	case 'G', keys.END:                                       top_set(top_most())
	case ']':                                                 outline_go(outline_now() + 1)
	case '[':
		now := outline_now()
		if now >= 0 && g_place.block == g_outline[now] {
			now -= 1
		}
		outline_go(max(now, 0))
	case '/':
		g_focus = .Search
		g_field.count = 0
	case 'n': search(true)
	case 'N': search(false)
	}
}

// -- The search --

// Without a capital letter in it, all letters are alike.
search_begin :: proc "contextless" () {
	text := ui.field_text(&g_field)
	g_marking = false
	if text == "" {
		return
	}
	exact, escaped := false, false
	for i in 0 ..< len(text) {
		exact ||= !escaped && text[i] >= 'A' && text[i] <= 'Z'
		escaped = !escaped && text[i] == '\\'
	}
	if error := pattern.compile(&g_pattern, text, any_case = !exact); error != .None {
		g_message = pattern.error_text(error)
		return
	}
	g_marking, g_found = true, -1
	search(true)
}

// Goes to the next match behind the last one, if that is in sight, or else from the top of the page. Then on from the
// other end. A match is never in two blocks.
search :: proc "contextless" (forward: bool) {
	if !g_marking {
		g_message = "There is nothing to look for: / begins a search"
		return
	}
	b := &g_book
	if g_width == 0 || b.block_count == 0 {
		return
	}
	block, from := int(g_place.block), max(int(g_place.at), int(b.blocks[g_place.block].first))
	if found := block_of(g_found[0]); g_found[0] >= 0 {
		line := line_find(b, g_width, g_index[:], g_lines, {u32(found), u32(b.blocks[found].gap), u32(g_found[0])})
		if line >= g_top && line < g_top + g_rows {
			block, from = found, max(g_found[1], g_found[0] + 1) if forward else g_found[0]
		}
	}
	until := ipc.now_us() + SEARCH_US
	for step in 0 ..= b.block_count { // the first block twice: for what is on its other side
		if ipc.now_us() > until {
			g_message = "That takes too long"
			return
		}
		at := (block + step if forward else block - step + b.block_count) % b.block_count
		first, end := int(b.blocks[at].first), int(b.blocks[at].end)
		low, high := first, end // where a match may begin
		if step == 0 && forward {
			low = clamp(from, first, end)
		} else if step == 0 {
			high = from - 1
		}
		text := b.text[first:end]
		found: [2]int = -1
		for next := low - first; ipc.now_us() <= until; {
			match := pattern.find(&g_pattern, &g_machine, text, next) or_break
			if first + int(match[0]) > high {
				break
			}
			next = pattern.after(text, match)
			if match[1] > match[0] { // an empty one shows nothing
				found = {first + int(match[0]), first + int(match[1])}
				if forward {
					break
				}
			}
		}
		if found[0] >= 0 {
			g_found = found
			place_show(at, found[0], on_top = false)
			return
		}
	}
	g_message = "Not found"
}

block_of :: proc "contextless" (at: int) -> int {
	low, high := 0, max(g_book.block_count - 1, 0)
	for low < high {
		middle := (low + high + 1) / 2
		if int(g_book.blocks[middle].first) > at {
			high = middle - 1
		} else {
			low = middle
		}
	}
	return low
}