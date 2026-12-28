package browse

import "lib:fmt"
import "lib:ui/theme"
import "lib:web/viewer"

/*
The pages that come from here: the empty tab, whose document has nothing but a title, and what is said in place of a page.
Addresses are the words of others, so all of them go through put_html. Everything else of ours is no page, see drawer.odin.
*/

START  :: "about:start"
MEMORY :: "about:memory"
SOURCE :: "view-source:" // and the address of a page
LOCAL  :: "file:" // the page from the disk

Text_Writer :: viewer.Writer
put :: viewer.put
put_html :: viewer.put_html

@(private = "file")
put_color :: proc "contextless" (w: ^Text_Writer, color: u32) {
	hex := "0123456789ABCDEF"
	text: [6]u8
	for &c, i in text {
		c = hex[color >> uint(20 - 4 * i) & 15]
	}
	put(w, "#", string(text[:]))
}

// The colors of the window as CSS variables, for ipc.WELCOME_FILE only: a site must not learn the theme.
put_theme :: proc "contextless" (w: ^Text_Writer) {
	colors := [?]struct {
		name:  string,
		color: u32,
	} {
		{"bg", theme.BG}, {"surface", theme.SURFACE}, {"hover", theme.HOVER}, {"line", theme.LINE},
		{"fg", theme.FG}, {"fg-hi", theme.FG_HI}, {"muted", theme.MUTED_HI},
		{"accent", theme.ACCENT}, {"on-accent", theme.ON_ACCENT}, {"ok", theme.OK}, {"warn", theme.WARN}, {"err", theme.ERR},
		{"code-keyword", theme.CODE_KEYWORD}, {"code-string", theme.CODE_STRING}, {"code-number", theme.CODE_NUMBER},
	}
	put(w, "<style>:root{")
	for c in colors {
		put(w, "--", c.name, ":")
		put_color(w, c.color)
		put(w, ";")
	}
	put(w, "}</style>")
}

// In the colors of the window, so that nobody takes it for a page of the web
@(private = "file")
put_look :: proc "contextless" (w: ^Text_Writer) {
	put(w, "<style>body{max-width:40em;margin:4em auto;padding:0 1em;line-height:1.5;background:")
	put_color(w, theme.BG)
	put(w, ";color:")
	put_color(w, theme.FG)
	put(w, "}h1{font-size:1.5em;color:")
	put_color(w, theme.FG_HI)
	put(w, "}kbd{padding:.1em .4em;background:")
	put_color(w, theme.HOVER)
	put(w, "}</style>")
}

own_page :: proc "contextless" (w: ^Text_Writer, address: string, post: bool) {
	put(w, "<!DOCTYPE html>")
	if address == START || address == "" {
		put(w, "<title>New tab</title>")
		return
	}
	if address == MEMORY {
		put(w, "<title>Memory</title>")
		put_look(w)
		put_costs(w)
		return
	}
	title, about := "", ""
	switch {
	case fmt.starts_fold(address, "about:"):
		title, about = "There is no such page", "Bookmarks, history and downloads are in the menu at the top right."
	case fmt.starts_fold(address, SOURCE) && !post:
		title, about = "This source is not there any more", "Go back to the page, and press <kbd>Ctrl+U</kbd> there."
	case post:
		title, about = "This page is not there any more", "It was the answer to a form. Go back, and send that again if you want to."
	}
	put(w, "<title>")
	put_html(w, title if title != "" else address)
	put(w, "</title>")
	put_look(w)
	if t := tab(); title != "" {
		put(w, "<h1>", title, "</h1><p>", about)
	} else if t.wrong_count > 0 {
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
