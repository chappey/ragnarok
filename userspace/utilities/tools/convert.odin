package tools

import "lib:document/html"
import "lib:document/markdown"
import "lib:document/model"
import "lib:document/plain"
import "lib:document/terminal"
import "lib:document/xhtml"
import "lib:encoding/xml"
import "lib:ipc"
import "lib:strings"

/*
Documents from one format to another, as pandoc does it (https://pandoc.org/MANUAL.html): a reader makes the document model
of lib:document/model from any format, and a writer makes any other from that. Services 7.16
*/

// Our choices, as large as a document in `read`
CONVERT_BYTES  :: 32 << 20
CONVERT_BLOCKS :: 1 << 18
CONVERT_SPANS  :: 1 << 20
CONVERT_LINKS  :: 1 << 16

@(private = "file")
From :: enum u8 {
	Markdown,
	Html,
	Text,
}

@(private = "file")
g_reader: markdown.Reader
@(private = "file")
g_document: model.Document

convert :: proc "contextless" () {
	to_text := false
	switch g_values['t'] {
	case "", "html":
	case "text": to_text = true
	case:        fail("-t is html or text, not ", g_values['t'])
	}
	for file_next() {
		from := from_find()
		text := xml.newlines_unify(file_whole())
		d := &g_document
		bytes := min(len(text) * 2 + 4096, CONVERT_BYTES) // tables get wider, and tabs
		blocks, spans, links := min(len(text) + 16, CONVERT_BLOCKS), min(len(text) + 16, CONVERT_SPANS), min(len(text) / 4 + 16, CONVERT_LINKS)
		d^ = {
			text      = ipc.memory_new(bytes)[:bytes],
			blocks    = ([^]model.Block)(ipc.memory_new(blocks * size_of(model.Block)))[:blocks],
			spans     = ([^]model.Span)(ipc.memory_new(spans * size_of(model.Span)))[:spans],
			links     = ([^]model.Link)(ipc.memory_new(links * size_of(model.Link)))[:links],
			addresses = ipc.memory_new(bytes)[:bytes],
		}
		switch from {
		case .Markdown: markdown.read(&g_reader, d, text)
		case .Html:     xhtml.read(d, text)
		case .Text:     plain.read(d, text)
		}
		if d.is_cut {
			fail(file_title(), " is too long")
		}
		if to_text {
			w := terminal.Writer{put = put_text}
			terminal.write(&w, d)
		} else {
			w := html.Writer{put = put_text}
			html.write(&w, d)
		}
		ipc.memory_free(raw_data(d.text), bytes)
		ipc.memory_free(([^]u8)(raw_data(d.blocks)), blocks * size_of(model.Block))
		ipc.memory_free(([^]u8)(raw_data(d.spans)), spans * size_of(model.Span))
		ipc.memory_free(([^]u8)(raw_data(d.links)), links * size_of(model.Link))
		ipc.memory_free(raw_data(d.addresses), bytes)
	}
}

@(private = "file")
put_text :: proc "contextless" (text: string) {
	put(text)
}

// By -f, or by the name of the file. From a pipe it is Markdown.
@(private = "file")
from_find :: proc "contextless" () -> From {
	switch g_values['f'] {
	case "":
	case "markdown": return .Markdown
	case "html":     return .Html
	case "text":     return .Text
	case:            fail("-f is markdown, html or text, not ", g_values['f'])
	}
	name := file_title()
	for ending in ([?]string{".html", ".htm", ".xhtml"}) {
		if strings.ends_fold(name, ending) {
			return .Html
		}
	}
	return .Markdown if name == "-" || strings.ends_fold(name, ".md") || strings.ends_fold(name, ".markdown") else .Text
}
