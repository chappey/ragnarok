package browse

import "base:intrinsics"
import "lib:encoding/charset"
import "lib:encoding/hex"
import "lib:ipc"
import "lib:net/url"
import "lib:strings"
import "lib:ui/app"
import "lib:web/viewer"

/*
Tabs, and where each has been. Only the tab in front has its page as a tree; the others only know what they showed, and
it is read again from memory when they come to the front.
*/

TABS_MOST    :: 12 // our choice
ENTRIES_MOST :: 24 // our choice: pages that one can go back to
TITLE_BYTES  :: 96

// As much of a title as there is room for. With a part of a character or a blank at the end lib:encoding/ini would not take it.
title_cut :: proc "contextless" (title: string) -> string {
	count := min(len(title), TITLE_BYTES)
	for count > 0 && (count < len(title) && title[count] & 0xC0 == 0x80 || title[count - 1] == ' ') {
		count -= 1
	}
	return title[:count]
}

// One page of a tab
Entry :: struct {
	address: Address, // with a fragment
	key:     Key, // what came from there
	scroll:  [2]int,
	post:    bool, // the answer to a form: it has no address of its own
	source:  bool, // its bytes are shown as text
	serial:  u32, // no two have the same
	reading: u32, // those of one page that was read once have the same, so it can go from one to the other as it is
	pushed:  bool, // a script made up the address, so what came from there is something else
}

Tab :: struct {
	entries:     [ENTRIES_MOST]Entry,
	count, at:   int,
	title:       [TITLE_BYTES]u8,
	title_count: int,
	icon:        u64, // the name of it, see icons.odin
	serial:      u32, // no two have the same, for what sites keep in it
	pending:     Key, // what is on its way
	pending_to:  int, // the entry that it is for, or -1 for a new one
	address:     Address, // of that
	referer:     Address,
	reader:      bool,
	wrong:       [160]u8,
	wrong_count: int,
}

g_tabs: [^]Tab
g_tab_count: int
g_tab: int // the one in front
CLOSED_MOST :: 16 // our choice: tabs that can be opened again
@(private = "file")
g_closed: struct { // where they were: they go around, and the oldest one makes room
	addresses:   [CLOSED_MOST]Address,
	next, count: int,
}
@(private = "file")
g_entry_serial: u32
@(private = "file")
g_tab_serial: u32 // the first tab has 0

tabs_open :: proc "contextless" () {
	g_tabs = ([^]Tab)(ipc.memory_new(TABS_MOST * size_of(Tab)))
}

tab :: #force_inline proc "contextless" () -> ^Tab {
	return &g_tabs[g_tab]
}

entry :: proc "contextless" () -> ^Entry { // nil: the tab is empty yet
	t := tab()
	return &t.entries[t.at] if t.count > 0 else nil
}

// Where the page came from that is shown
page_address :: proc "contextless" () -> string {
	e := entry()
	if e == nil {
		return ""
	}
	if r := resource_of(e.key); r != nil && !e.pushed {
		return address_text(&r.url)
	}
	return without_fragment(address_text(&e.address))
}

is_shown :: proc "contextless" (index: int) -> bool {
	if e := entry(); e != nil && e.key.index == index && e.key.serial == g_resources[index].serial {
		return true
	}
	return sheet_uses(index) || scripts_use(index) || g_resources[index].call != 0
}

tab_referer :: proc "contextless" (k: Key) -> string {
	for &t in g_tabs[:g_tab_count] {
		if t.pending == k {
			return address_text(&t.referer)
		}
	}
	return ""
}

tab_wrong :: proc "contextless" (t: ^Tab, parts: ..string) {
	t.wrong_count = 0
	for part in parts {
		t.wrong_count += copy(t.wrong[t.wrong_count:], part)
	}
}

// Opens another tab to the right of the one in front, or of `after`, and goes there if `front`.
tab_new :: proc "contextless" (front := true, after := -1) -> (number: int, ok: bool) {
	if g_tab_count == TABS_MOST {
		note_set("There are 12 tabs already")
		return
	}
	number = min((after if after >= 0 else g_tab) + 1, g_tab_count)
	if front { // or else the page stays, with all that is still to come for it
		page_leave()
	}
	intrinsics.mem_copy(&g_tabs[number + 1], &g_tabs[number], (g_tab_count - number) * size_of(Tab))
	intrinsics.mem_zero(&g_tabs[number], size_of(Tab))
	g_tab_serial += 1
	g_tabs[number].serial = g_tab_serial
	g_tab_count += 1
	if front {
		g_tab = number
		page_show()
	} else if number <= g_tab {
		g_tab += 1
	}
	return number, true
}

// `is_kept`: it can be opened again.
tab_close :: proc "contextless" (number: int, is_kept := true) {
	is_front := number == g_tab
	if is_front { // or else the page stays as it is
		page_leave()
	}
	tab_drop(number, is_kept)
	if g_tab_count == 0 {
		leave()
	}
	if is_front {
		page_show()
	}
}

// Takes a tab out of the row. If it was in front, the page of the next one is yet to be shown.
@(private = "file")
tab_drop :: proc "contextless" (number: int, is_kept := true) {
	if is_kept {
		closed_keep(&g_tabs[number])
	}
	if k := g_tabs[number].pending; resource_of(k) != nil {
		resource_stop(k.index)
	}
	sessions_forget(g_tabs[number].serial)
	g_tab_count -= 1
	intrinsics.mem_copy(&g_tabs[number], &g_tabs[number + 1], (g_tab_count - number) * size_of(Tab))
	if number < g_tab || g_tab == g_tab_count {
		g_tab = max(g_tab - 1, 0)
	}
}

tab_close_others :: proc "contextless" (number: int) {
	tab_show(number)
	for i := g_tab_count - 1; i >= 0; i -= 1 {
		if i != g_tab {
			tab_drop(i)
		}
	}
}

// Opens a tab beside another with the same pages to go back to, and goes there.
tab_duplicate :: proc "contextless" (number: int) {
	scroll_keep()
	at, ok := tab_new(front = false, after = number)
	if !ok {
		return
	}
	from, t := &g_tabs[at - 1], &g_tabs[at]
	serial := t.serial
	intrinsics.mem_copy(t, from, size_of(Tab))
	t.serial = serial
	t.pending = {}
	for &e in t.entries[:t.count] { // what is typed into a form there is its own
		g_entry_serial += 1
		e.serial = g_entry_serial
	}
	if r := resource_of(from.pending); r != nil && !r.post { // a form is not sent twice
		address, referer := from.address, from.referer
		navigate(at, address_text(&address), address_text(&referer), to = from.pending_to, unkept = r.unkept)
	}
	tab_show(at)
}

// Moves a tab to a window of its own. It only goes from here once that window is there.
tab_detach :: proc "contextless" (number: int) {
	if g_tab_count < 2 {
		return
	}
	t := &g_tabs[number]
	address, post, unkept := START, false, false
	if r := resource_of(t.pending); r != nil {
		address, post, unkept = address_text(&t.address), r.post, r.unkept
	} else if t.count > 0 {
		e := &t.entries[t.at]
		kept := resource_of(e.key)
		address, post, unkept = address_text(&e.address), e.post, kept != nil && kept.unkept
	}
	if post {
		note_set("This page is the answer to a form, so it cannot move to another window")
		return
	}
	if strings.starts_fold(address, SOURCE) {
		address = address[len(SOURCE):]
	}
	if window_new(address, unkept) {
		typing_leave()
		tab_close(number, is_kept = false)
	}
}

@(private = "file")
closed_keep :: proc "contextless" (t: ^Tab) {
	address := address_text(&t.entries[t.at].address if t.count > 0 else &t.address)
	if strings.starts_fold(address, SOURCE) {
		address = address[len(SOURCE):]
	}
	if address == "" || address == START {
		return
	}
	c := &g_closed
	address_set(&c.addresses[c.next], address)
	c.next, c.count = (c.next + 1) % CLOSED_MOST, min(c.count + 1, CLOSED_MOST)
}

// Opens the page again that was in the last tab that was closed.
tab_reopen :: proc "contextless" () {
	c := &g_closed
	if c.count == 0 {
		note_set("There is no closed tab to open again")
		return
	}
	if g_tab_count == TABS_MOST {
		note_set("There are 12 tabs already")
		return
	}
	c.next, c.count = (c.next + CLOSED_MOST - 1) % CLOSED_MOST, c.count - 1
	g_keys = .Page
	address_go(address_text(&c.addresses[c.next]), "", new_tab = true, front = true)
}

// Moves a tab by one place, or not if it is at the end. The one in front stays that, wherever it is then.
tab_move :: proc "contextless" (number, by: int) {
	to := number + by
	if to < 0 || to >= g_tab_count {
		return
	}
	#assert(size_of(Tab) % 8 == 0) // word by word, as two of them are too much for the stack
	a, b := ([^]u64)(&g_tabs[number]), ([^]u64)(&g_tabs[to])
	for i in 0 ..< size_of(Tab) / 8 {
		a[i], b[i] = b[i], a[i]
	}
	g_tab = to if g_tab == number else number if g_tab == to else g_tab
}

tab_move_to :: proc "contextless" (number, to: int) {
	by := 1 if to > number else -1
	for at := number; at != to; at += by {
		tab_move(at, by)
	}
}

tab_show :: proc "contextless" (number: int) {
	if number != g_tab {
		typing_leave()
		page_leave()
		g_tab = number
		page_show()
	}
}

@(private = "file")
entry_add :: proc "contextless" (t: ^Tab, address: string, k: Key, post := false) {
	if t.count > 0 {
		t.at += 1
	}
	if t.at == ENTRIES_MOST {
		intrinsics.mem_copy(&t.entries[0], &t.entries[1], (ENTRIES_MOST - 1) * size_of(Entry))
		t.at -= 1
	}
	t.count = t.at + 1
	e := &t.entries[t.at]
	g_entry_serial += 1
	e.key, e.scroll, e.post, e.source, e.serial = k, {}, post, false, g_entry_serial
	e.reading, e.pushed = 0, false
	address_set(&e.address, address)
}

// Another place of the page on show, which goes on as it is.
@(private = "file")
entry_add_place :: proc "contextless" (t: ^Tab, address: string) {
	was := t.entries[t.at]
	entry_add(t, address, was.key, was.post)
	e := &t.entries[t.at]
	e.reading, e.pushed = was.reading, was.pushed
	forms_follow(was.serial, e.serial)
}

// The page of a script gets another address. One that the user has not touched adds nothing to go back to, or it could
// keep the user from leaving.
place_move :: proc "contextless" (address: string, push: bool) -> (serial: u32) {
	t, e := tab(), entry()
	if push && g_scripts.touched {
		scroll_keep()
		entry_add_place(t, address)
		e = entry()
	} else {
		address_set(&e.address, address)
	}
	r := resource_of(e.key)
	e.pushed = r == nil || without_fragment(address) != address_text(&r.url)
	e.post &&= !e.pushed
	base_take()
	g_view_due = true
	return e.serial
}

// So that nothing takes its entry for one of the page that was there before.
reading_begin :: proc "contextless" (e: ^Entry) {
	g_entry_serial += 1
	e.reading = g_entry_serial
}

// Shows the file that this program was started with. In a tab behind this one it is read once that is looked at.
local_open :: proc "contextless" (new_tab := false) -> (number: int, ok: bool) {
	if new_tab {
		if number, ok = tab_new(front = false); ok {
			t := &g_tabs[number]
			entry_add(t, LOCAL, {})
			t.title_count = copy(t.title[:], string(g_local.root[:g_local.root_count]))
		}
		return
	}
	page_leave()
	entry_add(tab(), LOCAL, {})
	page_show()
	return g_tab, true
}

// What a person types: an address, or words to look for.
address_typed :: proc "contextless" (typed: string) {
	text := typed
	for text != "" && text[0] == ' ' {
		text = text[1:]
	}
	for text != "" && text[len(text) - 1] == ' ' {
		text = text[:len(text) - 1]
	}
	if text == "" || text == "?" {
		return
	}
	a: Address
	names := [Drawer]string{.Bookmarks = "about:bookmarks", .History = "about:history", .Downloads = "about:downloads", .Keys = "about:keys"}
	for name, kind in names {
		if strings.equal_fold(text, name) {
			drawer_flip(kind)
			return
		}
	}
	switch {
	case is_web(text), strings.starts_fold(text, "about:"): address_set(&a, text)
	case text[0] == '?' || strings.contains_byte(text, ' '):
		// The only site that this program knows by itself, and only for what is plainly not an address
		address_set(&a, "https://html.duckduckgo.com/html/?q=")
		for c in transmute([]u8)(text[1:] if text[0] == '?' else text) {
			part: [3]u8 = {'%', hex.digit(c >> 4, true), hex.digit(c, true)}
			a.count += copy(a.bytes[a.count:], part[:] if c != ' ' else transmute([]u8)string("+"))
		}
	case:
		secure := true
		address_set(&a, "http://", text)
		whole := a
		plain, _ := url.resolve(whole.bytes[:], "", address_text(&a))
		if at, ok := url.parse(plain); ok { // a machine nearby seldom has a certificate
			secure = at.port == 80 && !is_number(at.host) && !strings.equal_fold(at.host, "localhost")
		}
		address_set(&a, "https://" if secure else "http://", text)
	}
	whole: Address
	if is_web(address_text(&a)) { // A name in any language becomes the one that all else here goes by.
		if plain, fits := url.resolve(whole.bytes[:], "", address_text(&a)); fits {
			whole.count = len(plain)
			a = whole
		}
	}
	navigate(g_tab, address_text(&a), "")
}

@(private = "file")
is_number :: proc "contextless" (host: string) -> bool {
	for c in transmute([]u8)host {
		if (c < '0' || c > '9') && c != '.' {
			return false
		}
	}
	return true
}

/*
Shows what the server sent for this page as it came, or goes back from there. Only while it is still in memory: asking
for it again could bring something else.
*/
source_flip :: proc "contextless" () {
	e := entry()
	if e == nil {
		return
	}
	if e.source {
		history_go(-1)
		return
	}
	r := resource_of(e.key)
	if r == nil || r.type == .Picture {
		note_set("There is no source of this page")
		return
	}
	address: Address
	address_set(&address, SOURCE, without_fragment(address_text(&e.address)))
	k, post := e.key, e.post
	page_leave()
	entry_add(tab(), address_text(&address), k, post)
	entry().source = true
	page_show()
}

// Sends a tab somewhere. `referer` is the page that it was asked from, or "" for the user. `to`: an entry that is there
// already, or -1. `unkept`: it does not get into the history.
navigate :: proc "contextless" (number: int, address, referer: string, post := false, to := -1, unkept := false) {
	t := &g_tabs[number]
	t.wrong_count = 0
	if resource_of(t.pending) != nil {
		resource_stop(t.pending.index)
	}
	t.pending = {}
	a: Address
	if !address_set(&a, address) {
		tab_wrong(t, "That address is too long")
		return
	}
	target := address_text(&a)
	if strings.starts_fold(target, "about:") { // only from us or from who types it: address_from takes no such link
		if to < 0 {
			if number == g_tab {
				page_leave()
			}
			entry_add(t, target, {})
		}
		if number == g_tab {
			page_show()
		}
		return
	}
	if !is_web(target) {
		tab_wrong(t, "That kind of address does not work here: ", target)
		return
	}
	if fault := url.address_fault(target); fault != .None {
		tab_wrong(t, url.fault_texts[fault])
		return
	}
	if !post && to < 0 && t.count > 0 && len(without_fragment(target)) < len(target) { // a place on the same page
		e := &t.entries[t.at]
		r := resource_of(e.key)
		if without_fragment(target) == without_fragment(address_text(&e.address)) || r != nil && !e.pushed && without_fragment(target) == address_text(&r.url) {
			if number == g_tab {
				scroll_keep()
			}
			entry_add_place(t, target)
			if number == g_tab {
				fragment_go()
				scripts_moved()
			}
			return
		}
	}
	k, ok := resource_new(target, part = false)
	if !ok {
		tab_wrong(t, "There is no room for it")
		return
	}
	g_resources[k.index].post = post
	g_resources[k.index].unkept = post || unkept
	if post {
		g_post_key = k
	}
	t.pending, t.pending_to = k, to
	t.address = a
	address_set(&t.referer, referer)
}

// A new one from the same place. What belongs to it may still be in memory, unless `whole`.
reload :: proc "contextless" (whole := false) {
	e := entry()
	if e == nil {
		return
	}
	if e.post {
		note_set("This page is the answer to a form. Send that again instead")
		return
	}
	if e.source {
		note_set("Go back with Ctrl+U, and load the page again there")
		return
	}
	if address_text(&e.address) == LOCAL {
		scroll_keep()
		page_show()
		return
	}
	parts_forget(all = whole)
	navigate(g_tab, address_text(&e.address), "", to = tab().at)
}

// Back or on, by so many pages.
history_go :: proc "contextless" (by: int) {
	t := tab()
	to := t.at + by
	if t.count == 0 || to < 0 || to >= t.count {
		return
	}
	from, e := entry(), &t.entries[to]
	stays := e != from && e.reading != 0 && e.reading == from.reading
	if stays {
		scroll_keep()
		forms_follow(from.serial, e.serial)
	} else {
		page_leave()
	}
	if resource_of(t.pending) != nil {
		resource_stop(t.pending.index)
	}
	t.pending = {}
	t.at = to
	if !stays {
		page_show()
		return
	}
	base_take()
	if g_scripts.dom == nil || !g_scripts.dom.scroll_is_mine {
		scroll_to(e.scroll)
	}
	g_view_due = true
	scripts_moved()
}

// Something that was asked for is there, or never will be.
arrived :: proc "contextless" (index: int) {
	r := &g_resources[index]
	k := Key{index, r.serial}
	if r.part {
		part_arrived(k)
		return
	}
	for &t, number in g_tabs[:g_tab_count] {
		if t.pending != k {
			continue
		}
		t.pending = {}
		if r.state == .Failed {
			tab_wrong(&t, string(r.wrong[:r.wrong_count]))
			if t.count == 0 { // so that it can be tried again
				entry_add(&t, address_text(&t.address), {}, r.post)
				if number == g_tab {
					page_show()
				}
			}
			return
		}
		if number == g_tab {
			page_leave()
		}
		// The fragment of what was asked for stays. https://www.rfc-editor.org/rfc/rfc9110.html#section-10.2.2
		whole: Address
		asked := address_text(&t.address)
		address_set(&whole, address_text(&r.url), asked[len(without_fragment(asked)):])
		is_again := t.pending_to >= 0 && t.pending_to < t.count
		if is_again {
			e := &t.entries[t.pending_to]
			e.key, e.address, e.pushed = k, whole, false
		} else {
			entry_add(&t, address_text(&whole), k, r.post)
		}
		visited_add(address_text(&r.asked))
		visited_add(address_text(&r.url))
		title_guess(&t, r)
		if !r.unkept && r.status < 400 && visit_add(address_text(&whole), string(t.title[:t.title_count]), ipc.now_unix(), is_again) {
			history_touch()
		}
		if number == g_tab {
			page_show()
		}
		return
	}
}

// For a tab behind the others: its title without a tree of the page.
@(private = "file")
title_guess :: proc "contextless" (t: ^Tab, r: ^Resource) {
	t.title_count = copy(t.title[:], address_text(&r.url))
	data := string(resource_bytes(r))
	data = data[:min(len(data), 32 * 1024)]
	from := strings.find_fold(data, "<title>")
	if from < 0 {
		return
	}
	rest := data[from + 7:]
	end := strings.find_fold(rest, "</title>")
	if end > 0 {
		t.title_count = 0
		for c in transmute([]u8)rest[:end] {
			if t.title_count < len(t.title) && (c > ' ' || t.title_count > 0 && t.title[t.title_count - 1] != ' ') {
				t.title[t.title_count] = max(c, ' ')
				t.title_count += 1
			}
		}
	}
}

// -- Where the user was, for the color of links --

VISITED_MOST :: 4096 // our choice
@(private = "file")
g_visited: [VISITED_MOST]u64
@(private = "file")
g_visited_count: int

address_hash :: proc "contextless" (text: string, start := u64(0xCBF2_9CE4_8422_2325)) -> (h: u64) { // FNV-1a
	h = start
	for c in transmute([]u8)text {
		h = (h ~ u64(c)) * 0x100_0000_01B3
	}
	return max(h, 1)
}

// Only the links to that page look new again.
visited_remove :: proc "contextless" (hash: u64) {
	for &other in g_visited {
		other = 0 if other == hash else other
	}
}

visited_clear :: proc "contextless" () {
	g_visited, g_visited_count = {}, 0
}

visited_add :: proc "contextless" (address: string) {
	if !is_visited(address) {
		g_visited[g_visited_count % VISITED_MOST] = address_hash(without_fragment(address))
		g_visited_count += 1
	}
}

is_visited :: proc "contextless" (address: string) -> bool {
	h := address_hash(without_fragment(address))
	for other in g_visited[:min(g_visited_count, VISITED_MOST)] {
		if other == h {
			return true
		}
	}
	return false
}

// -- From what came to what is shown --

/*
Saves what the server sent for this page, as it came and without its pictures, by the rule for all other files. A page is
called after its title, as the end of an address seldom says much.
*/
page_save :: proc "contextless" () {
	e := entry()
	r := resource_of(e.key) if e != nil else nil
	if r == nil {
		note_set("This page came from browse itself, so there is nothing to save")
		return
	}
	how: [160]u8
	count := 0
	ending := ""
	#partial switch viewer.type_found(r.type, resource_bytes(r)) {
	case .Html: ending = ".html"
	case .Xml:  ending = ".xml"
	case .Text, .Script: // its address has one, or else this says which program is for it
		ending = ".txt" if !strings.contains_byte(last_name(address_text(&r.url)), '.') else ""
	}
	if ending != "" {
		title: [80]u8
		length := 0
		if ending == ".txt" {
			length = copy(title[:], last_name(address_text(&r.url)))
		} else if !e.source {
			length = title_clean(title[:], string(tab().title[:tab().title_count]))
		}
		if length == 0 || is_web(string(title[:length])) {
			length = copy(title[:], host_of(address_text(&r.url)))
		}
		for &c in title[:length] { // these have a meaning for name_make
			c = '_' if strings.contains_byte("\"%/;\\", c) else c
		}
		count = copy(how[:], "filename=\"")
		count += copy(how[count:], title[:length])
		count += copy(how[count:], ending)
		count += copy(how[count:], "\"")
	}
	address := address_text(&r.url)
	path: [ipc.PATH_BYTES_MOST + 8]u8
	if address == LOCAL && g_local != nil {
		address = app.folder_path(g_local, path[:])
	}
	if wrong := save_begin(e.key, string(how[:count]), address, r.count); wrong != "" {
		note_set(wrong)
		return
	}
	save_put(resource_bytes(r)) // what goes wrong comes out at the end
	save_end("")
}

@(private = "file")
host_of :: proc "contextless" (address: string) -> string {
	plain := address_plain(address)
	for i in 0 ..< len(plain) {
		if plain[i] == '/' || plain[i] == '?' {
			return plain[:i]
		}
	}
	return plain
}

// What comes behind the last slash of an address and before its query, if there is anything
last_name :: proc "contextless" (address: string) -> string {
	plain := address_plain(address)
	start, end := len(plain), len(plain)
	for i in 0 ..< len(plain) {
		if plain[i] == '/' {
			start = i + 1
		} else if plain[i] == '?' {
			end = i
			break
		}
	}
	return plain[start:end] if start < end else ""
}

// The bytes of a page as HTML, whatever it is. They are in g_flat. `is_site`: it may be asked whether its scripts run, which
// nothing that is made here ever is.
page_bytes :: proc "contextless" (e: ^Entry) -> (data: []u8, said: charset.Encoding, is_site: bool) {
	r := resource_of(e.key)
	if r == nil {
		w := Text_Writer{into = g_flat}
		own_page(&w, address_text(&e.address), e.post)
		return g_flat[:w.count], .Utf8, false
	}
	address := address_text(&r.url)
	read :: proc "contextless" (r: rawptr, at: int) -> []u8 {return resource_bytes((^Resource)(r), at)}
	return viewer.page_of({r.type, r.charset, address, r.count, e.source, is_web(address), read, r}, g_flat)
}