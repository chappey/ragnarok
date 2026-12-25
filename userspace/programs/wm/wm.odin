/*
The window manager: it has the screen, the keyboard and the mouse, and shows the pictures of all
other programs as tiles. It trusts none of them, and can start again at any time. Services 5
*/
package wm

import "base:intrinsics"
import "lib:draw"
import "lib:fmt"
import "lib:font"
import "lib:ipc"
import "lib:keys"
import "lib:settings"
import "lib:sys"
import "lib:theme"

WINDOWS :: 44 // our choice, and more than init lets programs run beside its services

Window :: struct {
	shared:       ^ipc.Window, // nil: a free row
	id:           u32,
	name:         ipc.Name, // of the program
	shows:        bool, // it is `read`, and has a document
	region, peer: sys.Handle,
	pages:        u64,
	pixels:       int, // that fit there
	clipboard:    bool, // it can use it by its own keys
	copies, pastes, saves, notes, drags, choices, picks, leads, begins: u32, // of these we know
	asked:        bool, // to close, before the machine stops
	touched:      bool, // got a key or a button since its last copy
	touched_us:   u64, // when it last did
	motion:       ipc.Event, // of the mouse, not sent yet. None: there is none
	sticks:       [ipc.STICKS]ipc.Event, // of a game pad, the same way
	chosen:       ipc.Event, // what the user has chosen, the same way: it is waited for
}

g_text: font.Renderer
g_windows: [WINDOWS]Window
g_overlay := -1 // the window above the tiles, if there is one

g_typing: keys.State // which modifiers are down, and text for menus
g_pointer: [2]int
g_toast_next_us: u64 // when one of them ends
g_remote_event: bool // the one at hand came from a Remote and not from g_events
g_held: int // mouse buttons that are down
g_engaged := -1 // the window with the keys, once the user has pressed one or clicked in it. Super ends that

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	ipc.start_open(start)
	theme.set(g_settings.theme)
	if !font.text_open(&g_text, ipc.font_map(), 14) {
		ipc.exit("There is no font")
	}
	g_telemetry, g_counters = ipc.telemetry_map(), ipc.desktop_map({.Read, .Write})
	g_drag.window = -1
	lock_return()
	for g_display == nil || g_pixels == nil { // first of all, as windows need places on it
		m, ok := ipc.message_pop()
		if !ok {
			ipc.exit("There is no screen")
		}
		message_handle(m)
	}
	g_pointer = {int(start.screen.width / 2), int(start.screen.height / 2)}
	screen_follow()
	messages_read()
	windows_return()
	for {
		flush_look()
		messages_read()
		settings_look(ipc.now_us())
		screen_follow()
		wallpaper_look()
		screenshots_look()
		images_look()
		if g_events != nil {
			for event in ipc.event_pop(g_events) {
				handle(event)
			}
		}
		for r in g_remotes {
			for r.shared != nil {
				event := ipc.event_pop(&r.shared.events) or_break
				g_remote_event = true
				handle(event)
				g_remote_event = false
			}
		}
		now := ipc.now_us()
		keys_repeat(now)
		for &w, i in g_windows {
			if w.shared != nil {
				motion_send(&w, MOTION_KEEP)
				window_look(&w, i)
			}
		}
		choice_follow()
		lead_follow()
		hold_look(now)
		corner_look(now)
		g_toast_next_us = toasts_look(now)
		wifi_look(now)
		mixer_look(now)
		brightness_look(now)
		zone_look()
		agenda_look(now)
		month_look()
		leave_look(now)
		lock_look(now)
		pointer_look()
		bars_look()
		screen_show()
		capture_look()
		orders_look(now)
		room_tell()
		desktop_tell()
		shown_look()
		drop_know()
		if g_carry.from != 0 && carry_target() != g_carry.over { // the windows have moved, and not the pointer
			carry_move()
		}
		requests_send()
		until := min((now / 1_000_000 + 1) * 1_000_000, g_toast_next_us)
		if g_repeat_us != 0 {
			until = min(until, g_repeat_us)
		}
		if g_typing.repeat_us != 0 {
			until = min(until, g_typing.repeat_us)
		}
		if g_order.until_us != 0 {
			until = min(until, g_order.until_us)
		}
		if g_settings_wish && g_settings_file.channel != nil && g_settings_step == .Idle {
			until = min(until, g_settings_next_us)
		}
		if next := hold_next_us(now); next != 0 {
			until = min(until, next)
		}
		if g_menu == .Wifi {
			until = min(until, g_air.next_us)
		}
		if g_brightness.until_us != 0 {
			until = min(until, g_brightness.until_us)
		}
		if g_leave.until_us != 0 {
			until = min(until, g_leave.until_us)
		}
		if g_menu == .Sound {
			until = min(until, now + MIXER_LOOK_US)
		}
		ipc.wake_wait(until)
	}
}

messages_read :: proc "contextless" () {
	for m in ipc.message_pop() {
		message_handle(m)
	}
}

message_handle :: proc "contextless" (m: ^ipc.Message) {
	#partial switch m.kind {
	case .Connect:
		#partial switch m.service {
		case .Keyboard:
			g_events = &ipc.connect(ipc.Input, m).events
			ipc.wake_add(m.arrived)
		case .Display:
			g_display, g_display_peer = ipc.connect(ipc.Display, m), m.peer
			ipc.wake_add(m.arrived)
		case .Pixels:
			direct := ipc.g_start.screen.direct
			at, _ := sys.region_map(m.region, {.Write_Combining} if direct else {.Read, .Write})
			g_pixels, g_pixels_most = ([^]u32)(at), int(m.pages) * sys.PAGE_BYTES / size_of(u32)
		case .Window:     window_add(m)
		case .Files:      settings_open(m)
		case .Net:        wifi_connect(m)
		case .Audio:
			g_sound, g_sound_peer = ipc.connect(ipc.Audio_Stream, m), m.peer
		case .Wallpaper:  wallpaper_coming(m)
		case .Screenshot: screenshot_coming(m)
		case .Capture:    capture_coming(m)
		case .Image:      image_coming(m)
		case .Recorder:   recorder_coming(m)
		case .Agenda:     agenda_coming(m)
		case .Desktop:
			for &r in g_remotes {
				if r.shared == nil {
					r = {id = m.id, shared = ipc.connect(ipc.Remote, m), region = m.region, peer = m.peer}
					break
				}
			}
		}
	case .Disconnect:
		wallpaper_left(m.id)
		screenshot_left(m.id)
		settings_left(m.id)
		image_left(m.id)
		capture_left(m.id)
		for &r in g_remotes {
			if r.shared != nil && r.id == m.id {
				ipc.connection_close(r.shared, size_of(ipc.Remote) / sys.PAGE_BYTES, r.region, r.peer)
				r = {}
			}
		}
		corner_left(m.id)
		agenda_left(m.id)
		for w, i in g_windows {
			if w.shared != nil && w.id == m.id {
				window_remove(i)
			}
		}
	case .Unread: volume_tell(m.volume)
	case .Leave: leave_begin(.Halt if m.id == 1 else .Reboot)
	case .Ended:
		launcher_know()
		if m.id == g_launcher {
			launcher_look()
		}
		defer if m.id == g_launcher {
			launcher_left()
		}
		if m.id == g_launcher && !m.failed {
			launcher_response(string(m.text[:min(m.text_count, ipc.STATUS_BYTES_MOST)]))
		} else if agenda_ended(m) && m.text_count > 0 {
			tell(ipc.name_text(&m.name), string(m.text[:min(m.text_count, ipc.STATUS_BYTES_MOST)]), bool(m.failed))
		}
	}
}

// A window, or larger memory for one that is there.
window_add :: proc "contextless" (m: ^ipc.Message) {
	if m.corner {
		corner_add(m)
		return
	}
	for &w, i in g_windows {
		if w.shared != nil && w.id == m.id {
			window_grow(&w, i, m)
			return
		}
	}
	for &w, i in g_windows {
		if w.shared != nil {
			continue
		}
		shared := ipc.connect(ipc.Window, m)
		if shared == nil {
			break
		}
		w = {
			shared    = shared,
			id        = m.id,
			region    = m.region,
			peer      = m.peer,
			pages     = u64(m.pages),
			pixels    = window_pixels(m),
			clipboard = bool(m.clipboard),
			copies    = shared.copies,
			pastes    = shared.pastes,
			saves     = shared.saves,
			notes     = shared.notes,
			drags     = shared.drags,
			choices   = shared.choices,
			picks     = shared.picks,
			leads     = shared.leads,
			begins    = shared.begins,
		}
		copy(w.name[:len(w.name) - 1], m.text[:min(m.text_count, len(m.text))])
		if m.overlay {
			if is_chooser(&w) && (m.restored || !chooser_take(&w)) {
				send(i, {kind = .Close})
				return
			}
			overlay_close()
			focus_leave()
			g_overlay = i
			focus_enter()
		} else {
			kept := kept_read(shared, bool(m.restored))
			if kept.known {
				g_floats[i], g_place[i] = bool(kept.floats), {int(kept.place.x), int(kept.place.y), int(kept.place.z), int(kept.place.w)}
				tile_add(i, int(kept.workspace))
				arrange()
				return
			}
			workspace := SCRATCH if g_scratch_until_us > ipc.now_us() else g_workspace
			g_scratch_until_us = 0
			if m.cells.x > 0 { // also for later, if it does not float now
				g_floats[i] = g_settings.small_float
				g_place[i] = place_middle(int(m.cells.x) * g_text.width, int(m.cells.y) * g_text.height, workspace)
			}
			switch ipc.name_text(&w.name) {
			case "terminal": deed_know(.Terminal)
			case "browse":   deed_know(.Browse)
			case "record":   deed_know(.Picture)
			}
			if g_floats[i] {
				deed_know(.Float)
			}
			g_hold.came = w.id
			to := workspace if g_floats[i] else workspace_with_room(workspace)
			tile_add(i, to)
			workspace_switch(to)
			if to != workspace {
				text: [64]u8
				tell(ipc.name_text(&w.name), fmt.bprintf(text[:], "is on workspace %i, as %i has no more room", to + 1, workspace + 1), false)
			} else if g_crowded[i] {
				tell(ipc.name_text(&w.name), "floats, as there is no more room for a tile", false)
			}
		}
		arrange()
		return
	}
	ipc.connection_drop(m)
}

// What the run before us has left in a window, if that can be true.
kept_read :: proc "contextless" (shared: ^ipc.Window, restored: bool) -> ipc.Kept {
	k := intrinsics.volatile_load(&shared.kept)
	good := restored && k.known && k.workspace < SPACES
	for side in k.place {
		good &&= abs(side) <= LINE_MOST
	}
	good &&= k.place.z >= 0 && k.place.w >= 0 && (!k.floats || k.place.z > 0 && k.place.w > 0)
	return k if good else {}
}

// Leaves it there for the next run.
kept_write :: proc "contextless" (w: ^Window, i: int) {
	if i == g_overlay {
		return
	}
	r := g_place[i]
	now := ipc.Kept{true, u32(g_where[i]), b32(g_floats[i] && !g_crowded[i]), g_focus[g_where[i]] == i, g_where[i] == g_workspace_under, {i32(r.x), i32(r.y), i32(r.w), i32(r.h)}}
	if intrinsics.volatile_load(&w.shared.kept) != now {
		intrinsics.volatile_store(&w.shared.kept, now)
	}
}

// Once all windows of the run before us are there: the focus of each workspace, and the one that was on show.
windows_return :: proc "contextless" () {
	shown := -1
	for &w, i in g_windows {
		if w.shared == nil || i == g_overlay {
			continue
		}
		if k := kept_read(w.shared, true); k.known {
			g_focus[g_where[i]] = i if k.focused else g_focus[g_where[i]]
			shown = g_where[i] if k.shown && g_where[i] < WORKSPACES else shown
		}
		if w.choices != 0 { // it may still wait for an answer that only the run before us knew of
			choice_tell(&w)
		}
	}
	if shown >= 0 {
		workspace_switch(shown)
	}
	arrange()
}

window_pixels :: proc "contextless" (m: ^ipc.Message) -> int {
	return (int(m.pages) * sys.PAGE_BYTES - size_of(ipc.Window)) / size_of(u32)
}

// The program moves there as well, and may miss keys that are on their way in the old one.
window_grow :: proc "contextless" (w: ^Window, i: int, m: ^ipc.Message) {
	shared := ipc.connect(ipc.Window, m)
	if shared == nil {
		ipc.connection_drop(m)
		return
	}
	ipc.connection_close(w.shared, w.pages, w.region, w.peer)
	w.shared, w.region, w.peer, w.pages, w.pixels = shared, m.region, m.peer, u64(m.pages), window_pixels(m)
	w.copies, w.pastes, w.saves, w.notes, w.drags = shared.copies, shared.pastes, shared.saves, shared.notes, shared.drags
	w.choices, w.picks, w.leads, w.begins = 0, shared.picks, shared.leads, shared.begins // what it has asked in it is new
	w.asked = false // that was in the old one
	send(i, {kind = .Blur})
	if i == key_window() {
		focus_enter()
	}
	arrange()
}

window_remove :: proc "contextless" (i: int) {
	w := &g_windows[i]
	if g_carry.from != 0 && (g_carry.from == w.id || g_carry.over == i) {
		carry_end(false)
	}
	if i == g_engaged {
		g_engaged = -1
	}
	if i == g_overlay {
		g_overlay = -1
		focus_enter()
	} else {
		tile_remove(i)
	}
	ipc.connection_close(w.shared, w.pages, w.region, w.peer)
	w^ = {}
	g_floats[i], g_crowded[i], g_place[i], g_snapped[i] = false, false, {}, {}
	stack_make()
	if g_drag.window == i {
		drag_end(drops = false)
	}
	if g_menu == .Switch {
		switcher_draw()
	}
	arrange()
}

// A program for the overlay ends as soon as another takes its place.
overlay_close :: proc "contextless" () {
	if g_overlay >= 0 {
		send(g_overlay, {kind = .Close})
		g_overlay = -1
	}
}

// Takes what a program has done since the last time: drawn, copied or asked for a paste.
window_look :: proc "contextless" (w: ^Window, i: int) {
	if r := g_rect[i]; r.w > 0 {
		top, end := ipc.window_change_take(w.shared)
		dirty_add(draw.intersect(r, {r.x, r.y + top, r.w, end - top}))
	}
	if copies := intrinsics.atomic_load(&w.shared.copies); copies != w.copies {
		w.copies = copies
		if i == key_window() && w.touched && w.clipboard { // else nobody can have asked it to copy
			w.touched = false
			clip_add(&w.shared.copied)
		}
	}
	if pastes := intrinsics.atomic_load(&w.shared.pastes); pastes != w.pastes {
		w.pastes = pastes
		if i == key_window() && w.clipboard && was_touched_now(w) {
			clip_paste(0)
		}
	}
	if saves := intrinsics.atomic_load(&w.shared.saves); saves != w.saves {
		w.saves, g_settings_wish = saves, true
	}
	notes_look(w)
	carry_look(w, i)
	choice_look(w, i)
	lead_look(w)
	kept_write(w, i)
}

// Whether what it asks for can be what the user has just pressed or clicked there.
was_touched_now :: proc "contextless" (w: ^Window) -> bool {
	return w.touched_us != 0 && ipc.now_us() - w.touched_us <= CHOICE_US
}

// -- The clipboard: only we have it, and one window at a time gets a copy when the user pastes --

CLIPS :: 8 // our choice

g_clips: [CLIPS]ipc.Clip // the newest first
g_clip_count: int

clip_add :: proc "contextless" (from: ^ipc.Clip) {
	count := min(intrinsics.volatile_load(&from.count), ipc.CLIP_BYTES_MOST)
	if count == 0 {
		return
	}
	for i := min(g_clip_count, CLIPS - 1); i > 0; i -= 1 {
		clip_copy(&g_clips[i], &g_clips[i - 1])
	}
	g_clip_count = min(g_clip_count + 1, CLIPS)
	g_clips[0].count = u32(copy(g_clips[0].bytes[:], from.bytes[:count]))
}

clip_copy :: proc "contextless" (to, from: ^ipc.Clip) {
	to.count = u32(copy(to.bytes[:], from.bytes[:from.count]))
}

clip_paste :: proc "contextless" (number: int) {
	if w := key_window(); w >= 0 && number < g_clip_count {
		clip_copy(&g_windows[w].shared.pasted, &g_clips[number])
		send(w, {kind = .Paste})
	}
}

// -- Requests to init, which go out one after another while everything here goes on --

Request :: struct {
	op:   ipc.Init_Op,
	id:   u32, // Stop: a window. App: which
	part: Rect, // of the screen, for a Screenshot. Empty: all
	about: string, // an argument for an App, or ""
	hold:  u32, // the keys wait for its window, see hold_begin
}

g_requests: [8]Request
g_request_count: int
g_request_sent: Request // the last one. None: its response was seen

request_add :: proc "contextless" (r: Request) {
	r := r
	if r.op == .App {
		r.hold = hold_begin(ipc.App(r.id))
		#partial switch ipc.App(r.id) {
		case .Launcher:   deed_know(.Launcher)
		case .Screenshot: deed_know(.Picture)
		}
	}
	if g_request_count < len(g_requests) {
		g_requests[g_request_count] = r
		g_request_count += 1
	} else {
		request_failed(r, .Full)
		if r.op == .App && ipc.App(r.id) == .Chooser { // it never goes out, so nobody answers
			g_choice.coming = false
			choice_end(0)
		}
	}
}

// The user has asked for something, and nothing else shows that it did not come.
request_failed :: proc "contextless" (r: Request, error: ipc.Fs_Error) {
	text: [ipc.NOTE_BYTES]u8
	#partial switch r.op {
	case .App:
		hold_failed(r.hold)
		g_scratch_until_us = 0 // no window comes for it
		if ipc.App(r.id) == .Record && order_waits() {
			order_end(fmt.bprintf(text[:], "record could not open: %s", ipc.start_error_text(error)), nil)
			return
		}
		if ipc.App(r.id) == .Remind && !agenda_failed() {
			return
		}
		tell(ipc.app_names[ipc.App(r.id)], fmt.bprintf(text[:], "could not open: %s", ipc.start_error_text(error)), true)
	case .Backdrop:      tell("wallpaper", fmt.bprintf(text[:], "could not open: %s", ipc.fs_error_text(error)), true)
	case .Drop, .Choose:
		if !g_drop.sent { // it never went out
			g_drop.is_out = false
			choice_end(0)
		}
	case .Reboot, .Halt:
		menu_close()
		tell("", "The machine refuses that", true)
	}
}

// Looks at the response to the last request, once.
request_know :: proc "contextless" () {
	if g_request_sent.op == .None || ipc.request_busy() {
		return
	}
	r := g_request_sent
	g_request_sent = {}
	defer if r.op == .App && ipc.App(r.id) == .Chooser {
		chooser_know()
	}
	if error := ipc.g_start.request.error; error != .None {
		request_failed(r, error)
	} else if r.hold != 0 {
		hold_know(r.hold, ipc.g_start.request.id)
	} else if r.op == .App && ipc.App(r.id) == .Remind {
		g_agenda.run = ipc.g_start.request.id
	}
}

requests_send :: proc "contextless" () {
	launcher_know()
	request_know()
	if g_request_count == 0 || ipc.request_busy() {
		return
	}
	r := g_requests[0]
	g_request_count -= 1
	copy(g_requests[:], g_requests[1:])
	if r.op == .App && ipc.App(r.id) == .Chooser && g_choice.step != .Asked { // who asked is gone
		g_choice.coming = false
		requests_send()
		return
	}
	g_request_sent = r
	drop_know()
	font_know()
	ipc.g_start.request.id = r.id
	if r.op == .Drop || r.op == .Choose {
		drop_ask()
		ipc.request_begin(r.op)
		return
	}
	ipc.run_begin({})
	if r.op == .App && ipc.App(r.id) == .Launcher {
		windows_add()
		g_launching = true
	}
	if r.op == .App && ipc.App(r.id) == .Wallpapers {
		ipc.run_add("wallpapers")
	}
	if r.op == .App && ipc.App(r.id) == .Chooser {
		choice_ask()
	}
	if r.op == .App && ipc.App(r.id) == .Files && r.about != "" {
		ipc.run_add("show")
	}
	if r.about != "" {
		ipc.run_add(r.about)
	}
	if r.op == .Font {
		font_sent()
	}
	if !draw.is_empty(r.part) {
		for side in ([4]int{r.part.x, r.part.y, r.part.w, r.part.h}) {
			number: [20]u8
			ipc.run_add(fmt.format_u64(&number, u64(side)))
		}
	}
	if r.op == .Backdrop {
		ipc.run_add(settings.wallpaper_text(&g_settings)) // which adds nothing if it is empty
	}
	ipc.request_begin(r.op)
}

// -- Programs, and the launcher: it sees what there is and says what the user chose. Services 5 --

g_scratch_until_us: u64 // the next window goes to the scratchpad if it comes before that
g_launching: bool // the last request started a launcher
g_launcher: u32 // the number of its run

// What it gets is up to init. Security 3.8
app_open :: proc "contextless" (app: ipc.App) {
	request_add({op = .App, id = u32(app)})
}

// Shows the scratchpad, or hides it. An empty one gets a terminal.
scratch_toggle :: proc "contextless" () {
	if g_workspace != SCRATCH && !workspace_used(SCRATCH) {
		g_scratch_until_us = ipc.now_us() + 5_000_000 // our choice
		app_open(.Terminal)
	} else {
		special_toggle(SCRATCH)
	}
}

// An argument for each window: its number, a space and its title.
windows_add :: proc "contextless" () {
	for &w, i in g_windows {
		if w.shared == nil || i == g_overlay {
			continue
		}
		title := w.shared.title
		count := min(int(w.shared.title_count), len(title))
		for &c in title[:count] {
			c = c if c >= ' ' && c <= '~' else '?'
		}
		word: [len(title) + 12]u8
		ipc.run_add(fmt.bprintf(word[:], "%i %s", w.id, string(title[:count])))
	}
}

// Its number is in the response to the request, which the next one takes away.
launcher_know :: proc "contextless" () {
	if g_launching && !ipc.request_busy() {
		g_launcher, g_launching = ipc.g_start.request.id if ipc.g_start.request.error == .None else 0, false
	}
}

launcher_response :: proc "contextless" (text: string) {
	word, rest := text, ""
	for i in 0 ..< len(text) {
		if text[i] == ' ' {
			word, rest = text[:i], text[i + 1:]
			break
		}
	}
	switch word {
	case "restart":  leave_begin(.Reboot)
	case "poweroff": leave_begin(.Halt)
	case "lock":     lock_begin()
	case "screenshot": app_open(.Screenshot)
	case "snip":       snip_begin()
	case "wallpaper":  app_open(.Wallpapers)
	case "wifi":       network_show()
	case "setup":      setup_show()
	case "open":
		switch rest {
		case "terminal": app_open(.Terminal)
		case "files":    app_open(.Files)
		case "monitor":  app_open(.Monitor)
		case "doom":     app_open(.Doom)
		case "edit":     app_open(.Edit)
		case "settings": app_open(.Settings)
		case "mines":    app_open(.Mines)
		case "tetris":   app_open(.Tetris)
		case "solitaire": app_open(.Solitaire)
		case "chess":    app_open(.Chess)
		case "calendar": app_open(.Calendar)
		case "calc":     app_open(.Calc)
		case "clock":    app_open(.Clock)
		case "notes":    app_open(.Notes)
		case "glyphs":   app_open(.Glyphs)
		case "maps":     app_open(.Maps)
		case "storage":  app_open(.Storage)
		case "compare":  app_open(.Compare)
		case "inspect":  app_open(.Inspect)
		case "paint":    app_open(.Paint)
		case "play":     app_open(.Play)
		case "sheet":    app_open(.Sheet)
		case "view":     app_open(.View)
		case "read":     app_open(.Read)
		case "browse":   app_open(.Browse)
		case "guide":    corner_toggle()
		case "record":
			if g_capture.shared == nil {
				app_open(.Record)
				break
			}
			window_go(g_capture.shared.window) // a second one would get no pictures
		}
	case "copy": // a result
		@(static) clip: ipc.Clip
		clip.count = u32(copy(clip.bytes[:], rest))
		clip_add(&clip)
		tell("Copied", rest, false)
	case "window":
		id, _ := fmt.read_u64(rest)
		window_go(u32(id))
	}
}

// Shows the window with that number, if there still is one.
window_go :: proc "contextless" (id: u32) {
	for w, i in g_windows {
		if w.shared != nil && w.id == id && i != g_overlay {
			workspace_switch(g_where[i])
			focus_go(i)
		}
	}
}

// -- What goes to the programs --

// The window that gets the keys, or -1.
key_window :: proc "contextless" () -> int {
	return g_overlay if g_overlay >= 0 else focused()
}

// The window that holds the mouse, or -1. It asks for that, and the user has turned to it: a pointer that only comes
// by is not caught. Services 5.15
captor :: proc "contextless" () -> int {
	w := key_window()
	holds := w >= 0 && w == g_engaged && g_menu == .None && bool(intrinsics.volatile_load(&g_windows[w].shared.captures))
	return w if holds else -1
}

MOTION_KEEP :: ipc.EVENTS_MOST / 2 // our choice: places that the mouse leaves to keys, buttons and the focus

send :: proc "contextless" (w: int, event: ipc.Event) {
	if w >= 0 {
		send_to(&g_windows[w], event)
	}
}

send_to :: proc "contextless" (to: ^Window, event: ipc.Event) {
	if event.kind == .Motion || event.kind == .Motion_Relative {
		before := to.motion
		to.motion = event
		if event.kind == .Motion_Relative && before.kind == .Motion_Relative {
			to.motion.x = intrinsics.saturating_add(before.x, event.x)
			to.motion.y = intrinsics.saturating_add(before.y, event.y)
		}
		return
	}
	if event.kind == .Stick {
		if event.code < ipc.STICKS {
			to.sticks[event.code] = event
		}
		return
	}
	if event.kind == .Chosen {
		to.chosen = event
		motion_send(to, 0)
		return
	}
	motion_send(to, 1) // it came first, but does not take the last place
	to.touched |= event.down // of a key or button
	if event.kind == .Key || event.kind == .Button {
		to.touched_us = ipc.now_us()
	}
	ipc.event_push(&to.shared.events, event)
	sys.event_raise(to.peer)
}

// Steps of the mouse are one event until there is room for it, so that a program that does not read for a while finds
// the key that went up, and how far the mouse has moved in all.
motion_send :: proc "contextless" (w: ^Window, keep: u64) {
	if w.motion.kind != .None && ipc.event_push(&w.shared.events, w.motion, keep) {
		w.motion = {}
		sys.event_raise(w.peer)
	}
	if w.chosen.kind != .None && ipc.event_push(&w.shared.events, w.chosen) {
		w.chosen = {}
		sys.event_raise(w.peer)
	}
	for &stick in w.sticks {
		if stick.kind != .None && ipc.event_push(&w.shared.events, stick, keep) {
			stick = {}
			sys.event_raise(w.peer)
		}
	}
}

// Mouse events go to the window with the keys if the pointer is in it, or was when a button went down.
send_pointer :: proc "contextless" (event: ipc.Event) {
	event := event
	w := key_window()
	if w < 0 || (g_held == 0 && event.kind != .Button && window_at(g_pointer) != w && captor() != w) {
		return
	}
	if event.kind != .Wheel {
		event.x, event.y = i16(g_pointer.x - g_rect[w].x), i16(g_pointer.y - g_rect[w].y)
	}
	send(w, event)
}

border_dirty :: proc "contextless" (w: int) {
	if w < 0 || g_rect[w].w <= 0 || g_rect[w].h <= 0 {
		return
	}
	around := draw.inset(g_rect[w], -BORDER)
	ROUND :: theme.RADIUS_HIGH // rows with a corner
	dirty_add({around.x, around.y, around.w, ROUND})
	dirty_add({around.x, around.y + around.h - ROUND, around.w, ROUND})
	dirty_add({around.x, around.y + ROUND, BORDER, max(around.h - 2 * ROUND, 0)})
	dirty_add({around.x + around.w - BORDER, around.y + ROUND, BORDER, max(around.h - 2 * ROUND, 0)})
}

// Moves the keys to another tile, which gets those modifiers that are down.
focus :: proc "contextless" (w: int) {
	if on := monitor_showing(g_where[w]) if w >= 0 else -1; on >= 0 {
		monitor_go(on)
	}
	old := key_window()
	if old == w && g_focus[g_workspace] == w {
		return
	}
	hold_end(spent = false)
	focus_leave()
	g_focus[g_workspace] = w
	use_know(w)
	focus_enter()
	if g_full[g_workspace] == .None {
		border_dirty(old)
		border_dirty(w)
	} else {
		arrange()
	}
}

focus_leave :: proc "contextless" () {
	g_engaged = -1
	send(key_window(), {kind = .Blur})
}

focus_enter :: proc "contextless" () {
	if g_menu != .None || g_snip != .Off || g_lock.on || holds() { // that has the keys until it ends
		return
	}
	focus_tell(key_window(), g_typing)
}

focus_tell :: proc "contextless" (w: int, typing: keys.State) {
	send(w, {kind = .Focus, code = keys.locks(typing)})
	for i in u8(0) ..< 8 {
		if typing.modifiers & (1 << i) != 0 {
			send(w, {kind = .Key, code = KEY_MODIFIERS + i, down = true})
		}
	}
}

// Text of other programs, as we show it. So nobody can have us look for any character of the font.
ascii_keep :: proc "contextless" (text: []u8) {
	for &c in text {
		c = ' ' if c < ' ' else '?' if c > '~' else c
	}
}
