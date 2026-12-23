/*
World clocks, a stopwatch and a timer. Services 44

  clock.odin   the loop, the keys, and when to wake
  view.odin    the window
  zones.odin   the cities and their daylight saving time
  timers.odin  how the stopwatch and the timer count
  digits.odin  digits of any size
  chime.odin   the sound of the timer
*/
package clock

import "lib:app"
import "lib:ipc"
import "lib:keys"
import "lib:ui"

Tab :: enum {
	World,
	Stopwatch,
	Timer,
}

// What a key or a button does.
Action :: enum {
	None,
	World,
	Stopwatch,
	Timer,
	Toggle, // start or pause, whichever of the two is on show
	Lap,
	Reset,
	Preset_1,
	Preset_2,
	Preset_3,
	Minute_More,
	Minute_Less,
	Seconds_More,
	Seconds_Less,
}

PICTURE_US :: u64(1_000_000 / 30) // our choice: of a stopwatch that runs
BLINK_US   :: SECOND / 2
STEP_US    :: i64(10 * SECOND)

@(rodata)
presets_us := [3]u64{5 * MINUTE, 15 * MINUTE, 25 * MINUTE}

g_ui: ui.Context
g_tab: Tab
g_tab_before: Tab // where it was when the timer began to ring
g_stopwatch: Stopwatch
g_timer := Timer{total_us = 5 * MINUTE}
g_rung_unix: i64 // when the timer was at 0
g_laps := ui.List{plain = true}
g_cities := ui.List{plain = true, count = len(cities)}
g_now_us: u64 // the time that the last picture shows

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "clock")
	for {
		stale, idle := false, true
		for event, key in app.next() {
			idle = false
			if g_timer.state == .Ringing && (event.kind == .Key && key != 0 || event.kind == .Button && event.down) {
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
		}
		if timer_look(&g_timer, ipc.now_us()) {
			ring_changed()
			stale = true
		}
		if g_timer.state == .Ringing {
			chime_feed()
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
	case .World: next = (g_now_us / SECOND + 1) * SECOND // all clocks change with this one, see ipc.now_unix
	case .Stopwatch:
		if g_stopwatch.runs {
			next = g_now_us + PICTURE_US
		}
	case .Timer:
		if left := seconds_left(timer_rest(&g_timer, g_now_us)); g_timer.state == .Running && left > 0 {
			next = g_timer.end_us - (left - 1) * SECOND
		}
	}
	#partial switch g_timer.state {
	case .Running: next = min(next, g_timer.end_us) if next != 0 else g_timer.end_us
	case .Ringing: next = g_timer.end_us + ((g_now_us - g_timer.end_us) / BLINK_US + 1) * BLINK_US
	}
	return
}

// It shows itself, wherever the user is.
ring_changed :: proc "contextless" () {
	if g_timer.state != .Ringing { // nobody came
		ipc.window_title("clock")
		return
	}
	g_rung_unix = ipc.now_unix()
	g_tab_before, g_tab = g_tab, .Timer
	ipc.window_title("clock: time is up")
	ipc.window_note("The time is up")
	chime_start()
}

ring_stop :: proc "contextless" () {
	chime_stop()
	timer_toggle(&g_timer, ipc.now_us())
	g_tab = g_tab_before
	ipc.window_title("clock")
}

key_take :: proc "contextless" (key: keys.Key, repeats: bool) {
	if g_tab == .Timer { // the keys that may repeat
		switch key {
		case 'k', '+', '=', keys.UP: act(.Minute_More)
		case 'j', '-', keys.DOWN:    act(.Minute_Less)
		case 'l', keys.RIGHT:        act(.Seconds_More)
		case 'h', keys.LEFT:         act(.Seconds_Less)
		}
	} else if ui.list_key(&g_laps if g_tab == .Stopwatch else &g_cities, key) {
		return
	}
	if repeats {
		return
	}
	switch key {
	case keys.TAB:         g_tab = Tab((int(g_tab) + 1) % len(Tab))
	case 'w':              act(.World)
	case 's':              act(.Stopwatch)
	case 't':              act(.Timer)
	case ' ', keys.ENTER:  act(.Toggle)
	case 'l':              act(.Lap)
	case 'r':              act(.Reset)
	case '1' ..= '3':
		if g_tab == .Timer {
			act(Action(int(Action.Preset_1) + int(key - '1')))
		}
	case 'q', keys.ESCAPE: ipc.exit()
	}
}

act :: proc "contextless" (action: Action) {
	now := ipc.now_us()
	switch action {
	case .None:
	case .World:     g_tab = .World
	case .Stopwatch: g_tab = .Stopwatch
	case .Timer:     g_tab = .Timer
	case .Toggle:
		#partial switch g_tab {
		case .Stopwatch: stopwatch_toggle(&g_stopwatch, now)
		case .Timer:     timer_toggle(&g_timer, now)
		}
	case .Lap:
		if g_tab == .Stopwatch {
			stopwatch_lap(&g_stopwatch, now)
			g_laps.top = 0 // where the new one is
		}
	case .Reset:
		#partial switch g_tab {
		case .Stopwatch: g_stopwatch = {}
		case .Timer:     g_timer.state = .Ready
		}
	case .Preset_1, .Preset_2, .Preset_3: g_timer = {total_us = presets_us[int(action) - int(Action.Preset_1)]}
	case .Minute_More:                    timer_change(&g_timer, now, i64(MINUTE))
	case .Minute_Less:                    timer_change(&g_timer, now, -i64(MINUTE))
	case .Seconds_More:                   timer_change(&g_timer, now, STEP_US)
	case .Seconds_Less:                   timer_change(&g_timer, now, -STEP_US)
	}
}

// A click on a button in the picture changes what it should show.
window_draw :: proc "contextless" () {
	for action := view_draw(); action != .None; action = view_draw() {
		act(action)
	}
}
