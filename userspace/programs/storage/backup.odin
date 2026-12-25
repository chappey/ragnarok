package storage

import "lib:app"
import "lib:dsa"
import "lib:fmt"
import "lib:ipc"
import "lib:keys"
import "lib:opener"
import "lib:ui"

/*
Backups. All the work is done by the tool `backup`, as in a terminal: it is started for each step, with only the folders
which that needs, and says with --tabs what comes of it. Nothing of a backup is read here. Services 86.13
*/

// Our choices
RUNS_MOST       :: 1024 // that are shown, the last ones
ITEMS_MOST      :: 4096 // of one folder
ITEM_BYTES      :: 512 << 10 // of their names
LINE_BYTES      :: 2 * ipc.PATH_BYTES_MOST
REPORT_BYTES    :: 32 << 10
REPORT_MOST     :: 256
BACKUP_FOLDER   :: "backup" // that the tool makes, in the folder that it is given

// A folder of one that this program was given.
Spot :: struct {
	given: int, // in app.g_folders, or NONE
	count: int,
	path:  [ipc.PATH_BYTES_MOST]u8,
}

Page :: enum {
	Runs,
	Contents, // of a run
	Where, // a folder is chosen
	Report, // what went wrong, or what a run lacks
}

Purpose :: enum {
	Source,
	Target,
	Restore,
}

Task :: enum {
	None,
	List,
	Contents,
	Missed,
	Save,
	Restore,
}

Backup_Run :: struct {
	state:  enum u8 {Whole, Cut, Damaged},
	number: u64,
	date:   u64,
	files, bytes, missed: u64,
	is_cut: bool, // it could not go through all of the folder
	is_old: bool, // nobody knows what it could not save
}

Listing_Item :: struct {
	kind: enum u8 {Folder, File, Missing},
	size: u64,
	date: u64,
	why:  string,
	name: string,
}

Items :: struct {
	list:   ui.List,
	items:  [ITEMS_MOST]Listing_Item,
	left_out: int, // that there was no room for
	names:  [ITEM_BYTES]u8,
	used:   int,
}

Backup :: struct {
	page:       Page,
	back:       Page, // from Where and Report
	source, target: Spot,
	made_of:    Spot_Text, // what the last run was made of, or empty
	runs:       [RUNS_MOST]Backup_Run, // in their order
	run_count:  int,
	runs_unread: bool, // what there is could not be read
	contents_unread: bool,
	runs_list:  ui.List, // the last one first

	run:        u64, // that Contents is about
	inside:     Spot_Text, // the folder in it
	contents:   Items,
	picked:     Spot_Text, // what is to be restored, "" for all

	purpose:    Purpose,
	place:      Spot,
	places:     Items,
	names_new:  bool, // a new folder gets its name
	name:       ui.Field,

	report:     [REPORT_BYTES]u8,
	report_used: int,
	report_ends: [REPORT_MOST]int,
	report_list: ui.List,
	report_title: ui.Phrase,

	asks:       enum u8 {No, Over, Other}, // whether to replace files that are different, or to go on with another folder
	task:       Task,
	keys:       [16]keys.Key, // typed during a short task, for after it
	key_count:  int,
	stopped:    bool,
	finds_source: bool, // the list of runs also says which folder to save
	different, problems: int,
	first_different: Spot_Text,
	done, all:  u64, // bytes
	doing:      ui.Phrase,
	said:       Spot_Text, // the last note
	message:    Spot_Text, // what came of the last task
	is_good:    bool,
	line:       [LINE_BYTES]u8, // of the tool, as far as it has come
	line_count: int,
	line_is_long: bool,
}

Spot_Text :: struct {
	count: int,
	bytes: [ipc.PATH_BYTES_MOST + 32]u8,
}

g_backup: ^Backup // nil: it is not on show

// -- Texts and places --

text_set :: proc "contextless" (t: ^Spot_Text, parts: ..string) {
	t.count = 0
	for part in parts {
		t.count += copy(t.bytes[t.count:], part)
	}
}

text_of :: proc "contextless" (t: ^Spot_Text) -> string {
	return string(t.bytes[:t.count])
}

spot_path :: proc "contextless" (s: ^Spot) -> string {
	return string(s.path[:s.count])
}

// As the tool names it, such as 1:/notes.
spot_text :: proc "contextless" (s: ^Spot, into: ^Spot_Text) -> string {
	if s.given == NONE {
		return ""
	}
	f := &app.g_folders[s.given]
	root, path := string(f.root[:f.root_count]), spot_path(s)
	number: [20]u8
	text_set(into, fmt.format_u64(&number, u64(f.files.volume)), ":/", root, "/" if root != "" && path != "" else "", path)
	return text_of(into)
}

// The other way. False if that is in none of our folders.
spot_find :: proc "contextless" (s: ^Spot, text: string) -> bool {
	for i in 0 ..< app.g_folder_count {
		root: Spot
		root.given = i
		whole: Spot_Text
		start := spot_text(&root, &whole)
		if len(text) < len(start) || text[:len(start)] != start {
			continue
		}
		path := text[len(start):]
		if path != "" && start[len(start) - 1] != '/' {
			if path[0] != '/' {
				continue
			}
			path = path[1:]
		}
		if ipc.fs_call(&app.g_folders[i].files, .Open, path) != .None || !app.g_folders[i].files.channel.is_directory {
			return false
		}
		s.given, s.count = i, copy(s.path[:], path)
		return true
	}
	return false
}

// Goes into a folder of it. False if the path gets too long.
spot_enter :: proc "contextless" (s: ^Spot, name: string) -> bool {
	slash := "/" if s.count > 0 else ""
	if s.count + len(slash) + len(name) > len(s.path) {
		return false
	}
	s.count += copy(s.path[s.count:], slash)
	s.count += copy(s.path[s.count:], name)
	return true
}

path_leave :: proc "contextless" (path: string) -> int {
	for i := len(path) - 1; i > 0; i -= 1 {
		if path[i] == '/' {
			return i
		}
	}
	return 0
}

items_clear :: proc "contextless" (l: ^Items) {
	l.list, l.left_out, l.used = {}, 0, 0
}

// Copies its texts.
items_add :: proc "contextless" (l: ^Items, item: Listing_Item) {
	if l.list.count == ITEMS_MOST || l.used + len(item.name) + len(item.why) > ITEM_BYTES {
		l.left_out += 1
		return
	}
	keep :: proc "contextless" (l: ^Items, text: string) -> string {
		at := l.used
		l.used += copy(l.names[at:], text)
		return string(l.names[at:l.used])
	}
	at := &l.items[l.list.count]
	at^ = item
	at.name, at.why = keep(l, item.name), keep(l, item.why)
	l.list.count += 1
}

items_sort :: proc "contextless" (l: ^Items) {
	dsa.sort(l.items[:l.list.count], proc "contextless" (a, b: ^Listing_Item) -> bool {
		if (a.kind == .Folder) != (b.kind == .Folder) {
			return a.kind == .Folder
		}
		return fmt.before_fold(a.name, b.name)
	})
}

// -- Coming and going --

backup_open :: proc "contextless" () {
	if app.g_folder_count == 0 {
		return
	}
	look_stop()
	g_backup = (^Backup)(ipc.memory_new(size_of(Backup)))
	b := g_backup
	b.source.given, b.target.given = NONE, NONE
	ipc.window_title("backup")
	// A backup that is at the top of a volume is found. If there is none, another volume than the one with the user's files
	// is the place for it.
	for &f, i in app.g_folders[:app.g_folder_count] {
		if !f.files.writable {
			continue
		}
		b.source.given = i if b.source.given == NONE else b.source.given
		if b.target.given == NONE && has_backup(i) {
			b.target.given = i
		}
	}
	if b.target.given == NONE {
		for &f, i in app.g_folders[:app.g_folder_count] {
			if f.files.writable && (b.target.given == NONE || is_one_volume()) {
				b.target.given = i
			}
		}
	}
	if b.target.given == NONE {
		backup_say(false, "No disk here can be written, so there is no place for a backup")
		return
	}
	runs_read(finds_source = true)
}

backup_leave :: proc "contextless" () {
	ipc.memory_free(([^]u8)(g_backup), size_of(Backup))
	g_backup = nil
	ipc.window_title("storage")
	scan_begin() // what was restored takes space as well
}

@(private = "file")
has_backup :: proc "contextless" (given: int) -> bool {
	f := &app.g_folders[given].files
	return ipc.fs_call(f, .Open, BACKUP_FOLDER + "/lists") == .None && bool(f.channel.is_directory)
}

is_one_volume :: proc "contextless" () -> bool {
	b := g_backup
	return b.source.given != NONE && b.target.given != NONE && app.g_folders[b.source.given].files.volume == app.g_folders[b.target.given].files.volume
}

// The backup in this place is one of another folder.
is_of_another :: proc "contextless" () -> bool {
	b, text := g_backup, Spot_Text{}
	return b.made_of.count > 0 && text_of(&b.made_of) != spot_text(&b.source, &text)
}

backup_say :: proc "contextless" (good: bool, parts: ..string) {
	g_backup.is_good = good
	text_set(&g_backup.message, ..parts)
}

// -- Starting the tool --

@(private = "file")
tool_begin :: proc "contextless" (verb: string) {
	ipc.run_begin({.Pipes})
	ipc.run_add("backup")
	ipc.run_add("backup")
	ipc.run_add(verb)
	ipc.run_add("--tabs")
}

@(private = "file")
tool_give :: proc "contextless" (s: ^Spot, read_only: bool) -> bool {
	return ipc.run_give(&app.g_folders[s.given].files, spot_path(s), folder = true, read_only = read_only)
}

@(private = "file")
tool_start :: proc "contextless" (task: Task, fits: bool) {
	b := g_backup
	if !fits {
		backup_say(false, "The paths are too long")
		return
	}
	ipc.run_end()
	if wrong := opener.refusal("backup", ipc.request(.Run)); wrong != "" {
		// A folder of a disk that was pulled out cannot be passed on, and that is not what it says
		for s in ([3]^Spot{&b.target, &b.source, &b.place}) {
			if s.given == NONE {
				continue
			}
			if error := ipc.fs_call(&app.g_folders[s.given].files, .Open, spot_path(s)); error != .None {
				text: Spot_Text
				backup_say(false, spot_text(s, &text), " cannot be read: ", ipc.fs_error_text(error))
				return
			}
		}
		backup_say(false, wrong)
		return
	}
	app.g_awaited, app.g_trouble_count = ipc.g_start.request.id, 0
	b.task, b.stopped, b.different, b.problems = task, false, 0, 0
	b.done, b.all, b.doing.count, b.said.count, b.line_count, b.line_is_long = 0, 0, 0, 0, 0, false
}

runs_read :: proc "contextless" (finds_source := false) {
	b := g_backup
	b.run_count, b.runs_list, b.made_of.count, b.runs_unread = 0, {}, 0, false
	// The tool would fail without one
	f, path := &app.g_folders[b.target.given].files, b.target
	if !spot_enter(&path, BACKUP_FOLDER) {
		return
	}
	if error := ipc.fs_call(f, .Open, spot_path(&path)); error != .None {
		if error != .Not_Found {
			b.runs_unread = true
			backup_say(false, "The backup cannot be read: ", ipc.fs_error_text(error))
		}
		return
	}
	tool_begin("list")
	tool_start(.List, tool_give(&b.target, true))
	b.runs_unread = b.task != .List
	b.finds_source = finds_source && b.task == .List
}

contents_read :: proc "contextless" () {
	b := g_backup
	items_clear(&b.contents)
	b.contents_unread = false
	digits: [20]u8
	tool_begin("list")
	fits := ipc.run_add("--at") && ipc.run_add(fmt.format_u64(&digits, b.run))
	fits &&= ipc.run_add("--in") && ipc.run_add("/", text_of(&b.inside)) // a path could begin like an option
	tool_start(.Contents, fits && tool_give(&b.target, true))
	b.contents_unread = b.task != .Contents
}

missed_read :: proc "contextless" (run: u64) {
	b := g_backup
	digits: [20]u8
	number := fmt.format_u64(&digits, run)
	report_begin("Not saved in run ", number)
	tool_begin("list")
	fits := ipc.run_add("--missed") && ipc.run_add("--at") && ipc.run_add(number)
	tool_start(.Missed, fits && tool_give(&b.target, true))
}

save_begin :: proc "contextless" (from_other := false) {
	b := g_backup
	if b.source.given == NONE || b.target.given == NONE {
		return
	}
	if is_of_another() && !from_other { // the same folder too, if its disk has got another number
		b.asks = .Other
		return
	}
	report_begin("What went wrong", "")
	tool_begin("save")
	if from_other {
		ipc.run_add("--from-other")
	}
	fits := tool_give(&b.source, true)
	fits &&= tool_give(&b.target, false) && tool_give(&b.target, false) // see .Output_Twice
	tool_start(.Save, fits)
}

restore_begin :: proc "contextless" (over: bool) {
	b := g_backup
	digits: [20]u8
	report_begin("What went wrong", "")
	tool_begin("restore")
	fits := ipc.run_add("--at") && ipc.run_add(fmt.format_u64(&digits, b.run))
	if over {
		fits &&= ipc.run_add("--over")
	}
	fits &&= tool_give(&b.target, true) && tool_give(&b.place, false)
	if b.picked.count > 0 {
		fits &&= ipc.run_add("/", text_of(&b.picked))
	}
	b.page = .Contents
	tool_start(.Restore, fits)
}

// What it has done by then stays, as after a power cut.
task_stop :: proc "contextless" () {
	ipc.g_start.request.id = app.g_awaited
	if app.g_awaited != 0 && ipc.request(.Stop) == .None {
		g_backup.stopped = true
	}
}

// -- What it says --

// Takes what has come. True if there is something new to show.
backup_follow :: proc "contextless" () -> (new: bool) {
	b := g_backup
	if b == nil || b.task == .None {
		return false
	}
	is_over := app.g_awaited == 0 // all that it said is there by then
	for app.g_drain.pipe != nil {
		data, ok := ipc.pipe_look(&app.g_drain)
		if !ok || len(data) == 0 {
			break
		}
		for c in data {
			if c != '\n' {
				b.line_is_long |= b.line_count == LINE_BYTES
				if !b.line_is_long {
					b.line[b.line_count] = c
					b.line_count += 1
				}
				continue
			}
			if !b.line_is_long {
				line_take(string(b.line[:b.line_count]))
			}
			b.line_count, b.line_is_long = 0, false
		}
		ipc.pipe_take(&app.g_drain, len(data))
		new = true
	}
	if is_over {
		ipc.pipe_close(&app.g_feed)
		ipc.pipe_close(&app.g_drain)
		task_end()
		new = true
		typed, count := b.keys, b.key_count
		b.key_count = 0
		for key in typed[:count] {
			if g_backup == nil || g_backup.asks != .No { // nothing typed ahead answers a question
				break
			}
			backup_key(key, repeats = false)
		}
	}
	return
}

@(private = "file")
field_next :: proc "contextless" (rest: ^string) -> (field: string) {
	for i in 0 ..< len(rest^) {
		if rest[i] == '\t' {
			field = rest[:i]
			rest^ = rest[i + 1:]
			return
		}
	}
	field = rest^
	rest^ = ""
	return
}

@(private = "file")
number_next :: proc "contextless" (rest: ^string) -> u64 {
	number, _ := fmt.parse_u64(field_next(rest))
	return number
}

@(private = "file")
line_take :: proc "contextless" (line: string) {
	b, rest := g_backup, line
	switch field_next(&rest) {
	case "note":
		text_set(&b.said, rest)
		if b.task == .Missed {
			report_add(rest)
		}
	case "problem":
		b.problems += 1
		report_add(rest)
	case "different":
		b.different += 1
		if b.different == 1 {
			text_set(&b.first_different, rest)
		}
		report_add(rest, ": another file is there now, and stays")
	case "progress":
		b.done, b.all = number_next(&rest), number_next(&rest)
		b.doing.count = 0
		ui.phrase_add(&b.doing, rest)
	case "run":
		run := Backup_Run{number = number_next(&rest), date = number_next(&rest), files = number_next(&rest), bytes = number_next(&rest)}
		missed := field_next(&rest)
		run.is_old = missed == "?"
		if missed != "" && missed[len(missed) - 1] == '+' {
			run.is_cut, missed = true, missed[:len(missed) - 1]
		}
		run.missed, _ = fmt.parse_u64(missed)
		run_add(run)
		text_set(&b.made_of, rest)
	case "cut":
		run_add({state = .Cut, number = number_next(&rest)})
	case "damaged":
		run_add({state = .Damaged, number = number_next(&rest)})
	case "folder":
		items_add(&b.contents, {kind = .Folder, name = rest})
	case "file":
		size, date := number_next(&rest), number_next(&rest)
		items_add(&b.contents, {kind = .File, size = size, date = date, name = rest})
	case "missing":
		why := "it could not be read"
		switch field_next(&rest) {
		case "changing": why = "it changed all the time"
		case "name":     why = "no copy can have that name"
		}
		if b.task == .Missed {
			report_add(rest, ": ", why)
		} else {
			items_add(&b.contents, {kind = .Missing, name = rest, why = why})
		}
	}
}

@(private = "file")
run_add :: proc "contextless" (run: Backup_Run) {
	b := g_backup
	if b.run_count == RUNS_MOST {
		copy(b.runs[:], b.runs[1:])
		b.run_count -= 1
	}
	b.runs[b.run_count] = run
	b.run_count += 1
	b.runs_list.count = b.run_count
}

@(private = "file")
task_end :: proc "contextless" () {
	b := g_backup
	task, stopped, finds_source := b.task, b.stopped, b.finds_source
	b.task, b.stopped, b.finds_source = .None, false, false
	trouble := string(app.g_trouble[:app.g_trouble_count])
	switch task {
	case .None:
	case .List:
		b.runs_unread = trouble != "" || stopped
		if trouble != "" {
			backup_say(false, trouble)
		} else if finds_source && b.made_of.count > 0 { // the first list also says what the backup is made of
			spot_find(&b.source, text_of(&b.made_of))
		}
	case .Contents:
		items_sort(&b.contents)
		b.contents_unread = trouble != "" || stopped
		if trouble != "" {
			backup_say(false, trouble)
		}
	case .Missed:
		switch {
		case trouble != "": backup_say(false, trouble)
		case !stopped:      report_show()
		}
	case .Save:
		switch {
		case stopped:       backup_say(true, "Stopped. The next run goes on with it")
		case trouble != "": backup_say(false, trouble)
		case b.problems > 0:
			backup_say(false, "Not all could be saved")
			report_show()
		case:               backup_say(true, text_of(&b.said))
		}
		runs_read()
	case .Restore:
		switch {
		case stopped:         backup_say(true, "Stopped. What came back is whole")
		case trouble != "":   backup_say(false, trouble)
		case b.different > 0: b.asks = .Over
		case b.problems > 0:
			backup_say(false, text_of(&b.said))
			report_show()
		case:                 backup_say(true, text_of(&b.said))
		}
	}
}

// -- The report --

@(private = "file")
report_begin :: proc "contextless" (title, more: string) {
	b := g_backup
	b.report_used, b.report_list, b.report_title.count = 0, {plain = true}, 0
	ui.phrase_add(&b.report_title, title, more)
}

@(private = "file")
report_add :: proc "contextless" (parts: ..string) {
	b := g_backup
	size := 0
	for part in parts {
		size += len(part)
	}
	if b.report_list.count == REPORT_MOST || b.report_used + size > REPORT_BYTES {
		return
	}
	for part in parts {
		b.report_used += copy(b.report[b.report_used:], part)
	}
	b.report_ends[b.report_list.count] = b.report_used
	b.report_list.count += 1
}

report_line :: proc "contextless" (index: int) -> string {
	b := g_backup
	return string(b.report[b.report_ends[index - 1] if index > 0 else 0:b.report_ends[index]])
}

report_show :: proc "contextless" () {
	g_backup.back, g_backup.page = g_backup.page, .Report
}

// -- What the user does --

run_picked :: proc "contextless" () -> ^Backup_Run {
	b := g_backup
	return &b.runs[b.run_count - 1 - b.runs_list.picked] if b.run_count > 0 else nil
}

// Whether it is known that a run does not have all of the folder.
run_lacks :: proc "contextless" (run: ^Backup_Run) -> bool {
	return run.missed > 0 || run.is_cut
}

run_open :: proc "contextless" () {
	b := g_backup
	run := run_picked()
	if run == nil {
		return
	}
	if run.state != .Whole {
		backup_say(false, "That run was cut off, so it has no list to look into. The next one went on with it" if run.state == .Cut else "The list of that run is damaged. An older or newer one may be whole")
		return
	}
	b.run, b.inside.count, b.page = run.number, 0, .Contents
	contents_read()
}

contents_enter :: proc "contextless" () {
	b := g_backup
	if b.contents.list.count == 0 || b.contents.items[b.contents.list.picked].kind != .Folder {
		return
	}
	name := b.contents.items[b.contents.list.picked].name
	at := b.inside.count
	text_set(&b.picked, name)
	b.inside.count += copy(b.inside.bytes[at:], "/" if at > 0 else "")
	b.inside.count += copy(b.inside.bytes[b.inside.count:], text_of(&b.picked))
	contents_read()
}

contents_leave :: proc "contextless" () {
	b := g_backup
	if b.inside.count == 0 {
		b.page = .Runs
		return
	}
	b.inside.count = path_leave(text_of(&b.inside))
	contents_read()
}

// Asks where to, for the picked row or for the whole folder on show.
restore_ask :: proc "contextless" (whole: bool) {
	b := g_backup
	text_set(&b.picked, text_of(&b.inside))
	if !whole {
		if b.contents.list.count == 0 {
			return
		}
		item := &b.contents.items[b.contents.list.picked]
		if item.kind == .Missing {
			backup_say(false, "That run does not have it: ", item.why)
			return
		}
		text_set(&b.picked, text_of(&b.inside), "/" if b.inside.count > 0 else "", item.name)
	}
	place_ask(.Restore, b.source)
}

place_ask :: proc "contextless" (purpose: Purpose, at: Spot) {
	b := g_backup
	b.back, b.page = b.page, .Where
	b.purpose, b.place, b.names_new = purpose, at, false
	if at.given != NONE && purpose != .Source && !app.g_folders[at.given].files.writable {
		b.place = {given = NONE}
	}
	places_read()
}

// The folders in the one on show, or all volumes that will do.
places_read :: proc "contextless" () {
	b := g_backup
	items_clear(&b.places)
	if b.place.given == NONE {
		for &f, i in app.g_folders[:app.g_folder_count] {
			if b.purpose != .Source && !f.files.writable {
				continue
			}
			@(static) text: Spot_Text
			s := Spot{given = i}
			spot_text(&s, &text)
			items_add(&b.places, {kind = .Folder, size = u64(i), name = text_of(&text)})
		}
		return
	}
	f := &app.g_folders[b.place.given].files
	error := ipc.fs_call(f, .Open, spot_path(&b.place))
	for _ in 0 ..< ENTRIES_MOST {
		if error == .None {
			error = ipc.fs_call(f, .Next)
		}
		if error != .None {
			break
		}
		c := f.channel
		name := string(c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
		if c.is_directory && name != "." && name != ".." {
			items_add(&b.places, {kind = .Folder, name = name})
		}
	}
	if error != .Not_Found { // that is its end
		backup_say(false, "That folder cannot be read: ", ipc.fs_error_text(error))
	}
	items_sort(&b.places)
}

place_enter :: proc "contextless" () {
	b := g_backup
	if b.places.list.count == 0 {
		return
	}
	item := &b.places.items[b.places.list.picked]
	if b.place.given == NONE {
		b.place = {given = int(item.size)}
	} else if !spot_enter(&b.place, item.name) {
		backup_say(false, "The path is too long")
		return
	}
	places_read()
}

place_leave :: proc "contextless" () {
	b := g_backup
	switch {
	case b.place.given == NONE: return
	case b.place.count == 0:    b.place.given = NONE
	case:                       b.place.count = path_leave(spot_path(&b.place))
	}
	places_read()
}

// The folder on show is the one.
place_choose :: proc "contextless" () {
	b := g_backup
	if b.place.given == NONE {
		place_enter() // a volume is picked, and then on show
		return
	}
	b.page = b.back
	switch b.purpose {
	case .Source:
		b.source = b.place
	case .Target:
		b.target = b.place
		runs_read()
	case .Restore:
		restore_begin(over = false)
	}
}

place_name :: proc "contextless" () {
	b := g_backup
	if b.place.given != NONE && app.g_folders[b.place.given].files.writable {
		b.names_new = true
		ui.field_set(&b.name, "")
	}
}

place_make :: proc "contextless" () {
	b := g_backup
	name, at := ui.field_text(&b.name), b.place
	b.names_new = false
	if name == "" {
		return
	}
	if ipc.has(name, '/') || !spot_enter(&at, name) {
		backup_say(false, "A folder cannot have that name")
		return
	}
	if error := ipc.fs_call(&app.g_folders[at.given].files, .Make_Directory, spot_path(&at)); error != .None {
		backup_say(false, "Cannot make the folder: ", ipc.fs_error_text(error))
		return
	}
	b.place = at
	places_read()
}

Backup_Action :: enum {
	None,
	Leave, // to the page before, or out
	Up, // the folder around the one on show
	Stop,
	Save,
	Change_Source,
	Change_Target,
	Open,
	Missed,
	Restore,
	Restore_All,
	Choose,
	New_Folder,
}

backup_do :: proc "contextless" (action: Backup_Action) {
	b := g_backup
	if action == .None {
		return
	}
	switch b.task {
	case .None:
	case .Save, .Restore:
		if action == .Stop {
			task_stop()
		}
		return
	case .List, .Contents, .Missed:
		if action == .Leave {
			task_stop()
		}
		return
	}
	b.message.count = 0
	#partial switch action {
	case .Leave:
		switch b.page {
		case .Runs:     backup_leave()
		case .Contents: contents_leave()
		case .Where:    b.page = b.back
		case .Report:   b.page = b.back
		}
	case .Up:            place_leave()
	case .Save:          save_begin()
	case .Change_Source: place_ask(.Source, b.source)
	case .Change_Target: place_ask(.Target, b.target)
	case .Open:
		#partial switch b.page {
		case .Runs:     run_open()
		case .Contents: contents_enter()
		case .Where:    place_enter()
		}
	case .Missed:
		if run := run_picked(); b.page == .Runs && run != nil && run_lacks(run) {
			missed_read(run.number)
		}
	case .Restore:     restore_ask(whole = false)
	case .Restore_All: restore_ask(whole = true)
	case .Choose:      place_choose()
	case .New_Folder:  place_name()
	}
}

backup_list :: proc "contextless" () -> ^ui.List {
	b := g_backup
	switch b.page {
	case .Runs:     return &b.runs_list
	case .Contents: return &b.contents.list
	case .Where:    return &b.places.list
	case .Report:   return &b.report_list
	}
	return nil
}

backup_key :: proc "contextless" (key: keys.Key, repeats: bool) {
	b := g_backup
	if b.task == .List || b.task == .Contents || b.task == .Missed {
		switch {
		case key == keys.ESCAPE && b.key_count > 0 && b.keys[b.key_count - 1] == key:
			b.key_count = 0
			task_stop() // it takes too long
		case b.key_count < len(b.keys):
			b.keys[b.key_count] = key
			b.key_count += 1
		}
		return
	}
	if b.asks != .No {
		if !repeats {
			backup_answer(ui.dialog_key(key))
		}
		return
	}
	if b.names_new {
		switch key {
		case keys.ENTER:  place_make()
		case keys.ESCAPE: b.names_new = false
		case:             ui.field_key(&b.name, key)
		}
		return
	}
	if ui.list_key(backup_list(), key) || repeats {
		return
	}
	action := Backup_Action.None
	switch key {
	case keys.ESCAPE: action = .Stop if b.task == .Save || b.task == .Restore else .Leave
	case 'q':         action = .Leave
	case 'l', keys.RIGHT, keys.ENTER: action = .Open
	case 'h', keys.LEFT, keys.BACKSPACE:
		action = .Up if b.page == .Where else .Leave if b.page != .Runs else .None
	}
	switch b.page {
	case .Runs:
		switch key {
		case 'b': action = .Save
		case 'f': action = .Change_Source
		case 't': action = .Change_Target
		case 'm': action = .Missed
		}
	case .Contents:
		switch key {
		case 'r': action = .Restore
		case 'R': action = .Restore_All
		}
	case .Where:
		switch key {
		case 'c': action = .Choose
		case 'n': action = .New_Folder
		}
	case .Report:
	}
	backup_do(action)
}

backup_answer :: proc "contextless" (answer: ui.Answer) {
	b, asked := g_backup, g_backup.asks
	if answer == .None {
		return
	}
	b.asks = .No
	switch {
	case asked == .Other && answer == .Yes: save_begin(from_other = true)
	case asked == .Other: // nothing was begun
	case answer == .Yes:                    restore_begin(over = true)
	case b.problems > 0: // of those that are not different
		backup_say(false, "They stay as they are, and not all came back. ", text_of(&b.said))
		report_show()
	case:                                   backup_say(true, "They stay as they are. ", text_of(&b.said))
	}
}