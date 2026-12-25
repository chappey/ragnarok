package wm

import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:settings"

// Requests to init, which go out one after another while everything here goes on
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
