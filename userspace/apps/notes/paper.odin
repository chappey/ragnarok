package notes

import "lib:document/pdf"
import "lib:document/pdf_export"
import "lib:strings"
import "lib:ui"

/*
The open note as a PDF, as the preview shows it. Its rows are those of the preview, made anew without any wrapping, and then
lines that belong together become one block of lib:document/pdf. [doc:services/42-notes#42] (42.15)
*/

PAPER_WIDTHS :: [Shape]int{.Text = 1 << 30, .Title = 1 << 30, .Heading = 1 << 30, .Gap = 1 << 30, .Rule = 1 << 30, .Code = 1 << 30}

@(private = "file")
g_block_count: int // of g_sheet.rows, each a block then: `line` is its first line, and `is_first` that there is room above it

@(private = "file")
g_title: ui.Field

// Shows the papers.
paper_ask :: proc "contextless" () {
	if !g_open.is_open || g_open.error != .None {
		message_set("There is no note open")
		return
	}
	pdf_export.ask(paper_source(), ui.field_text(&g_open.name))
	paper_say()
}

// Writes it if the user has chosen a file.
paper_save :: proc "contextless" () {
	source := paper_source()
	g_title.count = 0
	title_make(&g_title)
	pdf_export.chosen_save(source, ui.field_text(&g_open.name), ui.field_text(&g_title))
	paper_say()
}

// Goes on with counting or writing. True if that shows.
paper_step :: proc "contextless" () -> bool {
	shows := pdf_export.step(paper_source())
	paper_say()
	return shows
}

paper_say :: proc "contextless" () {
	if pdf_export.g_note.count > 0 {
		message_set(ui.phrase_text(&pdf_export.g_note))
		g_message_is_good = !pdf_export.g_is_trouble
	}
}

// The heading that the note begins with, or else its name without the ending
@(private = "file")
title_make :: proc "contextless" (into: ^ui.Field) {
	s, text := &g_sheet, text_now()
	if g_block_count > 0 && s.rows[0].shape == .Title {
		for i in s.rows[0].start ..< s.rows[0].end {
			if .Hidden not_in s.looks[i] && into.count < len(into.bytes) {
				into.bytes[into.count] = text[i]
				into.count += 1
			}
		}
		if into.count > 0 {
			return
		}
	}
	name := ui.field_text(&g_open.name)
	ui.field_set(into, name[:len(name) - 3 if strings.ends_fold(name, ".md") else len(name) - 4])
}

@(private = "file")
paper_source :: proc "contextless" () -> pdf.Prose_Source {
	g_block_count = 0
	if g_open.is_open && g_open.error == .None {
		blocks_make()
	}
	return {nil, g_block_count, block_get, look_get}
}

// The preview makes its rows again when it is drawn next.
@(private = "file")
blocks_make :: proc "contextless" () {
	s, text := &g_sheet, text_now()
	g_sheet_stale = true
	sheet_make(s, &g_page, text, PAPER_WIDTHS)
	last := -2 // the line that the block above ends with
	for row in s.rows[:s.row_count] {
		row := row
		if row.shape == .Gap {
			continue
		}
		line := &g_page.lines[row.line]
		index := int(row.line)
		if g_block_count > 0 && index == last + 1 {
			above := &s.rows[g_block_count - 1]
			over := &g_page.lines[above.line]
			joins := row.shape == .Code && above.shape == .Code
			joins ||= row.shape == .Text && above.shape == .Text && line.kind == over.kind && line.indent == over.indent && (line.kind == .Text || line.kind == .Quote)
			if joins {
				for i in above.end ..< row.start { // the mark of a quote, and blanks
					s.looks[i] = {.Hidden} if text[i] != '\n' else {}
				}
				above.end = row.end
				last = index
				continue
			}
		}
		row.is_first = index != last + 1 || row.shape != .Text
		last = index
		s.rows[g_block_count] = row
		g_block_count += 1
	}
}

@(private = "file")
block_get :: proc "contextless" (_: rawptr, index: int) -> (to: pdf.Prose_Block) {
	text, row := text_now(), &g_sheet.rows[index]
	line := &g_page.lines[row.line]
	to.text = text[row.start:row.end]
	to.gap = 1 if row.is_first else 0
	switch row.shape {
	case .Gap:
	case .Rule: return {kind = .Rule, gap = 1}
	case .Code:
		to.kind = .Code
		return
	case .Title, .Heading:
		to.kind = .Heading
	case .Text:
	}
	to.left = int(line.indent)
	mark := text[line.at:line.content]
	switch line.kind {
	case .Text, .Code:
	case .Heading:
		to.kind, to.level, to.left, to.is_entry, to.gap = .Heading, int(line.column) - 1, 0, true, 1
	case .Quote:
		to.bars = 1 << uint(min(to.left, 31))
		to.left += 2
	case .Item:
		to.left += int(line.column)
		to.marker = "•" if line.column == 2 else mark[:line.column - 1]
	case .Task:
		to.left += int(line.column)
		to.marker = pdf.PROSE_TASK
	case .Done:
		to.left += int(line.column)
		to.marker = pdf.PROSE_DONE
	}
	return
}

@(private = "file")
look_get :: proc "contextless" (_: rawptr, index, at: int) -> (look: pdf.Prose_Look) {
	s, text, row := &g_sheet, text_now(), &g_sheet.rows[index]
	from, end := int(row.start) + at, int(row.end)
	looks := s.looks[from]
	place := from
	for place < end && s.looks[place] == looks && text[place] != '\r' {
		place += 1
	}
	if place == from { // the end of a line of code
		return {{.Hidden}, at + 1, ""}
	}
	for part in ([?]struct {
			from: Look,
			to:   pdf.Prose_Style,
		}{{.Hidden, {.Hidden}}, {.Strong, {.Strong}}, {.Emphasis, {.Emphasis}}, {.Code, {.Code}}, {.Struck, {.Struck}}, {.Tag, {.Muted}}}) {
		look.style += part.to if part.from in looks else {}
	}
	if g_page.lines[row.line].kind == .Done {
		look.style += {.Struck, .Muted}
	}
	if .Link in looks {
		if owner := link_at(s, from); owner >= 0 {
			l := &s.links[owner]
			place = min(place, int(l.to))
			target := text[l.target:l.target_end]
			for scheme in ([3]string{"https://", "http://", "mailto:"}) { // no other can be followed on paper
				look.uri = target if l.kind == .Address && strings.starts_fold(target, scheme) else look.uri
			}
		}
	}
	look.end = place - int(row.start)
	return
}
