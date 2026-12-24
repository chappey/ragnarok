package browse

import "lib:fmt"
import "lib:ipc"
import lib_time "lib:time"

/*
The pages that come from here: about:start, about:bookmarks, about:history, about:downloads, and what is said in place of
a page. Titles, addresses and names of files are the words of others, so all of them go through put_html.
*/

START     :: "about:start"
BOOKMARKS :: "about:bookmarks"
REMOVE    :: "about:remove/" // and the number of a bookmark. Only a link on our own pages
HISTORY   :: "about:history" // with ?q=words&from=number, or ?clear
DOWNLOADS :: "about:downloads"
SOURCE    :: "view-source:" // and the address of a page
@(private = "file")
FORGET    :: "about:forget/" // and the hash of an address, or all. These, like REMOVE, only work as links here
@(private = "file")
OPEN      :: "about:open/" // and the number of a file
@(private = "file")
CANCEL    :: "about:cancel" // what is being saved
@(private = "file")
ROWS_MOST :: 200 // our choice: visits on one page
LOCAL     :: "file:" // the page from the disk. Only our own pages can lead there

Text_Writer :: struct {
	into:  []u8,
	count: int,
}

put :: proc "contextless" (w: ^Text_Writer, texts: ..string) {
	for text in texts {
		w.count += copy(w.into[w.count:], text)
	}
}

// Text that means nothing else, also in an attribute with double quotes
put_html :: proc "contextless" (w: ^Text_Writer, text: string) {
	from := 0
	for c, i in transmute([]u8)text {
		name := "&amp;" if c == '&' else "&lt;" if c == '<' else "&quot;" if c == '"' else ""
		if name != "" {
			put(w, text[from:i], name)
			from = i + 1
		}
	}
	put(w, text[from:])
}

@(private = "file")
LINKS :: `<p><a href="about:start">Start</a> &nbsp; <a href="about:bookmarks">Bookmarks</a> &nbsp; <a href="about:history">History</a> &nbsp; <a href="about:downloads">Downloads</a>`

@(private = "file")
LOOK :: `<style>body{max-width:42em;margin:2em auto;padding:0 1em;line-height:1.5;color:#222}h1{font-size:1.6em}h2{font-size:1.1em;
margin-top:1.8em}a{color:#1a5fb4;text-decoration:none}a:hover{text-decoration:underline}li{margin:.35em 0}ul{list-style:none;padding:0}small{color:#777}.x{color:#b3261e;font-size:.85em;margin-left:.6em}
td{padding:.1em 1.2em .1em 0;vertical-align:top}kbd{background:#eee;padding:.1em .4em}li img{vertical-align:middle;margin-right:.5em}</style>`

@(private = "file")
KEYS_TABLE :: `<h2>Keys</h2><table>
<tr><td><kbd>Ctrl+L</kbd> <kbd>o</kbd><td>Type an address, or words to look for
<tr><td><kbd>f</kbd> <kbd>F</kbd><td>Letters to follow a link, here or in a new tab
<tr><td><kbd>Ctrl+T</kbd> <kbd>Ctrl+W</kbd><td>Open or close a tab
<tr><td><kbd>Ctrl+Tab</kbd><td>The next tab
<tr><td><kbd>Alt+Left</kbd> <kbd>Alt+Right</kbd><td>Back and on
<tr><td><kbd>j</kbd> <kbd>k</kbd> <kbd>Space</kbd><td>Move down and up
<tr><td><kbd>g</kbd> <kbd>G</kbd><td>Start and end
<tr><td><kbd>/</kbd> <kbd>n</kbd> <kbd>N</kbd><td>Find in the page
<tr><td><kbd>+</kbd> <kbd>-</kbd> <kbd>0</kbd><td>Larger, smaller, as it was
<tr><td><kbd>R</kbd><td>Only the text, to read
<tr><td><kbd>r</kbd> <kbd>Esc</kbd><td>Load again, or stop
<tr><td><kbd>Ctrl+D</kbd> <kbd>Ctrl+B</kbd><td>Keep this page, show those kept
<tr><td><kbd>Ctrl+Shift+B</kbd><td>Show or hide the bar with those kept
<tr><td><kbd>Ctrl+H</kbd> <kbd>Ctrl+J</kbd><td>Where you were, and what was saved
<tr><td><kbd>Ctrl+S</kbd> <kbd>Ctrl+U</kbd><td>Save this page, or show its source
<tr><td><kbd>y</kbd><td>Copy the address of the link or page
<tr><td><kbd>Tab</kbd><td>The next field of a form
<tr><td><kbd>x</kbd><td>Open the last file that was saved
</table>`

own_page :: proc "contextless" (w: ^Text_Writer, address: string, post: bool) {
	put(w, "<!DOCTYPE html>")
	if address == BOOKMARKS || address == START || address == "" {
		put(w, "<title>", "Bookmarks" if address == BOOKMARKS else "New tab", "</title>", LOOK, "<h1>", "Bookmarks" if address == BOOKMARKS else "browse", "</h1>", LINKS)
		if g_bookmark_count > 0 {
			put(w, "<ul>")
			path: [ipc.PATH_BYTES_MOST + 8]u8
			digits: [20]u8
			for &b, i in g_bookmarks[:g_bookmark_count] {
				put(w, "<li>")
				if icon, ok := icon_number(address_text(&b.address)); ok {
					put(w, "<img src=\"", ICON_LINK, fmt.format_u64(&digits, u64(icon)), "\" width=16 height=16>")
				}
				put(w, "<a href=\"")
				put_html(w, address_text(&b.address))
				put(w, "\">")
				put_html(w, string(b.title[:b.title_count]) if b.title_count > 0 else bookmark_address(&b, path[:]))
				put(w, "</a> <small>")
				put_html(w, bookmark_address(&b, path[:]))
				put(w, "</small>")
				if address == BOOKMARKS {
					put(w, " <a class=x href=\"", REMOVE, fmt.format_u64(&digits, u64(i)), "\">remove</a>")
				}
			}
			put(w, "</ul>")
		} else {
			put(w, "<p>There are no bookmarks yet. <kbd>Ctrl+D</kbd> keeps the page that is shown.")
		}
		if address != BOOKMARKS {
			put(w, KEYS_TABLE)
		}
		return
	}
	if address == DOWNLOADS {
		downloads_page(w)
		return
	}
	if address == HISTORY || len(address) > len(HISTORY) && address[:len(HISTORY) + 1] == HISTORY + "?" {
		history_page(w, address[len(HISTORY):])
		return
	}
	if fmt.starts_fold(address, "about:") {
		put(w, "<title>Nothing</title>", LOOK, "<h1>There is no such page</h1>", LINKS)
		return
	}
	if fmt.starts_fold(address, SOURCE) && !post {
		put(w, "<title>Not there any more</title>", LOOK, "<h1>This source is not there any more</h1><p>Go back to the page, and press Ctrl+U there.")
		return
	}
	t := tab()
	if post {
		put(w, "<title>Not there any more</title>", LOOK, "<h1>This page is not there any more</h1><p>It was the answer to a form. Go back, and send that again if you want to.")
		return
	}
	put(w, "<title>")
	put_html(w, address)
	put(w, "</title>", LOOK)
	if t.wrong_count > 0 {
		put(w, "<h1>This page cannot be shown</h1><p>")
		put_html(w, string(t.wrong[:t.wrong_count]))
		put(w, "<p>")
		put_html(w, address)
		put(w, "<p><kbd>r</kbd> tries it again.")
	}
}

// -- Where the user was --

// An address or a title in no more than one line
@(private = "file")
put_cut :: proc "contextless" (w: ^Text_Writer, text: string, most: int) {
	end := min(len(text), most)
	for end > 0 && end < len(text) && text[end] & 0xC0 == 0x80 {
		end -= 1
	}
	put_html(w, text[:end])
	put(w, "…" if end < len(text) else "")
}

// A value from the query of an address, as a form writes it. https://url.spec.whatwg.org/#urlencoded-parsing
@(private = "file")
query_value :: proc "contextless" (query, name: string, into: []u8) -> string {
	for at := 1; at < len(query); {
		end := at
		for end < len(query) && query[end] != '&' {
			end += 1
		}
		pair := query[at:end]
		at = end + 1
		if len(pair) <= len(name) || pair[:len(name)] != name || pair[len(name)] != '=' {
			continue
		}
		count := 0
		value := pair[len(name) + 1:]
		for i := 0; i < len(value) && count < len(into); i += 1 {
			c := value[i] if value[i] != '+' else ' '
			if c == '%' && i + 2 < len(value) {
				if high, low := fmt.hex_digit(value[i + 1]), fmt.hex_digit(value[i + 2]); high < 16 && low < 16 {
					c = high << 4 | low
					i += 2
				}
			}
			into[count] = c
			count += 1
		}
		return string(into[:count])
	}
	return ""
}

@(private = "file")
put_number :: proc "contextless" (w: ^Text_Writer, value: u64, least := 1) {
	digits: [20]u8
	text := fmt.format_u64(&digits, value)
	for _ in len(text) ..< least {
		put(w, "0")
	}
	put(w, text)
}

@(private = "file")
put_time :: proc "contextless" (w: ^Text_Writer, date: [6]u32, hour_24: bool) {
	hour := date[3] if hour_24 else (date[3] + 11) % 12 + 1
	put_number(w, u64(hour), 2 if hour_24 else 1)
	put(w, ":")
	put_number(w, u64(date[4]), 2)
	put(w, "" if hour_24 else " am" if date[3] < 12 else " pm")
}

@(private = "file")
put_day :: proc "contextless" (w: ^Text_Writer, date, today: [6]u32) {
	days := [7]string{"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"}
	months := [12]string{"January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"}
	start_of :: proc "contextless" (d: [6]u32) -> i64 {
		return lib_time.unix_from_date(d[0], d[1], d[2])
	}
	switch start_of(today) - start_of(date) {
	case 0:            put(w, "Today, ")
	case lib_time.DAY: put(w, "Yesterday, ")
	}
	put(w, days[lib_time.weekday(date[0], date[1], date[2]) % 7], ", ")
	put_number(w, u64(date[2]))
	put(w, " ", months[clamp(int(date[1]) - 1, 0, 11)], " ")
	put_number(w, u64(date[0]))
}

@(private = "file")
history_page :: proc "contextless" (w: ^Text_Writer, query: string) {
	put(w, "<title>History</title>", LOOK, "<h1>History</h1>", LINKS)
	if query == "?clear" {
		put(w, "<p>This forgets ")
		put_number(w, u64(g_visit_count))
		put(w, " pages, and the zoom of each site. Bookmarks, cookies and files in downloads/ stay.<p><a class=x href=\"", FORGET, "all\">Forget all of it</a> &nbsp; <a href=\"", HISTORY, "\">Keep it</a>")
		return
	}
	typed: [128]u8
	search := query_value(query, "q", typed[:])
	from_text: [20]u8
	from, _ := fmt.parse_u64(query_value(query, "from", from_text[:]))
	put(w, "<form action=\"", HISTORY, "\"><input name=q size=30 placeholder=\"Words in a title or an address\" value=\"")
	put_html(w, search)
	put(w, "\"> <input type=submit value=Search></form>")
	if g_visit_count == 0 {
		put(w, "<p>No page is known.")
	} else {
		put(w, "<p><a class=x style=\"margin:0\" href=\"", HISTORY, "?clear\">Clear all</a>")
	}
	if !history_lasts() {
		put(w, "<p><small>This window was not given the file for it, so it forgets all of this at its end.</small>")
	}
	words := words_of(search)
	preferences := ipc.window_preferences()
	offset := int(clamp(preferences.utc_offset_min, -24 * 60, 24 * 60))
	today := lib_time.date_with_offset(ipc.now_unix(), offset)
	day: [3]u32
	fits, shown := u64(0), 0
	for &v in g_visits[:g_visit_count] {
		if words.count > 0 && match_quality(&words, visit_address(&v), visit_title(&v), loosely = false) == 0 {
			continue
		}
		fits += 1
		if fits <= from {
			continue
		}
		if shown == ROWS_MOST { // there is one more
			put(w, "</ul><p><a href=\"", HISTORY, "?from=")
			put_number(w, fits - 1)
			if search != "" {
				put(w, "&amp;q=")
				hex := "0123456789ABCDEF"
				for c in transmute([]u8)search {
					part := [3]u8{'%', hex[c >> 4], hex[c & 15]}
					put(w, string(part[:]))
				}
			}
			put(w, "\">Older ones</a>")
			return
		}
		date := lib_time.date_with_offset(v.last, offset)
		if shown == 0 || day != ([3]u32{date[0], date[1], date[2]}) {
			day = {date[0], date[1], date[2]}
			put(w, "</ul>" if shown > 0 else "", "<h2>")
			put_day(w, date, today)
			put(w, "</h2><ul>")
		}
		shown += 1
		put(w, "<li><small>")
		put_time(w, date, bool(preferences.hour_24))
		put(w, "</small> &nbsp; ")
		if icon, ok := icon_number(visit_address(&v)); ok {
			put(w, "<img src=\"", ICON_LINK)
			put_number(w, u64(icon))
			put(w, "\" width=16 height=16>")
		}
		put(w, "<a href=\"")
		put_html(w, visit_address(&v))
		put(w, "\">")
		if v.title_count > 0 {
			put_html(w, visit_title(&v))
			put(w, "</a> <small>")
			put_cut(w, address_plain(visit_address(&v)), 60)
			put(w, "</small>")
		} else {
			put_cut(w, address_plain(visit_address(&v)), 90)
			put(w, "</a>")
		}
		put(w, " <a class=x href=\"", FORGET)
		put_number(w, v.hash)
		put(w, "\">remove</a>")
	}
	put(w, "</ul>" if shown > 0 else "<p>Nothing fits." if g_visit_count > 0 else "")
}

// -- What was saved --

@(private = "file")
put_size :: proc "contextless" (w: ^Text_Writer, bytes: u64) {
	switch {
	case bytes < 1024: put_number(w, bytes)
	case bytes < 1 << 20:
		put_number(w, bytes >> 10)
		put(w, " Ki")
	case:
		put_number(w, bytes >> 20)
		put(w, ".")
		put_number(w, (bytes >> 10 & 1023) * 10 / 1024)
		put(w, " Mi")
	}
	put(w, "B" if bytes >= 1024 else " bytes")
}

@(private = "file")
downloads_page :: proc "contextless" (w: ^Text_Writer) {
	put(w, "<title>Downloads</title>", LOOK, "<h1>Downloads</h1>", LINKS)
	if g_saves == nil {
		put(w, "<p>Saving files needs browse to be opened with Super+R.")
		return
	}
	if g_saving.is_on {
		put(w, "<h2>On its way</h2><ul><li>")
		put_html(w, saving_name())
		put(w, " <small>")
		put_size(w, u64(max(g_saving.count, 0)))
		if g_saving.whole > 0 {
			put(w, " of ")
			put_size(w, u64(g_saving.whole))
		}
		put(w, "</small> <a class=x href=\"", CANCEL, "\">stop</a></ul>")
	}
	if g_loss_count > 0 {
		put(w, "<h2>Not saved</h2><ul>")
		for i in 0 ..< min(g_loss_count, LOSSES_MOST) {
			one := &g_losses[(g_loss_count - 1 - i) % LOSSES_MOST]
			put(w, "<li>")
			put_html(w, string(one.name[:one.name_count]))
			put(w, " <small>")
			put_html(w, string(one.why[:one.why_count]))
			put(w, "</small>")
		}
		put(w, "</ul>")
	}
	more, error := saves_list()
	put(w, "<h2>In ", SAVES_FOLDER, "/</h2>")
	if error != .None {
		put(w, "<p>It cannot be read: ", ipc.fs_error_text(error))
	} else if g_listed_count == 0 {
		put(w, "<p>There is nothing yet. What is no page, text or picture goes there, and <kbd>Ctrl+S</kbd> saves a page.")
	} else {
		preferences := ipc.window_preferences()
		put(w, "<ul>")
		for &f, i in g_listed[:g_listed_count] {
			put(w, "<li><a href=\"", OPEN)
			put_number(w, u64(i))
			put(w, "\">")
			put_html(w, string(f.name[:f.name_count]))
			put(w, "</a> <small>")
			put_size(w, f.size)
			if f.modified > 0 {
				date := lib_time.date_with_offset(f.modified, int(clamp(preferences.utc_offset_min, -24 * 60, 24 * 60)))
				put(w, " &nbsp; ")
				put_number(w, u64(date[0]))
				put(w, "-")
				put_number(w, u64(date[1]), 2)
				put(w, "-")
				put_number(w, u64(date[2]), 2)
				put(w, " ")
				put_time(w, date, bool(preferences.hour_24))
			}
			put(w, "</small>")
		}
		put(w, "</ul>", "<p><small>There are more, which <b>files</b> shows.</small>" if more else "")
	}
}

// What only links on our own pages can do. False if it is none of that.
own_link :: proc "contextless" (href: string, new_tab: bool) -> bool {
	is_that :: proc "contextless" (href, start: string) -> bool {
		return len(href) > len(start) && href[:len(start)] == start
	}
	switch {
	case href == FORGET + "all":
		history_forget_all()
		navigate(g_tab, HISTORY, "")
	case is_that(href, FORGET):
		if hash, ok := fmt.parse_u64(href[len(FORGET):]); ok {
			scroll_keep()
			history_forget(hash)
			page_show()
		}
	case is_that(href, OPEN):
		if number, ok := fmt.parse_u64(href[len(OPEN):]); ok && number < u64(g_listed_count) {
			f := &g_listed[number]
			file_open(string(f.name[:f.name_count]))
		}
	case href == CANCEL: save_cancel()
	case href == START, href == BOOKMARKS, href == DOWNLOADS, href == HISTORY, is_that(href, HISTORY + "?"):
		number, ok := g_tab, true
		if new_tab {
			number, ok = tab_new(front = false)
		}
		if ok {
			t := &g_tabs[number]
			t.title_count = copy(t.title[:], href) // until it is looked at
			navigate(number, href, "")
		}
	case: return false
	}
	return true
}

// All of what a page looks like if only its text matters
READER_SHEET :: `
body, article, main { display: block; max-width: 40em; margin: 0 auto; padding: 1.5em 1.2em 4em; font-size: 18px; line-height: 1.6; color: #222;
background: #fdfbf7 }
article article, main article, main main { padding: 0; margin: 0 0 2em; max-width: none }
nav, aside, header nav, footer, form, button, input, select, textarea, iframe, [role=navigation], [role=search], [aria-hidden=true],
.noprint, .vector-dropdown, .vector-page-toolbar, .navbox, .mw-editsection, .infobox-navbar { display: none }
a:link, a:visited { color: #1a5fb4; text-decoration: none }
h1, h2, h3, h4 { line-height: 1.25; margin: 1.4em 0 .5em }
h1 { font-size: 1.7em }
h2 { font-size: 1.35em }
h3 { font-size: 1.15em }
img { max-width: 100%; height: auto }
pre { background: #f0ede6; padding: .8em 1em; white-space: pre-wrap; line-height: 1.4 }
blockquote { margin: 1em 0; padding-left: 1em; border-left: 3px solid #d0ccc2; color: #555 }
table { font-size: .9em; border-collapse: collapse; margin: 1em 0; max-width: 100% }
td, th { padding: .3em .6em; border: 1px solid #ddd9cf; vertical-align: top; text-align: left }
hr { border: 0; border-top: 1px solid #d0ccc2; margin: 2em 0 }
li { margin: .25em 0 }
`
