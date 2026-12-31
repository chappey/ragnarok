package wm

import "base:intrinsics"
import "lib:draw"
import "lib:ipc"
import "lib:system/settings"
import "lib:time"
import "lib:ui"
import "lib:ui/theme"

/*
What programs have to say to a user who may not look at them: for a while at the top right of the screen, and in a
list that Super+N shows. One that has no window says it by its status when it ends. [doc:services/05-wm#5] (5.17)
*/

// Our choices
TOASTS        :: 4 // on the screen at once
TOASTS_OF_ONE :: 2 // of the same window, so that it cannot cover the others
TOAST_US      :: u64(5_000_000)
TOAST_COLUMNS :: 44
TOAST_ROWS    :: 3 // of the text
TOLD          :: 24 // that are remembered

// What it is about, which is where a click on it leads
Told_Kind :: enum u8 {
	Window,
	Day, // the calendar, today
	Rings, // something that can be heard, until the click
}

Told :: struct {
	kind:         Told_Kind,
	title:        [32]u8, // of the window
	title_count:  int,
	text:         [ipc.NOTE_BYTES]u8,
	count:        int,
	failed:       bool,
	window:       u32, // 0: none
	unix:         i64,
}

Toast :: struct {
	told:     Told,
	until_us: u64,
	rect:     Rect,
	buffer:   ipc.Buffer,
}

g_told: [TOLD]Told // the newest first
g_told_count: int
g_toasts: [TOASTS]Toast // the oldest first, and at the top
g_toast_count: int
g_told_unread: bool // some of them came while nobody looked at the list
g_quiet: bool // they only go to the list
g_toast_press: bool // a button went down on one, and is none for the window below

// Takes what a window says.
notes_look :: proc "contextless" (w: ^Window) {
	notes := intrinsics.atomic_load(&w.shared.notes)
	for left := min(notes - w.notes, ipc.NOTES); left > 0; left -= 1 {
		note := intrinsics.volatile_load(&w.shared.note[(notes - left) % ipc.NOTES])
		title := intrinsics.volatile_load(&w.shared.title)
		tell(string(title[:min(w.shared.title_count, len(title))]), string(note.text[:min(note.count, len(note.text))]), bool(note.failed), w.id)
	}
	w.notes = notes
}

tell :: proc "contextless" (title, text: string, failed: bool, window: u32 = 0, kind := Told_Kind.Window) {
	t := Told{kind = kind, failed = failed, window = window, unix = ipc.now_unix()}
	t.title_count, t.count = copy(t.title[:], title), copy(t.text[:], text)
	ascii_keep(t.title[:t.title_count])
	ascii_keep(t.text[:t.count])
	copy(g_told[1:], g_told[:TOLD - 1])
	g_told[0], g_told_count = t, min(g_told_count + 1, TOLD)
	if g_menu == .Notes {
		g_menu_list.count = g_told_count
		menu_draw()
	} else {
		g_told_unread = true
	}
	if g_menu == .Notes || g_quiet && kind != .Rings {
		return
	}
	same, oldest, least := 0, -1, 0
	for toast, i in g_toasts[:g_toast_count] {
		if least == i && toast.told.kind == .Rings { // it can be heard, so it can be seen
			least = i + 1
		}
		if window != 0 && toast.told.window == window {
			same += 1
			oldest = i if oldest < 0 else oldest
		}
	}
	if same >= TOASTS_OF_ONE {
		toast_drop(oldest)
	} else if g_toast_count == TOASTS {
		toast_drop(least % TOASTS)
	}
	toast := &g_toasts[g_toast_count]
	g_toast_count += 1
	toast.told, toast.until_us = t, max(u64) if kind == .Rings else ipc.now_us() + TOAST_US
	toast_paint(toast)
	toasts_place()
}

toast_drop :: proc "contextless" (index: int) {
	card_dirty(g_toasts[index].rect)
	gone := g_toasts[index].buffer // the memory stays
	copy(g_toasts[index:], g_toasts[index + 1:g_toast_count])
	g_toast_count -= 1
	g_toasts[g_toast_count] = {buffer = gone}
	toasts_place()
}

// Has memory for as many as there can be, before it is short: that is when they are needed most.
toasts_reserve :: proc "contextless" () {
	w, h := toast_size(TOAST_ROWS)
	for &toast in g_toasts {
		ipc.buffer_fit(&toast.buffer, w * h)
	}
}

@(private = "file")
toast_size :: proc "contextless" (rows: int) -> (w, h: int) {
	return toast_columns() * g_text.width + 4 * theme.PADDING, (rows + 1) * (g_text.height + theme.GAP_IN / 2) + 4 * theme.PADDING
}

@(private = "file")
toast_columns :: proc "contextless" () -> int {
	return clamp(monitor_rect().w / 2 / g_text.width - 4, 8, TOAST_COLUMNS)
}

// For another size of the screen or of the text, or other colors.
toasts_fit :: proc "contextless" () {
	for &toast in g_toasts[:g_toast_count] {
		toast_paint(&toast)
	}
	toasts_place()
}

@(private = "file")
toasts_place :: proc "contextless" () {
	y, on := area(g_workspace_under).y, monitor_rect()
	if !g_settings.bar_bottom && (g_menu == .Sound || g_menu == .Month || g_menu == .Wifi) { // it hangs there
		y = g_menu_rect.y + g_menu_rect.h + theme.GAP_OUT
	}
	for &toast in g_toasts[:g_toast_count] {
		r := Rect{on.x + on.w - theme.GAP_OUT - toast.rect.w, y, toast.rect.w, toast.rect.h}
		if r != toast.rect {
			card_dirty(toast.rect)
			toast.rect = r
		}
		card_dirty(r)
		y += r.h + theme.GAP_OUT
	}
}

// Drops those whose time is over, and tells when that is for the next.
toasts_look :: proc "contextless" (now: u64) -> (next: u64) {
	for i := 0; i < g_toast_count; {
		if now >= g_toasts[i].until_us {
			toast_drop(i)
		} else {
			i += 1
		}
	}
	next = max(u64)
	for toast in g_toasts[:g_toast_count] {
		next = min(next, toast.until_us)
	}
	return
}

toast_at :: proc "contextless" (p: [2]int) -> int {
	for toast, i in g_toasts[:g_toast_count] {
		if draw.contains(toast.rect, p) {
			return i
		}
	}
	return -1
}

// Goes to what it is about.
told_go :: proc "contextless" (kind: Told_Kind, window: u32) {
	switch kind {
	case .Window: window_go(window)
	case .Day:    calendar_show(today_read())
	case .Rings:
	}
}

// The left button goes there, any other only ends it. True if the event was for a toast.
toast_button :: proc "contextless" (event: ipc.Event) -> bool {
	if !event.down {
		was := g_toast_press
		g_toast_press &&= g_held > 0
		return was
	}
	at := toast_at(g_pointer)
	if at < 0 || g_held > 1 {
		return g_toast_press
	}
	kind, window := g_toasts[at].told.kind, g_toasts[at].told.window
	g_toast_press = true
	toast_drop(at)
	if kind == .Rings {
		agenda_hush()
	}
	if event.code == 1 {
		told_go(kind, window)
	}
	return true
}

// Whether one is over a part of the screen.
toasts_cover :: proc "contextless" (r: Rect) -> bool {
	for toast in g_toasts[:g_toast_count] {
		if !draw.is_empty(draw.intersect(draw.inset(toast.rect, -SHADOW), r)) {
			return true
		}
	}
	return false
}

toasts_draw :: proc "contextless" (to: draw.Surface) {
	for toast in g_toasts[:g_toast_count] {
		r := toast.rect
		shadow_draw(to, r)
		draw.blit(to, r.x, r.y, draw.surface(toast.buffer.pixels, r.w, r.w, r.h), {0, 0, r.w, r.h}, theme.RADIUS_HIGH)
	}
}

@(private = "file")
toast_paint :: proc "contextless" (toast: ^Toast) {
	t := &toast.told
	columns := toast_columns()
	lines: [TOAST_ROWS]string
	count := 0
	for rest := string(t.text[:t.count]); len(rest) > 0 && count < TOAST_ROWS; count += 1 {
		end := min(len(rest), columns)
		if end < len(rest) {
			for i := end; i > 0; i -= 1 {
				if rest[i] == ' ' {
					end = i
					break
				}
			}
		}
		lines[count] = rest[:end]
		rest = rest[end + 1 if end < len(rest) && rest[end] == ' ' else end:]
	}
	line := g_text.height + theme.GAP_IN / 2
	pad := 2 * theme.PADDING
	card_dirty(toast.rect)
	w, h := toast_size(count)
	toast.rect.w, toast.rect.h = w, h
	ipc.buffer_fit(&toast.buffer, w * h)

	@(static) c: ui.Context
	ui.begin(&c, draw.surface(toast.buffer.pixels, w, w, h), &g_text)
	card_draw(c.surface, c.surface.clip, theme.ERR if t.failed else theme.LINE)
	area := draw.inset({0, 0, w, h}, pad)
	ui.label(&c, draw.split_top(&area, line), told_title(t), theme.ERR if t.failed else theme.ACCENT)
	for text in lines[:count] {
		ui.label(&c, draw.split_top(&area, line), text, theme.FG_HI)
	}
	ui.end(&c)
}

@(private = "file")
told_title :: proc "contextless" (t: ^Told) -> string {
	if t.title_count > 0 {
		return string(t.title[:t.title_count])
	}
	return "It did not work" if t.failed else "Done"
}

// -- The list --

// One line for a row of the menu.
told_line :: proc "contextless" (index: int, line: ^ui.Phrase) {
	t := &g_told[index]
	date := time.date_with_offset(t.unix, settings.offset_at(&g_settings, t.unix))
	text: [time.TEXT_BYTES]u8
	ui.phrase_add(line, time.clock_text(text[:], date, g_settings.hour_24, aligned = true), "  ")
	if t.title_count > 0 {
		ui.phrase_add(line, string(t.title[:t.title_count]), ": ")
	}
	ui.phrase_add(line, string(t.text[:t.count]))
}

told_clear :: proc "contextless" () {
	g_told_count, g_told_unread = 0, false
	toasts_clear()
}

toasts_clear :: proc "contextless" () {
	for g_toast_count > 0 {
		if g_toasts[g_toast_count - 1].told.kind == .Rings {
			agenda_hush() // the user looks at the list, or does not want to hear it
		}
		toast_drop(g_toast_count - 1)
	}
}

quiet_toggle :: proc "contextless" () {
	g_quiet = !g_quiet
	if g_quiet {
		toasts_clear()
	}
}
