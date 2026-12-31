package wm

import "lib:draw"
import "lib:fmt"
import "lib:ipc"
import "lib:strconv"
import "lib:system/settings"

/*
Requests to init, which go out one after another while everything here goes on. One can wait for a disk that hangs, so
another may overtake it: we cancel the first and send it again later. init keeps nothing of it but what it is reading,
so nothing is lost. [doc:services/05-wm#5] (5.33)
*/

// Our choices
REQUEST_WAIT_US  :: u64(300_000) // a start that takes longer is one that others may overtake
REQUEST_TOLD_US  :: u64(5_000_000) // and the user learns of this one
REQUEST_AGAIN_US :: u64(10_000) // init is at it right now

// These wait for no disk, or not for that of a start.
REQUESTS_SHORT :: bit_set[ipc.Init_Op]{.Stop, .Drop, .Choose, .Reboot, .Halt}

Request :: struct {
	op:   ipc.Init_Op,
	id:   u32, // Stop: a window. App: which
	part: Rect, // of the screen, for a Screenshot. Empty: all
	about: string, // an argument for an App, or ""
	hold:  u32, // the keys wait for its window, see hold_begin
	since_us: u64, // when it was added
	went:  bool, // it was sent before
	told:  bool, // that it waits
}

g_requests: [8]Request
g_request_count: int
g_request_sent: Request // the last one. None: its response was seen
g_request_sent_us: u64
g_request_ahead: bool // it has overtaken the first in the queue

request_add :: proc "contextless" (r: Request) {
	r := r
	r.since_us = ipc.now_us()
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

// Whether one that is not done has an argument there, as it may be sent again.
request_has :: proc "contextless" (about: [^]u8) -> bool {
	for r in g_requests[:g_request_count] {
		if r.about != "" && raw_data(r.about) == about {
			return true
		}
	}
	return g_request_sent.about != "" && raw_data(g_request_sent.about) == about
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

// Which of those in the queue goes before the one that init has. -1: none, and `next_us` says when to look again, or 0.
@(private = "file")
request_overtakes :: proc "contextless" (now: u64) -> (at: int, next_us: u64) {
	sent := &g_request_sent
	if sent.op != .App && sent.op != .Font { // that is done at once
		return -1, 0
	}
	for r, i in g_requests[:g_request_count] {
		if r.op == .Reboot || r.op == .Halt {
			return i, 0
		}
	}
	if g_request_count == 0 {
		return -1, 0
	}
	if wait := g_request_sent_us + REQUEST_WAIT_US; now < wait {
		return -1, wait
	}
	if g_request_ahead { // it had its chance
		return 0, 0
	}
	for r, i in g_requests[:g_request_count] {
		// What needs no file that is not there yet starts at once. The rest is no faster than the first.
		if r.op in REQUESTS_SHORT || !r.went {
			return i, 0
		}
	}
	return -1, 0
}

@(private = "file")
request_take :: proc "contextless" (at: int) -> Request {
	r := g_requests[at]
	copy(g_requests[at:], g_requests[at + 1:g_request_count])
	g_request_count -= 1
	return r
}

// Returns when to look again. 0: whenever there is news
requests_send :: proc "contextless" (now: u64) -> (next_us: u64) {
	launcher_know()
	request_know()
	sent := &g_request_sent
	if !ipc.request_busy() {
		if g_request_count == 0 {
			return 0
		}
		g_request_ahead = false
		request_send(request_take(0))
		return now + REQUEST_AGAIN_US if g_request_sent.op == .None && g_request_count > 0 else ipc.now_us() + REQUEST_WAIT_US
	}
	if sent.op == .App && !sent.told && ipc.App(sent.id) not_in APPS_NOT_HELD {
		if now >= sent.since_us + REQUEST_TOLD_US {
			sent.told = true
			tell(ipc.app_names[ipc.App(sent.id)], "waits for the disk, which does not answer", false)
		} else {
			next_us = sent.since_us + REQUEST_TOLD_US
		}
	}
	at, again := request_overtakes(now)
	if at < 0 {
		return min(next_us, again) if next_us != 0 && again != 0 else max(next_us, again)
	}
	if !ipc.request_cancel() {
		return now + REQUEST_AGAIN_US
	}
	first := sent^
	sent^ = {}
	if first.op == .Font {
		font_cancelled()
	} else if ipc.App(first.id) == .Launcher {
		g_launching = false
	}
	r := request_take(at)
	copy(g_requests[1:], g_requests[:g_request_count]) // there is room, as one was taken out
	g_requests[0] = first
	g_request_count += 1
	g_request_ahead = !g_request_ahead
	request_send(r)
	return ipc.now_us() + REQUEST_WAIT_US
}

@(private = "file")
request_send :: proc "contextless" (r: Request) {
	r := r
	if r.op == .App && ipc.App(r.id) == .Chooser && g_choice.step != .Asked { // who asked is gone
		g_choice.coming = false
		return
	}
	r.went = true
	g_request_sent, g_request_sent_us = r, ipc.now_us()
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
			ipc.run_add(strconv.format_u64(&number, u64(side)))
		}
	}
	if r.op == .Backdrop {
		ipc.run_add(settings.wallpaper_text(&g_settings)) // which adds nothing if it is empty
	}
	ipc.request_begin(r.op)
}
