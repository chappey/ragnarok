package notes

import "lib:app"
import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:paper"
import "lib:pattern"
import "lib:theme"
import "lib:time"
import "lib:ui"

LIST_COLUMNS :: 34 // our choice, as are all of these: with the border
LIST_LEAST   :: 24
ALL_LEAST    :: 104 // for the list, the text and the preview
TAGS_LEAST   :: 12 // rows of the list, or there are no tags below it
BOTH_LEAST   :: 70 // in a narrower window there is one pane at a time
DATE_COLUMNS :: 12
NAME_LEAST   :: 14
CELLS_MOST   :: 512 // of a row
MARKING_US   :: u64(50_000) // of a picture, for marking what the filter finds

g_tag_list := ui.List{plain = true}

@(rodata)
list_actions := [?]Action{.New, .Filter, .Daily, .Preview, .Add, .Edit, .Undo, .Delete, .Paper, .Quit}
@(rodata)
note_actions := [?]Action{.Check, .Add, .Change, .Preview, .Follow, .Edit, .Cut, .Undo, .Daily, .Delete, .New, .Filter, .Paper, .Quit}
@(rodata)
action_names := [Action]string {
	.None   = "",
	.Back   = "h Notes",
	.New    = "n New",
	.Filter = "/ Filter",
	.Check  = "Space Check",
	.Add    = "a Add",
	.Change = "Enter Change",
	.Edit   = "e Edit",
	.Cut    = "x Cut",
	.Undo   = "u Undo",
	.Delete = "d Delete",
	.Quit   = "q Quit",
	.Preview = "p Preview",
	.Paper  = "^P PDF",
	.Daily  = "^D Today",
	.Follow = "f Follow",
}

view_draw :: proc "contextless" () {
	c := &g_ui
	if !app.frame_begin(c) {
		return
	}
	if g_mode == .Delete || g_mode == .Offer {
		ui.dialog_begin(c)
	}
	paper.panel_begin(c)
	area := draw.inset(c.surface.clip, theme.PADDING)
	whole := area
	panes := panes_choose(c, area.w)
	has_both := panes.list && (panes.text || panes.sheet)
	action := status_draw(c, ui.status_bar(c, &area), has_both)
	was_in_note, again := g_in_note, false
	tag: string
	if panes.list {
		side := area
		if has_both {
			side = draw.split_left(&area, clamp(area.w * 3 / 10, ui.columns(c, LIST_LEAST), ui.columns(c, LIST_COLUMNS)))
			draw.split_left(&area, theme.GAP_OUT)
		}
		inside := ui.panel(c, side, border = theme.BORDER if g_in_note else theme.ACCENT)
		tag = tags_draw(c, &inside)
		click := list_draw(c, inside)
		if click != .None && g_list.count > 0 {
			g_mode, g_in_note = .Panes, click == .Again || !has_both
			picked_open()
			again = true
		}
	}
	line, link := g_line, -1
	border := theme.ACCENT if g_in_note else theme.BORDER
	if panes.text {
		side := draw.split_left(&area, (area.w - theme.GAP_OUT) / 2) if panes.sheet else area
		if note_draw(c, ui.panel(c, side, border = border)) {
			action = .Check
		}
		if panes.sheet {
			draw.split_left(&area, theme.GAP_OUT)
		}
	}
	if panes.sheet {
		click := sheet_draw(c, ui.panel(c, area, border = theme.BORDER if panes.text else border))
		link = click.link
		tag = click.tag if click.tag != "" else tag
		action = .Check if click.box else action
	}
	answer: ui.Answer
	#partial switch g_mode {
	case .Delete: answer = ui.dialog(c, "Delete this note for good?", ui.field_text(&g_open.name), "Delete (y)")
	case .Offer:  answer = ui.dialog(c, "There is no such note yet. Make it?", ui.field_text(&g_offer), "Make it (y)")
	}
	paper_ended := paper.panel_draw(c, whole)
	app.frame_end(c)
	if paper_ended {
		paper_say()
		view_draw()
		return
	}
	if answer != .None || action != .None || again || g_in_note != was_in_note || line != g_line || link >= 0 || tag != "" {
		if g_mode == .Offer {
			offer_answer(answer)
		} else {
			delete_answer(answer)
		}
		switch {
		case tag != "":  tag_switch(tag)
		case link >= 0:  link_follow(link)
		case:            action_do(action)
		}
		view_draw()
	}
}

// The tags of all notes below the list, those that most of them have first. Returns the one that was clicked.
tags_draw :: proc "contextless" (c: ^ui.Context, area: ^draw.Rect) -> (clicked: string) {
	t := &g_tags[g_tags_now]
	lines := area.h / ui.line_height(c)
	if t.count == 0 || lines < TAGS_LEAST {
		return
	}
	@(static) shown: [TAGS_MOST]u16
	typed := tag_typed() if g_mode == .Filter else ""
	count := 0
	for &tag, i in t.items[:t.count] { // while one is typed, those that it can become
		if typed == "" || fmt.starts_fold(tag_text(&tag), typed[1:]) {
			shown[count] = u16(i)
			count += 1
		}
	}
	if count != g_tag_list.count {
		g_tag_list = {count = count, plain = true}
	}
	place := draw.split_bottom(area, (min(count, lines / 3) + 1) * ui.line_height(c))
	draw.split_bottom(area, theme.GAP_OUT)
	draw.fill(c.surface, {place.x, place.y - theme.GAP_IN, place.w, 1}, theme.BORDER)
	head := ui.line_take(c, &place)
	ui.label(c, {head.x + theme.PADDING, head.y, max(head.w - theme.PADDING, 0), head.h}, "Tags  #", theme.MUTED_HI)
	rows, click := ui.list(c, place, &g_tag_list)
	if click != .None && g_tag_list.picked < count {
		clicked = tag_text(&t.items[shown[g_tag_list.picked]])
	}
	for r, index in ui.list_row(&rows) {
		tag := &t.items[shown[index]]
		row := r
		ui.number(c, draw.split_right(&row, ui.columns(c, 5)), u64(tag.notes), theme.MUTED_HI)
		name := tag_text(tag)
		color := theme.ACCENT if tag_is_wanted(name) else theme.FG
		ui.label_next(c, &row, "#", color)
		ui.label(c, row, name, color)
	}
	return
}

// What is typed, or what went wrong, or else what can be done here: each of that is a key and a button.
status_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, has_both: bool) -> (clicked: Action) {
	if g_message_count > 0 {
		ui.label(c, r, string(g_message[:g_message_count]), theme.OK if g_message_is_good else theme.ERR)
		return
	}
	if paper.is_asking() {
		ui.label(c, r, "Save as a PDF for which paper?  Enter where  Esc back", theme.MUTED_HI)
		return
	}
	switch g_mode {
	case .Filter: ui.text_input(c, hint_draw(c, r, "#tag or text  Enter keep  Esc clear"), "/", &g_filter)
	case .Follow:
		rest := r
		for choice, i in g_choice[:g_choice_count] {
			name: ui.Phrase
			ui.phrase_number(&name, u64(i + 1))
			l := &g_sheet.links[choice]
			ui.phrase_add(&name, " ", text_now()[l.from:l.to])
			text := ui.phrase_text(&name)
			width := min(ui.columns(c, ui.text_columns(text) + 2), rest.w)
			if width > 0 && ui.button(c, draw.split_left(&rest, width), text, color = theme.ACCENT) {
				g_mode = .Panes
				link_follow(choice)
				break
			}
		}
	case .Make:   ui.text_input(c, hint_draw(c, r, "Enter make  Esc cancel"), "New note: ", &g_field)
	case .Add:    ui.text_input(c, hint_draw(c, r, "Enter add  Tab task  Esc end"), "Add: ", &g_field)
	case .Change: ui.text_input(c, hint_draw(c, r, "Enter save  Tab task  Esc cancel"), "Line: ", &g_field)
	case .Panes, .Delete, .Offer:
		rest := r
		if g_in_note && !has_both {
			action_draw(c, &rest, .Back, &clicked)
		}
		for action in note_actions[:] if g_in_note else list_actions[:] {
			action_draw(c, &rest, action, &clicked) or_break
		}
	}
	return
}

// Says at the right what the keys do, if more than half is left for what is typed.
hint_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, text: string) -> draw.Rect {
	rest := r
	if width := ui.columns(c, len(text) + 1); width < r.w / 2 {
		ui.label(c, draw.split_right(&rest, width), text, theme.MUTED_HI, .Right)
	}
	return rest
}

// False if there is no room.
action_draw :: proc "contextless" (c: ^ui.Context, r: ^draw.Rect, action: Action, clicked: ^Action) -> bool {
	name := action_names[action]
	width := ui.columns(c, len(name) + 2)
	if width > r.w {
		return false
	}
	if ui.button(c, draw.split_left(r, width), name, color = theme.MUTED_HI) {
		clicked^ = action
	}
	return true
}

list_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> ui.Click {
	area := r
	head := ui.line_take(c, &area)
	draw.split_top(&area, theme.GAP_IN)
	head = {head.x + theme.PADDING, head.y, max(head.w - 2 * theme.PADDING, 0), head.h}
	count: ui.Phrase
	ui.phrase_number(&count, u64(g_list.count))
	if g_filters || g_wanted_count > 0 {
		ui.phrase_add(&count, " of ")
		ui.phrase_number(&count, u64(g_count))
	}
	ui.phrase_add(&count, "+" if g_more else "")
	text := ui.phrase_text(&count)
	ui.label(c, draw.split_right(&head, ui.columns(c, len(text) + 1)), text, theme.WARN if g_more else theme.MUTED_HI, .Right)
	if g_filter.count > 0 {
		ui.label_next(c, &head, "/", theme.ACCENT)
		ui.label(c, head, ui.field_text(&g_filter), theme.FG_HI, .Tail)
	} else {
		ui.label(c, head, "Notes", theme.MUTED_HI)
	}
	if g_unsearched { // too many or too large
		line := draw.split_bottom(&area, ui.line_height(c))
		ui.label(c, {line.x + theme.PADDING, line.y, max(line.w - theme.PADDING, 0), line.h}, "Some not searched", theme.WARN)
	}
	if g_list.count == 0 {
		if g_count > 0 {
			empty_draw(c, area, "Nothing has that", "Esc ends the filter")
		} else {
			empty_draw(c, area, "No notes yet", "n makes one")
		}
		return .None
	}
	rows, click := ui.list(c, area, &g_list)
	offset := int(ipc.window_preferences().utc_offset_min)
	for place, index in ui.list_row(&rows) {
		note := &g_notes[g_shown[index]]
		row := place
		if note.modified != 0 && row.w >= ui.columns(c, NAME_LEAST + DATE_COLUMNS) {
			text: [time.TEXT_BYTES]u8
			date := time.date_text(text[:], time.date_with_offset(note.modified, offset))
			ui.label(c, draw.split_right(&row, ui.columns(c, DATE_COLUMNS)), date, theme.MUTED_HI, .Right)
		}
		name := note.name
		if ui.columns(c, ui.text_columns(name)) > row.w {
			ui.label(c, draw.split_right(&row, ui.columns(c, 2)), "..", theme.MUTED)
		}
		stem := len(name) - (3 if fmt.ends_fold(name, ".md") else 4)
		ui.label_next(c, &row, name[:stem], theme.FG_HI if index == g_list.picked else theme.FG)
		ui.label(c, row, name[stem:], theme.MUTED_HI)
	}
	return click
}

// Two lines in the middle of a pane that has nothing else.
empty_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, what, how: string) {
	area := r
	draw.split_top(&area, (r.h - 2 * ui.line_height(c)) * 2 / 5)
	ui.label(c, ui.line_take(c, &area), what, theme.FG, .Center)
	ui.label(c, ui.line_take(c, &area), how, theme.MUTED_HI, .Center)
}

// True if the box of a task was clicked, which is picked then.
note_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect) -> (toggled: bool) {
	area := r
	o := &g_open
	if !o.is_open {
		empty_draw(c, area, "There is no note open", "Pick one, or n makes one")
		return
	}
	p := &g_page
	head := ui.line_take(c, &area)
	draw.split_top(&area, theme.GAP_IN)
	head = {head.x + theme.PADDING, head.y, max(head.w - 2 * theme.PADDING, 0), head.h}
	if p.tasks > 0 {
		done: ui.Phrase
		ui.phrase_number(&done, u64(p.done))
		ui.phrase_add(&done, " of ")
		ui.phrase_number(&done, u64(p.tasks))
		ui.phrase_add(&done, " done")
		text := ui.phrase_text(&done)
		if width := ui.columns(c, len(text) + 2); head.w >= width + ui.columns(c, NAME_LEAST) {
			ui.label(c, draw.split_right(&head, width), text, theme.OK if p.done == p.tasks else theme.MUTED_HI, .Right)
		}
	}
	ui.label(c, head, ui.field_text(&o.name), theme.MUTED_HI, .Tail)
	if o.error != .None {
		empty_draw(c, area, "It cannot be read", ipc.fs_error_text(o.error))
		return
	}
	if !o.is_whole {
		line := ui.line_take(c, &area)
		draw.split_top(&area, theme.GAP_IN)
		line = {line.x + theme.PADDING, line.y, max(line.w - 2 * theme.PADDING, 0), line.h}
		ui.label(c, line, "Above 256 KiB: only its start, to read", theme.WARN)
	}
	width := (area.w - 2 * theme.PADDING - theme.GAP_OUT) / max(c.text.width, 1)
	if width <= 0 {
		return
	}
	if width != g_width {
		page_fit(width)
	}
	if p.line_count == 0 {
		empty_draw(c, area, "This note is empty", "a adds lines and tasks")
		return
	}

	rows, click := ui.list(c, area, &g_rows)
	line_follow()
	picked := &p.lines[g_line]
	if click != .None {
		g_in_note = true
		box := rows.area.x + theme.PADDING + ui.columns(c, int(picked.indent))
		is_task := picked.kind == .Task || picked.kind == .Done
		over := c.pressed_at.x - box
		toggled = is_task && g_rows.picked == int(picked.row) && over >= 0 && over < ui.columns(c, int(picked.column))
	}
	first, after := line_rows(g_line)
	ground := draw.Rect{rows.area.x, rows.area.y + (first - g_rows.top) * rows.height, rows.area.w, (after - first) * rows.height}
	below := draw.intersect(ground, {rows.area.x, rows.area.y, rows.area.w, g_rows.rows * rows.height})
	draw.rounded_rect(draw.clipped(c.surface, below), ground, theme.GAP_IN, theme.SELECTED)
	end_us := ipc.now_us() + MARKING_US
	for place, index in ui.list_row(&rows) {
		row := &p.rows[index]
		line := &p.lines[row.line]
		rest := place
		is_picked := int(row.line) == g_line
		if is_picked && index != g_rows.picked && draw.contains(place, c.pointer) { // all of the line looks alike
			draw.fill(c.surface, draw.intersect(below, {rows.area.x, place.y, rows.area.w, place.h}), theme.SELECTED)
		}
		draw.split_left(&rest, ui.columns(c, int(line.indent)))
		mark := draw.split_left(&rest, ui.columns(c, int(line.column)))
		if int(line.row) == index || line.kind == .Quote {
			mark_draw(c, mark, line)
		}
		row_draw(c, rest, row, line, is_picked, end_us)
		if line.kind == .Heading && line.column == 2 { // a line below the highest ones
			if _, end := line_rows(int(row.line)); index + 1 == end {
				draw.fill(c.surface, {place.x, place.y + place.h - 1, place.w, 1}, theme.BORDER_HI)
			}
		}
	}
	return
}

mark_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, line: ^Line) {
	mark := text_now()[line.at:line.content]
	switch line.kind {
	case .Text, .Code:
	case .Heading: ui.label(c, r, mark[:line.column - 1], theme.MUTED)
	case .Quote:   draw.fill(c.surface, {r.x + theme.GAP_IN, r.y, theme.BORDER_SIZE, r.h}, theme.BORDER_HI)
	case .Item:
		if line.column == 2 {
			size := max(c.text.height / 4, 2)
			draw.rounded_rect(c.surface, {r.x + (c.text.width - size) / 2, r.y + (r.h - size) / 2, size, size}, size / 2, theme.ACCENT)
		} else {
			ui.label(c, r, mark[:line.column - 1], theme.ACCENT)
		}
	case .Task, .Done:
		size := min(2 * c.text.width, c.text.height) * 7 / 8
		box := draw.intersect(r, {r.x, r.y + (r.h - size) / 2, size, size})
		if draw.is_empty(box) {
			return
		}
		inside := draw.inset(box, 2)
		ground := c.surface.pixels[inside.y * c.surface.pitch + inside.x]
		if line.kind == .Task {
			draw.rounded_rect(c.surface, box, theme.GAP_IN, theme.MUTED_HI)
			draw.rounded_rect(c.surface, inside, theme.GAP_IN - 2, ground)
			return
		}
		draw.rounded_rect(c.surface, box, theme.GAP_IN, theme.OK)
		low := [2]int{box.x + size * 2 / 5, box.y + size * 7 / 10}
		for i in 0 ..< 2 { // two pixels thick
			draw.line(c.surface, {box.x + size / 5, box.y + size / 2 + i - 1}, low + {0, i - 1}, theme.BG)
			draw.line(c.surface, low + {0, i - 1}, {box.x + size * 4 / 5, box.y + size / 4 + i - 1}, theme.BG)
		}
	}
}

// The text of one row, as far as it can be shown, on a ground of its own where the filter has found something.
row_draw :: proc "contextless" (c: ^ui.Context, r: draw.Rect, row: ^Row, line: ^Line, is_picked: bool, end_us: u64) {
	text := text_now()
	whole := transmute([]u8)text[line.start:min(line.end, line.start + CHUNK_BYTES)]
	from, to, look := 0, 0, 0 // the next match, and where to look for the one behind it
	is_marking := g_filters
	cells: [CELLS_MOST * 4]u8
	used, column, solid := 0, 0, 0 // `solid`: the column behind the last character that is no blank
	for at := int(row.start); at < int(row.end) && column < CELLS_MOST - TAB_COLUMNS; {
		letter, bytes := character(text[at:row.end])
		place := at - int(line.start)
		for is_marking && place >= to {
			match, found := pattern.find(&g_pattern, &g_machine, whole, look)
			is_marking = found && ipc.now_us() < end_us
			if is_marking {
				from, to, look = int(match[0]), int(match[1]), pattern.after(whole, match)
			}
		}
		next := column_after(column, letter)
		if is_marking && place >= from {
			draw.fill(draw.clipped(c.surface, r), {r.x + ui.columns(c, column), r.y, ui.columns(c, next - column), r.h}, theme.FOUND)
		}
		if letter == '\t' {
			for _ in column ..< next {
				used += copy(cells[used:], " ")
			}
		} else {
			put, count := fmt.utf8_put(letter)
			used += copy(cells[used:], put[:count])
			solid = next if letter != ' ' else solid
		}
		column = next
		at += bytes
	}
	color := theme.FG
	switch line.kind {
	case .Text, .Task, .Item:
	case .Heading: color = theme.ACCENT
	case .Done:    color = theme.MUTED_HI if is_picked else theme.MUTED
	case .Quote:   color = theme.MUTED_HI
	case .Code:    color = theme.CODE_STRING
	}
	ui.label(c, r, string(cells[:used]), color)
	if line.kind == .Done {
		draw.fill(draw.clipped(c.surface, r), {r.x, r.y + r.h / 2, ui.columns(c, solid), 1}, color)
	}
}
