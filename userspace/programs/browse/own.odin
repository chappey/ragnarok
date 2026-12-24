package browse

import "lib:fmt"
import "lib:ipc"

// The pages that come from here: about:start, about:bookmarks, and what is said in place of a page.

START     :: "about:start"
BOOKMARKS :: "about:bookmarks"
REMOVE    :: "about:remove/" // and the number of a bookmark. Only a link on our own pages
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
LOOK :: `<style>body{max-width:42em;margin:2em auto;padding:0 1em;line-height:1.5;color:#222}h1{font-size:1.6em}h2{font-size:1.1em;
margin-top:1.8em}a{color:#1a5fb4;text-decoration:none}li{margin:.35em 0}ul{list-style:none;padding:0}small{color:#777}.x{color:#b3261e;font-size:.85em;margin-left:.6em}
td{padding:.1em 1.2em .1em 0;vertical-align:top}kbd{background:#eee;padding:.1em .4em}li img{vertical-align:middle;margin-right:.5em}</style>`

@(private = "file")
KEYS_TABLE :: `<h2>Keys</h2><table>
<tr><td><kbd>Ctrl+L</kbd> <kbd>o</kbd><td>Type an address, or words to look for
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
<tr><td><kbd>y</kbd><td>Copy the address of the link or page
<tr><td><kbd>Tab</kbd><td>The next field of a form
<tr><td><kbd>x</kbd><td>Open the last file that was saved
</table>`

own_page :: proc "contextless" (w: ^Text_Writer, address: string, post: bool) {
	put(w, "<!DOCTYPE html>")
	if address == BOOKMARKS || address == START || address == "" {
		put(w, "<title>", "Bookmarks" if address == BOOKMARKS else "New tab", "</title>", LOOK, "<h1>", "Bookmarks" if address == BOOKMARKS else "browse", "</h1>")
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
	if fmt.starts_fold(address, "about:") {
		put(w, "<title>Nothing</title>", LOOK, "<h1>There is no such page</h1><p>There are about:start and about:bookmarks.")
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
