package doc

import "lib:document/markdown"
import "lib:document/model"
import "lib:document/terminal"
import "lib:ipc"
import "lib:strings"
import "lib:system/utility"

LINE_BYTES :: 8192 // our choice: of a title or a paragraph that was found

g_out: terminal.Writer
@(private = "file")
g_reader: markdown.Reader
@(private = "file")
g_section: model.Document
@(private = "file")
g_line: struct {
	document: model.Document,
	text:     [LINE_BYTES]u8,
	blocks:   [16]model.Block,
	spans:    [512]model.Span,
}

// Puts out Markdown, wrapped to the screen.
section_write :: proc "contextless" (text: string) {
	bytes := len(text) * 2 + 4096 // tables get wider, and tabs
	count := len(text) / 2 + 16 // a block or span has a character and an end
	g_section = {
		text   = ipc.memory_new(bytes)[:bytes],
		blocks = ([^]model.Block)(ipc.memory_new(count * size_of(model.Block)))[:count],
		spans  = ([^]model.Span)(ipc.memory_new(count * size_of(model.Span)))[:count],
	}
	markdown.read(&g_reader, &g_section, text)
	terminal.write(&g_out, &g_section)
}

@(private = "file")
line_read :: proc "contextless" (line: string) -> ^model.Document {
	g := &g_line
	g.document = {text = g.text[:], blocks = g.blocks[:], spans = g.spans[:]}
	markdown.read(&g_reader, &g.document, line)
	return &g.document
}

// The text of a line without its marks, until the next call
line_text :: proc "contextless" (line: string) -> string {
	d := line_read(line)
	return string(d.text[:d.count])
}

title_write :: proc "contextless" (title: string) {
	d := line_read(title)
	terminal.text_write(&g_out, d, 0, d.count)
	terminal.style_set(&g_out, {})
}

// A part of a line that fits behind `used` columns, around the first of the words. The line has no marks any more.
excerpt_put :: proc "contextless" (plain: string, words: []utility.Word, used: int) {
	room := g_out.columns - used if g_out.columns > 0 else EXCERPT_BYTES
	if room < EXCERPT_LEAST {
		return
	}
	at, count := 0, 0
	for w in words {
		if found := strings.find_fold(plain, w.text); found >= 0 && (count == 0 || found < at) {
			at, count = found, len(w.text)
		}
	}
	from := max(at - room / 3, 0)
	to := min(from + room, len(plain))
	from = max(min(from, to - room), 0)
	for from > 0 && from < at && plain[from - 1] != ' ' {
		from += 1
	}
	for to < len(plain) && to > at + count && plain[to] != ' ' {
		to -= 1
	}
	if from >= to {
		from, to = at, at + count
	}
	utility.put(plain[from:at])
	terminal.style_set(&g_out, {.Strong})
	utility.put(plain[at:][:min(count, to - at)])
	terminal.style_set(&g_out, {})
	utility.put(plain[min(at + count, to):to])
}

// Whether a line begins or ends code
is_fence :: proc "contextless" (line: string) -> bool {
	text := line
	for text != "" && text[0] == ' ' {
		text = text[1:]
	}
	return len(text) >= 3 && text[:3] == "```"
}
