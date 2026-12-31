package browse

import "lib:draw/font"
import "lib:net/url"
import "lib:ui"

/*
Names of sites in all languages, for people. Everything else here has only the name in ASCII, and nothing reads what this
gives. Whoever shows it has to show the name in ASCII beside it, as the rule does not catch all that looks alike.
[doc:security#3] (3.39)
*/

SITE_SHOWN_BYTES :: 1024

// The host of an address with its port, readable, or the same if it is not to be shown so, our font has not all of
// it, or `room` has no place for both forms side by side.
site_shown :: proc "contextless" (c: ^ui.Context, into: ^[SITE_SHOWN_BYTES]u8, site: string, room: int) -> (text: string, is_other: bool) {
	host := site
	for i in 0 ..< len(site) {
		if site[i] == ':' {
			host = site[:i]
			break
		}
	}
	text, is_other = url.host_shown(into[:], host)
	if !is_other {
		return site, false
	}
	for r in text {
		if font.glyph_find(&c.text.font, r) == 0 {
			return site, false
		}
	}
	port := site[len(host):]
	if len(text) + len(port) > len(into) || ui.columns(c, ui.text_columns(text) + len(port) + 2 + len(site)) > room {
		return site, false
	}
	return string(into[:len(text) + copy(into[len(text):], port)]), true
}
