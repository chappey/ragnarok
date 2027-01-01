/*
Shows pages of the web, and runs their scripts only on sites where the user wants that, as most of what is made of text does
not need them. Reading a page is done by lib:web/html, lib:web/css, lib:web/layout and lib:web/page, and scripts by lib:web/js and lib:web/dom; all
of that, and with it whatever a server sends, stays in this program, which has the network, a few places on the disk and
nothing else. [doc:services/65-browse#65]
*/
package browse

import "lib:draw"
import "lib:ipc"
import "lib:strconv"
import "lib:system/launch"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"
import "lib:web/html"
import "lib:web/page"

LINE_PIXELS :: 60 // our choice: one step
WHEEL_PIXELS :: 100 // our choice: one of the wheel
NOTE_US     :: u64(4_000_000) // our choice
REACH       :: 4 // our choice: pixels that a click can move

// Who gets the keys
Keys :: enum u8 {
	Page, // or a control in it
	Bar,
	Find,
	Menu,
	Drawer,
}

g_keys: Keys
@(private = "file")
g_note: [160]u8
@(private = "file")
g_note_count: int
@(private = "file")
g_note_until: u64
@(private = "file")
g_press: struct {
	is_on, moved, on_bar: bool,
	at:                   [2]int, // in the window
	caret:                Caret,
	has_caret:            bool,
}

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.g_closes = .Later
	app.open(start, "browse")
	memory_plan()
	g_page = (^page.Page)(ipc.memory_new(size_of(page.Page)))
	files := page.Font_Files {
		regular = #partial {.Sans = ipc.font_request(.Sans), .Serif = ipc.font_request(.Serif), .Mono = ipc.font_request(.Mono)},
		bold    = #partial {.Sans = ipc.font_request(.Sans_Bold), .Serif = ipc.font_request(.Serif_Bold)},
	}
	if !page.open(g_page, &files, sifts = true) {
		ipc.exit("The fonts of the system are missing")
	}
	g_page.pictures, g_page.values, g_page.sends = picture_of, control_shows, control_sends
	resources_open()
	tabs_open()
	pictures_open()
	forms_open()
	connections_open()
	places_find()
	bar_open()
	find_open()
	g_tab_count = 1
	at := 0
	word, has_word := ipc.arg_next(&at)
	switch {
	case local_is_asked():                      local_open()
	case word == LOCAL && g_local != nil:       local_open() // it was a tab of another window
	case is_web(word) && has_flag(&at, UNKEPT): navigate(g_tab, word, "", unkept = true)
	case has_word && word != "":                address_typed(word)
	}
	if entry() == nil && resource_of(tab().pending) == nil {
		navigate(g_tab, START, "")
		bar_type(inside = true)
	} else if entry() == nil {
		blank_show()
	} else if is_start() { // another window has opened this one
		bar_type(inside = true)
	}
	for {
		idle := true
		for event, key in app.next() {
			idle = false
			event_take(event, key)
			if app.g_closes == .Wished {
				leave()
			}
		}
		now := ipc.now_us()
		if fetch_step(now) {
			g_view_due = true
		}
		lines_step()
		cookies_step(now)
		kept_step(now)
		base_step(now)
		history_step(now)
		downloads_step(now)
		glide_step(now)
		if g_note_count > 0 && now >= g_note_until {
			g_note_count, g_view_due = 0, true
		}
		if scripts_step(now) {
			idle = false
		}
		sounds_step()
		theme_step()
		page_step(now)
		if picture_again() {
			g_view_due = true
		}
		if moving_step(now) {
			g_view_due = true
		}
		if due := films_due(now); due != 0 && due <= now {
			g_view_due = true
		}
		if g_view_due || idle { // waking for nothing may mean a new size
			view_draw()
		}
		if g_view_due || fetch_waits() || lines_wait() || picture_waits() {
			continue
		}
		until := now + 1_000_000 if loading_count() > 0 else max(u64)
		for due in ([12]u64{scripts_due(now), sounds_due(now), films_due(now), kept_due(), base_due(), moving_due(), page_wait_us(), cookies_due(), history_due(), downloads_due(), glide_due(), g_note_until if g_note_count > 0 else 0}) {
			until = min(until, due) if due != 0 else until
		}
		app.wait(until if until != max(u64) else 0)
	}
}

@(private = "file")
has_flag :: proc "contextless" (at: ^int, flag: string) -> bool {
	word, ok := ipc.arg_next(at)
	return ok && word == flag
}

leave :: proc "contextless" () -> ! {
	scripts_close()
	cookies_save()
	history_save()
	if g_saving.is_on {
		save_end("the window was closed")
	}
	ipc.exit()
}

// Whether fetch_step has something to do: an answer came since it has looked, or a script has asked for something since, and a
// connection is free.
@(private = "file")
fetch_waits :: proc "contextless" () -> bool {
	for &c in g_connections[:g_connection_count] {
		if !c.busy && waiting_next(only_parts = false) != 0 || c.busy && !c.leaving && ipc.net_answered(&c.net) {
			return true
		}
	}
	return false
}

note_set :: proc "contextless" (parts: ..string) {
	g_note_count = 0
	for part in parts {
		g_note_count += copy(g_note[g_note_count:], part)
	}
	g_note_until = ipc.now_us() + NOTE_US
	g_view_due = true
}

note_text :: proc "contextless" () -> string {
	return string(g_note[:g_note_count])
}

// -- What the user does --

// inside: in the middle of the empty tab
bar_type :: proc "contextless" (inside := false) {
	focus_set(0)
	g_keys, g_bar_inside = .Bar, inside && is_start()
	text := ""
	if e := entry(); e != nil && is_web(address_text(&e.address)) {
		text = address_text(&e.address)
	}
	typing_set(&g_bar, text, all = true)
	suggest_end()
	hints_end()
	g_view_due = true
}

stop :: proc "contextless" () {
	t := tab()
	if resource_of(t.pending) != nil {
		resource_stop(t.pending.index)
	}
	t.pending = {}
	parts_stop()
	if entry() == nil {
		page_show()
	}
	g_view_due = true
}

reader_flip :: proc "contextless" () {
	tab().reader = !tab().reader
	focus_set(0)
	g_scroll = {}
	page_now(.Looks)
}

zoom_set :: proc "contextless" (percent: int) {
	g_zoom = clamp(percent, ZOOM_LEAST, ZOOM_MOST)
	site: [SITE_BYTES]u8
	zoom_keep(site_of(&site, page_address()), g_zoom)
	history_touch()
	digits: [20]u8
	note_set("Zoom ", strconv.format_u64(&digits, u64(g_zoom)), "%")
	page_now(.Styles)
}

// Opens the last file that was saved, with the program that is for it.
@(private = "file")
saved_open :: proc "contextless" () {
	if g_saved_count == 0 {
		note_set("Nothing was saved yet")
		return
	}
	file_open(string(g_saved[:g_saved_count]))
}

// A file in downloads/
file_open :: proc "contextless" (name: string) {
	if g_saves == nil {
		return
	}
	if wrong := launch.start(launch.app_for(name), &g_saves.files, name); wrong != "" {
		note_set(wrong)
	}
}

@(private = "file")
event_take :: proc "contextless" (event: ipc.Event, key: keys.Key) {
	at := [2]int{int(event.x), int(event.y)}
	#partial switch event.kind {
	case .Key, .Button, .Wheel, .Paste: g_scripts.touched = true
	}
	#partial switch event.kind {
	case .Paste: paste(string(ipc.clip_pasted()))
	case .Button:
		if event.down {
			drag_end()
		} else if event.code == 1 && drag_drop(at) {
			ui.event(&g_ui, event)
			view_draw()
			return
		}
		is_covered := covers(at)
		in_page := draw.contains(g_view, at) && !is_covered
		if event.down && !is_covered && (g_keys == .Menu || g_keys == .Drawer && in_page) { // this click only closes it
			g_keys, g_view_due = .Page, true
			return
		}
		if event.down {
			hints_end()
		}
		if event.down && !is_covered && strip_press(at, int(event.code)) {
			g_view_due = true
			return
		}
		if event.down && (!is_covered || popup_covers(at)) && shelf_press(at, int(event.code)) {
			g_view_due = true
		} else if is_covered && event.down && event.code == 3 {
			if g_keys == .Drawer {
				drawer_press(at)
			} else {
				suggest_go(suggest_at(at), new_tab = true)
			}
			g_view_due = true
		} else if event.code == 1 && !(choosing() != 0 && event.down && draw.contains(g_options_area, at)) {
			if event.down {
				g_press = {}
				choosing_end()
				if in_page && !is_start() {
					press_begin(at)
				} else if in_page {
					g_keys = .Page
				}
			} else if g_press.is_on {
				press_end(at)
			}
		} else if event.code == 2 && event.down && in_page && !is_start() && entry() != nil {
			choosing_end()
			g_view_due = true
			page_popup_open(at)
		} else if event.code == 3 && event.down && in_page { // the wheel. HID Usage Tables, 9
			if link := link_at(at); link != 0 {
				link_go(link, new_tab = true, front = app.shift_held())
				g_view_due = true
			}
		}
		if ui.event(&g_ui, event) {
			view_draw() // or a second click could take the place of the first
		}
		return
	case .Motion:
		if drag_move(at) {
			ui.event(&g_ui, event)
			g_view_due = true
			return
		}
		if is_ours(at) || is_ours(g_ui.pointer) {
			g_view_due = true
		}
		if g_press.is_on {
			press_move(at)
		} else {
			hover_look(at)
		}
	case .Blur:
		drag_end()
		hover_look(-1)
	case .Wheel:
		if covers(g_ui.pointer) && !drawer_covers(g_ui.pointer) {
			return
		}
		if choosing() == 0 && draw.contains(g_view, g_ui.pointer) && !covers(g_ui.pointer) {
			if app.control_held() {
				zoom_set(g_zoom + 10 * int(event.y))
			} else if app.shift_held() {
				wheel(-int(event.y) * WHEEL_PIXELS, 0)
			} else {
				wheel(0, -int(event.y) * WHEEL_PIXELS)
			}
			return
		}
	}
	if ui.event(&g_ui, event) {
		g_view_due = true
	}
	if event.kind == .Key {
		if event.down && key != 0 {
			g_usage = event.code
		} else if !event.down && g_keys == .Page {
			told_key_up(event.code)
		}
	}
	if key != 0 {
		key_take(key, repeats = event.kind != .Key)
		g_view_due = true
	}
}

// Whether what is there is not the page, so that every move of the pointer can change how it looks.
@(private = "file")
is_ours :: proc "contextless" (at: [2]int) -> bool {
	return at.y < g_view.y || is_start() || covers(at)
}

@(private = "file")
paste :: proc "contextless" (text: string) {
	switch {
	case g_keys == .Drawer: drawer_paste(text)
	case g_keys == .Bar:
		typing_add(&g_bar, text, false)
		suggest_make()
	case g_keys == .Find:
		typing_add(&g_find, text, false)
		find_all()
	case page.focused(g_page) != 0 && has_text(page.focused(g_page)):
		control_paste(text)
	}
	g_view_due = true
}

@(private = "file")
key_take :: proc "contextless" (key: keys.Key, repeats: bool) {
	if drag_end() && key == keys.ESCAPE || popup_close() && key == keys.ESCAPE {
		return
	}
	whole := key_with_shift(key) // and `key` is for what is typed
	if everywhere_key(whole, repeats) {
		choosing_end()
		hints_end()
		return
	}
	if choosing() != 0 {
		switch key {
		case keys.ESCAPE:     choosing_end()
		case keys.ENTER, ' ': option_take()
		case:                 ui.list_key(&g_options, key)
		}
		return
	}
	if g_hints.is_on && hints_key(key, repeats) {
		return
	}
	switch g_keys {
	case .Menu:
		menu_key(whole)
		return
	case .Drawer:
		drawer_key(key)
		return
	case .Bar:
		if suggest_key(whole) {
			return
		}
		switch key {
		case keys.ESCAPE: g_keys = .Page
		case keys.ENTER, keys.ALT | keys.ENTER, keys.CONTROL | keys.ENTER:
			bar_enter(key)
		case:
			before := address_hash(typing_text(&g_bar))
			typing_key(&g_bar, key)
			if address_hash(typing_text(&g_bar)) != before {
				suggest_make()
			}
		}
		return
	case .Find:
		switch whole {
		case keys.ESCAPE:
			g_keys = .Page
			g_find.count, g_find.caret = 0, 0
			found_clear()
		case keys.ENTER:              find_go(1)
		case keys.SHIFT | keys.ENTER: find_go(-1)
		case:
			if typing_key(&g_find, key) {
				find_all()
				find_go(0, from_here = true)
			}
		}
		return
	case .Page:
	}
	// Scripts can have any key but these two, which are the way out.
	is_typed := page.focused(g_page) != 0 && has_text(page.focused(g_page))
	if whole != keys.ESCAPE && (whole != 'J' || is_typed) && !told_key(key, repeats) {
		return
	}
	if whole == keys.ESCAPE && told_escape() {
		g_view_due = true
		return
	}
	if page.focused(g_page) != 0 {
		switch whole {
		case keys.ESCAPE:            focus_set(0)
		case keys.TAB:               focus_next(false)
		case keys.SHIFT | keys.TAB:  focus_next(true)
		case keys.CONTROL | 'c':
			if has_text(page.focused(g_page)) && !g_has_selection && html.control_of(&g_page.d, page.focused(g_page)) != .Password {
				control_copy(cuts = false)
			} else {
				selection_copy()
			}
		case keys.CONTROL | 'x':      control_copy(cuts = true)
		case:
			if control_key(key) || has_text(page.focused(g_page)) {
				return
			}
			page_key(whole)
		}
		return
	}
	page_key(whole)
}

@(private = "file")
page_key :: proc "contextless" (key: keys.Key) {
	step := max(g_view.h - LINE_PIXELS, LINE_PIXELS)
	switch key {
	case 'j', keys.DOWN:                        scroll_down(LINE_PIXELS)
	case 'k', keys.UP:                          scroll_down(-LINE_PIXELS)
	case 'l', keys.RIGHT:                       glide_by({LINE_PIXELS, 0})
	case 'h', keys.LEFT:                        glide_by({-LINE_PIXELS, 0})
	case ' ':                                   scroll_down(-step if app.shift_held() else step)
	case keys.PAGE_DOWN:                        scroll_down(step)
	case keys.PAGE_UP:                          scroll_down(-step)
	case 'g', keys.HOME:                        scroll_down(-1e8)
	case 'G', keys.END:                         scroll_down(1e8)
	case keys.BACKSPACE:                        history_go(-1)
	case keys.SHIFT | keys.BACKSPACE:           history_go(1)
	case 'r':                                   reload()
	case 'R':                                   reader_flip()
	case 'J':                                   scripts_flip()
	case 'o':                                   bar_type()
	case '+', '=':                              zoom_set(g_zoom + 10)
	case '-':                                   zoom_set(g_zoom - 10)
	case '0':                                   zoom_set(100)
	case 'n':                                   find_go(1)
	case 'N':                                   find_go(-1)
	case 'x':                                   saved_open()
	case 'f':                                   hints_begin(new_tab = false)
	case 'F':                                   hints_begin(new_tab = true)
	case keys.CONTROL | 'u':                    source_flip()
	case keys.TAB:                              focus_next(false)
	case keys.SHIFT | keys.TAB:                 focus_next(true)
	case keys.CONTROL | 'c':                    selection_copy()
	case keys.CONTROL | 'a':                    selection_all()
	case '/':                                   find_begin()
	case 'y':
		text := address_text(&g_hover)
		if e := entry(); text == "" && e != nil {
			text = address_text(&e.address)
		}
		address_copy(text)
	case keys.ESCAPE:
		switch {
		case resource_of(tab().pending) != nil: stop()
		case g_has_selection:                  selection_clear()
		case g_found_count > 0:
			g_find.count, g_find.caret = 0, 0
			found_clear()
		case:
			tab().wrong_count = 0
			parts_stop()
		}
	}
}

// Down or up in the page, or, if that is no longer than the window, in the box that is the page to its reader.
@(private = "file")
scroll_down :: proc "contextless" (by: int) {
	if int(g_page.l.page_height) <= g_view.h {
		if frame := page.scroll_main(g_page); frame != 0 {
			glide_box(frame, {}, {0, f32(by)})
			return
		}
	}
	glide_by({0, by})
}

@(private = "file")
wheel :: proc "contextless" (across, down: int) {
	x, y := on_page(g_ui.pointer)
	if !glide_box(0, {x, y}, {f32(across), f32(down)}) {
		glide_by({across, down})
	}
}

// -- The mouse on the page --

@(private = "file")
on_page :: proc "contextless" (at: [2]int) -> (x, y: f32) {
	return f32(at.x - g_view.x + g_scroll.x), f32(at.y - g_view.y + g_scroll.y)
}

// What is drawn there in the page, or 0.
node_at :: proc "contextless" (at: [2]int) -> html.Id {
	if !draw.contains(g_view, at) || covers(at) || choosing() != 0 && draw.contains(g_options_area, at) {
		return 0
	}
	x, y := on_page(at)
	out, ok := page.out_at(g_page, x, y)
	node := g_page.outs[out].node if ok else 0
	return node if node != 0 && page.is_there(g_page, node) else 0 // a script can have taken it out since it was drawn
}

@(private = "file")
link_at :: proc "contextless" (at: [2]int) -> html.Id {
	return page.link_of(g_page, node_at(at))
}

// The page has moved below the pointer.
pointer_look :: proc "contextless" () {
	if !g_press.is_on {
		hover_look(g_ui.pointer)
	}
}

@(private = "file")
hover_look :: proc "contextless" (at: [2]int) {
	a: Address
	node := node_at(at)
	g_states_due |= page.point(g_page, node, .Hover)
	if link := page.link_of(g_page, node); link != 0 {
		link_address(link, &a)
	}
	if address_text(&a) != address_text(&g_hover) {
		address_set(&g_hover, address_text(&a))
		g_view_due = true
	}
}

@(private = "file")
press_begin :: proc "contextless" (at: [2]int) {
	g_press.is_on, g_press.at = true, at
	g_keys = .Page
	if g_page.l.page_height > f32(g_view.h) && at.x >= g_view.x + g_view.w - SCROLL_BAR {
		g_press.on_bar = true
		press_move(at)
		return
	}
	selection_clear()
	g_states_due |= page.point(g_page, node_at(at), .Active)
	x, y := on_page(at)
	out, byte, ok := page.text_near(g_page, x, y)
	g_press.caret, g_press.has_caret = {out, byte}, ok
	mouse_press(at, true)
}

// Scripts hear of it first, and can change the page.
@(private = "file")
mouse_press :: proc "contextless" (at: [2]int, is_down: bool) {
	node := node_at(at)
	whose := html.ref_of(&g_page.d, node)
	told_mouse(node, "mousedown" if is_down else "mouseup", at)
	if id := html.find(&g_page.d, whose); id != 0 {
		told_press(id, is_down)
	}
}

@(private = "file")
press_move :: proc "contextless" (at: [2]int) {
	if g_press.on_bar {
		scroll_to({g_scroll.x, (at.y - g_view.y) * int(g_page.l.page_height) / max(g_view.h, 1) - g_view.h / 2})
		return
	}
	if !g_press.moved && abs(at.x - g_press.at.x) <= REACH && abs(at.y - g_press.at.y) <= REACH {
		return
	}
	g_press.moved = true
	if at.y < g_view.y + 8 {
		scroll_to(g_scroll - {0, LINE_PIXELS / 2})
	} else if at.y > g_view.y + g_view.h - 8 {
		scroll_to(g_scroll + {0, LINE_PIXELS / 2})
	}
	x, y := on_page(at)
	if out, byte, ok := page.text_near(g_page, x, y); ok && g_press.has_caret {
		g_select_from, g_select_to = g_press.caret, {out, byte}
		g_has_selection = g_select_from != g_select_to
		g_view_due = true
	}
}

@(private = "file")
press_end :: proc "contextless" (at: [2]int) {
	click := !g_press.moved && !g_press.on_bar
	g_press.is_on = false
	g_states_due |= page.point(g_page, 0, .Active)
	hover_look(at)
	if !g_press.on_bar {
		mouse_press(at, false)
	}
	if !click {
		return
	}
	pressed := html.ref_of(&g_page.d, node_at(at))
	if !told_mouse(node_at(at), "click", at) {
		return
	}
	still := html.find(&g_page.d, pressed)
	if still != 0 && !page.is_there(g_page, still) {
		return
	}
	if node := node_acts(still); node != 0 {
		had := page.focused(g_page)
		node_press(node, new_tab = app.control_held(), front = app.shift_held())
		if page.focused(g_page) == node && has_text(node) {
			x, y := on_page(at)
			field_click(node, x, y, scrolled = had == node)
		}
	} else {
		focus_set(0)
	}
}

// The same by a key: scripts hear of it as of a click.
node_click :: proc "contextless" (node: html.Id, new_tab: bool) {
	whose := html.ref_of(&g_page.d, node)
	if !told_mouse(node, "click") {
		return
	}
	if id := html.find(&g_page.d, whose); id != 0 && page.is_there(g_page, id) {
		node_press(id, new_tab)
	}
}

// A click on what node_acts has found. `front`: another tab does not stay behind.
node_press :: proc "contextless" (node: html.Id, new_tab: bool, front := false) {
	n := &g_page.d.nodes[node]
	#partial switch n.tag {
	case .A:
		focus_set(0)
		link_go(node, new_tab, front)
	case .Label: // https://html.spec.whatwg.org/multipage/forms.html#the-label-element
		if control := labeled(node); control != 0 {
			control_click(control)
		}
	case .Summary:
		if !told_details(n.parent) {
			was, _ := html.attr(&g_page.d, n.parent, "open")
			html.attr_flip(&g_page.d, n.parent, "open")
			g_states_due |= page.attr_changed(g_page, n.parent, "open", was)
		}
	case:          control_press(node)
	}
	g_view_due = true
}
