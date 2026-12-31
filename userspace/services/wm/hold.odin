package wm

import "base:intrinsics"
import "lib:fmt"
import "lib:ipc"
import "lib:ui"
import "lib:ui/keys"
import "lib:ui/theme"

/*
Whoever opens a program goes on typing before its window is there, and means that window. So from then on the keys wait
here, and the window of that very run gets them, as `init` names it. If it does not come, or the user turns to something
else, nobody gets them: a line that was meant for one program could do harm in another. [doc:services/05-wm#5] (5.32),
[doc:security#3] (3.36)
*/

// Our choices
HOLD_US       :: u64(5_000_000) // so long a window may take
HOLD_SIGN_US  :: u64(200_000) // most are there before that, and nothing in the bar flickers
HOLD_TOLD_US  :: u64(3_000_000)
HOLD_PAUSE_US :: LEAD_US // without a key for so long, the user has seen what became of the line
HOLD_KEYS     :: ipc.EVENTS_MOST - 32 // presses and releases: what fits into the queue of a new window, with what else is there
#assert(HOLD_KEYS + 16 <= ipc.EVENTS_MOST)

APPS_NOT_HELD :: bit_set[ipc.App; u64]{.Screenshot, .Guide, .Chooser, .Remind} // no window that gets the keys, or one for another program
APPS_OVER     :: bit_set[ipc.App; u64]{.Launcher, .Wallpapers}

Hold_Step :: enum {
	None, // `held` has what the launcher got and has not taken yet, if it is there
	Launcher, // it has said that it starts what the user chose, and has still to end
	Asked, // init was asked for `app`
	Spent, // what was held is gone, and the rest of that line goes nowhere either
}

Held_Key :: struct {
	event: ipc.Event,
	place: u64, // in the queue of the launcher, if that got it as well
}

Hold :: struct {
	step:      Hold_Step,
	app:       ipc.App,
	serial:    u32, // of the request
	run:       u32, // Launcher: what it has started itself, or 0
	under:     u32, // the window that had the focus
	came:      u32, // the last window that came since
	workspace: int,
	begun_us:  u64,
	until_us:  u64,
	told_us:   u64, // until then the bar says that something was dropped
	held:      [HOLD_KEYS]Held_Key,
	count:     int,
	presses:   int, // of those, without modifiers
	lost:      bool, // there were more
}

g_hold: Hold

holds :: proc "contextless" () -> bool {
	return g_hold.step != .None
}

// -- Beginning --

// The user opens an app. Returns the number for its request, or 0 if the keys go on to where they go now.
hold_begin :: proc "contextless" (app: ipc.App) -> u32 {
	h := &g_hold
	follows := h.step == .Launcher && h.run == 0
	if app in APPS_NOT_HELD || (g_overlay >= 0 && !follows) || g_menu != .None || g_snip != .Off || g_lock.on {
		return 0
	}
	if !follows {
		hold_end(spent = false)
		hold_start()
	}
	h.step, h.app = .Asked, app
	h.serial = max(h.serial + 1, 1)
	return h.serial
}

@(private = "file")
hold_start :: proc "contextless" () {
	h := &g_hold
	focus_leave()
	h.under, h.came, h.workspace = id_of(focused()), 0, g_workspace
	h.begun_us = ipc.now_us()
	h.until_us, h.told_us = h.begun_us + HOLD_US, 0
}

// The launcher says that it begins with what the user chose. All that it has not taken by now was typed after that. Our
// own copy of it is what counts, so it can only say from where on. Read all messages first: init tells of a window before
// whoever started the program learns its number.
launcher_look :: proc "contextless" () {
	h := &g_hold
	if !is_launcher(g_overlay) || h.step != .None {
		return
	}
	w := &g_windows[g_overlay]
	begins := intrinsics.atomic_load(&w.shared.begins)
	if begins == w.begins {
		return
	}
	w.begins = begins
	run := intrinsics.volatile_load(&w.shared.begun)
	if run != 0 && run <= g_launcher { // it cannot have started that
		return
	}
	held_trim(w)
	hold_start()
	h.step, h.run = .Launcher, run
	if h.lost {
		hold_end(spent = true)
	}
}

// It has ended. If it has only said what we should open, that was asked for by now.
launcher_left :: proc "contextless" () {
	if g_hold.step == .Launcher && g_hold.run == 0 {
		hold_end(spent = true)
	}
}

// -- The keys --

// Where a key goes that is not for us.
key_send :: proc "contextless" (event: ipc.Event) {
	h := &g_hold
	switch h.step {
	case .Spent:
		if event.down {
			h.until_us = ipc.now_us() + HOLD_PAUSE_US
		}
		return
	case .Launcher, .Asked:
		if !held_add({event = event}) {
			hold_end(spent = true)
		}
		return
	case .None:
	}
	w := key_window()
	if !is_launcher(w) {
		send(w, event)
		return
	}
	queue := &g_windows[w].shared.events
	before := intrinsics.atomic_load(&queue.pushed)
	send(w, event)
	after := intrinsics.atomic_load(&queue.pushed)
	held_trim(&g_windows[w])
	h.lost ||= after == before || !held_add({event, after - 1})
}

is_launcher :: proc "contextless" (w: int) -> bool {
	return w >= 0 && w == g_overlay && g_launcher != 0 && g_windows[w].id == g_launcher
}

@(private = "file")
is_modifier :: proc "contextless" (event: ipc.Event) -> bool {
	return event.code >= KEY_MODIFIERS && event.code < KEY_MODIFIERS + 8
}

@(private = "file")
is_press :: proc "contextless" (event: ipc.Event) -> bool {
	return bool(event.down) && !is_modifier(event)
}

@(private = "file")
held_add :: proc "contextless" (key: Held_Key) -> bool {
	h := &g_hold
	if h.count == len(h.held) {
		return false
	}
	h.held[h.count] = key
	h.count += 1
	h.presses += 1 if is_press(key.event) else 0
	return true
}

// Forgets what the launcher has taken.
@(private = "file")
held_trim :: proc "contextless" (w: ^Window) {
	h := &g_hold
	taken, gone := intrinsics.atomic_load(&w.shared.events.popped), 0
	for gone < h.count && h.held[gone].place < taken {
		h.presses -= 1 if is_press(h.held[gone].event) else 0
		gone += 1
	}
	if gone > 0 {
		copy(h.held[:], h.held[gone:h.count])
		h.count -= gone
		intrinsics.mem_zero_volatile(raw_data(h.held[h.count:]), gone * size_of(Held_Key))
	}
	if h.count == 0 {
		h.lost = false
	}
}

// They can be a password.
@(private = "file")
held_forget :: proc "contextless" () {
	h := &g_hold
	intrinsics.mem_zero_volatile(&h.held, size_of(h.held))
	h.count, h.presses, h.lost = 0, 0, false
}

// -- Ending --

// init has answered the request with that number. It has told of the window before that, so it is there now or never comes.
hold_know :: proc "contextless" (serial, run: u32) {
	h := &g_hold
	if h.step != .Asked || serial != h.serial {
		return
	}
	messages_read()
	if h.step == .Asked && !hold_give(run) {
		hold_end(spent = true)
	}
}

// The request with that number has failed.
hold_failed :: proc "contextless" (serial: u32) {
	if serial != 0 && serial == g_hold.serial && g_hold.step == .Asked {
		hold_end(spent = true)
	}
}

// Gives the window of that run what was typed for it. False if it is not the one that has the keys now.
@(private = "file")
hold_give :: proc "contextless" (run: u32) -> bool {
	h, w := &g_hold, key_window()
	if w < 0 || run == 0 || g_windows[w].id != run || !undisturbed() {
		return false
	}
	// It begins with the modifiers and locks as they were before the first of these keys.
	before := g_typing
	#reverse for key in h.held[:h.count] {
		e := key.event
		switch {
		case is_modifier(e):
			bit := u8(1) << (e.code - KEY_MODIFIERS)
			before.modifiers = before.modifiers &~ bit if e.down else before.modifiers | bit
		case bool(e.down) && e.code == keys.KEY_CAPS_LOCK: before.caps_lock = !before.caps_lock
		case bool(e.down) && e.code == keys.KEY_NUM_LOCK:  before.pad_moves = !before.pad_moves
		}
	}
	send(w, {kind = .Blur})
	focus_tell(w, before)
	h.step = .None
	for &key in h.held[:h.count] {
		send(w, key.event)
		key.place = intrinsics.atomic_load(&g_windows[w].shared.events.pushed) - 1
	}
	if !is_launcher(w) { // which may start something with an Enter among them, and leave the rest
		held_forget()
	}
	return true
}

// Drops what is held. With `spent` the user has not done that, and is perhaps in the middle of a line, whose rest goes
// nowhere until they pause.
hold_end :: proc "contextless" (spent: bool) {
	h := &g_hold
	if h.step == .None {
		return
	}
	now, dropped := ipc.now_us(), h.step != .Spent && (h.presses > 0 || h.lost)
	held_forget()
	h.step = .None
	if dropped {
		h.told_us = now + HOLD_TOLD_US
		if g_strips[g_monitor].rect.w == 0 { // there is no bar to say it
			tell("keyboard", "What you typed was dropped, as no window came for it", false)
		}
		if spent {
			h.step, h.until_us = .Spent, now + HOLD_PAUSE_US
			return
		}
	}
	focus_enter()
}

// Nothing has come between the user and the window that they wait for.
@(private = "file")
undisturbed :: proc "contextless" () -> bool {
	h, on := &g_hold, id_of(focused())
	if g_menu != .None || g_snip != .Off || g_lock.on || g_workspace != h.workspace && on != h.came {
		return false
	}
	if g_overlay >= 0 && !is_launcher(g_overlay) && (h.step != .Asked || h.app not_in APPS_OVER || is_chooser(&g_windows[g_overlay])) {
		return false
	}
	return on == h.under || on == h.came
}

hold_look :: proc "contextless" (now: u64) {
	h := &g_hold
	if w := g_overlay; h.step == .None && is_launcher(w) && intrinsics.atomic_load(&g_windows[w].shared.begins) != g_windows[w].begins {
		messages_read()
		launcher_look()
	}
	switch h.step {
	case .None:
		if h.count > 0 && !is_launcher(g_overlay) {
			held_forget()
		}
	case .Spent:
		if now >= h.until_us {
			hold_end(spent = false)
		}
	case .Launcher, .Asked:
		switch {
		case now >= h.until_us, !undisturbed():
			hold_end(spent = true)
		case h.step == .Launcher && h.run != 0 && g_overlay < 0: // it is gone, and what it started can only be here already
			if !hold_give(h.run) {
				hold_end(spent = true)
			}
		}
	}
}

// When hold_look or the bar has something to do, or 0.
hold_next_us :: proc "contextless" (now: u64) -> u64 {
	h := &g_hold
	switch {
	case h.step == .Spent: return h.until_us
	case h.step != .None:  return h.begun_us + HOLD_SIGN_US if now < h.begun_us + HOLD_SIGN_US else h.until_us
	case h.told_us > now:  return h.told_us
	}
	return 0
}

@(private = "file")
id_of :: proc "contextless" (w: int) -> u32 {
	return g_windows[w].id if w >= 0 else 0
}

// -- What the bar says of it --

Hold_Sign :: enum {
	None,
	Opens,
	Keeps, // and keys wait for it
	Dropped,
}

hold_sign :: proc "contextless" () -> (sign: Hold_Sign, app: string) {
	h, now := &g_hold, ipc.now_us()
	if h.step == .Launcher || h.step == .Asked {
		if now >= h.begun_us + HOLD_SIGN_US {
			return .Keeps if h.presses > 0 else .Opens, ipc.app_names[h.app] if h.step == .Asked else ""
		}
		return
	}
	return .Dropped if now < h.told_us else .None, ""
}

// In the middle of the bar, in place of what plays.
hold_draw :: proc "contextless" (s: ^Strip, area: Rect, b: ^Bar) {
	c := &s.ui
	bytes: [80]u8
	text, short := "What you typed was dropped", "dropped"
	if b.hold != .Dropped {
		name := b.opening if b.opening != "" else "a program"
		text = fmt.bprintf(bytes[:], "opening %s, your keys wait for it" if b.hold == .Keeps else "opening %s", name)
		short = text[:len("opening")]
	}
	room := 2 * min(s.rect.w / 2 - area.x, area.x + area.w - s.rect.w / 2)
	if ui.columns(c, len(text) + 2) > room {
		text = short
	}
	w := ui.columns(c, len(text) + 2)
	if w > room {
		return
	}
	r := Rect{(s.rect.w - w) / 2, 0, w, s.rect.h}
	pill_draw(s, .Playing, r)
	ui.label(c, r, text, theme.WARN if b.hold == .Dropped else theme.FG, .Center)
}