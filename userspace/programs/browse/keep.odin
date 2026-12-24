package browse

import "lib:app"
import "lib:cookie"
import "lib:fmt"
import "lib:ini"
import "lib:ipc"
import "lib:settings"

/*
What stays after the window is closed: bookmarks, whether they have a bar, the cookies that are meant to, and files that
the user saves. Init gives this program just these places, and only if the window manager starts it. Security 3.22
*/

BOOKMARKS_FILE :: "bookmarks.ini"
COOKIES_FILE   :: "cookies.ini"
SAVES_FOLDER   :: "downloads"
BOOKMARKS_MOST :: 200 // our choice
SETTLE_US      :: u64(2_000_000) // our choice: until cookies are written after a change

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
	for &f in app.g_folders[:app.g_folder_count] {
		switch string(f.root[:f.root_count]) {
		case BOOKMARKS_FILE: g_bookmarks_file = &f.files
		case COOKIES_FILE:   g_cookies_file = &f.files
		case SAVES_FOLDER:   g_saves = &f
		case ipc.SETTINGS_FILE:
			g_settings_file = &f.files
			g_settings, _ = settings.load(g_settings_file)
		case:                g_local = &f
		}
	}
	bookmarks_load()
	cookies_load()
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

// Whether that page is what the user opened this program for, and so gets no bookmarks.
local_is_asked :: proc "contextless" () -> bool {
	return g_local != nil && g_bookmarks_file == nil
}

@(private = "file")
file_text :: proc "contextless" (f: ^ipc.Files) -> string {
	if f == nil || ipc.fs_call(f, .Open) != .None {
		return ""
	}
	count, _ := ipc.fs_load(f, g_text[:])
	return string(g_text[:count])
}

@(private = "file")
file_put :: proc "contextless" (f: ^ipc.Files, text: []u8) -> ipc.Fs_Error {
	ipc.save_begin(&g_file, f, "") or_return
	ipc.save_put(&g_file, text)
	return ipc.save_keep(&g_file)
}

// -- Bookmarks --

// What there is to begin with, as on a new disk: meta/samples/bookmarks.ini.
@(rodata)
g_first_bookmarks := [4][2]string {
	{"https://news.ycombinator.com", "Hacker News"},
	{"https://lobste.rs", "Lobsters"},
	{"https://en.wikipedia.org/wiki/Operating_system", "Wikipedia: Operating system"},
	{LOCAL, "Welcome to Ragnarök (works offline)"},
}

@(private = "file")
bookmarks_load :: proc "contextless" () {
	if g_bookmarks_file == nil {
		return
	}
	is_empty := false // because the user has removed all
	defer if g_bookmark_count == 0 && !is_empty {
		for first in g_first_bookmarks {
			b := &g_bookmarks[g_bookmark_count]
			if (first[0] != LOCAL || g_local != nil) && address_set(&b.address, first[0]) {
				b.title_count = copy(b.title[:], first[1])
				g_bookmark_count += 1
			}
		}
	}
	r := ini.reader(file_text(g_bookmarks_file))
	for section, key, value in ini.next(&r) {
		if section != "bookmark" {
			continue
		}
		switch key {
		case "none": is_empty = true
		case "url":
			address := value
			path: [ipc.PATH_BYTES_MOST + 8]u8
			if g_local != nil && fmt.equal_fold(value, app.folder_path(g_local, path[:])) {
				address = LOCAL
			} else if !is_web(value) {
				address = ""
			}
			if address != "" && g_bookmark_count < BOOKMARKS_MOST && address_set(&g_bookmarks[g_bookmark_count].address, address) {
				g_bookmarks[g_bookmark_count].title_count = 0
				g_bookmark_count += 1
			}
		case "title":
			if g_bookmark_count > 0 {
				b := &g_bookmarks[g_bookmark_count - 1]
				b.title_count = copy(b.title[:], value)
			}
		}
	}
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
	if g_bookmark_count == BOOKMARKS_MOST {
		note_set("There is no room for more bookmarks")
		return
	}
	b := &g_bookmarks[g_bookmark_count]
	address_set(&b.address, here)
	b.title_count = copy(b.title[:], tab().title[:tab().title_count])
	for b.title_count > 0 && b.title[b.title_count - 1] == ' ' {
		b.title_count -= 1
	}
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
	if number < 0 || number >= g_bookmark_count || g_bookmarks_file == nil {
		return
	}
	for at in number ..< g_bookmark_count - 1 {
		g_bookmarks[at] = g_bookmarks[at + 1]
	}
	g_bookmark_count -= 1
	bookmarks_save("Bookmark removed")
	if e := entry(); e != nil && fmt.starts_fold(address_text(&e.address), "about:") { // it may list them
		page_show()
	}
}

// How a bookmark is called in the file.
bookmark_address :: proc "contextless" (b: ^Bookmark, path: []u8) -> string {
	address := address_text(&b.address)
	return app.folder_path(g_local, path) if address == LOCAL && g_local != nil else address
}

@(private = "file")
bookmarks_save :: proc "contextless" (done: string) {
	w := ini.Writer{into = g_text[:]}
	path: [ipc.PATH_BYTES_MOST + 8]u8
	for &b in g_bookmarks[:g_bookmark_count] {
		if ini.put(&w, "bookmark", "url", bookmark_address(&b, path[:])) == .None {
			ini.put(&w, "bookmark", "title", string(b.title[:b.title_count])) // one that cannot be written stays away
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
	r := ini.reader(file_text(g_cookies_file))
	host, path, name, content: [cookie.BYTES_MOST]u8
	counts: [4]int
	expires: u64
	now := ipc.now_unix()
	for section, key, value in ini.next(&r) {
		if section != "cookie" {
			continue
		}
		switch key {
		case "host":    counts = {copy(host[:], value), 0, 0, 0}
		case "path":    counts[1] = copy(path[:], value)
		case "name":    counts[2] = copy(name[:], value)
		case "value":   counts[3] = copy(content[:], value)
		case "expires": expires, _ = fmt.parse_u64(value)
		case "flags": // the last line of each
			same_site := cookie.Same_Site.None if ipc.has(value, 'n') else .Strict if ipc.has(value, 's') else .Lax
			if expires != 0 && expires < 1 << 40 && counts[2] > 0 {
				cookie.put(g_jar, string(host[:counts[0]]), string(path[:counts[1]]), string(name[:counts[2]]), string(content[:counts[3]]),
				           i64(expires), now, ipc.has(value, 'h'), ipc.has(value, 'e'), same_site)
			}
			counts, expires = {}, 0
		}
	}
	g_cookies_seen = g_jar.changes
}

// Writes them a while after a change. Those without a date end with this program.
cookies_step :: proc "contextless" (now: u64) {
	if g_cookies_file == nil || g_jar.changes == g_cookies_seen {
		return
	}
	if g_cookies_us == 0 {
		g_cookies_us = now + SETTLE_US
	}
	if now >= g_cookies_us {
		cookies_save()
	}
}

cookies_due :: proc "contextless" () -> u64 {
	return g_cookies_us
}

cookies_save :: proc "contextless" () {
	if g_cookies_file == nil || g_jar.changes == g_cookies_seen {
		return
	}
	g_cookies_seen, g_cookies_us = g_jar.changes, 0
	w := ini.Writer{into = g_text[:]}
	ini.put_comment(&w, "Whoever has these is logged in as you")
	digits: [20]u8
	for &c in g_jar.cookies {
		if !c.is_there || c.expires == 0 {
			continue
		}
		before := w
		flags: [4]u8
		count := 0
		for flag in ([4]struct {
			on:     bool,
			letter: u8,
		}{{c.host_only, 'h'}, {c.secure, 'e'}, {c.same_site == .Strict, 's'}, {c.same_site == .None, 'n'}}) {
			if flag.on {
				flags[count] = flag.letter
				count += 1
			}
		}
		error := ini.put(&w, "cookie", "host", cookie.host_of(&c))
		for pair in ([5][2]string{{"path", cookie.path_of(&c)}, {"name", cookie.name_of(&c)}, {"value", cookie.value_of(&c)}, {"expires", fmt.format_u64(&digits, u64(c.expires))}, {"flags", string(flags[:count])}}) {
			if error == .None {
				error = ini.put(&w, "cookie", pair[0], pair[1])
			}
		}
		if error != .None {
			w = before
		}
	}
	if error := file_put(g_cookies_file, g_text[:w.count]); error != .None {
		note_set("The cookies cannot be saved: ", ipc.fs_error_text(error))
	}
}

// -- Files --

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
	if why != "" {
		ipc.save_forget(&s.save)
		ipc.window_note(saving_name(), " was not saved: ", why, failed = true)
		note_set(saving_name(), " was not saved: ", why)
		return
	}
	if error := ipc.save_keep(&s.save); error != .None {
		ipc.window_note(saving_name(), " was not saved: ", ipc.fs_error_text(error), failed = true)
		note_set(saving_name(), " was not saved: ", ipc.fs_error_text(error))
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
	if at := fmt.find_fold(how, "filename="); at >= 0 {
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
			if high, low := fmt.hex_digit(name[i + 1]), fmt.hex_digit(name[i + 2]); high < 16 && low < 16 {
				c = high << 4 | low
				i += 2
			}
		}
		// What no file can be called, all that is not ASCII, and a dot in front, which would hide it
		if c < ' ' || c > '~' || ipc.has("\"*/:<>?\\|", c) || count == 0 && (c == '.' || c == ' ') {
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
	r.type = .Html if fmt.ends_fold(path, ".html") || fmt.ends_fold(path, ".htm") || fmt.ends_fold(path, ".xhtml") else .Unknown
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
	r.state = .Done
	if error != .None {
		tab_wrong(tab(), "The file cannot be read: ", ipc.fs_error_text(error))
	}
}
