/*
The documents of the system at a prompt: a section by its number, or where some words are, and as `man` the page of a
utility or an app. Services 90. Try: doc services 22.13, man grep

  doc.odin   what was asked for, and reading the documents
  man.odin   the pages of `man`
  text.odin  putting out Markdown
*/
package doc

import "lib:document/terminal"
import "lib:encoding/xml"
import "lib:fmt"
import "lib:ipc"
import "lib:strings"
import "lib:system/manual"
import "lib:system/utility"

// Our choices
MEMORY        :: 4 << 20 // for one document
EXCERPT_BYTES :: 120 // of a line that was found, if there is no screen that says how wide it is
EXCERPT_LEAST :: 16 // less than that says nothing
LABEL_BYTES   :: 18 // "Architecture " and the like, or "Foundations 1.1" and room

g_files: ^ipc.Files // the folder with the documents, or with the pages
g_memory: []u8
g_words: []utility.Word

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	id, _, words := utility.open(start)
	columns, _ := utility.screen_size()
	g_out = {put = utility.put_string, columns = max(columns - 1, 0)} // a full last column would leave an empty line
	g_files = utility.g_looked[0]
	g_memory = ipc.memory_new(MEMORY)[:MEMORY]
	if id == .Man {
		page_write(words[0].text)
		utility.finish()
	}
	there := false
	for i in 0 ..< len(manual.documents) {
		there ||= document_open(i) == .None
	}
	if !there {
		utility.fail("this system has no documents: there is no folder docs on its disk")
	}
	if len(words) == 0 {
		documents_list()
		utility.finish()
	}
	document, named := manual.document_find(words[0].text)
	if _, only_finds := utility.option("f"); only_finds {
		named = false
	}
	if named {
		text := document_read(document)
		words = words[1:]
		if len(words) == 0 {
			contents_put(text)
			utility.finish()
		}
		if number, ok := number_of(words); ok {
			if !section_put(text, number, words) {
				utility.fail(manual.documents[document], " has no section ", words[0].text)
			}
			utility.finish()
		}
		if section_put(text, {}, words) {
			utility.finish()
		}
	}
	found := false
	number, by_number := number_of(words)
	for titles in ([?]bool{true, false}) { // what is about them comes before what only has them
		for name, i in manual.documents {
			if (named && i != document) || document_open(i) != .None {
				continue
			}
			text := document_read(i)
			if by_number {
				found |= titles && number_find(name, text, number)
			} else {
				found |= words_find(name, text, words, titles)
			}
		}
	}
	if !found {
		utility.fail("nothing in ", manual.documents[document] if named else "the documents", " has ", "that number" if by_number else "all of these words" if len(words) > 1 else "this word")
	}
	utility.finish()
}

number_of :: proc "contextless" (words: []utility.Word) -> (number: manual.Number, ok: bool) {
	if len(words) != 1 {
		return
	}
	count: int
	number, count = manual.number_read(words[0].text)
	return number, count > 0 && count == len(words[0].text)
}

document_open :: proc "contextless" (index: int) -> ipc.Fs_Error {
	if g_files == nil {
		return .Not_Found
	}
	buffer: [32]u8
	return ipc.fs_call(g_files, .Open, fmt.bprintf(buffer[:], "%s.md", manual.documents[index]))
}

document_read :: proc "contextless" (index: int) -> string {
	error := document_open(index)
	count: int
	if error == .None {
		count, error = ipc.fs_load(g_files, g_memory)
	}
	if error != .None {
		utility.fail(manual.documents[index], ": ", ipc.fs_error_text(error))
	}
	return xml.newlines_unify(g_memory[:count])
}

// The next line of a text, without its end.
line_next :: proc "contextless" (rest: ^string) -> (line: string, ok: bool) {
	if rest^ == "" {
		return
	}
	end := 0
	for end < len(rest^) && rest[end] != '\n' {
		end += 1
	}
	line = rest[:end]
	rest^ = rest[min(end + 1, len(rest^)):]
	return line, true
}

documents_list :: proc "contextless" () {
	for name, i in manual.documents {
		if document_open(i) != .None {
			continue
		}
		rest := document_read(i)
		title := line_next(&rest) or_continue
		m, _ := manual.mark_read(title)
		sections := 0
		fenced := false
		for line in line_next(&rest) {
			fenced ~= is_fence(line)
			if more, ok := manual.mark_read(line); ok && more.level == 2 && !fenced {
				sections += 1
			}
		}
		label_put(name, {})
		title_write(m.title)
		buffer: [32]u8
		utility.put(fmt.bprintf(buffer[:], ", %i sections\n", sections))
	}
}

// The headings
contents_put :: proc "contextless" (text: string) {
	rest, fenced := text, false
	for line in line_next(&rest) {
		fenced ~= is_fence(line)
		m := manual.mark_read(line) or_continue
		if m.level < 2 || fenced {
			continue
		}
		label_put("  " if m.level > 2 else "", m.number, 8)
		title_write(m.title)
		utility.put("\n")
	}
}

// Prints the section with a number, or the one that is called like the words, up to the next one of its kind.
section_put :: proc "contextless" (text: string, number: manual.Number, words: []utility.Word) -> bool {
	rest, fenced := text, false
	first, end, level := -1, len(text), 0
	for {
		at := len(text) - len(rest)
		line := line_next(&rest) or_break
		fenced ~= is_fence(line)
		m, is_mark := manual.mark_read(line)
		if !is_mark || fenced { // code can have lines that look like headings
			continue
		}
		if first >= 0 {
			if level == 0 || (m.level > 0 && m.level <= level) {
				end = at
				break
			}
		} else if m.number == number if number != {} else title_is(m.title, words) {
			first, level = at, m.level
		}
	}
	if first < 0 {
		return false
	}
	section_write(text[first:end])
	return true
}

// Whether a title is made of just these words, up to a colon: "Tools: `userspace/lib/system/registry`" is called Utilities.
title_is :: proc "contextless" (title: string, words: []utility.Word) -> bool {
	title := title
	for i in 0 ..< len(title) {
		if title[i] == ':' {
			title = title[:i]
			break
		}
	}
	at := 0
	for w in words {
		if at > 0 {
			if at >= len(title) || title[at] != ' ' {
				return false
			}
			at += 1
		}
		if !strings.starts_fold(title[at:], w.text) {
			return false
		}
		at += len(w.text)
	}
	return at == len(title)
}

number_find :: proc "contextless" (name, text: string, number: manual.Number) -> (found: bool) {
	rest, fenced := text, false
	for line in line_next(&rest) {
		fenced ~= is_fence(line)
		if m, ok := manual.mark_read(line); ok && !fenced && m.number == number {
			label_put(name, number)
			if m.title != "" {
				title_write(m.title)
			} else {
				excerpt_put(line_text(m.rest), nil, LABEL_BYTES)
			}
			utility.put("\n")
			found = true
		}
	}
	return
}

// A line for each paragraph that has all of the words: those whose title has them, or the others.
words_find :: proc "contextless" (name, text: string, words: []utility.Word, titles: bool) -> (found: bool) {
	rest, fenced := text, false
	last: manual.Mark // what we are in
	for line in line_next(&rest) {
		fenced ~= is_fence(line)
		shown := line
		m, is_mark := manual.mark_read(line)
		if is_mark && !fenced {
			last = m
			if has_all(m.title, words) {
				if titles {
					found = true
					label_put(name, m.number)
					title_write(m.title)
					utility.put("\n")
				}
				continue
			}
			shown = m.rest
		}
		if titles || !has_all(line, words) {
			continue
		}
		found = true
		label_put(name, last.number)
		used := LABEL_BYTES
		if last.title != "" && (last.number == {} || is_mark) {
			title := line_text(last.title)
			utility.put(title)
			utility.put(": ")
			used += len(title) + 2
		}
		excerpt_put(line_text(shown), words, used)
		utility.put("\n")
	}
	return
}

has_all :: proc "contextless" (text: string, words: []utility.Word) -> bool {
	for w in words {
		if strings.find_fold(text, w.text) < 0 {
			return false
		}
	}
	return true
}

// A name and a number, with blanks behind them up to a width.
label_put :: proc "contextless" (name: string, number: manual.Number, width := LABEL_BYTES) {
	digits: [48]u8
	text := ""
	if number.point > 0 {
		text = fmt.bprintf(digits[:], "%i.%i", number.section, number.point)
	} else if number.section > 0 {
		text = fmt.bprintf(digits[:], "%i", number.section)
	}
	between := " " if name != "" && text != "" else ""
	terminal.style_set(&g_out, {.Code} if g_out.columns > 0 else {})
	utility.put(name)
	utility.put(between)
	utility.put(text)
	terminal.style_set(&g_out, {})
	for _ in len(name) + len(between) + len(text) ..< width {
		utility.put(" ")
	}
}