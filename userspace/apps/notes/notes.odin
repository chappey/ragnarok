/*
Notes and tasks: the .md and .txt files of one folder, each change of which is saved at once. [doc:services/42-notes#42]

  notes.odin   keys, and what they do
  folder.odin  the files
  text.odin    lines, rows and changes of a text
  markdown.odin  what a note looks like
  search.odin  all texts, their tags, and the filter
  links.odin   from note to note
  view.odin    the window
  preview.odin the pane with the preview
  paper.odin   the note as a PDF
*/
package notes

import "base:intrinsics"
import "lib:document/pdf_export"
import "lib:ipc"
import "lib:strings"
import "lib:system/launch"
import "lib:system/registry"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

SETTLE_US :: u64(200_000) // our choice: after a change from elsewhere, as many of them come together

// What the keys go to: the panes, or something that is typed or answered.
Mode :: enum {
	Panes,
	Filter,
	Make, // the name of a new note
	Add, // new lines
	Change, // the picked line
	Delete,
	Offer, // to make the note that a link leads to
	Follow, // one of several links
}

Action :: enum {
	None,
	Back,
	New,
	Filter,
	Check,
	Add,
	Change,
	Edit,
	Cut,
	Undo,
	Delete,
	Quit,
	Preview,
	Paper,
	Daily,
	Follow,
}

g_ui: ui.Context
g_mode: Mode
g_in_note: bool // the keys go to the note, and not to the list
g_field: ui.Field // what is typed, but for the filter
g_add_at: int // the line that the next new one goes in front of, or the number of lines
g_message: [512]u8 // what went wrong, until the next key
g_message_is_good: bool // or that something is done
g_message_count: int
g_edits: int // programs that we have started and that run
g_messages_seen: u64

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.g_closes = .Later
	app.open(start, "notes")
	if app.g_folder_count == 0 {
		ipc.exit("It needs a folder: open it from the launcher, or give it one")
	}
	g_messages_seen = start.messages.popped
	page_make(&g_page, "", g_width)
	sheet_make(&g_sheet, &g_page, "", g_sheet_widths)
	at, begin := 0, ""
	for word in ipc.arg_next(&at) {
		begin = word // behind the folder there can be the name of a note, as from the launcher
	}
	g_seen = ipc.fs_watch(files_of())
	list_read(begin)
	look_us: u64 // when to look what others have changed
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			is_typing := (g_mode == .Make || g_mode == .Add || g_mode == .Change) && !pdf_export.is_open()
			if is_typing && (event.kind == .Button || event.kind == .Wheel) {
				continue // what is typed is about what is picked now
			}
			stale |= ui.event(&g_ui, event)
			#partial switch event.kind {
			case .Key:  key_take(key)
			case .None: key_repeat(key)
			case .Button:
				if event.down {
					g_message_count = 0
				}
				view_draw()
			case .Paste:
				if pdf_export.is_open() { // it can come up while a filter is typed, and needs the note as it is
					break
				}
				#partial switch g_mode {
				case .Make, .Add, .Change: ui.field_paste(&g_field, ipc.clip_pasted())
				case .Filter:
					ui.field_paste(&g_filter, ipc.clip_pasted())
					filter_apply(ui.field_text(&g_open.name))
					found_pick()
				}
				stale = true
			case .Focus: look_us = ipc.now_us()
			case .Chosen:
				if pdf_export.takes_chosen() {
					paper_save()
				}
				stale = true
			}
		}
		if app.g_closes == .Wished {
			app.g_closes = .Later
			if typed_keep() {
				pdf_export.stop()
				ipc.exit()
			}
			stale = true
		}
		ended := edits_ended()
		now := ipc.now_us()
		if ended || ipc.fs_changed(files_of(), &g_seen) {
			look_us = now + SETTLE_US
		}
		if look_us != 0 && now >= look_us && !pdf_export.is_open() { // that needs the note as it is
			look_us = 0
			folder_look()
			stale = true
		}
		reads := !g_tags_known
		stale |= texts_step()
		if w := ipc.g_window; w.width != u32(app.g_target.width) || w.height != u32(app.g_target.height) {
			stale = true
		}
		if stale || (idle && !reads && !pdf_export.is_working()) { // waking for nothing may mean new settings
			view_draw()
		}
		if pdf_export.is_working() {
			if paper_step() {
				view_draw()
			}
			continue
		}
		app.wait(0 if pdf_export.is_open() else look_us if g_tags_known else ipc.now_us())
	}
}

message_set :: proc "contextless" (parts: ..string) {
	g_message_count, g_message_is_good = 0, false
	for part in parts {
		g_message_count += copy(g_message[g_message_count:], part)
	}
}

// Counts the programs of ours that have ended. lib:ui/app takes these messages when it draws, but they stay in the ring.
edits_ended :: proc "contextless" () -> (any: bool) {
	q := &ipc.g_start.messages
	pushed := intrinsics.atomic_load(&q.pushed)
	for ; g_messages_seen < pushed; g_messages_seen += 1 {
		if q.items[g_messages_seen % ipc.MESSAGES_MOST].kind == .Ended {
			g_edits = max(g_edits - 1, 0)
			any = true
		}
	}
	return
}

// Reads everything again, as others may have changed it while the keys were elsewhere.
folder_look :: proc "contextless" () {
	note_look(true)
	list_read(ui.field_text(&g_open.name))
}

// -- Keys --

key_take :: proc "contextless" (key: keys.Key) {
	if key == 0 {
		return
	}
	g_message_count = 0
	if pdf_export.is_open() {
		pdf_export.key(key)
		paper_say()
		return
	}
	switch g_mode {
	case .Panes:                pane_key(key)
	case .Filter:               filter_key(key)
	case .Make, .Add, .Change:  line_key(key)
	case .Delete:               delete_answer(ui.dialog_key(key))
	case .Offer:                offer_answer(ui.dialog_key(key))
	case .Follow:               choice_key(key)
	}
}

// Of a key that is held only moving and typing repeat.
key_repeat :: proc "contextless" (key: keys.Key) {
	if pdf_export.is_open() {
		return
	}
	switch g_mode {
	case .Panes:               move_key(key)
	case .Filter:
		if key != '\n' && key != keys.ESCAPE {
			filter_key(key)
		}
	case .Make, .Add, .Change: ui.field_key(&g_field, key)
	case .Delete, .Offer, .Follow:
	}
}

move_key :: proc "contextless" (key: keys.Key) -> bool {
	if !g_in_note {
		ui.list_key(&g_list, key) or_return
		picked_open()
		return true
	}
	switch key {
	case 'j', keys.DOWN: line_pick(g_line + 1)
	case 'k', keys.UP:   line_pick(g_line - 1)
	case:
		ui.list_key(&g_rows, key) or_return
		line_follow()
		return true
	}
	if g_page.line_count > 0 { // all of the line in sight, if there is room
		first, after := line_rows(g_line)
		g_rows.top = min(max(g_rows.top, after - g_rows.rows), first)
	}
	return true
}

// The line is the one that the picked row belongs to.
line_follow :: proc "contextless" () {
	if g_page.row_count > 0 {
		g_line = int(g_page.rows[clamp(g_rows.picked, 0, g_page.row_count - 1)].line)
	}
}

pane_key :: proc "contextless" (key: keys.Key) {
	switch key { // in front of move_key, which has other uses for them
	case keys.CONTROL | 'p':
		action_do(.Paper)
		return
	case keys.CONTROL | 'd':
		action_do(.Daily)
		return
	}
	if move_key(key) {
		return
	}
	switch key {
	case keys.TAB:                       g_in_note = !g_in_note
	case 'l', keys.RIGHT:                g_in_note = true
	case 'h', keys.LEFT, keys.BACKSPACE: g_in_note = false
	case keys.ESCAPE:
		switch {
		case g_in_note: g_in_note = false
		case g_filter.count > 0:
			g_filter.count = 0
			filter_apply(ui.field_text(&g_open.name))
		case: action_do(.Quit)
		}
	case '\n':
		if g_in_note {
			action_do(.Change)
		}
		g_in_note = true
	case ' ':
		if g_in_note {
			action_do(.Check)
		}
	case 'x':
		if g_in_note {
			action_do(.Cut)
		}
	case 'o':
		if g_in_note {
			add_begin(g_line + 1)
		}
	case 'a': action_do(.Add)
	case 'n': action_do(.New)
	case '/': action_do(.Filter)
	case 'e': action_do(.Edit)
	case 'u': action_do(.Undo)
	case 'd': action_do(.Delete)
	case 'f': action_do(.Follow)
	case 'b': trail_back()
	case 'p': action_do(.Preview)
	case '#':
		g_filter.count = 0
		action_do(.Filter)
		ui.field_key(&g_filter, '#')
		filter_apply(ui.field_text(&g_open.name))
	case 'R': folder_look()
	case 'q': action_do(.Quit)
	}
}

action_do :: proc "contextless" (action: Action) {
	switch action {
	case .None:
	case .Back: g_in_note = false
	case .New:
		if folder_can_change() {
			g_mode, g_field.count = .Make, 0
		}
	case .Filter:
		g_mode, g_in_note = .Filter, false
		texts_read(ipc.now_us() + TEXTS_READ_US)
	case .Check:  task_toggle()
	case .Add:    add_begin(g_page.line_count)
	case .Change: change_begin()
	case .Edit:   edit_start()
	case .Cut:    line_cut()
	case .Undo:   note_undo()
	case .Delete:
		if folder_can_change() && g_open.is_open {
			g_mode = .Delete
		}
	case .Quit:    ipc.exit()
	case .Preview: preview_switch()
	case .Paper:   paper_ask()
	case .Daily:   daily_open()
	case .Follow:  links_offer()
	}
}

filter_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case '\n':                                                     g_mode = .Panes
	case keys.UP, keys.DOWN, keys.PAGE_UP, keys.PAGE_DOWN:         move_key(key)
	case keys.CONTROL | 'n', keys.CONTROL | 'p':                   move_key(key)
	case keys.TAB:
		for &tag in g_tags[g_tags_now].items[:g_tags[g_tags_now].count] {
			if typed := tag_typed(); typed != "" && strings.starts_fold(tag_text(&tag), typed[1:]) {
				tag_complete(tag_text(&tag))
				found_pick()
				break
			}
		}
	case:
		if key == keys.ESCAPE {
			g_mode, g_filter.count = .Panes, 0
		} else if !ui.field_key(&g_filter, key) {
			return
		}
		filter_apply(ui.field_text(&g_open.name))
		found_pick()
	}
}

line_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case keys.ESCAPE: g_mode = .Panes
	case keys.TAB:
		if g_mode != .Make {
			line := ui.Field{after = g_field.after} // what changes is at the start
			ok: bool
			if line.count, ok = task_switch(line.bytes[:], ui.field_text(&g_field)); ok {
				g_field = line
			}
		}
	case '\n':
		#partial switch g_mode {
		case .Make:
			if g_field.count == 0 {
				g_mode = .Panes
			} else if note_make(ui.field_text(&g_field)) {
				g_mode, g_in_note = .Panes, true
			}
		case .Add:    add_end()
		case .Change: change_end()
		}
	case: ui.field_key(&g_field, key)
	}
}

delete_answer :: proc "contextless" (answer: ui.Answer) {
	if answer != .None {
		g_mode = .Panes
	}
	if answer == .Yes {
		note_remove()
	}
}

// -- Changes --

// False, and why, if there is no line that could be changed.
line_can_change :: proc "contextless" () -> bool {
	if !note_can_change() {
		return false
	}
	if g_page.line_count == 0 {
		message_set("The note is empty")
		return false
	}
	return true
}

task_toggle :: proc "contextless" () {
	if !line_can_change() {
		return
	}
	line := g_page.lines[g_line]
	if line.kind != .Task && line.kind != .Done {
		message_set("No task: one begins with ", TASK_BEGIN)
		return
	}
	mark := "x" if line.kind == .Task else " "
	change_save(text_splice(g_buffers[g_next].bytes[:], text_now(), int(line.box), int(line.box) + 1, mark))
}

line_cut :: proc "contextless" () {
	if !line_can_change() {
		return
	}
	text := text_now()
	from := int(g_page.lines[g_line].start)
	to := int(g_page.lines[g_line + 1].start) if g_line + 1 < g_page.line_count else len(text)
	change_save(text_splice(g_buffers[g_next].bytes[:], text, from, to))
}

// Has new lines typed that go in front of the line `at`. They go on with the list that is there.
add_begin :: proc "contextless" (at: int) {
	if !note_can_change() {
		return
	}
	g_mode, g_in_note, g_field = .Add, true, {}
	g_add_at = min(at, g_page.line_count)
	if g_add_at > 0 && g_page.lines[g_add_at - 1].kind != .Code {
		g_field.count = list_continue(g_field.bytes[:], line_text(g_add_at - 1))
	}
}

// Saves the line that is being typed, as the window is about to close. False, and why, if that cannot be: then the window
// stays, and Escape drops the line.
typed_keep :: proc "contextless" () -> bool {
	#partial switch g_mode {
	case .Add:    return add_end()
	case .Change: return change_end()
	}
	return true
}

// Saves a line, and goes on with the next one. A line with nothing in it is the end.
add_end :: proc "contextless" () -> bool {
	typed := ui.field_text(&g_field)
	none: Fence
	m := line_parse(typed, &none)
	if blanks_skip(typed, m.content) == len(typed) && m.kind != .Code && m.kind != .Heading && m.kind != .Quote {
		g_mode = .Panes
		return true
	}
	at := len(text_now())
	if g_add_at < g_page.line_count {
		at = int(g_page.lines[g_add_at].start)
	}
	change_save(line_insert(g_buffers[g_next].bytes[:], text_now(), at, typed)) or_return
	line_pick(g_add_at)
	add_begin(g_line + 1)
	return true
}

change_begin :: proc "contextless" () {
	if !line_can_change() {
		return
	}
	text := line_text(g_line)
	if len(text) > len(g_field.bytes) {
		message_set("Too long to change here: e opens edit")
		return
	}
	g_mode = .Change
	ui.field_set(&g_field, text)
}

change_end :: proc "contextless" () -> bool {
	line := g_page.lines[g_line]
	typed := ui.field_text(&g_field)
	into := g_buffers[g_next].bytes[:]
	if typed != line_text(g_line) {
		change_save(text_splice(into, text_now(), int(line.start), int(line.end), typed)) or_return
	}
	g_mode = .Panes
	return true
}

// Opens the note in edit, which gets this one file and nothing else.
edit_start :: proc "contextless" () {
	if !g_open.is_open {
		message_set("There is no note to open")
		return
	}
	ipc.run_begin(registry.app_find("edit").grants)
	ipc.run_add("edit")
	if !ipc.run_give(files_of(), ui.field_text(&g_open.name)) {
		message_set("The name is too long")
		return
	}
	ipc.run_end()
	if wrong := launch.refusal("edit", ipc.request(.Run)); wrong != "" {
		message_set(wrong)
		return
	}
	g_edits += 1
}
