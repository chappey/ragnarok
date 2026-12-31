package browse

import "lib:ipc"
import "lib:ui/app"
import "lib:ui/keys"

// The keys that do the same wherever the keyboard is, as people know them from other browsers.
// [doc:services/65-browse#65] (65.22)

// The key with Shift also where lib:ui/keys leaves it out: letters with Control or Alt, and those that every text has.
key_with_shift :: proc "contextless" (key: keys.Key) -> keys.Key {
	with := key & (keys.CONTROL | keys.ALT)
	plain := key &~ with
	if with != 0 && plain >= 'A' && plain <= 'Z' { // Alt with Shift, or with Caps Lock
		plain += 'a' - 'A'
	}
	switch plain {
	case keys.TAB, keys.ENTER, keys.BACKSPACE:
	case 'a' ..= 'z':
		if with == 0 {
			return key
		}
	case: return key
	}
	return with | plain | (keys.SHIFT if app.shift_held() else 0)
}

// False if the key is for whoever has the keyboard. `repeats`: it is only still held down.
everywhere_key :: proc "contextless" (key: keys.Key, repeats: bool) -> bool {
	switch key {
	// The address
	case keys.CONTROL | 'l', keys.ALT | 'd', keys.F6: bar_type()
	case keys.CONTROL | 'k', keys.CONTROL | 'e':
		bar_type()
		typing_set(&g_bar, "?") // what follows that is never taken for an address

	// Where to
	case keys.ALT | keys.LEFT:
		typing_leave()
		history_go(-1)
	case keys.ALT | keys.RIGHT:
		typing_leave()
		history_go(1)
	case keys.ALT | keys.HOME:
		g_keys = .Page
		if !is_start() {
			navigate(g_tab, START, "")
		}
		bar_type(inside = true)
	case keys.F5, keys.CONTROL | 'r':
		if !repeats {
			typing_leave()
			reload()
		}
	case keys.CONTROL | keys.F5, keys.CONTROL | keys.SHIFT | 'r':
		if !repeats {
			typing_leave()
			reload(whole = true)
		}

	// Windows and tabs
	case keys.CONTROL | 'n':
		if !repeats {
			window_new()
		}
	case keys.CONTROL | 't':
		if _, ok := tab_new(); ok {
			bar_type(inside = true)
		}
	case keys.CONTROL | 'w', keys.CONTROL | keys.F4:
		g_keys = .Page
		tab_close(g_tab)
	case keys.CONTROL | keys.SHIFT | 't': tab_reopen()
	case keys.CONTROL | keys.TAB, keys.CONTROL | keys.PAGE_DOWN:
		tab_show((g_tab + 1) % g_tab_count)
	case keys.CONTROL | keys.SHIFT | keys.TAB, keys.CONTROL | keys.PAGE_UP:
		tab_show((g_tab + g_tab_count - 1) % g_tab_count)
	case keys.CONTROL | '1' ..= keys.CONTROL | '8':
		if number := int(key - (keys.CONTROL | '1')); number < g_tab_count {
			tab_show(number)
		}
	case keys.CONTROL | '9':                          tab_show(g_tab_count - 1)
	case keys.CONTROL | keys.SHIFT | keys.PAGE_UP:   tab_move(g_tab, -1)
	case keys.CONTROL | keys.SHIFT | keys.PAGE_DOWN: tab_move(g_tab, 1)

	// Finding
	case keys.CONTROL | 'f':                              find_begin()
	case keys.F3, keys.CONTROL | 'g':                     find_step(1)
	case keys.SHIFT | keys.F3, keys.CONTROL | keys.SHIFT | 'g': find_step(-1)

	// How it looks, and what lies over it
	case keys.CONTROL | '+', keys.CONTROL | '=':        zoom_set(g_zoom + 10)
	case keys.CONTROL | '-':                            zoom_set(g_zoom - 10)
	case keys.CONTROL | '0':                            zoom_set(100)
	case keys.F9, keys.CONTROL | keys.ALT | 'r':        reader_flip()
	case keys.CONTROL | 'b', keys.CONTROL | keys.SHIFT | 'o': drawer_flip(.Bookmarks)
	case keys.CONTROL | keys.SHIFT | 'b':               shelf_flip()
	case keys.CONTROL | 'h':                            drawer_flip(.History)
	case keys.CONTROL | 'j':                            drawer_flip(.Downloads)

	case keys.CONTROL | 'v': ipc.clip_request()
	case keys.CONTROL | 's': page_save()
	case keys.CONTROL | 'd': bookmark_flip()
	case: return false
	}
	return true
}

// What was typed as an address is for the page that is left, and would hide where the next one is.
typing_leave :: proc "contextless" () {
	if g_keys == .Bar || g_keys == .Menu {
		g_keys = .Page
	}
}

find_begin :: proc "contextless" () {
	g_keys = .Find
	typing_set(&g_find, typing_text(&g_find), all = true)
}

find_step :: proc "contextless" (by: int) {
	if g_find.count == 0 {
		find_begin()
	} else {
		find_go(by)
	}
}

// Enter where the address is typed: with Alt it opens another tab, and with Control a single word is a company.
bar_enter :: proc "contextless" (key: keys.Key) {
	text := typing_text(&g_bar)
	whole: Address
	if key == keys.CONTROL | keys.ENTER && is_bare(text) {
		address_set(&whole, "https://www.", text, ".com/")
		text = address_text(&whole)
	}
	if key == keys.ALT | keys.ENTER && text != "" {
		if _, ok := tab_new(); !ok {
			return
		}
	}
	g_keys = .Page
	address_typed(text)
}

@(private = "file")
is_bare :: proc "contextless" (text: string) -> bool {
	for c in transmute([]u8)text {
		switch c {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-':
		case: return false
		}
	}
	return text != ""
}
