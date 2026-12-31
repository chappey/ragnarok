package wm

import "base:intrinsics"
import "lib:ipc"
import "lib:sys"

/*
Asks a program what its window shows, for the bridge, and passes the answer on. Only a Remote can ask, which init gives to
the bridge alone, and only for what a screenshot could show at that moment. [doc:security#3] (3.33),
[doc:services/24-bridge#24] (24.15)
*/

@(private = "file")
g_asked: [len(g_remotes)]struct {
	window: ^ipc.Window, // nil: nothing is asked for this one
	asks:   u32, // the number there
}

shown_look :: proc "contextless" () {
	for &r, i in g_remotes {
		a := &g_asked[i]
		if r.shared == nil {
			a^ = {}
			continue
		}
		s := &r.shared.shown
		wish := intrinsics.atomic_load(&s.wishes)
		if wish == s.told {
			continue
		}
		window, state := shown_window(intrinsics.volatile_load(&s.window))
		if window == nil {
			if a.window != nil && a.window == shown_there(a.window) { // the program need not answer any more
				a.window.shown.asks = a.window.shown.told
			}
			a^ = {}
			shown_answer(&r, wish, state)
			continue
		}
		w := &window.shared.shown
		if a.window != window.shared { // also if it got more memory meanwhile
			shown_ask(window, a)
			continue
		}
		if intrinsics.atomic_load(&w.told) != a.asks {
			if intrinsics.atomic_load(&w.asks) != a.asks { // for another Remote
				a^ = {}
			}
			continue
		}
		if intrinsics.volatile_load(&w.count) == ipc.SHOWN_LOST {
			shown_ask(window, a)
			continue
		}
		from, to := &window.shared.copied, &s.text
		to.count = u32(copy(to.bytes[:], from.bytes[:min(intrinsics.volatile_load(&w.count), ipc.CLIP_BYTES_MOST)]))
		s.cut = w.cut
		intrinsics.atomic_thread_fence(.Acquire)
		if intrinsics.atomic_load(&w.told) != a.asks { // it copies something for the clipboard now
			shown_ask(window, a)
			continue
		}
		a^ = {}
		shown_answer(&r, wish, .Told)
	}
}

@(private = "file")
shown_ask :: proc "contextless" (w: ^Window, a: ^$T) {
	s := &w.shared.shown
	s.copies = w.copies
	a.window, a.asks = w.shared, max(s.asks + 1, 1)
	intrinsics.atomic_store(&s.asks, a.asks)
	sys.event_raise(w.peer)
}

@(private = "file")
shown_answer :: proc "contextless" (r: ^Remote, wish: u32, state: ipc.Shown_State) {
	s := &r.shared.shown
	s.state = state
	if state != .Told {
		s.text.count = 0
	}
	intrinsics.atomic_store(&s.told, wish)
	sys.event_raise(r.peer)
}

// Nil if that is not to be seen.
@(private = "file")
shown_window :: proc "contextless" (id: u32) -> (^Window, ipc.Shown_State) {
	for &w, i in g_windows {
		if w.shared != nil && w.id == id && id != 0 {
			if g_lock.on || g_rect[i].w <= 0 {
				return nil, .Not_Seen
			}
			return &w, .Told
		}
	}
	return nil, .Not_There
}

@(private = "file")
shown_there :: proc "contextless" (shared: ^ipc.Window) -> ^ipc.Window {
	for w in g_windows {
		if w.shared == shared {
			return shared
		}
	}
	return nil
}