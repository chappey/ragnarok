/*
World clocks, alarms, a stopwatch and timers. [doc:services/44-clock#44]

  clock.odin   the loop, the keys, and when to wake
  view.odin    the window, the stopwatch, and the timers
  world.odin   the time here and in the cities, and which ones
  alarms.odin  the alarms, and what is kept of the timers once the window is closed
  timers.odin  how the stopwatch and the timers count
  face.odin    a face with hands
  digits.odin  digits of any size
*/
package clock

import "lib:ipc"
import "lib:system/alarms"
import "lib:time"
import "lib:ui"
import "lib:ui/app"
import "lib:ui/keys"

Tab :: enum {
	World,
	Alarm,
	Stopwatch,
	Timer,
}

// What a key or a button does.
Action :: enum {
	None,
	World,
	Alarm,
	Stopwatch,
	Timer,
	Toggle, // start or pause, whichever of the two is on show, or an alarm on or off
	Lap,
	Reset,
	Preset_1,
	Preset_2,
	Preset_3,
	Minute_More,
	Minute_Less,
	Seconds_More,
	Seconds_Less,
	Pomodoro,
	New,
	Change, // name and time of the timer on show
	Delete,
	Next,
	Previous,
	Cities, // choose them, or be done with that
	City, // show the picked one, or leave it out
	Save, // what is typed
	Cancel,
}

Typing :: enum {
	None,
	New,
	Change,
	New_Alarm,
	Change_Alarm,
}

PICTURE_US :: u64(1_000_000 / 30) // our choice: of a stopwatch that runs
BLINK_US   :: SECOND / 2
STEP_US    :: i64(10 * SECOND)
TIMERS_MOST :: 8 // our choice

@(rodata)
CITIES_AT_FIRST := [?]string{"Los Angeles", "Chicago", "New York", "Sao Paulo", "UTC", "London", "Berlin", "Dubai", "Kolkata", "Shanghai", "Tokyo", "Sydney"} // our choice
@(rodata)
presets_us := [3]u64{5 * MINUTE, 15 * MINUTE, 25 * MINUTE}

g_ui: ui.Context
g_tab: Tab
g_tab_before: Tab // where it was when the timer began to ring
g_stopwatch: Stopwatch
g_timers := [TIMERS_MOST]Timer{0 = {total_us = 5 * MINUTE}}
g_rung_unix: [TIMERS_MOST]i64 // when each was at 0
g_timer_list := ui.List{count = 1} // the picked one is on show
g_typing: Typing
g_typed: ui.Field
g_message: string // why it cannot be so, until the next key
g_laps := ui.List{plain = true}
g_shown: [len(time.CITIES)]bool // these cities
g_cities := ui.List{plain = true} // of those
g_choosing: bool
g_choice := ui.List{count = len(time.CITIES)} // of all
g_now_us: u64 // the time that the last picture shows

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.g_closes = .Later
	app.open(start, "clock")
	alarms_open()
	for name in CITIES_AT_FIRST {
		if at, ok := time.city_find(name); ok {
			g_shown[at] = true
		}
	}
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			if rings_any() && (event.kind == .Key && key != 0 || event.kind == .Button && event.down) {
				ring_stop() // and nothing else: whoever stops it did not look at what is on show
				stale = true
				continue
			}
			stale |= ui.event(&g_ui, event)
			if key != 0 {
				key_take(key, event.kind == .None)
				stale = true
			}
			if event.kind == .Button {
				window_draw()
			}
			if event.kind == .Paste && g_typing != .None {
				ui.field_paste(&g_typed, ipc.clip_pasted())
				stale = true
			}
		}
		if app.g_closes == .Wished {
			leave()
		}
		stale |= alarms_look()
		rang := rings_any()
		for &t, i in timers_now() {
			if timer_look(&t, ipc.now_us()) {
				ring_changed(i, rang)
				rang |= t.state == .Ringing
				stale = true
			}
		}
		if rings_any() {
			alarms.chime_feed(app.g_sound, app.g_sound_peer)
		}
		if stale || idle { // waking for nothing means that it is time for the next picture, or a new size
			window_draw()
		}
		app.wait(next_us())
	}
}

// When the picture will be another one by itself, or the timer is over. 0: never
next_us :: proc "contextless" () -> (next: u64) {
	switch g_tab {
	case .World, .Alarm: next = (g_now_us / SECOND + 1) * SECOND // all clocks change with this one, see ipc.now_unix
	case .Stopwatch:
		if g_stopwatch.runs {
			next = g_now_us + PICTURE_US
		}
	case .Timer:
	}
	for &t in timers_now() {
		at: u64
		#partial switch t.state {
		case .Running:
			at = t.end_us
			if left := seconds_left(timer_rest(&t, g_now_us)); g_tab == .Timer && left > 0 {
				at -= (left - 1) * SECOND // each is on show, with its seconds
			}
		case .Ringing: at = t.end_us + ((g_now_us - min(t.end_us, g_now_us)) / BLINK_US + 1) * BLINK_US
		case:          continue
		}
		next = min(next, at) if next != 0 else at
	}
	return
}

timers_now :: proc "contextless" () -> []Timer {
	return g_timers[:g_timer_list.count]
}

// The one on show
timer_now :: proc "contextless" () -> ^Timer {
	return &g_timers[g_timer_list.picked]
}

rings_any :: proc "contextless" () -> bool {
	for t in timers_now() {
		if t.state == .Ringing {
			return true
		}
	}
	return false
}

// A timer begins to ring, or nobody came. It shows itself, wherever the user is. `rang` is whether another one did.
ring_changed :: proc "contextless" (index: int, rang: bool) {
	t := &g_timers[index]
	if t.state != .Ringing {
		if !rings_any() {
			ipc.window_title("clock")
		}
		return
	}
	g_rung_unix[index] = ipc.now_unix()
	if !rang {
		g_tab_before = g_tab
	}
	g_tab, g_timer_list.picked = .Timer, index
	g_typing = .None if g_typing == .Change else g_typing // that was about another one
	ipc.window_title("clock: time is up")
	switch {
	case t.pomodoro && t.is_break: ipc.window_note("The break is over")
	case t.pomodoro:               ipc.window_note("Time for a break of 5 minutes")
	case t.name_count > 0:         ipc.window_note(timer_name(t), ": the time is up")
	case:                          ipc.window_note("The time is up")
	}
	alarms.chime_start(app.g_sound, app.g_sound_peer, rang)
}

// All that ring, as they make one sound. A Pomodoro goes on with the break, or with work.
ring_stop :: proc "contextless" () {
	alarms.chime_stop(app.g_sound)
	now := ipc.now_us()
	for &t in timers_now() {
		if t.state != .Ringing {
			continue
		}
		if t.pomodoro {
			pomodoro_next(&t, now)
		} else {
			timer_toggle(&t, now)
		}
	}
	g_tab = g_tab_before
	ipc.window_title("clock")
}

key_take :: proc "contextless" (key: keys.Key, repeats: bool) {
	g_message = ""
	if g_typing != .None {
		switch key {
		case keys.ENTER:  act(.Save)
		case keys.ESCAPE: act(.Cancel)
		case:             ui.field_key(&g_typed, key)
		}
		return
	}
	if g_tab == .World && g_choosing {
		switch key {
		case ' ', keys.ENTER:               act(.City)
			return
		case 'c', 'q', keys.ESCAPE:         act(.Cities)
			return
		}
		if ui.list_key(&g_choice, key) {
			return
		}
	} else if g_tab == .Timer { // the keys that may repeat
		switch key {
		case 'k', '+', '=', keys.UP: act(.Minute_More)
		case 'j', '-', keys.DOWN:    act(.Minute_Less)
		case 'l', keys.RIGHT:        act(.Seconds_More)
		case 'h', keys.LEFT:         act(.Seconds_Less)
		}
	} else if ui.list_key(&g_laps if g_tab == .Stopwatch else &g_alarm_list if g_tab == .Alarm else &g_cities, key) {
		return
	}
	if repeats {
		return
	}
	switch key {
	case keys.TAB:              act(Action(int(Action.World) + (int(g_tab) + (len(Tab) - 1 if app.shift_held() else 1)) % len(Tab)))
	case 'w':              act(.World)
	case 'a':              act(.Alarm)
	case 's':              act(.Stopwatch)
	case 't':              act(.Timer)
	case ' ', keys.ENTER:  act(.Toggle)
	case 'l':              act(.Lap)
	case 'r':              act(.Reset)
	case '1' ..= '3':
		if g_tab == .Timer {
			act(Action(int(Action.Preset_1) + int(key - '1')))
		}
	case 'c':
		if g_tab == .World {
			act(.Cities)
		}
	case 'q', keys.ESCAPE: leave()
	}
	if g_tab == .Alarm {
		switch key {
		case 'n':              act(.New)
		case 'e':              act(.Change)
		case 'd', keys.DELETE: act(.Delete)
		}
	}
	if g_tab == .Timer {
		switch key {
		case 'p':                 act(.Pomodoro)
		case 'n':                 act(.New)
		case 'e':                 act(.Change)
		case 'd', keys.DELETE:    act(.Delete)
		case ']', keys.PAGE_DOWN: act(.Next)
		case '[', keys.PAGE_UP:   act(.Previous)
		}
	}
}

act :: proc "contextless" (action: Action) {
	now, t := ipc.now_us(), timer_now()
	switch action {
	case .None:
	case .World:     g_tab = .World
	case .Alarm:     g_tab = .Alarm
	case .Stopwatch: g_tab = .Stopwatch
	case .Timer:     g_tab = .Timer
	case .Toggle:
		#partial switch g_tab {
		case .Alarm:     alarm_toggle()
		case .Stopwatch: stopwatch_toggle(&g_stopwatch, now)
		case .Timer:
			if t.pomodoro && t.state == .Over { // nobody came at the end of this round
				pomodoro_next(t, now)
			} else {
				timer_toggle(t, now)
			}
		}
	case .Lap:
		if g_tab == .Stopwatch {
			stopwatch_lap(&g_stopwatch, now)
			g_laps.top = 0 // where the new one is
		}
	case .Reset:
		#partial switch g_tab {
		case .Stopwatch: g_stopwatch = {}
		case .Timer:
			t.state = .Ready
			if t.pomodoro {
				t^ = pomodoro_make()
			}
		}
	case .Preset_1, .Preset_2, .Preset_3:
		if t.pomodoro { // it is a plain one from here on
			t^ = {}
		}
		t.state, t.total_us = .Ready, presets_us[int(action) - int(Action.Preset_1)]
	case .Minute_More:  timer_change(t, now, i64(MINUTE))
	case .Minute_Less:  timer_change(t, now, -i64(MINUTE))
	case .Seconds_More: timer_change(t, now, STEP_US)
	case .Seconds_Less: timer_change(t, now, -STEP_US)
	case .Pomodoro:
		for other, i in timers_now() {
			if other.pomodoro {
				g_timer_list.picked = i // one is enough
				return
			}
		}
		timer_add(pomodoro_make())
	case .New:
		if g_tab == .Alarm {
			alarm_begin(.New_Alarm)
			return
		}
		if g_timer_list.count == TIMERS_MOST {
			g_message = "8 timers at most: d deletes one"
			return
		}
		g_typed, g_typing = {}, .New
	case .Change:
		if g_tab == .Alarm {
			alarm_begin(.Change_Alarm)
			return
		}
		g_typed, g_typing = {}, .Change
		ui.field_set(&g_typed, timer_name(t))
	case .Delete:
		if g_tab == .Alarm {
			alarm_delete()
			return
		}
		if g_timer_list.count == 1 { // there is always one
			g_timers[0] = {total_us = presets_us[0]}
			return
		}
		at := g_timer_list.picked
		copy(g_timers[at:], g_timers[at + 1:g_timer_list.count])
		copy(g_rung_unix[at:], g_rung_unix[at + 1:g_timer_list.count])
		g_timer_list.count -= 1
		g_timer_list.picked = min(at, g_timer_list.count - 1)
	case .Next:     g_timer_list.picked = (g_timer_list.picked + 1) % g_timer_list.count
	case .Previous: g_timer_list.picked = (g_timer_list.picked + g_timer_list.count - 1) % g_timer_list.count
	case .Cities:   g_choosing = !g_choosing
	case .City:     g_shown[g_choice.picked] = !g_shown[g_choice.picked]
	case .Cancel:   g_typing = .None
	case .Save:
		if g_typing == .New_Alarm || g_typing == .Change_Alarm {
			alarm_save()
		} else {
			typing_save(now)
		}
	}
}

timer_add :: proc "contextless" (t: Timer) {
	if g_timer_list.count == TIMERS_MOST {
		g_message = "8 timers at most: d deletes one"
		return
	}
	g_timers[g_timer_list.count] = t
	g_timer_list.picked = g_timer_list.count
	g_timer_list.count += 1
}

// A new one starts at once: nobody types it for later. Without a time a changed one goes on.
typing_save :: proc "contextless" (now: u64) {
	name, us, ok := timer_parse(ui.field_text(&g_typed))
	if !ok || us == 0 && g_typing == .New {
		g_message = "A name and a time up to a day: Tea 4, 1:30, or Bread 1h15m"
		return
	}
	new: Timer
	if g_typing == .Change {
		new = timer_now()^
	}
	new.name, new.name_count = {}, 0
	new.name_count = copy(new.name[:], name)
	if us > 0 {
		new.pomodoro, new.is_break = false, false
		new.state, new.total_us = .Ready, us
	}
	if g_typing == .New {
		timer_toggle(&new, now)
		timer_add(new)
	} else {
		timer_now()^ = new
	}
	g_typing = .None
}

// A click on a button in the picture changes what it should show.
window_draw :: proc "contextless" () {
	for action := view_draw(); action != .None; action = view_draw() {
		act(action)
	}
}
