/*
The raven in the corner of the screen: it shows a new user around, and has the best keys of whatever they work with.
The window manager gives it the place, and it never gets the keys. [doc:services/75-guide#75]

  guide.odin   what it does, and when
  tour.odin    what it has to say
  bubble.odin  the picture
  raven.odin   the raven
*/
package guide

import "base:intrinsics"
import "lib:ipc"
import "lib:math"
import "lib:sys"
import "lib:system/settings"
import "lib:ui"
import "lib:ui/app"

Bubble :: enum {
	None,
	Welcome,
	Tour,
	Tips,
}

Action :: enum {
	None,
	Start,
	Not_Now,
	Try,
	Next,
	Back,
	Skip,
	Shortcuts, // those of the desktop, or back to those of the program
	Settings,
	Hide,
}

// Our choices
FRAME_US     :: u64(33_000) // while something moves
BLINK_US     :: u64(230_000)
BLINK_AGAIN  :: u64(140_000) // from one to a second one, which it sometimes has
BLINK_LEAST  :: u64(4_000_000) // from one to the next
BLINK_SPREAD :: u64(2_000_000)
PLEASED_US   :: u64(1_500_000)
RUFFLES      :: 3 // of the wing in that time

g_ui: ui.Context
g_bubble: Bubble
g_step: int // of the tour
g_desktop: bool // the tips are those of the desktop, whatever has the keys
g_begun: bool // the tour was, and has not come to its end
g_done: bit_set[0 ..< len(g_steps)] // steps that the user did
g_deeds: [ipc.Deed]u32 // as they were when the step began
g_focus: ipc.Name // of the program with the keys
g_head: f64 // degrees, on the way to where it should be
g_blink_us, g_pleased_us: u64 // when the next one begins, and when this one ends
g_file: ^ipc.Files // the settings. nil: there is no disk to keep them
g_file_seen: u64 // of its changes
g_settings := settings.DEFAULT // as in the file

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.g_closes = .Later
	app.open(start, "guide")
	if !ipc.g_window_corner {
		ipc.exit("The guide lives in the corner of the screen: Super+Shift+/ calls it")
	}
	if app.g_folder_count > 0 {
		g_file = &app.g_folders[0].files
		g_file_seen = ipc.fs_watch(g_file)
		if there, error := settings.load(g_file); error == .None {
			g_settings = there
		}
	}
	called := !g_settings.guide.visible // or else it only starts with the machine
	if called {
		g_settings.guide.visible = true
		keep()
	}
	if !g_settings.guide.tour_done {
		g_bubble = .Welcome
	} else if called {
		g_bubble = .Tips
	}
	g_focus = focus_read()
	blink_plan(ipc.now_us())
	stale := true
	for {
		for event, _ in app.next() {
			stale |= event_take(event)
		}
		if app.g_closes == .Wished {
			hide()
		}
		stale |= desktop_look()
		stale |= file_look()
		now := ipc.now_us()
		due := next_us()
		if stale || window_changed() || (due != 0 && now >= due) {
			stale = false
			head_move()
			if now >= g_blink_us + BLINK_US {
				blink_plan(now)
			}
			for action := bubble_show(); action != .None; action = bubble_show() {
				act(action)
			}
		}
		app.wait(next_us())
	}
}

// When the picture will be another one by itself. 0: never, also while nobody can see it
next_us :: proc "contextless" () -> u64 {
	now := ipc.now_us()
	switch {
	case intrinsics.volatile_load(&ipc.g_window.width) == 0: return 0
	case g_head != head_wanted() || g_shown_us < g_pleased_us || now >= g_blink_us: return g_shown_us + FRAME_US
	}
	return g_blink_us
}

event_take :: proc "contextless" (event: ipc.Event) -> bool {
	stale := ui.event(&g_ui, event)
	if event.kind == .Button && event.down && raven_hit(int(event.x), int(event.y)) {
		switch {
		case g_bubble != .None: g_bubble = .None
		case g_begun:           g_bubble = .Tour
		case:                   g_bubble, g_desktop = .Tips, false
		}
		return true
	}
	return stale
}

// What the window manager has to say. True if that changes the picture.
desktop_look :: proc "contextless" () -> (stale: bool) {
	if focus := focus_read(); focus != g_focus {
		g_focus = focus
		stale, g_desktop = g_bubble == .Tips, false
	}
	if g_begun && g_step not_in g_done {
		deed := g_steps[g_step].deed
		if intrinsics.volatile_load(&ipc.g_window.corner.deeds[deed]) != g_deeds[deed] {
			g_done += {g_step}
			please()
			stale = true
		}
	}
	return
}

// The launcher asks for the tour by writing that it is not done, also if the file says so already: then it is the same
// one once more, which nobody else has a reason for. True if that is so.
file_look :: proc "contextless" () -> bool {
	if g_file == nil || !ipc.fs_changed(g_file, &g_file_seen) {
		return false
	}
	there, error := settings.load(g_file)
	if error != .None {
		return false
	}
	asks := !there.guide.tour_done && (g_settings.guide.tour_done || there == g_settings)
	g_settings = there
	if asks {
		act(.Start)
	}
	return asks
}

focus_read :: proc "contextless" () -> ipc.Name {
	return intrinsics.volatile_load(&ipc.g_window.corner.focus)
}

act :: proc "contextless" (action: Action) {
	switch action {
	case .None:
	case .Start:
		g_begun, g_done = true, {}
		g_bubble = .Tour
		step_go(0)
	case .Not_Now: g_bubble = .None // it asks again at the next start
	case .Try:       wish(g_steps[g_step].deed)
	case .Settings:  wish(.Settings)
	case .Back: step_go(g_step - 1)
	case .Next:
		if g_step + 1 < len(g_steps) {
			step_go(g_step + 1)
		} else {
			tour_end()
			please()
		}
	case .Skip:      tour_end()
	case .Shortcuts: g_desktop = !g_desktop
	case .Hide:      hide()
	}
}

// Asks the window manager to do it for the user, who has just clicked for that.
wish :: proc "contextless" (deed: ipc.Deed) {
	c := &ipc.g_window.corner
	c.wish = deed
	intrinsics.atomic_add(&c.wishes, 1)
	sys.event_raise(ipc.g_window_peer)
}

step_go :: proc "contextless" (step: int) {
	g_step = clamp(step, 0, len(g_steps) - 1)
	g_deeds = intrinsics.volatile_load(&ipc.g_window.corner.deeds)
}

tour_end :: proc "contextless" () {
	g_begun, g_bubble = false, .None
	if !g_settings.guide.tour_done {
		g_settings.guide.tour_done = true
		keep() // if that fails, it only offers the tour once more
	}
}

please :: proc "contextless" () {
	g_pleased_us = ipc.now_us() + PLEASED_US
}

// Until the user calls it, also after the next start.
hide :: proc "contextless" () -> ! {
	g_settings.guide.visible = false
	if error := keep(); error != .None {
		ipc.exit("The guide will be back after a restart: ", ipc.fs_error_text(error))
	}
	ipc.exit()
}

keep :: proc "contextless" () -> ipc.Fs_Error {
	if g_file == nil {
		return .None
	}
	wanted := g_settings.guide
	error := settings.save(g_file, &g_settings, .Guide)
	g_settings.guide = wanted
	ipc.fs_changed(g_file, &g_file_seen) // that was ours
	return error
}

// -- How it moves --

blink_plan :: proc "contextless" (now: u64) {
	@(static) state: u64
	@(static) again: bool
	state = (state ~ now) * 6364136223846793005 + 1442695040888963407 // any numbers do, as long as it is not regular
	again = !again && state >> 61 == 0 // one of eight
	g_blink_us = now + (BLINK_AGAIN if again else BLINK_LEAST + (state >> 32) % BLINK_SPREAD)
}

// Shut fast, for a moment, and open again more slowly.
@(private = "file")
lid_now :: proc "contextless" (now: u64) -> f64 {
	if now < g_blink_us || now >= g_blink_us + BLINK_US {
		return 0
	}
	part := f64(now - g_blink_us) / f64(BLINK_US)
	return math.smoothstep(0, 0.3, part) * (1 - math.smoothstep(0.45, 1, part))
}

head_wanted :: proc "contextless" () -> f64 {
	if g_bubble != .None {
		return TILT
	}
	return TILT_HOVER if g_ui.pointer.x >= 0 && raven_hit(g_ui.pointer.x, g_ui.pointer.y) else 0
}

head_move :: proc "contextless" () {
	left := head_wanted() - g_head
	g_head = g_head + left * 0.45 if abs(left) > 0.5 else head_wanted()
}

pose_now :: proc "contextless" (now: u64) -> (pose: Pose) {
	pose.head = g_head
	if now < g_pleased_us {
		left := f64(g_pleased_us - now) / f64(PLEASED_US)
		pose.wing = LIFT * left * abs(math.sin(left * RUFFLES * math.PI))
		pose.glint = math.sin(left * math.PI)
	} else {
		pose.lid = lid_now(now)
	}
	return
}
