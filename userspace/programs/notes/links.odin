package notes

import "lib:app"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:time"
import "lib:ui"

// From note to note: where links lead, the way back, and the note of the day.

TRAIL_MOST  :: 32 // our choice: notes to go back to
CHOICE_MOST :: 9 // our choice: links of a line, each with a digit

g_trail: [TRAIL_MOST]Name // a ring
g_trail_count: int // all that were ever put there, but for those that were taken back
g_trail_least: int // below it they were overwritten
g_offer: Name // a note that a link leads to and that is not there
g_choice: [CHOICE_MOST]int // links of the picked line
g_choice_count: int

// The note of that name, with or without its ending, or -1.
note_find :: proc "contextless" (name: string) -> int {
	for &note, i in g_notes[:g_count] {
		if fmt.equal_fold(ui.field_text(&note.name), name) {
			return i
		}
	}
	for &note, i in g_notes[:g_count] {
		whole := ui.field_text(&note.name)
		if stem := whole[:len(whole) - (3 if fmt.ends_fold(whole, ".md") else 4)]; fmt.equal_fold(stem, name) {
			return i
		}
	}
	return -1
}

// Opens a note of the list, even if the filter hides it, and remembers the one that was open.
note_show :: proc "contextless" (index: int, remember := true) {
	name := g_notes[index].name
	if remember {
		trail_add()
	}
	is_shown := false
	for shown in g_shown[:g_list.count] {
		is_shown ||= int(shown) == index
	}
	if !is_shown {
		g_filter.count = 0
	}
	filter_apply(ui.field_text(&name))
	g_in_note = true
}

trail_add :: proc "contextless" () {
	if g_open.is_open {
		g_trail[g_trail_count % TRAIL_MOST] = g_open.name
		g_trail_count += 1
		g_trail_least = max(g_trail_least, g_trail_count - TRAIL_MOST)
	}
}

trail_back :: proc "contextless" () {
	for g_trail_count > g_trail_least {
		g_trail_count -= 1
		name := &g_trail[g_trail_count % TRAIL_MOST]
		if index := note_find(ui.field_text(name)); index >= 0 {
			note_show(index, remember = false)
			return
		}
	}
	message_set("No link has led here")
}

// The note of today, by the user's clock. It is made if it is not there yet.
daily_open :: proc "contextless" () {
	now := ipc.now_unix()
	d := time.date_with_offset(now, int(ipc.window_preferences().utc_offset_min))
	name: ui.Phrase
	for part, i in d[:3] {
		ui.phrase_add(&name, "-" if i > 0 else "")
		ui.phrase_number(&name, u64(part), 2)
	}
	if index := note_find(ui.phrase_text(&name)); index >= 0 {
		note_show(index)
	} else if folder_can_change() {
		note_make(ui.phrase_text(&name))
	}
}

// Finds the links of the picked line, and follows the only one or lets the user choose.
links_offer :: proc "contextless" () {
	if !g_open.is_open || g_page.line_count == 0 {
		return
	}
	sheet_fit()
	line := &g_page.lines[g_line]
	g_choice_count = 0
	for link, i in g_sheet.links[:g_sheet.link_count] {
		if link.from >= line.start && link.to <= line.end && g_choice_count < CHOICE_MOST {
			g_choice[g_choice_count] = i
			g_choice_count += 1
		}
	}
	switch g_choice_count {
	case 0: message_set("There is no link in this line")
	case 1: link_follow(g_choice[0])
	case:   g_mode = .Follow
	}
}

choice_key :: proc "contextless" (key: keys.Key) {
	g_mode = .Panes
	if place := int(key) - '1'; place >= 0 && place < g_choice_count {
		link_follow(g_choice[place])
	}
}

link_follow :: proc "contextless" (index: int) {
	if g_sheet_stale || index >= g_sheet.link_count {
		return
	}
	link := g_sheet.links[index]
	target := text_now()[link.target:link.target_end]
	name: Name
	if link.kind == .Address {
		if fmt.find_fold(target, ":") >= 0 {
			if !app.address_open(target) { // or else the user is asked
				message_set("It leads out of here: ", target[:min(len(target), len(g_message) - 32)])
			}
			return
		}
		name.count = percent_read(name.bytes[:], target)
	} else {
		name = name_of(target)
	}
	note, heading := target_split(ui.field_text(&name))
	if note == "" { // in this one
		heading_pick(heading)
		return
	}
	found := note_find(note)
	if found < 0 { // it may be new
		list_read(ui.field_text(&g_open.name))
		found = note_find(note)
	}
	if found >= 0 {
		note_show(found)
		if heading != "" {
			heading_pick(heading)
		}
		return
	}
	for i in 0 ..< len(note) {
		if note[i] < ' ' || ipc.has("\\:*?\"<>|", note[i]) {
			message_set("There is no such note, and none can have that name")
			return
		}
	}
	if folder_can_change() {
		g_mode, g_offer = .Offer, name_of(note)
	}
}

offer_answer :: proc "contextless" (answer: ui.Answer) {
	if answer != .None {
		g_mode = .Panes
	}
	if answer == .Yes {
		trail_add()
		if note_make(ui.field_text(&g_offer)) {
			g_in_note = true
		} else if g_open.is_open {
			g_trail_count = max(g_trail_count - 1, g_trail_least)
		}
	}
}

heading_pick :: proc "contextless" (heading: string) {
	text := text_now()
	for line, i in g_page.lines[:g_page.line_count] {
		if line.kind == .Heading && fmt.equal_fold(blanks_trim(text[line.content:line.end]), heading) {
			line_pick(i)
			return
		}
	}
	message_set("There is no such heading")
}

// Takes the %20 out of an address. Returns how many bytes there are.
percent_read :: proc "contextless" (into: []u8, text: string) -> (count: int) {
	for at := 0; at < len(text) && count < len(into); {
		c := text[at]
		at += 1
		if c == '%' && at + 1 < len(text) {
			if high, low := fmt.hex_digit(text[at]), fmt.hex_digit(text[at + 1]); high < 16 && low < 16 {
				c = high << 4 | low
				at += 2
			}
		}
		into[count] = c
		count += 1
	}
	return
}
