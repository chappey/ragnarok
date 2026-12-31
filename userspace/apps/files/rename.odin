package files

import "lib:draw"
import "lib:ipc"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:ui/theme"

// The window for renaming many files: it shows what each would be called while the rule is typed. If something goes wrong
// on the way, it stays and says what every one of them is called now. [doc:services/23-files#23] (23.15)

@(rodata)
RULE_LABELS := [Rule_Part]string {
	.Find    = "Find      ",
	.Replace = "Replace   ",
	.Prefix  = "In front  ",
	.Suffix  = "Behind    ",
	.Number  = "Number    ",
}
@(rodata)
RULE_HINTS := [Rule_Part]string {
	.Find    = "* is all in front of the ending",
	.Replace = "what comes in its place",
	.Prefix  = "",
	.Suffix  = "in front of the ending",
	.Number  = "such as -001, and it counts up",
}

g_plan: ^Rename_Plan // 0.7 MiB and its names, from the first time that it is needed
g_rule: Rule
g_rule_part: Rule_Part // that is typed
g_rule_list: ui.List // of what would become of them
g_rule_done: bool // it has failed, and the list says what is so now
g_rule_aside: Path_Text // where one of a circle waits

rename_many_ask :: proc "contextless" () {
	if !change_allowed() {
		return
	}
	if trash_shown() {
		message_set("What is in the trash keeps its name")
		return
	}
	if g.mark_count == 0 {
		message_set("Mark some files first, with Space or Ctrl+A. For one alone there is r")
		return
	}
	if g_plan == nil {
		g_plan = (^Rename_Plan)(ipc.memory_new(size_of(Rename_Plan)))
	}
	p := g_plan
	p.count = 0
	ipc.names_clear(&p.old_names)
	for entry in g.order[:g.count] {
		if g.marks[entry] {
			e := &g.entries[entry]
			p.items[p.count] = {old = ipc.names_add(&p.old_names, e.name), is_folder = e.is_folder}
			p.count += 1
		}
	}
	g_rule, g_rule_part, g_rule_done = {}, .Find, false
	g_rule_list = {count = p.count, plain = true}
	rename_check(p, g.entries[:g.count], &g_rule)
	g_mode = .Rename_Many
}

rename_many_key :: proc "contextless" (key: keys.Key) {
	switch key {
	case keys.ESCAPE:                   g_mode = .List
	case keys.PAGE_DOWN, keys.PAGE_UP:  ui.list_key(&g_rule_list, key)
	case '\n':
		if g_rule_done {
			g_mode = .List
		} else {
			rename_many()
		}
	case:
		if g_rule_done {
			ui.list_key(&g_rule_list, key)
			return
		}
		switch key {
		case keys.TAB, keys.DOWN: g_rule_part = Rule_Part((int(g_rule_part) + 1) % len(Rule_Part))
		case keys.UP:             g_rule_part = Rule_Part((int(g_rule_part) + len(Rule_Part) - 1) % len(Rule_Part))
		case:
			if ui.field_key(&g_rule[g_rule_part], key) {
				rename_check(g_plan, g.entries[:g.count], &g_rule)
			}
		}
	}
}

@(private="file")
rename_many :: proc "contextless" () {
	p := g_plan
	if !rename_ready(p) {
		return // the window says why
	}
	rename_order(p)
	files := &app.g_folders[g.at].files
	g_mode = .List // for the picture meanwhile
	job_begin("Renaming")
	g_job.items_all = u64(p.troubles[.None])
	failed := -1
	good := free_name(files, path_now(), ".renaming", &g_rule_aside)
	if good {
		aside := path_text(&g_rule_aside)[g.path_count + (1 if g.path_count > 0 else 0):]
		failed = rename_run(p, aside, proc "contextless" (_: rawptr, from, to: string, begins: bool) -> bool {
			if begins && !job_breathe() {
				return false
			}
			job_name(from)
			path := path_join(from) or_return
			if error := ipc.fs_call(&app.g_folders[g.at].files, .Rename, path, to); error != .None {
				if !g_job.failed { // else it is about undoing: the first reason counts
					job_fail("Cannot rename ", error, from)
				}
				return false
			}
			g_job.done += 1
			return true
		}, nil)
	}
	stopped := g_job.stopped
	first := p.items[0].new
	job_end()
	if good && failed < 0 {
		picked_find(first)
		told_set(u64(p.troubles[.None]), " renamed")
		return
	}
	if stopped {
		message_set("Stopped before ", p.items[max(failed, 0)].old)
	}
	g_mode, g_rule_done = .Rename_Many, true
	g_rule_list = {count = p.count, plain = true}
}

// Returns whether the user has clicked on the button that does it, or closes it.
rename_many_draw :: proc "contextless" () -> (does, closes: bool) {
	p := g_plan
	area := popup_begin(100, 9 + p.count)
	line := ui.line_height(&g_ui)
	text: ui.Phrase
	if g_rule_done {
		done := 0
		for &item in p.items[:p.count] {
			done += int(item.now == .New)
		}
		ui.phrase_number(&text, u64(done))
		ui.phrase_add(&text, " of ")
		ui.phrase_number(&text, u64(p.troubles[.None]))
		ui.phrase_add(&text, " were renamed")
		ui.label(&g_ui, ui.line_take(&g_ui, &area), ui.phrase_text(&text), theme.WARN)
		ui.label(&g_ui, ui.line_take(&g_ui, &area), string(g_message[:g_message_count]), theme.ERR)
	} else {
		ui.phrase_add(&text, "Rename ")
		ui.phrase_number(&text, u64(p.count))
		ui.phrase_add(&text, " marked")
		ui.label(&g_ui, ui.line_take(&g_ui, &area), ui.phrase_text(&text), theme.FG_HI)
		for part in Rule_Part {
			row := ui.line_take(&g_ui, &area)
			if g_ui.pressed && draw.contains(row, g_ui.pressed_at) {
				g_rule_part = part
			}
			field := &g_rule[part]
			if part == g_rule_part {
				draw.rounded_rect(g_ui.surface, row, theme.GAP_IN, theme.SELECTED)
				ui.text_input(&g_ui, row, RULE_LABELS[part], field)
			} else {
				ui.label_next(&g_ui, &row, RULE_LABELS[part], theme.MUTED_HI)
				ui.label(&g_ui, row, ui.field_text(field), theme.FG, .Tail)
			}
			if field.count == 0 && row.w >= ui.columns(&g_ui, len(RULE_HINTS[part]) + 14) { // beside the label and the cursor
				ui.label(&g_ui, row, RULE_HINTS[part], theme.MUTED, .Right)
			}
		}
	}
	draw.split_top(&area, theme.GAP_IN)
	buttons := draw.split_bottom(&area, line + theme.GAP_IN)
	draw.split_bottom(&area, theme.GAP_IN)
	rows, _ := ui.list(&g_ui, area, &g_rule_list)
	for row, index in ui.list_row(&rows) {
		rename_row_draw(row, &p.items[index])
	}

	closes = popup_button(&buttons, "Close (Esc)" if g_rule_done else "Cancel (Esc)")
	if g_rule_done {
		return
	}
	draw.split_right(&buttons, theme.GAP_OUT)
	ready := rename_ready(p)
	does = popup_button(&buttons, "Rename (Enter)", theme.OK if ready else theme.MUTED) && ready
	text.count = 0
	color := theme.ERR
	switch {
	case p.troubles[.Bad] > 0:
		ui.phrase_number(&text, u64(p.troubles[.Bad]))
		ui.phrase_add(&text, " cannot be named so")
	case p.troubles[.Twice] > 0:
		ui.phrase_number(&text, u64(p.troubles[.Twice]))
		ui.phrase_add(&text, " would have the same name")
	case p.troubles[.Taken] > 0:
		ui.phrase_number(&text, u64(p.troubles[.Taken]))
		ui.phrase_add(&text, " names are taken")
	case:
		color = theme.MUTED_HI
		ui.phrase_number(&text, u64(p.troubles[.None]))
		ui.phrase_add(&text, " will change")
	}
	ui.label(&g_ui, buttons, ui.phrase_text(&text), color)
	return
}

@(private="file")
rename_row_draw :: proc "contextless" (row: draw.Rect, item: ^Rename) {
	right := row
	left := draw.split_left(&right, row.w * 9 / 20)
	old, new := item.old, item.new
	about, color := "", theme.OK
	switch item.trouble {
	case .None:
	case .Same:  about, color = "stays", theme.MUTED_HI
	case .Bad:   about, color = "  no name", theme.ERR
	case .Taken: about, color = "  taken", theme.ERR
	case .Twice: about, color = "  twice", theme.ERR
	}
	if g_rule_done && item.trouble == .None {
		switch item.now {
		case .New:
		case .Old: about, color = "not renamed", theme.WARN
		case .Aside:
			color = theme.ERR
			new = path_text(&g_rule_aside)[g.path_count + (1 if g.path_count > 0 else 0):]
			about = "  for now"
		}
	}
	ui.label(&g_ui, left, old, theme.FG, .Tail)
	ui.label_next(&g_ui, &right, " -> ", theme.MUTED)
	if item.trouble == .Same || (g_rule_done && item.now == .Old) {
		ui.label(&g_ui, right, about, color)
		return
	}
	if about != "" {
		ui.label(&g_ui, draw.split_right(&right, ui.columns(&g_ui, len(about))), about, color)
	}
	ui.label(&g_ui, right, new, color, .Tail)
}
