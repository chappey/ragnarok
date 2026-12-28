package browse

import "lib:crypto/hash"
import "lib:ipc"
import "lib:net/cookie"
import "lib:net/url"
import "lib:ui/app"
import "lib:web/dom"

/*
What sites keep here by their scripts. localStorage is a file for each site in 1:/sites/, whose name is a digest of the
site, as an address is none. The file begins with the site itself, so that a person can tell, and nobody gets that of
another one. sessionStorage is only in memory, for each tab and site: a login goes to another site and back, and has to
find there what it left. IndexedDB has bases.odin. Services 65.32
*/

SITES_FOLDER  :: "sites"
SESSIONS_MOST :: 8 // our choice
SESSION_BYTES :: 256 << 10 // our choice

@(private = "file")
Session :: struct {
	using store: dom.Store,
	tab:        u32,
	used_at:    u64,
	site:       [SITE_BYTES]u8,
	site_count: int,
}

@(private = "file")
g_sessions: [SESSIONS_MOST]Session
g_sites_files: ^ipc.Files
@(private = "file")
g_kept: struct { // of the page that is shown
	using store: dom.Store,
	site:        [SITE_BYTES]u8,
	site_count:  int,
	saved:       u32, // `changes` when it was written
	due_us:      u64,
	seen:        u64, // for ipc.fs_changed
	refused:     bool, // the file is there but cannot be read, so it stays as it is
}
g_kept_file: ipc.Save // of bases.odin too

site_of_page :: proc "contextless" (into: ^[SITE_BYTES]u8) -> string {
	return site_of(into, address_text(&g_scripts.address))
}

// For dom.Hooks: what the site of the page keeps, or nil if there is no memory for it.
store_of_page :: proc "contextless" (_: rawptr, lasts: bool) -> ^dom.Store {
	return kept_open() if lasts else session_open()
}

@(private = "file")
session_open :: proc "contextless" () -> ^dom.Store {
	buffer: [SITE_BYTES]u8
	site := site_of_page(&buffer)
	if site == "" {
		return nil
	}
	g_stamp += 1
	oldest := &g_sessions[0]
	for &s in g_sessions {
		if s.site_count > 0 && s.tab == tab().serial && string(s.site[:s.site_count]) == site {
			s.used_at = g_stamp
			return &s.store
		}
		if s.used_at < oldest.used_at {
			oldest = &s
		}
	}
	if oldest.bytes == nil {
		at := memory_try(SESSION_BYTES)
		if at == nil {
			return nil
		}
		oldest.bytes = at[:SESSION_BYTES]
	}
	oldest.used, oldest.tab, oldest.used_at = 0, tab().serial, g_stamp
	oldest.site_count = copy(oldest.site[:], site)
	return &oldest.store
}

// A tab that is closed forgets what it had.
sessions_forget :: proc "contextless" (tab: u32) {
	for &s in g_sessions {
		if s.tab == tab {
			s.site_count, s.used, s.used_at = 0, 0, 0
		}
	}
}

// The name of a file that belongs to a site
site_path :: proc "contextless" (buffer: ^[40]u8, site: []u8, end := "") -> string {
	digest := hash.digest_of(.Sha256, site)
	hex := "0123456789abcdef"
	for &c, i in buffer[:32] {
		c = hex[digest[i / 2] >> (4 if i % 2 == 0 else 0) & 15]
	}
	return string(buffer[:32 + copy(buffer[32:], end)])
}

@(private = "file")
kept_open :: proc "contextless" () -> ^dom.Store {
	k := &g_kept
	if k.site_count > 0 {
		return &k.store
	}
	buffer: [SITE_BYTES]u8
	site := site_of_page(&buffer)
	if site == "" {
		return nil
	}
	if k.bytes == nil {
		at := memory_try(dom.STORE_BYTES)
		if at == nil {
			return nil
		}
		k.bytes = at[:dom.STORE_BYTES]
	}
	k.site_count = copy(k.site[:], site)
	if g_sites_files != nil {
		k.seen = ipc.fs_watch(g_sites_files)
	}
	kept_load()
	return &k.store
}

@(private = "file")
kept_load :: proc "contextless" () {
	k := &g_kept
	k.used, k.refused, k.due_us = 0, false, 0
	defer k.saved = k.changes
	if g_sites_files == nil {
		return
	}
	name: [40]u8
	error := ipc.fs_call(g_sites_files, .Open, site_path(&name, k.site[:k.site_count]))
	head := k.site_count + 1
	line: [SITE_BYTES + 1]u8
	count := 0
	if error == .None {
		count, error = ipc.fs_load(g_sites_files, line[:head])
	}
	if error == .None && count == head && string(line[:k.site_count]) == string(k.site[:k.site_count]) && line[k.site_count] == '\n' {
		for k.used < len(k.bytes) {
			data: []u8
			data, error = ipc.fs_read(g_sites_files, u64(head + k.used), min(len(k.bytes) - k.used, ipc.FILE_BYTES))
			if error != .None || len(data) == 0 {
				break
			}
			k.used += copy(k.bytes[k.used:], data)
		}
	}
	if error != .None && error != .Not_Found {
		k.refused = true
		note_set("What this site keeps cannot be read: ", ipc.fs_error_text(error))
	}
	if k.refused || !dom.store_is_whole(&k.store) {
		k.used = 0
	}
}

@(private = "file")
kept_save :: proc "contextless" () -> ipc.Fs_Error {
	k := &g_kept
	k.due_us = 0
	if k.site_count == 0 || k.changes == k.saved || g_sites_files == nil || k.refused {
		return .None
	}
	name: [40]u8
	path := site_path(&name, k.site[:k.site_count])
	error: ipc.Fs_Error
	if k.used == 0 {
		error = ipc.fs_call(g_sites_files, .Remove, path)
		error = .None if error == .Not_Found else error
	} else {
		error = ipc.save_begin(&g_kept_file, g_sites_files, path)
		if error == .None {
			ipc.save_put(&g_kept_file, k.site[:k.site_count])
			line := "\n"
			ipc.save_put(&g_kept_file, transmute([]u8)line)
			ipc.save_put(&g_kept_file, k.bytes[:k.used])
			error = ipc.save_keep(&g_kept_file)
		}
	}
	if error == .Busy {
		return error
	}
	k.saved = k.changes
	if error != .None {
		note_set("What this site keeps cannot be saved: ", ipc.fs_error_text(error))
	}
	return error
}

// Writes it a while after a change, and takes in what another window has written. If both have changed something, the last
// one that writes counts for all of that site.
kept_step :: proc "contextless" (now: u64) {
	k := &g_kept
	if k.site_count == 0 || g_sites_files == nil {
		return
	}
	if ipc.fs_changed(g_sites_files, &k.seen) && k.changes == k.saved {
		kept_load()
	}
	if k.changes == k.saved {
		return
	}
	if k.due_us == 0 {
		k.due_us = now + SETTLE_US
	}
	if now >= k.due_us && kept_save() == .Busy {
		k.due_us = now + BUSY_US
	}
}

kept_due :: proc "contextless" () -> u64 {
	return g_kept.due_us
}

// When the page goes, or the program: this one does not come back later.
kept_close :: proc "contextless" () {
	for i := 0; i < BUSY_TRIES && kept_save() == .Busy; i += 1 {
		ipc.wake_wait(ipc.now_us() + BUSY_US)
	}
	g_kept.site_count = 0
}

// -- Cookies of scripts, for dom.Hooks --

cookies_of_page :: proc "contextless" (_: rawptr, into: []u8) -> string {
	at, ok := url.parse(address_text(&g_scripts.address))
	return cookie.script_header(g_jar, at, ipc.now_unix(), into) if ok else ""
}

cookie_of_page :: proc "contextless" (_: rawptr, text: string) {
	if at, ok := url.parse(address_text(&g_scripts.address)); ok {
		cookie.script_take(g_jar, at, text, ipc.now_unix())
	}
}

sites_find :: proc "contextless" () {
	for &f in app.g_folders[:app.g_folder_count] {
		if string(f.root[:f.root_count]) == SITES_FOLDER && f.writable {
			g_sites_files = &f.files
		}
	}
}
