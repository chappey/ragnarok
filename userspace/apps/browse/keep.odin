package browse

import "lib:dsa"
import "lib:encoding/hex"
import "lib:encoding/ini"
import "lib:fmt"
import "lib:ipc"
import "lib:net/cookie"
import "lib:strconv"
import "lib:strings"
import "lib:system/settings"
import "lib:ui/app"

/*
What stays after the window is closed: bookmarks, whether they have a bar, the cookies that are meant to, where the user
was, and files that the user saves. Init gives this program just these places, and only if the window manager starts
it. Security 3.22
*/

BOOKMARKS_FILE :: "bookmarks.ini"
COOKIES_FILE   :: "cookies.ini"
HISTORY_FILE   :: "history.ini"
SAVES_FOLDER   :: "downloads"
LISTED_MOST    :: 200 // our choice: files in that which are shown
LOSSES_MOST    :: 8 // our choice: files that could not be saved, and why
BOOKMARKS_MOST :: 200 // our choice. More in the file stay there, but are not shown
SETTLE_US      :: u64(2_000_000) // our choice: until cookies are written after a change
BUSY_TRIES     :: 20 // our choice: while another window writes a file, for what has to be on the disk now
BUSY_US        :: u64(50_000) // our choice: between two of them
#assert(cookie.FILE_BYTES_MOST <= FLAT_BYTES)

Bookmark :: struct {
	address:     Address,
	title:       [TITLE_BYTES]u8,
	title_count: int,
}

g_bookmarks: [^]Bookmark
g_bookmark_count: int
@(private = "file")
g_bookmarks_file, g_cookies_file, g_settings_file: ^ipc.Files
@(private = "file")
g_bookmarks_unread: bool // the file is there and could not be read, so it is not written over
@(private = "file")
g_left_text: [ini.BYTES_MOST]u8
@(private = "file")
g_left: ini.Writer // bookmarks of the file that this window has no use for: they go back into it as they were
@(private = "file")
g_settings: settings.Settings
g_saves: ^app.Folder
g_local: ^app.Folder // the page from the disk: the one that this program was started with, or else the one that came with the system
@(private = "file")
g_text: [ini.BYTES_MOST]u8
@(private = "file")
g_file: ipc.Save
@(private = "file")
g_cookies_seen: u32
@(private = "file")
g_cookies_us: u64
@(private = "file")
g_cookies_file_seen: u64 // for fs_changed
@(private = "file")
g_cookies_known: cookie.Seen

// What is in downloads/, the newest first
Listed :: struct {
	name:       [ipc.NAME_BYTES_MOST]u8,
	name_count: int,
	size:       u64,
	modified:   i64,
}

g_listed: [LISTED_MOST]Listed
g_listed_count: int
g_losses: [LOSSES_MOST]struct {
	name, why:             [96]u8,
	name_count, why_count: int,
}
g_loss_count: int // of all since the window opened: they go around
@(private = "file")
g_history_file: ^ipc.Files // nil: the history ends with the window
@(private = "file")
g_history_us, g_history_since_us: u64 // when it is due to be written, and since when there is something to write
g_saves_news: enum { // what became of the last file, until somebody looks
	None,
	Saved,
	Lost,
}
@(private = "file")
g_saving_us: u64 // when it is looked at again how far a file is

// The one file that is being saved
g_saving: struct {
	is_on:       bool,
	save:        ipc.Save,
	name:        [128]u8,
	name_count:  int,
	count, whole: int, // bytes
}
g_saved: [128]u8 // the last one that is there
g_saved_count: int

places_find :: proc "contextless" () {
	g_bookmarks = ([^]Bookmark)(ipc.memory_new(BOOKMARKS_MOST * size_of(Bookmark)))
	g_visits = ([^]Visit)(ipc.memory_new(VISITS_MOST * size_of(Visit)))
	for &f in app.g_folders[:app.g_folder_count] {
		switch string(f.root[:f.root_count]) {
		case BOOKMARKS_FILE: g_bookmarks_file = &f.files
		case COOKIES_FILE:   g_cookies_file = &f.files
		case SAVES_FOLDER:   g_saves = &f
		case SITES_FOLDER: // sites.odin
		case HISTORY_FILE: // one that can only be read is there to be looked at, like any other
			if f.writable {
				g_history_file = &f.files
			} else {
				g_local = &f
			}
		case ipc.SETTINGS_FILE:
			g_settings_file = &f.files
			g_settings, _ = settings.load(g_settings_file)
		case:                g_local = &f
		}
	}
	sites_find()
	bookmarks_load()
	cookies_load()
	history_load()
}

// Whether the bookmarks are below the address.
has_shelf :: proc "contextless" () -> bool {
	return g_bookmarks_file != nil && g_settings.bookmarks_bar
}

shelf_flip :: proc "contextless" () {
	if g_bookmarks_file == nil || g_settings_file == nil {
		note_set("Bookmarks need browse to be opened with Super+R")
		return
	}
	g_settings.bookmarks_bar = !g_settings.bookmarks_bar
	wanted := g_settings.bookmarks_bar
	if error := settings.save(g_settings_file, &g_settings, .Browse); error != .None {
		note_set("The bar is not remembered: ", ipc.fs_error_text(error))
	}
	g_settings.bookmarks_bar = wanted
	g_view_due = true
}

UNKEPT :: "unkept" // behind an address that stays out of the history of the next window too

// Opens another window, which gets just what this one was given. Security 3.22. If not, there is a note that says why.
window_new :: proc "contextless" (address := START, unkept := false) -> bool {
	cookies_save() // it reads them when it starts
	ipc.run_begin({.Launch, .Net} if app.g_net != nil else {.Launch})
	fits := ipc.run_add("browse") && ipc.run_add(address)
	if unkept {
		fits &&= ipc.run_add(UNKEPT)
	}
	if address == LOCAL && g_bookmarks_file == nil && g_local != nil {
		fits &&= ipc.run_give(&g_local.files, "", read_only = true)
	}
	if g_bookmarks_file != nil { // or it is only here to show a file
		for &f in app.g_folders[:app.g_folder_count] {
			fits &&= ipc.run_give(&f.files, "", folder = &f == g_saves)
		}
	}
	if !fits {
		note_set("There is no room for all that another window needs")
		return false
	}
	ipc.run_end()
	#partial switch error := ipc.request(.Run); error {
	case .None:    return true
	case .Refused: note_set("Another window needs browse to be opened with Super+R")
	case:          note_set("There is no other window: ", ipc.fs_error_text(error))
	}
	return false
}

// Whether that page is what the user opened this program for, and so gets no bookmarks.
local_is_asked :: proc "contextless" () -> bool {
	return g_local != nil && g_bookmarks_file == nil
}

// All that is in a file; one that is not there yet is empty. Whoever writes it later loses what an error left out.
@(private = "file")
file_text :: proc "contextless" (f: ^ipc.Files) -> (text: string, error: ipc.Fs_Error) {
	if f == nil {
		return
	}
	if error = ipc.fs_call(f, .Open); error != .None {
		return "", .None if error == .Not_Found else error
	}
	count: int
	count, error = ipc.fs_load(f, g_text[:])
	return string(g_text[:count]), error
}

@(private = "file")
file_put :: proc "contextless" (f: ^ipc.Files, text: []u8) -> ipc.Fs_Error {
	ipc.save_begin(&g_file, f, "") or_return
	ipc.save_put(&g_file, text)
	return ipc.save_keep(&g_file)
}

// -- Bookmarks --

// The bookmarks until the user changes them.
@(rodata)
g_first_bookmarks := [4][2]string {
	{"https://news.ycombinator.com", "Hacker News"},
	{"https://lobste.rs", "Lobsters"},
	{"https://en.wikipedia.org/wiki/Operating_system", "Wikipedia: Operating system"},
	{LOCAL, "Welcome to Ragnarök (works offline)"},
}

// Also before each change, as another window can have written the file since.
@(private = "file")
bookmarks_load :: proc "contextless" () {
	text, error := file_text(g_bookmarks_file)
	g_bookmarks_unread = error != .None
	if g_bookmarks_unread {
		note_set("The bookmarks cannot be read: ", ipc.fs_error_text(error))
		if g_bookmark_count > 0 {
			return // those from before are better than none
		}
	}
	g_bookmark_count = 0
	is_empty := false // because the user has removed all. A file that says nothing, or none at all, does not mean that
	defer if g_bookmark_count == 0 && !is_empty {
		for first in g_first_bookmarks {
			b := &g_bookmarks[g_bookmark_count]
			if (first[0] != LOCAL || g_local != nil) && address_set(&b.address, first[0]) {
				b.title_count = copy(b.title[:], first[1])
				g_bookmark_count += 1
			}
		}
	}
	g_left = {into = g_left_text[:]}
	is_left := false // the one that the next title is for
	beyond := 0
	r := ini.reader(text)
	for section, key, value in ini.next(&r) {
		if section != "bookmark" {
			continue
		}
		switch key {
		case "none": is_empty = true
		case "url":
			address := value
			path: [ipc.PATH_BYTES_MOST + 8]u8
			if g_local != nil && strings.equal_fold(value, app.folder_path(g_local, path[:])) {
				address = LOCAL
			} else if !is_web(value) {
				address = ""
			}
			beyond += 1 if address != "" && g_bookmark_count == BOOKMARKS_MOST else 0
			is_left = address == "" || g_bookmark_count == BOOKMARKS_MOST || !address_set(&g_bookmarks[g_bookmark_count].address, address)
			if is_left {
				left_add(key, value)
			} else {
				g_bookmarks[g_bookmark_count].title_count = 0
				g_bookmark_count += 1
			}
		case "title":
			if is_left {
				left_add(key, value)
			} else if g_bookmark_count > 0 {
				b := &g_bookmarks[g_bookmark_count - 1]
				b.title_count = copy(b.title[:], title_cut(value))
			}
		}
	}
	if beyond > 0 {
		digits: [20]u8
		note_set(strconv.format_u64(&digits, u64(beyond)), " bookmarks are not shown, as there is no room, but stay in " + BOOKMARKS_FILE)
	}
}

@(private = "file")
left_add :: proc "contextless" (key, value: string) {
	if ini.put(&g_left, "bookmark", key, value) != .None {
		g_bookmarks_unread = true // what cannot be put back must not be written over
	}
}

// Whether they are still there after this window.
bookmarks_last :: proc "contextless" () -> bool {
	return g_bookmarks_file != nil
}

bookmark_flip :: proc "contextless" () {
	if g_bookmarks_file == nil {
		note_set("Bookmarks need browse to be opened with Super+R")
		return
	}
	e := entry()
	here := address_text(&e.address) if e != nil else ""
	if number, there := bookmark_find(here); there {
		bookmark_remove(number)
		return
	}
	if e == nil || !is_web(here) && here != LOCAL || e.post {
		note_set("Only a page on the web can be a bookmark")
		return
	}
	bookmarks_load()
	if _, there := bookmark_find(here); there { // since then, by another window
		note_set("Bookmark added")
		return
	}
	if g_bookmark_count == BOOKMARKS_MOST {
		note_set("There is no room for more bookmarks")
		return
	}
	b := &g_bookmarks[g_bookmark_count]
	address_set(&b.address, here)
	b.title_count = copy(b.title[:], title_cut(string(tab().title[:tab().title_count])))
	g_bookmark_count += 1
	bookmarks_save("Bookmark added")
}

bookmark_find :: proc "contextless" (address: string) -> (number: int, ok: bool) {
	for i in 0 ..< g_bookmark_count {
		if address_text(&g_bookmarks[i].address) == address {
			return i, true
		}
	}
	return
}

bookmark_remove :: proc "contextless" (number: int) {
	if number < 0 || number >= g_bookmark_count {
		return
	}
	if g_bookmarks_file == nil {
		note_set("Bookmarks need browse to be opened with Super+R")
		return
	}
	address := g_bookmarks[number].address
	bookmarks_load()
	if at, there := bookmark_find(address_text(&address)); there { // or another window was faster
		copy(g_bookmarks[at:g_bookmark_count], g_bookmarks[at + 1:g_bookmark_count])
		g_bookmark_count -= 1
	}
	bookmarks_save("Bookmark removed")
}

// How a bookmark is called in the file.
bookmark_address :: proc "contextless" (b: ^Bookmark, path: []u8) -> string {
	address := address_text(&b.address)
	return app.folder_path(g_local, path) if address == LOCAL && g_local != nil else address
}

@(private = "file")
bookmarks_save :: proc "contextless" (done: string) {
	if g_bookmarks_unread {
		note_set("The bookmarks could not be read, so they are not saved. Open browse again")
		return
	}
	w := ini.Writer{into = g_text[:]}
	path: [ipc.PATH_BYTES_MOST + 8]u8
	for &b in g_bookmarks[:g_bookmark_count] {
		error := ini.put(&w, "bookmark", "url", bookmark_address(&b, path[:]))
		if error == .None {
			error = ini.put(&w, "bookmark", "title", string(b.title[:b.title_count])) // one that cannot be written stays away
		}
		if error == .Full {
			note_set("There is no room for that in " + BOOKMARKS_FILE + ", so nothing was saved")
			return
		}
	}
	r := ini.reader(string(g_left_text[:g_left.count]))
	for section, key, value in ini.next(&r) {
		if ini.put(&w, section, key, value) != .None {
			note_set("There is no room for that in " + BOOKMARKS_FILE + ", so nothing was saved")
			return
		}
	}
	if g_bookmark_count == 0 {
		ini.put(&w, "bookmark", "none", "yes")
	}
	if error := file_put(g_bookmarks_file, g_text[:w.count]); error != .None {
		note_set("The bookmarks cannot be saved: ", ipc.fs_error_text(error))
		return
	}
	note_set(done)
}

// -- Cookies --

@(private = "file")
cookies_load :: proc "contextless" () {
	if g_cookies_file == nil {
		return
	}
	g_cookies_file_seen = ipc.fs_watch(g_cookies_file)
	if _, error := cookies_merge(); error != .None {
		g_cookies_file = nil // it stays as it is
		note_set("The cookies cannot be read: ", ipc.fs_error_text(error))
	}
	g_cookies_seen = g_jar.changes
}

// Takes in what is in the file now. No file is one without cookies: whoever has deleted it wanted them gone.
@(private = "file")
cookies_merge :: proc "contextless" () -> (differs: bool, error: ipc.Fs_Error) {
	count := 0
	if error = ipc.fs_call(g_cookies_file, .Open); error == .None {
		count, error = ipc.fs_load(g_cookies_file, g_flat[:cookie.FILE_BYTES_MOST])
	}
	if error == .Not_Found {
		error = .None
	}
	if error == .None {
		differs = cookie.merge(g_jar, &g_cookies_known, string(g_flat[:count]), ipc.now_unix())
	}
	return
}

// Writes them a while after a change here, and takes in at once what another window has written, so that a login that
// ended there does so here too. Those without a date end with this program.
cookies_step :: proc "contextless" (now: u64) {
	if g_cookies_file == nil {
		return
	}
	if ipc.fs_changed(g_cookies_file, &g_cookies_file_seen) {
		waits := g_jar.changes != g_cookies_seen
		if differs, error := cookies_merge(); error == .None && !differs && !waits {
			g_cookies_seen = g_jar.changes
		}
	}
	if g_jar.changes == g_cookies_seen {
		return
	}
	if g_cookies_us == 0 {
		g_cookies_us = now + SETTLE_US
	}
	if now >= g_cookies_us {
		cookies_sync()
	}
}

cookies_due :: proc "contextless" () -> u64 {
	return g_cookies_us
}

// For whoever does not come back later: it waits while another window writes.
cookies_save :: proc "contextless" () {
	for i := 0; i < BUSY_TRIES && g_cookies_file != nil && g_jar.changes != g_cookies_seen; i += 1 {
		if i > 0 {
			ipc.wake_wait(ipc.now_us() + BUSY_US)
		}
		if cookies_sync() != .Busy {
			break
		}
	}
}

// As history_sync: from Create on nobody else can write it, so nothing is lost in between.
@(private = "file")
cookies_sync :: proc "contextless" () -> ipc.Fs_Error {
	g_cookies_us = 0
	error := ipc.save_begin(&g_file, g_cookies_file, "")
	if error == .Busy { // another window writes it just now
		return error
	}
	if error == .None {
		differs: bool
		if differs, error = cookies_merge(); error == .None && differs {
			now := ipc.now_unix()
			ipc.save_put(&g_file, g_flat[:cookie.file_write(g_jar, g_flat, now)])
			if error = ipc.save_keep(&g_file); error == .None {
				cookie.seen_set(g_jar, &g_cookies_known, now)
			}
		} else {
			ipc.save_forget(&g_file)
		}
	}
	g_cookies_seen = g_jar.changes
	if error != .None {
		note_set("The cookies cannot be saved: ", ipc.fs_error_text(error))
	}
	return error
}
// -- Where the user was --

HISTORY_PAUSE_US :: u64(5_000_000) // our choice: without anything new, until it is written
HISTORY_LATE_US  :: u64(60_000_000) // our choice: and then also without a pause

history_lasts :: proc "contextless" () -> bool {
	return g_history_file != nil
}

@(private = "file")
history_load :: proc "contextless" () {
	if g_history_file == nil || ipc.fs_call(g_history_file, .Open) != .None {
		return
	}
	count, _ := ipc.fs_load(g_history_file, g_flat[:HISTORY_BYTES])
	history_merge(string(g_flat[:count]))
	history_settle()
	for &v in g_visits[:g_visit_count] {
		visited_add(visit_address(&v))
	}
}

// There is something new to write.
history_touch :: proc "contextless" () {
	if g_history_file == nil {
		return
	}
	now := ipc.now_us()
	g_history_since_us = g_history_since_us if g_history_since_us != 0 else now
	g_history_us = min(now + HISTORY_PAUSE_US, g_history_since_us + HISTORY_LATE_US)
}

history_due :: proc "contextless" () -> u64 {
	return g_history_us
}

history_step :: proc "contextless" (now: u64) {
	if g_history_us != 0 && now >= g_history_us {
		history_save()
	}
}

history_save :: proc "contextless" () {
	if g_history_us != 0 {
		history_sync()
	}
}

/*
Reads what other windows have written, joins it with what is new here, takes out what the user wants gone, and writes
that. From Create on nobody else can write it, so nothing is lost in between.
*/
@(private = "file")
history_sync :: proc "contextless" (forget := u64(0), forget_all := false) {
	f := g_history_file
	error := ipc.Fs_Error.None
	if f != nil {
		error = ipc.save_begin(&g_file, f, "")
		if forget != 0 || forget_all {
			for i := 1; i < BUSY_TRIES && error == .Busy; i += 1 {
				ipc.wake_wait(ipc.now_us() + BUSY_US)
				error = ipc.save_begin(&g_file, f, "")
			}
		}
	}
	is_writing := f != nil && error == .None
	if is_writing {
		count := 0
		if error = ipc.fs_call(f, .Open); error == .None {
			count, error = ipc.fs_load(f, g_flat[:HISTORY_BYTES])
		}
		if error == .None || error == .Not_Found {
			history_merge(string(g_flat[:count]))
			error = .None
		}
	}
	if error != .None { // then it stays in sight as well
	} else if forget_all {
		history_clear()
	} else if forget != 0 {
		visit_remove(forget)
	}
	if !is_writing && error == .None {
		return
	}
	if is_writing {
		if error == .None {
			ipc.save_put(&g_file, g_flat[:history_write(g_flat[:HISTORY_BYTES])])
			error = ipc.save_keep(&g_file)
		} else {
			ipc.save_forget(&g_file)
		}
	}
	g_history_us, g_history_since_us = 0, 0
	if error == .Busy && forget == 0 && !forget_all { // another window writes it just now
		history_touch()
		return
	}
	if error != .None {
		note_set("The history cannot be saved: ", ipc.fs_error_text(error))
		return
	}
	history_settle()
}

history_forget :: proc "contextless" (hash: u64) {
	visited_remove(hash)
	history_sync(forget = hash)
}

history_forget_all :: proc "contextless" () {
	visited_clear()
	history_sync(forget_all = true)
}

// -- Files --

// Reads what is in downloads/. `more`: there is not room for all.
saves_list :: proc "contextless" () -> (more: bool, error: ipc.Fs_Error) {
	g_listed_count = 0
	f := &g_saves.files
	ipc.fs_call(f, .Open) or_return
	for _ in 0 ..< 5000 { // our choice
		if error = ipc.fs_call(f, .Next); error != .None {
			error = .None if error == .Not_Found else error // that is the end
			break
		}
		c := f.channel
		if c.is_directory {
			continue
		}
		number := g_listed_count
		if number == LISTED_MOST { // the oldest one goes
			more = true
			number = 0
			for &other, i in g_listed {
				number = i if other.modified < g_listed[number].modified else number
			}
			if g_listed[number].modified >= c.modified {
				continue
			}
		} else {
			g_listed_count += 1
		}
		to := &g_listed[number]
		to.size, to.modified = c.size, c.modified
		to.name_count = copy(to.name[:], c.name[:min(c.name_count, ipc.NAME_BYTES_MOST)])
	}
	dsa.sort(g_listed[:g_listed_count], proc "contextless" (a, b: ^Listed) -> bool {
		return a.modified > b.modified if a.modified != b.modified else strings.before_fold(string(a.name[:a.name_count]), string(b.name[:b.name_count]))
	})
	return
}

// Shows how far a file is, now and then.
downloads_step :: proc "contextless" (now: u64) {
	if due := downloads_due(); due != 0 && now >= due {
		g_saving_us = now + 500_000 // our choice
		g_view_due = true
	}
}

downloads_due :: proc "contextless" () -> u64 {
	return max(g_saving_us, 1) if g_saving.is_on && g_keys == .Drawer && g_drawer.kind == .Downloads else 0
}
save_cancel :: proc "contextless" () {
	for &c in g_connections[:g_connection_count] {
		if c.busy && !c.leaving && c.saves {
			resource_stop(c.key.index)
		}
	}
}

// Begins to save an answer. Returns why it cannot, or "".
save_begin :: proc "contextless" (k: Key, how, address: string, bytes: int) -> string {
	if g_saves == nil {
		return "Saving files needs browse to be opened with Super+R"
	}
	if g_saving.is_on {
		return "Another file is still being saved"
	}
	s := &g_saving
	name_make(how, address)
	if s.name_count == 0 {
		return "There are too many files of that name"
	}
	if error := ipc.save_begin(&s.save, &g_saves.files, saving_name()); error != .None {
		return ipc.fs_error_text(error)
	}
	s.is_on, s.count, s.whole = true, 0, bytes
	for &t in g_tabs[:g_tab_count] {
		if t.pending == k {
			t.pending = {}
		}
	}
	return ""
}

saving_name :: proc "contextless" () -> string {
	return string(g_saving.name[:g_saving.name_count])
}

save_put :: proc "contextless" (data: []u8) -> bool {
	g_saving.count += len(data)
	return ipc.save_put(&g_saving.save, data)
}

save_end :: proc "contextless" (why: string) {
	s := &g_saving
	if !s.is_on {
		return
	}
	s.is_on = false
	g_drawer.is_old, g_view_due = true, true
	is_seen := g_keys == .Drawer && g_drawer.kind == .Downloads
	wrong := why
	if why != "" {
		ipc.save_forget(&s.save)
	} else {
		wrong = ipc.fs_error_text(ipc.save_keep(&s.save))
	}
	g_saves_news = .None if is_seen else .Lost if wrong != "" else .Saved
	if wrong != "" {
		loss := &g_losses[g_loss_count % LOSSES_MOST]
		loss.name_count, loss.why_count = copy(loss.name[:], saving_name()), copy(loss.why[:], wrong)
		g_loss_count += 1
		ipc.window_note(saving_name(), " was not saved: ", wrong, failed = true)
		note_set(saving_name(), " was not saved: ", wrong)
		return
	}
	g_saved_count = copy(g_saved[:], saving_name())
	ipc.window_note("Saved ", saving_name(), " in ", SAVES_FOLDER)
	note_set(saving_name(), " is saved. x opens it")
}

// A name for the file: what the server says, or else the end of the address, made harmless, and one that is not there.
@(private = "file")
name_make :: proc "contextless" (how, address: string) {
	name := ""
	if at := strings.find_fold(how, "filename="); at >= 0 {
		name = how[at + 9:]
		if name != "" && name[0] == '"' {
			name = name[1:]
			for i in 0 ..< len(name) {
				if name[i] == '"' {
					name = name[:i]
					break
				}
			}
		} else {
			for i in 0 ..< len(name) {
				if name[i] == ';' {
					name = name[:i]
					break
				}
			}
		}
	}
	if name == "" {
		name = address
		for i in 0 ..< len(address) {
			if address[i] == '?' {
				name = address[:i]
				break
			}
		}
	}
	for i := len(name) - 1; i >= 0; i -= 1 {
		if name[i] == '/' || name[i] == '\\' {
			name = name[i + 1:]
			break
		}
	}
	s := &g_saving
	buffer: [96]u8
	count := 0
	for i := 0; i < len(name) && count < len(buffer); i += 1 {
		c := name[i]
		if c == '%' && i + 2 < len(name) {
			if high, low := hex.digit_value(name[i + 1]), hex.digit_value(name[i + 2]); high < 16 && low < 16 {
				c = high << 4 | low
				i += 2
			}
		}
		// What no file can be called, all that is not ASCII, and a dot in front, which would hide it
		if c < ' ' || c > '~' || strings.contains_byte("\"*/:<>?\\|", c) || count == 0 && (c == '.' || c == ' ') {
			c = '_'
		}
		buffer[count] = c
		count += 1
	}
	for count > 0 && (buffer[count - 1] == '.' || buffer[count - 1] == ' ') {
		count -= 1
	}
	if count == 0 {
		count = copy(buffer[:], "file")
	}
	dot := count
	for i := count - 1; i > 0; i -= 1 {
		if buffer[i] == '.' {
			dot = i
			break
		}
	}
	for number in 1 ..< 1000 {
		text := fmt.bprintf(s.name[:], "%s%s", string(buffer[:dot]), string(buffer[dot:count])) if number == 1 else fmt.bprintf(s.name[:], "%s-%i%s", string(buffer[:dot]), number, string(buffer[dot:count]))
		s.name_count = len(text)
		if ipc.fs_call(&g_saves.files, .Open, text) == .Not_Found {
			return
		}
	}
	s.name_count = 0
}

// The page from the disk, as if it had come from a server.
local_load :: proc "contextless" (e: ^Entry) {
	k, ok := resource_new(LOCAL, part = false)
	if !ok {
		return
	}
	r := resource_of(k)
	e.key = k
	r.stale = true // nothing can ask for it
	path := string(g_local.root[:g_local.root_count])
	r.type = .Html if strings.ends_fold(path, ".html") || strings.ends_fold(path, ".htm") || strings.ends_fold(path, ".xhtml") else .Unknown
	error := ipc.fs_call(&g_local.files, .Open)
	for error == .None {
		data: []u8
		data, error = ipc.fs_read(&g_local.files, u64(r.count))
		if len(data) == 0 {
			break
		}
		if !resource_add(r, data) {
			error = .Full
		}
	}
	if strings.equal_fold(path, ipc.WELCOME_FILE) {
		look: [512]u8
		w := Text_Writer{into = look[:]}
		put_theme(&w)
		resource_add(r, look[:w.count])
	}
	r.state = .Done
	if error != .None {
		tab_wrong(tab(), "The file cannot be read: ", ipc.fs_error_text(error))
	}
}
